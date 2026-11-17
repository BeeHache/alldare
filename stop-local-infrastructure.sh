#!/usr/bin/env bash
# ==============================================================================
# Alldare Platform — Stop Local Infrastructure (Simulated Cloud Layer)
# Delegates to the unified CLI: ./alldare local infra stop "$@"
# ==============================================================================

set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
exec "$SCRIPT_DIR/alldare" local infra stop "$@"
