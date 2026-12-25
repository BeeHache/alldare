#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Cloudflare DNS & Edge Automation CLI
# ==============================================================================
# Comprehensive management utility for Cloudflare DNS records (including 3rd-level
# subdomains such as staging.harborline.social and api.harborline.social), edge cache,
# SSL/TLS encryption modes, and zone status.
#
# Commands:
#   status               Verify API token and show zone details, nameservers, and SSL mode.
#   list / ls            List all DNS records in the zone (with optional type/name filters).
#   set-record / upsert  Idempotently create or update a DNS record (A, CNAME, TXT, etc.).
#   delete-record / rm   Delete a DNS record by ID or by domain name.
#   purge-cache / purge  Purge Cloudflare edge cache (all or specific URLs).
#   ssl / tls            View or update SSL/TLS encryption mode (strict, full, flexible, off).
#   export               Export all zone records in standard BIND format.
#   help                 Display detailed command usage and examples.
#
# Options:
#   --type <type>        DNS record type: A, AAAA, CNAME, TXT, MX, etc. (default: A).
#   --proxied            Route traffic through Cloudflare edge proxy (default for A/CNAME).
#   --no-proxied         Direct origin routing (DNS-only, bypass Cloudflare proxy).
#   --ttl <seconds>      Time to live in seconds (default: 1 for Automatic).
#   --comment <text>     Optional descriptive comment for the DNS record.
#   --domain <domain>    Primary zone domain (default: harborline.social or $PRIMARY_DOMAIN).
#   --token <token>      Cloudflare API Bearer token (default: $CLOUDFLARE_API_TOKEN).
#   --zone-id <id>       Cloudflare Zone ID (auto-discovered if token is provided).
#   --urls <url1,url2>   Comma-separated list of URLs to purge for purge-cache.
#   --all                Purge everything for purge-cache (default if no URLs).
#   --json               Output raw API JSON response for programmatic pipelines.
#   --debug              Show verbose HTTP debug information.
#   --dry-run            Simulate all operations without performing cloud mutations.
#   --yes, -y            Auto-approve destructive operations (no confirmation prompt).
#   --help, -h           Show this help message.
#
# Examples:
#   # Check token validity and zone status
#   ./scripts/cloudflare.sh status
#
#   # List all records in the zone
#   ./scripts/cloudflare.sh list
#
#   # Add or update a 3rd-level staging subdomain
#   ./scripts/cloudflare.sh set-record staging 159.203.184.21
#
#   # Add or update an API subdomain with FQDN
#   ./scripts/cloudflare.sh set-record api.harborline.social 159.203.184.21 --proxied
#
#   # Add CNAME for Spaces CDN
#   ./scripts/cloudflare.sh set-record cdn harborline-media-prod.nyc3.digitaloceanspaces.com --type CNAME
#
#   # Delete a record by subdomain name
#   ./scripts/cloudflare.sh delete-record staging -y
#
#   # Enforce Full (Strict) SSL/TLS encryption
#   ./scripts/cloudflare.sh ssl strict
#
#   # Purge all edge cache
#   ./scripts/cloudflare.sh purge-cache --all -y
# ==============================================================================

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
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

# Configuration Defaults (overridable)
PRIMARY_DOMAIN="${PRIMARY_DOMAIN:-harborline.social}"
CLOUDFLARE_API_TOKEN="${CLOUDFLARE_API_TOKEN:-}"
CLOUDFLARE_ZONE_ID="${CLOUDFLARE_ZONE_ID:-}"
CF_API_BASE="https://api.cloudflare.com/client/v4"

# Runtime Flags
COMMAND=""
DRY_RUN=false
AUTO_APPROVE=false
OUTPUT_JSON=false
DEBUG=false
RECORD_TYPE="A"
RECORD_PROXIED="true"
PROXIED_EXPLICIT=false
RECORD_TTL=1
RECORD_COMMENT=""
FILTER_TYPE=""
FILTER_NAME=""
PURGE_URLS=""
PURGE_ALL=false
SSL_TARGET_MODE=""

# Positional arguments
ARG_1=""
ARG_2=""
ARG_3=""

log_info() {
  printf "${BLUE}[INFO]${NC} %s\n" "$*" >&2
}

log_success() {
  printf "${GREEN}[SUCCESS]${NC} %s\n" "$*" >&2
}

log_warn() {
  printf "${YELLOW}[WARN]${NC} %s\n" "$*" >&2
}

log_error() {
  printf "${RED}[ERROR]${NC} %s\n" "$*" >&2
}

log_cmd() {
  printf "${CYAN}[EXEC]${NC} %s\n" "$*" >&2
}

show_help() {
  cat <<EOF
${BOLD}Harborline Platform — Cloudflare DNS & Edge Automation CLI${NC}
Usage: ./scripts/cloudflare.sh <command> [arguments] [options]

${BOLD}Commands:${NC}
  ${CYAN}status${NC}               Verify API token and show zone details, nameservers, and SSL mode.
  ${CYAN}list, ls${NC}             List DNS records in the zone (filter with --type or --name).
  ${CYAN}set-record, upsert${NC}   Idempotently create or update a DNS record (A, CNAME, TXT, etc.).
  ${CYAN}delete-record, rm${NC}    Delete a DNS record by ID or by domain name.
  ${CYAN}purge-cache, purge${NC}   Purge Cloudflare edge cache (all or specific URLs).
  ${CYAN}ssl, tls${NC}             View or update SSL/TLS encryption mode (strict, full, flexible, off).
  ${CYAN}export${NC}               Export all zone records in standard BIND format.
  ${CYAN}help${NC}                 Display detailed command usage and examples.

${BOLD}Record Options (set-record / list):${NC}
  --type <type>        DNS record type: A, AAAA, CNAME, TXT, MX, etc. (default: A).
  --proxied            Route traffic through Cloudflare edge proxy (default for A/CNAME).
  --no-proxied         Direct origin routing (DNS-only, bypass Cloudflare proxy).
  --ttl <seconds>      Time to live in seconds (default: 1 for Automatic).
  --comment <text>     Optional descriptive comment for the DNS record.

${BOLD}Global Options:${NC}
  --domain <domain>    Primary zone domain (default: harborline.social or \$PRIMARY_DOMAIN).
  --token <token>      Cloudflare API Bearer token (default: \$CLOUDFLARE_API_TOKEN).
  --zone-id <id>       Cloudflare Zone ID (auto-discovered if token is provided).
  --urls <url1,url2>   Comma-separated list of URLs to purge for purge-cache.
  --all                Purge everything for purge-cache (default if no URLs).
  --json               Output raw API JSON response for programmatic pipelines.
  --debug              Show verbose HTTP debug information.
  --dry-run            Simulate all operations without performing cloud mutations.
  --yes, -y            Auto-approve destructive operations (no confirmation prompt).
  --help, -h           Show this help message.

${BOLD}Examples:${NC}
  # Check token validity and zone status
  ./scripts/cloudflare.sh status

  # List all records in the zone
  ./scripts/cloudflare.sh list

  # Add or update a 3rd-level staging subdomain
  ./scripts/cloudflare.sh set-record staging 159.203.184.21

  # Add or update an API subdomain with FQDN
  ./scripts/cloudflare.sh set-record api.harborline.social 159.203.184.21 --proxied

  # Add CNAME for Spaces CDN
  ./scripts/cloudflare.sh set-record cdn harborline-media-prod.nyc3.digitaloceanspaces.com --type CNAME

  # Delete a record by subdomain name
  ./scripts/cloudflare.sh delete-record staging -y

  # Enforce Full (Strict) SSL/TLS encryption
  ./scripts/cloudflare.sh ssl strict

  # Purge all edge cache
  ./scripts/cloudflare.sh purge-cache --all -y
EOF
}

check_prerequisites() {
  local missing=()
  command -v curl >/dev/null 2>&1 || missing+=("curl")
  command -v jq >/dev/null 2>&1 || missing+=("jq")

  if [[ ${#missing[@]} -gt 0 ]]; then
    log_error "Missing required utilities: ${missing[*]}"
    log_info "Please install them via: sudo apt-get install -y ${missing[*]}"
    exit 1
  fi
}

normalize_fqdn() {
  local input="$1"
  local domain="$PRIMARY_DOMAIN"

  # Strip leading/trailing whitespace
  input="$(echo -e "${input}" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"

  if [[ "$input" == "@" || -z "$input" || "$input" == "$domain" ]]; then
    echo "$domain"
  elif [[ "$input" == *."$domain" ]]; then
    echo "$input"
  else
    echo "${input}.${domain}"
  fi
}

cf_api_request() {
  local method="$1"
  local endpoint="$2"
  local data="${3:-}"

  local url="${CF_API_BASE}${endpoint}"

  if [[ "$DEBUG" == "true" ]]; then
    printf "${CYAN}[DEBUG] %s %s${NC}\n" "$method" "$url" >&2
    if [[ -n "$data" ]]; then
      printf "${CYAN}[DEBUG] Payload: %s${NC}\n" "$data" >&2
    fi
  fi

  # In dry run mode for mutating endpoints
  if [[ "$DRY_RUN" == "true" && "$method" != "GET" ]]; then
    log_cmd "curl -s -X ${method} \"${url}\" -H \"Authorization: Bearer [REDACTED]\" -H \"Content-Type: application/json\" ${data:+--data '${data}'}"
    echo '{"success":true,"result":{"id":"mock_cf_simulated_id","simulated":true},"messages":["Dry-run simulation"]}'
    return 0
  fi

  # In dry run mode for GET if token is empty (e.g. CI)
  if [[ "$DRY_RUN" == "true" && -z "$CLOUDFLARE_API_TOKEN" ]]; then
    log_cmd "curl -s -X GET \"${url}\" (simulated dry-run without credentials)"
    if [[ "$endpoint" == "/user/tokens/verify" ]]; then
      echo '{"success":true,"result":{"id":"mock_token_id","status":"active"}}'
    elif [[ "$endpoint" =~ ^/zones\? ]]; then
      echo "{\"success\":true,\"result\":[{\"id\":\"mock_cf_zone_id\",\"name\":\"${PRIMARY_DOMAIN}\",\"status\":\"active\"}]}"
    elif [[ "$endpoint" == "/zones/"*"/settings/ssl" ]]; then
      echo '{"success":true,"result":{"id":"ssl","value":"strict","editable":true}}'
    elif [[ "$endpoint" == "/zones/"*"/settings/tls_client_auth" ]]; then
      echo '{"success":true,"result":{"id":"tls_client_auth","value":"on","editable":true}}'
    elif [[ "$endpoint" == "/zones/"*"/dns_records"* ]]; then
      local all_mock_records="[{\"id\":\"mock_rec_1\",\"type\":\"A\",\"name\":\"${PRIMARY_DOMAIN}\",\"content\":\"159.203.184.21\",\"proxied\":true,\"ttl\":1},{\"id\":\"mock_rec_2\",\"type\":\"A\",\"name\":\"api.${PRIMARY_DOMAIN}\",\"content\":\"159.203.184.21\",\"proxied\":true,\"ttl\":1},{\"id\":\"mock_rec_3\",\"type\":\"A\",\"name\":\"staging.${PRIMARY_DOMAIN}\",\"content\":\"159.203.184.22\",\"proxied\":true,\"ttl\":1},{\"id\":\"mock_rec_4\",\"type\":\"CNAME\",\"name\":\"cdn.${PRIMARY_DOMAIN}\",\"content\":\"harborline-media-prod.nyc3.digitaloceanspaces.com\",\"proxied\":true,\"ttl\":1}]"
      local mock_filtered="$all_mock_records"
      if [[ "$endpoint" =~ name=([^&]+) ]]; then
        local q_name="${BASH_REMATCH[1]}"
        mock_filtered=$(echo "$mock_filtered" | jq --arg n "$q_name" '[.[] | select(.name == $n)]')
      fi
      if [[ "$endpoint" =~ type=([^&]+) ]]; then
        local q_type="${BASH_REMATCH[1]}"
        mock_filtered=$(echo "$mock_filtered" | jq --arg t "$q_type" '[.[] | select(.type == $t)]')
      fi
      echo "{\"success\":true,\"result\":${mock_filtered}}"
    else
      echo "{\"success\":true,\"result\":{\"id\":\"mock_cf_zone_id\",\"name\":\"${PRIMARY_DOMAIN}\",\"status\":\"active\",\"plan\":{\"name\":\"Free Plan\"},\"name_servers\":[\"stevie.ns.cloudflare.com\",\"anirban.ns.cloudflare.com\"],\"paused\":false}}"
    fi
    return 0
  fi

  if [[ -z "$CLOUDFLARE_API_TOKEN" ]]; then
    log_error "Cloudflare API token is not configured."
    log_info "Please set CLOUDFLARE_API_TOKEN in your environment or ${ROOT_DIR}/.env.cloud"
    log_info "Example: export CLOUDFLARE_API_TOKEN=\"your_cf_api_token\""
    exit 1
  fi

  local curl_opts=(-s -X "$method" "$url"
    -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}"
    -H "Content-Type: application/json")

  if [[ -n "$data" ]]; then
    curl_opts+=(--data "$data")
  fi

  local response
  response=$(curl "${curl_opts[@]}")

  local success
  success=$(echo "$response" | jq -r '.success // false' 2>/dev/null || echo "false")

  if [[ "$success" != "true" ]]; then
    local err_msg
    err_msg=$(echo "$response" | jq -r '.errors[0].message // "Unknown Cloudflare API error"' 2>/dev/null || echo "Request failed")
    log_error "Cloudflare API error: ${err_msg}"
    if [[ "$DEBUG" == "true" ]]; then
      echo "$response" | jq . >&2 2>/dev/null || echo "$response" >&2
    fi
    return 1
  fi

  echo "$response"
}

ensure_zone_id() {
  if [[ -n "$CLOUDFLARE_ZONE_ID" ]]; then
    return 0
  fi

  if [[ "$DRY_RUN" == "true" && -z "$CLOUDFLARE_API_TOKEN" ]]; then
    CLOUDFLARE_ZONE_ID="mock_cf_zone_id"
    return 0
  fi

  log_info "Resolving Cloudflare Zone ID for domain ${BOLD}${PRIMARY_DOMAIN}${NC}..."
  local resp
  resp=$(cf_api_request "GET" "/zones?name=${PRIMARY_DOMAIN}&status=active") || return 1

  local zone_id
  zone_id=$(echo "$resp" | jq -r '.result[0].id // empty')

  if [[ -z "$zone_id" ]]; then
    log_error "Could not find active Cloudflare zone for domain '${PRIMARY_DOMAIN}'."
    log_info "Please check your domain name or specify --zone-id explicitly."
    exit 1
  fi

  CLOUDFLARE_ZONE_ID="$zone_id"
  log_info "Resolved Zone ID: ${BOLD}${CLOUDFLARE_ZONE_ID}${NC}"
}

cmd_status() {
  log_info "Checking Cloudflare token and zone status for ${BOLD}${PRIMARY_DOMAIN}${NC}..."
  echo "----------------------------------------------------------------------"

  # 1. Token Verification
  log_info "Verifying API Bearer Token..."
  local token_resp
  token_resp=$(cf_api_request "GET" "/user/tokens/verify") || {
    log_error "Cloudflare API token verification failed."
    exit 1
  }
  local token_status
  token_status=$(echo "$token_resp" | jq -r '.result.status // "unknown"')
  printf "  Token Status:       ${GREEN}%s${NC}\n" "$token_status"

  # 2. Zone Information
  ensure_zone_id
  local zone_resp
  zone_resp=$(cf_api_request "GET" "/zones/${CLOUDFLARE_ZONE_ID}")

  local zone_name zone_status zone_plan zone_paused ns_list
  zone_name=$(echo "$zone_resp" | jq -r '.result.name // "unknown"')
  zone_status=$(echo "$zone_resp" | jq -r '.result.status // "unknown"')
  zone_plan=$(echo "$zone_resp" | jq -r '.result.plan.name // "Unknown"')
  zone_paused=$(echo "$zone_resp" | jq -r '.result.paused // false')
  ns_list=$(echo "$zone_resp" | jq -r '.result.name_servers // [] | join(", ")')

  printf "  Zone Name:          ${BOLD}%s${NC}\n" "$zone_name"
  printf "  Zone ID:            %s\n" "$CLOUDFLARE_ZONE_ID"
  printf "  Zone Status:        %s\n" "$zone_status"
  printf "  Service Plan:       %s\n" "$zone_plan"
  printf "  Paused:             %s\n" "$zone_paused"
  printf "  Nameservers:        %s\n" "$ns_list"

  # 3. SSL/TLS Status
  local ssl_resp ssl_mode
  ssl_resp=$(cf_api_request "GET" "/zones/${CLOUDFLARE_ZONE_ID}/settings/ssl" 2>/dev/null || echo '{"result":{"value":"unknown"}}')
  ssl_mode=$(echo "$ssl_resp" | jq -r '.result.value // "unknown"')

  local auth_pull_resp auth_pull_mode
  auth_pull_resp=$(cf_api_request "GET" "/zones/${CLOUDFLARE_ZONE_ID}/settings/tls_client_auth" 2>/dev/null || echo '{"result":{"value":"off"}}')
  auth_pull_mode=$(echo "$auth_pull_resp" | jq -r '.result.value // "off"')

  printf "  SSL/TLS Encryption: %s" "$ssl_mode"
  if [[ "$ssl_mode" == "strict" ]]; then
    printf " ${GREEN}(Full Strict - Production Compliant)${NC}\n"
  elif [[ "$ssl_mode" == "full" ]]; then
    printf " ${YELLOW}(Full - Encrypted without CA verification)${NC}\n"
  else
    printf " ${RED}(Warning: Insecure mode)${NC}\n"
  fi
  printf "  Origin Pull Auth:   %s\n" "$auth_pull_mode"

  # 4. Total DNS Record Count
  local rec_resp total_records
  rec_resp=$(cf_api_request "GET" "/zones/${CLOUDFLARE_ZONE_ID}/dns_records?per_page=1" 2>/dev/null || echo '{"result_info":{"total_count":0}}')
  total_records=$(echo "$rec_resp" | jq -r '.result_info.total_count // (.result | length)')
  printf "  DNS Records Count:  %s\n" "$total_records"

  echo "----------------------------------------------------------------------"
  log_success "Cloudflare zone is active and accessible."
}

cmd_list() {
  ensure_zone_id
  log_info "Fetching DNS records for ${BOLD}${PRIMARY_DOMAIN}${NC}..."

  local query="?per_page=100"
  if [[ -n "$FILTER_TYPE" ]]; then
    query="${query}&type=${FILTER_TYPE}"
  fi
  if [[ -n "$FILTER_NAME" ]]; then
    local norm_filter
    norm_filter=$(normalize_fqdn "$FILTER_NAME")
    query="${query}&name=${norm_filter}"
  fi

  local resp
  resp=$(cf_api_request "GET" "/zones/${CLOUDFLARE_ZONE_ID}/dns_records${query}")

  if [[ "$OUTPUT_JSON" == "true" ]]; then
    echo "$resp" | jq .
    return 0
  fi

  local count
  count=$(echo "$resp" | jq -r '.result | length')

  if [[ "$count" -eq 0 ]]; then
    log_warn "No DNS records matched query (${FILTER_TYPE:-all types}, ${FILTER_NAME:-all names})."
    return 0
  fi

  echo "-------------------------------------------------------------------------------------------------------------------------"
  printf "%-7s %-32s %-40s %-12s %-8s %s\n" "TYPE" "NAME" "CONTENT" "PROXY" "TTL" "RECORD ID"
  echo "-------------------------------------------------------------------------------------------------------------------------"

  echo "$resp" | jq -r '.result[] | [.type, .name, .content, (if .proxied then "Yes ☁️" else "No" end), (if .ttl == 1 then "Auto" else (.ttl|tostring) end), .id] | @tsv' | \
  while IFS=$'\t' read -r r_type r_name r_content r_proxied r_ttl r_id; do
    # Truncate content for display if too long
    local display_content="$r_content"
    if [[ ${#display_content} -gt 38 ]]; then
      display_content="${display_content:0:35}..."
    fi
    printf "%-7s %-32s %-40s %-12s %-8s %s\n" "$r_type" "$r_name" "$display_content" "$r_proxied" "$r_ttl" "$r_id"
  done
  echo "-------------------------------------------------------------------------------------------------------------------------"
  log_success "Total records displayed: ${count}"
}

cmd_set_record() {
  local name="$ARG_1"
  local content="$ARG_2"

  if [[ -z "$name" || -z "$content" ]]; then
    log_error "Missing required arguments for set-record."
    log_info "Usage: ./scripts/cloudflare.sh set-record <subdomain_or_fqdn> <ip_or_target> [options]"
    log_info "Example: ./scripts/cloudflare.sh set-record staging 159.203.184.21"
    log_info "Example: ./scripts/cloudflare.sh set-record cdn harborline-media-prod.nyc3.digitaloceanspaces.com --type CNAME"
    exit 1
  fi

  ensure_zone_id

  local fqdn
  fqdn=$(normalize_fqdn "$name")

  # Uppercase record type
  local type="${RECORD_TYPE^^}"

  # Validate proxy eligibility
  local proxied_val="$RECORD_PROXIED"
  if [[ "$type" =~ ^(TXT|MX|NS|SRV|CAA|PTR)$ ]]; then
    if [[ "$RECORD_PROXIED" == "true" && "$PROXIED_EXPLICIT" == "true" ]]; then
      log_warn "Record type ${type} does not support Cloudflare proxying. Disabling proxy."
    fi
    proxied_val="false"
  fi

  log_info "Preparing DNS record: ${BOLD}${type}${NC} ${BOLD}${fqdn}${NC} -> ${BOLD}${content}${NC} (Proxied: ${proxied_val}, TTL: ${RECORD_TTL})"

  # Query for existing records matching this name and type
  local search_resp existing_record_id existing_content existing_proxied
  search_resp=$(cf_api_request "GET" "/zones/${CLOUDFLARE_ZONE_ID}/dns_records?type=${type}&name=${fqdn}")
  existing_record_id=$(echo "$search_resp" | jq -r '.result[0].id // empty')
  existing_content=$(echo "$search_resp" | jq -r '.result[0].content // empty')
  existing_proxied=$(echo "$search_resp" | jq -r '.result[0].proxied // empty')

  local payload
  payload=$(jq -n \
    --arg type "$type" \
    --arg name "$fqdn" \
    --arg content "$content" \
    --argjson ttl "$RECORD_TTL" \
    --argjson proxied "$proxied_val" \
    --arg comment "$RECORD_COMMENT" \
    '{type: $type, name: $name, content: $content, ttl: $ttl, proxied: $proxied, comment: $comment}')

  if [[ -n "$existing_record_id" ]]; then
    # Record exists: check if update is needed
    if [[ "$existing_content" == "$content" && "$existing_proxied" == "$proxied_val" ]]; then
      log_success "Record ${type} ${fqdn} is already configured with target ${content} (ID: ${existing_record_id})."
      return 0
    fi

    log_info "Existing record found (ID: ${existing_record_id}, Current: ${existing_content}). Updating..."
    local update_resp
    update_resp=$(cf_api_request "PUT" "/zones/${CLOUDFLARE_ZONE_ID}/dns_records/${existing_record_id}" "$payload") || {
      log_error "Failed to update record."
      exit 1
    }
    log_success "Successfully updated DNS record: ${type} ${fqdn} -> ${content}"
  else
    # Record does not exist: create it
    log_info "No existing record found. Creating new DNS record..."
    local create_resp
    create_resp=$(cf_api_request "POST" "/zones/${CLOUDFLARE_ZONE_ID}/dns_records" "$payload") || {
      log_error "Failed to create record."
      exit 1
    }
    log_success "Successfully created DNS record: ${type} ${fqdn} -> ${content}"
  fi
}

cmd_delete_record() {
  local target="$ARG_1"

  if [[ -z "$target" ]]; then
    log_error "Missing record ID or domain name to delete."
    log_info "Usage: ./scripts/cloudflare.sh delete-record <record_id_or_name> [--type A] [-y]"
    exit 1
  fi

  ensure_zone_id

  local record_id=""
  local record_name=""

  # Check if target is a 32-character hex ID
  if [[ "$target" =~ ^[a-f0-9]{32}$ ]]; then
    record_id="$target"
    record_name="ID: ${target}"
  else
    # Target is a domain or subdomain name
    local fqdn
    fqdn=$(normalize_fqdn "$target")
    record_name="$fqdn"

    local query="?name=${fqdn}"
    if [[ -n "$FILTER_TYPE" ]]; then
      query="${query}&type=${FILTER_TYPE^^}"
    fi

    local search_resp
    search_resp=$(cf_api_request "GET" "/zones/${CLOUDFLARE_ZONE_ID}/dns_records${query}")

    local match_count
    match_count=$(echo "$search_resp" | jq -r '.result | length')

    if [[ "$match_count" -eq 0 ]]; then
      log_warn "No DNS record found matching name '${fqdn}'${FILTER_TYPE:+ and type ${FILTER_TYPE}}."
      return 0
    elif [[ "$match_count" -gt 1 ]]; then
      log_warn "Multiple records found for '${fqdn}'. Please delete by record ID or specify --type:"
      echo "$search_resp" | jq -r '.result[] | "  - ID: \(.id) | Type: \(.type) | Content: \(.content)"'
      exit 1
    fi

    record_id=$(echo "$search_resp" | jq -r '.result[0].id')
    local rec_type rec_content
    rec_type=$(echo "$search_resp" | jq -r '.result[0].type')
    rec_content=$(echo "$search_resp" | jq -r '.result[0].content')
    record_name="${rec_type} ${fqdn} -> ${rec_content} (ID: ${record_id})"
  fi

  if [[ "$AUTO_APPROVE" != "true" && "$DRY_RUN" != "true" ]]; then
    printf "${YELLOW}Are you sure you want to delete DNS record: %s? [y/N]: ${NC}" "$record_name"
    read -r response
    if [[ "$response" != [yY] && "$response" != [yY][eE][sS] ]]; then
      log_info "Operation aborted by user."
      exit 0
    fi
  fi

  log_info "Deleting DNS record: ${record_name}..."
  cf_api_request "DELETE" "/zones/${CLOUDFLARE_ZONE_ID}/dns_records/${record_id}" >/dev/null
  log_success "Successfully deleted DNS record: ${record_name}"
}

cmd_purge_cache() {
  ensure_zone_id

  local payload=""

  if [[ -n "$PURGE_URLS" ]]; then
    # Purge specific URLs
    local json_array
    json_array=$(echo "$PURGE_URLS" | tr ',' '\n' | jq -R . | jq -s .)
    payload=$(jq -n --argjson files "$json_array" '{files: $files}')
    log_info "Purging Cloudflare cache for specific files: ${PURGE_URLS}"
  else
    # Purge everything
    if [[ "$AUTO_APPROVE" != "true" && "$DRY_RUN" != "true" ]]; then
      printf "${YELLOW}Purging ALL cache will temporarily increase origin server load. Continue? [y/N]: ${NC}"
      read -r response
      if [[ "$response" != [yY] && "$response" != [yY][eE][sS] ]]; then
        log_info "Cache purge aborted by user."
        exit 0
      fi
    fi
    payload='{"purge_everything":true}'
    log_info "Purging ALL edge cache for zone ${BOLD}${PRIMARY_DOMAIN}${NC}..."
  fi

  cf_api_request "POST" "/zones/${CLOUDFLARE_ZONE_ID}/purge_cache" "$payload" >/dev/null
  log_success "Cloudflare edge cache successfully purged."
}

cmd_ssl() {
  ensure_zone_id

  local target_mode="${ARG_1:-$SSL_TARGET_MODE}"

  if [[ -z "$target_mode" ]]; then
    # View current mode
    log_info "Retrieving SSL/TLS settings for ${BOLD}${PRIMARY_DOMAIN}${NC}..."
    local ssl_resp
    ssl_resp=$(cf_api_request "GET" "/zones/${CLOUDFLARE_ZONE_ID}/settings/ssl")
    local cur_mode cur_modified
    cur_mode=$(echo "$ssl_resp" | jq -r '.result.value // "unknown"')
    cur_modified=$(echo "$ssl_resp" | jq -r '.result.modified_on // "N/A"')

    local auth_pull_resp auth_pull_val
    auth_pull_resp=$(cf_api_request "GET" "/zones/${CLOUDFLARE_ZONE_ID}/settings/tls_client_auth" 2>/dev/null || echo '{"result":{"value":"off"}}')
    auth_pull_val=$(echo "$auth_pull_resp" | jq -r '.result.value // "off"')

    printf "  SSL/TLS Encryption Mode: %s\n" "$cur_mode"
    printf "  Origin Pull Client Auth: %s\n" "$auth_pull_val"
    printf "  Last Modified:           %s\n" "$cur_modified"
    echo ""
    log_info "To change mode, run: ./scripts/cloudflare.sh ssl [strict|full|flexible|off]"
    log_info "To toggle origin pull, run: ./scripts/cloudflare.sh ssl origin-pull [on|off]"
    return 0
  fi

  if [[ "$target_mode" == "origin-pull" ]]; then
    local toggle="${ARG_2:-}"
    if [[ "$toggle" != "on" && "$toggle" != "off" ]]; then
      log_error "origin-pull requires 'on' or 'off'. (e.g. ./scripts/cloudflare.sh ssl origin-pull on)"
      exit 1
    fi
    log_info "Setting Authenticated Origin Pulls to '${toggle}'..."
    cf_api_request "PATCH" "/zones/${CLOUDFLARE_ZONE_ID}/settings/tls_client_auth" "{\"value\":\"${toggle}\"}" >/dev/null
    log_success "Authenticated Origin Pulls updated to: ${toggle}"
    return 0
  fi

  # Validate SSL mode
  if [[ ! "$target_mode" =~ ^(strict|full|flexible|off)$ ]]; then
    log_error "Invalid SSL mode '${target_mode}'. Allowed values: strict, full, flexible, off."
    exit 1
  fi

  log_info "Updating SSL/TLS encryption mode for ${PRIMARY_DOMAIN} to ${BOLD}${target_mode}${NC}..."
  cf_api_request "PATCH" "/zones/${CLOUDFLARE_ZONE_ID}/settings/ssl" "{\"value\":\"${target_mode}\"}" >/dev/null
  log_success "SSL/TLS encryption mode updated to: ${target_mode}"
}

cmd_export() {
  ensure_zone_id
  log_info "Exporting DNS records in standard BIND format..."
  local url="${CF_API_BASE}/zones/${CLOUDFLARE_ZONE_ID}/dns_records/export"

  if [[ "$DRY_RUN" == "true" && -z "$CLOUDFLARE_API_TOKEN" ]]; then
    log_cmd "curl -s -X GET \"${url}\" -H \"Authorization: Bearer [REDACTED]\""
    echo ";; BIND Zone File for ${PRIMARY_DOMAIN} (Simulated Dry-Run)"
    echo "\$ORIGIN ${PRIMARY_DOMAIN}."
    echo "@ IN A 159.203.184.21"
    echo "api IN A 159.203.184.21"
    echo "staging IN A 159.203.184.22"
    return 0
  fi

  curl -s -X GET "$url" \
    -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" \
    -H "Content-Type: text/plain"
}

# ==============================================================================
# Argument Parsing
# ==============================================================================

POSITIONAL_ARGS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    help|--help|-h)
      show_help
      exit 0
      ;;
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --yes|-y)
      AUTO_APPROVE=true
      shift
      ;;
    --json)
      OUTPUT_JSON=true
      shift
      ;;
    --debug)
      DEBUG=true
      shift
      ;;
    --type)
      RECORD_TYPE="$2"
      FILTER_TYPE="$2"
      shift 2
      ;;
    --proxied)
      RECORD_PROXIED="true"
      PROXIED_EXPLICIT=true
      shift
      ;;
    --no-proxied)
      RECORD_PROXIED="false"
      PROXIED_EXPLICIT=true
      shift
      ;;
    --ttl)
      RECORD_TTL="$2"
      shift 2
      ;;
    --comment)
      RECORD_COMMENT="$2"
      shift 2
      ;;
    --domain)
      PRIMARY_DOMAIN="$2"
      shift 2
      ;;
    --token)
      CLOUDFLARE_API_TOKEN="$2"
      shift 2
      ;;
    --zone-id)
      CLOUDFLARE_ZONE_ID="$2"
      shift 2
      ;;
    --urls)
      PURGE_URLS="$2"
      shift 2
      ;;
    --all)
      PURGE_ALL=true
      shift
      ;;
    *)
      POSITIONAL_ARGS+=("$1")
      shift
      ;;
  esac
done

if [[ ${#POSITIONAL_ARGS[@]} -eq 0 ]]; then
  show_help
  exit 0
fi

COMMAND="${POSITIONAL_ARGS[0]}"
ARG_1="${POSITIONAL_ARGS[1]:-}"
ARG_2="${POSITIONAL_ARGS[2]:-}"
ARG_3="${POSITIONAL_ARGS[3]:-}"

# Prerequisite verification
check_prerequisites

# Command dispatch
case "$COMMAND" in
  status)
    cmd_status
    ;;
  list|list-records|ls)
    cmd_list
    ;;
  set-record|add-record|upsert)
    cmd_set_record
    ;;
  delete-record|delete|rm)
    cmd_delete_record
    ;;
  purge-cache|purge)
    cmd_purge_cache
    ;;
  ssl|tls|set-ssl)
    cmd_ssl
    ;;
  export|dns-export)
    cmd_export
    ;;
  *)
    log_error "Unknown command: '${COMMAND}'"
    echo ""
    show_help
    exit 1
    ;;
esac
