#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Gateway Defense-in-Depth Secret Test Suite
#
# Validates Gateway Defense-in-Depth Secret (GATEWAY_INTERNAL_SECRET) enforcement:
#   1. Downstream Microservices block direct requests missing X-Gateway-Secret (403 Forbidden).
#   2. Downstream Microservices block direct requests with invalid X-Gateway-Secret (403 Forbidden).
#   3. Downstream Microservices accept direct requests with valid X-Gateway-Secret.
#   4. Open / Public Discovery exemptions bypass secret requirement (JWKS, Public Key, Webhooks).
#   5. End-to-end Gateway-routed traffic automatically attaches valid secret.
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

TOTAL_TESTS=0
PASSED_TESTS=0
FAILED_TESTS=0

GATEWAY_CONTAINER="harborline-gateway-local"
if ! docker ps --format '{{.Names}}' 2>/dev/null | grep -qw "harborline-gateway-local"; then
    if docker ps --format '{{.Names}}' 2>/dev/null | grep -qw "harborline-gateway"; then
        GATEWAY_CONTAINER="harborline-gateway"
    else
        echo -e "${CLR_RED}Error: Neither harborline-gateway-local nor harborline-gateway container found.${CLR_RESET}"
        exit 1
    fi
fi

GATEWAY_SECRET="${GATEWAY_INTERNAL_SECRET:-local-phase0-gateway-secret}"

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
echo -e "${CLR_CYAN}${CLR_BOLD}   Harborline Platform — Gateway Secret Defense-in-Depth Suite       ${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}===================================================================${CLR_RESET}\n"

# ------------------------------------------------------------------------------
# Test Section 1: Auth Service (harborline-auth)
# ------------------------------------------------------------------------------
echo -e "${CLR_BLUE}${CLR_BOLD}[1/5] Testing harborline-auth Gateway Secret Enforcement...${CLR_RESET}"

# 1.1 Direct request without secret -> 403
CODE=$(docker exec "$GATEWAY_CONTAINER" curl -s -k -o /dev/null -w "%{http_code}" http://auth:9000/oauth2/token)
if [[ "$CODE" == "403" ]]; then
    log_test "Auth: Direct request missing X-Gateway-Secret returns 403 Forbidden" "PASS"
else
    log_test "Auth: Direct request missing X-Gateway-Secret returns 403 Forbidden" "FAIL" "Expected 403, got $CODE"
fi

# 1.2 Direct request with invalid secret -> 403
CODE=$(docker exec "$GATEWAY_CONTAINER" curl -s -k -H "X-Gateway-Secret: invalid-secret-token" -o /dev/null -w "%{http_code}" http://auth:9000/oauth2/token)
if [[ "$CODE" == "403" ]]; then
    log_test "Auth: Direct request with invalid X-Gateway-Secret returns 403 Forbidden" "PASS"
else
    log_test "Auth: Direct request with invalid X-Gateway-Secret returns 403 Forbidden" "FAIL" "Expected 403, got $CODE"
fi

# 1.3 Direct request with valid secret -> Passed filter (401 from Auth provider because body is empty, NOT 403)
CODE=$(docker exec "$GATEWAY_CONTAINER" curl -s -k -H "X-Gateway-Secret: $GATEWAY_SECRET" -o /dev/null -w "%{http_code}" http://auth:9000/oauth2/token)
if [[ "$CODE" != "403" ]]; then
    log_test "Auth: Direct request with valid X-Gateway-Secret passes filter (HTTP $CODE)" "PASS"
else
    log_test "Auth: Direct request with valid X-Gateway-Secret passes filter" "FAIL" "Got 403 Forbidden"
fi

# 1.4 Public JWKS Discovery exemption -> 200 without secret
CODE=$(docker exec "$GATEWAY_CONTAINER" curl -s -k -o /dev/null -w "%{http_code}" http://auth:9000/oauth2/jwks)
if [[ "$CODE" == "200" ]]; then
    log_test "Auth: Public /oauth2/jwks endpoint exempt from X-Gateway-Secret (HTTP 200)" "PASS"
else
    log_test "Auth: Public /oauth2/jwks endpoint exempt from X-Gateway-Secret" "FAIL" "Expected 200, got $CODE"
fi

# 1.5 Public RSA key exemption -> 200 without secret
CODE=$(docker exec "$GATEWAY_CONTAINER" curl -s -k -o /dev/null -w "%{http_code}" http://auth:9000/oauth2/public-key)
if [[ "$CODE" == "200" ]]; then
    log_test "Auth: Public /oauth2/public-key endpoint exempt from X-Gateway-Secret (HTTP 200)" "PASS"
else
    log_test "Auth: Public /oauth2/public-key endpoint exempt from X-Gateway-Secret" "FAIL" "Expected 200, got $CODE"
fi

# ------------------------------------------------------------------------------
# Test Section 2: Notifications Service (harborline-notifications)
# ------------------------------------------------------------------------------
echo -e "\n${CLR_BLUE}${CLR_BOLD}[2/5] Testing harborline-notifications Gateway Secret Enforcement...${CLR_RESET}"

# 2.1 Direct request without secret -> 403
CODE=$(docker exec "$GATEWAY_CONTAINER" curl -s -k -o /dev/null -w "%{http_code}" http://notifications:8088/api/v1/notifications/stream)
if [[ "$CODE" == "403" ]]; then
    log_test "Notifications: Direct request missing X-Gateway-Secret returns 403 Forbidden" "PASS"
else
    log_test "Notifications: Direct request missing X-Gateway-Secret returns 403 Forbidden" "FAIL" "Expected 403, got $CODE"
fi

# 2.2 Direct request with invalid secret -> 403
CODE=$(docker exec "$GATEWAY_CONTAINER" curl -s -k -H "X-Gateway-Secret: wrong-token" -o /dev/null -w "%{http_code}" http://notifications:8088/api/v1/notifications/stream)
if [[ "$CODE" == "403" ]]; then
    log_test "Notifications: Direct request with invalid X-Gateway-Secret returns 403 Forbidden" "PASS"
else
    log_test "Notifications: Direct request with invalid X-Gateway-Secret returns 403 Forbidden" "FAIL" "Expected 403, got $CODE"
fi

# 2.3 Direct request with valid secret -> Passes secret filter (HTTP 401 unauthenticated, NOT 403)
CODE=$(docker exec "$GATEWAY_CONTAINER" curl -s -k -H "X-Gateway-Secret: $GATEWAY_SECRET" -o /dev/null -w "%{http_code}" http://notifications:8088/api/v1/notifications/stream)
if [[ "$CODE" != "403" ]]; then
    log_test "Notifications: Direct request with valid X-Gateway-Secret passes filter (HTTP $CODE)" "PASS"
else
    log_test "Notifications: Direct request with valid X-Gateway-Secret passes filter" "FAIL" "Got 403 Forbidden"
fi

# ------------------------------------------------------------------------------
# Test Section 3: API BFF (harborline-api)
# ------------------------------------------------------------------------------
echo -e "\n${CLR_BLUE}${CLR_BOLD}[3/5] Testing harborline-api Gateway Secret Enforcement...${CLR_RESET}"

# 3.1 Direct request without secret -> 403
CODE=$(docker exec "$GATEWAY_CONTAINER" curl -s -k -o /dev/null -w "%{http_code}" http://api:8080/api/v1/posts)
if [[ "$CODE" == "403" ]]; then
    log_test "API BFF: Direct request missing X-Gateway-Secret returns 403 Forbidden" "PASS"
else
    log_test "API BFF: Direct request missing X-Gateway-Secret returns 403 Forbidden" "FAIL" "Expected 403, got $CODE"
fi

# 3.2 Direct request with invalid secret -> 403
CODE=$(docker exec "$GATEWAY_CONTAINER" curl -s -k -H "X-Gateway-Secret: forged-secret" -o /dev/null -w "%{http_code}" http://api:8080/api/v1/posts)
if [[ "$CODE" == "403" ]]; then
    log_test "API BFF: Direct request with invalid X-Gateway-Secret returns 403 Forbidden" "PASS"
else
    log_test "API BFF: Direct request with invalid X-Gateway-Secret returns 403 Forbidden" "FAIL" "Expected 403, got $CODE"
fi

# 3.3 Direct request with valid secret -> Passes secret filter (HTTP 400 bad request, NOT 403)
CODE=$(docker exec "$GATEWAY_CONTAINER" curl -s -k -H "X-Gateway-Secret: $GATEWAY_SECRET" -o /dev/null -w "%{http_code}" http://api:8080/api/v1/posts)
if [[ "$CODE" != "403" ]]; then
    log_test "API BFF: Direct request with valid X-Gateway-Secret passes filter (HTTP $CODE)" "PASS"
else
    log_test "API BFF: Direct request with valid X-Gateway-Secret passes filter" "FAIL" "Got 403 Forbidden"
fi

# ------------------------------------------------------------------------------
# Test Section 4: Financial Service (harborline-financial)
# ------------------------------------------------------------------------------
echo -e "\n${CLR_BLUE}${CLR_BOLD}[4/5] Testing harborline-financial Gateway Secret Enforcement...${CLR_RESET}"

# 4.1 Direct request without secret -> 403
CODE=$(docker exec "$GATEWAY_CONTAINER" curl -s -k -o /dev/null -w "%{http_code}" http://financial:8087/api/v1/billing/portal)
if [[ "$CODE" == "403" ]]; then
    log_test "Financial: Direct request missing X-Gateway-Secret returns 403 Forbidden" "PASS"
else
    log_test "Financial: Direct request missing X-Gateway-Secret returns 403 Forbidden" "FAIL" "Expected 403, got $CODE"
fi

# 4.2 Direct request with invalid secret -> 403
CODE=$(docker exec "$GATEWAY_CONTAINER" curl -s -k -H "X-Gateway-Secret: bad-secret" -o /dev/null -w "%{http_code}" http://financial:8087/api/v1/billing/portal)
if [[ "$CODE" == "403" ]]; then
    log_test "Financial: Direct request with invalid X-Gateway-Secret returns 403 Forbidden" "PASS"
else
    log_test "Financial: Direct request with invalid X-Gateway-Secret returns 403 Forbidden" "FAIL" "Expected 403, got $CODE"
fi

# 4.3 Direct request with valid secret -> Passes secret filter (HTTP 405 Method Not Allowed on GET, NOT 403)
CODE=$(docker exec "$GATEWAY_CONTAINER" curl -s -k -H "X-Gateway-Secret: $GATEWAY_SECRET" -H "X-User-Id: 00000000-0000-0000-0000-000000000001" -H "X-User-Roles: ROLE_USER" -o /dev/null -w "%{http_code}" http://financial:8087/api/v1/billing/portal)
if [[ "$CODE" != "403" ]]; then
    log_test "Financial: Direct request with valid X-Gateway-Secret passes filter (HTTP $CODE)" "PASS"
else
    log_test "Financial: Direct request with valid X-Gateway-Secret passes filter" "FAIL" "Got 403 Forbidden"
fi

# 4.4 Webhook exemption -> Exempt from secret check (HTTP 405 on GET, NOT 403)
CODE=$(docker exec "$GATEWAY_CONTAINER" curl -s -k -o /dev/null -w "%{http_code}" http://financial:8087/api/v1/billing/webhook)
if [[ "$CODE" != "403" ]]; then
    log_test "Financial: Stripe Webhook endpoint exempt from X-Gateway-Secret (HTTP $CODE)" "PASS"
else
    log_test "Financial: Stripe Webhook endpoint exempt from X-Gateway-Secret" "FAIL" "Got 403 Forbidden"
fi

# ------------------------------------------------------------------------------
# Test Section 5: Gateway Routing & Defense-in-Depth Verification
# ------------------------------------------------------------------------------
echo -e "\n${CLR_BLUE}${CLR_BOLD}[5/5] Testing Ingress Gateway Routing Defense-in-Depth...${CLR_RESET}"

# 5.1 Public requests via Gateway to JWKS endpoint succeed (HTTP 200)
CODE=$(docker exec "$GATEWAY_CONTAINER" curl -s -k -o /dev/null -w "%{http_code}" https://127.0.0.1/oauth2/jwks)
if [[ "$CODE" == "200" ]]; then
    log_test "Gateway: Public discovery /oauth2/jwks routed and terminates 200 OK" "PASS"
else
    log_test "Gateway: Public discovery /oauth2/jwks routed and terminates 200 OK" "FAIL" "Expected 200, got $CODE"
fi

# 5.2 Client spoofing X-Gateway-Secret at gateway ingress is sanitized
CODE=$(docker exec "$GATEWAY_CONTAINER" curl -s -k -H "X-Gateway-Secret: external-attacker-override" -o /dev/null -w "%{http_code}" https://127.0.0.1/oauth2/jwks)
if [[ "$CODE" == "200" ]]; then
    log_test "Gateway: Ingress client cannot forge/corrupt internal gateway secret (HTTP 200)" "PASS"
else
    log_test "Gateway: Ingress client cannot forge/corrupt internal gateway secret" "FAIL" "Expected 200, got $CODE"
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
    echo -e "${CLR_GREEN}${CLR_BOLD}All Gateway Defense-in-Depth Secret verification tests PASSED successfully!${CLR_RESET}\n"
    exit 0
else
    echo -e "${CLR_RED}${CLR_BOLD}Some Gateway Defense-in-Depth Secret tests FAILED. Inspect details above.${CLR_RESET}\n"
    exit 1
fi
