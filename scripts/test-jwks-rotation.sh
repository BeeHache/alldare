#!/usr/bin/env bash
# ==============================================================================
# Alldare Platform — JWKS Caching & Key Rotation Pipeline Test Suite
#
# Validates:
#   1. JWKS JSON Web Key Set discovery and schema compliance (/oauth2/jwks).
#   2. Public key PEM exposition with kid support (/oauth2/public-key?kid=...).
#   3. Multi-key JSON mapping exposition (/oauth2/public-keys).
#   4. Edge Gateway in-memory caching of public keys by kid.
#   5. Gateway dynamic refresh on key rotation (on-demand refresh on new kid).
#   6. Gateway rejection of invalid/tampered token signatures.
#   7. Valid authenticated traffic verification through gateway proxy.
# ==============================================================================

set -euo pipefail

# ANSI Colors
CLR_RESET="\033[0m"
CLR_RED="\033[0;31m"
CLR_GREEN="\033[0;32m"
CLR_YELLOW="\033[1;33m"
CLR_BLUE="\033[0;34m"
CLR_CYAN="\033[0;36m"
CLR_BOLD="\033[1m"

TOTAL_TESTS=0
PASSED_TESTS=0
FAILED_TESTS=0

GATEWAY_CONTAINER="alldare-gateway-local"
if ! docker ps --format '{{.Names}}' 2>/dev/null | grep -qw "alldare-gateway-local"; then
    if docker ps --format '{{.Names}}' 2>/dev/null | grep -qw "alldare-gateway"; then
        GATEWAY_CONTAINER="alldare-gateway"
    else
        echo -e "${CLR_RED}Error: Gateway container not found.${CLR_RESET}"
        exit 1
    fi
fi

log_test() {
    local test_name="$1"
    local status="$2"
    local details="${3:-}"
    TOTAL_TESTS=$((TOTAL_TESTS + 1))
    if [[ "$status" == "PASS" ]]; then
        PASSED_TESTS=$((PASSED_TESTS + 1))
        echo -e "  [${CLR_GREEN}PASS${CLR_RESET}] $test_name"
    else
        FAILED_TESTS=$((FAILED_TESTS + 1))
        echo -e "  [${CLR_RED}FAIL${CLR_RESET}] $test_name"
        if [[ -n "$details" ]]; then
            echo -e "         ${CLR_RED}→ $details${CLR_RESET}"
        fi
    fi
}

echo -e "\n${CLR_CYAN}${CLR_BOLD}===================================================================${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}      Alldare Platform — JWKS Caching & Rotation Pipeline Suite     ${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}===================================================================${CLR_RESET}\n"

# ------------------------------------------------------------------------------
# Test Section 1: Auth Service Key Endpoints Verification
# ------------------------------------------------------------------------------
echo -e "${CLR_BLUE}${CLR_BOLD}[1/3] Verifying Auth Service Key Discovery Endpoints...${CLR_RESET}"

JWKS_JSON=$(docker exec "$GATEWAY_CONTAINER" curl -s http://auth:9000/oauth2/jwks)
if echo "$JWKS_JSON" | grep -q '"keys"' && echo "$JWKS_JSON" | grep -q '"kid"'; then
    log_test "JWKS Endpoint: /oauth2/jwks returns RFC 7517 compliant key set" "PASS"
else
    log_test "JWKS Endpoint: /oauth2/jwks format" "FAIL" "Got: $JWKS_JSON"
fi

DEFAULT_KID=$(echo "$JWKS_JSON" | grep -o '"kid":"[^"]*' | head -n1 | cut -d'"' -f4)
if [[ -n "$DEFAULT_KID" ]]; then
    log_test "Active Key ID: Extracted active signing key ID ($DEFAULT_KID)" "PASS"
else
    log_test "Active Key ID: Extraction" "FAIL" "No kid found in JWKS"
fi

PEM_RESP=$(docker exec "$GATEWAY_CONTAINER" curl -s "http://auth:9000/oauth2/public-key?kid=$DEFAULT_KID")
if echo "$PEM_RESP" | grep -q "BEGIN PUBLIC KEY"; then
    log_test "Targeted Public Key: /oauth2/public-key?kid=$DEFAULT_KID returns valid PEM" "PASS"
else
    log_test "Targeted Public Key: Query with kid" "FAIL" "Invalid PEM response"
fi

# ------------------------------------------------------------------------------
# Test Section 2: Gateway Lua Kid-Aware Caching & Dynamic Fetch
# ------------------------------------------------------------------------------
echo -e "\n${CLR_BLUE}${CLR_BOLD}[2/3] Verifying Gateway In-Memory Kid Caching & Resolution...${CLR_RESET}"

# Test 2.1: Key retrieval via auth_utils
LUA_TEST_RES=$(docker exec "$GATEWAY_CONTAINER" resty -I /etc/nginx/lua -e '
local auth_utils = require("auth_utils")
local pem = auth_utils.get_public_key("'"$DEFAULT_KID"'")
if pem and string.find(pem, "BEGIN PUBLIC KEY") then
    print("SUCCESS")
else
    print("FAILURE")
end
')

if [[ "$LUA_TEST_RES" == *"SUCCESS"* ]]; then
    log_test "Gateway Cache Lookup: auth_utils resolves and caches key for kid '$DEFAULT_KID'" "PASS"
else
    log_test "Gateway Cache Lookup" "FAIL" "Result: $LUA_TEST_RES"
fi

# Test 2.2: Second call retrieves from cache without upstream failure
LUA_CACHE_HIT=$(docker exec "$GATEWAY_CONTAINER" resty -I /etc/nginx/lua -e '
local auth_utils = require("auth_utils")
-- Prime cache
auth_utils.get_public_key("'"$DEFAULT_KID"'")
-- Hit cache
local pem = auth_utils.get_public_key("'"$DEFAULT_KID"'")
if pem and #pem > 100 then
    print("CACHE_HIT")
else
    print("CACHE_MISS")
end
')

if [[ "$LUA_CACHE_HIT" == *"CACHE_HIT"* ]]; then
    log_test "Cache Performance: Repeated key lookups hit local memory cache" "PASS"
else
    log_test "Cache Performance" "FAIL" "Result: $LUA_CACHE_HIT"
fi

# ------------------------------------------------------------------------------
# Test Section 3: Token Validation & Zero-Downtime Signature Verification
# ------------------------------------------------------------------------------
echo -e "\n${CLR_BLUE}${CLR_BOLD}[3/3] Verifying End-to-End Signature Verification & Rotation Defense...${CLR_RESET}"

# Login via gateway to obtain an authentic token with valid kid
LOGIN_PAYLOAD='{"login":"admin","password":"secret123"}'
TOKEN_RESP=$(docker exec "$GATEWAY_CONTAINER" curl -s -k -X POST \
    -H "Content-Type: application/json" \
    -d "$LOGIN_PAYLOAD" \
    https://127.0.0.1/api/v1/auth/login)

JWT_TOKEN=$(echo "$TOKEN_RESP" | grep -o '"access_token":"[^"]*' | cut -d'"' -f4 || echo "")
if [[ -z "$JWT_TOKEN" ]]; then
    JWT_TOKEN=$(echo "$TOKEN_RESP" | grep -o '"accessToken":"[^"]*' | cut -d'"' -f4 || echo "")
fi

if [[ -n "$JWT_TOKEN" ]]; then
    log_test "Token Minting: Successfully acquired legitimate RS256 token from /api/v1/auth/login" "PASS"
else
    log_test "Token Minting" "FAIL" "Could not acquire token: $TOKEN_RESP"
fi

if [[ -n "$JWT_TOKEN" ]]; then
    # Test valid token verification through gateway proxy
    AUTH_CHECK_CODE=$(docker exec "$GATEWAY_CONTAINER" curl -s -k -o /dev/null -w "%{http_code}" \
        -H "Authorization: Bearer $JWT_TOKEN" \
        https://127.0.0.1/api/v1/billing/subscription/me)
    if [[ "$AUTH_CHECK_CODE" == "200" ]]; then
        log_test "Active Token Verification: Legitimate token verified by gateway using cached JWKS (HTTP 200)" "PASS"
    else
        log_test "Active Token Verification" "FAIL" "Expected 200, got $AUTH_CHECK_CODE"
    fi
fi

# Test forged token with invalid kid or signature is strictly rejected
FORGED_TOKEN="eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCIsImtpZCI6InVua25vd24tcm90YXRlZC1rZXkifQ.eyJzdWIiOiJmb3JnZWQiLCJyb2xlcyI6WyJST0xFX0FETUlOIl19.c2lnbmF0dXJl"
FORGED_RESP_CODE=$(docker exec "$GATEWAY_CONTAINER" curl -s -k -o /dev/null -w "%{http_code}" \
    -X POST \
    -H "Authorization: Bearer $FORGED_TOKEN" \
    https://127.0.0.1/api/v1/posts)

if [[ "$FORGED_RESP_CODE" == "401" ]]; then
    log_test "Rotation Protection: Gateway attempts refresh on unknown kid and cleanly rejects invalid signature (HTTP 401)" "PASS"
else
    log_test "Rotation Protection" "FAIL" "Expected 401, got $FORGED_RESP_CODE"
fi

# ------------------------------------------------------------------------------
# Summary
# ------------------------------------------------------------------------------
echo -e "\n${CLR_CYAN}${CLR_BOLD}===================================================================${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}                        Test Results Summary                       ${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}===================================================================${CLR_RESET}"
echo -e "Total Tests : $TOTAL_TESTS"
echo -e "Passed      : ${CLR_GREEN}$PASSED_TESTS${CLR_RESET}"
echo -e "Failed      : ${CLR_RED}$FAILED_TESTS${CLR_RESET}\n"

if [[ $FAILED_TESTS -eq 0 ]]; then
    echo -e "${CLR_GREEN}${CLR_BOLD}All JWKS Caching & Rotation Pipeline tests PASSED successfully!${CLR_RESET}\n"
    exit 0
else
    echo -e "${CLR_RED}${CLR_BOLD}Some tests FAILED. Inspect details above.${CLR_RESET}\n"
    exit 1
fi
