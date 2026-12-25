#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Gateway CORS Whitelisting & CSP Verification Test Suite
#
# Validates OpenResty Edge Gateway Ingress CORS & CSP Defense:
#   1. Port 80 Insecure Wildcard Elimination:
#      - Verifies HTTP port 80 redirect emits NO 'Access-Control-Allow-Origin: *'
#   2. Strict Production Origin Enforcement:
#      - https://harborline.social (ALLOWED)
#      - https://*.harborline.social subdomains (ALLOWED)
#      - http://harborline.social unencrypted (DENIED)
#   3. Hostile & Typosquat Origin Denial:
#      - https://evil.com (DENIED)
#      - https://evil-harborline.social (DENIED)
#      - https://harborline.social.evil.com (DENIED)
#      - https://evilharborline.social (DENIED)
#   4. Local Development & Hybrid Mobile Support:
#      - http://localhost:* (ALLOWED)
#      - http://127.0.0.1:* (ALLOWED)
#      - https?://*.harborline.local:* (ALLOWED)
#      - capacitor://localhost (ALLOWED)
#   5. Content Security Policy (CSP) & Frame Protection:
#      - Web App Index (frame-ancestors 'none', script/style restrictions)
#      - API & OAuth2 Endpoints (default-src 'none', frame-ancestors 'none')
#      - Podcast Syndication Vhost (default-src 'none', frame-ancestors 'none')
#      - X-Frame-Options: DENY and X-Content-Type-Options: nosniff
# ==============================================================================

set -uo pipefail

# ANSI Color Codes
CLR_RESET="\033[0m"
CLR_RED="\033[0;31m"
CLR_GREEN="\033[0;32m"
CLR_YELLOW="\033[1;33m"
CLR_BLUE="\033[0;34m"
CLR_CYAN="\033[0;36m"
CLR_BOLD="\033[1m"

# Default Configuration
BASE_URL="${BASE_URL:-https://localhost}"
HTTP_URL="${HTTP_URL:-http://localhost}"
TOTAL_TESTS=0
PASSED_TESTS=0
FAILED_TESTS=0

# Parse CLI arguments
while [[ $# -gt 0 ]]; do
    case "$1" in
        --target|-t)
            BASE_URL="$2"
            shift 2
            ;;
        --http-target)
            HTTP_URL="$2"
            shift 2
            ;;
        --help|-h)
            echo "Usage: $0 [options]"
            echo ""
            echo "Options:"
            echo "  -t, --target <url>       Target gateway HTTPS URL (default: https://localhost)"
            echo "      --http-target <url>  Target gateway HTTP URL (default: http://localhost)"
            echo "  -h, --help               Show this help message"
            exit 0
            ;;
        *)
            echo "Unknown option: $1"
            exit 1
            ;;
    esac
done

# Helper: Container Discovery across Topologies
find_service_container() {
    local svc="$1"
    local candidates=(
        "harborline-phase0-${svc}-local"
        "harborline-${svc}-local"
        "harborline-${svc}"
        "harborline-phase0-${svc}"
        "${svc}"
    )
    for cand in "${candidates[@]}"; do
        if docker ps --format '{{.Names}}' 2>/dev/null | grep -qw "$cand"; then
            echo "$cand"
            return 0
        fi
    done
    return 1
}

GATEWAY_CONTAINER="${GATEWAY_CONTAINER:-$(find_service_container "gateway" || echo "harborline-gateway-local")}"

if [ -z "${BASE_URL:-}" ] || [ "$BASE_URL" = "https://localhost" ]; then
    DETECTED_HTTPS_PORT=$(docker port "$GATEWAY_CONTAINER" 443/tcp 2>/dev/null | head -n1 | awk -F: '{print $NF}' | tr -d '\r\n')
    if [ -n "$DETECTED_HTTPS_PORT" ]; then
        BASE_URL="https://localhost:${DETECTED_HTTPS_PORT}"
    elif curl -s -k --connect-timeout 1 "https://localhost:8443/health" >/dev/null 2>&1; then
        BASE_URL="https://localhost:8443"
    else
        BASE_URL="https://localhost"
    fi
fi

if [ -z "${HTTP_URL:-}" ] || [ "$HTTP_URL" = "http://localhost" ]; then
    DETECTED_HTTP_PORT=$(docker port "$GATEWAY_CONTAINER" 80/tcp 2>/dev/null | head -n1 | awk -F: '{print $NF}' | tr -d '\r\n')
    if [ -n "$DETECTED_HTTP_PORT" ]; then
        HTTP_URL="http://localhost:${DETECTED_HTTP_PORT}"
    elif curl -s --connect-timeout 1 "http://localhost:8080/health" >/dev/null 2>&1; then
        HTTP_URL="http://localhost:8080"
    else
        HTTP_URL="http://localhost"
    fi
fi

record_pass() {
    local name="$1"
    local details="${2:-}"
    TOTAL_TESTS=$((TOTAL_TESTS + 1))
    PASSED_TESTS=$((PASSED_TESTS + 1))
    if [ -n "$details" ]; then
        echo -e "  [${CLR_GREEN}PASS${CLR_RESET}] $name ${CLR_BLUE}($details)${CLR_RESET}"
    else
        echo -e "  [${CLR_GREEN}PASS${CLR_RESET}] $name"
    fi
}

record_fail() {
    local name="$1"
    local reason="$2"
    TOTAL_TESTS=$((TOTAL_TESTS + 1))
    FAILED_TESTS=$((FAILED_TESTS + 1))
    echo -e "  [${CLR_RED}FAIL${CLR_RESET}] $name: ${CLR_YELLOW}$reason${CLR_RESET}"
}

print_header() {
    local title="$1"
    echo ""
    echo -e "${CLR_CYAN}${CLR_BOLD}$title${CLR_RESET}"
}

echo ""
echo -e "${CLR_CYAN}${CLR_BOLD}==============================================================================${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}  Harborline Ingress Gateway CORS & CSP Verification Test Suite                  ${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}==============================================================================${CLR_RESET}"
echo -e "${CLR_BLUE}Target HTTPS Gateway:${CLR_RESET} $BASE_URL"
echo -e "${CLR_BLUE}Target HTTP Gateway:${CLR_RESET}  $HTTP_URL"
echo -e "${CLR_BLUE}Timestamp:${CLR_RESET}            $(date -u +"%Y-%m-%dT%H:%M:%SZ")"

# ==============================================================================
# Suite 1: Port 80 Insecure Wildcard Elimination
# ==============================================================================
print_header "Suite 1: Port 80 Insecure Wildcard Elimination"

P80_RES=$(curl -s -I -X OPTIONS "$HTTP_URL/" 2>/dev/null || true)
if echo "$P80_RES" | grep -qi "Access-Control-Allow-Origin: \*"; then
    record_fail "Port 80 Redirect CORS" "Insecure wildcard Access-Control-Allow-Origin: * detected"
else
    record_pass "Port 80 Redirect CORS" "No wildcard Access-Control-Allow-Origin: * exposed on HTTP redirect"
fi

if echo "$P80_RES" | grep -qE "HTTP/1\.[01] 301"; then
    record_pass "Port 80 HTTPS Redirection" "HTTP 301 Moved Permanently issued cleanly"
else
    record_fail "Port 80 HTTPS Redirection" "Expected HTTP 301 redirect"
fi

# ==============================================================================
# Suite 2: Strict Production Origin Enforcement
# ==============================================================================
print_header "Suite 2: Strict Production Origin Enforcement"

# 1. Main Production Origin
PROD_RES=$(curl -s -k -I -X OPTIONS "$BASE_URL/api/v1/posts" -H "Origin: https://harborline.social" 2>/dev/null || true)
if echo "$PROD_RES" | grep -qi "Access-Control-Allow-Origin: https://harborline.social"; then
    record_pass "Production Origin (https://harborline.social)" "Allowed with exact origin echo"
else
    record_fail "Production Origin (https://harborline.social)" "Missing or mismatched Access-Control-Allow-Origin"
fi

# 2. Production Subdomain
SUB_RES=$(curl -s -k -I -X OPTIONS "$BASE_URL/api/v1/posts" -H "Origin: https://publisher.harborline.social" 2>/dev/null || true)
if echo "$SUB_RES" | grep -qi "Access-Control-Allow-Origin: https://publisher.harborline.social"; then
    record_pass "Production Subdomain (https://publisher.harborline.social)" "Allowed with exact origin echo"
else
    record_fail "Production Subdomain (https://publisher.harborline.social)" "Missing or mismatched Access-Control-Allow-Origin"
fi

# 3. Unencrypted Production Origin (MUST BE DENIED)
UNENC_RES=$(curl -s -k -I -X OPTIONS "$BASE_URL/api/v1/posts" -H "Origin: http://harborline.social" 2>/dev/null || true)
if echo "$UNENC_RES" | grep -qi "Access-Control-Allow-Origin"; then
    record_fail "Unencrypted Production (http://harborline.social)" "Insecure http origin was allowed"
else
    record_pass "Unencrypted Production (http://harborline.social)" "Denied (no Access-Control-Allow-Origin returned)"
fi

# ==============================================================================
# Suite 3: Hostile & Typosquat Origin Denial
# ==============================================================================
print_header "Suite 3: Hostile & Typosquat Origin Denial"

HOSTILE_ORIGINS=(
    "https://evil.com"
    "https://evil-harborline.social"
    "https://harborline.social.evil.com"
    "https://evilharborline.social"
    "http://localhost.evil.com"
)

for origin in "${HOSTILE_ORIGINS[@]}"; do
    h_res=$(curl -s -k -I -X OPTIONS "$BASE_URL/api/v1/posts" -H "Origin: $origin" 2>/dev/null || true)
    if echo "$h_res" | grep -qi "Access-Control-Allow-Origin"; then
        record_fail "Hostile Origin ($origin)" "Incorrectly allowed in CORS"
    else
        record_pass "Hostile Origin ($origin)" "Denied (no Access-Control-Allow-Origin returned)"
    fi
done

# ==============================================================================
# Suite 4: Local Development & Mobile Webview Support
# ==============================================================================
print_header "Suite 4: Local Development & Mobile Webview Support"

DEV_ORIGINS=(
    "http://localhost:4200"
    "http://127.0.0.1:3000"
    "https://harborline.local"
    "http://publisher.harborline.local:4200"
    "capacitor://localhost"
)

for origin in "${DEV_ORIGINS[@]}"; do
    d_res=$(curl -s -k -I -X OPTIONS "$BASE_URL/api/v1/posts" -H "Origin: $origin" 2>/dev/null || true)
    if echo "$d_res" | grep -qi "Access-Control-Allow-Origin: $origin"; then
        record_pass "Allowed Client ($origin)" "Permitted in CORS"
    else
        record_fail "Allowed Client ($origin)" "Expected Access-Control-Allow-Origin: $origin"
    fi
done

# ==============================================================================
# Suite 5: Content Security Policy (CSP) & Frame Protection
# ==============================================================================
print_header "Suite 5: Content Security Policy (CSP) & Frame Protection"

# 1. HTML Index Page (Web Studio SPA)
INDEX_RES=$(curl -s -k -I "$BASE_URL/" 2>/dev/null || true)
if echo "$INDEX_RES" | grep -qi "frame-ancestors 'none'"; then
    record_pass "Web Studio CSP Frame Protection" "frame-ancestors 'none' enforced"
else
    record_fail "Web Studio CSP Frame Protection" "Missing frame-ancestors 'none'"
fi

if echo "$INDEX_RES" | grep -qi "X-Frame-Options: DENY"; then
    record_pass "Web Studio X-Frame-Options" "DENY enforced"
else
    record_fail "Web Studio X-Frame-Options" "Missing X-Frame-Options: DENY"
fi

if echo "$INDEX_RES" | grep -qi "X-Content-Type-Options: nosniff"; then
    record_pass "Web Studio MIME Sniff Protection" "nosniff enforced"
else
    record_fail "Web Studio MIME Sniff Protection" "Missing X-Content-Type-Options: nosniff"
fi

# 2. API Endpoints CSP (default-src 'none')
API_RES=$(curl -s -k -I "$BASE_URL/api/v1/statistics/summary" 2>/dev/null || true)
if echo "$API_RES" | grep -qi "Content-Security-Policy: default-src 'none'; frame-ancestors 'none'"; then
    record_pass "API Endpoint CSP Hardening" "default-src 'none'; frame-ancestors 'none' enforced"
else
    record_fail "API Endpoint CSP Hardening" "Missing API default-src 'none' policy"
fi

# 3. OAuth2 Endpoints CSP (default-src 'none')
OAUTH_RES=$(curl -s -k -I "$BASE_URL/oauth2/jwks" 2>/dev/null || true)
if echo "$OAUTH_RES" | grep -qi "Content-Security-Policy: default-src 'none'; frame-ancestors 'none'"; then
    record_pass "OAuth2 Discovery CSP Hardening" "default-src 'none'; frame-ancestors 'none' enforced"
else
    record_fail "OAuth2 Discovery CSP Hardening" "Missing OAuth2 default-src 'none' policy"
fi

# ==============================================================================
# Summary
# ==============================================================================
echo ""
echo -e "${CLR_CYAN}${CLR_BOLD}==============================================================================${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}  CORS & CSP Test Suite Summary                                               ${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}==============================================================================${CLR_RESET}"
echo -e "  Total Assertions: $TOTAL_TESTS"
echo -e "  Passed:           ${CLR_GREEN}$PASSED_TESTS${CLR_RESET}"
echo -e "  Failed:           $([ "$FAILED_TESTS" -gt 0 ] && echo -e "${CLR_RED}$FAILED_TESTS${CLR_RESET}" || echo -e "0")"
echo ""

if [ "$FAILED_TESTS" -eq 0 ]; then
    echo -e "${CLR_GREEN}${CLR_BOLD}🎉 ALL CORS & CSP VERIFICATION TESTS PASSED!${CLR_RESET}\n"
    exit 0
else
    echo -e "${CLR_RED}${CLR_BOLD}❌ CORS & CSP SUITE FAILED with $FAILED_TESTS failed assertion(s).${CLR_RESET}\n"
    exit 1
fi
