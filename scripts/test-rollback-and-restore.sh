#!/usr/bin/env bash
# ==============================================================================
# Alldare Platform — Automated Rollback & Database Restore Verification Suite
# ==============================================================================
# Tests:
#   1. PostgreSQL container liveness.
#   2. Dynamic test database and schema creation.
#   3. On-demand snapshot backup via backup-db.sh.
#   4. Simulated data corruption and deletion.
#   5. Connection draining and clean restoration via restore-db.sh.
#   6. Post-restore data integrity and row-level validation.
#   7. Automated teardown of drill database and backup artifacts.
# ==============================================================================

set -euo pipefail

# ANSI Color Codes
GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'
BOLD='\033[1m'

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INFRA_DIR="${ROOT_DIR}/alldare-infrastructure"
BACKUP_SCRIPT="${INFRA_DIR}/scripts/backup-db.sh"
RESTORE_SCRIPT="${INFRA_DIR}/scripts/restore-db.sh"
DB_USER=${POSTGRES_USER:-alldare_admin}
DRILL_DB="alldare_rollback_drill_$$"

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
echo -e "${BOLD}     Alldare Platform: Rollback & Disaster Recovery Drill           ${NC}"
echo -e "${BOLD}====================================================================${NC}"

# Locate active PostgreSQL container
CONTAINER_NAME="${POSTGRES_CONTAINER:-alldare-postgres}"
if [ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null)" != "true" ] && [ "$(docker inspect -f '{{.State.Running}}' alldare-postgres-local 2>/dev/null)" = "true" ]; then
    CONTAINER_NAME="alldare-postgres-local"
fi

if [ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null)" != "true" ]; then
    fail "PostgreSQL container is not running."
fi

log_success "PostgreSQL container '$CONTAINER_NAME' is active."

# Trap to ensure cleanup of temporary drill database
cleanup_drill() {
    log_info "Teardown: Cleaning up temporary drill database and backup files..."
    docker exec "$CONTAINER_NAME" psql -U "$DB_USER" -d postgres -c \
        "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '${DRILL_DB}' AND pid <> pg_backend_pid();" >/dev/null 2>&1 || true
    docker exec "$CONTAINER_NAME" psql -U "$DB_USER" -d postgres -c \
        "DROP DATABASE IF EXISTS \"${DRILL_DB}\";" >/dev/null 2>&1 || true
    rm -f "${INFRA_DIR}/backups/backup_${DRILL_DB}_"*.sql
}
trap cleanup_drill EXIT

# ------------------------------------------------------------------------------
# STEP 1: Provision Isolated Drill Database
# ------------------------------------------------------------------------------
log_info "Step 1: Creating isolated drill database '${DRILL_DB}'..."
docker exec "$CONTAINER_NAME" psql -U "$DB_USER" -d postgres -c \
    "CREATE DATABASE \"${DRILL_DB}\" OWNER \"${DB_USER}\";" >/dev/null

docker exec "$CONTAINER_NAME" psql -U "$DB_USER" -d "$DRILL_DB" -c "
    CREATE TABLE drill_records (
        id SERIAL PRIMARY KEY,
        token VARCHAR(64) NOT NULL,
        amount NUMERIC(10, 2) NOT NULL,
        created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
    );
    INSERT INTO drill_records (token, amount)
    SELECT 'token_' || i, (i * 10.50)::numeric(10,2)
    FROM generate_series(1, 10) AS i;
" >/dev/null

ORIGINAL_COUNT=$(docker exec "$CONTAINER_NAME" psql -U "$DB_USER" -d "$DRILL_DB" -tAc "SELECT count(*) FROM drill_records;")
if [ "$ORIGINAL_COUNT" -eq 10 ]; then
    log_success "Drill database seeded with 10 records."
else
    fail "Expected 10 records, found: $ORIGINAL_COUNT"
fi

# ------------------------------------------------------------------------------
# STEP 2: Execute Snapshot Backup via backup-db.sh
# ------------------------------------------------------------------------------
log_info "Step 2: Taking snapshot backup via backup-db.sh..."
BACKUP_OUTPUT=$("$BACKUP_SCRIPT" "$DRILL_DB")
BACKUP_FILE=$(echo "$BACKUP_OUTPUT" | grep -oE "/.*backup_${DRILL_DB}_[0-9_]+\.sql")

if [ -f "$BACKUP_FILE" ]; then
    log_success "Snapshot backup created: $BACKUP_FILE"
else
    fail "Backup script did not produce expected file. Output: $BACKUP_OUTPUT"
fi

# ------------------------------------------------------------------------------
# STEP 3: Simulate Data Disaster / Accidental Deletion
# ------------------------------------------------------------------------------
log_info "Step 3: Simulating severe data disaster (deleting records & corrupting table)..."
docker exec "$CONTAINER_NAME" psql -U "$DB_USER" -d "$DRILL_DB" -c "
    DELETE FROM drill_records WHERE id > 3;
    INSERT INTO drill_records (token, amount) VALUES ('corrupted_injection', 99999.99);
" >/dev/null

CORRUPT_COUNT=$(docker exec "$CONTAINER_NAME" psql -U "$DB_USER" -d "$DRILL_DB" -tAc "SELECT count(*) FROM drill_records;")
if [ "$CORRUPT_COUNT" -eq 4 ]; then
    log_success "Data corruption successfully simulated (only 4 corrupted records remain)."
else
    fail "Corruption setup unexpected count: $CORRUPT_COUNT"
fi

# ------------------------------------------------------------------------------
# STEP 4: Execute Restoration via restore-db.sh
# ------------------------------------------------------------------------------
log_info "Step 4: Executing database restoration via restore-db.sh..."
"$RESTORE_SCRIPT" "$BACKUP_FILE" "$DRILL_DB" >/dev/null

# ------------------------------------------------------------------------------
# STEP 5: Verify Data Integrity Post-Restore
# ------------------------------------------------------------------------------
log_info "Step 5: Validating data integrity of restored database..."

RESTORED_COUNT=$(docker exec "$CONTAINER_NAME" psql -U "$DB_USER" -d "$DRILL_DB" -tAc "SELECT count(*) FROM drill_records;")
CORRUPTED_FOUND=$(docker exec "$CONTAINER_NAME" psql -U "$DB_USER" -d "$DRILL_DB" -tAc "SELECT count(*) FROM drill_records WHERE token = 'corrupted_injection';")

if [ "$RESTORED_COUNT" -eq 10 ] && [ "$CORRUPTED_FOUND" -eq 0 ]; then
    log_success "Restoration verified: exactly 10 original records restored, corrupted injection eliminated."
else
    fail "Data verification failed: Restored count=$RESTORED_COUNT (expected 10), Corrupted count=$CORRUPTED_FOUND (expected 0)"
fi

echo -e "${BOLD}====================================================================${NC}"
echo -e "${GREEN}${BOLD} SUCCESS: All Rollback & Disaster Recovery checks passed!           ${NC}"
echo -e "${BOLD}====================================================================${NC}"
