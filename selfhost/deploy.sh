#!/usr/bin/env bash
set -euo pipefail

# Idempotent VPS deploy script for Icarus self-hosted stack.
# Expects /opt/icarus/selfhost/.env to already exist (see bootstrap-env.sh).
# Expects repo files (convex/, package.json, selfhost/) at /opt/icarus.

DEPLOY_ROOT="${DEPLOY_ROOT:-/opt/icarus}"
SELFHOST_DIR="$DEPLOY_ROOT/selfhost"

cd "$SELFHOST_DIR"
if [[ ! -f .env ]]; then
  echo "ERROR: $SELFHOST_DIR/.env is missing. Run bootstrap-env.sh first." >&2
  exit 1
fi

set -a
# shellcheck disable=SC1091
source .env
set +a

echo "=== Starting Docker Compose stack ==="
docker compose up -d --build --remove-orphans

echo "=== Waiting for Convex backend ==="
for i in $(seq 1 30); do
  if curl -fsS http://127.0.0.1:3210/version >/dev/null 2>&1; then
    break
  fi
  sleep 2
done
curl -fsS http://127.0.0.1:3210/version >/dev/null

echo "=== Generating Convex admin key ==="
ADMIN_KEY=$(docker exec icarus-convex ./generate_admin_key.sh | tail -n 1 | tr -d '\r\n')

echo "=== Syncing Convex env vars & deploying functions (via node:22-alpine) ==="
docker run --rm --network host \
  -v "${DEPLOY_ROOT}:/work" \
  -w /work \
  -e CONVEX_SELF_HOSTED_URL="http://127.0.0.1:3210" \
  -e CONVEX_SELF_HOSTED_ADMIN_KEY="${ADMIN_KEY}" \
  -e PUBLIC_ORIGIN="${PUBLIC_ORIGIN}" \
  -e PRESENCE_PASS_SECRET="${PRESENCE_PASS_SECRET}" \
  -e MINIO_ROOT_USER="${MINIO_ROOT_USER}" \
  -e MINIO_ROOT_PASSWORD="${MINIO_ROOT_PASSWORD}" \
  node:22-alpine sh -eu -c '
    if [ ! -d node_modules/convex ]; then
      npm ci --omit=dev
    fi
    npx convex env set ICARUS_AUTH_ISSUER "${PUBLIC_ORIGIN}/auth/v1"
    npx convex env set ICARUS_AUTH_JWKS_URL "${PUBLIC_ORIGIN}/auth/v1/.well-known/jwks.json"
    npx convex env set PRESENCE_URL "${PUBLIC_ORIGIN}"
    npx convex env set PRESENCE_PASS_SECRET "${PRESENCE_PASS_SECRET}"
    npx convex env set R2_ACCOUNT_ID "selfhost"
    npx convex env set R2_BUCKET "icarus-media"
    npx convex env set R2_ACCESS_KEY_ID "${MINIO_ROOT_USER}"
    npx convex env set R2_SECRET_ACCESS_KEY "${MINIO_ROOT_PASSWORD}"
    npx convex env set R2_S3_ENDPOINT "${PUBLIC_ORIGIN}"
    npx convex env set R2_PUBLIC_BASE_URL "${PUBLIC_ORIGIN}/icarus-media"
    npx convex deploy --yes --typecheck=disable
  '

echo "=== Reloading Caddy ==="
docker exec icarus-caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile || true

echo "=== Health checks ==="
curl -fsS http://127.0.0.1:8088/version >/dev/null && echo "Convex via Caddy: OK"
curl -fsS http://127.0.0.1:8088/auth/v1/health >/dev/null && echo "GoTrue via Caddy: OK"
curl -fsS http://127.0.0.1:8088/auth/v1/.well-known/jwks.json | grep -q "keys" && echo "GoTrue JWKS: OK"
echo "Deploy complete."
