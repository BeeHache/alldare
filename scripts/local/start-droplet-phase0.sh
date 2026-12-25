#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
else
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/.." && pwd -P)"
fi
PHASE0_DIR="$ROOT_DIR/harborline-infrastructure/droplet-phase0"

echo "=========================================================="
echo "🚀 Starting Droplet Phase 0 (Publisher & Open RSS)"
echo "=========================================================="

# 1. Ensure Docker daemon is accessible
if ! docker info >/dev/null 2>&1; then
  echo "❌ Error: Docker daemon is not running. Please start Docker first." >&2
  exit 1
fi

# 2. Ensure shared harborline-network exists
if ! docker network inspect harborline-network >/dev/null 2>&1; then
  echo "🌐 Creating shared network: harborline-network..."
  docker network create harborline-network
fi

# 3. Ensure local .env file exists
if [ ! -f "$PHASE0_DIR/.env" ]; then
  echo "⚙️ Initializing $PHASE0_DIR/.env from template..."
  cp "$PHASE0_DIR/.env.local.template" "$PHASE0_DIR/.env"
fi

# 4. Check if core local datastores are online (Postgres & MinIO)
echo "🔍 Checking dependency datastores..."
if ! docker ps --format '{{.Names}}' | grep -q "harborline-postgres-local"; then
  echo "⚠️ Warning: harborline-postgres-local is not running."
  echo "  Starting local-infrastructure (postgres & minio)..."
  docker compose -f "$ROOT_DIR/harborline-infrastructure/local-infrastructure/docker-compose.yml" up -d postgres minio
fi

# 5. Boot the Phase 0 stack
echo "🐳 Launching Droplet Phase 0 containers..."
docker compose -f "$PHASE0_DIR/docker-compose.local.yml" up -d "$@"

echo ""
echo "⏳ Waiting for Edge Gateway to be healthy..."
RETRY_COUNT=0
MAX_RETRIES=30
GATEWAY_PORT="${GATEWAY_HTTP_PORT:-8080}"

until curl -s -f "http://127.0.0.1:${GATEWAY_PORT}/health" >/dev/null 2>&1 || [ "$RETRY_COUNT" -ge "$MAX_RETRIES" ]; do
  RETRY_COUNT=$((RETRY_COUNT + 1))
  sleep 1
done

if [ "$RETRY_COUNT" -lt "$MAX_RETRIES" ]; then
  echo "✅ Droplet Phase 0 is online and healthy!"
  echo ""
  echo "  * Publisher Studio UI: http://harborline.local:${GATEWAY_PORT} (or http://localhost:4200)"
  echo "  * Open Podcasts & RSS:  http://podcasts.harborline.local:${GATEWAY_PORT} (or port 8089)"
  echo "  * Public REST API:      http://api.harborline.local:${GATEWAY_PORT} (or port 8083)"
  echo "  * Edge Gateway Health:  http://localhost:${GATEWAY_PORT}/health"
else
  echo "⚠️ Stack started, but gateway health check timed out. Inspect logs via:"
  echo "  docker compose -f $PHASE0_DIR/docker-compose.local.yml logs -f gateway"
fi
