#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Launch Local Dev Phase 0 Docker Environment
# ==============================================================================

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
else
  ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
fi
INFRA_DIR="$ROOT_DIR/harborline-infrastructure"

echo "🛠️  Launching Local Development Platform Stack..."

# 1. Start simulated cloud services (PostgreSQL 16, MinIO S3, CDN simulator, DNS)
echo "📂 Starting Simulated Cloud Layer: $INFRA_DIR/local-infrastructure"
cd "$INFRA_DIR/local-infrastructure"
docker compose up -d

# 2. Start Droplet A Core Platform Node (Valkey, ClickHouse, Publisher, Gateway, API, Microservices)
echo "📂 Starting Core Platform Layer: $INFRA_DIR/droplet-a-core"
cd "$INFRA_DIR/droplet-a-core"
if [ ! -f ".env" ] && [ -f ".env.local.template" ]; then
    cp .env.local.template .env
fi
docker compose -f docker-compose.local.yml up -d --build

echo ""
echo "✅ Local Environment Up & Running!"
echo "------------------------------------------------"
echo "🌐 OpenResty Gateway / Web UI:     http://localhost (HTTPS: https://localhost)"
echo "🎙️  Podcast RSS & DAI Microservice: http://localhost:8089 (gRPC: 9089)"
echo "🗄️  PostgreSQL 16 Database:        localhost:5432 (harborline_admin/password)"
echo "⚡ Valkey 8.0:                      localhost:6379"
echo "🪣  MinIO Local S3 Storage:         http://localhost:9000 (Console: http://localhost:9001)"
echo "------------------------------------------------"

echo "To view logs: docker compose -f $INFRA_DIR/droplet-a-core/docker-compose.local.yml logs -f"
