#!/usr/bin/env bash
# ==============================================================================
# Alldare Platform — Ephemeral Staging Lifecycle Manager
# ==============================================================================
# Automates the Ephemeral Staging Strategy (Snapshot & Destroy) defined in:
# docs/operations/ephemeral_staging_runbook.md
#
# Commands:
#   up / spin-up       Launch staging Droplet from latest golden snapshot,
#                      update DNS, deploy master trunk, and verify health.
#   down / teardown    Optional new golden snapshot capture, snapshot pruning,
#                      and droplet destruction to stop compute billing.
#   status             Show active staging Droplet state, IP, DNS, and snapshots.
#   test               Execute automated smoke test suite against staging node.
#   setup              One-time initial golden snapshot creation from scratch.
#   help               Display detailed command usage and options.
#
# Options:
#   --dry-run          Print all actions and commands without executing state changes.
#   --size <size>      Droplet size (default: s-4vcpu-8gb, or s-2vcpu-4gb).
#   --region <region>  DO region (default: nyc3).
#   --vpc <name>       DO VPC name (default: alldare-vpc-nyc3).
#   --snapshot <name>  Explicit snapshot name or ID to boot from.
#   --save-snapshot    Capture an updated snapshot before teardown.
#   --prune <count>    Retain only the N most recent golden snapshots (default: 2).
#   --yes / -y         Auto-approve destructive actions (no confirmation prompt).
#   --help / -h        Show help message.
# ==============================================================================

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT_DIR="$(cd -- "${SCRIPT_DIR}/.." && pwd -P)"

# Optional local operator configuration (.env.cloud or .env)
if [[ -f "${ROOT_DIR}/.env.cloud" ]]; then
  # shellcheck source=/dev/null
  set -a && source "${ROOT_DIR}/.env.cloud" && set +a
elif [[ -f "${ROOT_DIR}/.env" ]]; then
  # shellcheck source=/dev/null
  set -a && source "${ROOT_DIR}/.env" && set +a
fi

# Color codes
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

# Configuration Defaults (overridable via environment)
STAGING_DROPLET_NAME="${STAGING_DROPLET_NAME:-alldare-staging}"
STAGING_TAG="${STAGING_TAG:-alldare-staging}"
SNAPSHOT_PREFIX="${SNAPSHOT_PREFIX:-alldare-staging-golden-}"
DO_REGION="${DO_REGION:-nyc3}"
DO_VPC_NAME="${DO_VPC_NAME:-alldare-vpc-nyc3}"
STAGING_SIZE="${STAGING_SIZE:-s-4vcpu-8gb}"
STAGING_DOMAIN="${STAGING_DOMAIN:-staging.alldare.online}"
STAGING_API_DOMAIN="${STAGING_API_DOMAIN:-api-staging.alldare.online}"
STAGING_MEDIA_DOMAIN="${STAGING_MEDIA_DOMAIN:-media-staging.alldare.online}"
STAGING_CDN_DOMAIN="${STAGING_CDN_DOMAIN:-cdn-staging.alldare.online}"
STAGING_PODCASTS_DOMAIN="${STAGING_PODCASTS_DOMAIN:-podcasts-staging.alldare.online}"
CLOUDFLARE_API_TOKEN="${CLOUDFLARE_API_TOKEN:-}"
CLOUDFLARE_ZONE_ID="${CLOUDFLARE_ZONE_ID:-}"
HEALTH_TIMEOUT_SECS="${HEALTH_TIMEOUT_SECS:-180}"
HEALTH_INTERVAL_SECS="${HEALTH_INTERVAL_SECS:-5}"
SSH_USER="${SSH_USER:-root}"

# Runtime Flags
DRY_RUN=false
AUTO_APPROVE=false
SAVE_SNAPSHOT=false
PRUNE_COUNT=2
SNAPSHOT_OVERRIDE=""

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

log_cmd() {
  printf "${CYAN}[EXEC]${NC} %s\n" "$*"
}

check_prerequisites() {
  local missing=()
  for cmd in doctl jq curl ssh; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      missing+=("$cmd")
    fi
  done

  if [[ ${#missing[@]} -gt 0 ]]; then
    if [[ "$DRY_RUN" == "true" ]]; then
      log_warn "Missing tools for live execution (allowed in dry-run): ${missing[*]}"
    else
      log_error "Missing required CLI tool(s): ${missing[*]}"
      log_info "Please install required tools before running: sudo apt install jq curl openssh-client && snap install doctl"
      exit 1
    fi
  fi

  if [[ "$DRY_RUN" != "true" ]]; then
    if ! doctl account get >/dev/null 2>&1; then
      log_error "doctl is not authenticated. Please run: doctl auth init"
      exit 1
    fi
  fi
}

get_active_staging_droplet() {
  if [[ "$DRY_RUN" == "true" ]]; then
    echo ""
    return 0
  fi
  doctl compute droplet list --tag-name "$STAGING_TAG" --format ID,Name,PublicIPv4,Status,SizeSlug --no-header 2>/dev/null | head -n 1 || true
}

get_vpc_uuid() {
  if [[ "$DRY_RUN" == "true" ]]; then
    echo "mock-vpc-uuid-alldare-vpc-nyc3"
    return 0
  fi
  local vpc_id
  vpc_id=$(doctl vpcs list --format ID,Name --no-header 2>/dev/null | awk -v vpc="$DO_VPC_NAME" '$2 == vpc {print $1}' | head -n 1 || true)
  if [[ -z "$vpc_id" ]]; then
    log_error "Could not locate VPC with name '${DO_VPC_NAME}' in region '${DO_REGION}'."
    exit 1
  fi
  echo "$vpc_id"
}

get_latest_golden_snapshot() {
  if [[ -n "$SNAPSHOT_OVERRIDE" ]]; then
    echo "$SNAPSHOT_OVERRIDE"
    return 0
  fi

  if [[ "$DRY_RUN" == "true" ]]; then
    echo "mock-snapshot-id-alldare-staging-golden-latest"
    return 0
  fi

  local snapshot_id
  snapshot_id=$(doctl compute snapshot list --resource-type droplet --format ID,Name,CreatedAt --no-header 2>/dev/null \
    | grep "$SNAPSHOT_PREFIX" \
    | sort -k3,3r \
    | head -n 1 \
    | awk '{print $1}' || true)

  if [[ -z "$snapshot_id" ]]; then
    log_error "No snapshots found matching prefix '${SNAPSHOT_PREFIX}'."
    log_info "Run './scripts/staging.sh setup' to create the initial golden snapshot."
    exit 1
  fi
  echo "$snapshot_id"
}

get_ssh_key_ids() {
  if [[ "$DRY_RUN" == "true" ]]; then
    echo "12345678"
    return 0
  fi
  local keys
  keys=$(doctl compute ssh-key list --format ID --no-header 2>/dev/null | tr '\n' ',' | sed 's/,$//')
  if [[ -z "$keys" ]]; then
    log_warn "No SSH keys found in DigitalOcean account. Droplet will require password authentication."
  fi
  echo "$keys"
}

update_cloudflare_dns() {
  local ip="$1"
  local domain="$2"

  if [[ -z "$CLOUDFLARE_API_TOKEN" || -z "$CLOUDFLARE_ZONE_ID" ]]; then
    log_warn "Cloudflare API credentials not configured (CLOUDFLARE_API_TOKEN / CLOUDFLARE_ZONE_ID)."
    log_info "Please ensure Cloudflare DNS points to new IP: ${BOLD}${ip}${NC}"
    log_info "  DNS A record: ${domain} -> ${ip} (Proxied ☁️)"
    return 0
  fi

  log_info "Updating Cloudflare DNS A record for ${BOLD}${domain}${NC} to ${BOLD}${ip}${NC}..."
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "curl -s -X PUT \"https://api.cloudflare.com/client/v4/zones/${CLOUDFLARE_ZONE_ID}/dns_records/<record_id>\" ..."
    return 0
  fi

  local record_data record_id
  record_data=$(curl -s -X GET "https://api.cloudflare.com/client/v4/zones/${CLOUDFLARE_ZONE_ID}/dns_records?type=A&name=${domain}" \
    -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" \
    -H "Content-Type: application/json")

  record_id=$(echo "$record_data" | jq -r '.result[0].id // empty')

  if [[ -n "$record_id" ]]; then
    curl -s -X PUT "https://api.cloudflare.com/client/v4/zones/${CLOUDFLARE_ZONE_ID}/dns_records/${record_id}" \
      -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" \
      -H "Content-Type: application/json" \
      --data "{\"type\":\"A\",\"name\":\"${domain}\",\"content\":\"${ip}\",\"ttl\":1,\"proxied\":true}" >/dev/null
    log_success "Updated Cloudflare DNS A record for ${domain}."
  else
    curl -s -X POST "https://api.cloudflare.com/client/v4/zones/${CLOUDFLARE_ZONE_ID}/dns_records" \
      -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" \
      -H "Content-Type: application/json" \
      --data "{\"type\":\"A\",\"name\":\"${domain}\",\"content\":\"${ip}\",\"ttl\":1,\"proxied\":true}" >/dev/null
    log_success "Created Cloudflare DNS A record for ${domain}."
  fi
}

cmd_status() {
  log_info "Checking Alldare Ephemeral Staging status..."
  echo "----------------------------------------------------------------------"
  
  local active_droplet
  active_droplet=$(get_active_staging_droplet)

  if [[ -n "$active_droplet" ]]; then
    local d_id d_name d_ip d_status d_size
    d_id=$(echo "$active_droplet" | awk '{print $1}')
    d_name=$(echo "$active_droplet" | awk '{print $2}')
    d_ip=$(echo "$active_droplet" | awk '{print $3}')
    d_status=$(echo "$active_droplet" | awk '{print $4}')
    d_size=$(echo "$active_droplet" | awk '{print $5}')
    
    printf "${GREEN}● ACTIVE DROPLET:${NC} %s (ID: %s)\n" "$d_name" "$d_id"
    printf "  Status:         %s\n" "$d_status"
    printf "  Public IP:      %s\n" "$d_ip"
    printf "  Size / Specs:   %s\n" "$d_size"
    printf "  Compute Cost:   ~\$0.071/hr (~$1.70/day while active)\n"
  else
    printf "${YELLOW}○ INACTIVE (DESTROYED):${NC} No active staging droplet found.\n"
    printf "  Compute Cost:   \$0.00/hr (Billing completely halted)\n"
  fi

  echo "----------------------------------------------------------------------"
  log_info "Available Golden Snapshots (Storage: \$0.06/GB/mo):"
  if [[ "$DRY_RUN" == "true" ]]; then
    printf "  [DRY-RUN] doctl compute snapshot list --resource-type droplet\n"
    printf "  ID: 100000001  Name: alldare-staging-golden-20261101  Size: ~10 GB (~\$0.60/mo)\n"
  else
    local snapshots
    snapshots=$(doctl compute snapshot list --resource-type droplet --format ID,Name,SizeGigaBytes,CreatedAt --no-header 2>/dev/null \
      | grep "$SNAPSHOT_PREFIX" || true)
    if [[ -z "$snapshots" ]]; then
      printf "  (None found matching prefix '%s')\n" "$SNAPSHOT_PREFIX"
    else
      echo "$snapshots" | while read -r s_id s_name s_size s_date; do
        printf "  ID: %-12s Name: %-34s Size: %s GB  Created: %s\n" "$s_id" "$s_name" "$s_size" "$s_date"
      done
    fi
  fi
  echo "----------------------------------------------------------------------"
}

cmd_up() {
  log_info "Initiating Staging On-Demand Spin-Up..."
  
  local existing
  existing=$(get_active_staging_droplet)
  if [[ -n "$existing" ]]; then
    local d_ip
    d_ip=$(echo "$existing" | awk '{print $3}')
    log_warn "Staging Droplet is already running at IP: ${d_ip}."
    log_info "To re-deploy code on running staging node, execute SSH pull or teardown first."
    return 0
  fi

  local snapshot_id vpc_id ssh_keys
  snapshot_id=$(get_latest_golden_snapshot)
  vpc_id=$(get_vpc_uuid)
  ssh_keys=$(get_ssh_key_ids)

  log_info "Creating Droplet '${BOLD}${STAGING_DROPLET_NAME}${NC}'..."
  log_info "  Source Snapshot: ${snapshot_id}"
  log_info "  Region:          ${DO_REGION}"
  log_info "  VPC:             ${DO_VPC_NAME} (${vpc_id})"
  log_info "  Size:            ${STAGING_SIZE}"

  local droplet_output public_ip droplet_id
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "doctl compute droplet create ${STAGING_DROPLET_NAME} --image ${snapshot_id} --size ${STAGING_SIZE} --region ${DO_REGION} --vpc-uuid ${vpc_id} --tag-names ${STAGING_TAG},ephemeral --wait"
    public_ip="198.51.100.42"
    droplet_id="999999999"
  else
    local create_args=(
      compute droplet create "$STAGING_DROPLET_NAME"
      --image "$snapshot_id"
      --size "$STAGING_SIZE"
      --region "$DO_REGION"
      --vpc-uuid "$vpc_id"
      --tag-names "${STAGING_TAG},ephemeral"
      --wait
      --format ID,PublicIPv4
      --no-header
    )
    if [[ -n "$ssh_keys" ]]; then
      create_args+=(--ssh-keys "$ssh_keys")
    fi

    droplet_output=$(doctl "${create_args[@]}")
    droplet_id=$(echo "$droplet_output" | awk '{print $1}')
    public_ip=$(echo "$droplet_output" | awk '{print $2}')
  fi

  log_success "Staging Droplet created successfully! (ID: ${droplet_id}, IP: ${public_ip})"

  # Update Cloudflare DNS for all staging subdomains
  update_cloudflare_dns "$public_ip" "$STAGING_DOMAIN"
  update_cloudflare_dns "$public_ip" "$STAGING_API_DOMAIN"
  update_cloudflare_dns "$public_ip" "$STAGING_PODCASTS_DOMAIN"
  update_cloudflare_dns "$public_ip" "$STAGING_MEDIA_DOMAIN"
  update_cloudflare_dns "$public_ip" "$STAGING_CDN_DOMAIN"

  # Deploy latest trunk (master)
  log_info "Updating codebase and launching container mesh on staging node..."
  local deploy_cmd="cd /opt/alldare && git pull origin master && cd alldare-infrastructure/droplet-a-core && docker compose -f docker-compose.prod.yml pull && docker compose -f docker-compose.prod.yml up -d"
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "ssh -o StrictHostKeyChecking=accept-new ${SSH_USER}@${public_ip} \"${deploy_cmd}\""
  else
    log_info "Waiting for SSH to become responsive on ${public_ip}..."
    local ssh_retries=0
    until ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 "${SSH_USER}@${public_ip}" "true" 2>/dev/null || [[ "$ssh_retries" -ge 12 ]]; do
      ssh_retries=$((ssh_retries + 1))
      sleep 5
    done

    if [[ "$ssh_retries" -ge 12 ]]; then
      log_warn "SSH connection timed out. Staging node is up, but auto-pull could not be executed."
    else
      ssh -o StrictHostKeyChecking=accept-new "${SSH_USER}@${public_ip}" "$deploy_cmd"
      log_success "Latest trunk deployed and containers launched."
    fi
  fi

  # Health Verification Loop
  log_info "Waiting for staging gateway health check (https://${STAGING_DOMAIN}/health or http://${public_ip}:8080/health)..."
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "curl -s -f -k https://${STAGING_DOMAIN}/health (polling loop with timeout ${HEALTH_TIMEOUT_SECS}s)"
    log_success "Staging environment is HEALTHY and ready for testing! (Dry-Run simulated)"
  else
    local elapsed=0
    local is_healthy=false
    while [[ "$elapsed" -lt "$HEALTH_TIMEOUT_SECS" ]]; do
      if curl -s -f -k "https://${STAGING_DOMAIN}/health" >/dev/null 2>&1 || curl -s -f "http://${public_ip}:8080/health" >/dev/null 2>&1; then
        is_healthy=true
        break
      fi
      sleep "$HEALTH_INTERVAL_SECS"
      elapsed=$((elapsed + HEALTH_INTERVAL_SECS))
      printf "."
    done
    echo ""

    if [[ "$is_healthy" == "true" ]]; then
      log_success "Staging environment is HEALTHY and ready for testing!"
      log_info "Staging Endpoint:  https://${STAGING_DOMAIN}"
      log_info "API Gateway:       https://${STAGING_API_DOMAIN}"
      log_info "Podcasts RSS:      https://${STAGING_PODCASTS_DOMAIN}"
      log_info "Media Ingress:     https://${STAGING_MEDIA_DOMAIN}"
      log_info "CDN Delivery:      https://${STAGING_CDN_DOMAIN}"
      log_info "Direct Node IP:    http://${public_ip}:8080"
    else
      log_warn "Gateway health check did not report 200 within ${HEALTH_TIMEOUT_SECS}s."
      log_info "Containers may still be compiling or starting up. Inspect logs with: ssh ${SSH_USER}@${public_ip} 'docker ps'"
    fi
  fi
}

prune_old_snapshots() {
  local keep_count="$1"
  log_info "Checking snapshots to prune (keeping latest ${keep_count})..."
  
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "doctl compute snapshot list ... (pruning older than latest ${keep_count})"
    return 0
  fi

  local all_snapshots
  all_snapshots=$(doctl compute snapshot list --resource-type droplet --format ID,Name,CreatedAt --no-header 2>/dev/null \
    | grep "$SNAPSHOT_PREFIX" \
    | sort -k3,3r || true)

  local count=0
  echo "$all_snapshots" | while read -r s_id s_name s_date; do
    count=$((count + 1))
    if [[ "$count" -gt "$keep_count" ]]; then
      log_info "Pruning obsolete snapshot: ${s_name} (${s_id})..."
      doctl compute snapshot delete "$s_id" --force
      log_success "Deleted snapshot ${s_id}."
    fi
  done
}

cmd_down() {
  log_info "Initiating Staging Teardown & Cost Halting..."
  
  local active_droplet
  active_droplet=$(get_active_staging_droplet)

  if [[ -z "$active_droplet" && "$DRY_RUN" != "true" ]]; then
    log_info "No active staging droplet found. Compute billing is already stopped."
    return 0
  fi

  local droplet_id droplet_name
  if [[ "$DRY_RUN" == "true" ]]; then
    droplet_id="999999999"
    droplet_name="${STAGING_DROPLET_NAME}"
  else
    droplet_id=$(echo "$active_droplet" | awk '{print $1}')
    droplet_name=$(echo "$active_droplet" | awk '{print $2}')
  fi

  if [[ "$AUTO_APPROVE" != "true" ]]; then
    printf "${YELLOW}Are you sure you want to destroy staging Droplet '%s' (ID: %s)? (y/N): ${NC}" "$droplet_name" "$droplet_id"
    read -r response
    if [[ "$response" != "y" && "$response" != "Y" ]]; then
      log_info "Teardown aborted by user."
      return 0
    fi
  fi

  # Optional Snapshot capture before destroy
  if [[ "$SAVE_SNAPSHOT" == "true" ]]; then
    local new_snapshot_name="${SNAPSHOT_PREFIX}$(date +%Y%m%d-%H%M%S)"
    log_info "Powering off Droplet and capturing golden snapshot: ${BOLD}${new_snapshot_name}${NC}..."
    if [[ "$DRY_RUN" == "true" ]]; then
      log_cmd "doctl compute droplet-action power-off ${droplet_id} --wait"
      log_cmd "doctl compute droplet-action snapshot ${droplet_id} --snapshot-name ${new_snapshot_name} --wait"
    else
      doctl compute droplet-action power-off "$droplet_id" --wait
      doctl compute droplet-action snapshot "$droplet_id" --snapshot-name "$new_snapshot_name" --wait
      log_success "Captured snapshot ${new_snapshot_name}."
    fi

    if [[ "$PRUNE_COUNT" -gt 0 ]]; then
      prune_old_snapshots "$PRUNE_COUNT"
    fi
  fi

  # Destroy Droplet
  log_info "Destroying Droplet '${droplet_name}' (ID: ${droplet_id})..."
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "doctl compute droplet delete ${droplet_id} --force"
  else
    doctl compute droplet delete "$droplet_id" --force
  fi

  log_success "Staging Droplet successfully destroyed! Compute billing immediately halted."
}

cmd_test() {
  log_info "Running automated smoke test suite against staging environment..."
  local active_droplet
  active_droplet=$(get_active_staging_droplet)

  local target_host="${STAGING_DOMAIN}"
  if [[ -n "$active_droplet" ]]; then
    local d_ip
    d_ip=$(echo "$active_droplet" | awk '{print $3}')
    log_info "Targeting staging Droplet at ${d_ip} (${STAGING_DOMAIN})..."
  fi

  if [[ -f "${ROOT_DIR}/scripts/smoke-test-phase0.sh" ]]; then
    if [[ "$DRY_RUN" == "true" ]]; then
      log_cmd "${ROOT_DIR}/scripts/smoke-test-phase0.sh (targeting https://${target_host})"
    else
      "${ROOT_DIR}/scripts/smoke-test-phase0.sh"
    fi
  else
    log_error "Could not find '${ROOT_DIR}/scripts/smoke-test-phase0.sh'."
    exit 1
  fi
}

cmd_setup() {
  log_info "Executing Initial Staging Setup & Golden Snapshot Creation (One-Time)..."
  log_warn "This will provision an initial Droplet, clone the platform, pre-pull images, capture '${SNAPSHOT_PREFIX}v1', and destroy the Droplet."

  if [[ "$AUTO_APPROVE" != "true" ]]; then
    printf "${YELLOW}Do you wish to proceed with initial golden snapshot setup? (y/N): ${NC}"
    read -r response
    if [[ "$response" != "y" && "$response" != "Y" ]]; then
      log_info "Setup aborted by user."
      return 0
    fi
  fi

  local vpc_id ssh_keys
  vpc_id=$(get_vpc_uuid)
  ssh_keys=$(get_ssh_key_ids)

  log_info "1. Provisioning staging base droplet..."
  local droplet_output public_ip droplet_id
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "doctl compute droplet create ${STAGING_DROPLET_NAME} --image ubuntu-24-04-x64 --size ${STAGING_SIZE} --region ${DO_REGION} --vpc-uuid ${vpc_id} --tag-names ${STAGING_TAG},ephemeral --wait"
    public_ip="198.51.100.42"
    droplet_id="999999999"
  else
    local create_args=(
      compute droplet create "$STAGING_DROPLET_NAME"
      --image "ubuntu-24-04-x64"
      --size "$STAGING_SIZE"
      --region "$DO_REGION"
      --vpc-uuid "$vpc_id"
      --tag-names "${STAGING_TAG},ephemeral"
      --wait
      --format ID,PublicIPv4
      --no-header
    )
    if [[ -n "$ssh_keys" ]]; then
      create_args+=(--ssh-keys "$ssh_keys")
    fi
    droplet_output=$(doctl "${create_args[@]}")
    droplet_id=$(echo "$droplet_output" | awk '{print $1}')
    public_ip=$(echo "$droplet_output" | awk '{print $2}')
  fi
  log_success "Base Droplet created (ID: ${droplet_id}, IP: ${public_ip})."

  log_info "2. Pre-caching images and repositories on node..."
  local setup_remote_cmd="apt update && apt install -y docker.io docker-compose-plugin git curl jq && git clone https://github.com/BeeHache/alldare.git /opt/alldare && cd /opt/alldare && ./setup-workspace.sh && cd alldare-infrastructure/droplet-a-core && docker compose -f docker-compose.prod.yml pull"
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "ssh ${SSH_USER}@${public_ip} \"${setup_remote_cmd}\""
  else
    ssh -o StrictHostKeyChecking=accept-new "${SSH_USER}@${public_ip}" "$setup_remote_cmd"
  fi

  log_info "3. Powering off Droplet and capturing initial snapshot '${SNAPSHOT_PREFIX}v1'..."
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "doctl compute droplet-action power-off ${droplet_id} --wait"
    log_cmd "doctl compute droplet-action snapshot ${droplet_id} --snapshot-name ${SNAPSHOT_PREFIX}v1 --wait"
    log_cmd "doctl compute droplet delete ${droplet_id} --force"
  else
    doctl compute droplet-action power-off "$droplet_id" --wait
    doctl compute droplet-action snapshot "$droplet_id" --snapshot-name "${SNAPSHOT_PREFIX}v1" --wait
    log_success "Golden snapshot '${SNAPSHOT_PREFIX}v1' created successfully!"
    log_info "4. Destroying setup Droplet to eliminate compute costs..."
    doctl compute droplet delete "$droplet_id" --force
  fi
  log_success "Initial setup complete! Future staging sprints can now run: ./scripts/staging.sh up"
}

cmd_help() {
  cat <<EOF
${BOLD}Alldare Ephemeral Staging Lifecycle Manager${NC}
Usage: ./scripts/staging.sh <command> [options]

${BOLD}Commands:${NC}
  up, spin-up        Launch staging Droplet from latest golden snapshot,
                     configure DNS, deploy latest trunk, and verify health.
  down, teardown     Destroy staging Droplet to halt compute billing.
                     Use --save-snapshot to capture an updated snapshot first.
  status             Display current staging droplet state, IP, DNS, and snapshots.
  test               Execute the automated smoke verification suite on staging.
  setup              One-time initial base setup and '${SNAPSHOT_PREFIX}v1' creation.
  help               Display this help text.

${BOLD}Options:${NC}
  --dry-run          Preview commands without modifying cloud resources.
  --size <slug>      Droplet size (default: s-4vcpu-8gb, or s-2vcpu-4gb).
  --region <region>  DigitalOcean region (default: nyc3).
  --vpc <name>       VPC network name (default: alldare-vpc-nyc3).
  --snapshot <name>  Explicit snapshot name or ID to boot from.
  --save-snapshot    Capture a new golden snapshot before destroying Droplet.
  --prune <count>    Retain only the N most recent golden snapshots (default: 2).
  --yes, -y          Skip interactive confirmation prompts.
  --help, -h         Show help text.

${BOLD}Environment Variables:${NC}
  DO_REGION               DigitalOcean region (default: nyc3)
  DO_VPC_NAME             VPC network name (default: alldare-vpc-nyc3)
  STAGING_SIZE            Droplet size slug (default: s-4vcpu-8gb)
  STAGING_DOMAIN          Public staging hostname (default: staging.alldare.online)
  CLOUDFLARE_API_TOKEN    Cloudflare API Bearer token for automatic DNS updates
  CLOUDFLARE_ZONE_ID      Cloudflare DNS Zone ID

${BOLD}Examples:${NC}
  ./scripts/staging.sh status
  ./scripts/staging.sh up
  ./scripts/staging.sh test
  ./scripts/staging.sh down --save-snapshot --yes
  ./scripts/staging.sh up --dry-run
EOF
}

# Main Command Dispatcher
COMMAND=""
ARGS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --size)
      STAGING_SIZE="$2"
      shift 2
      ;;
    --region)
      DO_REGION="$2"
      shift 2
      ;;
    --vpc)
      DO_VPC_NAME="$2"
      shift 2
      ;;
    --snapshot)
      SNAPSHOT_OVERRIDE="$2"
      shift 2
      ;;
    --save-snapshot|--snapshot-save)
      SAVE_SNAPSHOT=true
      shift
      ;;
    --prune)
      PRUNE_COUNT="$2"
      shift 2
      ;;
    --yes|-y)
      AUTO_APPROVE=true
      shift
      ;;
    --help|-h|help)
      cmd_help
      exit 0
      ;;
    -*)
      log_error "Unknown option: $1"
      cmd_help
      exit 1
      ;;
    *)
      if [[ -z "$COMMAND" ]]; then
        COMMAND="$1"
      else
        ARGS+=("$1")
      fi
      shift
      ;;
  esac
done

COMMAND="${COMMAND:-help}"
if [[ "$COMMAND" == "help" ]]; then
  cmd_help
  exit 0
fi

check_prerequisites

case "$COMMAND" in
  status)
    cmd_status
    ;;
  up|spin-up|start)
    cmd_up
    ;;
  down|teardown|destroy|stop)
    cmd_down
    ;;
  test|verify)
    cmd_test
    ;;
  setup|init)
    cmd_setup
    ;;
  *)
    log_error "Unknown command: ${COMMAND}"
    cmd_help
    exit 1
    ;;
esac
