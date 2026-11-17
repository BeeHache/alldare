#!/usr/bin/env bash
# ==============================================================================
# Alldare Platform — Deploy APK to Active Android Emulator
# Delegates to the unified CLI: ./alldare mobile deploy "$@"
# ==============================================================================

set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
exec "$SCRIPT_DIR/alldare" mobile deploy "$@"
