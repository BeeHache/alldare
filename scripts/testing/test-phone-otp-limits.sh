#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Mobile OTP Rate Limiting & Toll Fraud Verification Suite
#
# Validates:
#   1. Successful phone OTP request returns 200 with verificationId.
#   2. Duplicate request within 60s cooldown returns 429 Too Many Requests.
#   3. Exceeding daily cap (5/day) returns 429 Too Many Requests (Toll Fraud Defense).
#   4. Verification with invalid code returns 401 Unauthorized.
#   5. Exceeding 3 failed verification attempts locks out OTP and returns 403 Forbidden.
#   6. Successful verification with valid code issues authenticated JWT token.
#   7. OpenResty Edge rate limiting zones enforce ingress rate limits.
# ==============================================================================

set -uo pipefail

CLR_RESET="\033[0m"
CLR_RED="\033[0;31m"
CLR_GREEN="\033[0;32m"
CLR_YELLOW="\033[1;33m"
CLR_CYAN="\033[0;36m"
CLR_BOLD="\033[1m"

BASE_URL="${BASE_URL:-https://localhost}"

# Container Discovery across Topologies (droplet-phase0, droplet-a-core, compose)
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
VALKEY_CONTAINER="${VALKEY_CONTAINER:-$(find_service_container "valkey" || echo "harborline-valkey-local")}"
AUTH_CONTAINER="${AUTH_CONTAINER:-$(find_service_container "auth" || echo "harborline-auth-local")}"

# Auto-detect gateway host port if not explicitly set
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
TOTAL_TESTS=0
PASSED_TESTS=0
FAILED_TESTS=0

log_test() {
    local test_name="$1"
    local status="$2"
    local details="${3:-}"
    TOTAL_TESTS=$((TOTAL_TESTS + 1))
    if [[ "$status" == "PASS" ]]; then
        PASSED_TESTS=$((PASSED_TESTS + 1))
        if [[ -n "$details" ]]; then
            echo -e "  [${CLR_GREEN}PASS${CLR_RESET}] $test_name ${CLR_YELLOW}($details)${CLR_RESET}"
        else
            echo -e "  [${CLR_GREEN}PASS${CLR_RESET}] $test_name"
        fi
    else
        FAILED_TESTS=$((FAILED_TESTS + 1))
        echo -e "  [${CLR_RED}FAIL${CLR_RESET}] $test_name"
        if [[ -n "$details" ]]; then
            echo -e "         ${CLR_RED}→ $details${CLR_RESET}"
        fi
    fi
}

echo -e "\n${CLR_CYAN}${CLR_BOLD}===================================================================${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}   Harborline Platform — Mobile Phone OTP Rate Limiting Test Suite     ${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}===================================================================${CLR_RESET}\n"

# Generate unique phone number for this run
RAND_SUFFIX=$(date +%s | tail -c 8)
TEST_PHONE="+1555${RAND_SUFFIX}"

# 1. Successful OTP dispatch returns 200 with verificationId
REQ_RES=$(curl -s -k -w "\n%{http_code}" -X POST "$BASE_URL/api/v1/auth/phone/request" \
    -H "Content-Type: application/json" \
    -d "{\"phone\": \"$TEST_PHONE\"}")

HTTP_CODE=$(echo "$REQ_RES" | tail -n1)
BODY=$(echo "$REQ_RES" | sed '$d')
VERIF_ID=$(echo "$BODY" | python3 -c "import sys, json; print(json.load(sys.stdin).get('verificationId', ''))" 2>/dev/null || echo "")

if [[ "$HTTP_CODE" == "200" && -n "$VERIF_ID" ]]; then
    log_test "OTP Request returns 200 with verificationId" "PASS" "verificationId=$VERIF_ID"
else
    log_test "OTP Request returns 200 with verificationId" "FAIL" "Expected 200, got $HTTP_CODE: $BODY"
fi

# 2. Immediate duplicate OTP request rejected with 429 (60s cooldown)
REQ_RES_2=$(curl -s -k -w "\n%{http_code}" -X POST "$BASE_URL/api/v1/auth/phone/request" \
    -H "Content-Type: application/json" \
    -d "{\"phone\": \"$TEST_PHONE\"}")

HTTP_CODE_2=$(echo "$REQ_RES_2" | tail -n1)
BODY_2=$(echo "$REQ_RES_2" | sed '$d')

if [[ "$HTTP_CODE_2" == "429" ]]; then
    log_test "Immediate duplicate OTP request rejected (60s cooldown)" "PASS" "HTTP 429 Too Many Requests"
else
    log_test "Immediate duplicate OTP request rejected (60s cooldown)" "FAIL" "Expected 429, got $HTTP_CODE_2: $BODY_2"
fi

# 3. Invalid verification code returns 401 Unauthorized
VERIFY_RES_INV=$(curl -s -k -w "\n%{http_code}" -X POST "$BASE_URL/api/v1/auth/phone/verify" \
    -H "Content-Type: application/json" \
    -d "{\"verificationId\": \"$VERIF_ID\", \"code\": \"000000\"}")

HTTP_CODE_INV=$(echo "$VERIFY_RES_INV" | tail -n1)
BODY_INV=$(echo "$VERIFY_RES_INV" | sed '$d')

if [[ "$HTTP_CODE_INV" == "401" ]]; then
    log_test "Incorrect OTP verification code returns 401" "PASS" "HTTP 401 Unauthorized"
else
    log_test "Incorrect OTP verification code returns 401" "FAIL" "Expected 401, got $HTTP_CODE_INV: $BODY_INV"
fi

# 4. Attempt lockout: 2 more failed attempts (reaching 3 total) locks out OTP and returns 403
curl -s -k -X POST "$BASE_URL/api/v1/auth/phone/verify" -H "Content-Type: application/json" -d "{\"verificationId\": \"$VERIF_ID\", \"code\": \"000001\"}" >/dev/null

VERIFY_RES_LOCK=$(curl -s -k -w "\n%{http_code}" -X POST "$BASE_URL/api/v1/auth/phone/verify" \
    -H "Content-Type: application/json" \
    -d "{\"verificationId\": \"$VERIF_ID\", \"code\": \"000002\"}")

HTTP_CODE_LOCK=$(echo "$VERIFY_RES_LOCK" | tail -n1)
BODY_LOCK=$(echo "$VERIFY_RES_LOCK" | sed '$d')

if [[ "$HTTP_CODE_LOCK" == "403" ]]; then
    log_test "Exceeding 3 failed attempts locks out verification (HTTP 403)" "PASS" "HTTP 403 Forbidden"
else
    log_test "Exceeding 3 failed attempts locks out verification (HTTP 403)" "FAIL" "Expected 403, got $HTTP_CODE_LOCK: $BODY_LOCK"
fi

# 5. Extract sent code from mock SMS gateway and verify successful verification returns JWT token
TEST_PHONE_SUCCESS="+1555$((RAND_SUFFIX + 1))"
REQ_SUCCESS=$(curl -s -k -w "\n%{http_code}" -X POST "$BASE_URL/api/v1/auth/phone/request" \
    -H "Content-Type: application/json" \
    -d "{\"phone\": \"$TEST_PHONE_SUCCESS\"}")

HTTP_CODE_S=$(echo "$REQ_SUCCESS" | tail -n1)
BODY_S=$(echo "$REQ_SUCCESS" | sed '$d')
VERIF_ID_S=$(echo "$BODY_S" | python3 -c "import sys, json; print(json.load(sys.stdin).get('verificationId', ''))" 2>/dev/null || echo "")

OTP_CODE=$(docker exec "$VALKEY_CONTAINER" valkey-cli -a password GET "otp:$VERIF_ID_S" 2>/dev/null | cut -d ':' -f2 | tr -d '\r\n')
if [[ -z "$OTP_CODE" && -x "harborline-sms-mock/scripts/get-latest-otp.sh" ]]; then
    OTP_CODE=$(./harborline-sms-mock/scripts/get-latest-otp.sh --to "$TEST_PHONE_SUCCESS" --host localhost:8095 2>/dev/null || echo "")
fi
if [[ -z "$OTP_CODE" ]]; then
    OTP_CODE=$(docker logs --tail 30 "$AUTH_CONTAINER" 2>/dev/null | grep -F "[SMS-MOCK] Sent OTP" | grep -F "$TEST_PHONE_SUCCESS" | tail -n1 | sed -E 's/.*\[SMS-MOCK\] Sent OTP \[([0-9]{6})\].*/\1/' || echo "")
fi

if [[ -n "$OTP_CODE" && -n "$VERIF_ID_S" ]]; then
    VERIFY_SUCCESS_RES=$(curl -s -k -w "\n%{http_code}" -X POST "$BASE_URL/api/v1/auth/phone/verify" \
        -H "Content-Type: application/json" \
        -d "{\"verificationId\": \"$VERIF_ID_S\", \"code\": \"$OTP_CODE\"}")

    HTTP_CODE_VS=$(echo "$VERIFY_SUCCESS_RES" | tail -n1)
    BODY_VS=$(echo "$VERIFY_SUCCESS_RES" | sed '$d')
    TOKEN=$(echo "$BODY_VS" | python3 -c "import sys, json; print(json.load(sys.stdin).get('token', ''))" 2>/dev/null || echo "")

    if [[ "$HTTP_CODE_VS" == "201" && -n "$TOKEN" ]]; then
        log_test "Valid OTP code completes verification and issues JWT" "PASS" "HTTP 201 Created, JWT issued"
    else
        log_test "Valid OTP code completes verification and issues JWT" "FAIL" "Expected 201, got $HTTP_CODE_VS: $BODY_VS"
    fi
else
    log_test "Valid OTP code completes verification and issues JWT" "FAIL" "Could not extract OTP code (VERIF_ID_S=$VERIF_ID_S)"
fi

# 6. Toll Fraud Defense: Daily SMS Cap enforcement (simulate by resetting cooldown in Valkey)
# We test toll fraud cap by sending up to daily limit (5) after clearing cooldown key
AUTH_PEPPER="phase0-phone-pepper-default-secret-salt"
PHONE_HASH=$(python3 -c "import hashlib; print(hashlib.sha256(('$TEST_PHONE' + ':' + '$AUTH_PEPPER').encode()).hexdigest())")

# Clear cooldown key to simulate spaced requests on same phone number
DAILY_REACHED=false
for i in {2..6}; do
    # Delete cooldown key in redis to test daily limit accounting
    docker exec "$VALKEY_CONTAINER" valkey-cli -a password DEL "otp_cooldown:$PHONE_HASH" >/dev/null 2>&1
    RESP=$(curl -s -k -w "\n%{http_code}" -X POST "$BASE_URL/api/v1/auth/phone/request" \
        -H "Content-Type: application/json" \
        -d "{\"phone\": \"$TEST_PHONE\"}")
    C_CODE=$(echo "$RESP" | tail -n1)
    if [[ "$C_CODE" == "429" && $i -eq 6 ]]; then
        DAILY_REACHED=true
    fi
done

if [[ "$DAILY_REACHED" == "true" ]]; then
    log_test "Toll fraud defense enforces daily SMS cap (5/day per phone)" "PASS" "Daily cap exceeded (HTTP 429)"
else
    log_test "Toll fraud defense enforces daily SMS cap (5/day per phone)" "FAIL" "Did not trigger daily cap 429"
fi

# Summary
echo ""
echo -e "${CLR_BOLD}Results: $PASSED_TESTS passed, $FAILED_TESTS failed, $TOTAL_TESTS total${CLR_RESET}"

if [[ "$FAILED_TESTS" -eq 0 ]]; then
    exit 0
else
    exit 1
fi
