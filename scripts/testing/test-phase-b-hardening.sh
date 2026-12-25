#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Phase B Security, Reliability & Throughput Hardening Audit
#
# Validates all 5 Phase B Architectural Remediations:
#   1. B1 — Weighted PgBouncer Transaction Pooling (:25061) & Direct Flyway (:25060):
#      - production.sh & staging.sh provision weighted transaction pools via doctl
#      - DatabaseSecurityAutoConfiguration enforces prepareThreshold=0 on :25061
#      - Infrastructure templates & Compose manifests wire SPRING_FLYWAY_URL & HikariCP 8-10
#   2. B2 — Internal gRPC Authentication & Tailscale WireGuard Cross-Droplet Mesh:
#      - GrpcInternalAuthClientInterceptor, GrpcInternalAuthServerInterceptor &
#        GrpcSecurityAutoConfiguration registered in harborline-common
#      - production.sh enrolls Droplet A (harborline-core-node) & Droplet B on Tailscale
#      - sync-cloudflare-ufw.sh permits tailscale0; gateway.conf allows 100.64.0.0/10
#   3. B3 — GlideStreamConsumer Adaptive Backoff, 30s XAUTOCLAIM & 5-Retry DLQ:
#      - Adaptive backoff (150ms -> 1000ms), 30s claim interval & XPENDING DLQ quarantine
#   4. B4 — Outbox SmartLifecycle Graceful Drain & Tier-0 State Reconciliation:
#      - ChronicleOutboxFlusher implements SmartLifecycle shutdown drain
#      - SubscriptionReconciliationWorker (financial) & AccountReconciliationWorker (auth)
#   5. B5 — Media Transcoder CPU & Memory Guardrails:
#      - FfmpegMediaProcessor enforces -threads 1 & nice -n 19; concurrency=1; 1024M limit
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
elif [[ -f "${SCRIPT_DIR}/../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/.." && pwd -P)"
else
  ROOT_DIR="$(git rev-parse --show-toplevel 2>/dev/null || (cd -- "${SCRIPT_DIR}/../.." && pwd -P))"
fi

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

echo -e "\n${CLR_CYAN}${CLR_BOLD}===================================================================${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}  Harborline Platform — Phase B Security, Reliability & Scale Audit   ${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}===================================================================${CLR_RESET}\n"

# ------------------------------------------------------------------------------
# 1. Parent Repository Cloud PgBouncer & WireGuard Automation
# ------------------------------------------------------------------------------
echo -e "${CLR_BOLD}1. Cloud PgBouncer & Tailscale WireGuard Orchestration (Parent Repo):${CLR_RESET}"

PROD_SH="${ROOT_DIR}/scripts/cloud/production.sh"
STAGING_SH="${ROOT_DIR}/scripts/cloud/staging.sh"
UFW_SH="${ROOT_DIR}/scripts/cloud/sync-cloudflare-ufw.sh"
MASTER_PLAN="${ROOT_DIR}/docs/infrastructure/master_infrastructure_plan.md"

assert_contains "$PROD_SH" 'doctl databases pool create.*--mode transaction' \
  "production.sh provisions weighted DO Managed PgBouncer transaction pools"
assert_contains "$PROD_SH" 'auth-pool:harborline_auth:3' \
  "production.sh allocates size=3 backend pool for hot DBs (18 max backends)"
assert_contains "$PROD_SH" 'harborline-core-node' \
  "production.sh enrolls Droplet A (harborline-core-node) on Tailscale WireGuard mesh"
assert_contains "$STAGING_SH" 'doctl databases pool create.*--mode transaction' \
  "staging.sh provisions staging PgBouncer transaction pools"
assert_contains "$UFW_SH" 'allow in on tailscale0' \
  "sync-cloudflare-ufw.sh permits inbound encrypted traffic on tailscale0"
assert_contains "$MASTER_PLAN" 'prepareThreshold=0' \
  "master_infrastructure_plan.md documents PgBouncer (:25061) & prepareThreshold=0"

# ------------------------------------------------------------------------------
# 2. Shared Java Foundations (harborline-common & harborline-common-stateful)
# ------------------------------------------------------------------------------
echo -e "\n${CLR_BOLD}2. Shared gRPC Auth, Stream Backoff/DLQ & Outbox Drain:${CLR_RESET}"

COMMON_DIR="${ROOT_DIR}/harborline-common"
if [[ ! -d "$COMMON_DIR" ]]; then
  echo -e "  [${CLR_YELLOW}INFO${CLR_RESET}] harborline-common not cloned in checkout; skipping."
else
  assert_contains "${COMMON_DIR}/src/main/resources/META-INF/spring/org.springframework.boot.autoconfigure.AutoConfiguration.imports" \
    'GrpcSecurityAutoConfiguration' \
    "harborline-common auto-configures GrpcSecurityAutoConfiguration globally"
  assert_contains "${COMMON_DIR}/src/main/java/online/harborline/common/grpc/interceptor/GrpcInternalAuthServerInterceptor.java" \
    'MessageDigest\.isEqual' \
    "GrpcInternalAuthServerInterceptor uses constant-time MessageDigest.isEqual"
fi

STATEFUL_DIR="${ROOT_DIR}/harborline-common-stateful"
if [[ ! -d "$STATEFUL_DIR" ]]; then
  echo -e "  [${CLR_YELLOW}INFO${CLR_RESET}] harborline-common-stateful not cloned in checkout; skipping."
else
  assert_contains "${STATEFUL_DIR}/src/main/java/online/harborline/common/stateful/config/DatabaseSecurityAutoConfiguration.java" \
    'preparethreshold=0' \
    "DatabaseSecurityAutoConfiguration enforces prepareThreshold=0 on :25061"
  assert_contains "${STATEFUL_DIR}/src/main/java/online/harborline/common/stateful/messaging/consumer/GlideStreamConsumer.java" \
    'DEFAULT_MAX_BACKOFF_MS = 1000L' \
    "GlideStreamConsumer implements adaptive backoff up to 1000ms"
  assert_contains "${STATEFUL_DIR}/src/main/java/online/harborline/common/stateful/messaging/consumer/GlideStreamConsumer.java" \
    'DEFAULT_CLAIM_INTERVAL_MS = 30_000L' \
    "GlideStreamConsumer throttles XAUTOCLAIM to 30s intervals"
  assert_contains "${STATEFUL_DIR}/src/main/java/online/harborline/common/stateful/messaging/consumer/GlideStreamConsumer.java" \
    'xpending\(' \
    "GlideStreamConsumer checks XPENDING delivery count for 5-retry DLQ quarantine"
  assert_contains "${STATEFUL_DIR}/src/main/java/online/harborline/common/stateful/messaging/outbox/ChronicleOutboxFlusher.java" \
    'implements SmartLifecycle' \
    "ChronicleOutboxFlusher implements SmartLifecycle graceful shutdown drain"
fi

# ------------------------------------------------------------------------------
# 3. Microservice Tier-0 Reconciliation & FFmpeg Guardrails
# ------------------------------------------------------------------------------
echo -e "\n${CLR_BOLD}3. Tier-0 Reconciliation & Media Worker Guardrails:${CLR_RESET}"

if [[ -d "${ROOT_DIR}/harborline-financial" ]]; then
  assert_contains "${ROOT_DIR}/harborline-financial/src/main/java/online/harborline/financial/service/SubscriptionReconciliationWorker.java" \
    'findByUpdatedAtAfter' \
    "harborline-financial runs rolling-window SubscriptionReconciliationWorker"
fi

if [[ -d "${ROOT_DIR}/harborline-auth" ]]; then
  assert_contains "${ROOT_DIR}/harborline-auth/src/main/java/online/harborline/auth/service/AccountReconciliationWorker.java" \
    'findByCreatedAtAfter' \
    "harborline-auth runs rolling-window AccountReconciliationWorker"
fi

if [[ -d "${ROOT_DIR}/harborline-media" ]]; then
  assert_contains "${ROOT_DIR}/harborline-media/src/main/java/online/harborline/media/worker/service/FfmpegMediaProcessor.java" \
    'DEFAULT_FFMPEG_THREADS = 1' \
    "FfmpegMediaProcessor enforces single-thread (-threads 1) default"
  assert_contains "${ROOT_DIR}/harborline-media/src/main/java/online/harborline/media/worker/service/FfmpegMediaProcessor.java" \
    '/usr/bin/nice' \
    "FfmpegMediaProcessor applies low OS CPU scheduling priority (nice -n 19)"
  assert_contains "${ROOT_DIR}/harborline-media/src/main/java/online/harborline/media/worker/service/BoundedMediaWorkerService.java" \
    'harborline\.media\.worker\.concurrency:1' \
    "BoundedMediaWorkerService defaults worker concurrency to 1"
fi

# ------------------------------------------------------------------------------
# 4. Gateway & Infrastructure Manifest Verification
# ------------------------------------------------------------------------------
echo -e "\n${CLR_BOLD}4. Gateway & Infrastructure Manifest Verification:${CLR_RESET}"

if [[ -d "${ROOT_DIR}/harborline-gateway" ]]; then
  assert_contains "${ROOT_DIR}/harborline-gateway/conf.d/gateway.conf" 'allow 100\.64\.0\.0/10;' \
    "harborline-gateway permits Tailscale CGNAT (100.64.0.0/10) on :9100 metrics proxy"
fi

INFRA_DIR="${ROOT_DIR}/harborline-infrastructure"
if [[ ! -d "$INFRA_DIR" ]]; then
  echo -e "  [${CLR_YELLOW}INFO${CLR_RESET}] harborline-infrastructure not cloned in checkout; skipping."
else
  assert_contains "${INFRA_DIR}/droplet-a-core/.env.production.template" ':25061/.*prepareThreshold=0' \
    "droplet-a-core/.env.production.template targets PgBouncer :25061 with prepareThreshold=0"
  assert_contains "${INFRA_DIR}/droplet-a-core/.env.production.template" 'AUTH_FLYWAY_URL=.*:25060/' \
    "droplet-a-core/.env.production.template pins *_FLYWAY_URL to direct Postgres :25060"

  for cf_rel in "droplet-a-core/docker-compose.prod.yml" "droplet-a-core/docker-compose.staging.yml"; do
    cf="${INFRA_DIR}/${cf_rel}"
    assert_contains "$cf" 'SPRING_FLYWAY_URL: \$\{POSTS_FLYWAY_URL:-\$\{POSTS_DB_URL\}\}' \
      "${cf_rel}: wires SPRING_FLYWAY_URL fallback across stateful services"
    assert_contains "$cf" 'SPRING_DATASOURCE_HIKARI_MAXIMUM_POOL_SIZE: 10' \
      "${cf_rel}: scales hot microservice HikariCP pool size to 10"
    assert_contains "$cf" 'DROPLET_A_TAILSCALE_IP' \
      "${cf_rel}: binds cross-droplet ports to DROPLET_A_TAILSCALE_IP with VPC fallback"
    assert_contains "$cf" 'memory: 1024M' \
      "${cf_rel}: raises media-worker container memory ceiling to 1024M"
  done

  assert_contains "${INFRA_DIR}/droplet-b-admin/docker-compose.prod.yml" 'SPRING_FLYWAY_URL=\$\{ADMIN_FLYWAY_URL:-\$\{ADMIN_DB_URL\}\}' \
    "droplet-b-admin/docker-compose.prod.yml wires SPRING_FLYWAY_URL on harborline-admin"
  assert_contains "${INFRA_DIR}/droplet-a-core/gateway.conf" 'allow 100\.64\.0\.0/10;' \
    "droplet-a-core/gateway.conf synced with Tailscale CGNAT allowlist"
fi

echo -e "\n${CLR_CYAN}-------------------------------------------------------------------${CLR_RESET}"
echo -e "Total Checks: ${CLR_BOLD}${TOTAL_TESTS}${CLR_RESET} | Passed: ${CLR_GREEN}${PASSED_TESTS}${CLR_RESET} | Failed: ${CLR_RED}${FAILED_TESTS}${CLR_RESET}"
echo -e "${CLR_CYAN}-------------------------------------------------------------------${CLR_RESET}\n"

if [[ $FAILED_TESTS -eq 0 ]]; then
  echo -e "${CLR_GREEN}${CLR_BOLD}✅ SUCCESS: All Phase B security, reliability & throughput checks passed!${CLR_RESET}\n"
  exit 0
else
  echo -e "${CLR_RED}${CLR_BOLD}❌ FAILURE: $FAILED_TESTS Phase B check(s) failed.${CLR_RESET}\n"
  exit 1
fi
