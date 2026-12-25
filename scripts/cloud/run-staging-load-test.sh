#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Ephemeral Staging k6 Load Testing Orchestrator
#
# Generates high-volume load against the DigitalOcean Staging environment from
# one ephemeral droplet (single-region VPC/direct or cloudflare) or multiple
# ephemeral droplets across regions (--target cloudflare --regions ...).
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
SCENARIO="stepped-streaming"        # stepped-streaming, rss-syndication, rate-limit-burst, social-feed-mixed, all
GEN_SIZE="${LOAD_GEN_SIZE:-s-2vcpu-4gb}"
GEN_IMAGE="${LOAD_GEN_IMAGE:-ubuntu-24-04-x64}"
DO_REGION="${DO_REGION:-nyc3}"
REGIONS_CSV=""
DO_VPC_NAME="${DO_VPC_NAME:-harborline-vpc-nyc3}"
STAGING_TAG="${STAGING_TAG:-harborline-staging}"
STAGING_API_DOMAIN="${STAGING_API_DOMAIN:-api-staging.harborline.social}"
STAGING_PODCASTS_DOMAIN="${STAGING_PODCASTS_DOMAIN:-podcasts-staging.harborline.social}"
SIMULATE_DISTINCT_LISTENERS=false
VU_SCALE_OVERRIDE=""
DRY_RUN=false

GEN_DROPLET_IDS=()
GEN_DROPLET_NAMES=()
GEN_PUBLIC_IPS=()
GEN_PRIVATE_IPS=()
GEN_REGIONS=()
RESOURCE_SAMPLER_PID=""
GEN_SAMPLER_PIDS=()

show_help() {
  echo -e "${CLR_BOLD}Harborline Platform — Ephemeral Staging k6 Load Testing Orchestrator${CLR_RESET}

${CLR_BOLD}Usage:${CLR_RESET}
  ./run-staging-load-test.sh [options]

${CLR_BOLD}Options:${CLR_RESET}
  --target <mode>        Target mode: 'direct' (default: private VPC IP inside ${DO_VPC_NAME}),
                         'cloudflare' (via Cloudflare edge), or 'local' (local Docker)
  --scenario <name>      k6 scenario: 'stepped-streaming' (default), 'all',
                         'rss-syndication', 'rate-limit-burst', 'social-feed-mixed', or 'large-media'
  --size <slug>          Generator droplet size (default: ${GEN_SIZE})
  --region <region>      Single generator datacenter region (default: ${DO_REGION})
  --regions <csv>        Comma-separated generator regions for multi-region cloudflare tests
                         (e.g. 'nyc3,sfo3,lon1,fra1'). Requires --target cloudflare for >1 region.
  --distinct-listeners   Give each VU a unique User-Agent so edge telemetry dedupe treats VUs
                         as distinct listeners instead of sharing one bucket per IP/UA.
  --vu-scale <num>       Multiplier applied to VU counts on each generator (default: 1/N when
                         using N>1 regions so total VUs stay unchanged; 1.0 for single region).
  --dry-run              Print orchestration steps without provisioning cloud resources
  --help, -h             Show this help screen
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
    --regions)
      REGIONS_CSV="$2"
      shift 2
      ;;
    --distinct-listeners)
      SIMULATE_DISTINCT_LISTENERS=true
      shift
      ;;
    --vu-scale)
      VU_SCALE_OVERRIDE="$2"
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

# Resolve & deduplicate generator regions
if [[ -n "$REGIONS_CSV" ]]; then
  IFS=',' read -r -a RAW_REGIONS <<< "$REGIONS_CSV"
  for r in "${RAW_REGIONS[@]}"; do
    trimmed="${r//[[:space:]]/}"
    [[ -z "$trimmed" ]] && continue
    duplicate=false
    for existing in "${GEN_REGIONS[@]:-}"; do
      if [[ "$existing" == "$trimmed" ]]; then
        duplicate=true
        break
      fi
    done
    if [[ "$duplicate" == "false" ]]; then
      GEN_REGIONS+=("$trimmed")
    fi
  done
else
  GEN_REGIONS=("$DO_REGION")
fi

NUM_REGIONS=${#GEN_REGIONS[@]}
if [[ "$NUM_REGIONS" -eq 0 ]]; then
  log_error "At least one generator region must be specified."
  exit 1
fi

if [[ "$TARGET_MODE" == "direct" && ( "$NUM_REGIONS" -gt 1 || "${GEN_REGIONS[0]}" != "$DO_REGION" ) ]]; then
  log_error "--regions with multiple or non-VPC regions requires '--target cloudflare' (VPC '${DO_VPC_NAME}' is only in '${DO_REGION}')."
  exit 1
fi

if [[ -n "$VU_SCALE_OVERRIDE" ]]; then
  if ! python3 -c "import sys; v=float(sys.argv[1]); assert v > 0" "$VU_SCALE_OVERRIDE" 2>/dev/null; then
    log_error "--vu-scale must be a positive number (got '${VU_SCALE_OVERRIDE}')."
    exit 1
  fi
  VU_SCALE="$VU_SCALE_OVERRIDE"
elif [[ "$NUM_REGIONS" -gt 1 ]]; then
  VU_SCALE=$(python3 -c "import sys; print(round(1.0 / int(sys.argv[1]), 4))" "$NUM_REGIONS")
else
  VU_SCALE="1"
fi

LOAD_TESTS_DIR="${ROOT_DIR}/tests/load"
ALL_SCENARIOS=("rss-syndication" "rate-limit-burst" "social-feed-mixed" "stepped-streaming")

if [[ "$SCENARIO" == "all" ]]; then
  SCENARIOS_TO_RUN=("${ALL_SCENARIOS[@]}")
else
  SCENARIO_FILE="${LOAD_TESTS_DIR}/scenarios/${SCENARIO}.js"
  if [[ ! -f "$SCENARIO_FILE" ]]; then
    log_error "Scenario file not found: ${SCENARIO_FILE}"
    log_info "Available scenarios: all, stepped-streaming, rss-syndication, rate-limit-burst, social-feed-mixed, large-media"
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
  for spid in "${GEN_SAMPLER_PIDS[@]:-}"; do
    [[ -z "$spid" ]] && continue
    kill "$spid" 2>/dev/null || true
    wait "$spid" 2>/dev/null || true
  done
  GEN_SAMPLER_PIDS=()

  for idx in "${!GEN_DROPLET_IDS[@]}"; do
    local did="${GEN_DROPLET_IDS[$idx]}"
    local dname="${GEN_DROPLET_NAMES[$idx]:-$did}"
    if [[ -n "$did" ]]; then
      log_info "Cleaning up ephemeral load generator droplet '${dname}' (ID: ${did})..."
      doctl compute droplet delete "$did" --force 2>/dev/null || true
      log_success "Ephemeral load generator droplet '${dname}' destroyed."
    fi
  done
  GEN_DROPLET_IDS=()
}
trap cleanup EXIT INT TERM

# Build optional k6 environment flags (auth token & explicit fixture IDs)
K6_ENV_ARGS=(-e "VU_SCALE=${VU_SCALE}")
if [[ "$SIMULATE_DISTINCT_LISTENERS" == "true" ]]; then
  K6_ENV_ARGS+=(-e "SIMULATE_DISTINCT_LISTENERS=true")
fi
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
      LOCAL_HOST_HEADER="${TARGET_HOST_HEADER:-api.harborline.local}"
    else
      LOCAL_HOST_HEADER="${TARGET_HOST_HEADER:-podcasts.harborline.local}"
    fi
    docker run --rm -i \
      --network host \
      -v "${LOAD_TESTS_DIR}:/tests" \
      -w /tests \
      -e TARGET_URL="${LOCAL_URL}" \
      -e TARGET_HOST_HEADER="${LOCAL_HOST_HEADER}" \
      -e API_URL="${LOCAL_API_URL}" \
      -e API_HOST_HEADER="${API_HOST_HEADER:-api.harborline.local}" \
      -e GENERATOR_REGION="local" \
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
  for candidate_tag in "$STAGING_TAG" "harborline-staging-core" "harborline-staging-phase0"; do
    STAGING_DROPLET_ROW=$(doctl compute droplet list --tag-name "$candidate_tag" --format ID,Name,PublicIPv4,PrivateIPv4,Status --no-header 2>/dev/null | head -n 1 || true)
    if [[ -n "$STAGING_DROPLET_ROW" ]]; then
      break
    fi
  done

  if [[ -z "$STAGING_DROPLET_ROW" ]]; then
    log_error "No active staging droplet found. Spin up staging first via: ./harborline staging up"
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

# Locate VPC UUID (for direct mode) and SSH keys
VPC_UUID=""
SSH_KEYS=""
if [[ "$DRY_RUN" == "true" ]]; then
  [[ "$TARGET_MODE" == "direct" ]] && VPC_UUID="mock-vpc-uuid-harborline-vpc-nyc3"
  SSH_KEYS="12345678"
else
  if [[ "$TARGET_MODE" == "direct" ]]; then
    VPC_UUID=$(doctl vpcs list --format ID,Name --no-header 2>/dev/null | awk -v vpc="$DO_VPC_NAME" '$2 == vpc {print $1}' | head -n 1 || true)
    if [[ -z "$VPC_UUID" ]]; then
      VPC_UUID=$(doctl vpcs list --format ID,Region,Default --no-header 2>/dev/null | awk -v r="$DO_REGION" '$2 == r && $3 == "true" {print $1}' | head -n 1 || true)
    fi
    if [[ -z "$VPC_UUID" ]]; then
      log_error "Could not locate VPC '${DO_VPC_NAME}' in region '${DO_REGION}'."
      exit 1
    fi
  fi
  SSH_KEYS=$(doctl compute ssh-key list --format ID --no-header 2>/dev/null | tr '\n' ',' | sed 's/,$//' || true)
  if [[ -z "$SSH_KEYS" ]]; then
    log_error "No SSH keys registered in DigitalOcean account; required for keyless SSH onto generator droplet(s)."
    exit 1
  fi
fi

TIMESTAMP=$(date +%s)

echo -e "\n${CLR_CYAN}${CLR_BOLD}===================================================================${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}  Harborline Platform — Ephemeral Staging k6 Load Test               ${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}===================================================================${CLR_RESET}"
log_info "Generator Regions:  ${GEN_REGIONS[*]} (${NUM_REGIONS}x ${GEN_SIZE}, ${GEN_IMAGE})"
log_info "VU Scale / Node:    ${VU_SCALE} (distinct listeners: ${SIMULATE_DISTINCT_LISTENERS})"
if [[ -n "$VPC_UUID" ]]; then
  log_info "VPC Attachment:     ${DO_VPC_NAME} (${VPC_UUID})"
fi
log_info "Target Endpoint:    ${TARGET_URL}${HOST_HEADER:+ (Host: ${HOST_HEADER})}"
log_info "Selected Scenarios: ${SCENARIOS_TO_RUN[*]}"
echo -e "${CLR_CYAN}-------------------------------------------------------------------${CLR_RESET}\n"

if [[ "$DRY_RUN" == "true" ]]; then
  for region in "${GEN_REGIONS[@]}"; do
    dname="harborline-load-gen-${region}-${TIMESTAMP}"
    if [[ -n "$VPC_UUID" ]]; then
      log_info "[DRY-RUN] Would provision '${dname}' (${GEN_SIZE}, ${region}) with --vpc-uuid '${VPC_UUID}' --ssh-keys '${SSH_KEYS}'"
    else
      log_info "[DRY-RUN] Would provision '${dname}' (${GEN_SIZE}, ${region}, public internet) with --ssh-keys '${SSH_KEYS}'"
    fi
    log_info "[DRY-RUN] Would sample generator CPU/RAM/NIC -> tests/load/reports/gen-${region}-resources-${TIMESTAMP}.log"
  done
  if [[ "$NUM_REGIONS" -gt 1 && ( -z "${PODCAST_SHOW_SLUG:-}" || -z "${PODCAST_EPISODE_ID:-}" ) ]]; then
    log_info "[DRY-RUN] Would seed shared podcast show/episode once via tests/load/lib/seed-show.js on primary generator (${GEN_REGIONS[0]})"
  fi
  for s in "${SCENARIOS_TO_RUN[@]}"; do
    resolve_scenario_routing "$s"
    if [[ "$s" == "rate-limit-burst" && "$NUM_REGIONS" -gt 1 ]]; then
      log_info "[DRY-RUN] Would execute ${s}.js on primary region ONLY (${GEN_REGIONS[0]}) -> ${TARGET_URL}"
    else
      log_info "[DRY-RUN] Would execute ${s}.js across [${GEN_REGIONS[*]}] (VU_SCALE=${VU_SCALE}) -> ${TARGET_URL}${HOST_HEADER:+ (Host: ${HOST_HEADER})}"
    fi
  done
  log_info "[DRY-RUN] Would download reports, capture Droplet A logs, print aggregated summary, and destroy all ${NUM_REGIONS} generator droplet(s)"
  exit 0
fi

SSH_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 -o BatchMode=yes)

# Provision ephemeral generator droplet(s)
for region in "${GEN_REGIONS[@]}"; do
  dname="harborline-load-gen-${region}-${TIMESTAMP}"
  CREATE_ARGS=(
    "$dname"
    --region "$region"
    --size "$GEN_SIZE"
    --image "$GEN_IMAGE"
    --enable-monitoring
    --ssh-keys "$SSH_KEYS"
    --tag-names "harborline-load-generator,ephemeral"
    --wait
    --format ID,PublicIPv4,PrivateIPv4
    --no-header
  )
  if [[ -n "$VPC_UUID" ]]; then
    CREATE_ARGS+=(--vpc-uuid "$VPC_UUID")
    log_info "Spinning up ephemeral generator droplet '${dname}' in ${region} (${DO_VPC_NAME})..."
  else
    log_info "Spinning up ephemeral generator droplet '${dname}' in ${region} (public Cloudflare target)..."
  fi

  CREATE_OUTPUT=$(doctl compute droplet create "${CREATE_ARGS[@]}")
  did=$(echo "$CREATE_OUTPUT" | awk '{print $1}')
  pub_ip=$(echo "$CREATE_OUTPUT" | awk '{print $2}')
  priv_ip=$(echo "$CREATE_OUTPUT" | awk '{print $3}')

  GEN_DROPLET_IDS+=("$did")
  GEN_DROPLET_NAMES+=("$dname")
  GEN_PUBLIC_IPS+=("$pub_ip")
  GEN_PRIVATE_IPS+=("$priv_ip")
  log_success "Provisioned '${dname}'! ID: ${did}, Public IP: ${pub_ip}${priv_ip:+, VPC IP: ${priv_ip}}"
done

# Ensure Droplet A UFW allows intra-VPC HTTP/HTTPS from primary generator private IP if direct mode
if [[ "$TARGET_MODE" == "direct" && -n "$CORE_PUBLIC_IP" && -n "${GEN_PRIVATE_IPS[0]:-}" ]]; then
  log_info "Ensuring Droplet A UFW permits intra-VPC ingress from ${GEN_PRIVATE_IPS[0]}..."
  ssh "${SSH_OPTS[@]}" "root@${CORE_PUBLIC_IP}" \
    "if command -v ufw >/dev/null 2>&1 && ufw status | grep -q 'Status: active'; then ufw allow proto tcp from ${GEN_PRIVATE_IPS[0]} to any port 80 comment 'Ephemeral k6 VPC HTTP' >/dev/null && ufw allow proto tcp from ${GEN_PRIVATE_IPS[0]} to any port 443 comment 'Ephemeral k6 VPC HTTPS' >/dev/null; fi" || true
fi

# Wait for SSH, install Docker, and upload test harness (excluding local reports/)
for idx in "${!GEN_PUBLIC_IPS[@]}"; do
  pub_ip="${GEN_PUBLIC_IPS[$idx]}"
  region="${GEN_REGIONS[$idx]}"
  log_info "Waiting for SSH availability on ${region} (${pub_ip})..."
  MAX_RETRIES=30
  RETRY=0
  while ! ssh "${SSH_OPTS[@]}" "root@${pub_ip}" "echo ready" &>/dev/null; do
    RETRY=$((RETRY + 1))
    if [[ $RETRY -ge $MAX_RETRIES ]]; then
      log_error "Timed out waiting for SSH on generator droplet ${region} (${pub_ip})."
      exit 1
    fi
    sleep 5
  done
  log_success "SSH connected to ${region} (${pub_ip})."

  log_info "Ensuring Docker runtime is ready on ${region}..."
  ssh "${SSH_OPTS[@]}" "root@${pub_ip}" \
    "command -v docker >/dev/null 2>&1 || (export DEBIAN_FRONTEND=noninteractive && apt-get -o DPkg::Lock::Timeout=120 update -qq && apt-get -o DPkg::Lock::Timeout=120 install -y -qq docker.io >/dev/null)"

  log_info "Transferring k6 test scripts to ${region}..."
  ssh "${SSH_OPTS[@]}" "root@${pub_ip}" "rm -rf /root/load && mkdir -p /root/load/reports && chmod -R 777 /root/load/reports"
  for item in scenarios lib fixtures package.json README.md; do
    if [[ -e "${LOAD_TESTS_DIR}/${item}" ]]; then
      scp "${SSH_OPTS[@]}" -r "${LOAD_TESTS_DIR}/${item}" "root@${pub_ip}:/root/load/" >/dev/null
    fi
  done
done

mkdir -p "${LOAD_TESTS_DIR}/reports"

# Seed a single shared podcast fixture when running across multiple regions
if [[ "$NUM_REGIONS" -gt 1 && ( -z "${PODCAST_SHOW_SLUG:-}" || -z "${PODCAST_EPISODE_ID:-}" ) ]]; then
  resolve_scenario_routing "stepped-streaming"
  log_info "Seeding shared podcast show/episode once on primary generator (${GEN_REGIONS[0]})..."
  SEED_ENV="-e TARGET_URL='${TARGET_URL}' -e API_URL='${API_URL}'"
  if [[ -n "${AUTH_BEARER_TOKEN:-${STAGING_AUTH_TOKEN_A:-}}" ]]; then
    SEED_ENV+=" -e AUTH_BEARER_TOKEN='${AUTH_BEARER_TOKEN:-${STAGING_AUTH_TOKEN_A}}'"
  fi
  SEED_OUT=$(ssh "${SSH_OPTS[@]}" "root@${GEN_PUBLIC_IPS[0]}" \
    "docker run --rm -i -v /root/load:/tests -w /tests ${SEED_ENV} grafana/k6:latest run --quiet /tests/lib/seed-show.js" 2>&1 || true)
  PODCAST_SHOW_SLUG=$(echo "$SEED_OUT" | sed -n 's/.*SEEDED_SHOW_SLUG=\([^" ]*\).*/\1/p' | tail -n 1 || true)
  PODCAST_SHOW_ID=$(echo "$SEED_OUT" | sed -n 's/.*SEEDED_SHOW_ID=\([^" ]*\).*/\1/p' | tail -n 1 || true)
  PODCAST_EPISODE_ID=$(echo "$SEED_OUT" | sed -n 's/.*SEEDED_EPISODE_ID=\([^" ]*\).*/\1/p' | tail -n 1 || true)
  if [[ -n "$PODCAST_SHOW_SLUG" && -n "$PODCAST_EPISODE_ID" ]]; then
    log_success "Shared fixture ready: slug=${PODCAST_SHOW_SLUG}, episodeId=${PODCAST_EPISODE_ID}"
  else
    log_warn "Could not parse shared seeded fixture output; generators will seed/discover independently."
    echo "$SEED_OUT" | tail -n 15
  fi
fi

# Start Droplet A resource sampler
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

# Start 10s resource sampler on every generator droplet
for idx in "${!GEN_PUBLIC_IPS[@]}"; do
  pub_ip="${GEN_PUBLIC_IPS[$idx]}"
  region="${GEN_REGIONS[$idx]}"
  glog="${LOAD_TESTS_DIR}/reports/gen-${region}-resources-${TIMESTAMP}.log"
  log_info "Starting 10s generator sampler (${region}, ${pub_ip}) -> ${glog}..."
  (
    while true; do
      ssh "${SSH_OPTS[@]}" "root@${pub_ip}" \
        "echo \"=== \$(date -Iseconds) ===\"; uptime; free -m; head -n 1 /proc/stat; grep -E 'eth0|eth1' /proc/net/dev || true" \
        >> "$glog" 2>/dev/null || true
      sleep 10
    done
  ) &
  GEN_SAMPLER_PIDS+=("$!")
done

build_remote_env_flags() {
  local region="$1"
  local flags="-e TARGET_URL='${TARGET_URL}' -e API_URL='${API_URL}' -e GENERATOR_REGION='${region}' -e VU_SCALE='${VU_SCALE}'"
  if [[ "$SIMULATE_DISTINCT_LISTENERS" == "true" ]]; then
    flags+=" -e SIMULATE_DISTINCT_LISTENERS='true'"
  fi
  if [[ -n "$HOST_HEADER" ]]; then
    flags+=" -e TARGET_HOST_HEADER='${HOST_HEADER}'"
  fi
  if [[ -n "$API_HOST_HEADER" ]]; then
    flags+=" -e API_HOST_HEADER='${API_HOST_HEADER}'"
  fi
  if [[ -n "${AUTH_BEARER_TOKEN:-${STAGING_AUTH_TOKEN_A:-}}" ]]; then
    flags+=" -e AUTH_BEARER_TOKEN='${AUTH_BEARER_TOKEN:-${STAGING_AUTH_TOKEN_A}}'"
  fi
  if [[ -n "${PODCAST_SHOW_SLUG:-}" ]]; then
    flags+=" -e PODCAST_SHOW_SLUG='${PODCAST_SHOW_SLUG}'"
  fi
  if [[ -n "${PODCAST_SHOW_ID:-}" ]]; then
    flags+=" -e PODCAST_SHOW_ID='${PODCAST_SHOW_ID}'"
  fi
  if [[ -n "${PODCAST_EPISODE_ID:-}" ]]; then
    flags+=" -e PODCAST_EPISODE_ID='${PODCAST_EPISODE_ID}'"
  fi
  echo "$flags"
}

LOAD_START_TS=$(date +%s)
TEST_FAILED=false
FAILED_SCENARIOS=()

for current_scenario in "${SCENARIOS_TO_RUN[@]}"; do
  resolve_scenario_routing "$current_scenario"

  if [[ "$NUM_REGIONS" -eq 1 || "$current_scenario" == "rate-limit-burst" ]]; then
    # Single-IP execution (always pinned to primary generator for rate-limit-burst)
    primary_ip="${GEN_PUBLIC_IPS[0]}"
    primary_region="${GEN_REGIONS[0]}"
    if [[ "$current_scenario" == "rate-limit-burst" && "$NUM_REGIONS" -gt 1 ]]; then
      log_info "Executing ${current_scenario}.js on primary region ONLY (${primary_region}) to test per-IP throttling..."
    else
      log_info "Executing k6 scenario: ${current_scenario}.js -> ${TARGET_URL}${HOST_HEADER:+ (Host: ${HOST_HEADER})}..."
    fi
    REMOTE_ENV_FLAGS=$(build_remote_env_flags "$primary_region")
    # Preserve full 100% burst rate on single-IP rate-limit-burst even in multi-region runs
    if [[ "$current_scenario" == "rate-limit-burst" ]]; then
      REMOTE_ENV_FLAGS+=" -e VU_SCALE='1'"
    fi
    if ! ssh "${SSH_OPTS[@]}" "root@${primary_ip}" \
      "docker run --rm -i \
        -v /root/load:/tests \
        -w /tests \
        ${REMOTE_ENV_FLAGS} \
        grafana/k6:latest run /tests/scenarios/${current_scenario}.js"; then
      TEST_FAILED=true
      FAILED_SCENARIOS+=("$current_scenario")
    fi
    ssh "${SSH_OPTS[@]}" "root@${primary_ip}" \
      "cp -f /root/load/reports/k6-report.html /root/load/reports/${current_scenario}-report.html 2>/dev/null || true; \
       cp -f /root/load/reports/k6-metrics.json /root/load/reports/${current_scenario}-metrics.json 2>/dev/null || true"
  else
    log_info "Executing ${current_scenario}.js in parallel across [${GEN_REGIONS[*]}] (VU_SCALE=${VU_SCALE}, distinct=${SIMULATE_DISTINCT_LISTENERS})..."
    SCEN_PIDS=()
    SCEN_LOGS=()
    for idx in "${!GEN_PUBLIC_IPS[@]}"; do
      pub_ip="${GEN_PUBLIC_IPS[$idx]}"
      region="${GEN_REGIONS[$idx]}"
      out_log="${LOAD_TESTS_DIR}/reports/${current_scenario}-${region}-stdout-${TIMESTAMP}.log"
      REMOTE_ENV_FLAGS=$(build_remote_env_flags "$region")
      (
        rc=0
        ssh "${SSH_OPTS[@]}" "root@${pub_ip}" \
          "docker run --rm -i \
            -v /root/load:/tests \
            -w /tests \
            ${REMOTE_ENV_FLAGS} \
            grafana/k6:latest run /tests/scenarios/${current_scenario}.js" > "$out_log" 2>&1 || rc=$?
        ssh "${SSH_OPTS[@]}" "root@${pub_ip}" \
          "cp -f /root/load/reports/k6-report.html /root/load/reports/${current_scenario}-${region}-report.html 2>/dev/null || true; \
           cp -f /root/load/reports/k6-metrics.json /root/load/reports/${current_scenario}-${region}-metrics.json 2>/dev/null || true" || true
        exit "$rc"
      ) &
      SCEN_PIDS+=("$!")
      SCEN_LOGS+=("$out_log")
    done

    SCEN_ANY_FAIL=false
    for idx in "${!SCEN_PIDS[@]}"; do
      region="${GEN_REGIONS[$idx]}"
      if wait "${SCEN_PIDS[$idx]}"; then
        log_success "Scenario '${current_scenario}' finished cleanly on ${region}."
      else
        log_warn "Scenario '${current_scenario}' failed thresholds/execution on ${region} (log: ${SCEN_LOGS[$idx]})."
        SCEN_ANY_FAIL=true
      fi
    done
    if [[ "$SCEN_ANY_FAIL" == "true" ]]; then
      TEST_FAILED=true
      FAILED_SCENARIOS+=("$current_scenario")
    fi
  fi
done

# Stop resource samplers
if [[ -n "${RESOURCE_SAMPLER_PID:-}" ]]; then
  kill "${RESOURCE_SAMPLER_PID}" 2>/dev/null || true
  wait "${RESOURCE_SAMPLER_PID}" 2>/dev/null || true
  RESOURCE_SAMPLER_PID=""
  if [[ -s "${RESOURCE_LOG_FILE}" ]]; then
    log_success "Saved Droplet A resource samples to: ${RESOURCE_LOG_FILE}"
  fi
fi
for spid in "${GEN_SAMPLER_PIDS[@]:-}"; do
  [[ -z "$spid" ]] && continue
  kill "$spid" 2>/dev/null || true
  wait "$spid" 2>/dev/null || true
done
GEN_SAMPLER_PIDS=()

# Download test reports back to local machine
log_info "Downloading performance reports to tests/load/reports/..."
for idx in "${!GEN_PUBLIC_IPS[@]}"; do
  pub_ip="${GEN_PUBLIC_IPS[$idx]}"
  scp "${SSH_OPTS[@]}" -r "root@${pub_ip}:/root/load/reports/*" "${LOAD_TESTS_DIR}/reports/" 2>/dev/null || true
done
log_success "Reports downloaded to: ${LOAD_TESTS_DIR}/reports/"

# Print aggregated multi-region & generator-resource summary
if command -v python3 >/dev/null 2>&1; then
  echo -e "\n${CLR_CYAN}${CLR_BOLD}=== Multi-Region & Generator Summary ===${CLR_RESET}"
  python3 - "${LOAD_TESTS_DIR}/reports" "${TIMESTAMP}" "${GEN_REGIONS[*]}" "${SCENARIOS_TO_RUN[*]}" <<'PY_EOF'
import json, os, re, sys
from datetime import datetime

reports_dir, ts, regions_s, scenarios_s = sys.argv[1:5]
regions = [r for r in regions_s.split() if r]
scenarios = [s for s in scenarios_s.split() if s]

def load_metrics(path):
    if not os.path.exists(path):
        return None
    with open(path, encoding="utf-8") as fh:
        return json.load(fh).get("metrics", {})

for scen in scenarios:
    entries = []
    if len(regions) == 1 or scen == "rate-limit-burst":
        m = load_metrics(os.path.join(reports_dir, f"{scen}-metrics.json"))
        if m:
            entries.append((regions[0], m))
    else:
        for r in regions:
            m = load_metrics(os.path.join(reports_dir, f"{scen}-{r}-metrics.json"))
            if m:
                entries.append((r, m))
    if not entries:
        continue
    print(f"\n[{scen}]")
    tot_reqs = tot_rate = tot_bytes = tot_bps = tot_fail = tot_chk_pass = tot_chk_fail = 0
    for r, m in entries:
        reqs = m.get("http_reqs", {}).get("values", {})
        rcnt = int(reqs.get("count", 0))
        rrate = float(reqs.get("rate", 0.0))
        dr = m.get("data_received", {}).get("values", {})
        bcnt = float(dr.get("count", 0.0))
        bps = float(dr.get("rate", 0.0))
        fl = int(m.get("http_req_failed", {}).get("values", {}).get("passes", 0))
        chk = m.get("checks", {}).get("values", {})
        cp = int(chk.get("passes", 0))
        cf = int(chk.get("fails", 0))
        tot_reqs += rcnt; tot_rate += rrate; tot_bytes += bcnt; tot_bps += bps
        tot_fail += fl; tot_chk_pass += cp; tot_chk_fail += cf
        meta = m.get("http_req_duration{type:metadata}", {}).get("values", {})
        strm = m.get("http_req_duration{type:stream}", {}).get("values", {})
        lm_start = m.get("http_req_duration{type:start}", {}).get("values", {})
        lm_seek = m.get("http_req_duration{type:mid_seek}", {}).get("values", {})
        lm_mb = m.get("http_req_duration{type:multi_mb}", {}).get("values", {})
        parts = [f"  {r:6s} reqs={rcnt:7d} ({rrate:6.1f}/s) data={bcnt/1e9:5.2f}GB ({bps/1e6:5.2f}MB/s) fail={fl}"]
        if meta:
            parts.append(f"meta(med={meta.get('med',0):.1f}ms p95={meta.get('p(95)',0):.1f}ms)")
        if strm:
            parts.append(f"stream(med={strm.get('med',0):.1f}ms p95={strm.get('p(95)',0):.1f}ms)")
        if lm_start:
            parts.append(f"start(p95={lm_start.get('p(95)',0):.1f}ms)")
        if lm_seek:
            parts.append(f"mid_seek(p95={lm_seek.get('p(95)',0):.1f}ms)")
        if lm_mb:
            parts.append(f"multi_mb(p95={lm_mb.get('p(95)',0):.1f}ms)")
        print(" ".join(parts))
    if len(entries) > 1:
        chk_tot = tot_chk_pass + tot_chk_fail
        chk_pct = (100.0 * tot_chk_pass / chk_tot) if chk_tot else 100.0
        print(f"  TOTAL  reqs={tot_reqs:7d} ({tot_rate:6.1f}/s) data={tot_bytes/1e9:5.2f}GB ({tot_bps/1e6:5.2f}MB/s) fail={tot_fail} checks={chk_pct:.2f}%")

print("\n[Generator Resources]")
for r in regions:
    gpath = os.path.join(reports_dir, f"gen-{r}-resources-{ts}.log")
    if not os.path.exists(gpath):
        continue
    raw = open(gpath, encoding="utf-8", errors="ignore").read()
    blocks = re.split(r"=== ([^=]+) ===", raw)
    prev_cpu = None
    prev_net = None
    prev_t = None
    max_cpu = 0.0
    max_rx_mbps = 0.0
    max_tx_mbps = 0.0
    loads = [float(x) for x in re.findall(r"load average:\s*([0-9.]+)", raw)]
    for i in range(1, len(blocks) - 1, 2):
        ts_str = blocks[i].strip()
        body = blocks[i + 1]
        try:
            t = datetime.fromisoformat(ts_str).timestamp()
        except ValueError:
            continue
        cm = re.search(r"^cpu\s+([0-9 ]+)", body, re.M)
        if cm:
            vals = [int(x) for x in cm.group(1).split()]
            idle = vals[3] + (vals[4] if len(vals) > 4 else 0)
            total = sum(vals)
            if prev_cpu:
                dt = total - prev_cpu[1]
                if dt > 0:
                    max_cpu = max(max_cpu, 100.0 * (1.0 - (idle - prev_cpu[0]) / dt))
            prev_cpu = (idle, total)
        rx_sum = tx_sum = 0
        for nm in re.finditer(r"^\s*eth[01]:\s*(\d+)(?:\s+\d+){7}\s+(\d+)", body, re.M):
            rx_sum += int(nm.group(1))
            tx_sum += int(nm.group(2))
        if prev_net and prev_t and t > prev_t:
            dt = t - prev_t
            max_rx_mbps = max(max_rx_mbps, ((rx_sum - prev_net[0]) * 8) / (dt * 1e6))
            max_tx_mbps = max(max_tx_mbps, ((tx_sum - prev_net[1]) * 8) / (dt * 1e6))
        prev_net = (rx_sum, tx_sum)
        prev_t = t
    max_load = max(loads) if loads else 0.0
    print(f"  {r:6s} peak_cpu={max_cpu:5.1f}%  peak_load1={max_load:4.2f}  peak_rx={max_rx_mbps:6.1f}Mbps  peak_tx={max_tx_mbps:5.1f}Mbps")
PY_EOF
fi

# Capture Droplet A container logs before any droplet teardown so 5xx/latency anomalies can be diagnosed
if [[ -n "${CORE_PUBLIC_IP:-}" ]]; then
  STAGING_LOG_FILE="${LOAD_TESTS_DIR}/reports/staging-container-logs-${TIMESTAMP}.log"
  log_info "Capturing Droplet A container logs (${CORE_PUBLIC_IP}) to ${STAGING_LOG_FILE}..."
  if ssh "${SSH_OPTS[@]}" "root@${CORE_PUBLIC_IP}" \
    "for c in harborline-gateway-staging harborline-podcasts-staging harborline-api-staging harborline-auth-staging harborline-ads-staging; do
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
ADMIN_SSH_HOST="${ADMIN_INTERNAL_HOST:-harborline-admin-staging-node}"
ADMIN_TS_FALLBACK_NAME="${ADMIN_SSH_HOST}"
if command -v tailscale >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
  DISCOVERED_ADMIN_TS_IP=$(tailscale status --json 2>/dev/null \
    | jq -r '.Peer[]? | select((.HostName=="harborline-admin-staging-node" or .HostName=="harborline-admin-node") and .Online==true) | .TailscaleIPs[]? | select(test("^[0-9]+\\."))' 2>/dev/null \
    | head -n 1 || true)
  if [[ -n "${DISCOVERED_ADMIN_TS_IP}" ]]; then
    ADMIN_SSH_HOST="${DISCOVERED_ADMIN_TS_IP}"
  fi
fi

PROM_EXPORT_SCRIPT=$(cat <<'PROM_EOF'
set -euo pipefail
START_TS="$1"
END_TS="$2"
if ! docker ps --format '{{.Names}}' | grep -qx 'harborline-prometheus-staging'; then
  echo "Container 'harborline-prometheus-staging' is not running on $(hostname)." >&2
  exit 1
fi
query_prom() {
  local name="$1"
  local expr="$2"
  local encoded
  encoded=$(python3 -c "import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1], safe=''))" "$expr")
  printf '"%s":' "$name"
  docker exec harborline-prometheus-staging wget -qO- \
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
