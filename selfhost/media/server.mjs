import crypto from "node:crypto";
import fs from "node:fs";
import fsp from "node:fs/promises";
import http from "node:http";
import path from "node:path";

const PORT = Number.parseInt(process.env.PORT ?? "9000", 10);
const DATA_DIR = path.resolve(process.env.DATA_DIR ?? "/data");
const ACCESS_KEY = process.env.MEDIA_ACCESS_KEY_ID ?? "";
const SECRET_KEY = process.env.MEDIA_SECRET_ACCESS_KEY ?? "";
const MAX_BYTES = Number.parseInt(process.env.MAX_IMAGE_BYTES ?? String(20 * 1024 * 1024), 10);

if (!ACCESS_KEY || !SECRET_KEY) {
  console.error("MEDIA_ACCESS_KEY_ID and MEDIA_SECRET_ACCESS_KEY are required");
  process.exit(1);
}

const REGION = "auto";
const SERVICE = "s3";
const UNSIGNED_PAYLOAD = "UNSIGNED-PAYLOAD";
const EMPTY_PAYLOAD_HASH =
  "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";

const MIME_BY_EXT = {
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".gif": "image/gif",
  ".webp": "image/webp",
  ".bmp": "image/bmp",
};

function encodeRfc3986(v) {
  return encodeURIComponent(v).replace(/[!'()*]/g, (c) =>
    `%${c.charCodeAt(0).toString(16).toUpperCase()}`,
  );
}

function hmac(key, data) {
  return crypto.createHmac("sha256", key).update(data).digest();
}

function sha256Hex(data) {
  return crypto.createHash("sha256").update(data).digest("hex");
}

function signingKey(dateStamp) {
  const kDate = hmac(`AWS4${SECRET_KEY}`, dateStamp);
  const kRegion = hmac(kDate, REGION);
  const kService = hmac(kRegion, SERVICE);
  return hmac(kService, "aws4_request");
}

function computeSignature(dateStamp, amzDate, canonicalRequest) {
  const scope = `${dateStamp}/${REGION}/${SERVICE}/aws4_request`;
  const stringToSign = [
    "AWS4-HMAC-SHA256",
    amzDate,
    scope,
    sha256Hex(canonicalRequest),
  ].join("\n");
  return hmac(signingKey(dateStamp), stringToSign).toString("hex");
}

function timingSafeEqualHex(a, b) {
  if (typeof a !== "string" || typeof b !== "string" || a.length !== b.length) return false;
  return crypto.timingSafeEqual(Buffer.from(a), Buffer.from(b));
}

function parseAmzDateMs(amzDate) {
  const m = /^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z$/.exec(amzDate ?? "");
  if (!m) return null;
  return Date.UTC(+m[1], +m[2] - 1, +m[3], +m[4], +m[5], +m[6]);
}

function verifyPresignedPut(req, url) {
  const params = url.searchParams;
  const sig = params.get("X-Amz-Signature");
  const cred = params.get("X-Amz-Credential");
  const amzDate = params.get("X-Amz-Date");
  const expires = Number.parseInt(params.get("X-Amz-Expires") ?? "", 10);
  const signedHeaders = params.get("X-Amz-SignedHeaders");
  if (!sig || !cred || !amzDate || !Number.isFinite(expires) || !signedHeaders) return false;

  const [keyId, dateStamp] = cred.split("/");
  if (keyId !== ACCESS_KEY || !dateStamp) return false;
  const signedMs = parseAmzDateMs(amzDate);
  if (signedMs === null || Date.now() > signedMs + expires * 1000) return false;

  const queryPairs = [];
  for (const [k, v] of params.entries()) {
    if (k === "X-Amz-Signature") continue;
    queryPairs.push([k, v]);
  }
  queryPairs.sort((a, b) => (a[0] === b[0] ? a[1].localeCompare(b[1]) : a[0].localeCompare(b[0])));
  const canonicalQuery = queryPairs
    .map(([k, v]) => `${encodeRfc3986(k)}=${encodeRfc3986(v)}`)
    .join("&");

  const headerNames = signedHeaders.split(";");
  const canonicalHeaders = headerNames
    .map((h) => `${h}:${String(req.headers[h] ?? "").trim()}\n`)
    .join("");

  const canonicalRequest = [
    "PUT",
    url.pathname,
    canonicalQuery,
    canonicalHeaders,
    signedHeaders,
    UNSIGNED_PAYLOAD,
  ].join("\n");

  const expected = computeSignature(dateStamp, amzDate, canonicalRequest);
  return timingSafeEqualHex(sig, expected);
}

function verifySignedHeaderAuth(req, url) {
  const auth = req.headers.authorization ?? "";
  const m = /^AWS4-HMAC-SHA256\s+Credential=([^,\s]+),\s*SignedHeaders=([^,\s]+),\s*Signature=([0-9a-f]+)$/i.exec(auth);
  if (!m) return false;
  const [, cred, signedHeaders, sig] = m;
  const [keyId, dateStamp] = cred.split("/");
  if (keyId !== ACCESS_KEY || !dateStamp) return false;
  const amzDate = String(req.headers["x-amz-date"] ?? "");
  const signedMs = parseAmzDateMs(amzDate);
  if (signedMs === null || Math.abs(Date.now() - signedMs) > 15 * 60 * 1000) return false;

  const headerNames = signedHeaders.split(";");
  const canonicalHeaders = headerNames
    .map((h) => `${h}:${String(req.headers[h] ?? "").trim()}\n`)
    .join("");

  const canonicalRequest = [
    req.method,
    url.pathname,
    "",
    canonicalHeaders,
    signedHeaders,
    EMPTY_PAYLOAD_HASH,
  ].join("\n");

  const expected = computeSignature(dateStamp, amzDate, canonicalRequest);
  return timingSafeEqualHex(sig.toLowerCase(), expected);
}

function safeFilePath(pathname) {
  const decoded = decodeURIComponent(pathname).replace(/^\/+/, "");
  if (!decoded || decoded.includes("\0")) return null;
  const resolved = path.resolve(DATA_DIR, decoded);
  if (!resolved.startsWith(DATA_DIR + path.sep)) return null;
  return resolved;
}

function mimeForPath(filePath) {
  return MIME_BY_EXT[path.extname(filePath).toLowerCase()] ?? "application/octet-stream";
}

function setCors(res) {
  res.setHeader("Access-Control-Allow-Origin", "*");
  res.setHeader("Access-Control-Allow-Methods", "GET, HEAD, PUT, OPTIONS");
  res.setHeader("Access-Control-Allow-Headers", "Content-Type");
  res.setHeader("Access-Control-Expose-Headers", "ETag");
}

const server = http.createServer(async (req, res) => {
  setCors(res);
  if (req.method === "OPTIONS") {
    res.writeHead(204);
    res.end();
    return;
  }

  const url = new URL(req.url ?? "/", `http://${req.headers.host ?? "localhost"}`);
  if (url.pathname === "/health") {
    res.writeHead(200, { "Content-Type": "text/plain" });
    res.end("ok");
    return;
  }

  const filePath = safeFilePath(url.pathname);
  if (!filePath) {
    res.writeHead(400);
    res.end("Bad path");
    return;
  }

  try {
    if (req.method === "PUT") {
      if (!verifyPresignedPut(req, url)) {
        res.writeHead(403);
        res.end("Forbidden");
        return;
      }
      const chunks = [];
      let total = 0;
      for await (const chunk of req) {
        total += chunk.length;
        if (total > MAX_BYTES) {
          res.writeHead(413);
          res.end("Payload too large");
          return;
        }
        chunks.push(chunk);
      }
      const body = Buffer.concat(chunks);
      const etag = `"${crypto.createHash("md5").update(body).digest("hex")}"`;
      await fsp.mkdir(path.dirname(filePath), { recursive: true });
      await fsp.writeFile(filePath, body);
      res.writeHead(200, { ETag: etag });
      res.end();
      return;
    }

    if (req.method === "DELETE") {
      if (!verifySignedHeaderAuth(req, url)) {
        res.writeHead(403);
        res.end("Forbidden");
        return;
      }
      try {
        await fsp.unlink(filePath);
        res.writeHead(204);
      } catch (err) {
        res.writeHead(err?.code === "ENOENT" ? 404 : 500);
      }
      res.end();
      return;
    }

    if (req.method === "HEAD") {
      if (req.headers.authorization && !verifySignedHeaderAuth(req, url)) {
        res.writeHead(403);
        res.end();
        return;
      }
      let stat;
      try {
        stat = await fsp.stat(filePath);
      } catch (err) {
        res.writeHead(err?.code === "ENOENT" ? 404 : 500);
        res.end();
        return;
      }
      const data = await fsp.readFile(filePath);
      const etag = `"${crypto.createHash("md5").update(data).digest("hex")}"`;
      res.writeHead(200, {
        "Content-Length": String(stat.size),
        "Content-Type": mimeForPath(filePath),
        ETag: etag,
      });
      res.end();
      return;
    }

    if (req.method === "GET") {
      let stat;
      try {
        stat = await fsp.stat(filePath);
      } catch (err) {
        res.writeHead(err?.code === "ENOENT" ? 404 : 500);
        res.end("Not found");
        return;
      }
      res.writeHead(200, {
        "Content-Length": String(stat.size),
        "Content-Type": mimeForPath(filePath),
        "Cache-Control": "public, max-age=31536000, immutable",
      });
      fs.createReadStream(filePath).pipe(res);
      return;
    }

    res.writeHead(405);
    res.end("Method not allowed");
  } catch (err) {
    console.error("Media server error:", err);
    if (!res.headersSent) res.writeHead(500);
    res.end("Internal error");
  }
});

server.listen(PORT, "0.0.0.0", () => {
  console.log(`Icarus self-hosted media server listening on :${PORT}`);
});
