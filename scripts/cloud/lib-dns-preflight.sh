#!/usr/bin/env bash
# Shared DNS resolution & Cloudflare pre-flight verification helpers
# executed before provisioning or spinning up cloud droplets.

resolve_dns_host() {
  local host="$1"
  local resolved=""

  if command -v getent >/dev/null 2>&1; then
    resolved=$(getent ahosts "$host" 2>/dev/null | awk '{print $1}' | sort -u | tr '\n' ' ' | sed 's/[[:space:]]*$//' || true)
  fi

  if [[ -z "$resolved" ]] && command -v python3 >/dev/null 2>&1; then
    resolved=$(python3 -c '
import socket, sys
try:
    infos = socket.getaddrinfo(sys.argv[1], None)
    ips = sorted({info[4][0] for info in infos})
    print(" ".join(ips))
except Exception:
    pass
' "$host" 2>/dev/null || true)
  fi

  if [[ -z "$resolved" ]]; then
    return 1
  fi
  echo "$resolved"
  return 0
}

verify_cloudflare_credentials() {
  local zone_domain="$1"

  if [[ -z "${CLOUDFLARE_API_TOKEN:-}" ]]; then
    log_error "CLOUDFLARE_API_TOKEN is not set (checked environment and .env.cloud/.env)."
    return 1
  fi

  if [[ -z "${CLOUDFLARE_ZONE_ID:-}" ]]; then
    log_info "CLOUDFLARE_ZONE_ID not set; attempting auto-discovery for zone '${zone_domain}'..."
    local zone_resp discovered_id
    zone_resp=$(curl -s -X GET "https://api.cloudflare.com/client/v4/zones?name=${zone_domain}&status=active" \
      -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" \
      -H "Content-Type: application/json")
    discovered_id=$(echo "$zone_resp" | jq -r '.result[0].id // empty' 2>/dev/null || true)
    if [[ -z "$discovered_id" ]]; then
      log_error "Failed to auto-discover CLOUDFLARE_ZONE_ID for zone '${zone_domain}'."
      return 1
    fi
    CLOUDFLARE_ZONE_ID="$discovered_id"
    export CLOUDFLARE_ZONE_ID
    log_success "Discovered CLOUDFLARE_ZONE_ID: ${CLOUDFLARE_ZONE_ID}"
  fi

  local verify_resp verify_ok zone_name
  verify_resp=$(curl -s -X GET "https://api.cloudflare.com/client/v4/zones/${CLOUDFLARE_ZONE_ID}" \
    -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" \
    -H "Content-Type: application/json")
  verify_ok=$(echo "$verify_resp" | jq -r '.success // false' 2>/dev/null || echo "false")
  if [[ "$verify_ok" != "true" ]]; then
    local err_msg
    err_msg=$(echo "$verify_resp" | jq -r '.errors[0].message // "Unknown Cloudflare API error"' 2>/dev/null || echo "Unknown Cloudflare API error")
    log_error "Cloudflare API verification failed for zone '${CLOUDFLARE_ZONE_ID}': ${err_msg}"
    return 1
  fi

  zone_name=$(echo "$verify_resp" | jq -r '.result.name // empty' 2>/dev/null || true)
  log_success "Cloudflare API verified for zone '${zone_name:-$CLOUDFLARE_ZONE_ID}'."
  return 0
}

verify_dns_preflight() {
  local zone_domain="$1"
  shift
  local domains=("$@")

  if [[ "${SKIP_DNS_CHECK:-false}" == "true" ]]; then
    log_warn "Skipping pre-flight DNS & Cloudflare verification (--skip-dns-check)."
    return 0
  fi

  log_info "Running pre-flight DNS & Cloudflare verification before droplet spin-up..."
  if [[ "${DRY_RUN:-false}" == "true" ]]; then
    log_cmd "Verify DNS resolution for: ${domains[*]}"
    log_cmd "Verify Cloudflare API token & zone for: ${zone_domain}"
    return 0
  fi

  local failed=0
  local domain resolved
  for domain in "${domains[@]}"; do
    if resolved=$(resolve_dns_host "$domain"); then
      log_info "  ✓ DNS ${domain} -> ${resolved}"
    else
      log_error "  ✗ DNS resolution failed for '${domain}'"
      failed=$((failed + 1))
    fi
  done

  if ! verify_cloudflare_credentials "$zone_domain"; then
    failed=$((failed + 1))
  fi

  if [[ "$failed" -gt 0 ]]; then
    log_error "Pre-flight DNS verification failed (${failed} issue(s)) — aborting before droplet creation."
    log_info "Ensure DNS records resolve and CLOUDFLARE_API_TOKEN / CLOUDFLARE_ZONE_ID are set (e.g. in .env.cloud),"
    log_info "or pass --skip-dns-check to bypass this check intentionally."
    return 1
  fi

  log_success "Pre-flight DNS & Cloudflare verification passed."
  return 0
}
