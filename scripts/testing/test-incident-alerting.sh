#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Automated Incident Alerting & Telephony Verification
# Tests Prometheus Alerting Rules, Alertmanager Topology, and alert-twilio SMS Relay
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
MONITORING_DIR="${INFRA_DIR}/monitoring"
LOCAL_COMPOSE="${INFRA_DIR}/local-infrastructure/docker-compose.yml"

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
echo -e "${BOLD}       Harborline Platform: Incident Alerting Verification Suite       ${NC}"
echo -e "${BOLD}====================================================================${NC}"

# ------------------------------------------------------------------------------
# STEP 1: Unit Test alert-twilio Forwarder Microservice
# ------------------------------------------------------------------------------
log_info "Step 1: Running unit tests for alert-twilio container via Docker..."

docker build -q -t harborline-alert-twilio:test "${MONITORING_DIR}/alert-twilio" > /dev/null

TEST_OUTPUT=$(docker run --rm -e PYTHONPATH=. \
    -v "${MONITORING_DIR}/alert-twilio":/app -w /app \
    harborline-alert-twilio:test pytest -o cache_dir=/tmp/.pytest_cache tests/test_alert_relay.py)

if echo "${TEST_OUTPUT}" | grep -q "6 passed"; then
    log_success "alert-twilio unit test suite passed (6/6 tests passed)."
else
    echo "${TEST_OUTPUT}"
    fail "alert-twilio unit tests failed."
fi

# ------------------------------------------------------------------------------
# STEP 2: Validate Alertmanager Configuration via amtool
# ------------------------------------------------------------------------------
log_info "Step 2: Validating alertmanager.yml syntax with amtool..."

AMTOOL_OUT=$(docker run --rm --entrypoint amtool \
    -v "${MONITORING_DIR}/alertmanager.yml":/etc/alertmanager/alertmanager.yml \
    prom/alertmanager:v0.27.0 check-config /etc/alertmanager/alertmanager.yml 2>&1)

if echo "${AMTOOL_OUT}" | grep -q "SUCCESS"; then
    log_success "Alertmanager configuration verified (syntax valid, inhibition rules and receivers loaded)."
else
    echo "${AMTOOL_OUT}"
    fail "Alertmanager configuration check failed."
fi

# ------------------------------------------------------------------------------
# STEP 3: Validate Prometheus Configuration & Alerting Rules via promtool
# ------------------------------------------------------------------------------
log_info "Step 3: Validating prometheus.yml and rules/platform_alerts.yml with promtool..."

PROMTOOL_OUT=$(docker run --rm --entrypoint promtool \
    -v "${MONITORING_DIR}":/etc/prometheus \
    prom/prometheus:v2.54.1 check config /etc/prometheus/prometheus.yml 2>&1)

if echo "${PROMTOOL_OUT}" | grep -q "SUCCESS: 8 rules found"; then
    log_success "Prometheus configuration verified (8 alerting rules validated successfully)."
else
    echo "${PROMTOOL_OUT}"
    fail "Prometheus configuration or rule verification failed."
fi

# ------------------------------------------------------------------------------
# STEP 4: Start Local Telephony Mock & Relay Service
# ------------------------------------------------------------------------------
log_info "Step 4: Ensuring harborline-sms-mock and alert-twilio are healthy..."

# Spin up sms-mock and alert-twilio
docker compose -f "${LOCAL_COMPOSE}" up -d sms-mock alert-twilio > /dev/null

# Wait up to 30s for health
HEALTHY=false
for i in {1..30}; do
    if curl -s -f "http://localhost:8095/__admin/health" > /dev/null 2>&1 && \
       curl -s -f "http://localhost:8096/health" > /dev/null 2>&1; then
        HEALTHY=true
        break
    fi
    sleep 1
done

if [ "${HEALTHY}" = true ]; then
    log_success "Telephony mock (:8095) and alert-twilio relay (:8096) are online and healthy."
else
    fail "Timed out waiting for sms-mock or alert-twilio to become healthy."
fi

# ------------------------------------------------------------------------------
# STEP 5: Reset WireMock Request Journal
# ------------------------------------------------------------------------------
log_info "Step 5: Clearing WireMock request journal..."
curl -s -X DELETE "http://localhost:8095/__admin/requests" > /dev/null

# ------------------------------------------------------------------------------
# STEP 6: Dispatch Simulated Sev-1 Critical Alert Webhook
# ------------------------------------------------------------------------------
log_info "Step 6: Triggering simulated Alertmanager Sev-1 Critical Outage webhook..."

WEBHOOK_PAYLOAD='{
  "version": "4",
  "status": "firing",
  "receiver": "sms-and-slack-critical",
  "groupLabels": {
    "alertname": "Http5xxErrorRateHigh",
    "service": "gateway"
  },
  "commonLabels": {
    "alertname": "Http5xxErrorRateHigh",
    "service": "gateway",
    "severity": "critical"
  },
  "commonAnnotations": {
    "summary": "Platform HTTP 5xx error rate exceeds 1%",
    "description": "Customer-facing HTTP 5xx error rate is 2.8% across public edge traffic."
  },
  "alerts": [
    {
      "status": "firing",
      "labels": {
        "alertname": "Http5xxErrorRateHigh",
        "service": "gateway",
        "severity": "critical"
      },
      "annotations": {
        "summary": "Platform HTTP 5xx error rate exceeds 1%",
        "description": "Customer-facing HTTP 5xx error rate is 2.8% across public edge traffic."
      },
      "startsAt": "2026-10-17T12:00:00Z"
    }
  ]
}'

DISPATCH_RES=$(curl -s -X POST -H "Content-Type: application/json" \
    -d "${WEBHOOK_PAYLOAD}" \
    "http://localhost:8096/alert")

log_info "Relay response: ${DISPATCH_RES}"

if ! echo "${DISPATCH_RES}" | grep -q '"status":"ok"'; then
    fail "Expected '\"status\":\"ok\"' from alert-twilio relay, got: ${DISPATCH_RES}"
fi

# ------------------------------------------------------------------------------
# STEP 7: Verify Outbound Twilio SMS Requests in WireMock Journal
# ------------------------------------------------------------------------------
log_info "Step 7: Verifying parallel carrier fan-out in WireMock telephony journal..."

JOURNAL=$(curl -s "http://localhost:8095/__admin/requests")
REQUEST_COUNT=$(echo "${JOURNAL}" | grep -o '"url" : "/2010-04-01/Accounts/' | wc -l)

log_info "Detected ${REQUEST_COUNT} outbound Twilio SMS requests recorded in WireMock."

if [ "${REQUEST_COUNT}" -ge 2 ]; then
    log_success "Parallel SMS fan-out verified! WireMock captured ${REQUEST_COUNT} authenticated Twilio SMS calls."
else
    echo "${JOURNAL}"
    fail "Expected at least 2 Twilio SMS calls in journal for multi-recipient fan-out, found ${REQUEST_COUNT}."
fi

# Verify recipient numbers in body
if echo "${JOURNAL}" | grep -q "%2B15551110001" || echo "${JOURNAL}" | grep -q "\+15551110001"; then
    log_success "Recipient 1 (+15551110001) verified in outbound payload."
fi

if echo "${JOURNAL}" | grep -q "%2B15551110002" || echo "${JOURNAL}" | grep -q "\+15551110002"; then
    log_success "Recipient 2 (+15551110002) verified in outbound payload."
fi

# ------------------------------------------------------------------------------
# STEP 8: Verify Non-Firing Alert Suppression
# ------------------------------------------------------------------------------
log_info "Step 8: Verifying non-firing (resolved) alert payloads are ignored..."

RESOLVED_PAYLOAD='{
  "version": "4",
  "status": "resolved",
  "receiver": "sms-and-slack-critical",
  "alerts": [
    {
      "status": "resolved",
      "labels": { "alertname": "Http5xxErrorRateHigh" }
    }
  ]
}'

RESOLVED_RES=$(curl -s -X POST -H "Content-Type: application/json" \
    -d "${RESOLVED_PAYLOAD}" \
    "http://localhost:8096/alert")

if echo "${RESOLVED_RES}" | grep -q '"status":"ignored"'; then
    log_success "Resolved alert correctly ignored by alert-twilio."
else
    fail "Expected '\"status\":\"ignored\"' for resolved payload, got: ${RESOLVED_RES}"
fi

echo -e "\n${BOLD}${GREEN}====================================================================${NC}"
echo -e "${BOLD}${GREEN}   All Incident Alerting & Telephony Verification Checks Passed!   ${NC}"
echo -e "${BOLD}${GREEN}====================================================================${NC}\n"
