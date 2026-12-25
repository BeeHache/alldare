#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Launch Phase 0 Podcast Studio & RSS Engine Docker Stack
# ==============================================================================

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
else
  ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
fi
INFRA_DIR="$ROOT_DIR/harborline-infrastructure/docker"

echo "🚀 Launching Harborline Phase 0 Podcast Studio & RSS Engine Stack..."
echo "📂 Working Directory: $INFRA_DIR"

cd "$INFRA_DIR"

# Launch Phase 0 Docker Compose Stack
docker compose -f docker-compose.phase0.yml up -d --build

echo ""
echo "✅ Harborline Phase 0 Stack Launched Successfully!"
echo "------------------------------------------------"
echo "🌐 Angular Creator Studio Web UI:  http://localhost"
echo "🎙️  Podcast RSS & DAI Microservice: http://localhost:8089 (gRPC: 9089)"
echo "📢 Dynamic Ad Injection Engine:   http://localhost:8085 (gRPC: 9085)"
echo "🗄️  PostgreSQL 16 (harborline_podcasts): localhost:5432"
echo "⚡ Valkey 8.0 (In-Memory Cache):     localhost:6380"
echo "⚡ Apache Kvrocks (Event Streams):   localhost:6379"
echo "------------------------------------------------"
echo "To view logs, run: docker compose -f harborline-infrastructure/docker/docker-compose.phase0.yml logs -f"
