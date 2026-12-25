#!/usr/bin/env bash
# ==============================================================================
# scripts/staging-reaper.sh — Automated TTL Reaper for Ephemeral Staging Compute
# Scans for dangling staging droplets older than MAX_AGE_HOURS (default: 2)
# Captures a golden snapshot and destroys compute to eliminate recurring fees.
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  WORKSPACE_ROOT="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
else
  WORKSPACE_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd -P)"
fi

# Source local operator configuration (.env.cloud or .env) if present
if [[ -f "${WORKSPACE_ROOT}/.env.cloud" ]]; then
  # shellcheck source=/dev/null
  set -a && source "${WORKSPACE_ROOT}/.env.cloud" && set +a
elif [[ -f "${WORKSPACE_ROOT}/.env" ]]; then
  # shellcheck source=/dev/null
  set -a && source "${WORKSPACE_ROOT}/.env" && set +a
fi

if [[ -n "${DO_API_TOKEN:-}" && -z "${DIGITALOCEAN_ACCESS_TOKEN:-}" ]]; then
  export DIGITALOCEAN_ACCESS_TOKEN="${DO_API_TOKEN}"
fi

MAX_AGE_HOURS="${MAX_AGE_HOURS:-2}"
DRY_RUN="${DRY_RUN:-false}"
SAVE_SNAPSHOT="${SAVE_SNAPSHOT:-true}"

# Formatting tokens
CLR_BOLD='\033[1m'
CLR_GREEN='\033[0;32m'
CLR_YELLOW='\033[1;33m'
CLR_RED='\033[0;31m'
CLR_BLUE='\033[0;34m'
CLR_RESET='\033[0m'

log_info()    { echo -e "${CLR_BLUE}[INFO]${CLR_RESET} $*"; }
log_success() { echo -e "${CLR_GREEN}[SUCCESS]${CLR_RESET} $*"; }
log_warn()    { echo -e "${CLR_YELLOW}[WARN]${CLR_RESET} $*"; }
log_error()   { echo -e "${CLR_RED}[ERROR]${CLR_RESET} $*" >&2; }

usage() {
  cat <<EOF
${CLR_BOLD}Harborline Ephemeral Staging TTL Reaper${CLR_RESET}
Usage: $(basename "$0") [options]

Options:
  --max-age, -a <hours>  Maximum droplet age in hours before reaping (default: 2)
  --dry-run, -n          Preview droplets eligible for reaping without destroying
  --no-snapshot          Skip golden snapshot creation before destroying droplet
  --help, -h             Show this help message

Environment Variables:
  MAX_AGE_HOURS          Max droplet lifetime in hours (default: 2)
  DRY_RUN                true/false
  SAVE_SNAPSHOT          true/false
EOF
  exit 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --max-age|-a)
      MAX_AGE_HOURS="$2"
      shift 2
      ;;
    --dry-run|-n)
      DRY_RUN="true"
      shift
      ;;
    --no-snapshot)
      SAVE_SNAPSHOT="false"
      shift
      ;;
    --help|-h)
      usage
      ;;
    *)
      log_error "Unknown option: $1"
      usage
      ;;
  esac
done

if ! command -v doctl &>/dev/null; then
  if [[ "$DRY_RUN" == "true" ]]; then
    log_warn "Missing tools for live execution (allowed in dry-run): doctl"
  else
    log_error "Required tool 'doctl' not found in PATH."
    exit 1
  fi
fi

if [[ "$DRY_RUN" != "true" ]]; then
  if ! doctl account get &>/dev/null; then
    log_error "DigitalOcean authentication failure: run 'doctl auth init' or set DIGITALOCEAN_ACCESS_TOKEN."
    exit 1
  fi
fi

log_info "Scanning for ephemeral staging droplets with TTL > ${MAX_AGE_HOURS} hour(s)..."

NOW_EPOCH=$(date +%s)
REAPED_COUNT=0
ACTIVE_COUNT=0

# Query droplets tagged staging or named harborline-*-staging
DROPLETS_RAW=""
if command -v doctl &>/dev/null && doctl account get &>/dev/null; then
  DROPLETS_RAW=$(doctl compute droplet list --format ID,Name,CreatedAt,Status --no-header 2>/dev/null || true)
elif [[ "$DRY_RUN" == "true" ]]; then
  log_info "[DRY-RUN] Simulated cloud scan: doctl not authenticated or installed."
fi

if [[ -z "$DROPLETS_RAW" ]]; then
  log_success "No droplets found in DigitalOcean account. Compute billing halted: \$0.00/hr."
  exit 0
fi

while read -r d_id d_name d_created d_status; do
  [[ -z "$d_id" ]] && continue

  # Match staging droplets only
  if [[ "$d_name" != *"staging"* ]]; then
    continue
  fi

  ACTIVE_COUNT=$((ACTIVE_COUNT + 1))
  
  # Parse ISO 8601 created_at timestamp
  CREATED_EPOCH=$(date -d "$d_created" +%s 2>/dev/null || date -j -f "%Y-%m-%dT%H:%M:%SZ" "$d_created" +%s 2>/dev/null || echo 0)
  if [[ "$CREATED_EPOCH" -eq 0 ]]; then
    log_warn "Could not parse creation date for droplet $d_name ($d_id): $d_created"
    continue
  fi

  AGE_SECONDS=$((NOW_EPOCH - CREATED_EPOCH))
  AGE_HOURS=$((AGE_SECONDS / 3600))
  AGE_MINUTES=$(( (AGE_SECONDS % 3600) / 60 ))

  log_info "Evaluated: ${d_name} (ID: ${d_id}, Status: ${d_status}) — Age: ${AGE_HOURS}h ${AGE_MINUTES}m"

  if (( AGE_SECONDS >= MAX_AGE_HOURS * 3600 )); then
    log_warn "Droplet ${d_name} (${d_id}) has exceeded TTL of ${MAX_AGE_HOURS}h (Age: ${AGE_HOURS}h ${AGE_MINUTES}m)."

    if [[ "$DRY_RUN" == "true" ]]; then
      log_warn "[DRY-RUN] Would snapshot and teardown droplet ${d_name} (${d_id})."
      REAPED_COUNT=$((REAPED_COUNT + 1))
      continue
    fi

    TARGET_DROPLET="core"
    if [[ "$d_name" == *"admin"* ]]; then
      TARGET_DROPLET="admin"
    fi

    TEARDOWN_CMD=("${WORKSPACE_ROOT}/scripts/staging.sh" "down" "--droplet" "$TARGET_DROPLET" "--yes")
    if [[ "$SAVE_SNAPSHOT" == "true" ]]; then
      TEARDOWN_CMD+=("--save-snapshot")
    fi

    log_info "Executing automated teardown: ${TEARDOWN_CMD[*]}"
    "${TEARDOWN_CMD[@]}"
    REAPED_COUNT=$((REAPED_COUNT + 1))
    log_success "Successfully reaped dangling droplet ${d_name}."
  fi
done <<< "$DROPLETS_RAW"

if (( REAPED_COUNT == 0 )); then
  if (( ACTIVE_COUNT == 0 )); then
    log_success "Zero active staging droplets found. Ephemeral compute state: clean (\$0.00/hr)."
  else
    log_success "All active staging droplets (${ACTIVE_COUNT}) are within the ${MAX_AGE_HOURS}h TTL window."
  fi
else
  log_success "Reaped ${REAPED_COUNT} expired staging droplet(s)."
fi
