#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — S3 Storage Security & Lifecycle Verification Suite
# ==============================================================================
# Verifies:
#   1. MinIO / S3 connectivity and bucket provisioning (`harborline-media`, `posts`).
#   2. Anonymous public access allowance (`public/{authorId}/*` returns 200 OK).
#   3. Anonymous private access rejection (`private/{authorId}/*` returns 403 Forbidden).
#   4. Authorized AWS SigV4 presigned URL download (returns 200 OK).
#   5. Tampered signature rejection (returns 403 Forbidden).
#   6. S3 bucket lifecycle rule active on `temp/` (1-day expiration).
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
echo -e "${BOLD}     Harborline Platform: S3 Storage Security Verification Suite       ${NC}"
echo -e "${BOLD}====================================================================${NC}"

# Helper function to run minio client (mc) commands inside the docker network
run_mc() {
    docker run --rm --network harborline-network --entrypoint /bin/sh minio/mc:latest -c "
        /usr/bin/mc alias set local http://minio:9000 harborline_minio_admin password > /dev/null 2>&1
        $1
    "
}

# ------------------------------------------------------------------------------
# STEP 1: Verify MinIO Container & Bucket Initialization
# ------------------------------------------------------------------------------
log_info "Step 1: Checking MinIO container health and bucket presence..."

if ! docker ps --filter name=harborline-minio-local --format '{{.Status}}' | grep -q "healthy"; then
    log_warn "MinIO is not healthy or running. Booting local-infrastructure minio & minio-init..."
    docker compose -f "${LOCAL_COMPOSE}" up -d minio
    sleep 3
    docker compose -f "${LOCAL_COMPOSE}" up minio-init
fi

MEDIA_BUCKET_EXISTS=$(run_mc "/usr/bin/mc ls local" | grep -c "harborline-media" || true)
POSTS_BUCKET_EXISTS=$(run_mc "/usr/bin/mc ls local" | grep -c "posts" || true)

if [ "${MEDIA_BUCKET_EXISTS}" -gt 0 ] && [ "${POSTS_BUCKET_EXISTS}" -gt 0 ]; then
    log_success "MinIO buckets 'harborline-media' and 'posts' exist."
else
    fail "Required buckets not found on local MinIO."
fi

# ------------------------------------------------------------------------------
# STEP 2: Anonymous Public Access Check
# ------------------------------------------------------------------------------
log_info "Step 2: Testing public object download permissions..."

TEST_TOKEN_PUBLIC="public-token-$(date +%s)-$RANDOM"
run_mc "echo '${TEST_TOKEN_PUBLIC}' | /usr/bin/mc pipe local/harborline-media/public/test-security.txt > /dev/null"

HTTP_STATUS_PUBLIC=$(curl -s -o /tmp/public_download.txt -w "%{http_code}" http://localhost:9000/harborline-media/public/test-security.txt)
PUBLIC_BODY=$(cat /tmp/public_download.txt)

if [ "${HTTP_STATUS_PUBLIC}" -eq 200 ] && [ "${PUBLIC_BODY}" = "${TEST_TOKEN_PUBLIC}" ]; then
    log_success "Anonymous access to public/ returned HTTP 200 OK with expected content."
else
    fail "Public access test failed: HTTP ${HTTP_STATUS_PUBLIC}, content: ${PUBLIC_BODY}"
fi

# ------------------------------------------------------------------------------
# STEP 3: Anonymous Private Access Denial Check
# ------------------------------------------------------------------------------
log_info "Step 3: Testing private object access denial (zero-trust default deny)..."

TEST_TOKEN_PRIVATE="secret-token-$(date +%s)-$RANDOM"
run_mc "echo '${TEST_TOKEN_PRIVATE}' | /usr/bin/mc pipe local/harborline-media/private/test-security.txt > /dev/null"

HTTP_STATUS_PRIVATE=$(curl -s -o /tmp/private_download.txt -w "%{http_code}" http://localhost:9000/harborline-media/private/test-security.txt)
PRIVATE_BODY=$(cat /tmp/private_download.txt)

if [ "${HTTP_STATUS_PRIVATE}" -eq 403 ] && echo "${PRIVATE_BODY}" | grep -q "AccessDenied"; then
    log_success "Anonymous access to private/ was correctly rejected with HTTP 403 Forbidden (AccessDenied)."
else
    fail "Private access rejection failed! Expected HTTP 403 AccessDenied, got HTTP ${HTTP_STATUS_PRIVATE} (${PRIVATE_BODY})"
fi

# ------------------------------------------------------------------------------
# STEP 4: Authorized AWS SigV4 Presigned URL Access
# ------------------------------------------------------------------------------
log_info "Step 4: Testing authorized access via AWS SigV4 presigned URL..."

PRESIGNED_SHARE_OUTPUT=$(run_mc "/usr/bin/mc share download --expire 5m local/harborline-media/private/test-security.txt")
PRESIGNED_URL=$(echo "${PRESIGNED_SHARE_OUTPUT}" | grep '^Share:' | sed 's/^Share: //')

if [ -z "${PRESIGNED_URL}" ]; then
    fail "Failed to generate presigned download URL for private/test-security.txt"
fi

# Query MinIO host using signed host header
QUERY_STRING=$(echo "${PRESIGNED_URL}" | sed 's|http://minio:9000/harborline-media/private/test-security.txt||')
HTTP_STATUS_PRESIGNED=$(curl -s -o /tmp/presigned_download.txt -w "%{http_code}" \
    -H "Host: minio:9000" \
    "http://localhost:9000/harborline-media/private/test-security.txt${QUERY_STRING}")
PRESIGNED_BODY=$(cat /tmp/presigned_download.txt)

if [ "${HTTP_STATUS_PRESIGNED}" -eq 200 ] && [ "${PRESIGNED_BODY}" = "${TEST_TOKEN_PRIVATE}" ]; then
    log_success "Presigned URL access succeeded with HTTP 200 OK and expected content."
else
    fail "Presigned access failed: HTTP ${HTTP_STATUS_PRESIGNED}, content: ${PRESIGNED_BODY}"
fi

# ------------------------------------------------------------------------------
# STEP 5: Tampered Signature Rejection
# ------------------------------------------------------------------------------
log_info "Step 5: Testing rejection of tampered signature on presigned URL..."

TAMPERED_QUERY=$(echo "${QUERY_STRING}" | sed -E 's/X-Amz-Signature=[a-f0-9]{6}/X-Amz-Signature=bad000/')
HTTP_STATUS_TAMPERED=$(curl -s -o /tmp/tampered_download.txt -w "%{http_code}" \
    -H "Host: minio:9000" \
    "http://localhost:9000/harborline-media/private/test-security.txt${TAMPERED_QUERY}")
TAMPERED_BODY=$(cat /tmp/tampered_download.txt)

if [ "${HTTP_STATUS_TAMPERED}" -eq 403 ] && echo "${TAMPERED_BODY}" | grep -q "SignatureDoesNotMatch"; then
    log_success "Tampered presigned URL was correctly rejected with HTTP 403 Forbidden (SignatureDoesNotMatch)."
else
    fail "Tampered signature test failed: expected HTTP 403 SignatureDoesNotMatch, got HTTP ${HTTP_STATUS_TAMPERED}"
fi

# ------------------------------------------------------------------------------
# STEP 6: S3 Bucket Lifecycle Rules (ILM) Verification
# ------------------------------------------------------------------------------
log_info "Step 6: Verifying S3 bucket lifecycle rules on harborline-media and posts..."

MEDIA_ILM_RULES=$(run_mc "/usr/bin/mc ilm rule export local/harborline-media")
POSTS_ILM_RULES=$(run_mc "/usr/bin/mc ilm rule export local/posts")

if echo "${MEDIA_ILM_RULES}" | grep -q '"Prefix":"temp/"' && echo "${MEDIA_ILM_RULES}" | grep -q '"Days":1'; then
    log_success "harborline-media lifecycle rule confirmed: temp/ expires after 1 day."
else
    fail "harborline-media is missing the required 1-day temp/ lifecycle rule: ${MEDIA_ILM_RULES}"
fi

if echo "${POSTS_ILM_RULES}" | grep -q '"Prefix":"temp/"' && echo "${POSTS_ILM_RULES}" | grep -q '"Days":1'; then
    log_success "posts lifecycle rule confirmed: temp/ expires after 1 day."
else
    fail "posts is missing the required 1-day temp/ lifecycle rule: ${POSTS_ILM_RULES}"
fi

# ------------------------------------------------------------------------------
# STEP 7: Cleanup Test Artifacts
# ------------------------------------------------------------------------------
log_info "Step 7: Cleaning up test artifacts..."

run_mc "
    /usr/bin/mc rm --force local/harborline-media/public/test-security.txt > /dev/null 2>&1 || true
    /usr/bin/mc rm --force local/harborline-media/private/test-security.txt > /dev/null 2>&1 || true
"
rm -f /tmp/public_download.txt /tmp/private_download.txt /tmp/presigned_download.txt /tmp/tampered_download.txt

log_success "All temporary test objects cleaned up."

echo -e "${BOLD}====================================================================${NC}"
echo -e "${GREEN}${BOLD} SUCCESS: All S3 Storage Security & Lifecycle checks passed!       ${NC}"
echo -e "${BOLD}====================================================================${NC}"
