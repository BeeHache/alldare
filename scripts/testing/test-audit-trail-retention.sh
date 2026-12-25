#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Audit Trail Storage & 90-Day Retention Verification
# ==============================================================================
# Verifies:
#   1. Loki configuration has compactor enabled with retention_enabled: true.
#   2. Loki limits_config enforces retention_period: 2160h (90 days).
#   3. Vector configuration tags logs with audit_retention: "90d" and forwards labels.
#   4. Host logrotate policy enforces daily rotation with rotate 90.
#   5. Master audit trail strategy documentation exists and covers security events.
#   6. YAML syntax validation for loki-config.yaml and vector.yaml.
# ==============================================================================

set -euo pipefail

# ANSI Color Codes
GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'
BOLD='\033[1m'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
else
  ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
fi
INFRA_DIR="${ROOT_DIR}/harborline-infrastructure"
LOKI_CONF="${INFRA_DIR}/local-infrastructure/configs/loki-config.yaml"
VECTOR_CONF="${INFRA_DIR}/local-infrastructure/configs/vector.yaml"
LOGROTATE_CONF="${INFRA_DIR}/monitoring/logrotate/harborline-audit.conf"
STRATEGY_DOC="${INFRA_DIR}/monitoring/audit_trail_strategy.md"

log_info() {
    echo -e "${CYAN}[INFO]${NC} $1"
}

log_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

fail() {
    log_error "$1"
    exit 1
}

echo -e "${BOLD}====================================================================${NC}"
echo -e "${BOLD}     Harborline Platform: Audit Trail Storage & Retention Suite        ${NC}"
echo -e "${BOLD}====================================================================${NC}"

# ------------------------------------------------------------------------------
# STEP 1: YAML Syntax Validation
# ------------------------------------------------------------------------------
log_info "Step 1: Validating syntax of Loki and Vector configuration files..."

python3 -c "
import sys, yaml
for f in ['$LOKI_CONF', '$VECTOR_CONF']:
    with open(f, 'r') as fp:
        try:
            yaml.safe_load(fp)
        except Exception as e:
            print(f'YAML error in {f}: {e}', file=sys.stderr)
            sys.exit(1)
" || fail "YAML syntax validation failed."

log_success "Loki and Vector YAML syntax verified."

# ------------------------------------------------------------------------------
# STEP 2: Loki Compactor Retention Configuration Check
# ------------------------------------------------------------------------------
log_info "Step 2: Verifying Loki compactor configuration (retention_enabled)..."

if grep -q "retention_enabled:\s*true" "${LOKI_CONF}"; then
    log_success "Loki compactor retention is enabled (retention_enabled: true)."
else
    fail "Loki compactor retention_enabled: true not found in ${LOKI_CONF}."
fi

if grep -q "delete_request_store:\s*filesystem" "${LOKI_CONF}"; then
    log_success "Loki compactor delete_request_store is configured."
else
    fail "Loki compactor delete_request_store not found in ${LOKI_CONF}."
fi

# ------------------------------------------------------------------------------
# STEP 3: Loki 90-Day (2160h) Retention Period Check
# ------------------------------------------------------------------------------
log_info "Step 3: Verifying Loki 90-day retention period (retention_period: 2160h)..."

RETENTION_VALUE=$(python3 -c "
import yaml
with open('$LOKI_CONF') as f:
    cfg = yaml.safe_load(f)
    print(cfg.get('limits_config', {}).get('retention_period', ''))
")

if [ "${RETENTION_VALUE}" = "2160h" ]; then
    log_success "Loki limits_config retention_period matches 2160h (90 days)."
else
    fail "Expected Loki retention_period 2160h, got: '${RETENTION_VALUE}'"
fi

# ------------------------------------------------------------------------------
# STEP 4: Vector Log Tagging & Loki Sink Label Forwarding
# ------------------------------------------------------------------------------
log_info "Step 4: Verifying Vector log pipeline tags and labels for audit retention..."

if grep -q '\.audit_retention\s*=\s*"90d"' "${VECTOR_CONF}"; then
    log_success "Vector remap transform sets .audit_retention = \"90d\"."
else
    fail "Vector remap transform is missing .audit_retention = \"90d\"."
fi

if grep -q 'audit_retention:\s*"{{ audit_retention }}"' "${VECTOR_CONF}"; then
    log_success "Vector Loki sink forwards audit_retention label."
else
    fail "Vector Loki sink is missing audit_retention label forwarding."
fi

# ------------------------------------------------------------------------------
# STEP 5: Docker Host Logrotate Policy Check
# ------------------------------------------------------------------------------
log_info "Step 5: Verifying Docker host logrotate policy (daily, rotate 90)..."

if [ -f "${LOGROTATE_CONF}" ]; then
    if grep -q "rotate 90" "${LOGROTATE_CONF}" && grep -q "daily" "${LOGROTATE_CONF}"; then
        log_success "Host logrotate policy verified: daily rotation with 90 archives retained."
    else
        fail "Host logrotate policy does not enforce daily rotation with 90 archives."
    fi
else
    fail "Logrotate policy file not found at ${LOGROTATE_CONF}."
fi

# ------------------------------------------------------------------------------
# STEP 6: Master Audit Trail Strategy Documentation Check
# ------------------------------------------------------------------------------
log_info "Step 6: Verifying audit trail strategy documentation..."

if [ -f "${STRATEGY_DOC}" ]; then
    if grep -q "90 days" "${STRATEGY_DOC}" && grep -q "harborline-gateway" "${STRATEGY_DOC}" && grep -q "harborline-auth" "${STRATEGY_DOC}"; then
        log_success "Master audit trail strategy documentation verified with complete taxonomy."
    else
        fail "Audit trail strategy document is missing required event categories."
    fi
else
    fail "Audit trail strategy document not found at ${STRATEGY_DOC}."
fi

echo -e "${BOLD}====================================================================${NC}"
echo -e "${GREEN}${BOLD} SUCCESS: All Audit Trail Storage & Retention checks passed!        ${NC}"
echo -e "${BOLD}====================================================================${NC}"
