#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Rate Limiting Verification Test Suite
#
# Validates OpenResty Edge Gateway Ingress Rate Limiting:
#   1. Sensitive Auth Endpoints (Client IP-Keyed):
#      - /api/v1/auth/phone/request (3 req/min, burst=3 nodelay)
#      - /api/v1/auth/phone/verify  (5 req/min, burst=5 nodelay)
#      - /api/v1/auth general  (30 req/min, burst=10 nodelay)
#   2. Client IP Isolation (Multi-tenant CGNAT isolation)
#   3. Posts Method-Aware Throttling:
#      - GET  /api/v1/posts (Unthrottled by write limiter)
#      - POST /api/v1/posts (30 req/min, burst=10 nodelay)
#   4. General API Read Endpoints:
#      - /api/v1/statistics/summary (120 req/min, burst=30 nodelay)
#   5. Critical Ingress & Webhook Exemption:
#      - /health & /api/v1/billing/webhook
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
VERBOSE=false
RUN_ALL=true
TOTAL_TESTS=0
PASSED_TESTS=0
FAILED_TESTS=0

# Parse Command-Line Options
while [[ $# -gt 0 ]]; do
    case "$1" in
        --target|-t)
            BASE_URL="$2"
            shift 2
            ;;
        --verbose|-v)
            VERBOSE=true
            shift
            ;;
        --help|-h)
            echo "Usage: $0 [options]"
            echo ""
            echo "Options:"
            echo "  -t, --target <url>   Target gateway URL (default: https://localhost)"
            echo "  -v, --verbose        Show detailed HTTP codes per request"
            echo "  -h, --help           Show this help message"
            exit 0
            ;;
        *)
            echo "Unknown option: $1"
            exit 1
            ;;
    esac
done

# Test session ID to ensure unique test IPs (must be valid IPv4 octet 10-209)
SESSION_ID=$((RANDOM % 200 + 10))

echo ""
echo -e "${CLR_CYAN}${CLR_BOLD}==============================================================================${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}  Harborline Edge Gateway Rate Limiting Verification Suite                      ${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}==============================================================================${CLR_RESET}"
echo -e "${CLR_BLUE}Target Gateway:${CLR_RESET}   $BASE_URL"
echo -e "${CLR_BLUE}Session Prefix:${CLR_RESET}   198.51.$SESSION_ID.*"
echo ""

# Helper: Assert condition and track results
assert_test() {
    local test_name="$1"
    local condition="$2"
    local details="${3:-}"

    TOTAL_TESTS=$((TOTAL_TESTS + 1))
    if eval "$condition"; then
        echo -e "  ${CLR_GREEN}[PASS]${CLR_RESET} $test_name"
        if [ "$VERBOSE" = true ] && [ -n "$details" ]; then
            echo -e "         ${CLR_CYAN}Details: $details${CLR_RESET}"
        fi
        PASSED_TESTS=$((PASSED_TESTS + 1))
    else
        echo -e "  ${CLR_RED}[FAIL]${CLR_RESET} $test_name"
        if [ -n "$details" ]; then
            echo -e "         ${CLR_YELLOW}Reason: $details${CLR_RESET}"
        fi
        FAILED_TESTS=$((FAILED_TESTS + 1))
    fi
}

# Helper: Send N rapid requests and return array of HTTP status codes
# Usage: send_rapid_requests <count> <url> <method> <ip> [extra_header] [data]
send_rapid_requests() {
    local count="$1"
    local url="$2"
    local method="$3"
    local client_ip="$4"
    local extra_header="${5:-}"
    local data="${6:-}"

    local codes=()
    for ((i=1; i<=count; i++)); do
        local cmd=(curl -k -s -o /dev/null -w "%{http_code}" -X "$method" "$url" -H "CF-Connecting-IP: $client_ip")
        if [ -n "$extra_header" ]; then
            cmd+=(-H "$extra_header")
        fi
        if [ -n "$data" ]; then
            cmd+=(-d "$data" -H "Content-Type: application/json")
        fi
        local code
        code=$("${cmd[@]}" 2>/dev/null || echo "000")
        codes+=("$code")
    done
    echo "${codes[*]}"
}

# Count occurrences of a specific HTTP code in a space-separated string
count_codes() {
    local target_code="$1"
    shift
    local count=0
    for c in "$@"; do
        if [ "$c" = "$target_code" ]; then
            count=$((count + 1))
        fi
    done
    echo "$count"
}

# ==============================================================================
# Suite 1: Sensitive Auth Endpoints (Client IP-Keyed)
# ==============================================================================
echo -e "${CLR_BOLD}Suite 1: Sensitive Auth Endpoint Rate Limiting${CLR_RESET}"

# 1.1: Phone OTP Request Rate Limit (3 req/min, burst=3)
# Total capacity before throttling: 4 requests (burst 3 + current 1).
# Requests 5+ must be throttled with HTTP 429.
IP_OTP_REQ="198.51.$SESSION_ID.10"
RESPONSES_OTP_REQ=$(send_rapid_requests 10 "$BASE_URL/api/v1/auth/phone/request" "POST" "$IP_OTP_REQ" "" '{"phoneNumber":"+14155550100"}')
READ_ARRAY=($RESPONSES_OTP_REQ)
C429_OTP_REQ=$(count_codes 429 "${READ_ARRAY[@]}")
FIRST_429_OTP_REQ=-1
for i in "${!READ_ARRAY[@]}"; do
    if [ "${READ_ARRAY[$i]}" = "429" ]; then
        FIRST_429_OTP_REQ=$((i + 1))
        break
    fi
done

assert_test "Phone OTP Request (/api/v1/auth/phone/request): Throttles after burst=3 exhaustion" \
    "[ $C429_OTP_REQ -ge 3 ] && [ $FIRST_429_OTP_REQ -ge 3 ] && [ $FIRST_429_OTP_REQ -le 6 ]" \
    "10 requests yielded $C429_OTP_REQ x 429 responses (first 429 at request #$FIRST_429_OTP_REQ). Codes: $RESPONSES_OTP_REQ"

# 1.2: Phone OTP Verify Rate Limit (5 req/min, burst=5)
# Total capacity before throttling: 6 requests (burst 5 + current 1).
# Requests 7+ must be throttled with HTTP 429.
IP_OTP_VERIFY="198.51.$SESSION_ID.11"
RESPONSES_OTP_VERIFY=$(send_rapid_requests 10 "$BASE_URL/api/v1/auth/phone/verify" "POST" "$IP_OTP_VERIFY" "" '{"phoneNumber":"+14155550100","code":"000000"}')
READ_ARRAY=($RESPONSES_OTP_VERIFY)
C429_OTP_VERIFY=$(count_codes 429 "${READ_ARRAY[@]}")
FIRST_429_OTP_VERIFY=-1
for i in "${!READ_ARRAY[@]}"; do
    if [ "${READ_ARRAY[$i]}" = "429" ]; then
        FIRST_429_OTP_VERIFY=$((i + 1))
        break
    fi
done

assert_test "Phone OTP Verify (/api/v1/auth/phone/verify): Throttles after burst=5 exhaustion" \
    "[ $C429_OTP_VERIFY -ge 3 ] && [ $FIRST_429_OTP_VERIFY -ge 5 ] && [ $FIRST_429_OTP_VERIFY -le 8 ]" \
    "10 requests yielded $C429_OTP_VERIFY x 429 responses (first 429 at request #$FIRST_429_OTP_VERIFY). Codes: $RESPONSES_OTP_VERIFY"

# 1.3: General Auth Rate Limit (/api/v1/auth - 30 req/min, burst=10)
IP_AUTH_GEN="198.51.$SESSION_ID.12"
RESPONSES_AUTH=$(send_rapid_requests 15 "$BASE_URL/api/v1/auth" "GET" "$IP_AUTH_GEN")
READ_ARRAY=($RESPONSES_AUTH)
C429_AUTH=$(count_codes 429 "${READ_ARRAY[@]}")

assert_test "General Auth (/api/v1/auth): Throttles after burst=10 exhaustion" \
    "[ $C429_AUTH -ge 2 ]" \
    "15 requests yielded $C429_AUTH x 429 responses. Codes: $RESPONSES_AUTH"

# 1.4: Client IP Isolation (Multi-tenant / CGNAT check)
# Even though IP_OTP_REQ is currently throttled, IP_FRESH should NOT be throttled.
IP_FRESH="198.51.$SESSION_ID.13"
CODE_FRESH=$(curl -k -s -o /dev/null -w "%{http_code}" -X POST "$BASE_URL/api/v1/auth/phone/request" \
    -H "CF-Connecting-IP: $IP_FRESH" \
    -H "Content-Type: application/json" \
    -d '{"phoneNumber":"+14155550101"}')

assert_test "IP Isolation: Throttling IP A does not affect legitimate IP B" \
    "[ \"$CODE_FRESH\" != \"429\" ]" \
    "IP B ($IP_FRESH) received HTTP $CODE_FRESH while IP A ($IP_OTP_REQ) is throttled."

echo ""

# ==============================================================================
# Suite 2: Posts Method-Aware Throttling (Read vs. Write)
# ==============================================================================
echo -e "${CLR_BOLD}Suite 2: Posts Method-Aware Throttling (Read vs. Write)${CLR_RESET}"

# 2.1: Posts Read (GET) - Must NOT be throttled by the 30 req/min write limiter
IP_POSTS_READ="198.51.$SESSION_ID.20"
RESPONSES_POSTS_GET=$(send_rapid_requests 15 "$BASE_URL/api/v1/posts" "GET" "$IP_POSTS_READ")
READ_ARRAY=($RESPONSES_POSTS_GET)
C429_POSTS_GET=$(count_codes 429 "${READ_ARRAY[@]}")

assert_test "Posts Read (GET /api/v1/posts): Not throttled by write limiter" \
    "[ $C429_POSTS_GET -eq 0 ]" \
    "15 GET requests yielded $C429_POSTS_GET x 429 responses (all passed write limiter). Codes: $RESPONSES_POSTS_GET"

# 2.2: Posts Write (POST) - Must throttle at 30 req/min (burst=10)
IP_POSTS_WRITE="198.51.$SESSION_ID.21"
RESPONSES_POSTS_POST=$(send_rapid_requests 15 "$BASE_URL/api/v1/posts" "POST" "$IP_POSTS_WRITE" "" '{"content":"hello"}')
READ_ARRAY=($RESPONSES_POSTS_POST)
C429_POSTS_POST=$(count_codes 429 "${READ_ARRAY[@]}")
FIRST_429_POSTS=-1
for i in "${!READ_ARRAY[@]}"; do
    if [ "${READ_ARRAY[$i]}" = "429" ]; then
        FIRST_429_POSTS=$((i + 1))
        break
    fi
done

assert_test "Posts Write (POST /api/v1/posts): Throttles at burst=10 exhaustion" \
    "[ $C429_POSTS_POST -ge 3 ] && [ $FIRST_429_POSTS -ge 10 ] && [ $FIRST_429_POSTS -le 13 ]" \
    "15 POST requests yielded $C429_POSTS_POST x 429 responses (first 429 at request #$FIRST_429_POSTS). Codes: $RESPONSES_POSTS_POST"

echo ""

# ==============================================================================
# Suite 3: General API Read Rate Limiting
# ==============================================================================
echo -e "${CLR_BOLD}Suite 3: General API Read Rate Limiting (120 req/min, burst=30)${CLR_RESET}"

# 3.1: Statistics Summary (120 req/min, burst=30)
# Sending 40 requests sequentially allows burst=30 + current, plus ~1-2 requests drained during loop.
IP_API_READ="198.51.$SESSION_ID.30"
RESPONSES_READ=$(send_rapid_requests 40 "$BASE_URL/api/v1/statistics/summary" "GET" "$IP_API_READ")
READ_ARRAY=($RESPONSES_READ)
C429_READ=$(count_codes 429 "${READ_ARRAY[@]}")
FIRST_429_READ=-1
for i in "${!READ_ARRAY[@]}"; do
    if [ "${READ_ARRAY[$i]}" = "429" ]; then
        FIRST_429_READ=$((i + 1))
        break
    fi
done

assert_test "General API Read: Throttles after burst=30 exhaustion" \
    "[ $C429_READ -ge 3 ] && [ $FIRST_429_READ -ge 29 ] && [ $FIRST_429_READ -le 36 ]" \
    "40 requests yielded $C429_READ x 429 responses (first 429 at request #$FIRST_429_READ). First 5: ${READ_ARRAY[*]:0:5} ... Last 5: ${READ_ARRAY[*]:35:5}"

echo ""

# ==============================================================================
# Suite 4: Critical Ingress & Webhook Exemption Verification
# ==============================================================================
echo -e "${CLR_BOLD}Suite 4: Critical Ingress Exemption Verification${CLR_RESET}"

# 4.1: Health Check Ping (/health) - Never throttled
IP_HEALTH="198.51.$SESSION_ID.40"
RESPONSES_HEALTH=$(send_rapid_requests 25 "$BASE_URL/health" "GET" "$IP_HEALTH")
READ_ARRAY=($RESPONSES_HEALTH)
C429_HEALTH=$(count_codes 429 "${READ_ARRAY[@]}")
C200_HEALTH=$(count_codes 200 "${READ_ARRAY[@]}")

assert_test "Health Check (/health): Never throttled (bypasses rate limiting)" \
    "[ $C429_HEALTH -eq 0 ] && [ $C200_HEALTH -eq 25 ]" \
    "25 rapid health probes yielded $C200_HEALTH x 200 OK and 0 x 429. Codes: $RESPONSES_HEALTH"

# 4.2: Billing Webhook (/api/v1/billing/webhook) - Never rate-limited for reliable ingestion
IP_HOOK="198.51.$SESSION_ID.41"
RESPONSES_HOOK=$(send_rapid_requests 20 "$BASE_URL/api/v1/billing/webhook" "POST" "$IP_HOOK" "Stripe-Signature: t=123,v1=mock" '{"id":"evt_test"}')
READ_ARRAY=($RESPONSES_HOOK)
C429_HOOK=$(count_codes 429 "${READ_ARRAY[@]}")

assert_test "Stripe Webhook (/api/v1/billing/webhook): Excluded from rate limits" \
    "[ $C429_HOOK -eq 0 ]" \
    "20 webhook events yielded $C429_HOOK x 429 throttles (all processed by downstream). Codes: $RESPONSES_HOOK"

echo ""

# ==============================================================================
# Summary
# ==============================================================================
echo -e "${CLR_CYAN}${CLR_BOLD}==============================================================================${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}  Rate Limiting Test Suite Summary                                           ${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}==============================================================================${CLR_RESET}"
echo -e "  Total Assertions: $TOTAL_TESTS"
echo -e "  Passed:           ${CLR_GREEN}$PASSED_TESTS${CLR_RESET}"
echo -e "  Failed:           $([ $FAILED_TESTS -gt 0 ] && echo -e "${CLR_RED}$FAILED_TESTS${CLR_RESET}" || echo -e "0")"
echo ""

if [ "$FAILED_TESTS" -eq 0 ]; then
    echo -e "${CLR_GREEN}${CLR_BOLD}🎉 ALL RATE LIMITING TESTS PASSED!${CLR_RESET}"
    exit 0
else
    echo -e "${CLR_RED}${CLR_BOLD}❌ SOME RATE LIMITING TESTS FAILED.${CLR_RESET}"
    exit 1
fi
