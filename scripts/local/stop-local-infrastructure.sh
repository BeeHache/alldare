#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Stop Local Infrastructure (Simulated Cloud Layer)
# ==============================================================================

set -Eeuo pipefail
shopt -s inherit_errexit 2>/dev/null || true

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
else
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/.." && pwd -P)"
fi
readonly INFRA_DIR="$ROOT_DIR/harborline-infrastructure/local-infrastructure"
readonly COMPOSE_FILE="$INFRA_DIR/docker-compose.yml"

# ------------------------------------------------------------------------------
# Usage & Help
# ------------------------------------------------------------------------------
print_usage() {
  local script_name
  script_name="$(basename "$0")"

  cat <<EOF
Usage: ${script_name} [OPTIONS]

Description:
  Stops the local infrastructure simulated cloud layer (PostgreSQL 16, MinIO,
  Spaces CDN, DNS, WireMock SMS mock, Alertmanager, Prometheus).

Options:
  -v, --volumes   Remove named volumes declared in the Compose file (data wipe)
  -t, --timeout   Specify a shutdown timeout in seconds
  -h, --help      Display this help dialog and exit

Examples:
  ${script_name}             # Stop all local infrastructure containers
  ${script_name} -v          # Stop containers and wipe volumes
EOF
}

if [[ "${1:-}" == "-h" ]] || [[ "${1:-}" == "--help" ]]; then
  print_usage
  exit 0
fi

echo "=========================================================="
echo "🛑 Stopping Local Infrastructure Services"
echo "=========================================================="

if [[ -f "$COMPOSE_FILE" ]]; then
  docker compose -f "$COMPOSE_FILE" down "$@"
  echo "✅ Local infrastructure services stopped successfully."
else
  echo "❌ Error: $COMPOSE_FILE not found." >&2
  exit 1
fi
