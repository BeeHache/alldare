#!/usr/bin/env bash
# ==============================================================================
# Alldare Platform — Automated Staging Functional Test Suite Runner
# ==============================================================================
# Executes remote end-to-end functional and multi-tenant isolation tests
# against the DigitalOcean ephemeral staging environment.
#
# Usage:
#   ./scripts/run-staging-tests.sh [options] [vitest-args]
#
# Environment Variables:
#   STAGING_API_URL          Base URL of staging API (default: https://api-staging.alldare.online)
#   STAGING_ADMIN_URL        Base URL of staging Admin Gateway on Tailscale (e.g. http://alldare-admin-staging-node)
#   STAGING_AUTH_TOKEN_A     Pre-minted JWT bearer token for Creator A
#   STAGING_AUTH_TOKEN_B     Pre-minted JWT bearer token for Creator B
#   STAGING_USER_A_EMAIL     User A login email (fallback if token not provided)
#   STAGING_USER_A_PASSWORD  User A login password
#   STAGING_USER_B_EMAIL     User B login email (fallback if token not provided)
#   STAGING_USER_B_PASSWORD  User B login password
#   STRIPE_WEBHOOK_SECRET    Stripe webhook signing secret for test simulation
#
# Options:
#   --url <url>              Override STAGING_API_URL
#   --admin-url <url>        Target Droplet B Admin Gateway URL (sets STAGING_ADMIN_URL)
#   --watch                  Run tests in Vitest watch mode
#   --help, -h               Show this help message
# ==============================================================================

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
else
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/.." && pwd -P)"
fi
TEST_DIR="${ROOT_DIR}/tests/staging"

# Load local operator configuration if present (.env.cloud or .env)
if [[ -f "${ROOT_DIR}/.env.cloud" ]]; then
  # shellcheck source=/dev/null
  set -a && source "${ROOT_DIR}/.env.cloud" && set +a
elif [[ -f "${ROOT_DIR}/.env" ]]; then
  # shellcheck source=/dev/null
  set -a && source "${ROOT_DIR}/.env" && set +a
fi

# Color formatting
if [[ -t 1 ]]; then
  RED=$'\033[0;31m'
  GREEN=$'\033[0;32m'
  YELLOW=$'\033[1;33m'
  BLUE=$'\033[0;34m'
  CYAN=$'\033[0;36m'
  BOLD=$'\033[1m'
  NC=$'\033[0m'
else
  RED='' GREEN='' YELLOW='' BLUE='' CYAN='' BOLD='' NC=''
fi

log_info() {
  printf "${BLUE}[INFO]${NC} %s\n" "$*"
}

log_success() {
  printf "${GREEN}[SUCCESS]${NC} %s\n" "$*"
}

log_warn() {
  printf "${YELLOW}[WARN]${NC} %s\n" "$*"
}

log_error() {
  printf "${RED}[ERROR]${NC} %s\n" "$*" >&2
}

cmd_help() {
  cat <<EOF
${BOLD}Alldare Platform — Staging Functional Test Suite${NC}
Usage: ./scripts/run-staging-tests.sh [options] [vitest-filter]

${BOLD}Options:${NC}
  --url <url>              Target API gateway URL (default: \${STAGING_API_URL:-https://api-staging.alldare.online})
  --admin-url <url>        Target Droplet B Admin gateway URL (e.g. http://alldare-admin-staging-node)
  --watch                  Run Vitest in watch mode
  --help, -h               Show this help message

${BOLD}Environment Variables:${NC}
  STAGING_API_URL          Target API base URL (e.g. https://api-staging.alldare.online or https://api.alldare.local:8443)
  STAGING_ADMIN_URL        Target Admin API base URL (e.g. http://alldare-admin-staging-node)
  STAGING_AUTH_TOKEN_A     Bearer token for Tenant A
  STAGING_AUTH_TOKEN_B     Bearer token for Tenant B
  STAGING_USER_A_EMAIL     Tenant A login email (fallback)
  STAGING_USER_A_PASSWORD  Tenant A login password (fallback)
  STAGING_USER_B_EMAIL     Tenant B login email (fallback)
  STAGING_USER_B_PASSWORD  Tenant B login password (fallback)

${BOLD}Examples:${NC}
  ./scripts/run-staging-tests.sh
  ./scripts/run-staging-tests.sh --url https://api-staging.alldare.online
  ./scripts/run-staging-tests.sh --admin-url http://alldare-admin-staging-node
  ./scripts/run-staging-tests.sh isolation
EOF
}

# Parse Command Line Flags
EXTRA_VITEST_ARGS=()
WATCH_MODE=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --url)
      export STAGING_API_URL="$2"
      shift 2
      ;;
    --admin-url)
      export STAGING_ADMIN_URL="$2"
      shift 2
      ;;
    --watch)
      WATCH_MODE=true
      shift
      ;;
    --help|-h)
      cmd_help
      exit 0
      ;;
    *)
      EXTRA_VITEST_ARGS+=("$1")
      shift
      ;;
  esac
done

export STAGING_API_URL="${STAGING_API_URL:-https://api-staging.alldare.online}"

# If STAGING_ADMIN_URL not explicitly passed, attempt automatic Tailscale discovery
if [[ -z "${STAGING_ADMIN_URL:-}" ]] && command -v tailscale >/dev/null 2>&1; then
  # Look for active staging or prod admin node on the local tailnet
  ADMIN_PEER_IP=$(tailscale status --json 2>/dev/null | jq -r '.Peer[] | select(.HostName=="alldare-admin-staging-node" or .HostName=="alldare-admin-node") | .TailscaleIPs[0]' 2>/dev/null | head -n 1 || true)
  if [[ -n "$ADMIN_PEER_IP" ]]; then
    export STAGING_ADMIN_URL="http://${ADMIN_PEER_IP}"
    log_info "Auto-discovered Droplet B Admin Gateway on Tailnet: ${BOLD}${STAGING_ADMIN_URL}${NC}"
  fi
fi

echo "=============================================================================="
printf "${BOLD}🚀 Running Alldare Staging Remote Functional Tests${NC}\n"
echo "=============================================================================="
log_info "Target Host: ${BOLD}${STAGING_API_URL}${NC}"
if [[ -n "${STAGING_ADMIN_URL:-}" ]]; then
  log_info "Target Admin Host: ${BOLD}${STAGING_ADMIN_URL}${NC}"
fi

# Check Prerequisites
if ! command -v node >/dev/null 2>&1; then
  log_error "Node.js is not installed. Please install Node.js (v20+)."
  exit 1
fi

if ! command -v npm >/dev/null 2>&1; then
  log_error "npm is not installed."
  exit 1
fi

# Ensure test dependencies are installed in tests/staging
if [[ ! -d "${TEST_DIR}/node_modules" ]]; then
  log_info "Installing test dependencies in ${TEST_DIR}..."
  npm install --prefix "${TEST_DIR}" --legacy-peer-deps
fi

# Pre-flight Target Readiness Probe
log_info "Probing target edge gateway readiness at ${STAGING_API_URL}/health..."
MAX_PROBE_WAIT=30
PROBE_ELAPSED=0
API_READY=false

while [[ "$PROBE_ELAPSED" -lt "$MAX_PROBE_WAIT" ]]; do
  if curl -k -fsS --max-time 3 "${STAGING_API_URL}/health" >/dev/null 2>&1; then
    API_READY=true
    log_success "Target edge gateway is ready and responding with 200 OK."
    break
  fi
  sleep 2
  PROBE_ELAPSED=$((PROBE_ELAPSED + 2))
done

if [[ "$API_READY" != "true" ]]; then
  log_warn "Target gateway at ${STAGING_API_URL}/health did not respond within ${MAX_PROBE_WAIT}s. Proceeding with caution..."
fi

# Run Vitest
cd "${TEST_DIR}"

if [[ "$WATCH_MODE" == "true" ]]; then
  log_info "Starting Vitest in watch mode..."
  npx vitest "${EXTRA_VITEST_ARGS[@]:-}"
else
  log_info "Executing test suites..."
  npx vitest run "${EXTRA_VITEST_ARGS[@]:-}"
fi
