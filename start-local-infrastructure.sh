#!/usr/bin/env bash
# ==============================================================================
# Alldare Platform — Start Local Infrastructure (Simulated Cloud Layer)
# ==============================================================================

set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
exec "$SCRIPT_DIR/scripts/start-local-infrastructure.sh" "$@"
