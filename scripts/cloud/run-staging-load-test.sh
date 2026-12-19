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
TARGET_MODE="direct"                # direct (VPC Private IP), cloudflare (Edge CDN), or local
SCENARIO="stepped-streaming"        # stepped-streaming, rss-syndication, rate-limit-burst, social-feed-mixed
GEN_SIZE="${LOAD_GEN_SIZE:-s-2vcpu-4gb}"
GEN_IMAGE="${LOAD_GEN_IMAGE:-ubuntu-24-04-x64}"
DO_REGION="${DO_REGION:-nyc3}"
DO_VPC_NAME="${DO_VPC_NAME:-alldare-vpc-nyc3}"
STAGING_TAG="${STAGING_TAG:-alldare-staging}"
STAGING_API_DOMAIN="${STAGING_API_DOMAIN:-api-staging.alldare.online}"
STAGING_PODCASTS_DOMAIN="${STAGING_PODCASTS_DOMAIN:-podcasts-staging.alldare.online}"
DRY_RUN=false
GEN_DROPLET_ID=""
GEN_DROPLET_NAME=""
RESOURCE_SAMPLER_PID=""

show_help() {
  echo -e "${CLR_BOLD}Alldare Platform — Ephemeral Staging k6 Load Testing Orchestrator${CLR_RESET}

${CLR_BOLD}Usage:${CLR_RESET}
  ./run-staging-load-test.sh [options]

${CLR_BOLD}Options:${CLR_RESET}
  --target <mode>       Target mode: 'direct' (default: private VPC IP inside ${DO_VPC_NAME}),
                        'cloudflare' (via Cloudflare edge), or 'local' (local Docker)
  --scenario <name>     k6 scenario: 'stepped-streaming' (default), 'all',
                        'rss-syndication', 'rate-limit-burst', or 'social-feed-mixed'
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
ALL_SCENARIOS=("rss-syndication" "rate-limit-burst" "social-feed-mixed" "stepped-streaming")

if [[ "$SCENARIO" == "all" ]]; then
  SCENARIOS_TO_RUN=("${ALL_SCENARIOS[@]}")
else
  SCENARIO_FILE="${LOAD_TESTS_DIR}/scenarios/${SCENARIO}.js"
  if [[ ! -f "$SCENARIO_FILE" ]]; then
    log_error "Scenario file not found: ${SCENARIO_FILE}"
    log_info "Available scenarios: all, stepped-streaming, rss-syndication, rate-limit-burst, social-feed-mixed"
    exit 1
  fi
  SCENARIOS_TO_RUN=("$SCENARIO")
fi

cleanup() {
  if [[ -n "${RESOURCE_SAMPLER_PID:-}" ]]; then
    kill "${RESOURCE_SAMPLER_PID}" 2>/dev/null || true
    wait "${RESOURCE_SAMPLER_PID}" 2>/dev/null || true
    RESOURCE_SAMPLER_PID=""
  fi
  if [[ -n "$GEN_DROPLET_ID" ]]; then
    log_info "Cleaning up ephemeral load generator droplet (ID: ${GEN_DROPLET_ID})..."
    doctl compute droplet delete "$GEN_DROPLET_ID" --force 2>/dev/null || true
    log_success "Ephemeral load generator droplet destroyed."
  fi
}
trap cleanup EXIT INT TERM

# Build optional k6 environment flags (auth token & explicit fixture IDs)
K6_ENV_ARGS=()
if [[ -n "${AUTH_BEARER_TOKEN:-${STAGING_AUTH_TOKEN_A:-}}" ]]; then
  K6_ENV_ARGS+=(-e "AUTH_BEARER_TOKEN=${AUTH_BEARER_TOKEN:-${STAGING_AUTH_TOKEN_A}}")
fi
if [[ -n "${PODCAST_SHOW_SLUG:-}" ]]; then
  K6_ENV_ARGS+=(-e "PODCAST_SHOW_SLUG=${PODCAST_SHOW_SLUG}")
fi
if [[ -n "${PODCAST_SHOW_ID:-}" ]]; then
  K6_ENV_ARGS+=(-e "PODCAST_SHOW_ID=${PODCAST_SHOW_ID}")
fi
if [[ -n "${PODCAST_EPISODE_ID:-}" ]]; then
  K6_ENV_ARGS+=(-e "PODCAST_EPISODE_ID=${PODCAST_EPISODE_ID}")
fi

# ------------------------------------------------------------------------------
# Mode 1: Local Docker Execution (For testing & development)
# ------------------------------------------------------------------------------
if [[ "$TARGET_MODE" == "local" ]]; then
  mkdir -p "${LOAD_TESTS_DIR}/reports"
  LOCAL_URL="${TARGET_URL:-http://localhost:8080}"
  LOCAL_API_URL="${API_URL:-${LOCAL_URL}}"
  LOCAL_FAIL=false
  for current_scenario in "${SCENARIOS_TO_RUN[@]}"; do
    log_info "Running k6 scenario '${current_scenario}' locally via Docker..."
    if [[ "$current_scenario" == "social-feed-mixed" ]]; then
      LOCAL_HOST_HEADER="${TARGET_HOST_HEADER:-api.alldare.local}"
    else
      LOCAL_HOST_HEADER="${TARGET_HOST_HEADER:-podcasts.alldare.local}"
    fi
    docker run --rm -i \
      --network host \
      -v "${LOAD_TESTS_DIR}:/tests" \
      -w /tests \
      -e TARGET_URL="${LOCAL_URL}" \
      -e TARGET_HOST_HEADER="${LOCAL_HOST_HEADER}" \
      -e API_URL="${LOCAL_API_URL}" \
      -e API_HOST_HEADER="${API_HOST_HEADER:-api.alldare.local}" \
      "${K6_ENV_ARGS[@]}" \
      grafana/k6:latest run "/tests/scenarios/${current_scenario}.js" || LOCAL_FAIL=true
    cp -f "${LOAD_TESTS_DIR}/reports/k6-report.html" "${LOAD_TESTS_DIR}/reports/${current_scenario}-report.html" 2>/dev/null || true
    cp -f "${LOAD_TESTS_DIR}/reports/k6-metrics.json" "${LOAD_TESTS_DIR}/reports/${current_scenario}-metrics.json" 2>/dev/null || true
  done
  [[ "$LOCAL_FAIL" == "true" ]] && exit 1 || exit 0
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
STAGING_DROPLET_ROW=""
if [[ "$DRY_RUN" == "false" ]]; then
  for candidate_tag in "$STAGING_TAG" "alldare-staging-core" "alldare-staging-phase0"; do
    STAGING_DROPLET_ROW=$(doctl compute droplet list --tag-name "$candidate_tag" --format ID,Name,PublicIPv4,PrivateIPv4,Status --no-header 2>/dev/null | head -n 1 || true)
    if [[ -n "$STAGING_DROPLET_ROW" ]]; then
      break
    fi
  done

  if [[ -z "$STAGING_DROPLET_ROW" ]]; then
    log_error "No active staging droplet found. Spin up staging first via: ./alldare staging up"
    exit 1
  fi
fi

CORE_PUBLIC_IP=$(echo "$STAGING_DROPLET_ROW" | awk '{print $3}')
CORE_PRIVATE_IP=$(echo "$STAGING_DROPLET_ROW" | awk '{print $4}')
if [[ "$DRY_RUN" == "true" ]]; then
  CORE_PUBLIC_IP="${CORE_PUBLIC_IP:-198.51.100.42}"
  CORE_PRIVATE_IP="${CORE_PRIVATE_IP:-10.108.0.2}"
fi

resolve_scenario_routing() {
  local scen="$1"
  if [[ "$scen" == "social-feed-mixed" ]]; then
    if [[ "$TARGET_MODE" == "cloudflare" ]]; then
      TARGET_URL="https://${STAGING_API_DOMAIN}"
      HOST_HEADER=""
      API_URL="https://${STAGING_API_DOMAIN}"
      API_HOST_HEADER=""
    else
      TARGET_URL="https://${CORE_PRIVATE_IP}"
      HOST_HEADER="${STAGING_API_DOMAIN}"
      API_URL="https://${CORE_PRIVATE_IP}"
      API_HOST_HEADER="${STAGING_API_DOMAIN}"
    fi
  elif [[ "$TARGET_MODE" == "cloudflare" ]]; then
    TARGET_URL="https://${STAGING_PODCASTS_DOMAIN}"
    HOST_HEADER=""
    API_URL="https://${STAGING_API_DOMAIN}"
    API_HOST_HEADER=""
  else
    TARGET_URL="https://${CORE_PRIVATE_IP}"
    HOST_HEADER="${STAGING_PODCASTS_DOMAIN}"
    API_URL="https://${CORE_PRIVATE_IP}"
    API_HOST_HEADER="${STAGING_API_DOMAIN}"
  fi
}

resolve_scenario_routing "${SCENARIOS_TO_RUN[0]}"
log_info "Target Mode '${TARGET_MODE}': ${TARGET_URL}${HOST_HEADER:+ (Host: ${HOST_HEADER})}"

# Locate VPC UUID and SSH keys
VPC_UUID=""
SSH_KEYS=""
if [[ "$DRY_RUN" == "true" ]]; then
  VPC_UUID="mock-vpc-uuid-alldare-vpc-nyc3"
  SSH_KEYS="12345678"
else
  VPC_UUID=$(doctl vpcs list --format ID,Name --no-header 2>/dev/null | awk -v vpc="$DO_VPC_NAME" '$2 == vpc {print $1}' | head -n 1 || true)
  if [[ -z "$VPC_UUID" ]]; then
    VPC_UUID=$(doctl vpcs list --format ID,Region,Default --no-header 2>/dev/null | awk -v r="$DO_REGION" '$2 == r && $3 == "true" {print $1}' | head -n 1 || true)
  fi
  if [[ -z "$VPC_UUID" ]]; then
    log_error "Could not locate VPC '${DO_VPC_NAME}' in region '${DO_REGION}'."
    exit 1
  fi
  SSH_KEYS=$(doctl compute ssh-key list --format ID --no-header 2>/dev/null | tr '\n' ',' | sed 's/,$//' || true)
  if [[ -z "$SSH_KEYS" ]]; then
    log_error "No SSH keys registered in DigitalOcean account; required for keyless SSH onto generator droplet."
    exit 1
  fi
fi

TIMESTAMP=$(date +%s)
GEN_DROPLET_NAME="alldare-load-gen-${TIMESTAMP}"

echo -e "\n${CLR_CYAN}${CLR_BOLD}===================================================================${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}  Alldare Platform — Ephemeral Staging k6 Load Test               ${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}===================================================================${CLR_RESET}"
log_info "Generator Node:   ${GEN_DROPLET_NAME} (${GEN_SIZE}, ${GEN_IMAGE} in ${DO_REGION})"
log_info "VPC Attachment:   ${DO_VPC_NAME} (${VPC_UUID})"
log_info "Target Endpoint:  ${TARGET_URL}${HOST_HEADER:+ (Host: ${HOST_HEADER})}"
log_info "Selected Scenario:${SCENARIOS_TO_RUN[*]}"
echo -e "${CLR_CYAN}-------------------------------------------------------------------${CLR_RESET}\n"

if [[ "$DRY_RUN" == "true" ]]; then
  log_info "[DRY-RUN] Would provision generator droplet '${GEN_DROPLET_NAME}' with --vpc-uuid '${VPC_UUID}' --ssh-keys '${SSH_KEYS}'"
  log_info "[DRY-RUN] Would verify intra-VPC HTTPS ingress on Droplet A (${CORE_PRIVATE_IP})"
  for s in "${SCENARIOS_TO_RUN[@]}"; do
    resolve_scenario_routing "$s"
    log_info "[DRY-RUN] Would execute ${s}.js against ${TARGET_URL}${HOST_HEADER:+ (Host: ${HOST_HEADER})}"
  done
  log_info "[DRY-RUN] Would download reports to tests/load/reports/, inspect Droplet A container logs, and destroy droplet '${GEN_DROPLET_NAME}'"
  exit 0
fi

# Provision ephemeral generator droplet inside the same VPC with SSH keys
log_info "Spinning up ephemeral generator droplet in ${DO_REGION} (${DO_VPC_NAME})..."
CREATE_OUTPUT=$(doctl compute droplet create "$GEN_DROPLET_NAME" \
  --region "$DO_REGION" \
  --size "$GEN_SIZE" \
  --image "$GEN_IMAGE" \
  --vpc-uuid "$VPC_UUID" \
  --enable-monitoring \
  --ssh-keys "$SSH_KEYS" \
  --tag-names "alldare-load-generator,ephemeral" \
  --wait \
  --format ID,PublicIPv4,PrivateIPv4 \
  --no-header)

GEN_DROPLET_ID=$(echo "$CREATE_OUTPUT" | awk '{print $1}')
GEN_PUBLIC_IP=$(echo "$CREATE_OUTPUT" | awk '{print $2}')
GEN_PRIVATE_IP=$(echo "$CREATE_OUTPUT" | awk '{print $3}')
log_success "Generator droplet provisioned! ID: ${GEN_DROPLET_ID}, Public IP: ${GEN_PUBLIC_IP}, VPC IP: ${GEN_PRIVATE_IP}"

SSH_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 -o BatchMode=yes)

# Ensure Droplet A UFW allows intra-VPC HTTP/HTTPS from generator private IP if UFW is active
if [[ "$TARGET_MODE" == "direct" && -n "$CORE_PUBLIC_IP" && -n "$GEN_PRIVATE_IP" ]]; then
  log_info "Ensuring Droplet A UFW permits intra-VPC ingress from ${GEN_PRIVATE_IP}..."
  ssh "${SSH_OPTS[@]}" "root@${CORE_PUBLIC_IP}" \
    "if command -v ufw >/dev/null 2>&1 && ufw status | grep -q 'Status: active'; then ufw allow proto tcp from ${GEN_PRIVATE_IP} to any port 80 comment 'Ephemeral k6 VPC HTTP' >/dev/null && ufw allow proto tcp from ${GEN_PRIVATE_IP} to any port 443 comment 'Ephemeral k6 VPC HTTPS' >/dev/null; fi" || true
fi

# Wait for SSH availability on generator droplet
log_info "Waiting for SSH availability on ${GEN_PUBLIC_IP}..."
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

# Ensure Docker runtime is installed on generator droplet
log_info "Ensuring Docker runtime is ready on generator droplet..."
ssh "${SSH_OPTS[@]}" "root@${GEN_PUBLIC_IP}" \
  "command -v docker >/dev/null 2>&1 || (export DEBIAN_FRONTEND=noninteractive && apt-get -o DPkg::Lock::Timeout=120 update -qq && apt-get -o DPkg::Lock::Timeout=120 install -y -qq docker.io >/dev/null)"

# Upload test scripts to generator droplet
log_info "Transferring k6 test scripts to generator droplet..."
ssh "${SSH_OPTS[@]}" "root@${GEN_PUBLIC_IP}" "mkdir -p /root/load/reports"
scp "${SSH_OPTS[@]}" -r "${LOAD_TESTS_DIR}"/* "root@${GEN_PUBLIC_IP}:/root/load/"
ssh "${SSH_OPTS[@]}" "root@${GEN_PUBLIC_IP}" "mkdir -p /root/load/reports && chmod -R 777 /root/load/reports"

# Execute k6 load scenario(s) inside Docker on the single generator droplet
mkdir -p "${LOAD_TESTS_DIR}/reports"
RESOURCE_LOG_FILE="${LOAD_TESTS_DIR}/reports/droplet-a-resources-${TIMESTAMP}.log"
if [[ -n "${CORE_PUBLIC_IP:-}" ]]; then
  log_info "Starting 15s Droplet A resource sampler (${CORE_PUBLIC_IP}) -> ${RESOURCE_LOG_FILE}..."
  (
    while true; do
      ssh "${SSH_OPTS[@]}" "root@${CORE_PUBLIC_IP}" \
        "echo \"=== \$(date -Iseconds) ===\"; uptime; free -m; grep -E 'eth0|eth1' /proc/net/dev || true; docker stats --no-stream --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}\t{{.NetIO}}\t{{.PIDs}}'" \
        >> "${RESOURCE_LOG_FILE}" 2>/dev/null || true
      sleep 15
    done
  ) &
  RESOURCE_SAMPLER_PID=$!
fi

LOAD_START_TS=$(date +%s)
TEST_FAILED=false
FAILED_SCENARIOS=()

for current_scenario in "${SCENARIOS_TO_RUN[@]}"; do
  resolve_scenario_routing "$current_scenario"
  log_info "Executing k6 scenario: ${current_scenario}.js -> ${TARGET_URL}${HOST_HEADER:+ (Host: ${HOST_HEADER})}..."

  REMOTE_ENV_FLAGS="-e TARGET_URL='${TARGET_URL}' -e API_URL='${API_URL}'"
  if [[ -n "$HOST_HEADER" ]]; then
    REMOTE_ENV_FLAGS+=" -e TARGET_HOST_HEADER='${HOST_HEADER}'"
  fi
  if [[ -n "$API_HOST_HEADER" ]]; then
    REMOTE_ENV_FLAGS+=" -e API_HOST_HEADER='${API_HOST_HEADER}'"
  fi
  if [[ -n "${AUTH_BEARER_TOKEN:-${STAGING_AUTH_TOKEN_A:-}}" ]]; then
    REMOTE_ENV_FLAGS+=" -e AUTH_BEARER_TOKEN='${AUTH_BEARER_TOKEN:-${STAGING_AUTH_TOKEN_A}}'"
  fi
  if [[ -n "${PODCAST_SHOW_SLUG:-}" ]]; then
    REMOTE_ENV_FLAGS+=" -e PODCAST_SHOW_SLUG='${PODCAST_SHOW_SLUG}'"
  fi
  if [[ -n "${PODCAST_SHOW_ID:-}" ]]; then
    REMOTE_ENV_FLAGS+=" -e PODCAST_SHOW_ID='${PODCAST_SHOW_ID}'"
  fi
  if [[ -n "${PODCAST_EPISODE_ID:-}" ]]; then
    REMOTE_ENV_FLAGS+=" -e PODCAST_EPISODE_ID='${PODCAST_EPISODE_ID}'"
  fi

  if ! ssh "${SSH_OPTS[@]}" "root@${GEN_PUBLIC_IP}" \
    "docker run --rm -i \
      -v /root/load:/tests \
      -w /tests \
      ${REMOTE_ENV_FLAGS} \
      grafana/k6:latest run /tests/scenarios/${current_scenario}.js"; then
    TEST_FAILED=true
    FAILED_SCENARIOS+=("$current_scenario")
  fi

  ssh "${SSH_OPTS[@]}" "root@${GEN_PUBLIC_IP}" \
    "cp -f /root/load/reports/k6-report.html /root/load/reports/${current_scenario}-report.html 2>/dev/null || true; \
     cp -f /root/load/reports/k6-metrics.json /root/load/reports/${current_scenario}-metrics.json 2>/dev/null || true"
done

if [[ -n "${RESOURCE_SAMPLER_PID:-}" ]]; then
  kill "${RESOURCE_SAMPLER_PID}" 2>/dev/null || true
  wait "${RESOURCE_SAMPLER_PID}" 2>/dev/null || true
  RESOURCE_SAMPLER_PID=""
  if [[ -s "${RESOURCE_LOG_FILE}" ]]; then
    log_success "Saved Droplet A resource samples to: ${RESOURCE_LOG_FILE}"
  fi
fi

# Download test reports back to local machine
mkdir -p "${LOAD_TESTS_DIR}/reports"
log_info "Downloading performance reports to tests/load/reports/..."
scp "${SSH_OPTS[@]}" -r "root@${GEN_PUBLIC_IP}:/root/load/reports/*" "${LOAD_TESTS_DIR}/reports/" 2>/dev/null || true

if [[ -f "${LOAD_TESTS_DIR}/reports/k6-report.html" ]]; then
  log_success "Reports downloaded to: ${LOAD_TESTS_DIR}/reports/"
fi

# Capture Droplet A container logs before any droplet teardown so 5xx/latency anomalies can be diagnosed
if [[ -n "${CORE_PUBLIC_IP:-}" ]]; then
  STAGING_LOG_FILE="${LOAD_TESTS_DIR}/reports/staging-container-logs-${TIMESTAMP}.log"
  log_info "Capturing Droplet A container logs (${CORE_PUBLIC_IP}) to ${STAGING_LOG_FILE}..."
  if ssh "${SSH_OPTS[@]}" "root@${CORE_PUBLIC_IP}" \
    "for c in alldare-gateway-staging alldare-podcasts-staging alldare-api-staging alldare-auth-staging alldare-ads-staging; do
       if docker ps -a --format '{{.Names}}' | grep -qx \"\$c\"; then
         echo \"===== \$c (last 15m, tail 400) =====\"
         docker logs --since 15m --tail 400 \"\$c\" 2>&1 || true
       fi
     done" > "${STAGING_LOG_FILE}" 2>/dev/null; then
    log_success "Saved Droplet A container logs to: ${STAGING_LOG_FILE}"
    ERROR_SUMMARY=$(grep -E "ERROR|Exception|timed out|upstream prematurely closed|no live upstreams|\" (500|502|503|504) " "${STAGING_LOG_FILE}" | tail -n 30 || true)
    if [[ -n "$ERROR_SUMMARY" ]]; then
      log_warn "Detected error/5xx lines in Droplet A container logs:"
      echo "$ERROR_SUMMARY"
    else
      log_info "No ERROR/5xx lines detected in captured Droplet A container log window."
    fi
  else
    log_warn "Could not capture Droplet A container logs from ${CORE_PUBLIC_IP}."
  fi
fi

# Export Prometheus time-series metrics from Droplet B over the exact k6 test window
LOAD_END_TS=$(date +%s)
PROM_OUT_FILE="${LOAD_TESTS_DIR}/reports/prometheus-metrics-${TIMESTAMP}.json"
PROM_ERR_FILE="${LOAD_TESTS_DIR}/reports/prometheus-metrics-${TIMESTAMP}.err"
ADMIN_SSH_HOST="${ADMIN_INTERNAL_HOST:-alldare-admin-staging-node}"
ADMIN_TS_FALLBACK_NAME="${ADMIN_SSH_HOST}"
if command -v tailscale >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
  DISCOVERED_ADMIN_TS_IP=$(tailscale status --json 2>/dev/null \
    | jq -r '.Peer[]? | select((.HostName=="alldare-admin-staging-node" or .HostName=="alldare-admin-node") and .Online==true) | .TailscaleIPs[]? | select(test("^[0-9]+\\."))' 2>/dev/null \
    | head -n 1 || true)
  if [[ -n "${DISCOVERED_ADMIN_TS_IP}" ]]; then
    ADMIN_SSH_HOST="${DISCOVERED_ADMIN_TS_IP}"
  fi
fi

PROM_EXPORT_SCRIPT=$(cat <<'PROM_EOF'
set -euo pipefail
START_TS="$1"
END_TS="$2"
if ! docker ps --format '{{.Names}}' | grep -qx 'alldare-prometheus-staging'; then
  echo "Container 'alldare-prometheus-staging' is not running on $(hostname)." >&2
  exit 1
fi
query_prom() {
  local name="$1"
  local expr="$2"
  local encoded
  encoded=$(python3 -c "import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1], safe=''))" "$expr")
  printf '"%s":' "$name"
  docker exec alldare-prometheus-staging wget -qO- \
    "http://localhost:9090/api/v1/query_range?query=${encoded}&start=${START_TS}&end=${END_TS}&step=15s" || echo 'null'
}
printf '{'
query_prom "node_cpu_utilization" '1 - avg(rate(node_cpu_seconds_total{mode="idle"}[1m]))'; printf ','
query_prom "node_mem_used_ratio" '1 - (node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)'; printf ','
query_prom "container_cpu_cores" 'sum by (name) (rate(container_cpu_usage_seconds_total{name!=""}[1m]))'; printf ','
query_prom "container_mem_bytes" 'container_memory_working_set_bytes{name!=""}'; printf ','
query_prom "container_net_rx_bps" 'sum by (name) (rate(container_network_receive_bytes_total{name!=""}[1m]))'; printf ','
query_prom "container_net_tx_bps" 'sum by (name) (rate(container_network_transmit_bytes_total{name!=""}[1m]))'; printf ','
query_prom "jvm_process_cpu" 'process_cpu_usage{node="droplet-a"}'; printf ','
query_prom "hikari_active" 'hikaricp_connections_active{node="droplet-a"}'; printf ','
query_prom "hikari_pending" 'hikaricp_connections_pending{node="droplet-a"}'; printf ','
query_prom "pg_connections_by_state" 'sum by (state) (pg_stat_activity_count)'; printf ','
query_prom "pg_tx_rate" 'sum by (datname) (rate(pg_stat_database_xact_commit[1m]) + rate(pg_stat_database_xact_rollback[1m]))'; printf ','
query_prom "pg_cache_hit_ratio" 'sum(rate(pg_stat_database_blks_hit[1m])) / (sum(rate(pg_stat_database_blks_hit[1m])) + sum(rate(pg_stat_database_blks_read[1m])))'; printf ','
query_prom "pg_locks" 'sum by (mode) (pg_locks_count)'
printf '}\n'
PROM_EOF
)

ADMIN_SSH_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 -o ServerAliveInterval=5 -o ServerAliveCountMax=2 -o BatchMode=yes)
PROM_EXPORT_OK=false
log_info "Exporting Prometheus range metrics (${LOAD_START_TS}..${LOAD_END_TS}) from ${ADMIN_SSH_HOST}..."
if printf '%s\n' "${PROM_EXPORT_SCRIPT}" | timeout 30 ssh "${ADMIN_SSH_OPTS[@]}" "root@${ADMIN_SSH_HOST}" bash -s -- "${LOAD_START_TS}" "${LOAD_END_TS}" > "${PROM_OUT_FILE}" 2> "${PROM_ERR_FILE}"; then
  PROM_EXPORT_OK=true
elif command -v tailscale >/dev/null 2>&1; then
  log_info "Direct SSH to ${ADMIN_SSH_HOST} failed; retrying via 'tailscale ssh' (${ADMIN_TS_FALLBACK_NAME})..."
  if printf '%s\n' "${PROM_EXPORT_SCRIPT}" | timeout 30 tailscale ssh "root@${ADMIN_TS_FALLBACK_NAME}" bash -s -- "${LOAD_START_TS}" "${LOAD_END_TS}" > "${PROM_OUT_FILE}" 2>> "${PROM_ERR_FILE}"; then
    PROM_EXPORT_OK=true
  fi
fi

if [[ "${PROM_EXPORT_OK}" == "true" && -s "${PROM_OUT_FILE}" ]]; then
  rm -f "${PROM_ERR_FILE}"
  log_success "Saved Prometheus range metrics to: ${PROM_OUT_FILE}"
else
  PROM_ERR_MSG=$(tail -n 5 "${PROM_ERR_FILE}" 2>/dev/null | tr '\n' ' ' | sed 's/  */ /g' || true)
  rm -f "${PROM_OUT_FILE}" "${PROM_ERR_FILE}"
  log_warn "Could not export Prometheus range metrics from ${ADMIN_SSH_HOST}${PROM_ERR_MSG:+ (reason: ${PROM_ERR_MSG})}."
fi

if [[ "${TEST_FAILED}" == "true" ]]; then
  log_error "k6 load testing encountered threshold failures in: ${FAILED_SCENARIOS[*]}"
  exit 1
else
  log_success "All k6 load scenarios completed successfully (${SCENARIOS_TO_RUN[*]})!"
  exit 0
fi
