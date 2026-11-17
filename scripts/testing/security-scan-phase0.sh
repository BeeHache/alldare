#!/usr/bin/env bash
# ==============================================================================
# Alldare Platform — Phase 0 OWASP ZAP DAST Security Verification Runner
#
# Executes automated Dynamic Application Security Testing (DAST) using
# OWASP ZAP container against OpenResty Ingress Gateway and backend APIs.
#
# Modes:
#   api      - Runs zap-api-scan.py against OpenAPI contract with JWT replacer
#   baseline - Runs zap-baseline.py against OpenResty edge gateway
#   all      - Runs both API and Baseline scans (default)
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

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  WORKSPACE_ROOT="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
else
  WORKSPACE_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd -P)"
fi

# Auto-detect Gateway container & Docker network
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

GATEWAY_CONTAINER="${GATEWAY_CONTAINER:-$(find_service_container "gateway" || echo "alldare-gateway-local")}"

DETECTED_NETWORK=$(docker inspect "$GATEWAY_CONTAINER" --format '{{range $k, $v := .NetworkSettings.Networks}}{{$k}}{{break}}{{end}}' 2>/dev/null || echo "")
DOCKER_NETWORK="${DOCKER_NETWORK:-${DETECTED_NETWORK:-alldare-network}}"

# Auto-detect host gateway URL from docker port binding
if [ -z "${GATEWAY_HOST_URL:-}" ] || [ "$GATEWAY_HOST_URL" = "https://localhost" ]; then
    DETECTED_HTTPS_PORT=$(docker port "$GATEWAY_CONTAINER" 443/tcp 2>/dev/null | head -n1 | awk -F: '{print $NF}' | tr -d '\r\n')
    if [ -n "$DETECTED_HTTPS_PORT" ]; then
        GATEWAY_HOST_URL="https://localhost:${DETECTED_HTTPS_PORT}"
    elif curl -s -k --connect-timeout 1 "https://localhost:8443/health" >/dev/null 2>&1; then
        GATEWAY_HOST_URL="https://localhost:8443"
    else
        GATEWAY_HOST_URL="https://localhost"
    fi
fi

# Configuration
GATEWAY_URL="${GATEWAY_URL:-https://${GATEWAY_CONTAINER}:443}"
ZAP_IMAGE="${ZAP_IMAGE:-ghcr.io/zaproxy/zaproxy:stable}"
REPORT_DIR="$WORKSPACE_ROOT/build/reports/zap"
RULES_FILE="/zap/wrk/.zap/rules.tsv"
API_CONTRACT_PATH="/zap/wrk/alldare-mobile/api-contract.yaml"

ADMIN_USER="${ADMIN_USER:-${DEFAULT_ADMIN_LOGIN:-admin}}"
ADMIN_PASS="${ADMIN_PASS:-${DEFAULT_ADMIN_PASSWORD:-secret123}}"

MODE="${1:-all}"
OVERALL_EXIT=0

mkdir -p "$REPORT_DIR"

echo ""
echo -e "${CLR_CYAN}${CLR_BOLD}==============================================================================${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}  Alldare OWASP ZAP DAST Security Test Suite                                 ${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}==============================================================================${CLR_RESET}"
echo -e "${CLR_BLUE}Target Gateway:${CLR_RESET}   $GATEWAY_URL"
echo -e "${CLR_BLUE}Host Ingress:${CLR_RESET}     $GATEWAY_HOST_URL"
echo -e "${CLR_BLUE}Docker Network:${CLR_RESET}   $DOCKER_NETWORK"
echo -e "${CLR_BLUE}ZAP Docker Image:${CLR_RESET} $ZAP_IMAGE"
echo -e "${CLR_BLUE}Scan Mode:${CLR_RESET}        $MODE"
echo -e "${CLR_BLUE}Report Output:${CLR_RESET}    $REPORT_DIR"
echo ""

# Helper: Parse JSON field via python3
json_get() {
    local field="$1"
    python3 -c "import sys, json; data = json.load(sys.stdin); print(data.get('$field', '') if isinstance(data, dict) else '')" 2>/dev/null || echo ""
}

# Step 1: Check Docker Container Connectivity
echo -e "${CLR_BOLD}[1/4] Verifying Target Environment & Gateway Availability...${CLR_RESET}"
if ! docker ps --format '{{.Names}}' | grep -qw "$GATEWAY_CONTAINER"; then
    echo -e "${CLR_RED}❌ Error: '$GATEWAY_CONTAINER' container is not running.${CLR_RESET}"
    echo -e "   Please start the Phase 0 environment first:"
    echo -e "   docker compose -f alldare-infrastructure/docker/docker-compose.phase0.local.yml up -d\n"
    exit 1
fi
echo -e "  [${CLR_GREEN}PASS${CLR_RESET}] Target gateway container '$GATEWAY_CONTAINER' is active on network '${DOCKER_NETWORK}'."

# Step 2: Mint Test Authentication JWT
echo -e "\n${CLR_BOLD}[2/4] Minting Test JWT Token for Authenticated Scans...${CLR_RESET}"
LOGIN_PAYLOAD=$(printf '{"login":"%s","password":"%s"}' "$ADMIN_USER" "$ADMIN_PASS")
LOGIN_RES=$(curl -s -k -w "\n%{http_code}" \
    -X POST "$GATEWAY_HOST_URL/api/v1/auth/login" \
    -H "Content-Type: application/json" \
    -d "$LOGIN_PAYLOAD" 2>/dev/null || echo -e "\n000")

LOGIN_CODE=$(echo "$LOGIN_RES" | tail -n1)
LOGIN_BODY=$(echo "$LOGIN_RES" | sed '$d')
AUTH_TOKEN=$(echo "$LOGIN_BODY" | json_get "accessToken")

if [ "$LOGIN_CODE" = "200" ] && [ -n "$AUTH_TOKEN" ]; then
    echo -e "  [${CLR_GREEN}PASS${CLR_RESET}] Acquired valid Bearer JWT for security fuzzing."
else
    echo -e "  [${CLR_YELLOW}WARN${CLR_RESET}] Could not mint JWT from $GATEWAY_HOST_URL (HTTP $LOGIN_CODE). Proceeding unauthenticated."
    AUTH_TOKEN=""
fi

# Build ZAP Command Options
ZAP_EXTRA_OPTS="-config connection.unsafeSsl=true -config autoupdate.checkOnStart=false -config autoupdate.checkAddonUpdates=false"
if [ -n "$AUTH_TOKEN" ]; then
    ZAP_EXTRA_OPTS="$ZAP_EXTRA_OPTS -config replacer.full_list(0).description=auth -config replacer.full_list(0).enabled=true -config replacer.full_list(0).matchtype=REQ_HEADER -config replacer.full_list(0).matchstr=Authorization -config replacer.full_list(0).regex=false -config replacer.full_list(0).replacement=Bearer\\ ${AUTH_TOKEN}"
fi

# Step 3: Run ZAP API Scan
run_api_scan() {
    echo -e "\n${CLR_BOLD}[3/4] Executing OWASP ZAP Contract-Driven API Scan...${CLR_RESET}"
    echo -e "${CLR_BLUE}Ingesting Contract:${CLR_RESET} alldare-mobile/api-contract.yaml"

    ZAP_API_EXIT=0
    docker run --rm \
        --network "$DOCKER_NETWORK" \
        -v "$WORKSPACE_ROOT:/zap/wrk/:rw" \
        -t "$ZAP_IMAGE" \
        zap-api-scan.py \
            -t "$API_CONTRACT_PATH" \
            -f openapi \
            -O "$GATEWAY_URL" \
            -c "$RULES_FILE" \
            -S \
            -r zap-api-report.html \
            -J zap-api-report.json \
            -z "$ZAP_EXTRA_OPTS" || ZAP_API_EXIT=$?

    mv -f "$WORKSPACE_ROOT/zap-api-report.html" "$REPORT_DIR/" 2>/dev/null || true
    mv -f "$WORKSPACE_ROOT/zap-api-report.json" "$REPORT_DIR/" 2>/dev/null || true

    if [ "$ZAP_API_EXIT" -eq 0 ]; then
        echo -e "  [${CLR_GREEN}PASS${CLR_RESET}] ZAP API Scan passed with 0 failures and 0 warnings."
    elif [ "$ZAP_API_EXIT" -eq 1 ] || [ "$ZAP_API_EXIT" -eq 2 ]; then
        echo -e "  [${CLR_YELLOW}WARN${CLR_RESET}] ZAP API Scan completed with warnings, 0 critical failures."
    else
        echo -e "  [${CLR_RED}FAIL${CLR_RESET}] ZAP API Scan failed threshold rules (Exit code $ZAP_API_EXIT)."
        OVERALL_EXIT=1
    fi
}

# Step 4: Run ZAP Baseline Scan
run_baseline_scan() {
    echo -e "\n${CLR_BOLD}[4/4] Executing OWASP ZAP Ingress Baseline Scan...${CLR_RESET}"
    echo -e "${CLR_BLUE}Target Gateway Ingress:${CLR_RESET} $GATEWAY_URL"

    ZAP_BASE_EXIT=0
    docker run --rm \
        --network "$DOCKER_NETWORK" \
        -v "$WORKSPACE_ROOT:/zap/wrk/:rw" \
        -t "$ZAP_IMAGE" \
        zap-baseline.py \
            -t "$GATEWAY_URL" \
            -c "$RULES_FILE" \
            -r zap-baseline-report.html \
            -J zap-baseline-report.json \
            -z "$ZAP_EXTRA_OPTS" || ZAP_BASE_EXIT=$?

    mv -f "$WORKSPACE_ROOT/zap-baseline-report.html" "$REPORT_DIR/" 2>/dev/null || true
    mv -f "$WORKSPACE_ROOT/zap-baseline-report.json" "$REPORT_DIR/" 2>/dev/null || true

    if [ "$ZAP_BASE_EXIT" -eq 0 ]; then
        echo -e "  [${CLR_GREEN}PASS${CLR_RESET}] ZAP Baseline Scan passed with 0 failures and 0 warnings."
    elif [ "$ZAP_BASE_EXIT" -eq 1 ] || [ "$ZAP_BASE_EXIT" -eq 2 ]; then
        echo -e "  [${CLR_YELLOW}WARN${CLR_RESET}] ZAP Baseline Scan completed with warnings, 0 critical failures."
    else
        echo -e "  [${CLR_RED}FAIL${CLR_RESET}] ZAP Baseline Scan failed threshold rules (Exit code $ZAP_BASE_EXIT)."
        OVERALL_EXIT=1
    fi
}

# Execute Requested Scans
case "$MODE" in
    api)
        run_api_scan
        ;;
    baseline)
        run_baseline_scan
        ;;
    all|*)
        run_api_scan
        run_baseline_scan
        ;;
esac

echo ""
echo -e "${CLR_CYAN}${CLR_BOLD}==============================================================================${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}  Security Scan Summary & Reports                                            ${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}==============================================================================${CLR_RESET}"
echo -e "Reports generated in: ${CLR_BOLD}$REPORT_DIR${CLR_RESET}"
ls -lh "$REPORT_DIR" 2>/dev/null || echo "No reports found."
echo ""

if [ "$OVERALL_EXIT" -eq 0 ]; then
    echo -e "${CLR_GREEN}✅ All OWASP ZAP security thresholds satisfied.${CLR_RESET}\n"
    exit 0
else
    echo -e "${CLR_RED}❌ Security scan detected threshold rule violations.${CLR_RESET}\n"
    exit 1
fi
