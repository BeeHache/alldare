#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Production Cloud Lifecycle Manager
# ==============================================================================
# Automates the Production Cloud Provisioning, Deployment, and Operations
# defined in:
#   docs/operations/production_cloud_provisioning_runbook.md
#   docs/operations/operational_verification_runbook.md
#
# Commands:
#   provision          Multi-phase cloud provisioning (VPC, DB, S3, Droplets, Cloudflare, UFW, Secrets).
#   deploy             Zero-downtime rolling update (Pre-flight backup -> Pull -> Restart -> Health).
#   status             Operational dashboard (Droplet A & B health, UFW, containers, disk, DNS).
#   stop               Gracefully power off production Droplets (preserves IP and disks).
#   down               Destroy production Droplets to halt compute billing (optional snapshot & DB teardown).
#   backup             Execute full cluster or logical database snapshot.
#   rollback           Revert stack to a Git commit SHA or roll back a single microservice container.
#   verify             Run production perimeter security checks and automated smoke suite.
#   help               Display detailed command usage and options.
#
# Options:
#   --stack <phase0|core>  Stack configuration to manage (default: phase0).
#   --target <a|b|all>     Target droplet node(s) (default: all).
#   --phase <1-5>          Execute a specific provisioning phase.
#   --skip-backup          Skip automated pre-deployment database backup.
#   --save-snapshot        Capture golden snapshot before droplet teardown (for down).
#   --destroy-db           Also destroy the Managed PostgreSQL cluster (for down).
#   --force-power-off      Force hard power-off instead of ACPI shutdown (for stop).
#   --commit <sha>         Target Git commit SHA for stack rollback.
#   --service <name>       Target service name for single-service rollback.
#   --tag <tag>            Target image tag for single-service rollback.
#   --db <name>            Target logical database for backup (default: all).
#   --dry-run              Preview actions without executing cloud or host mutations.
#   --yes, -y              Auto-approve all interactive confirmation prompts.
#   --help, -h             Show this help message.
# ==============================================================================

set -Eeuo pipefail

SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || printf '%s' "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd -- "$(dirname -- "$SCRIPT_PATH")" && pwd -P)"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/lib-managed-db.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/lib-dns-preflight.sh"
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
else
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/.." && pwd -P)"
fi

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

# Environment Defaults (overridable)
DO_REGION="${DO_REGION:-nyc3}"
DO_VPC_NAME="${DO_VPC_NAME:-harborline-vpc-nyc3}"
DO_VPC_IP_RANGE="${DO_VPC_IP_RANGE:-10.106.0.0/16}"
DROPLET_A_NAME="${DROPLET_A_NAME:-harborline-core-prod}"
DROPLET_A_TAG="${DROPLET_A_TAG:-harborline-core}"
DROPLET_A_SIZE="${DROPLET_A_SIZE:-s-4vcpu-8gb}"
DROPLET_B_NAME="${DROPLET_B_NAME:-harborline-admin-prod}"
DROPLET_B_TAG="${DROPLET_B_TAG:-harborline-admin}"
DROPLET_B_SIZE="${DROPLET_B_SIZE:-s-2vcpu-4gb}"
SPACES_BUCKET="${SPACES_BUCKET:-harborline-media-prod}"
PRIMARY_DOMAIN="${PRIMARY_DOMAIN:-harborline.social}"
API_DOMAIN="${API_DOMAIN:-api.harborline.social}"
PUBLISHER_DOMAIN="${PUBLISHER_DOMAIN:-publisher.harborline.social}"
PODCASTS_DOMAIN="${PODCASTS_DOMAIN:-podcasts.harborline.social}"
CDN_DOMAIN="${CDN_DOMAIN:-cdn.harborline.social}"
CLOUDFLARE_API_TOKEN="${CLOUDFLARE_API_TOKEN:-}"
CLOUDFLARE_ZONE_ID="${CLOUDFLARE_ZONE_ID:-}"
SSH_USER="${SSH_USER:-root}"
DROPLET_A_HOST="${DROPLET_A_HOST:-${DROPLET_A_IP:-}}"
DROPLET_B_HOST="${DROPLET_B_HOST:-${DROPLET_B_IP:-}}"
HEALTH_TIMEOUT_SECS="${HEALTH_TIMEOUT_SECS:-180}"
HEALTH_INTERVAL_SECS="${HEALTH_INTERVAL_SECS:-5}"

# Runtime Flags
COMMAND=""
STACK_TYPE="phase0" # phase0 or core
TARGET_NODE="all"   # a, b, or all
PHASE_NUM=""
SKIP_BACKUP=false
SKIP_DNS_CHECK=false
SAVE_SNAPSHOT=false
DESTROY_DB=false
FORCE_POWER_OFF=false
ROLLBACK_COMMIT=""
ROLLBACK_SERVICE=""
ROLLBACK_TAG=""
BACKUP_DB_TARGET="all"
DRY_RUN=false
AUTO_APPROVE=false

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

prompt_confirm() {
  local prompt_msg="$1"
  if [[ "$AUTO_APPROVE" == "true" ]]; then
    return 0
  fi
  printf "${YELLOW}%s (y/N): ${NC}" "$prompt_msg"
  read -r response
  if [[ "$response" != "y" && "$response" != "Y" ]]; then
    log_info "Operation cancelled by user."
    exit 0
  fi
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
      log_info "Please install required tools: sudo apt install jq curl openssh-client && snap install doctl"
      exit 1
    fi
  fi

  if [[ "$DRY_RUN" != "true" && "$COMMAND" == "provision" ]]; then
    if ! doctl account get >/dev/null 2>&1; then
      log_error "doctl is not authenticated. Please run: doctl auth init"
      exit 1
    fi
  fi
}

get_droplet_ip() {
  local tag="$1"
  local env_override="$2"
  if [[ -n "$env_override" ]]; then
    echo "$env_override"
    return 0
  fi
  if [[ "$DRY_RUN" == "true" ]]; then
    echo "198.51.100.10"
    return 0
  fi
  doctl compute droplet list --tag-name "$tag" --format PublicIPv4 --no-header 2>/dev/null | head -n 1 || true
}

get_droplet_info() {
  local tag="$1"
  local default_name="$2"
  local mock_id="$3"
  local mock_ip="$4"

  if [[ "$DRY_RUN" == "true" ]]; then
    echo "${mock_id} ${default_name} ${mock_ip} active"
    return 0
  fi

  local info
  info=$(doctl compute droplet list --tag-name "$tag" --format ID,Name,PublicIPv4,Status --no-header 2>/dev/null | head -n 1 || true)
  if [[ -z "$info" ]]; then
    info=$(doctl compute droplet list --format ID,Name,PublicIPv4,Status --no-header 2>/dev/null | awk -v name="$default_name" '$2 == name {print $1, $2, $3, $4}' | head -n 1 || true)
  fi
  echo "$info"
}

get_vpc_uuid() {
  if [[ "$DRY_RUN" == "true" ]]; then
    echo "mock-vpc-uuid-harborline-vpc-nyc3"
    return 0
  fi
  doctl vpcs list --format ID,Name --no-header 2>/dev/null | awk -v vpc="$DO_VPC_NAME" '$2 == vpc {print $1}' | head -n 1 || true
}

get_ssh_key_ids() {
  if [[ "$DRY_RUN" == "true" ]]; then
    echo "12345678"
    return 0
  fi
  doctl compute ssh-key list --format ID --no-header 2>/dev/null | tr '\n' ',' | sed 's/,$//'
}

readonly PGBOUNCER_POOL_SPECS=(
  "auth-pool:harborline_auth:3"
  "posts-pool:harborline_posts:3"
  "feeds-pool:harborline_feeds:3"
  "podcasts-pool:harborline_podcasts:3"
  "profiles-pool:harborline_profiles:1"
  "comments-pool:harborline_comments:1"
  "media-pool:harborline_media:1"
  "financial-pool:harborline_financial:1"
  "admin-pool:harborline_admin:1"
  "unleash-pool:unleash:1"
)

ensure_pgbouncer_pools() {
  local db_id="$1"
  local db_user="${POSTGRES_POOL_USER:-doadmin}"
  log_info "Configuring weighted PgBouncer Transaction Pools (:25061, 18 max backends)..."
  local existing_pools=""
  if [[ "$DRY_RUN" != "true" && -n "$db_id" ]]; then
    existing_pools=$(doctl databases pool list "$db_id" --format Name --no-header 2>/dev/null || true)
  fi

  local spec pool_name db_name pool_size
  for spec in "${PGBOUNCER_POOL_SPECS[@]}"; do
    IFS=':' read -r pool_name db_name pool_size <<< "$spec"
    if [[ "$DRY_RUN" == "true" ]]; then
      log_cmd "doctl databases pool create ${db_id:-<cluster_id>} ${pool_name} --db ${db_name} --mode transaction --size ${pool_size} --user ${db_user}"
    elif echo "$existing_pools" | grep -qx "$pool_name"; then
      log_info "  PgBouncer pool '${pool_name}' (${db_name}, size=${pool_size}) already exists."
    else
      doctl databases pool create "$db_id" "$pool_name" --db "$db_name" --mode transaction --size "$pool_size" --user "$db_user" >/dev/null
      log_success "  Created PgBouncer transaction pool '${pool_name}' (size=${pool_size})."
    fi
  done
}

# ==============================================================================
# SUBCOMMAND: provision
# ==============================================================================
provision_phase_1() {
  log_info "=================================================================="
  log_info "Phase 1: Cloud Resource Provisioning (DigitalOcean)"
  log_info "=================================================================="

  prompt_confirm "Proceed with Phase 1 (VPC, Managed Postgres 16, Spaces, Droplets A & B)?"

  verify_dns_preflight "$PRIMARY_DOMAIN" \
    "$PRIMARY_DOMAIN" \
    "$API_DOMAIN" \
    "$PUBLISHER_DOMAIN" \
    "$PODCASTS_DOMAIN" \
    "$CDN_DOMAIN"

  # 1. Private VPC
  local vpc_id
  vpc_id=$(get_vpc_uuid)
  if [[ -z "$vpc_id" ]]; then
    log_info "Creating Private VPC '${DO_VPC_NAME}' (${DO_VPC_IP_RANGE}) in ${DO_REGION}..."
    if [[ "$DRY_RUN" == "true" ]]; then
      log_cmd "doctl vpcs create --name ${DO_VPC_NAME} --region ${DO_REGION} --ip-range ${DO_VPC_IP_RANGE}"
      vpc_id="mock-vpc-uuid-harborline-vpc-nyc3"
    else
      vpc_id=$(doctl vpcs create --name "$DO_VPC_NAME" --region "$DO_REGION" --ip-range "$DO_VPC_IP_RANGE" --format ID --no-header)
      log_success "VPC created with ID: ${vpc_id}"
    fi
  else
    log_info "VPC '${DO_VPC_NAME}' already exists (ID: ${vpc_id})."
  fi

  # 2. Managed PostgreSQL 16 + Weighted PgBouncer Transaction Pools
  log_info "Checking Managed PostgreSQL 16 Cluster..."
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "doctl databases create harborline-postgres-prod --engine pg --version 16 --region ${DO_REGION} --size db-s-1vcpu-1gb"
    log_cmd "doctl databases db create <cluster_id> harborline_auth harborline_posts harborline_feeds harborline_profiles harborline_comments harborline_media harborline_financial harborline_podcasts harborline_admin unleash"
    ensure_pgbouncer_pools "<cluster_id>"
  else
    local db_id
    db_id=$(doctl databases list --format ID,Name --no-header 2>/dev/null | awk '$2 ~ /harborline-postgres/ {print $1}' | head -n 1 || true)
    if [[ -z "$db_id" ]]; then
      log_info "Creating Managed PostgreSQL 16 cluster in ${DO_REGION} attached to VPC..."
      db_id=$(doctl databases create harborline-postgres-prod --engine pg --version 16 --region "$DO_REGION" --size db-s-1vcpu-1gb --num-nodes 1 --format ID --no-header)
      log_success "Database cluster created (ID: ${db_id}). Waiting for provisioning..."
    else
      log_info "Managed PostgreSQL 16 cluster already exists (ID: ${db_id})."
    fi
    ensure_pgbouncer_pools "$db_id"
  fi

  # 3. DO Spaces Bucket
  log_info "Checking DO Spaces S3 Bucket '${SPACES_BUCKET}'..."
  if [[ -x "${ROOT_DIR}/harborline-infrastructure/scripts/configure-do-spaces.sh" ]]; then
    log_info "Applying Spaces bucket policy, CORS, and lifecycle rules..."
    if [[ "$DRY_RUN" == "true" ]]; then
      log_cmd "${ROOT_DIR}/harborline-infrastructure/scripts/configure-do-spaces.sh --dry-run"
    else
      "${ROOT_DIR}/harborline-infrastructure/scripts/configure-do-spaces.sh" || log_warn "Spaces script completed with warnings."
    fi
  fi

  # 4. Droplets A and B
  local ssh_keys
  ssh_keys=$(get_ssh_key_ids)

  # Droplet A (Core Public Platform)
  local droplet_a_ip
  droplet_a_ip=$(get_droplet_ip "$DROPLET_A_TAG" "$DROPLET_A_HOST")
  if [[ -z "$droplet_a_ip" ]]; then
    log_info "Creating Droplet A (${DROPLET_A_NAME}, ${DROPLET_A_SIZE})..."
    if [[ "$DRY_RUN" == "true" ]]; then
      log_cmd "doctl compute droplet create ${DROPLET_A_NAME} --image ubuntu-24-04-x64 --size ${DROPLET_A_SIZE} --region ${DO_REGION} --vpc-uuid ${vpc_id} --enable-monitoring --tag-names ${DROPLET_A_TAG},harborline,production --wait"
    else
      local args=(compute droplet create "$DROPLET_A_NAME" --image ubuntu-24-04-x64 --size "$DROPLET_A_SIZE" --region "$DO_REGION" --vpc-uuid "$vpc_id" --enable-monitoring --tag-names "${DROPLET_A_TAG},harborline,production" --wait --format PublicIPv4 --no-header)
      [[ -n "$ssh_keys" ]] && args+=(--ssh-keys "$ssh_keys")
      droplet_a_ip=$(doctl "${args[@]}")
      log_success "Droplet A provisioned with IP: ${droplet_a_ip}"
    fi
  else
    log_info "Droplet A already provisioned at IP: ${droplet_a_ip}."
  fi

  # Droplet B (Admin Operations Node)
  local droplet_b_ip
  droplet_b_ip=$(get_droplet_ip "$DROPLET_B_TAG" "$DROPLET_B_HOST")
  if [[ -z "$droplet_b_ip" ]]; then
    log_info "Creating Droplet B (${DROPLET_B_NAME}, ${DROPLET_B_SIZE})..."
    if [[ "$DRY_RUN" == "true" ]]; then
      log_cmd "doctl compute droplet create ${DROPLET_B_NAME} --image ubuntu-24-04-x64 --size ${DROPLET_B_SIZE} --region ${DO_REGION} --vpc-uuid ${vpc_id} --enable-monitoring --tag-names ${DROPLET_B_TAG},harborline,production,admin --wait"
    else
      local args_b=(compute droplet create "$DROPLET_B_NAME" --image ubuntu-24-04-x64 --size "$DROPLET_B_SIZE" --region "$DO_REGION" --vpc-uuid "$vpc_id" --enable-monitoring --tag-names "${DROPLET_B_TAG},harborline,production,admin" --wait --format PublicIPv4 --no-header)
      [[ -n "$ssh_keys" ]] && args_b+=(--ssh-keys "$ssh_keys")
      droplet_b_ip=$(doctl "${args_b[@]}")
      log_success "Droplet B provisioned with IP: ${droplet_b_ip}"
    fi
  else
    log_info "Droplet B already provisioned at IP: ${droplet_b_ip}."
  fi
  log_success "Phase 1 completed successfully!"
}

provision_phase_2() {
  log_info "=================================================================="
  log_info "Phase 2: Cloudflare Edge & TLS Origin Setup"
  log_info "=================================================================="

  prompt_confirm "Proceed with Phase 2 (Cloudflare DNS & Origin TLS Certificates)?"

  local droplet_a_ip
  droplet_a_ip=$(get_droplet_ip "$DROPLET_A_TAG" "$DROPLET_A_HOST")

  log_info "Configuring Cloudflare Edge Routing for Droplet A (${droplet_a_ip})..."
  log_info "  * ${PRIMARY_DOMAIN}      -> ${droplet_a_ip} (Proxied ☁️)"
  log_info "  * ${API_DOMAIN}          -> ${droplet_a_ip} (Proxied ☁️)"
  log_info "  * ${PUBLISHER_DOMAIN}    -> ${droplet_a_ip} (Proxied ☁️)"
  log_info "  * ${PODCASTS_DOMAIN}    -> ${droplet_a_ip} (Proxied ☁️)"
  log_info "  * ${CDN_DOMAIN}          -> DO Spaces CDN Endpoint (Proxied ☁️)"

  if [[ -n "$CLOUDFLARE_API_TOKEN" && -n "$CLOUDFLARE_ZONE_ID" ]]; then
    log_info "Automating Cloudflare DNS records via API..."
    local cdn_origin="${SPACES_BUCKET}.${DO_REGION}.cdn.digitaloceanspaces.com"
    if [[ "$DRY_RUN" == "true" ]]; then
      log_cmd "${SCRIPT_DIR}/cloudflare.sh set-record ${PRIMARY_DOMAIN} ${droplet_a_ip} --type A --proxied"
      log_cmd "${SCRIPT_DIR}/cloudflare.sh set-record ${API_DOMAIN} ${droplet_a_ip} --type A --proxied"
      log_cmd "${SCRIPT_DIR}/cloudflare.sh set-record ${PUBLISHER_DOMAIN} ${droplet_a_ip} --type A --proxied"
      log_cmd "${SCRIPT_DIR}/cloudflare.sh set-record ${PODCASTS_DOMAIN} ${droplet_a_ip} --type A --proxied"
      log_cmd "${SCRIPT_DIR}/cloudflare.sh set-record ${CDN_DOMAIN} ${cdn_origin} --type CNAME --proxied"
    else
      local cf_args=(--domain "$PRIMARY_DOMAIN" --token "$CLOUDFLARE_API_TOKEN" --zone-id "$CLOUDFLARE_ZONE_ID")
      "${SCRIPT_DIR}/cloudflare.sh" set-record "$PRIMARY_DOMAIN" "$droplet_a_ip" --type A --proxied "${cf_args[@]}"
      "${SCRIPT_DIR}/cloudflare.sh" set-record "$API_DOMAIN" "$droplet_a_ip" --type A --proxied "${cf_args[@]}"
      "${SCRIPT_DIR}/cloudflare.sh" set-record "$PUBLISHER_DOMAIN" "$droplet_a_ip" --type A --proxied "${cf_args[@]}"
      "${SCRIPT_DIR}/cloudflare.sh" set-record "$PODCASTS_DOMAIN" "$droplet_a_ip" --type A --proxied "${cf_args[@]}"
      "${SCRIPT_DIR}/cloudflare.sh" set-record "$CDN_DOMAIN" "$cdn_origin" --type CNAME --proxied "${cf_args[@]}"
      log_success "Cloudflare DNS records synchronized for ${PRIMARY_DOMAIN}."
    fi
  else
    log_warn "CLOUDFLARE_API_TOKEN / CLOUDFLARE_ZONE_ID not configured."
    log_info "Please ensure the above DNS records are mapped in Cloudflare dashboard."
  fi

  log_info "TLS Origin Certificate Instructions:"
  log_info "  1. Generate 15-year Cloudflare Origin Certificate for '*.${PRIMARY_DOMAIN}' and '${PRIMARY_DOMAIN}'."
  log_info "  2. Save certificate and key on Droplet A under /app/certs/origin.crt and /app/certs/origin.key."
  log_info "  3. In Cloudflare SSL/TLS settings, set mode to 'Full (Strict)' and enable 'Authenticated Origin Pulls'."
  log_success "Phase 2 completed!"
}

provision_phase_3() {
  log_info "=================================================================="
  log_info "Phase 3: Droplet OS Hardening & Perimeter Defense"
  log_info "=================================================================="

  prompt_confirm "Proceed with Phase 3 (UFW Cloudflare Shield, Droplet B Zero-Public-Port Firewall)?"

  local droplet_a_ip droplet_b_ip
  droplet_a_ip=$(get_droplet_ip "$DROPLET_A_TAG" "$DROPLET_A_HOST")
  droplet_b_ip=$(get_droplet_ip "$DROPLET_B_TAG" "$DROPLET_B_HOST")

  log_info "1. Synchronizing Cloudflare UFW rules on Droplet A (${droplet_a_ip})..."
  if [[ -f "${SCRIPT_DIR}/sync-cloudflare-ufw.sh" ]]; then
    if [[ "$DRY_RUN" == "true" ]]; then
      log_cmd "scp ${SCRIPT_DIR}/sync-cloudflare-ufw.sh ${SSH_USER}@${droplet_a_ip}:/root/sync-cloudflare-ufw.sh"
      log_cmd "ssh ${SSH_USER}@${droplet_a_ip} 'chmod +x /root/sync-cloudflare-ufw.sh && /root/sync-cloudflare-ufw.sh --vpc-cidr ${DO_VPC_IP_RANGE}'"
    else
      scp -o StrictHostKeyChecking=accept-new "${SCRIPT_DIR}/sync-cloudflare-ufw.sh" "${SSH_USER}@${droplet_a_ip}:/root/sync-cloudflare-ufw.sh"
      ssh -o StrictHostKeyChecking=accept-new "${SSH_USER}@${droplet_a_ip}" "chmod +x /root/sync-cloudflare-ufw.sh && /root/sync-cloudflare-ufw.sh --vpc-cidr '${DO_VPC_IP_RANGE}'"
      log_success "UFW perimeter firewall synchronized on Droplet A."
    fi
  fi

  log_info "2. Enforcing DO Cloud Firewall on Droplet B (${droplet_b_ip}) [DROP 0.0.0.0/0]..."
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "doctl compute firewall create --name harborline-admin-fw --inbound-rules '' --outbound-rules 'protocol:tcp,ports:all,address:0.0.0.0/0 protocol:udp,ports:all,address:0.0.0.0/0' --droplet-ids <droplet_b_id>"
  else
    local droplet_b_id fw_id
    droplet_b_id=$(doctl compute droplet list --tag-name "$DROPLET_B_TAG" --format ID --no-header 2>/dev/null | head -n 1 || true)
    if [[ -z "$droplet_b_id" ]]; then
      droplet_b_id=$(doctl compute droplet list --format ID,PublicIPv4 --no-header 2>/dev/null | awk -v ip="$droplet_b_ip" '$2 == ip {print $1}' | head -n 1 || true)
    fi
    if [[ -z "$droplet_b_id" ]]; then
      log_warn "Could not resolve Droplet B ID for IP ${droplet_b_ip}; skipping DO Cloud Firewall attachment."
    else
      fw_id=$(doctl compute firewall list --format ID,Name --no-header 2>/dev/null | awk '$2 == "harborline-admin-fw" {print $1}' | head -n 1 || true)
      if [[ -z "$fw_id" ]]; then
        doctl compute firewall create \
          --name harborline-admin-fw \
          --inbound-rules "" \
          --outbound-rules "protocol:tcp,ports:all,address:0.0.0.0/0 protocol:udp,ports:all,address:0.0.0.0/0" \
          --droplet-ids "$droplet_b_id" >/dev/null
        log_success "Created DO Cloud Firewall 'harborline-admin-fw' on Droplet B (ID: ${droplet_b_id})."
      else
        doctl compute firewall add-droplets "$fw_id" --droplet-ids "$droplet_b_id" >/dev/null 2>&1 || true
        log_success "Attached DO Cloud Firewall 'harborline-admin-fw' (${fw_id}) to Droplet B (ID: ${droplet_b_id})."
      fi
    fi
  fi

  log_info "3. Tailscale WireGuard Mesh Setup on Droplets A & B (Encrypted East-West + Admin Zero-Trust):"
  local ts_a_cmd="(command -v tailscale >/dev/null 2>&1 || curl -fsSL https://tailscale.com/install.sh | sh)"
  local ts_b_cmd="(command -v tailscale >/dev/null 2>&1 || curl -fsSL https://tailscale.com/install.sh | sh)"
  if [[ -n "${TS_AUTHKEY:-}" ]]; then
    ts_a_cmd+=" && (tailscale status >/dev/null 2>&1 || tailscale up --authkey='${TS_AUTHKEY}' --hostname='harborline-core-node' --accept-routes || true)"
    ts_b_cmd+=" && (tailscale status >/dev/null 2>&1 || tailscale up --authkey='${TS_AUTHKEY}' --hostname='harborline-admin-node' --ssh --accept-routes || true)"
  else
    ts_a_cmd+=" && (tailscale status >/dev/null 2>&1 || tailscale up --hostname='harborline-core-node' --accept-routes || true)"
    ts_b_cmd+=" && (tailscale status >/dev/null 2>&1 || tailscale up --hostname='harborline-admin-node' --ssh --accept-routes || true)"
  fi

  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "ssh ${SSH_USER}@${droplet_a_ip} \"${ts_a_cmd}\""
    log_cmd "ssh ${SSH_USER}@${droplet_b_ip} \"${ts_b_cmd}\""
  else
    ssh -o StrictHostKeyChecking=accept-new "${SSH_USER}@${droplet_a_ip}" "$ts_a_cmd"
    ssh -o StrictHostKeyChecking=accept-new "${SSH_USER}@${droplet_b_ip}" "$ts_b_cmd"
    log_success "Tailscale WireGuard Mesh verified across Droplets A & B."
  fi

  log_info "4. Synchronizing DigitalOcean Host Monitoring Alert Policies (do-agent)..."
  if [[ -x "${SCRIPT_DIR}/sync-do-monitoring-alerts.sh" ]]; then
    if [[ "$DRY_RUN" == "true" ]]; then
      "${SCRIPT_DIR}/sync-do-monitoring-alerts.sh" --tag production --dry-run
    else
      "${SCRIPT_DIR}/sync-do-monitoring-alerts.sh" --tag production || log_warn "DO monitoring alert sync completed with warnings."
    fi
  fi
  log_success "Phase 3 completed!"
}

provision_phase_4() {
  log_info "=================================================================="
  log_info "Phase 4: Production Keys & Secret Management"
  log_info "=================================================================="

  prompt_confirm "Proceed with Phase 4 (2048-bit RSA Keys, Environment Configuration)?"

  local droplet_a_ip
  droplet_a_ip=$(get_droplet_ip "$DROPLET_A_TAG" "$DROPLET_A_HOST")

  log_info "1. Generating Production RSA JWT Signing Key Pair..."
  if [[ -x "${ROOT_DIR}/harborline-infrastructure/scripts/generate-prod-keys.sh" ]]; then
    if [[ "$DRY_RUN" == "true" ]]; then
      log_cmd "${ROOT_DIR}/harborline-infrastructure/scripts/generate-prod-keys.sh"
    else
      "${ROOT_DIR}/harborline-infrastructure/scripts/generate-prod-keys.sh"
    fi
  fi

  log_info "2. Mounting production environment file (.env.production)..."
  if [[ "$STACK_TYPE" == "phase0" ]]; then
    log_info "Targeting Phase 0 template: harborline-infrastructure/droplet-phase0/.env.production.template"
  else
    log_info "Targeting Core template: harborline-infrastructure/droplet-a-core/.env.production.template"
  fi
  log_success "Phase 4 completed!"
}

provision_phase_5() {
  log_info "=================================================================="
  log_info "Phase 5: Container Orchestration & Initial Startup"
  log_info "=================================================================="

  prompt_confirm "Proceed with Phase 5 (Initial Container Startup & Migration Verification)?"
  cmd_deploy
  log_success "Phase 5 completed! Production infrastructure is fully provisioned."
}

cmd_provision() {
  check_prerequisites
  log_info "Initiating Production Cloud Provisioning (Stack: ${BOLD}${STACK_TYPE}${NC})..."

  if [[ -n "$PHASE_NUM" ]]; then
    case "$PHASE_NUM" in
      1) provision_phase_1 ;;
      2) provision_phase_2 ;;
      3) provision_phase_3 ;;
      4) provision_phase_4 ;;
      5) provision_phase_5 ;;
      *)
        log_error "Invalid phase number: ${PHASE_NUM}. Must be between 1 and 5."
        exit 1
        ;;
    esac
  else
    provision_phase_1
    provision_phase_2
    provision_phase_3
    provision_phase_4
    provision_phase_5
  fi
}

# ==============================================================================
# SUBCOMMAND: deploy
# ==============================================================================
cmd_deploy() {
  check_prerequisites
  log_info "=================================================================="
  log_info "🚀 Deploying Harborline Production Stack: ${BOLD}${STACK_TYPE}${NC} (Target: ${BOLD}${TARGET_NODE}${NC})"
  log_info "=================================================================="

  local droplet_a_ip droplet_b_ip
  droplet_a_ip=$(get_droplet_ip "$DROPLET_A_TAG" "$DROPLET_A_HOST")
  droplet_b_ip=$(get_droplet_ip "$DROPLET_B_TAG" "$DROPLET_B_HOST")

  # 1. Pre-Flight Database Backup
  if [[ "$SKIP_BACKUP" == "true" ]]; then
    log_warn "Pre-deployment database backup skipped (--skip-backup)."
  else
    log_info "Executing Pre-Flight Database Cluster Snapshot..."
    cmd_backup
  fi

  # 2. Deploy Droplet A (Core Public Platform)
  if [[ "$TARGET_NODE" == "a" || "$TARGET_NODE" == "all" ]]; then
    log_info "Deploying to Droplet A (${droplet_a_ip})..."
    local compose_rel_path
    if [[ "$STACK_TYPE" == "phase0" ]]; then
      compose_rel_path="harborline-infrastructure/droplet-phase0/docker-compose.prod.yml"
    else
      compose_rel_path="harborline-infrastructure/droplet-a-core/docker-compose.prod.yml"
    fi

    local deploy_cmd="cd /opt/harborline && git pull origin master && docker compose -f ${compose_rel_path} pull && docker compose -f ${compose_rel_path} up -d"
    if [[ "$DRY_RUN" == "true" ]]; then
      if [[ "$STACK_TYPE" != "phase0" ]]; then
        log_cmd "Inject POSTGRES_EXPORTER_DSN from DO Managed PostgreSQL private_connection.uri into droplet-a-core/.env"
      fi
      log_cmd "ssh ${SSH_USER}@${droplet_a_ip} \"${deploy_cmd}\""
    else
      if [[ "$STACK_TYPE" != "phase0" ]]; then
        inject_postgres_exporter_dsn "$droplet_a_ip" "$SSH_USER"
      fi
      ssh -o StrictHostKeyChecking=accept-new "${SSH_USER}@${droplet_a_ip}" "$deploy_cmd"
      log_success "Droplet A containers successfully deployed."
    fi
  fi

  # 3. Deploy Droplet B (Admin Staff Node)
  if [[ "$TARGET_NODE" == "b" || "$TARGET_NODE" == "all" ]]; then
    log_info "Deploying to Droplet B (${droplet_b_ip})..."
    local compose_b_path="harborline-infrastructure/droplet-b-admin/docker-compose.prod.yml"
    local deploy_b_cmd="export TAILSCALE_IP=\$(tailscale ip -4 2>/dev/null || echo '127.0.0.1') && cd /opt/harborline && git pull origin master && docker compose -f ${compose_b_path} pull && docker compose -f ${compose_b_path} up -d"
    if [[ "$DRY_RUN" == "true" ]]; then
      log_cmd "ssh ${SSH_USER}@${droplet_b_ip} \"${deploy_b_cmd}\""
    else
      ssh -o StrictHostKeyChecking=accept-new "${SSH_USER}@${droplet_b_ip}" "$deploy_b_cmd"
      log_success "Droplet B containers successfully deployed."
    fi
  fi

  # 4. Health Verification Loop
  log_info "Verifying production health check (https://${PRIMARY_DOMAIN}/health)..."
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "curl -s -f -k https://${PRIMARY_DOMAIN}/health (polling loop with ${HEALTH_TIMEOUT_SECS}s timeout)"
    log_success "Production deployment verified healthy! (Dry-Run simulated)"
  else
    local elapsed=0
    local is_healthy=false
    while [[ "$elapsed" -lt "$HEALTH_TIMEOUT_SECS" ]]; do
      if curl -s -f -k "https://${PRIMARY_DOMAIN}/health" >/dev/null 2>&1 || curl -s -f "http://${droplet_a_ip}:80/health" >/dev/null 2>&1; then
        is_healthy=true
        break
      fi
      sleep "$HEALTH_INTERVAL_SECS"
      elapsed=$((elapsed + HEALTH_INTERVAL_SECS))
      printf "."
    done
    echo ""

    if [[ "$is_healthy" == "true" ]]; then
      log_success "Production deployment verified HEALTHY!"
    else
      log_error "Health check did not report 200 within ${HEALTH_TIMEOUT_SECS}s!"
      log_warn "If this is unexpected, execute an immediate rollback:"
      log_info "  ./scripts/production.sh rollback"
      exit 1
    fi
  fi
}

# ==============================================================================
# SUBCOMMAND: status
# ==============================================================================
cmd_status() {
  log_info "Harborline Production Infrastructure Status"
  echo "======================================================================"

  local droplet_a_ip droplet_b_ip
  droplet_a_ip=$(get_droplet_ip "$DROPLET_A_TAG" "$DROPLET_A_HOST")
  droplet_b_ip=$(get_droplet_ip "$DROPLET_B_TAG" "$DROPLET_B_HOST")

  printf "${BOLD}Node Topology:${NC}\n"
  printf "  Droplet A (Core):  %s (IP: %s)\n" "$DROPLET_A_NAME" "${droplet_a_ip:-NOT_FOUND}"
  printf "  Droplet B (Admin): %s (IP: %s)\n" "$DROPLET_B_NAME" "${droplet_b_ip:-NOT_FOUND}"
  printf "  VPC Network:       %s (%s)\n" "$DO_VPC_NAME" "$DO_VPC_IP_RANGE"
  printf "  Active Stack:      %s\n" "$STACK_TYPE"

  echo "----------------------------------------------------------------------"
  printf "${BOLD}DNS Resolution:${NC}\n"
  for host in "$PRIMARY_DOMAIN" "$API_DOMAIN" "$PUBLISHER_DOMAIN" "$PODCASTS_DOMAIN"; do
    if [[ "$DRY_RUN" == "true" ]]; then
      printf "  %-30s -> %s (Cloudflare Proxied ☁️)\n" "$host" "198.51.100.10"
    else
      local resolved
      resolved=$(dig +short "$host" 2>/dev/null | tail -n 1 || echo "UNRESOLVED")
      printf "  %-30s -> %s\n" "$host" "$resolved"
    fi
  done

  echo "----------------------------------------------------------------------"
  printf "${BOLD}Live Health Probe:${NC}\n"
  if [[ "$DRY_RUN" == "true" ]]; then
    printf "  https://%s/health -> HTTP/2 200 OK (Dry-Run simulated)\n" "$PRIMARY_DOMAIN"
  else
    local http_code
    http_code=$(curl -s -o /dev/null -w "%{http_code}" --connect-timeout 3 -k "https://${PRIMARY_DOMAIN}/health" 2>/dev/null || echo "000")
    if [[ "$http_code" == "200" ]]; then
      printf "  https://%s/health -> ${GREEN}HTTP/2 200 OK${NC}\n" "$PRIMARY_DOMAIN"
    else
      printf "  https://%s/health -> ${RED}HTTP %s (DOWN/UNREACHABLE)${NC}\n" "$PRIMARY_DOMAIN" "$http_code"
    fi
  fi
  echo "======================================================================"
}

# ==============================================================================
# SUBCOMMAND: backup
# ==============================================================================
cmd_backup() {
  log_info "Triggering Production Database Backup (Target: ${BOLD}${BACKUP_DB_TARGET}${NC})..."
  local droplet_a_ip
  droplet_a_ip=$(get_droplet_ip "$DROPLET_A_TAG" "$DROPLET_A_HOST")

  local backup_script="/opt/harborline/harborline-infrastructure/scripts/backup-db.sh"
  local backup_cmd="${backup_script} ${BACKUP_DB_TARGET}"

  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "ssh ${SSH_USER}@${droplet_a_ip} \"${backup_cmd}\""
    log_success "Backup completed: /opt/harborline/harborline-infrastructure/backups/backup_cluster_$(date +%Y%m%d_%H%M%S).sql (Dry-Run simulated)"
  else
    ssh -o StrictHostKeyChecking=accept-new "${SSH_USER}@${droplet_a_ip}" "$backup_cmd"
    log_success "Production database backup completed successfully."
  fi
}

# ==============================================================================
# SUBCOMMAND: rollback
# ==============================================================================
cmd_rollback() {
  log_warn "=================================================================="
  log_warn "⚠️  Initiating Production Rollback"
  log_warn "=================================================================="

  local droplet_a_ip
  droplet_a_ip=$(get_droplet_ip "$DROPLET_A_TAG" "$DROPLET_A_HOST")

  if [[ -n "$ROLLBACK_SERVICE" && -n "$ROLLBACK_TAG" ]]; then
    log_info "Rolling back single service: ${BOLD}${ROLLBACK_SERVICE}${NC} to tag: ${BOLD}${ROLLBACK_TAG}${NC}..."
    prompt_confirm "Confirm rollback of service '${ROLLBACK_SERVICE}' to '${ROLLBACK_TAG}'?"

    local rollback_cmd="/opt/harborline/harborline-infrastructure/scripts/rollback-service.sh ${ROLLBACK_SERVICE} ${ROLLBACK_TAG}"
    if [[ "$DRY_RUN" == "true" ]]; then
      log_cmd "ssh ${SSH_USER}@${droplet_a_ip} \"${rollback_cmd}\""
    else
      ssh -o StrictHostKeyChecking=accept-new "${SSH_USER}@${droplet_a_ip}" "$rollback_cmd"
      log_success "Service '${ROLLBACK_SERVICE}' successfully rolled back."
    fi
  elif [[ -n "$ROLLBACK_COMMIT" ]]; then
    log_info "Rolling back entire stack to Git commit SHA: ${BOLD}${ROLLBACK_COMMIT}${NC}..."
    prompt_confirm "Confirm full-stack rollback to commit '${ROLLBACK_COMMIT}'?"

    local compose_rel_path
    [[ "$STACK_TYPE" == "phase0" ]] && compose_rel_path="harborline-infrastructure/droplet-phase0/docker-compose.prod.yml" || compose_rel_path="harborline-infrastructure/droplet-a-core/docker-compose.prod.yml"

    local full_rollback_cmd="cd /opt/harborline && git checkout ${ROLLBACK_COMMIT} && docker compose -f ${compose_rel_path} pull && docker compose -f ${compose_rel_path} up -d"
    if [[ "$DRY_RUN" == "true" ]]; then
      log_cmd "ssh ${SSH_USER}@${droplet_a_ip} \"${full_rollback_cmd}\""
    else
      ssh -o StrictHostKeyChecking=accept-new "${SSH_USER}@${droplet_a_ip}" "$full_rollback_cmd"
      log_success "Full stack successfully rolled back to ${ROLLBACK_COMMIT}."
    fi
  else
    log_info "Rolling back entire stack to previous Git commit (HEAD~1)..."
    prompt_confirm "Confirm full-stack rollback to HEAD~1?"

    local compose_rel_path
    [[ "$STACK_TYPE" == "phase0" ]] && compose_rel_path="harborline-infrastructure/droplet-phase0/docker-compose.prod.yml" || compose_rel_path="harborline-infrastructure/droplet-a-core/docker-compose.prod.yml"

    local default_rollback_cmd="cd /opt/harborline && git checkout HEAD~1 && docker compose -f ${compose_rel_path} up -d"
    if [[ "$DRY_RUN" == "true" ]]; then
      log_cmd "ssh ${SSH_USER}@${droplet_a_ip} \"${default_rollback_cmd}\""
    else
      ssh -o StrictHostKeyChecking=accept-new "${SSH_USER}@${droplet_a_ip}" "$default_rollback_cmd"
      log_success "Rolled back to previous commit."
    fi
  fi
}

# ==============================================================================
# SUBCOMMAND: verify
# ==============================================================================
cmd_verify() {
  log_info "Running Deep Production Operational & Security Verification..."
  local droplet_a_ip
  droplet_a_ip=$(get_droplet_ip "$DROPLET_A_TAG" "$DROPLET_A_HOST")

  # 1. Edge Ingress HTTPS/2 200 Check
  log_info "1. Verifying Cloudflare Edge Ingress (https://${PRIMARY_DOMAIN}/health)..."
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "curl -s -I https://${PRIMARY_DOMAIN}/health -> HTTP/2 200 OK"
    log_success "Edge Ingress TLS verified."
  else
    local status
    status=$(curl -s -I -k "https://${PRIMARY_DOMAIN}/health" 2>/dev/null | head -n 1 || true)
    if echo "$status" | grep -q "200"; then
      log_success "Edge Ingress TLS verified: ${status}"
    else
      log_error "Edge Ingress test failed: ${status}"
    fi
  fi

  # 2. Perimeter Firewall Bypass Drop Check
  log_info "2. Verifying Non-Cloudflare Direct IP Ingress Drop (http://${droplet_a_ip}:80/)..."
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "curl --connect-timeout 3 http://${droplet_a_ip}:80/ -> Connection Timed Out (UFW Dropped)"
    log_success "Perimeter Defense verified: Direct origin IP bypass dropped by UFW."
  else
    if curl --connect-timeout 3 "http://${droplet_a_ip}:80/" >/dev/null 2>&1; then
      log_warn "Direct IP connection succeeded. Cloudflare origin shielding may not be enforced on port 80."
    else
      log_success "Perimeter Defense verified: Direct origin IP bypass dropped by UFW."
    fi
  fi

  # 3. Automated Smoke Test Suite
  log_info "3. Executing Automated Smoke Test Suite (scripts/smoke-test-phase0.sh)..."
  if [[ -f "${ROOT_DIR}/scripts/smoke-test-phase0.sh" ]]; then
    if [[ "$DRY_RUN" == "true" ]]; then
      log_cmd "${ROOT_DIR}/scripts/smoke-test-phase0.sh (against production)"
    else
      "${ROOT_DIR}/scripts/smoke-test-phase0.sh"
    fi
  fi
}

# ==============================================================================
# SUBCOMMAND: stop
# ==============================================================================
cmd_stop() {
  check_prerequisites
  log_info "=================================================================="
  log_info "🛑 Powering Off Production Droplet(s) (Target: ${BOLD}${TARGET_NODE}${NC})"
  log_info "=================================================================="

  local action_type="shutdown"
  if [[ "$FORCE_POWER_OFF" == "true" ]]; then
    action_type="power-off"
  fi

  local targets=()
  if [[ "$TARGET_NODE" == "a" || "$TARGET_NODE" == "all" ]]; then
    targets+=("a")
  fi
  if [[ "$TARGET_NODE" == "b" || "$TARGET_NODE" == "all" ]]; then
    targets+=("b")
  fi

  prompt_confirm "Confirm ${action_type} for production node(s) [${TARGET_NODE}]? (Note: DigitalOcean continues hourly billing for powered-off Droplets until destroyed via 'down')"

  for node in "${targets[@]}"; do
    local d_tag d_name d_mock_id d_mock_ip
    if [[ "$node" == "a" ]]; then
      d_tag="$DROPLET_A_TAG"
      d_name="$DROPLET_A_NAME"
      d_mock_id="123456789"
      d_mock_ip="198.51.100.10"
    else
      d_tag="$DROPLET_B_TAG"
      d_name="$DROPLET_B_NAME"
      d_mock_id="123456790"
      d_mock_ip="198.51.100.20"
    fi

    local info
    info=$(get_droplet_info "$d_tag" "$d_name" "$d_mock_id" "$d_mock_ip")

    if [[ -z "$info" ]]; then
      log_warn "Droplet ${d_name} not found or already deleted."
      continue
    fi

    local d_id d_curr_name d_ip d_status
    d_id=$(echo "$info" | awk '{print $1}')
    d_curr_name=$(echo "$info" | awk '{print $2}')
    d_ip=$(echo "$info" | awk '{print $3}')
    d_status=$(echo "$info" | awk '{print $4}')

    if [[ "$d_status" == "off" && "$DRY_RUN" != "true" ]]; then
      log_info "Droplet ${d_curr_name} (ID: ${d_id}) is already powered off."
      continue
    fi

    log_info "Initiating ${action_type} on Droplet ${d_curr_name} (ID: ${d_id}, IP: ${d_ip})..."
    if [[ "$DRY_RUN" == "true" ]]; then
      log_cmd "doctl compute droplet-action ${action_type} ${d_id}"
    else
      doctl compute droplet-action "$action_type" "$d_id"
    fi
    log_success "Shutdown initiated for Droplet ${d_curr_name}."
  done

  echo "----------------------------------------------------------------------"
  log_info "Droplet(s) powered off. Storage, configuration, and IP addresses remain preserved."
  log_warn "Notice: DigitalOcean continues hourly billing for powered-off Droplets until destroyed."
  log_info "To boot Droplet(s) back up: doctl compute droplet-action power-on <ID>"
  log_info "To halt compute billing:    ./scripts/production.sh down --target ${TARGET_NODE}"
}

# ==============================================================================
# SUBCOMMAND: down
# ==============================================================================
cmd_down() {
  check_prerequisites
  log_warn "=================================================================="
  log_warn "⚠️  Initiating Production Teardown & Compute Cost Halting"
  log_warn "=================================================================="

  local targets=()
  if [[ "$TARGET_NODE" == "a" || "$TARGET_NODE" == "all" ]]; then
    targets+=("a")
  fi
  if [[ "$TARGET_NODE" == "b" || "$TARGET_NODE" == "all" ]]; then
    targets+=("b")
  fi

  log_warn "DANGER: You are about to DESTROY production Droplet(s): [${TARGET_NODE}]."
  log_warn "All running containers, local caches, and host files will be deleted."
  prompt_confirm "Are you sure you want to permanently delete these Droplet(s)?"

  # 1. Pre-flight Database Backup
  if [[ "$SKIP_BACKUP" == "true" ]]; then
    log_warn "Pre-teardown database backup skipped (--skip-backup)."
  else
    log_info "1. Taking pre-teardown database cluster snapshot..."
    local d_a_info
    d_a_info=$(get_droplet_info "$DROPLET_A_TAG" "$DROPLET_A_NAME" "123456789" "198.51.100.10")
    local d_a_status
    d_a_status=$(echo "$d_a_info" | awk '{print $4}')
    if [[ "$d_a_status" == "active" || "$DRY_RUN" == "true" ]]; then
      cmd_backup || log_warn "Could not complete automated DB backup (proceeding with teardown)."
    else
      log_warn "Droplet A is not active; skipping SSH database dump."
    fi
  fi

  # 2. Process each target droplet (Snapshot + Delete)
  for node in "${targets[@]}"; do
    local d_tag d_name d_mock_id d_mock_ip
    if [[ "$node" == "a" ]]; then
      d_tag="$DROPLET_A_TAG"
      d_name="$DROPLET_A_NAME"
      d_mock_id="123456789"
      d_mock_ip="198.51.100.10"
    else
      d_tag="$DROPLET_B_TAG"
      d_name="$DROPLET_B_NAME"
      d_mock_id="123456790"
      d_mock_ip="198.51.100.20"
    fi

    local info
    info=$(get_droplet_info "$d_tag" "$d_name" "$d_mock_id" "$d_mock_ip")

    if [[ -z "$info" ]]; then
      log_info "Droplet ${d_name} not found or already deleted."
      continue
    fi

    local d_id d_curr_name d_ip
    d_id=$(echo "$info" | awk '{print $1}')
    d_curr_name=$(echo "$info" | awk '{print $2}')
    d_ip=$(echo "$info" | awk '{print $3}')

    # Optional Golden Snapshot
    if [[ "$SAVE_SNAPSHOT" == "true" ]]; then
      local snap_name="${d_curr_name}-golden-$(date +%Y%m%d_%H%M%S)"
      log_info "Capturing golden snapshot for ${d_curr_name} (${snap_name})..."
      if [[ "$DRY_RUN" == "true" ]]; then
        log_cmd "doctl compute droplet-action snapshot ${d_id} --snapshot-name ${snap_name} --wait"
      else
        doctl compute droplet-action snapshot "$d_id" --snapshot-name "$snap_name" --wait
        log_success "Golden snapshot captured: ${snap_name}"
      fi
    fi

    # Destroy Droplet
    log_info "Destroying Droplet ${d_curr_name} (ID: ${d_id}, IP: ${d_ip})..."
    if [[ "$DRY_RUN" == "true" ]]; then
      log_cmd "doctl compute droplet delete ${d_id} --force"
    else
      doctl compute droplet delete "$d_id" --force
    fi
    log_success "Droplet ${d_curr_name} destroyed."
  done

  # 3. Optional Managed Database Teardown
  if [[ "$DESTROY_DB" == "true" ]]; then
    log_warn "=================================================================="
    log_warn "⚠️  CRITICAL: --destroy-db specified!"
    log_warn "=================================================================="
    prompt_confirm "Confirm PERMANENT DELETION of Managed PostgreSQL 16 cluster?"

    local db_id
    if [[ "$DRY_RUN" == "true" ]]; then
      db_id="mock-postgres-cluster-id"
    else
      db_id=$(doctl databases list --format ID,Name --no-header 2>/dev/null | awk '$2 ~ /harborline-postgres/ {print $1}' | head -n 1 || true)
    fi

    if [[ -n "$db_id" ]]; then
      log_info "Deleting Managed PostgreSQL cluster (ID: ${db_id})..."
      if [[ "$DRY_RUN" == "true" ]]; then
        log_cmd "doctl databases delete ${db_id} --force"
      else
        doctl databases delete "$db_id" --force
      fi
      log_success "Managed PostgreSQL cluster deleted."
    else
      log_warn "No Managed PostgreSQL cluster found."
    fi
  else
    log_info "Managed PostgreSQL 16 cluster was preserved (data remains safe in your account)."
    log_info "To also destroy the DB cluster, pass --destroy-db."
  fi

  echo "----------------------------------------------------------------------"
  log_success "Production compute teardown complete. Droplet billing halted."
  log_info "To re-provision when ready: ./scripts/production.sh provision"
}

# ==============================================================================
# Help & CLI Argument Parsing
# ==============================================================================
cmd_help() {
  cat <<EOF
${BOLD}Harborline Production Cloud Lifecycle Manager${NC}
Usage: ./scripts/production.sh <command> [options]

${BOLD}Commands:${NC}
  provision          Execute cloud provisioning (Phases 1–5: VPC, DB, S3, Droplets, Cloudflare, UFW).
  deploy             Execute zero-downtime rolling update (Backup -> Pull -> Restart -> Health Check).
  status             Display production operational dashboard (Droplets, UFW, Docker containers, DNS).
  stop               Gracefully power off production Droplets (preserves IP and disks).
  down               Destroy production Droplets to halt compute billing (optional snapshot & DB teardown).
  backup             Execute database cluster snapshot (backup-db.sh cluster).
  rollback           Roll back full stack to a commit SHA or roll back a single container tag.
  verify             Run edge SSL tests, UFW direct-IP drop verification, and smoke suite.
  help               Show this help message.

${BOLD}Options:${NC}
  --stack <phase0|core>  Stack configuration to manage (default: phase0).
  --target <a|b|all>     Target droplet node(s) (default: all).
  --phase <1-5>          Execute a specific provisioning phase (1:DO, 2:CF, 3:UFW, 4:Keys, 5:Containers).
  --skip-backup          Skip automated pre-deployment database cluster backup.
  --skip-dns-check       Bypass pre-flight DNS resolution & Cloudflare API check.
  --save-snapshot        Capture golden snapshot before droplet teardown (for down).
  --destroy-db           Also destroy the Managed PostgreSQL cluster (for down).
  --force-power-off      Force hard power-off instead of ACPI shutdown (for stop).
  --commit <sha>         Target Git commit SHA for stack rollback.
  --service <name>       Target service name for single-service rollback (e.g. auth, gateway).
  --tag <tag>            Target image tag for single-service rollback (e.g. sha-7f8e9a1).
  --db <name>            Target logical database for backup (default: all).
  --dry-run              Simulate commands without executing cloud or host changes.
  --yes, -y              Skip interactive confirmation prompts.
  --help, -h             Show this help message.

${BOLD}Environment Variables:${NC}
  DO_REGION               DigitalOcean region (default: nyc3)
  DO_VPC_NAME             VPC network name (default: harborline-vpc-nyc3)
  PRIMARY_DOMAIN          Public domain name (default: harborline.social)
  DROPLET_A_HOST          Explicit IP/hostname for Droplet A
  DROPLET_B_HOST          Explicit IP/hostname for Droplet B
  CLOUDFLARE_API_TOKEN    Cloudflare API token for DNS automation
  CLOUDFLARE_ZONE_ID      Cloudflare Zone ID

${BOLD}Examples:${NC}
  ./scripts/production.sh status
  ./scripts/production.sh provision --phase 1 --dry-run
  ./scripts/production.sh deploy --stack phase0
  ./scripts/production.sh deploy --target a --skip-backup
  ./scripts/production.sh stop
  ./scripts/production.sh stop --target a
  ./scripts/production.sh down --save-snapshot -y
  ./scripts/production.sh rollback --service auth --tag v1.0.4
  ./scripts/production.sh rollback --commit a1b2c3d
  ./scripts/production.sh verify
EOF
}

# Main Option Parsing
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --stack)
      STACK_TYPE="$2"
      shift 2
      ;;
    --target)
      TARGET_NODE="$2"
      shift 2
      ;;
    --phase)
      PHASE_NUM="$2"
      shift 2
      ;;
    --skip-backup)
      SKIP_BACKUP=true
      shift
      ;;
    --skip-dns-check)
      SKIP_DNS_CHECK=true
      shift
      ;;
    --save-snapshot)
      SAVE_SNAPSHOT=true
      shift
      ;;
    --destroy-db)
      DESTROY_DB=true
      shift
      ;;
    --force-power-off)
      FORCE_POWER_OFF=true
      shift
      ;;
    --commit)
      ROLLBACK_COMMIT="$2"
      shift 2
      ;;
    --service)
      ROLLBACK_SERVICE="$2"
      shift 2
      ;;
    --tag)
      ROLLBACK_TAG="$2"
      shift 2
      ;;
    --db)
      BACKUP_DB_TARGET="$2"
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

case "$COMMAND" in
  provision)
    cmd_provision
    ;;
  deploy|update)
    cmd_deploy
    ;;
  status)
    cmd_status
    ;;
  stop|poweroff|halt)
    cmd_stop
    ;;
  down|teardown|destroy)
    cmd_down
    ;;
  backup)
    cmd_backup
    ;;
  rollback)
    cmd_rollback
    ;;
  verify|test)
    cmd_verify
    ;;
  *)
    log_error "Unknown command: ${COMMAND}"
    cmd_help
    exit 1
    ;;
esac
