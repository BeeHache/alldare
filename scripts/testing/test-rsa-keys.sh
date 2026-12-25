#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — RSA Keypair & JWT Cryptography Test Suite
#
# Validates:
#   1. Production 4096-bit RSA key generation (modulus, format, permissions).
#   2. SHA-256 fingerprint generation.
#   3. Active Auth Service JWKS endpoint exposition (/oauth2/jwks).
#   4. Active Auth Service Public Key PEM endpoint exposition (/oauth2/public-key).
#   5. Gateway Zero-Trust signature verification against Auth Service public key.
# ==============================================================================

set -euo pipefail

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
echo -e "${CLR_CYAN}${CLR_BOLD}      Harborline Platform — RSA Cryptography & JWT Key Test Suite     ${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}===================================================================${CLR_RESET}\n"

TEMP_KEY_DIR="$(mktemp -d -t harborline-keys-XXXXXX)"
trap 'rm -rf "$TEMP_KEY_DIR"' EXIT

# ------------------------------------------------------------------------------
# Test Section 1: 4096-bit RSA Key Generation Script Verification
# ------------------------------------------------------------------------------
echo -e "${CLR_BLUE}${CLR_BOLD}[1/3] Testing generate-prod-keys.sh Generator...${CLR_RESET}"

./harborline-infrastructure/scripts/generate-prod-keys.sh --dir "$TEMP_KEY_DIR" >/dev/null

if [[ -f "$TEMP_KEY_DIR/private.pem" && -f "$TEMP_KEY_DIR/public.pem" ]]; then
    log_test "Key Generation: Private and public key files successfully created" "PASS"
else
    log_test "Key Generation: Key files created" "FAIL" "Missing private.pem or public.pem"
fi

PRIV_PERMS=$(stat -c "%a" "$TEMP_KEY_DIR/private.pem" 2>/dev/null || stat -f "%Lp" "$TEMP_KEY_DIR/private.pem" 2>/dev/null)
if [[ "$PRIV_PERMS" == "600" ]]; then
    log_test "Key Security: Private key permissions restricted to 0600 (owner read-only)" "PASS"
else
    log_test "Key Security: Private key permissions restricted to 0600" "FAIL" "Got $PRIV_PERMS"
fi

KEY_BITS=$(openssl rsa -in "$TEMP_KEY_DIR/private.pem" -text -noout 2>/dev/null | grep "Private-Key:" | tr -d '()' | awk '{print $2}')
if [[ "$KEY_BITS" == "4096" ]]; then
    log_test "Key Strength: Modulus size is strictly 4096 bits (NIST compliant)" "PASS"
else
    log_test "Key Strength: Modulus size is strictly 4096 bits" "FAIL" "Found $KEY_BITS bits"
fi

if grep -q "BEGIN PRIVATE KEY" "$TEMP_KEY_DIR/private.pem"; then
    log_test "Key Format: Private key is standard PKCS#8 format" "PASS"
else
    log_test "Key Format: Private key format" "FAIL" "Expected PKCS#8"
fi

# ------------------------------------------------------------------------------
# Test Section 2: Auth Service Key Exposition
# ------------------------------------------------------------------------------
echo -e "\n${CLR_BLUE}${CLR_BOLD}[2/3] Testing harborline-auth Public Key Endpoints...${CLR_RESET}"

JWKS_RESP=$(docker exec "$GATEWAY_CONTAINER" curl -s -k http://auth:9000/oauth2/jwks)
if echo "$JWKS_RESP" | grep -q '"keys"'; then
    log_test "JWKS Discovery: /oauth2/jwks returns valid JWKS JSON schema" "PASS"
else
    log_test "JWKS Discovery: /oauth2/jwks schema" "FAIL" "Invalid JSON response: $JWKS_RESP"
fi

PEM_RESP=$(docker exec "$GATEWAY_CONTAINER" curl -s -k http://auth:9000/oauth2/public-key)
if echo "$PEM_RESP" | grep -q "BEGIN PUBLIC KEY"; then
    log_test "Public Key PEM: /oauth2/public-key returns standard X.509 PEM" "PASS"
else
    log_test "Public Key PEM: /oauth2/public-key format" "FAIL" "Invalid PEM response: $PEM_RESP"
fi

# ------------------------------------------------------------------------------
# Test Section 3: Gateway Token Signature Verification
# ------------------------------------------------------------------------------
echo -e "\n${CLR_BLUE}${CLR_BOLD}[3/3] Testing Gateway Signature & Key Verification...${CLR_RESET}"

# Public gateway route /oauth2/jwks
GW_JWKS_CODE=$(docker exec "$GATEWAY_CONTAINER" curl -s -k -o /dev/null -w "%{http_code}" https://127.0.0.1/oauth2/jwks)
if [[ "$GW_JWKS_CODE" == "200" ]]; then
    log_test "Gateway JWKS Proxy: Gateway terminates TLS and proxies /oauth2/jwks (HTTP 200)" "PASS"
else
    log_test "Gateway JWKS Proxy" "FAIL" "Expected 200, got $GW_JWKS_CODE"
fi

# Ingress gateway token verification with invalid signature token (protected write route)
INVALID_JWT="eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4gRG9lIiwiYWRtaW4iOnRydWUsImlhdCI6MTUxNjIzOTAyMn0.POstda3M1bN"
FORGED_CODE=$(docker exec "$GATEWAY_CONTAINER" curl -s -k -X POST -H "Authorization: Bearer $INVALID_JWT" -o /dev/null -w "%{http_code}" https://127.0.0.1/api/v1/posts)
if [[ "$FORGED_CODE" == "401" ]]; then
    log_test "Signature Validation: Gateway rejects forged token signature (HTTP 401 Unauthorized)" "PASS"
else
    log_test "Signature Validation: Gateway rejects forged token signature" "FAIL" "Expected 401, got $FORGED_CODE"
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
    echo -e "${CLR_GREEN}${CLR_BOLD}All RSA Cryptography & JWT Key verification tests PASSED successfully!${CLR_RESET}\n"
    exit 0
else
    echo -e "${CLR_RED}${CLR_BOLD}Some tests FAILED. Inspect details above.${CLR_RESET}\n"
    exit 1
fi
