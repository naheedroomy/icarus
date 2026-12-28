import crypto from "node:crypto";
import http from "node:http";
import { WebSocket, WebSocketServer } from "ws";

const PORT = Number.parseInt(process.env.PORT ?? "8787", 10);
const SECRET = process.env.PRESENCE_PASS_SECRET ?? "";
if (!SECRET) {
  console.error("PRESENCE_PASS_SECRET is required");
  process.exit(1);
}

const ROOM_PATH = /^\/v1\/rooms\/([A-Za-z0-9_-]{1,128})$/;
const PREFIX = "v1";
const MAX_PEERS = 25;
const MAX_SESSIONS_PER_USER = 4;
const SWEEP_INTERVAL_MS = 30_000;
const MIN_CURSOR_INTERVAL_MS = 25;
const MIN_EDITING_INTERVAL_MS = 100;
const MIN_RENEW_INTERVAL_MS = 10_000;
const MAX_MESSAGE_CHARS = 2048;
const MAX_PAGE_ID_CHARS = 128;
const MAX_ID_CHARS = 128;
const MAX_EDITING_GROUPS = 8;
const MAX_EDITING_ITEMS = 24;
const COORDINATE_LIMIT = 10_000;
const CLOSE_PASS_EXPIRED = 4001;

const encoder = new TextEncoder();

async function hmacKey(secret) {
  return crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign", "verify"],
  );
}

function base64UrlDecode(text) {
  if (!/^[A-Za-z0-9_-]*$/.test(text) || text.length % 4 === 1) return null;
  const padded = text.replace(/-/g, "+").replace(/_/g, "/");
  try {
    return new Uint8Array(
      Buffer.from(padded + "=".repeat((4 - (padded.length % 4)) % 4), "base64"),
    );
  } catch {
    return null;
  }
}

function isPassClaims(c) {
  return (
    typeof c === "object" &&
    c !== null &&
    typeof c.room === "string" &&
    typeof c.uid === "string" &&
    typeof c.name === "string" &&
    (c.avatar === null || typeof c.avatar === "string") &&
    (c.role === "owner" || c.role === "editor" || c.role === "viewer") &&
    typeof c.exp === "number"
  );
}

async function verifyPass(pass, secret, now) {
  const parts = pass.split(".");
  if (parts.length !== 3 || parts[0] !== PREFIX) return null;
  const [, encodedClaims, encodedMac] = parts;
  const mac = base64UrlDecode(encodedMac);
  if (mac === null) return null;
  const key = await hmacKey(secret);
  const valid = await crypto.subtle.verify(
    "HMAC",
    key,
    mac,
    encoder.encode(`${PREFIX}.${encodedClaims}`),
  );
  if (!valid) return null;
  const claimBytes = base64UrlDecode(encodedClaims);
  if (claimBytes === null) return null;
  let claims;
  try {
    claims = JSON.parse(new TextDecoder().decode(claimBytes));
  } catch {
    return null;
  }
  if (!isPassClaims(claims) || claims.exp <= now) return null;
  return claims;
}

function toPeer(a) {
  return {
    sid: a.sid,
    uid: a.uid,
    name: a.name,
    avatar: a.avatar,
    role: a.role,
    cursor: a.cursor,
    editing: a.editing,
  };
}

function isCoordinate(v) {
  return typeof v === "number" && Number.isFinite(v) && Math.abs(v) <= COORDINATE_LIMIT;
}

function parseCursor(m) {
  const { page, x, y } = m;
  if (
    typeof page !== "string" ||
    page.length === 0 ||
    page.length > MAX_PAGE_ID_CHARS ||
    !isCoordinate(x) ||
    !isCoordinate(y)
  ) {
    return null;
  }
  return { page, x, y };
}

function isIdList(v) {
  return (
    Array.isArray(v) &&
    v.every((id) => typeof id === "string" && id.length > 0 && id.length <= MAX_ID_CHARS)
  );
}

function parseEditing(m) {
  const { page, groups } = m;
  const items = m.items ?? [];
  if (
    typeof page !== "string" ||
    page.length === 0 ||
    page.length > MAX_PAGE_ID_CHARS ||
    !isIdList(groups) ||
    !isIdList(items)
  ) {
    return undefined;
  }
  const uniqueGroups = [...new Set(groups)].sort();
  const uniqueItems = [...new Set(items)].sort();
  if (
    uniqueGroups.length > MAX_EDITING_GROUPS ||
    uniqueItems.length > MAX_EDITING_ITEMS
  ) {
    return undefined;
  }
  return uniqueGroups.length === 0 && uniqueItems.length === 0
    ? null
    : { page, groups: uniqueGroups, items: uniqueItems };
}

function sameEditing(a, b) {
  if (a === null || b === null) return a === b;
  return (
    a.page === b.page &&
    a.groups.length === b.groups.length &&
    a.groups.every((id, i) => id === b.groups[i]) &&
    a.items.length === b.items.length &&
    a.items.every((id, i) => id === b.items[i])
  );
}

/** @type {Map<string, Map<WebSocket, any>>} */
const rooms = new Map();
/** @type {Map<WebSocket, any>} */
const heldEditing = new Map();

function getRoom(roomId) {
  let room = rooms.get(roomId);
  if (!room) {
    room = new Map();
    rooms.set(roomId, room);
  }
  return room;
}

function send(ws, msg) {
  if (ws.readyState === WebSocket.OPEN) {
    ws.send(JSON.stringify(msg));
  }
}

function drop(roomId, ws, code, reason) {
  const room = rooms.get(roomId);
  if (!room) return;
  const self = room.get(ws);
  if (!self) return;
  room.delete(ws);
  heldEditing.delete(ws);
  if (room.size === 0) rooms.delete(roomId);
  try {
    if (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING) {
      ws.close(code, reason);
    }
  } finally {
    broadcast(roomId, { t: "leave", sid: self.sid }, ws);
  }
}

function dropExpired(roomId) {
  const room = rooms.get(roomId);
  if (!room) return;
  const now = Date.now();
  for (const [ws, self] of [...room.entries()]) {
    if (self.exp <= now) {
      drop(roomId, ws, CLOSE_PASS_EXPIRED, "Pass expired");
    }
  }
}

function broadcast(roomId, msg, except) {
  dropExpired(roomId);
  const room = rooms.get(roomId);
  if (!room) return;
  const text = JSON.stringify(msg);
  for (const ws of room.keys()) {
    if (ws === except || ws.readyState !== WebSocket.OPEN) continue;
    try {
      ws.send(text);
    } catch {
      // close handler cleans up
    }
  }
}

function setEditing(roomId, ws, self, editing) {
  if (sameEditing(editing, self.editing)) return;
  self.editing = editing;
  self.lastEditingAt = Date.now();
  broadcast(
    roomId,
    editing === null
      ? { t: "editing", sid: self.sid, page: null, groups: [], items: [] }
      : { t: "editing", sid: self.sid, ...editing },
    ws,
  );
}

setInterval(() => {
  for (const roomId of [...rooms.keys()]) {
    dropExpired(roomId);
  }
}, SWEEP_INTERVAL_MS);

const wss = new WebSocketServer({ noServer: true });

const server = http.createServer((req, res) => {
  if (req.url === "/health") {
    res.writeHead(200, { "Content-Type": "text/plain" });
    res.end("ok");
    return;
  }
  res.writeHead(404);
  res.end("Not found");
});

server.on("upgrade", async (req, socket, head) => {
  try {
    const url = new URL(req.url ?? "/", `http://${req.headers.host ?? "localhost"}`);
    const match = ROOM_PATH.exec(url.pathname);
    if (!match) {
      socket.write("HTTP/1.1 404 Not Found\r\n\r\n");
      socket.destroy();
      return;
    }
    const roomId = match[1];
    const claims = await verifyPass(url.searchParams.get("pass") ?? "", SECRET, Date.now());
    if (!claims || claims.room !== roomId) {
      socket.write("HTTP/1.1 401 Unauthorized\r\n\r\n");
      socket.destroy();
      return;
    }
    const room = getRoom(roomId);
    const others = [...room.values()];
    if (others.length >= MAX_PEERS) {
      socket.write("HTTP/1.1 503 Service Unavailable\r\n\r\n");
      socket.destroy();
      return;
    }
    if (others.filter((p) => p.uid === claims.uid).length >= MAX_SESSIONS_PER_USER) {
      socket.write("HTTP/1.1 429 Too Many Requests\r\n\r\n");
      socket.destroy();
      return;
    }

    wss.handleUpgrade(req, socket, head, (ws) => {
      const self = {
        sid: crypto.randomUUID(),
        uid: claims.uid,
        name: claims.name,
        avatar: claims.avatar,
        role: claims.role,
        cursor: null,
        editing: null,
        room: claims.room,
        exp: claims.exp,
        lastCursorAt: 0,
        lastEditingAt: 0,
        lastRenewAt: 0,
      };
      room.set(ws, self);
      send(ws, {
        t: "welcome",
        self: self.sid,
        uid: self.uid,
        peers: others.map(toPeer),
      });
      broadcast(roomId, { t: "join", peer: toPeer(self) }, ws);

      ws.on("message", async (data) => {
        const raw = data.toString("utf8");
        if (raw === "ping") {
          if (ws.readyState === WebSocket.OPEN) ws.send("pong");
          return;
        }
        const cur = room.get(ws);
        if (!cur) return;
        if (cur.exp <= Date.now()) {
          drop(roomId, ws, CLOSE_PASS_EXPIRED, "Pass expired");
          return;
        }
        if (raw.length > MAX_MESSAGE_CHARS) return;
        let m;
        try {
          m = JSON.parse(raw);
        } catch {
          return;
        }
        if (typeof m !== "object" || m === null) return;

        switch (m.t) {
          case "cursor": {
            const cursor = parseCursor(m);
            const now = Date.now();
            if (!cursor || now - cur.lastCursorAt < MIN_CURSOR_INTERVAL_MS) return;
            cur.cursor = cursor;
            cur.lastCursorAt = now;
            broadcast(roomId, { t: "cursor", sid: cur.sid, ...cursor }, ws);
            return;
          }
          case "hide": {
            if (cur.cursor === null) return;
            cur.cursor = null;
            broadcast(roomId, { t: "hide", sid: cur.sid }, ws);
            return;
          }
          case "editing": {
            const editing = parseEditing(m);
            if (editing === undefined) return;
            const wait = cur.lastEditingAt + MIN_EDITING_INTERVAL_MS - Date.now();
            if (wait > 0 || heldEditing.has(ws)) {
              const timerRunning = heldEditing.has(ws);
              heldEditing.set(ws, editing);
              if (!timerRunning) {
                setTimeout(() => {
                  const latest = heldEditing.get(ws) ?? null;
                  heldEditing.delete(ws);
                  const latestCur = room.get(ws);
                  if (latestCur) setEditing(roomId, ws, latestCur, latest);
                }, Math.max(0, wait));
              }
              return;
            }
            setEditing(roomId, ws, cur, editing);
            return;
          }
          case "renew": {
            const now = Date.now();
            if (now - cur.lastRenewAt < MIN_RENEW_INTERVAL_MS) return;
            cur.lastRenewAt = now;
            const nextClaims =
              typeof m.pass === "string" ? await verifyPass(m.pass, SECRET, now) : null;
            if (!nextClaims || nextClaims.uid !== cur.uid || nextClaims.room !== cur.room) {
              drop(roomId, ws, CLOSE_PASS_EXPIRED, "Invalid renewal");
              return;
            }
            const latestCur = room.get(ws);
            if (!latestCur) return;
            const changed =
              latestCur.name !== nextClaims.name ||
              latestCur.avatar !== nextClaims.avatar ||
              latestCur.role !== nextClaims.role;
            latestCur.exp = nextClaims.exp;
            latestCur.name = nextClaims.name;
            latestCur.avatar = nextClaims.avatar;
            latestCur.role = nextClaims.role;
            send(ws, { t: "renewed", exp: nextClaims.exp });
            if (changed) {
              broadcast(roomId, { t: "join", peer: toPeer(latestCur) }, ws);
            }
            return;
          }
        }
      });

      const cleanup = () => {
        const cur = room.get(ws);
        if (cur) {
          room.delete(ws);
          heldEditing.delete(ws);
          if (room.size === 0) rooms.delete(roomId);
          broadcast(roomId, { t: "leave", sid: cur.sid }, ws);
        }
      };
      ws.on("close", cleanup);
      ws.on("error", cleanup);
    });
  } catch (err) {
    console.error("Upgrade error:", err);
    socket.destroy();
  }
});

server.listen(PORT, "0.0.0.0", () => {
  console.log(`Icarus self-hosted presence listening on :${PORT}`);
});
