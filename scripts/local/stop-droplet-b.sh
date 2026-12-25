#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Stop Droplet B (Staff Operations Node)
# ==============================================================================

set -Eeuo pipefail
shopt -s inherit_errexit 2>/dev/null || true

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
else
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/.." && pwd -P)"
fi
readonly DROPLET_B_DIR="$ROOT_DIR/harborline-infrastructure/droplet-b-admin"
readonly COMPOSE_FILE="$DROPLET_B_DIR/docker-compose.local.yml"

# ------------------------------------------------------------------------------
# Usage & Help
# ------------------------------------------------------------------------------
print_usage() {
  local script_name
  script_name="$(basename "$0")"

  cat <<EOF
Usage: ${script_name} [OPTIONS]

Description:
  Stops the Droplet B Staff Operations stack (Admin Gateway, Admin UI,
  Admin API BFF, Core Admin service, Unleash, Dozzle).

Options:
  -v, --volumes   Remove named volumes declared in the Compose file
  -t, --timeout   Specify a shutdown timeout in seconds
  -h, --help      Display this help dialog and exit

Examples:
  ${script_name}             # Stop all Droplet B containers
  ${script_name} -v          # Stop containers and remove volumes
EOF
}

if [[ "${1:-}" == "-h" ]] || [[ "${1:-}" == "--help" ]]; then
  print_usage
  exit 0
fi

echo "=========================================================="
echo "🛑 Stopping Droplet B (Staff Operations Node)"
echo "=========================================================="

if [[ -f "$COMPOSE_FILE" ]]; then
  docker compose -f "$COMPOSE_FILE" down "$@"
  echo "✅ Droplet B services stopped successfully."
else
  echo "❌ Error: $COMPOSE_FILE not found." >&2
  exit 1
fi
