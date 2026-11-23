#!/usr/bin/env bash
# ==============================================================================
# Alldare Platform — Ephemeral Staging k6 Load Testing Orchestrator
#
# Generates high-volume load against the DigitalOcean Staging environment from an
# ephemeral droplet within the same datacenter (nyc3) and VPC (alldare-vpc-nyc3).
# ==============================================================================

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
else
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/.." && pwd -P)"
fi

# Optional operator configuration (.env.cloud or .env)
if [[ -f "${ROOT_DIR}/.env.cloud" ]]; then
  # shellcheck source=/dev/null
  set -a && source "${ROOT_DIR}/.env.cloud" && set +a
elif [[ -f "${ROOT_DIR}/.env" ]]; then
  # shellcheck source=/dev/null
  set -a && source "${ROOT_DIR}/.env" && set +a
fi

# Colors
CLR_RESET="\033[0m"
CLR_RED="\033[0;31m"
CLR_GREEN="\033[0;32m"
CLR_YELLOW="\033[1;33m"
CLR_CYAN="\033[0;36m"
CLR_BOLD="\033[1m"

log_info() { echo -e "${CLR_CYAN}ℹ${CLR_RESET} $*"; }
log_success() { echo -e "${CLR_GREEN}✓${CLR_RESET} $*"; }
log_warn() { echo -e "${CLR_YELLOW}⚠${CLR_RESET} $*"; }
log_error() { echo -e "${CLR_RED}✖${CLR_RESET} $*" >&2; }

# Defaults
TARGET_MODE="direct"                # direct, cloudflare, or local
SCENARIO="stepped-streaming"        # stepped-streaming, rss-syndication, rate-limit-burst
GEN_SIZE="${LOAD_GEN_SIZE:-s-2vcpu-4gb}"
DO_REGION="${DO_REGION:-nyc3}"
DO_VPC_NAME="${DO_VPC_NAME:-alldare-vpc-nyc3}"
DRY_RUN=false
GEN_DROPLET_ID=""
GEN_DROPLET_NAME=""

show_help() {
  echo -e "${CLR_BOLD}Alldare Platform — Ephemeral Staging k6 Load Testing Orchestrator${CLR_RESET}

${CLR_BOLD}Usage:${CLR_RESET}
  ./run-staging-load-test.sh [options]

${CLR_BOLD}Options:${CLR_RESET}
  --target <mode>       Target mode: 'direct' (default: direct droplet IP),
                        'cloudflare' (via Cloudflare edge), or 'local' (local Docker)
  --scenario <name>     k6 scenario: 'stepped-streaming' (default),
                        'rss-syndication', or 'rate-limit-burst'
  --size <slug>         Generator droplet size (default: ${GEN_SIZE})
  --region <region>     DigitalOcean datacenter region (default: ${DO_REGION})
  --dry-run             Print orchestration steps without provisioning cloud resources
  --help, -h            Show this help screen
"
}

# Parse flags
while [[ $# -gt 0 ]]; do
  case "$1" in
    --target)
      TARGET_MODE="$2"
      shift 2
      ;;
    --scenario)
      SCENARIO="$2"
      shift 2
      ;;
    --size)
      GEN_SIZE="$2"
      shift 2
      ;;
    --region)
      DO_REGION="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --help|-h)
      show_help
      exit 0
      ;;
    *)
      log_error "Unknown option: $1"
      show_help
      exit 1
      ;;
  esac
done

LOAD_TESTS_DIR="${ROOT_DIR}/tests/load"
SCENARIO_FILE="${LOAD_TESTS_DIR}/scenarios/${SCENARIO}.js"

if [[ ! -f "$SCENARIO_FILE" ]]; then
  log_error "Scenario file not found: ${SCENARIO_FILE}"
  log_info "Available scenarios: stepped-streaming, rss-syndication, rate-limit-burst"
  exit 1
fi

cleanup() {
  if [[ -n "$GEN_DROPLET_ID" ]]; then
    log_info "Cleaning up ephemeral load generator droplet (ID: ${GEN_DROPLET_ID})..."
    doctl compute droplet delete "$GEN_DROPLET_ID" --force 2>/dev/null || true
    log_success "Ephemeral load generator droplet destroyed."
  fi
}
trap cleanup EXIT INT TERM

# ------------------------------------------------------------------------------
# Mode 1: Local Docker Execution (For testing & development)
# ------------------------------------------------------------------------------
if [[ "$TARGET_MODE" == "local" ]]; then
  log_info "Running k6 scenario '${SCENARIO}' locally via Docker..."
  mkdir -p "${LOAD_TESTS_DIR}/reports"

  LOCAL_URL="${TARGET_URL:-http://localhost:8080}"
  docker run --rm -i \
    -v "${LOAD_TESTS_DIR}:/tests" \
    -e TARGET_URL="${LOCAL_URL}" \
    grafana/k6:latest run "/tests/scenarios/${SCENARIO}.js"
  exit 0
fi

# ------------------------------------------------------------------------------
# Mode 2: Remote Ephemeral Staging Load Generation (DigitalOcean)
# ------------------------------------------------------------------------------
if [[ "$DRY_RUN" == "false" ]]; then
  log_info "Verifying DigitalOcean CLI prerequisites..."
  if ! command -v doctl &>/dev/null; then
    log_error "doctl is not installed. Please install doctl to run cloud load tests."
    exit 1
  fi

  if ! doctl account get &>/dev/null; then
    log_error "doctl is not authenticated. Please run: doctl auth init"
    exit 1
  fi
fi

log_info "Discovering active staging droplet..."
STAGING_DROPLET_JSON=$(doctl compute droplet list --tag-name "alldare-staging-core" --format ID,Name,PublicIPv4,PrivateIPv4,Status --no-header 2>/dev/null | head -n 1 || true)

if [[ -z "$STAGING_DROPLET_JSON" && "$DRY_RUN" == "false" ]]; then
  # Fallback to phase0 droplet tag
  STAGING_DROPLET_JSON=$(doctl compute droplet list --tag-name "alldare-staging-phase0" --format ID,Name,PublicIPv4,PrivateIPv4,Status --no-header 2>/dev/null | head -n 1 || true)
fi

if [[ -z "$STAGING_DROPLET_JSON" && "$DRY_RUN" == "false" ]]; then
  log_error "No active staging droplet found. Spin up staging first via: ./alldare staging up"
  exit 1
fi

CORE_PUBLIC_IP=$(echo "$STAGING_DROPLET_JSON" | awk '{print $3}')
if [[ -z "$CORE_PUBLIC_IP" && "$DRY_RUN" == "true" ]]; then
  CORE_PUBLIC_IP="198.51.100.42"
fi

if [[ "$TARGET_MODE" == "cloudflare" ]]; then
  TARGET_URL="https://staging-phase0.alldare.net"
  HOST_HEADER=""
  log_info "Targeting via Cloudflare Edge CDN: ${TARGET_URL}"
else
  TARGET_URL="http://${CORE_PUBLIC_IP}"
  HOST_HEADER="staging-phase0.alldare.net"
  log_info "Targeting Direct Ingress Gateway: ${TARGET_URL} (Host: ${HOST_HEADER})"
fi

# Locate VPC UUID
VPC_UUID=$(doctl vpcs list --format ID,Name --no-header 2>/dev/null | grep "$DO_VPC_NAME" | awk '{print $1}' || true)
if [[ -z "$VPC_UUID" && "$DRY_RUN" == "false" ]]; then
  log_error "Could not locate VPC '${DO_VPC_NAME}' in region '${DO_REGION}'."
  exit 1
fi

TIMESTAMP=$(date +%s)
GEN_DROPLET_NAME="alldare-load-gen-${TIMESTAMP}"

echo -e "\n${CLR_CYAN}${CLR_BOLD}===================================================================${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}  Alldare Platform — Ephemeral Staging k6 Load Test               ${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}===================================================================${CLR_RESET}"
log_info "Generator Node:   ${GEN_DROPLET_NAME} (${GEN_SIZE} in ${DO_REGION})"
log_info "Target Endpoint:  ${TARGET_URL}"
log_info "Selected Scenario:${SCENARIO}.js"
echo -e "${CLR_CYAN}-------------------------------------------------------------------${CLR_RESET}\n"

if [[ "$DRY_RUN" == "true" ]]; then
  log_info "[DRY-RUN] Would provision generator droplet: ${GEN_DROPLET_NAME}"
  log_info "[DRY-RUN] Would upload ${LOAD_TESTS_DIR} and execute k6 in Docker"
  log_info "[DRY-RUN] Would download reports to tests/load/reports/ and destroy droplet"
  exit 0
fi

# Provision ephemeral generator droplet with Docker pre-installed
log_info "Spinning up ephemeral generator droplet in ${DO_REGION}..."
CREATE_OUTPUT=$(doctl compute droplet create "$GEN_DROPLET_NAME" \
  --region "$DO_REGION" \
  --size "$GEN_SIZE" \
  --image "docker-20-04" \
  --vpc-uuid "$VPC_UUID" \
  --tag-names "alldare-load-generator,ephemeral" \
  --wait \
  --format ID,PublicIPv4 \
  --no-header)

GEN_DROPLET_ID=$(echo "$CREATE_OUTPUT" | awk '{print $1}')
GEN_PUBLIC_IP=$(echo "$CREATE_OUTPUT" | awk '{print $2}')
log_success "Generator droplet provisioned! ID: ${GEN_DROPLET_ID}, Public IP: ${GEN_PUBLIC_IP}"

# Wait for SSH availability
log_info "Waiting for SSH availability on ${GEN_PUBLIC_IP}..."
SSH_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 -o BatchMode=yes)
MAX_RETRIES=30
RETRY=0
while ! ssh "${SSH_OPTS[@]}" "root@${GEN_PUBLIC_IP}" "echo ready" &>/dev/null; do
  RETRY=$((RETRY + 1))
  if [[ $RETRY -ge $MAX_RETRIES ]]; then
    log_error "Timed out waiting for SSH on generator droplet."
    exit 1
  fi
  sleep 5
done
log_success "SSH connection established."

# Upload test scripts to generator droplet
log_info "Transferring k6 test scripts to generator droplet..."
ssh "${SSH_OPTS[@]}" "root@${GEN_PUBLIC_IP}" "mkdir -p /root/load/reports"
scp "${SSH_OPTS[@]}" -r "${LOAD_TESTS_DIR}"/* "root@${GEN_PUBLIC_IP}:/root/load/"

# Execute k6 load test inside Docker on the generator droplet
log_info "Executing k6 scenario: ${SCENARIO}.js..."
SET_HOST_OPT=""
if [[ -n "$HOST_HEADER" ]]; then
  SET_HOST_OPT="-e TARGET_HOST_HEADER=${HOST_HEADER}"
fi

ssh "${SSH_OPTS[@]}" "root@${GEN_PUBLIC_IP}" \
  "docker run --rm -i \
    -v /root/load:/tests \
    -e TARGET_URL='${TARGET_URL}' \
    ${SET_HOST_OPT} \
    grafana/k6:latest run /tests/scenarios/${SCENARIO}.js" || TEST_FAILED=true

# Download test reports back to local machine
mkdir -p "${LOAD_TESTS_DIR}/reports"
log_info "Downloading performance reports to tests/load/reports/..."
scp "${SSH_OPTS[@]}" -r "root@${GEN_PUBLIC_IP}:/root/load/reports/*" "${LOAD_TESTS_DIR}/reports/" 2>/dev/null || true

if [[ -f "${LOAD_TESTS_DIR}/reports/k6-report.html" ]]; then
  log_success "HTML Report generated: ${LOAD_TESTS_DIR}/reports/k6-report.html"
fi

if [[ "${TEST_FAILED:-false}" == "true" ]]; then
  log_error "k6 load testing encountered threshold failures."
  exit 1
else
  log_success "k6 load testing completed successfully!"
  exit 0
fi
