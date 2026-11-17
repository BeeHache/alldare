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
mvn -f alldare-parent-stateless/pom.xml install -N -DskipTests
mvn -f alldare-parent/pom.xml install -N -DskipTests
mvn -f alldare-common/pom.xml install -DskipTests
mvn -f alldare-common-stateful/pom.xml install -DskipTests

# Active Java microservices
SERVICES=("alldare-auth" "alldare-posts" "alldare-media" "alldare-profiles" "alldare-ads" "alldare-api" "alldare-podcasts" "alldare-statistics" "alldare-financial" "alldare-comments" "alldare-feeds" "alldare-notifications" "alldare-admin")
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
WEB_CLIENTS=("alldare-publisher" "alldare-admin-ui")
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
docker compose -f alldare-infrastructure/local-infrastructure/docker-compose.yml build

echo "📦 Building core platform services (droplet-a-core)..."
docker compose -f alldare-infrastructure/droplet-a-core/docker-compose.local.yml build

if [ -f "alldare-infrastructure/droplet-b-admin/docker-compose.local.yml" ]; then
  echo "📦 Building staff operations services (droplet-b-admin)..."
  docker compose -f alldare-infrastructure/droplet-b-admin/docker-compose.local.yml build
fi

echo ""
echo "=========================================================="
echo "✅ Phase 0.1 Local Infrastructure Built Successfully!"
echo "=========================================================="
