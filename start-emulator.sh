#!/usr/bin/env bash
# ==============================================================================
# Alldare Platform — Start Mobile Emulator
# Delegates to the unified CLI: ./alldare mobile emulator "$@"
# ==============================================================================

set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
exec "$SCRIPT_DIR/alldare" mobile emulator "$@"
