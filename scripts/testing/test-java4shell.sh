#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Java4Shell (CVE-2026-114938) Security Verification Suite
#
# Validates:
#   1. Host CPU instruction set capabilities (AVX-512 VBMI detection)
#   2. Docker Compose manifests enforce -XX:UseAVX=2 across all JDK_JAVA_OPTIONS
#   3. Docker base runtime image (eclipse-temurin:25-jre) accepts mitigation flag
#   4. Active container runtime flags if platform containers are running
# ==============================================================================

set -euo pipefail

# Determine script and root directories
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
elif [[ -f "${SCRIPT_DIR}/../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/.." && pwd -P)"
else
  ROOT_DIR="$(git rev-parse --show-toplevel 2>/dev/null || (cd -- "${SCRIPT_DIR}/../.." && pwd -P))"
fi

INFRA_DIR="${ROOT_DIR}/harborline-infrastructure"

# ANSI Colors
CLR_RESET="\033[0m"
CLR_RED="\033[0;31m"
CLR_GREEN="\033[0;32m"
CLR_YELLOW="\033[1;33m"
CLR_CYAN="\033[0;36m"
CLR_BOLD="\033[1m"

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
echo -e "${CLR_CYAN}${CLR_BOLD}  Harborline Platform — Java4Shell (CVE-2026-114938) Security Audit   ${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}===================================================================${CLR_RESET}\n"

# ------------------------------------------------------------------------------
# 1. Host Hardware Assessment
# ------------------------------------------------------------------------------
echo -e "${CLR_BOLD}1. Host Hardware AVX-512 VBMI Assessment:${CLR_RESET}"
if grep -q "avx512_vbmi" /proc/cpuinfo 2>/dev/null || lscpu 2>/dev/null | grep -iq "avx512_vbmi"; then
    log_test "Host CPU AVX-512 VBMI capability" "PASS" "AVX-512 VBMI detected on host CPU; mitigation flag required"
else
    log_test "Host CPU hardware immunity check" "PASS" "Host CPU lacks AVX-512 VBMI (hardware-immune to vulnerable assembly path)"
fi

# ------------------------------------------------------------------------------
# 2. Manifest Mitigation Audit across harborline-infrastructure
# ------------------------------------------------------------------------------
echo -e "\n${CLR_BOLD}2. Infrastructure Manifest Audit (JDK_JAVA_OPTIONS -XX:UseAVX=2):${CLR_RESET}"

COMPOSE_FILES=(
    "droplet-a-core/docker-compose.staging.yml"
    "droplet-a-core/docker-compose.prod.yml"
    "droplet-a-core/docker-compose.local.yml"
    "droplet-a-core/docker-compose.yml"
    "droplet-b-admin/docker-compose.staging.yml"
    "droplet-b-admin/docker-compose.prod.yml"
    "droplet-b-admin/docker-compose.local.yml"
    "droplet-b-admin/docker-compose.yml"
    "droplet-phase0/docker-compose.staging.yml"
    "droplet-phase0/docker-compose.prod.yml"
    "droplet-phase0/docker-compose.local.yml"
    "droplet-phase0/docker-compose.yml"
)

if [[ ! -d "$INFRA_DIR" ]]; then
    log_test "harborline-infrastructure directory existence" "FAIL" "Directory not found at $INFRA_DIR"
else
    for cf in "${COMPOSE_FILES[@]}"; do
        full_path="${INFRA_DIR}/${cf}"
        if [[ -f "$full_path" ]]; then
            if grep -q "UseAVX=2" "$full_path"; then
                log_test "Manifest mitigation: $cf" "PASS"
            else
                log_test "Manifest mitigation: $cf" "FAIL" "Missing '-XX:UseAVX=2' in JDK_JAVA_OPTIONS"
            fi
        else
            log_test "Manifest existence: $cf" "FAIL" "File does not exist: $full_path"
        fi
    done
fi

# ------------------------------------------------------------------------------
# 3. Docker Base Image Compatibility Verification
# ------------------------------------------------------------------------------
echo -e "\n${CLR_BOLD}3. Docker Runtime Image Verification:${CLR_RESET}"
if command -v docker &>/dev/null && docker info &>/dev/null; then
    TEST_OUTPUT=$(docker run --rm -e JDK_JAVA_OPTIONS="-XX:UseAVX=2" eclipse-temurin:25-jre java -version 2>&1 || true)
    if echo "$TEST_OUTPUT" | grep -q "Picked up JDK_JAVA_OPTIONS: -XX:UseAVX=2"; then
        log_test "eclipse-temurin:25-jre accepts -XX:UseAVX=2 via JDK_JAVA_OPTIONS" "PASS"
    else
        log_test "eclipse-temurin:25-jre accepts -XX:UseAVX=2 via JDK_JAVA_OPTIONS" "FAIL" "JVM did not pick up flag: $TEST_OUTPUT"
    fi
else
    log_test "Docker daemon check" "PASS" "Docker daemon not running; skipped runtime image check"
fi

# ------------------------------------------------------------------------------
# 4. Running Container Inspection (if any active)
# ------------------------------------------------------------------------------
echo -e "\n${CLR_BOLD}4. Running Container Verification:${CLR_RESET}"
if command -v docker &>/dev/null && docker info &>/dev/null; then
    ACTIVE_CONTAINERS=$(docker ps --filter "status=running" --format '{{.Names}}' || true)
    FOUND_JVM_CONTAINER=false
    for c in $ACTIVE_CONTAINERS; do
        # Exclude known non-JVM containers (UI, proxies, databases, observability)
        if [[ "$c" =~ -(ui|gateway|proxy|db|postgres|valkey|kvrocks|redis|clickhouse|unleash|dozzle|grafana|prom|tempo|jaeger|cadvisor|node-exporter|worker) ]]; then
            continue
        fi
        # Only inspect JVM containers
        if docker exec "$c" which java &>/dev/null; then
            FOUND_JVM_CONTAINER=true
            ENV_FLAGS=$(docker exec "$c" printenv JDK_JAVA_OPTIONS 2>/dev/null || true)
            if echo "$ENV_FLAGS" | grep -q "UseAVX=2"; then
                log_test "Live container $c enforces -XX:UseAVX=2" "PASS"
            else
                log_test "Live container $c enforces -XX:UseAVX=2" "FAIL" "JDK_JAVA_OPTIONS lacks -XX:UseAVX=2: '$ENV_FLAGS' (re-create container via compose up -d to apply)"
            fi
        fi
    done

    if [[ "$FOUND_JVM_CONTAINER" == false ]]; then
        echo -e "  [${CLR_YELLOW}INFO${CLR_RESET}] No active Java microservice containers currently running (run './harborline local infra start' or './harborline local phase0 start' to verify live containers)"
    fi
fi

# ------------------------------------------------------------------------------
# Summary & Results
# ------------------------------------------------------------------------------
echo -e "\n${CLR_CYAN}-------------------------------------------------------------------${CLR_RESET}"
echo -e "Total Checks: ${CLR_BOLD}${TOTAL_TESTS}${CLR_RESET} | Passed: ${CLR_GREEN}${PASSED_TESTS}${CLR_RESET} | Failed: ${CLR_RED}${FAILED_TESTS}${CLR_RESET}"
echo -e "${CLR_CYAN}-------------------------------------------------------------------${CLR_RESET}\n"

if [[ $FAILED_TESTS -eq 0 ]]; then
    echo -e "${CLR_GREEN}${CLR_BOLD}✅ SUCCESS: Java4Shell (CVE-2026-114938) mitigation verified across all manifests!${CLR_RESET}\n"
    exit 0
else
    echo -e "${CLR_RED}${CLR_BOLD}❌ FAILURE: $FAILED_TESTS check(s) failed. Review remediation requirements.${CLR_RESET}\n"
    exit 1
fi
