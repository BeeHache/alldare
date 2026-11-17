#!/usr/bin/env bash
# ==============================================================================
# Alldare Platform — Start Droplet B (Staff Operations Node)
# Delegates to the unified CLI: ./alldare local droplet-b start "$@"
# ==============================================================================

set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
exec "$SCRIPT_DIR/alldare" local droplet-b start "$@"
