#!/usr/bin/env bash
# ==============================================================================
# Alldare Platform — Launch Local Dev Phase 0 Docker Environment
# ==============================================================================

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INFRA_DIR="$SCRIPT_DIR/alldare-infrastructure/docker"

echo "🛠️  Launching Local Development Phase 0 Stack..."
echo "📂 Working Directory: $INFRA_DIR"

cd "$INFRA_DIR"

# Launch Phase 0 Local Development Stack
docker compose -f docker-compose.phase0.local.yml up -d --build

echo ""
echo "✅ Phase 0 Local Environment Up & Running!"
echo "------------------------------------------------"
echo "🌐 Angular Creator Studio Web UI:  http://localhost"
echo "🎙️  Podcast RSS & DAI Backend API: http://localhost:8089 (gRPC: 9089)"
echo "🗄️  PostgreSQL 16 Database:        localhost:5432 (DB: alldare_podcasts)"
echo "⚡ Valkey 8.0 (In-Memory Cache):     localhost:6380"
echo "⚡ Apache Kvrocks (Event Streams):   localhost:6379"
echo "🪣  MinIO Local S3 Storage:         http://localhost:9000 (Console: http://localhost:9001)"
echo "------------------------------------------------"

echo "You can now run Angular locally (npm start in alldare-web) or Spring Boot locally!"
echo "To view logs: docker compose -f alldare-infrastructure/docker/docker-compose.phase0.local.yml logs -f"
