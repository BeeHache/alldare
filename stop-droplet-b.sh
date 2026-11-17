#!/usr/bin/env bash
# ==============================================================================
# Alldare Platform — Stop Droplet B (Staff Operations Node)
# Delegates to the unified CLI: ./alldare local droplet-b stop "$@"
# ==============================================================================

set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
exec "$SCRIPT_DIR/alldare" local droplet-b stop "$@"
