#!/usr/bin/env bash
# ==============================================================================
# Alldare Platform — Stop Droplet B (Staff Operations Node)
# ==============================================================================

set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
exec "$SCRIPT_DIR/scripts/stop-droplet-b.sh" "$@"
