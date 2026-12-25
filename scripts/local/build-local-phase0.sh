#!/usr/bin/env bash
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
else
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/.." && pwd -P)"
fi
cd "$ROOT_DIR"

echo "=========================================================="
echo "🚀 Building Phase 0.1 Java Foundations & Microservices"
echo "=========================================================="
mvn -f harborline-parent/pom.xml install -N -DskipTests
mvn -f harborline-parent-stateful/pom.xml install -N -DskipTests
mvn -f harborline-common/pom.xml install -DskipTests
mvn -f harborline-common-stateful/pom.xml install -DskipTests

# Active Java microservices
SERVICES=("harborline-auth" "harborline-posts" "harborline-media" "harborline-profiles" "harborline-ads" "harborline-api" "harborline-podcasts" "harborline-statistics" "harborline-financial" "harborline-comments" "harborline-feeds" "harborline-notifications" "harborline-admin")
for service in "${SERVICES[@]}"; do
  if [ -d "$service" ]; then
    echo "📦 Packaging $service..."
    mvn -f "$service/pom.xml" package -DskipTests &
  fi
done
wait

echo ""
echo "=========================================================="
echo "🌐 Building Phase 0.1 Web UI Clients (SPA Bundles)"
echo "=========================================================="
WEB_CLIENTS=("harborline-publisher" "harborline-admin-ui")
for client in "${WEB_CLIENTS[@]}"; do
  if [ -d "$client" ]; then
    echo "📦 Building $client SPA bundle..."
    (
      cd "$client"
      if [ ! -d "node_modules" ]; then
        echo "  ⚠️ node_modules not found in $client, running npm install..."
        npm install
      fi
      npm run build
    ) &
  fi
done
wait

echo ""
echo "=========================================================="
echo "🐳 Packaging Phase 0.1 Local Docker Containers"
echo "=========================================================="
echo "📦 Building simulated cloud infrastructure (local-infrastructure)..."
docker compose -f harborline-infrastructure/local-infrastructure/docker-compose.yml build

echo "📦 Building core platform services (droplet-a-core)..."
docker compose -f harborline-infrastructure/droplet-a-core/docker-compose.local.yml build

if [ -f "harborline-infrastructure/droplet-b-admin/docker-compose.local.yml" ]; then
  echo "📦 Building staff operations services (droplet-b-admin)..."
  docker compose -f harborline-infrastructure/droplet-b-admin/docker-compose.local.yml build
fi

echo ""
echo "=========================================================="
echo "✅ Phase 0.1 Local Infrastructure Built Successfully!"
echo "=========================================================="
