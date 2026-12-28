#!/usr/bin/env bash
set -euo pipefail

# Generates /opt/icarus/selfhost/.env on first run (never overwrites existing).
# Pass CLOUDFLARED_TUNNEL_TOKEN and PUBLIC_ORIGIN as env vars when running.

ENV_FILE="${1:-.env}"
if [[ -f "$ENV_FILE" ]]; then
  echo "$ENV_FILE already exists; keeping existing secrets."
  exit 0
fi

: "${CLOUDFLARED_TUNNEL_TOKEN:?Set CLOUDFLARED_TUNNEL_TOKEN before bootstrapping}"
PUBLIC_ORIGIN="${PUBLIC_ORIGIN:-https://icarus.xenohass.work}"

rand_hex() { openssl rand -hex "$1"; }

# Generate an ES256 JWK for GoTrue so it signs JWTs with ES256 and exposes
# /.well-known/jwks.json matching convex/auth.config.ts.
GOTRUE_JWT_KEYS=$(node -e '
const crypto = require("node:crypto");
const { privateKey } = crypto.generateKeyPairSync("ec", { namedCurve: "P-256" });
const jwk = privateKey.export({ format: "jwk" });
jwk.kid = "icarus-es256-1";
jwk.use = "sig";
jwk.alg = "ES256";
jwk.key_ops = ["sign", "verify"];
console.log(JSON.stringify([jwk]));
')

umask 077
cat > "$ENV_FILE" <<EOF
PUBLIC_ORIGIN=${PUBLIC_ORIGIN}
CLOUDFLARED_TUNNEL_TOKEN=${CLOUDFLARED_TUNNEL_TOKEN}

CONVEX_INSTANCE_NAME=icarus-selfhost
CONVEX_INSTANCE_SECRET=$(rand_hex 32)

GOTRUE_DB_PASSWORD=$(rand_hex 24)
GOTRUE_JWT_SECRET=$(rand_hex 32)
GOTRUE_JWT_KEYS='${GOTRUE_JWT_KEYS}'

MINIO_ROOT_USER=icarusmedia
MINIO_ROOT_PASSWORD=$(rand_hex 24)

PRESENCE_PASS_SECRET=$(rand_hex 32)
EOF

chmod 600 "$ENV_FILE"
echo "Wrote $ENV_FILE"
