#!/usr/bin/env bash
# ==============================================================================
# Alldare Platform — Start Droplet B (Staff Operations Node)
# ==============================================================================

set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
exec "$SCRIPT_DIR/scripts/start-droplet-b.sh" "$@"
