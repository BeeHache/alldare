#!/usr/bin/env bash
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT_DIR"

echo "=========================================================="
echo "🚀 Building Phase 0 Java Services (Host Parallel Build)"
echo "=========================================================="
mvn -f alldare-parent-stateless/pom.xml install -N -DskipTests
mvn -f alldare-common/pom.xml install -DskipTests

# Only Phase 0 active Java microservices
SERVICES=("alldare-auth" "alldare-posts" "alldare-media" "alldare-profiles" "alldare-ads" "alldare-api")
for service in "${SERVICES[@]}"; do
  if [ -d "$service" ]; then
    echo "📦 Packaging $service..."
    mvn -f "$service/pom.xml" package -DskipTests &
  fi
done
wait

echo ""
echo "=========================================================="
echo "🐳 Packaging Phase 0 Local Docker Containers"
echo "=========================================================="
docker compose -f alldare-infrastructure/docker/docker-compose.phase0.local.yml build

echo ""
echo "=========================================================="
echo "✅ Phase 0 Local Infrastructure Built Successfully!"
echo "=========================================================="
