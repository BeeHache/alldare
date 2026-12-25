#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Ephemeral Dual-Droplet Staging Lifecycle Manager
# ==============================================================================
# Automates the Ephemeral Staging Strategy (Snapshot & Destroy) defined in:
# docs/operations/ephemeral_staging_runbook.md
#
# Supports managing either Droplet A (Core Public Gateway & BFF),
# Droplet B (Isolated Staff Operations & Feature Flags), or both in concert.
#
# Commands:
#   up / spin-up       Launch staging Droplet(s) from latest golden snapshot(s),
#                      update DNS, deploy master trunk, and verify health.
#   down / teardown    Optional new golden snapshot capture, snapshot pruning,
#                      and droplet destruction to stop compute billing.
#   status             Show active staging Droplet states, IPs, DNS, and snapshots.
#   test               Execute automated functional test suite against staging node(s).
#   setup              One-time initial golden snapshot creation from scratch.
#   help               Display detailed command usage and options.
#
# Options:
#   --droplet, -d <t>  Target droplet: 'core' (Droplet A), 'admin' (Droplet B),
#                      or 'both' (default: core).
#   --stack, -s <t>    Target stack for Droplet A: 'core' (Full Platform)
#                      or 'phase0' (Publisher Studio & RSS) (default: core).
#   --all              Alias for '--droplet both'.
#   --dry-run          Print all actions and commands without executing state changes.
#   --size <size>      Droplet A size (default: s-4vcpu-8gb).
#   --admin-size <sz>  Droplet B size (default: s-2vcpu-4gb).
#   --region <region>  DO region (default: nyc3).
#   --vpc <name>       DO VPC name (default: harborline-vpc-nyc3).
#   --snapshot <name>  Explicit snapshot name or ID for Droplet A.
#   --admin-snapshot <s> Explicit snapshot name or ID for Droplet B.
#   --save-snapshot    Capture updated golden snapshot(s) before teardown.
#   --prune <count>    Retain only the N most recent golden snapshots (default: 2).
#   --yes / -y         Auto-approve destructive actions (no confirmation prompt).
#   --help / -h        Show help message.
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

# ------------------------------------------------------------------------------
# Configuration Defaults (overridable via environment)
# ------------------------------------------------------------------------------
# Droplet A (Core Public Platform)
CORE_DROPLET_NAME="${STAGING_DROPLET_NAME:-harborline-staging}"
CORE_TAG="${STAGING_TAG:-harborline-staging}"
CORE_SNAPSHOT_PREFIX="${SNAPSHOT_PREFIX:-harborline-staging-golden-}"
CORE_SIZE="${STAGING_SIZE:-s-4vcpu-8gb-intel}"

# Droplet B (Air-Gapped Staff Admin Enclave)
ADMIN_DROPLET_NAME="${STAGING_ADMIN_DROPLET_NAME:-harborline-admin-staging}"
ADMIN_TAG="${STAGING_ADMIN_TAG:-harborline-admin-staging}"
ADMIN_SNAPSHOT_PREFIX="${ADMIN_SNAPSHOT_PREFIX:-harborline-admin-staging-golden-}"
ADMIN_SIZE="${STAGING_ADMIN_SIZE:-s-2vcpu-4gb-intel}"
ADMIN_INTERNAL_HOST="${STAGING_ADMIN_INTERNAL_HOST:-harborline-admin-staging-node}"
STAGING_ADMIN_URL="${STAGING_ADMIN_URL:-http://harborline-admin-staging-node}"

# Ephemeral Staging Mocks Droplet (Hosts mock-oauth2 outside Droplet A & B)
MOCKS_DROPLET_NAME="${STAGING_MOCKS_DROPLET_NAME:-harborline-mocks-staging}"
MOCKS_TAG="${STAGING_MOCKS_TAG:-harborline-mocks-staging}"
MOCKS_SIZE="${STAGING_MOCKS_SIZE:-s-1vcpu-1gb}"
MOCKS_IMAGE="${STAGING_MOCKS_IMAGE:-ubuntu-24-04-x64}"

# Network & Cloud Settings
DO_REGION="${DO_REGION:-nyc3}"
DO_VPC_NAME="${DO_VPC_NAME:-harborline-vpc-nyc3}"
STAGING_DOMAIN="${STAGING_DOMAIN:-staging.harborline.social}"
STAGING_PUBLISHER_DOMAIN="${STAGING_PUBLISHER_DOMAIN:-publisher-staging.harborline.social}"
STAGING_API_DOMAIN="${STAGING_API_DOMAIN:-api-staging.harborline.social}"
STAGING_MEDIA_DOMAIN="${STAGING_MEDIA_DOMAIN:-media-staging.harborline.social}"
STAGING_CDN_DOMAIN="${STAGING_CDN_DOMAIN:-cdn-staging.harborline.social}"
STAGING_PODCASTS_DOMAIN="${STAGING_PODCASTS_DOMAIN:-podcasts-staging.harborline.social}"
STAGING_MOCK_OAUTH2_DOMAIN="${STAGING_MOCK_OAUTH2_DOMAIN:-mock-oauth2-staging.harborline.social}"

# DNS & Security
CLOUDFLARE_API_TOKEN="${CLOUDFLARE_API_TOKEN:-}"
CLOUDFLARE_ZONE_ID="${CLOUDFLARE_ZONE_ID:-}"
TS_AUTHKEY="${TS_AUTHKEY:-}"
HEALTH_TIMEOUT_SECS="${HEALTH_TIMEOUT_SECS:-180}"
HEALTH_INTERVAL_SECS="${HEALTH_INTERVAL_SECS:-5}"
SSH_USER="${SSH_USER:-root}"

# Staging Logical Databases (Option 1: Hosted on existing Managed Postgres cluster)
STAGING_DATABASES=(
  "harborline_auth_staging"
  "harborline_profiles_staging"
  "harborline_podcasts_staging"
  "harborline_media_staging"
  "harborline_financial_staging"
  "harborline_posts_staging"
  "harborline_feeds_staging"
  "harborline_comments_staging"
  "harborline_admin_staging"
  "unleash_staging"
)

# Staging PgBouncer Transaction Pool Specs (pool_name:db_name:size)
STAGING_PGBOUNCER_POOLS=(
  "auth-staging-pool:harborline_auth_staging:2"
  "posts-staging-pool:harborline_posts_staging:2"
  "feeds-staging-pool:harborline_feeds_staging:2"
  "podcasts-staging-pool:harborline_podcasts_staging:2"
  "profiles-staging-pool:harborline_profiles_staging:1"
  "comments-staging-pool:harborline_comments_staging:1"
  "media-staging-pool:harborline_media_staging:1"
  "financial-staging-pool:harborline_financial_staging:1"
  "admin-staging-pool:harborline_admin_staging:1"
  "unleash-staging-pool:unleash_staging:1"
)

# DigitalOcean Spaces S3 Object Storage & CDN (Staging)
DO_SPACES_BUCKET="${DO_SPACES_BUCKET:-${SPACES_BUCKET:-harborline-media-staging}}"
DO_SPACES_REGION="${DO_SPACES_REGION:-${SPACES_REGION:-nyc3}}"
DO_SPACES_KEY="${DO_SPACES_KEY:-${SPACES_KEY:-}}"
DO_SPACES_SECRET="${DO_SPACES_SECRET:-${SPACES_SECRET:-}}"
DO_SPACES_ORIGIN="${DO_SPACES_BUCKET}.${DO_SPACES_REGION}.digitaloceanspaces.com"
DO_SPACES_CDN_ORIGIN="${DO_SPACES_BUCKET}.${DO_SPACES_REGION}.cdn.digitaloceanspaces.com"

# Runtime Flags
TARGET_DROPLET="core"
STACK_TYPE="${STAGING_STACK:-core}"
DRY_RUN=false
AUTO_APPROVE=false
SAVE_SNAPSHOT=false
SKIP_DNS_CHECK=false
PRUNE_COUNT=2
SNAPSHOT_OVERRIDE=""
ADMIN_SNAPSHOT_OVERRIDE=""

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

get_active_droplet() {
  local tag="$1"
  if [[ "$DRY_RUN" == "true" ]]; then
    echo ""
    return 0
  fi
  doctl compute droplet list --tag-name "$tag" --format ID,Name,PublicIPv4,PrivateIPv4,Status,SizeSlug --no-header 2>/dev/null | head -n 1 || true
}

get_active_staging_droplet() {
  get_active_droplet "$CORE_TAG"
}

get_active_admin_droplet() {
  get_active_droplet "$ADMIN_TAG"
}

get_vpc_uuid() {
  if [[ "$DRY_RUN" == "true" ]]; then
    echo "mock-vpc-uuid-harborline-vpc-nyc3"
    return 0
  fi
  local vpc_id
  vpc_id=$(doctl vpcs list --format ID,Name --no-header 2>/dev/null | awk -v vpc="$DO_VPC_NAME" '$2 == vpc {print $1}' | head -n 1 || true)
  if [[ -z "$vpc_id" ]]; then
    # Fallback to default VPC in region
    vpc_id=$(doctl vpcs list --format ID,Region,Default --no-header 2>/dev/null | awk -v r="$DO_REGION" '$2 == r && $3 == "true" {print $1}' | head -n 1 || true)
  fi
  if [[ -z "$vpc_id" ]]; then
    log_error "Could not locate VPC with name '${DO_VPC_NAME}' or default VPC in region '${DO_REGION}'."
    exit 1
  fi
  echo "$vpc_id"
}

ensure_staging_databases() {
  log_info "Checking Managed PostgreSQL 16 cluster for Staging databases (Option 1)..."
  local cluster_id
  cluster_id=$(get_managed_db_cluster_id)

  if [[ -z "$cluster_id" ]]; then
    log_warn "No Managed PostgreSQL cluster located in DigitalOcean account."
    log_warn "If using containerized local postgres or external DB, ensure connection strings are configured."
    return 0
  fi

  log_info "Located Managed PostgreSQL Cluster: ${BOLD}${cluster_id}${NC}"
  local existing_dbs=""
  if [[ "$DRY_RUN" != "true" ]]; then
    existing_dbs=$(doctl databases db list "$cluster_id" --format Name --no-header 2>/dev/null | tr -d '│' | awk '{print $1}' || true)
  fi

  local created_count=0
  for db_name in "${STAGING_DATABASES[@]}"; do
    if echo "$existing_dbs" | grep -qx "$db_name"; then
      printf "  ✓ Database %-28s ${GREEN}[EXISTS]${NC}\n" "'${db_name}'"
    else
      log_info "  Provisioning logical database '${BOLD}${db_name}${NC}' on cluster ${cluster_id}..."
      if [[ "$DRY_RUN" == "true" ]]; then
        log_cmd "doctl databases db create ${cluster_id} ${db_name}"
      else
        doctl databases db create "$cluster_id" "$db_name" >/dev/null
        log_success "  Created logical database '${db_name}'."
      fi
      created_count=$((created_count + 1))
    fi
  done

  if [[ "$created_count" -gt 0 ]]; then
    log_success "Provisioned ${created_count} new logical staging database(s) on cluster ${cluster_id} (\$0 extra cost)."
  else
    log_success "All 10 logical staging databases verified on Managed PostgreSQL cluster."
  fi

  log_info "Verifying staging PgBouncer Transaction Pools (:25061)..."
  local existing_pools=""
  local pool_user="${POSTGRES_POOL_USER:-doadmin}"
  if [[ "$DRY_RUN" != "true" ]]; then
    existing_pools=$(doctl databases pool list "$cluster_id" --format Name --no-header 2>/dev/null | tr -d '│' | awk '{print $1}' || true)
  fi
  local spec pool_name p_db p_size
  for spec in "${STAGING_PGBOUNCER_POOLS[@]}"; do
    IFS=':' read -r pool_name p_db p_size <<< "$spec"
    if echo "$existing_pools" | grep -qx "$pool_name"; then
      printf "  ✓ Pool %-32s ${GREEN}[EXISTS]${NC}\n" "'${pool_name}'"
    elif [[ "$DRY_RUN" == "true" ]]; then
      log_cmd "doctl databases pool create ${cluster_id} ${pool_name} --db ${p_db} --mode transaction --size ${p_size} --user ${pool_user}"
    else
      doctl databases pool create "$cluster_id" "$pool_name" --db "$p_db" --mode transaction --size "$p_size" --user "$pool_user" >/dev/null || log_warn "  Pool '${pool_name}' skipped (cluster connection capacity reached)."
    fi
  done
}

get_staging_spaces_cdn() {
  if [[ "$DRY_RUN" == "true" ]]; then
    echo "mock-cdn-id-ccdc7b2e ${DO_SPACES_CDN_ORIGIN}"
    return 0
  fi
  doctl compute cdn list --format ID,Origin,Endpoint --no-header 2>/dev/null \
    | tr -d '│' \
    | awk -v origin="$DO_SPACES_ORIGIN" '$2 == origin {print $1, $3}' \
    | head -n 1 || true
}

ensure_spaces_credentials() {
  if [[ -n "$DO_SPACES_KEY" && -n "$DO_SPACES_SECRET" ]]; then
    return 0
  fi

  log_info "Spaces S3 credentials not found in environment."
  if [[ "$DRY_RUN" == "true" ]]; then
    DO_SPACES_KEY="DO00MOCKSPACESKEY"
    DO_SPACES_SECRET="mock-spaces-secret"
    return 0
  fi

  log_info "Creating DigitalOcean Spaces key 'harborline-spaces-staging'..."
  local key_json
  key_json=$(doctl spaces keys create "harborline-spaces-staging-$(date +%s)" --grants "bucket=;permission=fullaccess" -o json 2>/dev/null || true)
  if [[ -n "$key_json" ]]; then
    DO_SPACES_KEY=$(echo "$key_json" | jq -r '(if type == "array" then .[0] else . end).access_key // empty' 2>/dev/null || true)
    DO_SPACES_SECRET=$(echo "$key_json" | jq -r '(if type == "array" then .[0] else . end).secret_key // empty' 2>/dev/null || true)
    if [[ -n "$DO_SPACES_KEY" && -n "$DO_SPACES_SECRET" ]]; then
      log_success "Generated new Spaces Key: ${DO_SPACES_KEY}"
      if [[ -f "${ROOT_DIR}/.env.cloud" ]]; then
        cat <<EOF >> "${ROOT_DIR}/.env.cloud"

# DigitalOcean Spaces S3 (Auto-generated)
DO_SPACES_KEY=${DO_SPACES_KEY}
DO_SPACES_SECRET=${DO_SPACES_SECRET}
DO_SPACES_BUCKET=${DO_SPACES_BUCKET}
DO_SPACES_REGION=${DO_SPACES_REGION}
EOF
        log_success "Persisted Spaces S3 credentials to .env.cloud"
      fi
    fi
  fi
}

ensure_staging_spaces() {
  log_info "Checking DigitalOcean Spaces S3 & CDN configuration for Staging..."
  ensure_spaces_credentials

  # 1. Manage Bucket & S3 Configurations via manage-spaces.py
  if [[ -x "${ROOT_DIR}/scripts/cloud/manage-spaces.py" || -f "${ROOT_DIR}/scripts/cloud/manage-spaces.py" ]]; then
    log_info "Configuring Spaces bucket '${BOLD}${DO_SPACES_BUCKET}${NC}' in ${DO_SPACES_REGION}..."
    local py_args=(
      "${ROOT_DIR}/scripts/cloud/manage-spaces.py"
      --bucket "$DO_SPACES_BUCKET"
      --region "$DO_SPACES_REGION"
      --action "all"
    )
    if [[ -n "$DO_SPACES_KEY" && -n "$DO_SPACES_SECRET" ]]; then
      py_args+=(--key "$DO_SPACES_KEY" --secret "$DO_SPACES_SECRET")
    fi
    if [[ "$DRY_RUN" == "true" ]]; then
      py_args+=(--dry-run)
    fi

    python3 "${py_args[@]}" || log_warn "Spaces bucket configuration reported warnings."
  else
    log_warn "manage-spaces.py script not found at ${ROOT_DIR}/scripts/cloud/manage-spaces.py"
  fi

  # 2. DO Spaces CDN Endpoint
  local cdn_info cdn_id cdn_endpoint
  cdn_info=$(get_staging_spaces_cdn)
  cdn_id=$(echo "$cdn_info" | awk '{print $1}')
  cdn_endpoint=$(echo "$cdn_info" | awk '{print $2}')

  if [[ -z "$cdn_id" ]]; then
    log_info "Creating DigitalOcean Spaces CDN for origin '${DO_SPACES_ORIGIN}'..."
    if [[ "$DRY_RUN" == "true" ]]; then
      log_cmd "doctl compute cdn create ${DO_SPACES_ORIGIN} --ttl 3600"
      cdn_endpoint="${DO_SPACES_CDN_ORIGIN}"
    else
      doctl compute cdn create "$DO_SPACES_ORIGIN" --ttl 3600 >/dev/null 2>&1 || true
      cdn_info=$(get_staging_spaces_cdn)
      cdn_id=$(echo "$cdn_info" | awk '{print $1}')
      cdn_endpoint=$(echo "$cdn_info" | awk '{print $2}')
      log_success "Created Spaces CDN endpoint: ${cdn_endpoint} (ID: ${cdn_id})"
    fi
  else
    log_success "Spaces CDN endpoint verified: ${BOLD}${cdn_endpoint}${NC} (ID: ${cdn_id})"
  fi

  # 3. Cloudflare DNS for CDN & Media
  if [[ -x "${ROOT_DIR}/scripts/cloud/cloudflare.sh" && -n "$CLOUDFLARE_API_TOKEN" ]]; then
    log_info "Configuring Cloudflare DNS CNAME for Staging CDN..."
    local cf_args=()
    if [[ "$DRY_RUN" == "true" ]]; then
      cf_args+=(--dry-run)
    fi
    "${ROOT_DIR}/scripts/cloud/cloudflare.sh" set-record "${STAGING_CDN_DOMAIN}" "${cdn_endpoint:-$DO_SPACES_CDN_ORIGIN}" --type CNAME --proxied "${cf_args[@]}" >/dev/null 2>&1 || log_warn "Failed to set cdn-staging CNAME in Cloudflare"
    "${ROOT_DIR}/scripts/cloud/cloudflare.sh" set-record "${STAGING_MEDIA_DOMAIN}" "${STAGING_CDN_DOMAIN}" --type CNAME --proxied "${cf_args[@]}" >/dev/null 2>&1 || log_warn "Failed to set media-staging CNAME in Cloudflare"
    log_success "Cloudflare DNS CNAME configured for ${STAGING_CDN_DOMAIN} and ${STAGING_MEDIA_DOMAIN}."
  fi

  # 4. Seed public DAI test MP3 fixtures (>=32KB for DAI_MIN_AD_BYTES_IMPRESSION) via stdlib SigV4
  local sample_mp3="${ROOT_DIR}/tests/load/fixtures/sample.mp3"
  if [[ -f "$sample_mp3" && ( -x "${ROOT_DIR}/scripts/cloud/manage-spaces.py" || -f "${ROOT_DIR}/scripts/cloud/manage-spaces.py" ) ]]; then
    local seed_args=(
      "${ROOT_DIR}/scripts/cloud/manage-spaces.py"
      --bucket "$DO_SPACES_BUCKET"
      --region "$DO_SPACES_REGION"
      --action "seed-dai"
      --sample-mp3 "$sample_mp3"
    )
    if [[ -n "$DO_SPACES_KEY" && -n "$DO_SPACES_SECRET" ]]; then
      seed_args+=(--key "$DO_SPACES_KEY" --secret "$DO_SPACES_SECRET")
    fi
    if [[ "$DRY_RUN" == "true" ]]; then
      seed_args+=(--dry-run)
    fi
    python3 "${seed_args[@]}" || log_warn "Failed to seed public DAI fixtures in Spaces"

    local large_seed_args=(
      "${ROOT_DIR}/scripts/cloud/manage-spaces.py"
      --bucket "$DO_SPACES_BUCKET"
      --region "$DO_SPACES_REGION"
      --action "seed-large-media"
      --sample-mp3 "$sample_mp3"
    )
    if [[ -n "$DO_SPACES_KEY" && -n "$DO_SPACES_SECRET" ]]; then
      large_seed_args+=(--key "$DO_SPACES_KEY" --secret "$DO_SPACES_SECRET")
    fi
    if [[ "$DRY_RUN" == "true" ]]; then
      large_seed_args+=(--dry-run)
    fi
    python3 "${large_seed_args[@]}" || log_warn "Failed to seed ~150 MiB large media fixture in Spaces"
  fi

  # 5. Deploy & sync Cloudflare Podcast Edge Worker (staging)
  if [[ -x "${ROOT_DIR}/scripts/cloud/deploy-cloudflare-worker.sh" && -n "${CLOUDFLARE_API_TOKEN:-}" ]]; then
    log_info "Deploying Cloudflare Podcast Edge Worker (staging)..."
    local worker_args=(--env staging)
    if [[ "$DRY_RUN" == "true" ]]; then
      worker_args+=(--dry-run)
    fi
    EDGE_WORKER_HMAC_SECRET="${EDGE_WORKER_HMAC_SECRET:-${GATEWAY_INTERNAL_SECRET:-}}" \
      "${ROOT_DIR}/scripts/cloud/deploy-cloudflare-worker.sh" "${worker_args[@]}" \
      || log_warn "Cloudflare Worker deployment reported warnings."
  fi
}

get_latest_snapshot() {
  local prefix="$1"
  local override="$2"

  if [[ -n "$override" ]]; then
    echo "$override"
    return 0
  fi

  if [[ "$DRY_RUN" == "true" ]]; then
    echo "mock-snapshot-id-${prefix}latest"
    return 0
  fi

  local snapshot_id
  snapshot_id=$(doctl compute snapshot list --resource droplet --format ID,Name,CreatedAt --no-header 2>/dev/null \
    | grep "$prefix" \
    | sort -k3,3r \
    | head -n 1 \
    | awk '{print $1}' || true)

  if [[ -z "$snapshot_id" ]]; then
    log_error "No snapshots found matching prefix '${prefix}'."
    log_info "Run './scripts/staging.sh setup --droplet <core|admin>' to create the initial golden snapshot."
    exit 1
  fi
  echo "$snapshot_id"
}

get_latest_golden_snapshot() {
  get_latest_snapshot "$CORE_SNAPSHOT_PREFIX" "$SNAPSHOT_OVERRIDE"
}

get_latest_admin_snapshot() {
  get_latest_snapshot "$ADMIN_SNAPSHOT_PREFIX" "$ADMIN_SNAPSHOT_OVERRIDE"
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
  local proxied="${3:-true}"

  if [[ -n "${CLOUDFLARE_API_TOKEN:-}" && -z "${CLOUDFLARE_ZONE_ID:-}" && "${DRY_RUN:-false}" != "true" ]]; then
    local zone_domain="${CLOUDFLARE_ZONE_DOMAIN:-${STAGING_DOMAIN#*.}}"
    verify_cloudflare_credentials "$zone_domain" >/dev/null 2>&1 || true
  fi

  if [[ -z "$CLOUDFLARE_API_TOKEN" || -z "$CLOUDFLARE_ZONE_ID" ]]; then
    log_warn "Cloudflare API credentials not configured (CLOUDFLARE_API_TOKEN / CLOUDFLARE_ZONE_ID)."
    log_info "Please ensure Cloudflare DNS points to new IP: ${BOLD}${ip}${NC}"
    log_info "  DNS A record: ${domain} -> ${ip} (Proxied: ${proxied})"
    return 0
  fi

  log_info "Updating Cloudflare DNS A record for ${BOLD}${domain}${NC} to ${BOLD}${ip}${NC} (proxied=${proxied})..."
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
      --data "{\"type\":\"A\",\"name\":\"${domain}\",\"content\":\"${ip}\",\"ttl\":1,\"proxied\":${proxied}}" >/dev/null
    log_success "Updated Cloudflare DNS A record for ${domain}."
  else
    curl -s -X POST "https://api.cloudflare.com/client/v4/zones/${CLOUDFLARE_ZONE_ID}/dns_records" \
      -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" \
      -H "Content-Type: application/json" \
      --data "{\"type\":\"A\",\"name\":\"${domain}\",\"content\":\"${ip}\",\"ttl\":1,\"proxied\":${proxied}}" >/dev/null
    log_success "Created Cloudflare DNS A record for ${domain}."
  fi
}

prune_snapshots() {
  local prefix="$1"
  local keep_count="$2"
  log_info "Checking snapshots matching '${prefix}' to prune (keeping latest ${keep_count})..."

  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "doctl compute snapshot list ... (pruning '${prefix}' older than latest ${keep_count})"
    return 0
  fi

  local all_snapshots
  all_snapshots=$(doctl compute snapshot list --resource droplet --format ID,Name,CreatedAt --no-header 2>/dev/null \
    | grep "$prefix" \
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

prune_old_snapshots() {
  prune_snapshots "$CORE_SNAPSHOT_PREFIX" "$1"
}

# ------------------------------------------------------------------------------
# Command: status
# ------------------------------------------------------------------------------
cmd_status() {
  log_info "Checking Harborline Dual-Droplet Ephemeral Staging status..."
  echo "======================================================================"

  # Droplet A: Core Public Platform
  local core_droplet
  core_droplet=$(get_active_staging_droplet)
  if [[ -n "$core_droplet" ]]; then
    local c_id c_name c_pub_ip c_priv_ip c_status c_size
    c_id=$(echo "$core_droplet" | awk '{print $1}')
    c_name=$(echo "$core_droplet" | awk '{print $2}')
    c_pub_ip=$(echo "$core_droplet" | awk '{print $3}')
    c_priv_ip=$(echo "$core_droplet" | awk '{print $4}')
    c_status=$(echo "$core_droplet" | awk '{print $5}')
    c_size=$(echo "$core_droplet" | awk '{print $6}')

    printf "${GREEN}● ACTIVE DROPLET A (Platform Node):${NC} %s (ID: %s)\n" "$c_name" "$c_id"
    printf "  Active Stack:   %s\n" "$STACK_TYPE"
    printf "  Status:         %s\n" "$c_status"
    printf "  Public IPv4:    %s\n" "$c_pub_ip"
    printf "  VPC Private IP: %s\n" "$c_priv_ip"
    printf "  Size / Specs:   %s\n" "$c_size"
    printf "  Compute Cost:   ~\$0.071/hr (~\$1.70/day while active)\n"
    printf "  Edge Routes:    https://%s, https://%s\n" "$STAGING_DOMAIN" "$STAGING_API_DOMAIN"
  else
    printf "${YELLOW}○ INACTIVE DROPLET A (Core Platform):${NC} No active droplet found.\n"
    printf "  Compute Cost:   \$0.00/hr (Billing halted)\n"
  fi

  echo "----------------------------------------------------------------------"

  # Droplet B: Air-Gapped Staff Admin Enclave
  local admin_droplet
  admin_droplet=$(get_active_admin_droplet)
  if [[ -n "$admin_droplet" ]]; then
    local a_id a_name a_pub_ip a_priv_ip a_status a_size
    a_id=$(echo "$admin_droplet" | awk '{print $1}')
    a_name=$(echo "$admin_droplet" | awk '{print $2}')
    a_pub_ip=$(echo "$admin_droplet" | awk '{print $3}')
    a_priv_ip=$(echo "$admin_droplet" | awk '{print $4}')
    a_status=$(echo "$admin_droplet" | awk '{print $5}')
    a_size=$(echo "$admin_droplet" | awk '{print $6}')

    printf "${GREEN}● ACTIVE DROPLET B (Staff Admin Enclave):${NC} %s (ID: %s)\n" "$a_name" "$a_id"
    printf "  Status:         %s\n" "$a_status"
    printf "  VPC Private IP: %s\n" "$a_priv_ip"
    printf "  Public IPv4:    %s (0 open public ports)\n" "$a_pub_ip"
    printf "  Size / Specs:   %s\n" "$a_size"
    printf "  Compute Cost:   ~\$0.036/hr (~\$0.86/day while active)\n"
    printf "  Access Mesh:    Tailscale WireGuard (%s)\n" "$ADMIN_INTERNAL_HOST"
  else
    printf "${YELLOW}○ INACTIVE DROPLET B (Staff Admin Enclave):${NC} No active droplet found.\n"
    printf "  Compute Cost:   \$0.00/hr (Billing halted)\n"
  fi

  echo "----------------------------------------------------------------------"

  # Managed PostgreSQL 16 Cluster (Option 1)
  local cluster_id
  cluster_id=$(get_managed_db_cluster_id)
  if [[ -n "$cluster_id" ]]; then
    printf "${GREEN}● MANAGED POSTGRESQL 16 CLUSTER (Option 1):${NC} %s\n" "$cluster_id"
    printf "  Engine / Spec:  PostgreSQL 16 (1 vCPU / 1 GB RAM)\n"
    printf "  Private VPC:    private-harborline-postgres-prod-do-user-1620860-0.a.db.ondigitalocean.com:25060\n"
    if [[ "$DRY_RUN" == "true" ]]; then
      printf "  Staging DBs:    10/10 logical databases provisioned (Option 1: \$0 extra cost)\n"
    else
      local existing_dbs staging_count
      existing_dbs=$(doctl databases db list "$cluster_id" --format Name --no-header 2>/dev/null | tr -d '│' | awk '{print $1}' || true)
      staging_count=0
      for db_name in "${STAGING_DATABASES[@]}"; do
        if echo "$existing_dbs" | grep -qx "$db_name"; then
          staging_count=$((staging_count + 1))
        fi
      done
      printf "  Staging DBs:    %s/10 logical databases provisioned (Option 1: \$0 extra cost)\n" "$staging_count"
    fi
  else
    printf "${YELLOW}○ NO MANAGED DATABASE CLUSTER FOUND${NC}\n"
  fi

  echo "----------------------------------------------------------------------"

  # DigitalOcean Spaces S3 Bucket & CDN
  printf "${GREEN}● DIGITALOCEAN SPACES S3 BUCKET & CDN:${NC} %s\n" "$DO_SPACES_BUCKET"
  printf "  Region / Origin: %s (%s)\n" "$DO_SPACES_REGION" "$DO_SPACES_ORIGIN"
  local cdn_info cdn_endpoint
  cdn_info=$(get_staging_spaces_cdn)
  cdn_endpoint=$(echo "$cdn_info" | awk '{print $2}')
  if [[ -n "$cdn_endpoint" ]]; then
    printf "  CDN Endpoint:   %s\n" "$cdn_endpoint"
    printf "  CDN Domain:     %s -> %s (Proxied ☁️)\n" "$STAGING_CDN_DOMAIN" "$cdn_endpoint"
    printf "  Media Domain:   %s -> %s (Proxied ☁️)\n" "$STAGING_MEDIA_DOMAIN" "$STAGING_CDN_DOMAIN"
  else
    printf "  CDN Endpoint:   ${YELLOW}○ Not Provisioned${NC} (Run: ./scripts/staging.sh spaces)\n"
  fi
  printf "  Access Policy:  Private root, public /public/* read, 1-day temp/ purge\n"

  echo "======================================================================"
  log_info "Available Golden Snapshots (Storage: \$0.06/GB/mo):"
  
  printf "${BOLD}Core Platform Snapshots (%s*):${NC}\n" "$CORE_SNAPSHOT_PREFIX"
  if [[ "$DRY_RUN" == "true" ]]; then
    printf "  [DRY-RUN] ID: 100000001  Name: %sv1  Size: ~10 GB (~\$0.60/mo)\n" "$CORE_SNAPSHOT_PREFIX"
  else
    local core_snapshots
    core_snapshots=$(doctl compute snapshot list --resource droplet --format ID,Name,SizeGigaBytes,CreatedAt --no-header 2>/dev/null \
      | grep "$CORE_SNAPSHOT_PREFIX" || true)
    if [[ -z "$core_snapshots" ]]; then
      printf "  (None found matching prefix '%s')\n" "$CORE_SNAPSHOT_PREFIX"
    else
      echo "$core_snapshots" | while read -r s_id s_name s_size s_date; do
        printf "  ID: %-12s Name: %-34s Size: %s GB  Created: %s\n" "$s_id" "$s_name" "$s_size" "$s_date"
      done
    fi
  fi

  printf "\n${BOLD}Staff Admin Snapshots (%s*):${NC}\n" "$ADMIN_SNAPSHOT_PREFIX"
  if [[ "$DRY_RUN" == "true" ]]; then
    printf "  [DRY-RUN] ID: 200000001  Name: %sv1  Size: ~6 GB (~\$0.36/mo)\n" "$ADMIN_SNAPSHOT_PREFIX"
  else
    local admin_snapshots
    admin_snapshots=$(doctl compute snapshot list --resource droplet --format ID,Name,SizeGigaBytes,CreatedAt --no-header 2>/dev/null \
      | grep "$ADMIN_SNAPSHOT_PREFIX" || true)
    if [[ -z "$admin_snapshots" ]]; then
      printf "  (None found matching prefix '%s')\n" "$ADMIN_SNAPSHOT_PREFIX"
    else
      echo "$admin_snapshots" | while read -r s_id s_name s_size s_date; do
        printf "  ID: %-12s Name: %-34s Size: %s GB  Created: %s\n" "$s_id" "$s_name" "$s_size" "$s_date"
      done
    fi
  fi
  echo "======================================================================"
}

# ------------------------------------------------------------------------------
# Spin-up Helpers (Regional Size Fallback & Credential-Safe Ephemeral GHCR Pull)
# ------------------------------------------------------------------------------
resolve_available_droplet_size() {
  local preferred="$1"
  local snapshot_id="$2"

  if [[ "$DRY_RUN" == "true" ]]; then
    echo "$preferred"
    return 0
  fi

  local min_disk=0
  if [[ -n "$snapshot_id" ]]; then
    min_disk=$(doctl compute snapshot list --resource droplet -o json 2>/dev/null \
      | jq -r --arg sid "$snapshot_id" '.[] | select((.id|tostring) == $sid or .name == $sid) | .min_disk_size // 0' \
      | head -n 1 || echo "0")
    min_disk="${min_disk:-0}"
  fi

  local sizes_json
  sizes_json=$(doctl compute size list -o json 2>/dev/null || echo "[]")
  if [[ "$sizes_json" == "[]" || -z "$sizes_json" ]]; then
    echo "$preferred"
    return 0
  fi

  local is_preferred_ok
  is_preferred_ok=$(echo "$sizes_json" | jq -r --arg slug "$preferred" --arg reg "$DO_REGION" --argjson disk "$min_disk" \
    '.[] | select(.slug == $slug and .available == true and (.regions | index($reg)) and .disk >= $disk) | .slug' | head -n 1 || true)
  if [[ -n "$is_preferred_ok" ]]; then
    echo "$preferred"
    return 0
  fi

  local base_slug="${preferred%-intel}"
  base_slug="${base_slug%-amd}"
  local candidate
  for candidate in "$base_slug" "${base_slug}-amd" "${base_slug}-intel"; do
    local match
    match=$(echo "$sizes_json" | jq -r --arg slug "$candidate" --arg reg "$DO_REGION" --argjson disk "$min_disk" \
      '.[] | select(.slug == $slug and .available == true and (.regions | index($reg)) and .disk >= $disk) | .slug' | head -n 1 || true)
    if [[ -n "$match" ]]; then
      log_warn "Size '${preferred}' is unavailable in '${DO_REGION}'; falling back to '${match}'." >&2
      echo "$match"
      return 0
    fi
  done

  echo "$preferred"
}

resolve_ghcr_token() {
  if [[ -n "${GHCR_TOKEN:-}" ]]; then
    printf "%s" "$GHCR_TOKEN"
    return 0
  fi
  if command -v gh >/dev/null 2>&1; then
    gh auth token 2>/dev/null || true
  fi
}

remote_ghcr_login() {
  local target_ip="$1"
  local token
  token=$(resolve_ghcr_token)
  local ghcr_user="${GHCR_USER:-}"
  if [[ -z "$ghcr_user" ]] && command -v gh >/dev/null 2>&1; then
    ghcr_user=$(gh api user -q .login 2>/dev/null || true)
  fi
  ghcr_user="${ghcr_user:-BeeHache}"
  if [[ -n "$token" ]]; then
    printf "%s" "$token" | ssh -o StrictHostKeyChecking=accept-new "${SSH_USER}@${target_ip}" \
      "docker login ghcr.io -u '${ghcr_user}' --password-stdin >/dev/null 2>&1" || true
  fi
}

remote_ghcr_logout() {
  local target_ip="$1"
  ssh -o StrictHostKeyChecking=accept-new "${SSH_USER}@${target_ip}" \
    "docker logout ghcr.io >/dev/null 2>&1 || true; rm -f /root/.docker/config.json" || true
}

# ------------------------------------------------------------------------------
# Spin-up Droplet A (Core)
# ------------------------------------------------------------------------------
up_core_droplet() {
  log_info "Initiating Droplet A (Core Platform) Spin-Up..."
  local existing
  existing=$(get_active_staging_droplet)
  if [[ -n "$existing" ]]; then
    local d_ip
    d_ip=$(echo "$existing" | awk '{print $3}')
    log_warn "Droplet A is already running at IP: ${d_ip}."
    return 0
  fi

  local snapshot_id vpc_id ssh_keys effective_size
  snapshot_id=$(get_latest_golden_snapshot)
  vpc_id=$(get_vpc_uuid)
  ssh_keys=$(get_ssh_key_ids)
  effective_size=$(resolve_available_droplet_size "$CORE_SIZE" "$snapshot_id")

  log_info "Creating Droplet '${BOLD}${CORE_DROPLET_NAME}${NC}'..."
  log_info "  Source Snapshot: ${snapshot_id}"
  log_info "  Region:          ${DO_REGION}"
  log_info "  VPC:             ${DO_VPC_NAME} (${vpc_id})"
  log_info "  Size:            ${effective_size}"

  local droplet_output public_ip droplet_id private_ip
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "doctl compute droplet create ${CORE_DROPLET_NAME} --image ${snapshot_id} --size ${effective_size} --region ${DO_REGION} --vpc-uuid ${vpc_id} --enable-monitoring --tag-names ${CORE_TAG},ephemeral,core --wait"
    public_ip="198.51.100.42"
    private_ip="10.108.0.2"
    droplet_id="999999991"
  else
    local create_args=(
      compute droplet create "$CORE_DROPLET_NAME"
      --image "$snapshot_id"
      --size "$effective_size"
      --region "$DO_REGION"
      --vpc-uuid "$vpc_id"
      --enable-monitoring
      --tag-names "${CORE_TAG},ephemeral,core"
      --wait
      --format ID,PublicIPv4,PrivateIPv4
      --no-header
    )
    if [[ -n "$ssh_keys" ]]; then
      create_args+=(--ssh-keys "$ssh_keys")
    fi

    droplet_output=$(doctl "${create_args[@]}")
    droplet_id=$(echo "$droplet_output" | awk '{print $1}')
    public_ip=$(echo "$droplet_output" | awk '{print $2}')
    private_ip=$(echo "$droplet_output" | awk '{print $3}')
  fi

  log_success "Droplet A created successfully! (ID: ${droplet_id}, Public IP: ${public_ip}, VPC IP: ${private_ip})"

  # Update Cloudflare DNS (Core Edge Services)
  update_cloudflare_dns "$public_ip" "$STAGING_DOMAIN"
  update_cloudflare_dns "$public_ip" "$STAGING_PUBLISHER_DOMAIN"
  update_cloudflare_dns "$public_ip" "$STAGING_API_DOMAIN"
  update_cloudflare_dns "$public_ip" "$STAGING_PODCASTS_DOMAIN"

  # Sync infrastructure configuration if deploying Phase 0
  if [[ "$STACK_TYPE" == "phase0" ]]; then
    log_info "Synchronizing Phase 0 infrastructure manifests to Droplet A..."
    if [[ "$DRY_RUN" == "true" ]]; then
      log_cmd "scp -r ${ROOT_DIR}/harborline-infrastructure/droplet-phase0 ${SSH_USER}@${public_ip}:/opt/harborline/harborline-infrastructure/"
    else
      scp -o StrictHostKeyChecking=accept-new -r "${ROOT_DIR}/harborline-infrastructure/droplet-phase0" "${SSH_USER}@${public_ip}:/opt/harborline/harborline-infrastructure/" >/dev/null 2>&1 || true
    fi
  fi

  # Deploy latest master trunk
  local stack_dir="harborline-infrastructure/droplet-a-core"
  if [[ "$STACK_TYPE" == "phase0" ]]; then
    stack_dir="harborline-infrastructure/droplet-phase0"
  fi

  log_info "Deploying latest trunk on Droplet A (Stack: ${BOLD}${STACK_TYPE}${NC})..."
  local deploy_cmd="(systemctl is-active --quiet do-agent || curl -sSL https://repos.insights.digitalocean.com/install.sh | bash || true) && cd /opt/harborline && if [ -d .git ]; then git pull origin master || true; fi && if [ -d harborline-infrastructure/.git ]; then (cd harborline-infrastructure && git pull origin master || true); fi && docker network create harborline-network 2>/dev/null || true"
  if [[ -n "${TS_AUTHKEY:-}" ]]; then
    deploy_cmd+=" && (command -v tailscale >/dev/null 2>&1 || curl -fsSL https://tailscale.com/install.sh | sh)"
    deploy_cmd+=" && (tailscale status >/dev/null 2>&1 || tailscale up --authkey='${TS_AUTHKEY}' --hostname='harborline-core-staging-node' --accept-routes || true)"
  fi
  deploy_cmd+=" && export DROPLET_A_VPC_IP=${private_ip} && export DROPLET_A_TAILSCALE_IP=\$(tailscale ip -4 2>/dev/null || echo '${private_ip}')"
  if [[ "$STACK_TYPE" == "phase0" ]]; then
    deploy_cmd+=" && (cd harborline-infrastructure/droplet-a-core && docker compose -f docker-compose.staging.yml down 2>/dev/null || true)"
    deploy_cmd+=" && cd harborline-infrastructure/droplet-phase0"
    deploy_cmd+=" && if [ -d ../droplet-a-core/certs ] && [ ! -d certs ]; then cp -r ../droplet-a-core/certs certs; fi"
    deploy_cmd+=" && if [ -d ../droplet-a-core/keys ] && [ ! -d keys ]; then cp -r ../droplet-a-core/keys keys; fi"
    deploy_cmd+=" && if [ -f keys/private.pem ] && [ ! -f keys/rsa_private.pem ]; then cp keys/private.pem keys/rsa_private.pem; fi"
    deploy_cmd+=" && if [ -f keys/public.pem ] && [ ! -f keys/rsa_public.pem ]; then cp keys/public.pem keys/rsa_public.pem; fi"
    deploy_cmd+=" && if [ -f ../droplet-a-core/.env ] && [ ! -f .env ]; then cp ../droplet-a-core/.env .env; fi"
    deploy_cmd+=" && export DROPLET_PHASE0_VPC_IP=${private_ip}"
  else
    deploy_cmd+=" && (cd harborline-infrastructure/droplet-phase0 && docker compose -f docker-compose.staging.yml down 2>/dev/null || true)"
    deploy_cmd+=" && cd harborline-infrastructure/droplet-a-core"
    deploy_cmd+=" && if [ -f .env ]; then sed -i \"s|^DROPLET_A_VPC_IP=.*|DROPLET_A_VPC_IP=${private_ip}|; s|^DROPLET_A_TAILSCALE_IP=.*|DROPLET_A_TAILSCALE_IP=\${DROPLET_A_TAILSCALE_IP}|\" .env; for kv in \"DO_SPACES_BUCKET=${DO_SPACES_BUCKET}\" \"DO_SPACES_REGION=${DO_SPACES_REGION}\"; do k=\"\${kv%%=*}\"; if grep -q \"^\${k}=\" .env; then sed -i \"s|^\${k}=.*|\${kv}|\" .env; else echo \"\${kv}\" >> .env; fi; done; fi"
  fi
  deploy_cmd+=" && if [ -f docker-compose.staging.yml ]; then (docker compose -f docker-compose.staging.yml pull || true) && docker compose -f docker-compose.staging.yml up -d --remove-orphans && (docker compose -f docker-compose.staging.yml restart api 2>/dev/null || true); else (docker compose -f docker-compose.prod.yml pull || true) && docker compose -f docker-compose.prod.yml up -d --remove-orphans; fi"
  if [[ "$DRY_RUN" == "true" ]]; then
    if [[ "$STACK_TYPE" != "phase0" ]]; then
      log_cmd "Inject POSTGRES_EXPORTER_DSN from DO Managed PostgreSQL private_connection.uri into droplet-a-core/.env"
    fi
    log_cmd "ssh -o StrictHostKeyChecking=accept-new ${SSH_USER}@${public_ip} \"${deploy_cmd}\""
  else
    log_info "Waiting for SSH to become responsive on ${public_ip}..."
    local ssh_retries=0
    until ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 "${SSH_USER}@${public_ip}" "true" 2>/dev/null || [[ "$ssh_retries" -ge 12 ]]; do
      ssh_retries=$((ssh_retries + 1))
      sleep 5
    done

    if [[ "$ssh_retries" -ge 12 ]]; then
      log_error "SSH connection timed out. Droplet A auto-deploy could not be executed."
      return 1
    else
      # Wait for cloud-init to finish so sshd/network do not bounce mid-deploy
      ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 "${SSH_USER}@${public_ip}" \
        "command -v cloud-init >/dev/null 2>&1 && timeout 90 cloud-init status --wait >/dev/null 2>&1 || true; if [ ! -d /opt/harborline ] && [ -d /opt/alldare ]; then mv /opt/alldare /opt/harborline; fi; if [ ! -d /opt/harborline/harborline-infrastructure ] && [ -d /opt/harborline/alldare-infrastructure ]; then mv /opt/harborline/alldare-infrastructure /opt/harborline/harborline-infrastructure; fi; for ef in /opt/harborline/harborline-infrastructure/droplet-a-core/.env /opt/harborline/harborline-infrastructure/droplet-phase0/.env; do [ -f \"\$ef\" ] && grep -q 'ALLDARE_\|alldare_' \"\$ef\" && sed -i 's/ALLDARE_/HARBORLINE_/g; s/alldare_/harborline_/g; s/alldare\.online/harborline.social/g' \"\$ef\"; done" || true

      if [[ "$STACK_TYPE" != "phase0" && -f "${ROOT_DIR}/harborline-infrastructure/droplet-a-core/docker-compose.staging.yml" ]]; then
        scp -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 "${ROOT_DIR}/harborline-infrastructure/droplet-a-core/docker-compose.staging.yml" \
          "${SSH_USER}@${public_ip}:/opt/harborline/harborline-infrastructure/droplet-a-core/docker-compose.staging.yml" >/dev/null
      fi
      if [[ "$STACK_TYPE" != "phase0" ]]; then
        inject_postgres_exporter_dsn "$public_ip"
        if [[ -n "${MOCKS_VPC_IP:-}" ]]; then
          inject_mock_oauth2_env "$public_ip" "$MOCKS_VPC_IP"
        fi
      fi

      local deploy_attempt=0
      local deploy_rc=0
      while true; do
        deploy_attempt=$((deploy_attempt + 1))
        remote_ghcr_login "$public_ip" || true
        deploy_rc=0
        ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 "${SSH_USER}@${public_ip}" "$deploy_cmd" || deploy_rc=$?
        remote_ghcr_logout "$public_ip" || true
        if [[ "$deploy_rc" -eq 0 ]]; then
          break
        fi
        if [[ "$deploy_rc" -eq 255 && "$deploy_attempt" -lt 4 ]]; then
          log_warn "Droplet A SSH connection dropped during deploy (attempt ${deploy_attempt}/4); retrying in 5s..."
          sleep 5
          continue
        fi
        log_error "Droplet A deploy failed with exit code ${deploy_rc}."
        return 1
      done

      if [[ -f "${SCRIPT_DIR}/sync-cloudflare-ufw.sh" ]]; then
        log_info "Synchronizing Cloudflare + VPC + Tailscale UFW perimeter rules on Droplet A..."
        ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 "${SSH_USER}@${public_ip}" "bash -s -- --allow-all-ssh" < "${SCRIPT_DIR}/sync-cloudflare-ufw.sh" >/dev/null 2>&1 || true
      fi
      log_success "Droplet A master trunk deployed and containers launched."
    fi
  fi

  # Health Verification Loop
  log_info "Waiting for Droplet A health check (https://${STAGING_DOMAIN}/health or http://${public_ip}:8080/health)..."
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "curl -s -f -k https://${STAGING_DOMAIN}/health (timeout ${HEALTH_TIMEOUT_SECS}s)"
    log_success "Droplet A is HEALTHY and ready! (Dry-Run simulated)"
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
      log_success "Droplet A is HEALTHY and ready!"
      log_info "Staging Apex:      https://${STAGING_DOMAIN}"
      log_info "Creator Studio:    https://${STAGING_PUBLISHER_DOMAIN}"
      log_info "API Gateway:       https://${STAGING_API_DOMAIN}"
      log_info "Podcasts RSS:      https://${STAGING_PODCASTS_DOMAIN}"
      log_info "Media Ingress:     https://${STAGING_MEDIA_DOMAIN}"
      log_info "CDN Delivery:      https://${STAGING_CDN_DOMAIN}"
    else
      log_warn "Gateway health check did not report 200 within ${HEALTH_TIMEOUT_SECS}s."
    fi
  fi
}

# ------------------------------------------------------------------------------
# Spin-up Droplet B (Admin)
# ------------------------------------------------------------------------------
up_admin_droplet() {
  local core_vpc_ip="$1"
  log_info "Initiating Droplet B (Staff Admin Enclave) Spin-Up..."

  local existing
  existing=$(get_active_admin_droplet)
  if [[ -n "$existing" ]]; then
    local d_ip
    d_ip=$(echo "$existing" | awk '{print $4}') # VPC IP
    log_warn "Droplet B is already running at VPC IP: ${d_ip}."
    return 0
  fi

  # Determine Droplet A VPC IP and Tailscale IP if not provided
  local core_droplet core_public_ip core_tailscale_ip=""
  core_droplet=$(get_active_staging_droplet)
  if [[ -z "$core_vpc_ip" ]]; then
    if [[ -n "$core_droplet" ]]; then
      core_vpc_ip=$(echo "$core_droplet" | awk '{print $4}')
    elif [[ "$DRY_RUN" == "true" ]]; then
      core_vpc_ip="10.108.0.2"
    else
      log_warn "Droplet A (Core) is not currently active."
      log_warn "Droplet B services connect to Droplet A for auth, valkey, and clickhouse."
      core_vpc_ip="${DROPLET_A_VPC_IP:-10.108.0.2}"
    fi
  fi

  if [[ -n "${DROPLET_A_TAILSCALE_IP:-}" ]]; then
    core_tailscale_ip="${DROPLET_A_TAILSCALE_IP}"
  elif [[ -n "$core_droplet" && "$DRY_RUN" != "true" ]]; then
    core_public_ip=$(echo "$core_droplet" | awk '{print $3}')
    if [[ -n "$core_public_ip" ]]; then
      core_tailscale_ip=$(ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 -o LogLevel=ERROR "${SSH_USER}@${core_public_ip}" "tailscale ip -4 2>/dev/null | head -n 1" 2>/dev/null || true)
    fi
  fi
  if [[ -z "$core_tailscale_ip" ]]; then
    core_tailscale_ip="$core_vpc_ip"
  fi

  local snapshot_id vpc_id ssh_keys effective_admin_size
  snapshot_id=$(get_latest_admin_snapshot)
  vpc_id=$(get_vpc_uuid)
  ssh_keys=$(get_ssh_key_ids)
  effective_admin_size=$(resolve_available_droplet_size "$ADMIN_SIZE" "$snapshot_id")

  log_info "Creating Droplet '${BOLD}${ADMIN_DROPLET_NAME}${NC}'..."
  log_info "  Source Snapshot: ${snapshot_id}"
  log_info "  Region:          ${DO_REGION}"
  log_info "  VPC:             ${DO_VPC_NAME} (${vpc_id})"
  log_info "  Size:            ${effective_admin_size}"
  log_info "  Core VPC IP:     ${core_vpc_ip}"
  log_info "  Core Tailscale:  ${core_tailscale_ip}"

  local droplet_output public_ip droplet_id private_ip
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "doctl compute droplet create ${ADMIN_DROPLET_NAME} --image ${snapshot_id} --size ${effective_admin_size} --region ${DO_REGION} --vpc-uuid ${vpc_id} --enable-monitoring --tag-names ${ADMIN_TAG},ephemeral,admin --wait"
    public_ip="198.51.100.43"
    private_ip="10.108.0.3"
    droplet_id="999999992"
  else
    local create_args=(
      compute droplet create "$ADMIN_DROPLET_NAME"
      --image "$snapshot_id"
      --size "$effective_admin_size"
      --region "$DO_REGION"
      --vpc-uuid "$vpc_id"
      --enable-monitoring
      --tag-names "${ADMIN_TAG},ephemeral,admin"
      --wait
      --format ID,PublicIPv4,PrivateIPv4
      --no-header
    )
    if [[ -n "$ssh_keys" ]]; then
      create_args+=(--ssh-keys "$ssh_keys")
    fi

    droplet_output=$(doctl "${create_args[@]}")
    droplet_id=$(echo "$droplet_output" | awk '{print $1}')
    public_ip=$(echo "$droplet_output" | awk '{print $2}')
    private_ip=$(echo "$droplet_output" | awk '{print $3}')
  fi

  log_success "Droplet B created successfully! (ID: ${droplet_id}, VPC IP: ${private_ip})"
  log_info "Enforcing Zero Public Ports security topology on Droplet B..."

  if [[ -z "${TS_AUTHKEY:-}" ]]; then
    log_warn "TS_AUTHKEY is not configured in environment or .env.cloud."
    log_warn "Droplet B will not be accessible via Tailscale until TS_AUTHKEY is supplied."
  fi

  # Deploy latest master trunk, bootstrap Host Tailscale SSH, discover TAILSCALE_IP, and launch compose stack
  local deploy_cmd="(systemctl is-active --quiet do-agent || curl -sSL https://repos.insights.digitalocean.com/install.sh | bash || true) && cd /opt/harborline && if [ -d .git ]; then git pull origin master || true; fi && if [ -d harborline-infrastructure/.git ]; then (cd harborline-infrastructure && git pull origin master || true); fi"
  if [[ -n "${TS_AUTHKEY:-}" ]]; then
    deploy_cmd+=" && (command -v tailscale >/dev/null 2>&1 || curl -fsSL https://tailscale.com/install.sh | sh)"
    deploy_cmd+=" && (tailscale status >/dev/null 2>&1 || tailscale up --authkey='${TS_AUTHKEY}' --hostname='harborline-admin-staging-node' --ssh --accept-routes || true)"
  fi
  deploy_cmd+=" && export TAILSCALE_IP=\$(tailscale ip -4 2>/dev/null | head -n 1 || echo '127.0.0.1')"
  deploy_cmd+=" && cd harborline-infrastructure/droplet-b-admin && export DROPLET_A_VPC_IP=${core_vpc_ip} && export DROPLET_A_TAILSCALE_IP=${core_tailscale_ip}"
  deploy_cmd+=" && if [ -f .env ]; then sed -i \"s|^TAILSCALE_IP=.*|TAILSCALE_IP=\${TAILSCALE_IP}|; s|^DROPLET_A_VPC_IP=.*|DROPLET_A_VPC_IP=${core_vpc_ip}|\" .env; if grep -q '^DROPLET_A_TAILSCALE_IP=' .env; then sed -i \"s|^DROPLET_A_TAILSCALE_IP=.*|DROPLET_A_TAILSCALE_IP=${core_tailscale_ip}|\" .env; else echo \"DROPLET_A_TAILSCALE_IP=${core_tailscale_ip}\" >> .env; fi; fi"
  deploy_cmd+=" && (docker compose -f docker-compose.staging.yml pull || true) && docker compose -f docker-compose.staging.yml up -d --remove-orphans"

  if [[ "$DRY_RUN" == "true" ]]; then
    if [[ "$STACK_TYPE" != "phase0" ]]; then
      log_cmd "Inject POSTGRES_EXPORTER_DSN from DO Managed PostgreSQL private_connection.uri into droplet-a-core/.env"
    fi
    log_cmd "ssh -o StrictHostKeyChecking=accept-new ${SSH_USER}@${public_ip} \"${deploy_cmd}\""
    log_success "Droplet B master trunk deployed and containers launched! (Dry-Run simulated)"
  else
    log_info "Waiting for SSH to become responsive on ${public_ip}..."
    local ssh_retries=0
    until ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 "${SSH_USER}@${public_ip}" "true" 2>/dev/null || [[ "$ssh_retries" -ge 12 ]]; do
      ssh_retries=$((ssh_retries + 1))
      sleep 5
    done

    if [[ "$ssh_retries" -ge 12 ]]; then
      log_warn "SSH connection timed out. Droplet B is up, but auto-pull could not be executed."
    else
      ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 "${SSH_USER}@${public_ip}" \
        "if [ ! -d /opt/harborline ] && [ -d /opt/alldare ]; then mv /opt/alldare /opt/harborline; fi; if [ ! -d /opt/harborline/harborline-infrastructure ] && [ -d /opt/harborline/alldare-infrastructure ]; then mv /opt/harborline/alldare-infrastructure /opt/harborline/harborline-infrastructure; fi; ef=/opt/harborline/harborline-infrastructure/droplet-b-admin/.env; [ -f \"\$ef\" ] && grep -q 'ALLDARE_\|alldare_' \"\$ef\" && sed -i 's/ALLDARE_/HARBORLINE_/g; s/alldare_/harborline_/g; s/alldare\.online/harborline.social/g' \"\$ef\"" || true
      if [[ -f "${ROOT_DIR}/harborline-infrastructure/droplet-b-admin/docker-compose.staging.yml" ]]; then
        scp -o StrictHostKeyChecking=accept-new "${ROOT_DIR}/harborline-infrastructure/droplet-b-admin/docker-compose.staging.yml" \
          "${SSH_USER}@${public_ip}:/opt/harborline/harborline-infrastructure/droplet-b-admin/docker-compose.staging.yml" >/dev/null 2>&1 || true
      fi
      if [[ -d "${ROOT_DIR}/harborline-infrastructure/monitoring" ]]; then
        tar --exclude='.git' -czf - -C "${ROOT_DIR}/harborline-infrastructure" monitoring \
          | ssh -o StrictHostKeyChecking=accept-new "${SSH_USER}@${public_ip}" "tar -xzf - -C /opt/harborline/harborline-infrastructure" >/dev/null 2>&1 || true
      fi
      remote_ghcr_login "$public_ip"
      ssh -o StrictHostKeyChecking=accept-new "${SSH_USER}@${public_ip}" "$deploy_cmd" || true
      remote_ghcr_logout "$public_ip"
      log_success "Droplet B master trunk deployed and containers launched."
    fi
  fi

  log_info "Droplet B Access Topology:"
  log_info "  Host Shell SSH: ssh root@harborline-admin-staging-node (Keyless Zero-Trust)"
  log_info "  Tailscale Mesh: http://${ADMIN_INTERNAL_HOST}"
  log_info "  Audit Logs:     http://${ADMIN_INTERNAL_HOST}/api/v1/admin/audit-logs"
  log_info "  Unleash Flags:  http://${ADMIN_INTERNAL_HOST}/flags/"
  log_info "  Dozzle Logs:    http://${ADMIN_INTERNAL_HOST}/logs/"
}

# ------------------------------------------------------------------------------
# Ephemeral Staging Mocks Droplet (mock-oauth2 outside Droplet A & B)
# ------------------------------------------------------------------------------
inject_mock_oauth2_env() {
  local core_public_ip="$1"
  local mocks_vpc_ip="$2"
  log_info "Injecting MOCK_OAUTH2_* VPC URIs (${mocks_vpc_ip}) into droplet-a-core/.env..."
  ssh -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR "${SSH_USER}@${core_public_ip}" bash -s -- "$mocks_vpc_ip" "$STAGING_MOCK_OAUTH2_DOMAIN" <<'EOF'
set -euo pipefail
MOCKS_IP="$1"
MOCKS_DOMAIN="$2"
ENV_FILE="/opt/harborline/harborline-infrastructure/droplet-a-core/.env"
if [[ -f "$ENV_FILE" ]]; then
  grep -v '^MOCK_OAUTH2_' "$ENV_FILE" > "${ENV_FILE}.tmp" || true
  {
    echo "MOCK_OAUTH2_ISSUER_URI=http://${MOCKS_IP}:8080/google"
    echo "MOCK_OAUTH2_AUTHORIZATION_URI=https://${MOCKS_DOMAIN}/google/authorize"
    echo "MOCK_OAUTH2_TOKEN_URI=http://${MOCKS_IP}:8080/google/token"
    echo "MOCK_OAUTH2_JWK_SET_URI=http://${MOCKS_IP}:8080/google/jwks"
    echo "MOCK_OAUTH2_USER_INFO_URI=http://${MOCKS_IP}:8080/google/userinfo"
  } >> "${ENV_FILE}.tmp"
  mv "${ENV_FILE}.tmp" "$ENV_FILE"
fi
EOF
  log_success "Injected MOCK_OAUTH2_* endpoints into droplet-a-core/.env."
}

up_mocks_droplet() {
  log_info "Initiating Ephemeral Mocks Droplet (${BOLD}${MOCKS_DROPLET_NAME}${NC}) Spin-Up..."
  local existing
  existing=$(get_active_droplet "$MOCKS_TAG")
  if [[ -n "$existing" && "$DRY_RUN" != "true" ]]; then
    MOCKS_VPC_IP=$(echo "$existing" | awk '{print $4}')
    local existing_pub
    existing_pub=$(echo "$existing" | awk '{print $3}')
    log_warn "Mocks droplet is already running (Public: ${existing_pub}, VPC: ${MOCKS_VPC_IP})."
    update_cloudflare_dns "$existing_pub" "$STAGING_MOCK_OAUTH2_DOMAIN" "false"
    return 0
  fi

  local vpc_id ssh_keys mocks_output mocks_id mocks_public_ip
  vpc_id=$(get_vpc_uuid)
  ssh_keys=$(get_ssh_key_ids)

  log_info "Creating Droplet '${BOLD}${MOCKS_DROPLET_NAME}${NC}' (${MOCKS_SIZE}, ${MOCKS_IMAGE} in ${DO_REGION})..."
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "doctl compute droplet create ${MOCKS_DROPLET_NAME} --image ${MOCKS_IMAGE} --size ${MOCKS_SIZE} --region ${DO_REGION} --vpc-uuid ${vpc_id} --tag-names ${MOCKS_TAG},ephemeral,mocks --wait"
    mocks_id="999999993"
    mocks_public_ip="198.51.100.44"
    MOCKS_VPC_IP="10.108.0.4"
  else
    local create_args=(
      compute droplet create "$MOCKS_DROPLET_NAME"
      --image "$MOCKS_IMAGE"
      --size "$MOCKS_SIZE"
      --region "$DO_REGION"
      --vpc-uuid "$vpc_id"
      --tag-names "${MOCKS_TAG},ephemeral,mocks"
      --wait
      --format ID,PublicIPv4,PrivateIPv4
      --no-header
    )
    if [[ -n "$ssh_keys" ]]; then
      create_args+=(--ssh-keys "$ssh_keys")
    fi
    mocks_output=$(doctl "${create_args[@]}")
    mocks_id=$(echo "$mocks_output" | awk '{print $1}')
    mocks_public_ip=$(echo "$mocks_output" | awk '{print $2}')
    MOCKS_VPC_IP=$(echo "$mocks_output" | awk '{print $3}')
  fi

  log_success "Mocks droplet created! (ID: ${mocks_id}, Public: ${mocks_public_ip}, VPC: ${MOCKS_VPC_IP})"
  # Proxied through Cloudflare (proxied=true) using a Cloudflare Origin CA cert in Caddy
  update_cloudflare_dns "$mocks_public_ip" "$STAGING_MOCK_OAUTH2_DOMAIN" "true"

  local mocks_dir="${ROOT_DIR}/harborline-infrastructure/staging-mocks"
  local certs_dir="${mocks_dir}/certs"
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "Ensure Cloudflare Origin CA cert at ${certs_dir}/origin.{pem,key}"
    log_cmd "Install Docker on ${mocks_public_ip}, upload staging-mocks/{docker-compose.yml,Caddyfile,certs/}, configure UFW (80, 443, VPC 8080), and run docker compose up -d"
    return 0
  fi

  if [[ ! -s "${certs_dir}/origin.pem" || ! -s "${certs_dir}/origin.key" ]]; then
    if [[ -z "${CLOUDFLARE_API_TOKEN:-}" ]]; then
      log_error "Missing ${certs_dir}/origin.{pem,key} and CLOUDFLARE_API_TOKEN is not set to provision a Cloudflare Origin CA cert."
      return 1
    fi
    local root_domain="${STAGING_MOCK_OAUTH2_DOMAIN#*.}"
    log_info "Provisioning Cloudflare Origin CA certificate for *.${root_domain}..."
    mkdir -p "$certs_dir"
    local csr_file="${certs_dir}/origin.csr"
    openssl req -new -newkey rsa:2048 -nodes \
      -keyout "${certs_dir}/origin.key" \
      -out "$csr_file" \
      -subj "/CN=*.${root_domain}" >/dev/null 2>&1
    chmod 600 "${certs_dir}/origin.key"
    local csr_pem
    csr_pem=$(cat "$csr_file")
    local cf_payload cf_resp cf_ok
    cf_payload=$(jq -n --arg csr "$csr_pem" --arg d1 "*.${root_domain}" --arg d2 "${root_domain}" \
      '{hostnames: [$d1, $d2], requested_validity: 5475, request_type: "origin-rsa", csr: $csr}')
    cf_resp=$(curl -sS -X POST "https://api.cloudflare.com/client/v4/certificates" \
      -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" \
      -H "Content-Type: application/json" \
      -d "$cf_payload")
    cf_ok=$(echo "$cf_resp" | jq -r '.success // false')
    if [[ "$cf_ok" != "true" ]]; then
      log_error "Failed to provision Cloudflare Origin CA certificate: $(echo "$cf_resp" | jq -c '.errors // .')"
      rm -f "${certs_dir}/origin.key" "$csr_file"
      return 1
    fi
    echo "$cf_resp" | jq -r '.result.certificate' > "${certs_dir}/origin.pem"
    rm -f "$csr_file"
    log_success "Provisioned Cloudflare Origin CA certificate at ${certs_dir}/origin.pem"
  fi

  log_info "Waiting for SSH on mocks droplet ${mocks_public_ip}..."
  local ssh_retries=0
  until ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 "${SSH_USER}@${mocks_public_ip}" "true" 2>/dev/null || [[ "$ssh_retries" -ge 18 ]]; do
    ssh_retries=$((ssh_retries + 1))
    sleep 5
  done
  if [[ "$ssh_retries" -ge 18 ]]; then
    log_error "Timed out waiting for SSH on mocks droplet ${mocks_public_ip}."
    return 1
  fi

  ssh -o StrictHostKeyChecking=accept-new "${SSH_USER}@${mocks_public_ip}" \
    "command -v cloud-init >/dev/null 2>&1 && timeout 90 cloud-init status --wait >/dev/null 2>&1 || true; \
     command -v docker >/dev/null 2>&1 || (export DEBIAN_FRONTEND=noninteractive && apt-get -o DPkg::Lock::Timeout=120 update -qq && apt-get -o DPkg::Lock::Timeout=120 install -y -qq docker.io docker-compose-v2 >/dev/null); \
     mkdir -p /opt/harborline-mocks/certs"
  scp -o StrictHostKeyChecking=accept-new \
    "${mocks_dir}/docker-compose.yml" "${mocks_dir}/Caddyfile" \
    "${SSH_USER}@${mocks_public_ip}:/opt/harborline-mocks/" >/dev/null
  scp -o StrictHostKeyChecking=accept-new \
    "${certs_dir}/origin.pem" "${certs_dir}/origin.key" \
    "${SSH_USER}@${mocks_public_ip}:/opt/harborline-mocks/certs/" >/dev/null
  ssh -o StrictHostKeyChecking=accept-new "${SSH_USER}@${mocks_public_ip}" \
    "if command -v ufw >/dev/null 2>&1; then ufw allow 22/tcp >/dev/null; ufw allow 80/tcp >/dev/null; ufw allow 443/tcp >/dev/null; ufw allow in from 10.0.0.0/8 to any port 8080 proto tcp >/dev/null; fi; \
     cd /opt/harborline-mocks && printf 'MOCKS_VPC_IP=%s\nSTAGING_MOCK_OAUTH2_DOMAIN=%s\n' '${MOCKS_VPC_IP}' '${STAGING_MOCK_OAUTH2_DOMAIN}' > .env && docker compose up -d"
  log_success "Ephemeral mocks droplet online: https://${STAGING_MOCK_OAUTH2_DOMAIN} (VPC back-channel http://${MOCKS_VPC_IP}:8080)"
}

# ------------------------------------------------------------------------------
# Command: up (Target dispatcher)
# ------------------------------------------------------------------------------
cmd_up() {
  if [[ "$TARGET_DROPLET" == "core" || "$TARGET_DROPLET" == "both" ]]; then
    local zone_domain="${CLOUDFLARE_ZONE_DOMAIN:-${STAGING_DOMAIN#*.}}"
    verify_dns_preflight "$zone_domain" \
      "$STAGING_DOMAIN" \
      "$STAGING_PUBLISHER_DOMAIN" \
      "$STAGING_API_DOMAIN" \
      "$STAGING_PODCASTS_DOMAIN" \
      "$STAGING_MEDIA_DOMAIN" \
      "$STAGING_CDN_DOMAIN" \
      "$STAGING_MOCK_OAUTH2_DOMAIN"
  fi
  ensure_staging_databases
  ensure_staging_spaces
  MOCKS_VPC_IP=""

  case "$TARGET_DROPLET" in
    core)
      up_mocks_droplet
      up_core_droplet
      ;;
    admin)
      up_admin_droplet ""
      ;;
    both)
      log_info "Spinning up staging cluster (Mocks + Core Platform + Staff Admin Enclave)..."
      up_mocks_droplet
      up_core_droplet
      local core_vpc_ip=""
      local core_droplet
      core_droplet=$(get_active_staging_droplet)
      if [[ -n "$core_droplet" ]]; then
        core_vpc_ip=$(echo "$core_droplet" | awk '{print $4}')
      elif [[ "$DRY_RUN" == "true" ]]; then
        core_vpc_ip="10.108.0.2"
      fi
      up_admin_droplet "$core_vpc_ip"
      log_success "Staging cluster is online and linked via VPC (${DO_VPC_NAME})!"
      ;;
    *)
      log_error "Invalid target droplet '${TARGET_DROPLET}'. Must be 'core', 'admin', or 'both'."
      exit 1
      ;;
  esac
}

# ------------------------------------------------------------------------------
# Destroy Helper for a Single Droplet
# ------------------------------------------------------------------------------
destroy_droplet() {
  local d_tag="$1"
  local d_name="$2"
  local s_prefix="$3"

  local active_droplet
  active_droplet=$(get_active_droplet "$d_tag")

  if [[ -z "$active_droplet" && "$DRY_RUN" != "true" ]]; then
    log_info "No active droplet found for tag '${d_tag}'. Billing is halted."
    return 0
  fi

  local droplet_id droplet_name
  if [[ "$DRY_RUN" == "true" ]]; then
    droplet_id="999999999"
    droplet_name="$d_name"
  else
    droplet_id=$(echo "$active_droplet" | awk '{print $1}')
    droplet_name=$(echo "$active_droplet" | awk '{print $2}')
  fi

  # Snapshot before destroy (skip for stateless droplets with empty snapshot prefix)
  if [[ "$SAVE_SNAPSHOT" == "true" && -n "$s_prefix" ]]; then
    local new_snapshot_name="${s_prefix}$(date +%Y%m%d-%H%M%S)"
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
      prune_snapshots "$s_prefix" "$PRUNE_COUNT"
    fi
  fi

  # Destroy Droplet
  log_info "Destroying Droplet '${droplet_name}' (ID: ${droplet_id})..."
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "doctl compute droplet delete ${droplet_id} --force"
  else
    doctl compute droplet delete "$droplet_id" --force
  fi

  log_success "Droplet '${droplet_name}' destroyed! Compute billing halted."
}

# ------------------------------------------------------------------------------
# Command: down (Target dispatcher)
# ------------------------------------------------------------------------------
cmd_down() {
  log_info "Initiating Staging Teardown for target: ${BOLD}${TARGET_DROPLET}${NC}..."

  if [[ "$AUTO_APPROVE" != "true" ]]; then
    printf "${YELLOW}Are you sure you want to destroy staging target '%s'? (y/N): ${NC}" "$TARGET_DROPLET"
    read -r response
    if [[ "$response" != "y" && "$response" != "Y" ]]; then
      log_info "Teardown aborted by user."
      return 0
    fi
  fi

  case "$TARGET_DROPLET" in
    core)
      destroy_droplet "$CORE_TAG" "$CORE_DROPLET_NAME" "$CORE_SNAPSHOT_PREFIX"
      destroy_droplet "$MOCKS_TAG" "$MOCKS_DROPLET_NAME" ""
      ;;
    admin)
      destroy_droplet "$ADMIN_TAG" "$ADMIN_DROPLET_NAME" "$ADMIN_SNAPSHOT_PREFIX"
      ;;
    both)
      destroy_droplet "$ADMIN_TAG" "$ADMIN_DROPLET_NAME" "$ADMIN_SNAPSHOT_PREFIX"
      destroy_droplet "$CORE_TAG" "$CORE_DROPLET_NAME" "$CORE_SNAPSHOT_PREFIX"
      destroy_droplet "$MOCKS_TAG" "$MOCKS_DROPLET_NAME" ""
      ;;
    *)
      log_error "Invalid target droplet '${TARGET_DROPLET}'. Must be 'core', 'admin', or 'both'."
      exit 1
      ;;
  esac

  echo ""
  log_info "Teardown Status & Cloud Resource Inventory:"
  printf "  • Droplets:       ${GREEN}OFFLINE${NC} (Billing halted: \$0.00/hr)\n"
  printf "  • Managed DB:     ${GREEN}ACTIVE${NC} (10/10 staging logical DBs preserved on cluster at \$0 extra cost)\n"
  printf "  • Spaces & CDN:   ${GREEN}ACTIVE${NC} ('%s' object storage & CDN ready, no compute fees)\n" "$DO_SPACES_BUCKET"
}

# ------------------------------------------------------------------------------
# Command: test
# ------------------------------------------------------------------------------
cmd_test() {
  log_info "Executing staging test suite for target: ${BOLD}${TARGET_DROPLET}${NC}..."
  local test_runner="${ROOT_DIR}/scripts/testing/run-staging-tests.sh"

  if [[ ! -f "$test_runner" ]]; then
    log_error "Test runner script not found at '${test_runner}'."
    exit 1
  fi

  local effective_admin_url="${STAGING_ADMIN_URL}"
  if [[ "$DRY_RUN" != "true" && "$effective_admin_url" == "http://${ADMIN_INTERNAL_HOST}" ]] && command -v tailscale >/dev/null 2>&1; then
    local discovered_ts_ip
    discovered_ts_ip=$(tailscale status --json 2>/dev/null | jq -r '.Peer[] | select(.HostName=="harborline-admin-staging-node") | .TailscaleIPs[0]' 2>/dev/null | head -n 1 || true)
    if [[ -n "$discovered_ts_ip" ]]; then
      effective_admin_url="http://${discovered_ts_ip}"
    fi
  fi

  local test_cmd=("$test_runner")
  case "$TARGET_DROPLET" in
    core)
      test_cmd+=(--url "https://${STAGING_API_DOMAIN}")
      ;;
    admin)
      test_cmd+=(--admin-url "${effective_admin_url}" "08_admin_staff")
      ;;
    both)
      test_cmd+=(--url "https://${STAGING_API_DOMAIN}" --admin-url "${effective_admin_url}")
      ;;
  esac

  if [[ ${#ARGS[@]} -gt 0 ]]; then
    test_cmd+=("${ARGS[@]}")
  fi

  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "${test_cmd[*]}"
  else
    if [[ -z "${EDGE_WORKER_HMAC_SECRET:-}" && -z "${GATEWAY_INTERNAL_SECRET:-}" && "$TARGET_DROPLET" != "admin" ]]; then
      local core_ip
      core_ip=$(doctl compute droplet list "${CORE_DROPLET_NAME}" --format PublicIPv4 --no-header 2>/dev/null | head -n 1 || true)
      if [[ -n "$core_ip" ]]; then
        local remote_secret
        remote_secret=$(ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 "root@${core_ip}" \
          "grep -E '^(EDGE_WORKER_HMAC_SECRET|GATEWAY_INTERNAL_SECRET)=' /opt/harborline/harborline-infrastructure/droplet-a-core/.env 2>/dev/null | head -n 1 | cut -d= -f2-" || true)
        if [[ -n "$remote_secret" ]]; then
          export EDGE_WORKER_HMAC_SECRET="$remote_secret"
        fi
      fi
    fi
    local test_exit=0
    "${test_cmd[@]}" || test_exit=$?
    if [[ $test_exit -ne 0 && "$TARGET_DROPLET" != "admin" ]]; then
      local diag_core_ip
      diag_core_ip=$(doctl compute droplet list "${CORE_DROPLET_NAME}" --format PublicIPv4 --no-header 2>/dev/null | head -n 1 || true)
      if [[ -n "$diag_core_ip" ]]; then
        mkdir -p "${ROOT_DIR}/tests/staging/reports"
        local diag_log="${ROOT_DIR}/tests/staging/reports/staging-failure-logs-$(date +%s).log"
        log_warn "Functional tests failed (exit ${test_exit}). Capturing Droplet A container logs to ${diag_log}..."
        ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 "root@${diag_core_ip}" \
          "for c in harborline-gateway-staging harborline-podcasts-staging harborline-api-staging harborline-auth-staging harborline-ads-staging; do
             if docker ps -a --format '{{.Names}}' | grep -qx \"\$c\"; then
               echo \"===== \$c (last 10m, tail 200) =====\"
               docker logs --since 10m --tail 200 \"\$c\" 2>&1 || true
             fi
           done" > "${diag_log}" 2>/dev/null || true
        grep -E "ERROR|Exception|timed out|\" (500|502|503|504) " "${diag_log}" | tail -n 25 || true
      fi
    fi
    return $test_exit
  fi
}

# ------------------------------------------------------------------------------
# Command: load
# ------------------------------------------------------------------------------
cmd_load() {
  log_info "Executing staging k6 load testing suite..."
  local load_runner="${ROOT_DIR}/scripts/cloud/run-staging-load-test.sh"

  if [[ ! -f "$load_runner" ]]; then
    log_error "Load test runner script not found at '${load_runner}'."
    exit 1
  fi

  local load_cmd=("$load_runner")
  if [[ "$DRY_RUN" == "true" ]]; then
    load_cmd+=("--dry-run")
  fi
  if [[ ${#ARGS[@]} -gt 0 ]]; then
    load_cmd+=("${ARGS[@]}")
  fi

  exec "${load_cmd[@]}"
}

# ------------------------------------------------------------------------------
# Command: setup (One-time golden snapshot creation)
# ------------------------------------------------------------------------------
setup_core_base() {
  log_info "Provisioning Core Platform base droplet..."
  local vpc_id ssh_keys
  vpc_id=$(get_vpc_uuid)
  ssh_keys=$(get_ssh_key_ids)

  local droplet_output public_ip droplet_id
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "doctl compute droplet create ${CORE_DROPLET_NAME} --image ubuntu-24-04-x64 --size ${CORE_SIZE} --region ${DO_REGION} --vpc-uuid ${vpc_id} --enable-monitoring --tag-names ${CORE_TAG},ephemeral,core --wait"
    public_ip="198.51.100.42"
    droplet_id="999999991"
  else
    local create_args=(
      compute droplet create "$CORE_DROPLET_NAME"
      --image "ubuntu-24-04-x64"
      --size "$CORE_SIZE"
      --region "$DO_REGION"
      --vpc-uuid "$vpc_id"
      --enable-monitoring
      --tag-names "${CORE_TAG},ephemeral,core"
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
  log_success "Base Droplet A created (ID: ${droplet_id}, IP: ${public_ip})."

  if [[ "$DRY_RUN" != "true" ]]; then
    log_info "Waiting for SSH to become responsive on ${public_ip}..."
    local ssh_retries=0
    until ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 "${SSH_USER}@${public_ip}" "true" 2>/dev/null || [[ "$ssh_retries" -ge 24 ]]; do
      ssh_retries=$((ssh_retries + 1))
      sleep 5
    done
    if [[ "$ssh_retries" -ge 24 ]]; then
      log_error "SSH connection timed out on base Droplet A (${public_ip})."
      return 1
    fi
    ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 "${SSH_USER}@${public_ip}" \
      "command -v cloud-init >/dev/null 2>&1 && timeout 90 cloud-init status --wait >/dev/null 2>&1 || true" || true
  fi

  local stack_dir="harborline-infrastructure/droplet-a-core"
  if [[ "$STACK_TYPE" == "phase0" ]]; then
    stack_dir="harborline-infrastructure/droplet-phase0"
  fi
  local setup_cmd="apt update && apt install -y docker.io docker-compose-plugin git curl jq && (systemctl is-active --quiet do-agent || curl -sSL https://repos.insights.digitalocean.com/install.sh | bash) && git clone https://github.com/BeeHache/harborline.git /opt/harborline && cd /opt/harborline && ./setup-workspace.sh && cd ${stack_dir} && docker compose -f docker-compose.staging.yml pull"
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "ssh ${SSH_USER}@${public_ip} \"${setup_cmd}\""
    log_cmd "doctl compute droplet-action power-off ${droplet_id} --wait"
    log_cmd "doctl compute droplet-action snapshot ${droplet_id} --snapshot-name ${CORE_SNAPSHOT_PREFIX}v1 --wait"
    log_cmd "doctl compute droplet delete ${droplet_id} --force"
  else
    ssh -o StrictHostKeyChecking=accept-new "${SSH_USER}@${public_ip}" "$setup_cmd"
    doctl compute droplet-action power-off "$droplet_id" --wait
    doctl compute droplet-action snapshot "$droplet_id" --snapshot-name "${CORE_SNAPSHOT_PREFIX}v1" --wait
    log_success "Golden snapshot '${CORE_SNAPSHOT_PREFIX}v1' captured successfully!"
    doctl compute droplet delete "$droplet_id" --force
  fi
}

setup_admin_base() {
  log_info "Provisioning Staff Admin base droplet..."
  local vpc_id ssh_keys
  vpc_id=$(get_vpc_uuid)
  ssh_keys=$(get_ssh_key_ids)

  local droplet_output public_ip droplet_id
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "doctl compute droplet create ${ADMIN_DROPLET_NAME} --image ubuntu-24-04-x64 --size ${ADMIN_SIZE} --region ${DO_REGION} --vpc-uuid ${vpc_id} --enable-monitoring --tag-names ${ADMIN_TAG},ephemeral,admin --wait"
    public_ip="198.51.100.43"
    droplet_id="999999992"
  else
    local create_args=(
      compute droplet create "$ADMIN_DROPLET_NAME"
      --image "ubuntu-24-04-x64"
      --size "$ADMIN_SIZE"
      --region "$DO_REGION"
      --vpc-uuid "$vpc_id"
      --enable-monitoring
      --tag-names "${ADMIN_TAG},ephemeral,admin"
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
  log_success "Base Droplet B created (ID: ${droplet_id}, IP: ${public_ip})."

  if [[ "$DRY_RUN" != "true" ]]; then
    log_info "Waiting for SSH to become responsive on ${public_ip}..."
    local ssh_retries=0
    until ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 "${SSH_USER}@${public_ip}" "true" 2>/dev/null || [[ "$ssh_retries" -ge 24 ]]; do
      ssh_retries=$((ssh_retries + 1))
      sleep 5
    done
    if [[ "$ssh_retries" -ge 24 ]]; then
      log_error "SSH connection timed out on base Droplet B (${public_ip})."
      return 1
    fi
    ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 "${SSH_USER}@${public_ip}" \
      "command -v cloud-init >/dev/null 2>&1 && timeout 90 cloud-init status --wait >/dev/null 2>&1 || true" || true
  fi

  local setup_cmd="apt update && apt install -y docker.io docker-compose-plugin git curl jq && (systemctl is-active --quiet do-agent || curl -sSL https://repos.insights.digitalocean.com/install.sh | bash) && git clone https://github.com/BeeHache/harborline.git /opt/harborline && cd /opt/harborline && ./setup-workspace.sh && cd harborline-infrastructure/droplet-b-admin && docker compose -f docker-compose.staging.yml pull"
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "ssh ${SSH_USER}@${public_ip} \"${setup_cmd}\""
    log_cmd "doctl compute droplet-action power-off ${droplet_id} --wait"
    log_cmd "doctl compute droplet-action snapshot ${droplet_id} --snapshot-name ${ADMIN_SNAPSHOT_PREFIX}v1 --wait"
    log_cmd "doctl compute droplet delete ${droplet_id} --force"
  else
    ssh -o StrictHostKeyChecking=accept-new "${SSH_USER}@${public_ip}" "$setup_cmd"
    doctl compute droplet-action power-off "$droplet_id" --wait
    doctl compute droplet-action snapshot "$droplet_id" --snapshot-name "${ADMIN_SNAPSHOT_PREFIX}v1" --wait
    log_success "Golden snapshot '${ADMIN_SNAPSHOT_PREFIX}v1' captured successfully!"
    doctl compute droplet delete "$droplet_id" --force
  fi
}

cmd_setup() {
  ensure_staging_databases
  ensure_staging_spaces

  log_info "Executing Initial Setup & Golden Snapshot Creation for target: ${BOLD}${TARGET_DROPLET}${NC}..."
  if [[ "$AUTO_APPROVE" != "true" ]]; then
    printf "${YELLOW}Do you wish to proceed with initial golden snapshot setup for '%s'? (y/N): ${NC}" "$TARGET_DROPLET"
    read -r response
    if [[ "$response" != "y" && "$response" != "Y" ]]; then
      log_info "Setup aborted by user."
      return 0
    fi
  fi

  case "$TARGET_DROPLET" in
    core)
      setup_core_base
      ;;
    admin)
      setup_admin_base
      ;;
    both)
      setup_core_base
      setup_admin_base
      ;;
  esac
  log_success "Initial golden snapshot setup complete! Future sprints can run: ./scripts/staging.sh up --droplet ${TARGET_DROPLET}"
}

# ------------------------------------------------------------------------------
# Command: help
# ------------------------------------------------------------------------------
cmd_help() {
  cat <<EOF
${BOLD}Harborline Ephemeral Dual-Droplet Staging Lifecycle Manager${NC}
Usage: ./scripts/staging.sh <command> [options]

${BOLD}Commands:${NC}
  up, spin-up        Launch staging Droplet(s) from latest golden snapshot(s),
                     configure DNS/VPC, deploy latest trunk, and verify health.
  down, teardown     Destroy staging Droplet(s) to halt compute billing.
                     Use --save-snapshot to capture an updated snapshot first.
  status             Display current droplet states, IPs, DNS, and snapshots.
  databases, db      Verify and provision all 10 logical staging databases on Managed Postgres.
  spaces, bucket     Verify and provision DigitalOcean Spaces S3 bucket and CDN endpoint.
  test               Execute automated functional test suite against staging node(s).
  load, load-test    Execute k6 load & capacity testing from an ephemeral DO droplet.
  setup              One-time initial base setup and golden snapshot creation.
  help               Display this help text.

${BOLD}Options:${NC}
  --droplet, -d <t>  Target droplet: 'core' (Droplet A), 'admin' (Droplet B),
                     or 'both' (default: core).
  --stack, -s <t>    Target stack for Droplet A: 'core' (Full Platform)
                     or 'phase0' (Publisher Studio & RSS) (default: core).
  --all              Alias for '--droplet both'.
  --dry-run          Preview commands without modifying cloud resources.
  --size <slug>      Droplet A size (default: s-4vcpu-8gb).
  --admin-size <sz>  Droplet B size (default: s-2vcpu-4gb).
  --region <region>  DigitalOcean region (default: nyc3).
  --vpc <name>       VPC network name (default: harborline-vpc-nyc3).
  --snapshot <name>  Explicit snapshot name or ID for Droplet A.
  --admin-snapshot <s> Explicit snapshot name or ID for Droplet B.
  --save-snapshot    Capture a new golden snapshot before destroying Droplet(s).
  --skip-dns-check   Bypass pre-flight DNS resolution & Cloudflare API check.
  --prune <count>    Retain only the N most recent golden snapshots (default: 2).
  --yes, -y          Skip interactive confirmation prompts.
  --help, -h         Show help text.

${BOLD}Environment Variables:${NC}
  DO_REGION               DigitalOcean region (default: nyc3)
  DO_VPC_NAME             VPC network name (default: harborline-vpc-nyc3)
  STAGING_STACK           Target stack for Droplet A: 'core' or 'phase0' (default: core)
  STAGING_SIZE            Droplet A size slug (default: s-4vcpu-8gb)
  STAGING_ADMIN_SIZE      Droplet B size slug (default: s-2vcpu-4gb)
  STAGING_DOMAIN          Public staging hostname (default: staging.harborline.social)
  STAGING_ADMIN_URL       Staff Admin Gateway URL (default: http://harborline-admin-staging-node)
  CLOUDFLARE_API_TOKEN    Cloudflare API Bearer token for automatic DNS updates
  CLOUDFLARE_ZONE_ID      Cloudflare DNS Zone ID

${BOLD}Examples:${NC}
  ./scripts/staging.sh status
  ./scripts/staging.sh up --droplet core
  ./scripts/staging.sh up --droplet core --stack phase0
  ./scripts/staging.sh up --droplet admin
  ./scripts/staging.sh up --all
  ./scripts/staging.sh test --droplet both
  ./scripts/staging.sh down --all --save-snapshot --yes
  ./scripts/staging.sh up --all --dry-run
EOF
}

# ------------------------------------------------------------------------------
# Main Command Dispatcher & Flag Parser
# ------------------------------------------------------------------------------
COMMAND=""
ARGS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --droplet|-d)
      TARGET_DROPLET="$2"
      shift 2
      ;;
    --stack|-s)
      STACK_TYPE="$2"
      shift 2
      ;;
    --all)
      TARGET_DROPLET="both"
      shift
      ;;
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --size)
      CORE_SIZE="$2"
      shift 2
      ;;
    --admin-size)
      ADMIN_SIZE="$2"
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
    --admin-snapshot)
      ADMIN_SNAPSHOT_OVERRIDE="$2"
      shift 2
      ;;
    --save-snapshot|--snapshot-save)
      SAVE_SNAPSHOT=true
      shift
      ;;
    --skip-dns-check)
      SKIP_DNS_CHECK=true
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
      if [[ "$COMMAND" == "load" || "$COMMAND" == "load-test" || "$COMMAND" == "benchmark" || "$COMMAND" == "test" || "$COMMAND" == "verify" ]]; then
        ARGS+=("$1")
        shift
      else
        log_error "Unknown option: $1"
        cmd_help
        exit 1
      fi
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

# Validate target droplet
case "$TARGET_DROPLET" in
  core|admin|both) ;;
  *)
    log_error "Invalid --droplet target: '${TARGET_DROPLET}'. Must be 'core', 'admin', or 'both'."
    exit 1
    ;;
esac

# Validate target stack
case "$STACK_TYPE" in
  core|phase0) ;;
  *)
    log_error "Invalid --stack target: '${STACK_TYPE}'. Must be 'core' or 'phase0'."
    exit 1
    ;;
esac

check_prerequisites

case "$COMMAND" in
  status)
    cmd_status
    ;;
  databases|db-setup|dbs|db)
    ensure_staging_databases
    ;;
  spaces|space|bucket|cdn)
    ensure_staging_spaces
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
  load|load-test|benchmark)
    cmd_load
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
