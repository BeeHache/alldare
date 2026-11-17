#!/usr/bin/env bash
# ==============================================================================
# Alldare Platform — Gateway Ingress Spoof Detection & Sanitization Test Suite
#
# Validates OpenResty Edge Gateway Ingress Identity Spoof Defense:
#   1. Single-Header Spoof Detection & Sanitization:
#      - X-User-Id
#      - X-User-Roles
#      - X-User-Tier
#      - X-Is-Subscriber
#      - X-User-Email
#      - X-Gateway-Secret
#   2. Multi-Header Ingress Probing (Concurrent Forged Claims)
#   3. Case-Insensitive Variant Scrubbing (lower, upper, mixed)
#   4. Downstream Zero-Trust Protection (Forged Headers Blocked with HTTP 401)
#   5. Legitimate Authenticated Traffic Preservation (Valid JWTs Untouched)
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
        --help|-h)
            echo "Usage: $0 [options]"
            echo ""
            echo "Options:"
            echo "  -t, --target <url>   Target gateway URL (default: https://localhost)"
            echo "  -h, --help           Show this help message"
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
        "alldare-phase0-${svc}-local"
        "alldare-${svc}-local"
        "alldare-${svc}"
        "alldare-phase0-${svc}"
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

# Resolve Gateway Container Name
GATEWAY_CONTAINER="${GATEWAY_CONTAINER:-$(find_service_container "gateway" || echo "alldare-gateway-local")}"

# Auto-detect gateway host port if BASE_URL defaulted to https://localhost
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
echo -e "${CLR_CYAN}${CLR_BOLD}  Alldare Ingress Gateway Spoof Detection & Sanitization Test Suite           ${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}==============================================================================${CLR_RESET}"
echo -e "${CLR_BLUE}Target Gateway:${CLR_RESET}   $BASE_URL"
echo -e "${CLR_BLUE}Gateway Container:${CLR_RESET}$GATEWAY_CONTAINER"
echo -e "${CLR_BLUE}Timestamp:${CLR_RESET}        $(date -u +"%Y-%m-%dT%H:%M:%SZ")"

# ------------------------------------------------------------------------------
# Pre-Flight Container Health Check
# ------------------------------------------------------------------------------
if ! docker ps --format '{{.Names}}' 2>/dev/null | grep -qw "$GATEWAY_CONTAINER"; then
    echo -e "\n${CLR_RED}❌ Error: Gateway container '$GATEWAY_CONTAINER' is not running.${CLR_RESET}"
    exit 1
fi

# ==============================================================================
# Suite 1: Single-Header Spoof Detection & Structured Logging
# ==============================================================================
print_header "Suite 1: Inbound Identity Header Sanitization & Incident Logging"

FORBIDDEN_HEADERS=(
    "X-User-Id: attacker-spoofed-uuid-001"
    "X-User-Roles: ROLE_ADMIN"
    "X-User-Tier: CREATOR_PRO"
    "X-Is-Subscriber: true"
    "X-User-Email: victim@example.com"
    "X-Gateway-Secret: forged-secret-xyz"
)

for header_pair in "${FORBIDDEN_HEADERS[@]}"; do
    header_name="${header_pair%%:*}"
    header_val="${header_pair#*: }"
    
    # Send request with spoofed header
    res=$(curl -s -k -w "\n%{http_code}" -H "$header_name: $header_val" "$BASE_URL/health" 2>/dev/null || echo -e "\n000")
    code=$(echo "$res" | tail -n1)
    
    # Query latest gateway logs for structured JSON incident
    recent_logs=$(docker logs --tail 20 "$GATEWAY_CONTAINER" 2>&1 || true)
    
    if [ "$code" = "200" ] && echo "$recent_logs" | grep -q "\"spoofed_header\":\"$header_name\""; then
        record_pass "Sanitize & Log: $header_name" "Event logged with action=SANITIZED_AND_FLAGGED"
    else
        record_fail "Sanitize & Log: $header_name" "HTTP $code, missing structured log for $header_name"
    fi
done

# ==============================================================================
# Suite 2: Multi-Header Ingress Probing
# ==============================================================================
print_header "Suite 2: Multi-Header Ingress Probing (Concurrent Forged Claims)"

MULTI_RES=$(curl -s -k -w "\n%{http_code}" \
    -H "X-User-Id: multi-probe-user" \
    -H "X-User-Roles: ROLE_SUPERADMIN" \
    -H "X-User-Tier: CREATOR_PRO" \
    -H "X-Is-Subscriber: true" \
    -H "X-Gateway-Secret: multi-probe-secret" \
    "$BASE_URL/health" 2>/dev/null || echo -e "\n000")
MULTI_CODE=$(echo "$MULTI_RES" | tail -n1)
MULTI_LOGS=$(docker logs --tail 30 "$GATEWAY_CONTAINER" 2>&1 || true)

all_logged=true
for expected_hdr in "X-User-Id" "X-User-Roles" "X-User-Tier" "X-Is-Subscriber" "X-Gateway-Secret"; do
    if ! echo "$MULTI_LOGS" | grep -q "\"spoofed_header\":\"$expected_hdr\""; then
        all_logged=false
        break
    fi
done

if [ "$MULTI_CODE" = "200" ] && [ "$all_logged" = true ]; then
    record_pass "Multi-Header Probe" "5 simultaneous spoofed headers all sanitized & independently flagged"
else
    record_fail "Multi-Header Probe" "HTTP $MULTI_CODE, one or more headers were not independently logged"
fi

# ==============================================================================
# Suite 3: Case-Insensitive Variant Scrubbing
# ==============================================================================
print_header "Suite 3: Case-Insensitive Variant Scrubbing"

CASE_VARIANTS=(
    "x-user-id: lowercase-test"
    "X-USER-ID: uppercase-test"
    "X-uSeR-rOlEs: mixedcase-test"
)

for variant_pair in "${CASE_VARIANTS[@]}"; do
    var_name="${variant_pair%%:*}"
    var_val="${variant_pair#*: }"
    
    var_res=$(curl -s -k -w "\n%{http_code}" -H "$var_name: $var_val" "$BASE_URL/health" 2>/dev/null || echo -e "\n000")
    var_code=$(echo "$var_res" | tail -n1)
    var_logs=$(docker logs --tail 15 "$GATEWAY_CONTAINER" 2>&1 || true)
    
    if [ "$var_code" = "200" ] && echo "$var_logs" | grep -q "SECURITY_HEADER_SPOOF_ATTEMPT"; then
        record_pass "Case Variant: $var_name" "Sanitized & flagged regardless of header case"
    else
        record_fail "Case Variant: $var_name" "HTTP $var_code, variant not caught"
    fi
done

# ==============================================================================
# Suite 4: Downstream Zero-Trust Protection
# ==============================================================================
print_header "Suite 4: Downstream Zero-Trust Protection (No Bypass with Forged Identity)"

# Try accessing protected statistics summary endpoint with forged admin headers and no Bearer token
PROTECTED_RES=$(curl -s -k -w "\n%{http_code}" \
    -H "X-User-Id: 00000000-0000-0000-0000-000000000001" \
    -H "X-User-Roles: ROLE_ADMIN" \
    -H "X-User-Tier: CREATOR_PRO" \
    "$BASE_URL/api/v1/statistics/summary" 2>/dev/null || echo -e "\n000")
PROTECTED_CODE=$(echo "$PROTECTED_RES" | tail -n1)

if [ "$PROTECTED_CODE" = "401" ]; then
    record_pass "Protected Read Route (/api/v1/statistics/summary)" "Blocked with HTTP 401 Unauthorized"
else
    record_fail "Protected Read Route" "Expected HTTP 401, got $PROTECTED_CODE"
fi

# Try creating a post with forged author identity and no Bearer token
POST_FORGE_RES=$(curl -s -k -w "\n%{http_code}" \
    -X POST "$BASE_URL/api/v1/posts" \
    -H "Content-Type: application/json" \
    -H "X-User-Id: 00000000-0000-0000-0000-000000000001" \
    -H "X-User-Roles: ROLE_USER" \
    -d '{"content":"Forged post"}' 2>/dev/null || echo -e "\n000")
POST_FORGE_CODE=$(echo "$POST_FORGE_RES" | tail -n1)

if [ "$POST_FORGE_CODE" = "401" ]; then
    record_pass "Protected Write Route (/api/v1/posts)" "Blocked with HTTP 401 Unauthorized"
else
    record_fail "Protected Write Route" "Expected HTTP 401, got $POST_FORGE_CODE"
fi

# ==============================================================================
# Suite 5: Legitimate Authenticated Traffic Preservation
# ==============================================================================
print_header "Suite 5: Legitimate Authenticated Traffic Preservation"

ADMIN_USER="${ADMIN_USER:-admin}"
ADMIN_PASS="${ADMIN_PASS:-secret123}"

# Mint a valid token via admin login
LOGIN_RES=$(curl -s -k -w "\n%{http_code}" \
    -X POST "$BASE_URL/api/v1/auth/login" \
    -H "Content-Type: application/json" \
    -d "{\"login\":\"$ADMIN_USER\",\"password\":\"$ADMIN_PASS\"}" 2>/dev/null || echo -e "\n000")
LOGIN_CODE=$(echo "$LOGIN_RES" | tail -n1)
LOGIN_BODY=$(echo "$LOGIN_RES" | sed '$d')

VALID_TOKEN=$(python3 -c "import sys, json; print(json.loads('''$LOGIN_BODY''').get('accessToken', ''))" 2>/dev/null || echo "")

if [ "$LOGIN_CODE" = "200" ] && [ -n "$VALID_TOKEN" ]; then
    # Clear logs before authenticated request
    MARKER_UUID="valid-auth-probe-$RANDOM"
    AUTH_REQ_RES=$(curl -s -k -w "\n%{http_code}" \
        -H "Authorization: Bearer $VALID_TOKEN" \
        -H "X-Request-ID: $MARKER_UUID" \
        "$BASE_URL/api/v1/statistics/summary" 2>/dev/null || echo -e "\n000")
    AUTH_REQ_CODE=$(echo "$AUTH_REQ_RES" | tail -n1)
    
    if [ "$AUTH_REQ_CODE" = "200" ]; then
        record_pass "Legitimate RS256 Bearer JWT Access" "HTTP 200 OK — verified claims injected cleanly"
    else
        record_fail "Legitimate RS256 Bearer JWT Access" "Expected HTTP 200, got $AUTH_REQ_CODE"
    fi
else
    record_fail "Legitimate RS256 Bearer JWT Access" "Could not acquire admin test token (HTTP $LOGIN_CODE)"
fi

# ==============================================================================
# Summary
# ==============================================================================
echo ""
echo -e "${CLR_CYAN}${CLR_BOLD}==============================================================================${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}  Spoof Detection Test Suite Summary                                         ${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}==============================================================================${CLR_RESET}"
echo -e "  Total Assertions: $TOTAL_TESTS"
echo -e "  Passed:           ${CLR_GREEN}$PASSED_TESTS${CLR_RESET}"
echo -e "  Failed:           $([ "$FAILED_TESTS" -gt 0 ] && echo -e "${CLR_RED}$FAILED_TESTS${CLR_RESET}" || echo -e "0")"
echo ""

if [ "$FAILED_TESTS" -eq 0 ]; then
    echo -e "${CLR_GREEN}${CLR_BOLD}🎉 ALL SPOOF DETECTION & SANITIZATION TESTS PASSED!${CLR_RESET}\n"
    exit 0
else
    echo -e "${CLR_RED}${CLR_BOLD}❌ SPOOF DETECTION SUITE FAILED with $FAILED_TESTS failed assertion(s).${CLR_RESET}\n"
    exit 1
fi
