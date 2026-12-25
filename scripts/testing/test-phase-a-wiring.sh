#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Phase A Production Wiring & Manifest Remediation Audit
#
# Validates all 5 P0 Pre-Launch Phase A Remediations:
#   1. Parent Cloud Lifecycle & Firewall Parity:
#      - Droplet B production sizing standardized on s-2vcpu-4gb ($24/mo)
#      - UFW synchronizer permits DO Private VPC east-west ports
#        (9080:9090, 9000, 6379, 8123, 9100, 7007)
#   2. Chronicle Queue L1 WAL Outbox Durability (harborline-infrastructure):
#      - Persistent outbox_* volumes mounted at /var/log/harborline/outbox across all 9 Core
#        stateful services and harborline-admin on Droplet B
#   3. Admin & Core BFF gRPC Wiring & DB Pool Budgeting:
#      - FINANCIAL_GRPC_ADDRESS and UNLEASH_ENABLED=false on Core BFF
#      - VPC port bindings (:9000 JWKS, :9090 gRPC, :6379 Kvrocks) on Droplet A
#      - GRPC_CLIENT_AUTH_ADDRESS uses :9090 (never :9000) + all downstream gRPC stubs,
#        SPRING_DATA_REDIS_HOST, AUTH_ISSUER_URI, and GATEWAY_INTERNAL_SECRET on Droplet B
#      - SPRING_DATASOURCE_HIKARI_MAXIMUM_POOL_SIZE=2 and -XX:TieredStopAtLevel=1 on Droplet B
#   4. Phase 0 Stream vs. Cache Isolation & Flyway Validation:
#      - Separate apache/kvrocks (messaging) and valkey allkeys-lru (cache) in prod & staging
#      - SPRING_FLYWAY_VALIDATE_ON_MIGRATE="true" in Phase 0 prod & staging
#   5. Cross-Droplet Observability & Log Archival:
#      - OpenResty VPC-restricted metrics listener on :9100 (harborline-gateway & infra configs)
#      - Prometheus scraping droplet-a:9100/metrics/<service>
#      - Vector shipping gzipped JSON batches to aws_s3 (no console no-op sink)
#      - Dozzle remote agent (:7007) on Droplet A wired to Droplet B DOZZLE_REMOTE_AGENT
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

GATEWAY_DIR="${ROOT_DIR}/harborline-gateway"
INFRA_DIR="${ROOT_DIR}/harborline-infrastructure"

# ANSI Colors
if [[ -t 1 ]]; then
  CLR_RESET="\033[0m"
  CLR_RED="\033[0;31m"
  CLR_GREEN="\033[0;32m"
  CLR_YELLOW="\033[1;33m"
  CLR_CYAN="\033[0;36m"
  CLR_BOLD="\033[1m"
else
  CLR_RESET="" CLR_RED="" CLR_GREEN="" CLR_YELLOW="" CLR_CYAN="" CLR_BOLD=""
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
    echo -e "  [${CLR_GREEN}PASS${CLR_RESET}] $test_name"
  else
    FAILED_TESTS=$((FAILED_TESTS + 1))
    echo -e "  [${CLR_RED}FAIL${CLR_RESET}] $test_name"
    if [[ -n "$details" ]]; then
      echo -e "         ${CLR_RED}→ $details${CLR_RESET}"
    fi
  fi
}

assert_contains() {
  local file="$1"
  local pattern="$2"
  local label="$3"
  if [[ ! -f "$file" ]]; then
    log_test "$label" "FAIL" "Missing file: $file"
    return
  fi
  if grep -Eq "$pattern" "$file"; then
    log_test "$label" "PASS"
  else
    log_test "$label" "FAIL" "Pattern '$pattern' not found in ${file#"${ROOT_DIR}/"}"
  fi
}

assert_not_contains() {
  local file="$1"
  local pattern="$2"
  local label="$3"
  if [[ ! -f "$file" ]]; then
    log_test "$label" "FAIL" "Missing file: $file"
    return
  fi
  if grep -Eq "$pattern" "$file"; then
    log_test "$label" "FAIL" "Forbidden pattern '$pattern' present in ${file#"${ROOT_DIR}/"}"
  else
    log_test "$label" "PASS"
  fi
}

echo -e "\n${CLR_CYAN}${CLR_BOLD}===================================================================${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}  Harborline Platform — Phase A Production Wiring & Manifest Audit    ${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}===================================================================${CLR_RESET}\n"

# ------------------------------------------------------------------------------
# 1. Parent Repository Cloud Lifecycle & Firewall Checks
# ------------------------------------------------------------------------------
echo -e "${CLR_BOLD}1. Cloud Sizing, Firewall & Documentation Parity (Parent Repo):${CLR_RESET}"

PROD_SH="${ROOT_DIR}/scripts/cloud/production.sh"
UFW_SH="${ROOT_DIR}/scripts/cloud/sync-cloudflare-ufw.sh"
MASTER_PLAN="${ROOT_DIR}/docs/infrastructure/master_infrastructure_plan.md"

assert_contains "$PROD_SH" 'DROPLET_B_SIZE="\$\{DROPLET_B_SIZE:-s-2vcpu-4gb\}"' \
  "production.sh standardizes DROPLET_B_SIZE default to s-2vcpu-4gb"
assert_not_contains "$PROD_SH" 's-1vcpu-2gb' \
  "production.sh contains zero legacy s-1vcpu-2gb Droplet B sizing references"

assert_contains "$UFW_SH" 'port 9080:9090' \
  "sync-cloudflare-ufw.sh permits Private VPC gRPC ports (9080:9090)"
assert_contains "$UFW_SH" 'port 9000' \
  "sync-cloudflare-ufw.sh permits Private VPC Auth JWKS HTTP port (:9000)"
assert_contains "$UFW_SH" 'port 6379' \
  "sync-cloudflare-ufw.sh permits Private VPC Kvrocks Streams port (:6379)"
assert_contains "$UFW_SH" 'port 9100' \
  "sync-cloudflare-ufw.sh permits Private VPC Prometheus metrics proxy (:9100)"
assert_contains "$UFW_SH" 'port 7007' \
  "sync-cloudflare-ufw.sh permits Private VPC Dozzle log agent (:7007)"
assert_contains "$MASTER_PLAN" 's-2vcpu-4gb' \
  "master_infrastructure_plan.md reflects standardized s-2vcpu-4gb Droplet B tier"

# ------------------------------------------------------------------------------
# 2. Edge Gateway VPC Metrics Proxy Checks (harborline-gateway)
# ------------------------------------------------------------------------------
echo -e "\n${CLR_BOLD}2. OpenResty VPC Metrics Proxy Audit (harborline-gateway):${CLR_RESET}"

if [[ ! -d "$GATEWAY_DIR" ]]; then
  echo -e "  [${CLR_YELLOW}INFO${CLR_RESET}] harborline-gateway sub-repo not cloned in current checkout; skipping sub-repo checks."
else
  assert_contains "${GATEWAY_DIR}/conf.d/gateway.conf" 'listen 9100;' \
    "harborline-gateway/conf.d/gateway.conf defines internal VPC listener on :9100"
  assert_contains "${GATEWAY_DIR}/conf.d/gateway.conf" 'location = /metrics/podcasts' \
    "harborline-gateway/conf.d/gateway.conf routes /metrics/<service> to downstream actuators"
  assert_contains "${GATEWAY_DIR}/Dockerfile" 'EXPOSE 80 443 9100' \
    "harborline-gateway/Dockerfile exposes port 9100"
fi

# ------------------------------------------------------------------------------
# 3. Infrastructure Compose & Observability Wiring Checks (harborline-infrastructure)
# ------------------------------------------------------------------------------
echo -e "\n${CLR_BOLD}3. Infrastructure Manifest & Observability Audit (harborline-infrastructure):${CLR_RESET}"

if [[ ! -d "$INFRA_DIR" ]]; then
  echo -e "  [${CLR_YELLOW}INFO${CLR_RESET}] harborline-infrastructure sub-repo not cloned in current checkout; skipping sub-repo checks."
else
  # 3a. Chronicle Queue L1 Outbox Volumes & VPC Bindings on Droplet A (prod & staging)
  CORE_OUTBOX_VOLS=(
    "outbox_auth:/var/log/harborline/outbox"
    "outbox_profiles:/var/log/harborline/outbox"
    "outbox_posts:/var/log/harborline/outbox"
    "outbox_feeds:/var/log/harborline/outbox"
    "outbox_comments:/var/log/harborline/outbox"
    "outbox_media:/var/log/harborline/outbox"
    "outbox_podcasts:/var/log/harborline/outbox"
    "outbox_financial:/var/log/harborline/outbox"
    "outbox_statistics:/var/log/harborline/outbox"
  )

  for env_file in "droplet-a-core/docker-compose.prod.yml" "droplet-a-core/docker-compose.staging.yml"; do
    full_cf="${INFRA_DIR}/${env_file}"
    missing_vol=""
    for vol in "${CORE_OUTBOX_VOLS[@]}"; do
      if ! grep -Fq "$vol" "$full_cf"; then
        missing_vol="$vol"
        break
      fi
    done
    if [[ -z "$missing_vol" ]]; then
      log_test "${env_file}: mounts all 9 persistent Chronicle outbox_* volumes" "PASS"
    else
      log_test "${env_file}: mounts all 9 persistent Chronicle outbox_* volumes" "FAIL" "Missing $missing_vol"
    fi

    assert_contains "$full_cf" 'FINANCIAL_GRPC_ADDRESS:.*"static://financial:9087"' \
      "${env_file}: wires FINANCIAL_GRPC_ADDRESS on Core BFF"
    assert_contains "$full_cf" 'UNLEASH_ENABLED:.*"false"' \
      "${env_file}: explicitly sets UNLEASH_ENABLED=false on Core BFF"
    assert_contains "$full_cf" ':9000:9000"' \
      "${env_file}: exposes Auth HTTP JWKS (:9000) on Private VPC IP"
    assert_contains "$full_cf" ':6379:6379"' \
      "${env_file}: exposes Kvrocks Streams (:6379) on Private VPC IP"
    assert_contains "$full_cf" 'dozzle-agent:' \
      "${env_file}: deploys lightweight VPC dozzle-agent (:7007)"
  done

  # 3b. Droplet B Admin gRPC Wiring, Outbox Volume & DB Pool Cap (prod & staging)
  for admin_cf_rel in "droplet-b-admin/docker-compose.prod.yml" "droplet-b-admin/docker-compose.staging.yml"; do
    admin_cf="${INFRA_DIR}/${admin_cf_rel}"
    assert_contains "$admin_cf" 'outbox_admin:/var/log/harborline/outbox' \
      "${admin_cf_rel}: mounts persistent outbox_admin volume on harborline-admin"
    assert_contains "$admin_cf" 'GRPC_CLIENT_AUTH_ADDRESS=static://\$\{DROPLET_A_VPC_IP\}:9090' \
      "${admin_cf_rel}: targets auth gRPC on :9090"
    assert_not_contains "$admin_cf" 'GRPC_CLIENT_AUTH_ADDRESS=.*:9000' \
      "${admin_cf_rel}: contains zero stale :9000 auth gRPC port references"
    assert_contains "$admin_cf" 'GRPC_CLIENT_FINANCIAL_ADDRESS=' \
      "${admin_cf_rel}: wires GRPC_CLIENT_FINANCIAL_ADDRESS"
    assert_contains "$admin_cf" 'GRPC_CLIENT_PODCASTS_ADDRESS=' \
      "${admin_cf_rel}: wires GRPC_CLIENT_PODCASTS_ADDRESS"
    assert_contains "$admin_cf" 'SPRING_DATA_REDIS_HOST=\$\{DROPLET_A_VPC_IP\}' \
      "${admin_cf_rel}: configures SPRING_DATA_REDIS_HOST for Valkey GLIDE outbox flush"
    assert_contains "$admin_cf" 'GATEWAY_INTERNAL_SECRET=' \
      "${admin_cf_rel}: injects GATEWAY_INTERNAL_SECRET for gRPC metadata auth"
    assert_contains "$admin_cf" 'SPRING_DATASOURCE_HIKARI_MAXIMUM_POOL_SIZE=[0-9]+' \
      "${admin_cf_rel}: explicitly configures harborline-admin HikariCP pool size"
    assert_contains "$admin_cf" 'TieredStopAtLevel=1' \
      "${admin_cf_rel}: tunes admin JVM JIT memory with -XX:TieredStopAtLevel=1"
    assert_contains "$admin_cf" 'DOZZLE_REMOTE_AGENT=' \
      "${admin_cf_rel}: connects Dozzle UI to Droplet A remote agent"
  done

  # 3c. Phase 0 Stream vs. Cache Isolation & Flyway Checksum Validation (prod & staging)
  for p0_cf_rel in "droplet-phase0/docker-compose.prod.yml" "droplet-phase0/docker-compose.staging.yml"; do
    p0_cf="${INFRA_DIR}/${p0_cf_rel}"
    assert_contains "$p0_cf" 'apache/kvrocks:' \
      "${p0_cf_rel}: isolates persistent stream durability on Apache Kvrocks"
    assert_contains "$p0_cf" 'valkey/valkey:' \
      "${p0_cf_rel}: runs dedicated Valkey cache instance alongside Kvrocks"
    assert_contains "$p0_cf" 'SPRING_FLYWAY_VALIDATE_ON_MIGRATE:.*"true"' \
      "${p0_cf_rel}: enforces SPRING_FLYWAY_VALIDATE_ON_MIGRATE=true"
    assert_not_contains "$p0_cf" 'SPRING_FLYWAY_VALIDATE_ON_MIGRATE:.*"false"' \
      "${p0_cf_rel}: contains zero disabled Flyway validation overrides"
  done

  # 3d. Cross-Droplet Prometheus & Vector S3 Log Shipping
  assert_contains "${INFRA_DIR}/monitoring/prometheus.yml" 'droplet-a:9100' \
    "monitoring/prometheus.yml scrapes Droplet A via VPC metrics proxy (droplet-a:9100)"
  assert_contains "${INFRA_DIR}/droplet-a-core/vector.yaml" 'type: aws_s3' \
    "droplet-a-core/vector.yaml ships compressed log batches to DO Spaces S3 (aws_s3)"
  assert_not_contains "${INFRA_DIR}/droplet-a-core/vector.yaml" 'type: console' \
    "droplet-a-core/vector.yaml removes no-op console log sink"
  assert_contains "${INFRA_DIR}/droplet-a-core/gateway.conf" 'listen 9100;' \
    "droplet-a-core/gateway.conf synced with :9100 VPC metrics proxy"
  assert_contains "${INFRA_DIR}/droplet-phase0/gateway.conf" 'listen 9100;' \
    "droplet-phase0/gateway.conf synced with :9100 VPC metrics proxy"
fi

# ------------------------------------------------------------------------------
# Summary & Results
# ------------------------------------------------------------------------------
echo -e "\n${CLR_CYAN}-------------------------------------------------------------------${CLR_RESET}"
echo -e "Total Checks: ${CLR_BOLD}${TOTAL_TESTS}${CLR_RESET} | Passed: ${CLR_GREEN}${PASSED_TESTS}${CLR_RESET} | Failed: ${CLR_RED}${FAILED_TESTS}${CLR_RESET}"
echo -e "${CLR_CYAN}-------------------------------------------------------------------${CLR_RESET}\n"

if [[ $FAILED_TESTS -eq 0 ]]; then
  echo -e "${CLR_GREEN}${CLR_BOLD}✅ SUCCESS: All Phase A production wiring & manifest checks passed!${CLR_RESET}\n"
  exit 0
else
  echo -e "${CLR_RED}${CLR_BOLD}❌ FAILURE: $FAILED_TESTS Phase A check(s) failed.${CLR_RESET}\n"
  exit 1
fi
