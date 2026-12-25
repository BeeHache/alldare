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
echo "🛑 Stopping Droplet Phase 0 (Publisher & Open RSS)"
echo "=========================================================="

if [ -f "$PHASE0_DIR/docker-compose.local.yml" ]; then
  docker compose -f "$PHASE0_DIR/docker-compose.local.yml" down "$@"
  echo "✅ Droplet Phase 0 services stopped successfully."
else
  echo "❌ Error: $PHASE0_DIR/docker-compose.local.yml not found." >&2
  exit 1
fi
