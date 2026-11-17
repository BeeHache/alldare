#!/usr/bin/env bash
# ==============================================================================
# Alldare Platform — Start Local Infrastructure (Simulated Cloud Layer)
# Delegates to the unified CLI: ./alldare local infra start "$@"
# ==============================================================================

set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
exec "$SCRIPT_DIR/alldare" local infra start "$@"
