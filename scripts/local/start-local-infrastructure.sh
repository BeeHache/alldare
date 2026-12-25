#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Start Local Infrastructure (Simulated Cloud Layer)
# ==============================================================================
# Boots simulated DigitalOcean Managed Cloud Services (PostgreSQL 16, Spaces S3,
# Spaces CDN simulator, DNS, WireMock SMS/Telephony mock, Alertmanager, Prometheus).
# Automatically creates the shared 'harborline-network' Docker bridge.
# ==============================================================================

set -Eeuo pipefail
shopt -s inherit_errexit 2>/dev/null || true

# ------------------------------------------------------------------------------
# Constants & Colors
# ------------------------------------------------------------------------------
readonly GREEN='\033[0;32m'
readonly RED='\033[0;31m'
readonly YELLOW='\033[1;33m'
readonly BLUE='\033[0;34m'
readonly CYAN='\033[0;36m'
readonly BOLD='\033[1m'
readonly NC='\033[0m' # No Color

readonly MAX_RETRIES=30
readonly RETRY_INTERVAL_SEC=1

# Resolve canonical paths
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
else
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/.." && pwd -P)"
fi
readonly SCRIPT_DIR
readonly ROOT_DIR
readonly INFRA_DIR="$ROOT_DIR/harborline-infrastructure/local-infrastructure"
readonly COMPOSE_FILE="$INFRA_DIR/docker-compose.yml"
readonly ENV_FILE="$INFRA_DIR/.env"
readonly ENV_TEMPLATE="$INFRA_DIR/.env.template"
readonly NETWORK_NAME="harborline-network"

# ------------------------------------------------------------------------------
# Logging Functions
# ------------------------------------------------------------------------------
log_info() {
  printf "${BLUE}ℹ️  %s${NC}\n" "$*"
}

log_success() {
  printf "${GREEN}✅ %s${NC}\n" "$*"
}

log_warn() {
  printf "${YELLOW}⚠️  %s${NC}\n" "$*"
}

log_error() {
  printf "${RED}❌ %s${NC}\n" "$*" >&2
}

# ------------------------------------------------------------------------------
# Usage & Help
# ------------------------------------------------------------------------------
print_usage() {
  local script_name
  script_name="$(basename "$0")"

  printf "%b" "${BOLD}Usage:${NC} ${script_name} [OPTIONS] [SERVICES...]

${BOLD}Description:${NC}
  Starts the local infrastructure simulated cloud layer for Harborline:
    * PostgreSQL 16 (DigitalOcean Managed Postgres simulated)
    * MinIO S3 Object Storage & Bucket Initializer
    * Spaces CDN Simulator (Nginx caching reverse proxy)
    * Local DNS Resolver (dnsmasq for *.harborline.local)
    * Telephony Mock (WireMock Twilio & Plivo simulated)
    * Incident Alert Twilio Relay
    * Prometheus & Alertmanager Observability Stack

${BOLD}Options:${NC}
  --build         Build container images before starting
  --down, --stop  Cleanly stop all local infrastructure services
  --reset         Tear down containers and remove persistent volumes (data reset)
  --status        Check health and status of local infrastructure services
  -h, --help      Display this help dialog and exit

${BOLD}Examples:${NC}
  ${script_name}                 # Start all local infrastructure services
  ${script_name} --build         # Build and start services
  ${script_name} postgres minio  # Start only PostgreSQL and MinIO datastores
  ${script_name} --status        # Probe health of all local infrastructure
  ${script_name} --stop          # Stop all local infrastructure services
"
}

# ------------------------------------------------------------------------------
# Pre-flight Validation
# ------------------------------------------------------------------------------
check_prerequisites() {
  if ! command -v docker >/dev/null 2>&1; then
    log_error "Docker CLI is not installed or not in PATH."
    exit 1
  fi

  if ! docker info >/dev/null 2>&1; then
    log_error "Docker daemon is not running or accessible. Please start Docker first."
    exit 1
  fi

  if ! docker compose version >/dev/null 2>&1; then
    log_error "Docker Compose (v2) plugin is required but not found."
    exit 1
  fi

  if [[ ! -f "$COMPOSE_FILE" ]]; then
    log_error "Compose file not found at: $COMPOSE_FILE"
    exit 1
  fi
}

# ------------------------------------------------------------------------------
# Network & Environment Setup
# ------------------------------------------------------------------------------
ensure_network() {
  if ! docker network inspect "$NETWORK_NAME" >/dev/null 2>&1; then
    log_info "Creating shared bridge network: ${BOLD}$NETWORK_NAME${NC}..."
    docker network create "$NETWORK_NAME" >/dev/null
    log_success "Created network: $NETWORK_NAME"
  fi
}

ensure_env() {
  if [[ ! -f "$ENV_FILE" ]] && [[ -f "$ENV_TEMPLATE" ]]; then
    log_info "Initializing $ENV_FILE from template..."
    cp "$ENV_TEMPLATE" "$ENV_FILE"
    log_success "Created default .env configuration."
  fi
}

# ------------------------------------------------------------------------------
# Service Teardown & Reset
# ------------------------------------------------------------------------------
stop_infrastructure() {
  echo "=========================================================="
  echo "🛑 Stopping Local Infrastructure Services"
  echo "=========================================================="
  docker compose -f "$COMPOSE_FILE" down "$@"
  log_success "Local infrastructure stopped successfully."
}

reset_infrastructure() {
  echo "=========================================================="
  printf "${RED}⚠️  RESETTING Local Infrastructure (Volumes will be wiped!)${NC}\n"
  echo "=========================================================="
  docker compose -f "$COMPOSE_FILE" down -v "$@"
  log_success "Local infrastructure wiped and stopped."
}

# ------------------------------------------------------------------------------
# Status & Health Probing
# ------------------------------------------------------------------------------
show_status() {
  echo "=========================================================="
  echo "🔍 Probing Local Infrastructure Health & Endpoints"
  echo "=========================================================="

  docker compose -f "$COMPOSE_FILE" ps

  echo ""
  echo "Probing active ports & endpoints:"

  # 1. PostgreSQL
  if docker exec harborline-postgres-local pg_isready -U "${POSTGRES_USER:-harborline_admin}" -d "${POSTGRES_DB:-harborline_db}" >/dev/null 2>&1; then
    printf "  * %-24s ${GREEN}HEALTHY${NC} (127.0.0.1:5432)\n" "PostgreSQL 16"
  else
    printf "  * %-24s ${RED}OFFLINE${NC}\n" "PostgreSQL 16"
  fi

  # 2. MinIO S3
  if curl -s -f "http://127.0.0.1:9000/minio/health/live" >/dev/null 2>&1; then
    printf "  * %-24s ${GREEN}HEALTHY${NC} (API: 9000, Console: 9001)\n" "MinIO S3 Storage"
  else
    printf "  * %-24s ${RED}OFFLINE${NC}\n" "MinIO S3 Storage"
  fi

  # 3. CDN Simulator
  if curl -s -I "http://127.0.0.1:8092/" 2>&1 | grep -q "Server: nginx"; then
    printf "  * %-24s ${GREEN}HEALTHY${NC} (127.0.0.1:8092)\n" "Spaces CDN Simulator"
  else
    printf "  * %-24s ${RED}OFFLINE${NC}\n" "Spaces CDN Simulator"
  fi

  # 4. SMS Mock (WireMock)
  if curl -s "http://127.0.0.1:8095/__admin/health" 2>&1 | grep -q "healthy"; then
    printf "  * %-24s ${GREEN}HEALTHY${NC} (127.0.0.1:8095)\n" "Telephony / SMS Mock"
  else
    printf "  * %-24s ${RED}OFFLINE${NC}\n" "Telephony / SMS Mock"
  fi

  # 5. Alertmanager
  if curl -s -f "http://127.0.0.1:9093/-/healthy" >/dev/null 2>&1; then
    printf "  * %-24s ${GREEN}HEALTHY${NC} (127.0.0.1:9093)\n" "Prometheus Alertmanager"
  else
    printf "  * %-24s ${RED}OFFLINE${NC}\n" "Prometheus Alertmanager"
  fi

  # 6. Prometheus
  if curl -s -f "http://127.0.0.1:9090/-/healthy" >/dev/null 2>&1; then
    printf "  * %-24s ${GREEN}HEALTHY${NC} (127.0.0.1:9090)\n" "Prometheus Server"
  else
    printf "  * %-24s ${RED}OFFLINE${NC}\n" "Prometheus Server"
  fi
  echo "=========================================================="
}

# ------------------------------------------------------------------------------
# Health Wait Loop
# ------------------------------------------------------------------------------
wait_for_health() {
  local retries=0
  local pg_ready=false
  local minio_ready=false

  log_info "Waiting for core datastores (PostgreSQL & MinIO) to be ready..."

  while (( retries < MAX_RETRIES )); do
    if [[ "$pg_ready" == false ]]; then
      if docker exec harborline-postgres-local pg_isready -U "${POSTGRES_USER:-harborline_admin}" -d "${POSTGRES_DB:-harborline_db}" >/dev/null 2>&1; then
        pg_ready=true
      fi
    fi

    if [[ "$minio_ready" == false ]]; then
      if curl -s -f "http://127.0.0.1:${MINIO_PORT:-9000}/minio/health/live" >/dev/null 2>&1; then
        minio_ready=true
      fi
    fi

    if [[ "$pg_ready" == true ]] && [[ "$minio_ready" == true ]]; then
      log_success "PostgreSQL 16 and MinIO S3 are online and accepting traffic!"
      return 0
    fi

    retries=$((retries + 1))
    sleep "$RETRY_INTERVAL_SEC"
  done

  log_warn "Health checks timed out after ${MAX_RETRIES} seconds."
  log_warn "Some services may still be initializing. Check with: $(basename "$0") --status"
}

# ------------------------------------------------------------------------------
# Summary Dashboard
# ------------------------------------------------------------------------------
print_summary() {
  echo ""
  printf "${BOLD}${GREEN}==============================================================================${NC}\n"
  printf "${BOLD}${GREEN}✅  Harborline Local Infrastructure (Simulated Cloud Layer) is Ready!${NC}\n"
  printf "${BOLD}${GREEN}==============================================================================${NC}\n"
  printf "${BOLD}%-24s %-32s %-24s${NC}\n" "SERVICE" "LOCAL ENDPOINT" "ACCESS / ROLE"
  echo "------------------------------------------------------------------------------"
  printf "%-24s %-32s %-24s\n" "🗄️  PostgreSQL 16" "localhost:5432" "harborline_admin / password"
  printf "%-24s %-32s %-24s\n" "🪣  MinIO S3 API" "http://localhost:9000" "harborline_minio_admin / password"
  printf "%-24s %-32s %-24s\n" "💻 MinIO Web Console" "http://localhost:9001" "harborline_minio_admin / password"
  printf "%-24s %-32s %-24s\n" "🌐 Spaces CDN Simulator" "http://localhost:8092" "Cloudflare edge cache proxy"
  printf "%-24s %-32s %-24s\n" "📡 Local DNS (dnsmasq)" "127.0.0.1:53" "*.harborline.local resolver"
  printf "%-24s %-32s %-24s\n" "📱 WireMock SMS Mock" "http://localhost:8095" "Twilio & Plivo API simulator"
  printf "%-24s %-32s %-24s\n" "🔔 Alert Twilio Relay" "http://localhost:8096" "Twilio webhook dispatcher"
  printf "%-24s %-32s %-24s\n" "🚨 Alertmanager" "http://localhost:9093" "v0.27.0 incident alerts"
  printf "%-24s %-32s %-24s\n" "📊 Prometheus Metrics" "http://localhost:9090" "v2.54.1 scrape engine"
  echo "------------------------------------------------------------------------------"
  printf "🌐 Shared Docker Network: ${CYAN}%s${NC}\n" "$NETWORK_NAME"
  printf "📂 Compose Location:     %s\n" "$COMPOSE_FILE"
  printf "📜 View Logs:            docker compose -f %s logs -f [service]\n" "$COMPOSE_FILE"
  printf "🛑 Stop Services:        %s --stop\n" "$(basename "$0")"
  printf "${BOLD}${GREEN}==============================================================================${NC}\n"
}

# ------------------------------------------------------------------------------
# Main Entry Point
# ------------------------------------------------------------------------------
main() {
  local compose_args=()

  # Parse custom arguments
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -h|--help)
        print_usage
        exit 0
        ;;
      --down|--stop)
        shift
        check_prerequisites
        stop_infrastructure "$@"
        exit 0
        ;;
      --reset)
        shift
        check_prerequisites
        reset_infrastructure "$@"
        exit 0
        ;;
      --status)
        check_prerequisites
        show_status
        exit 0
        ;;
      *)
        compose_args+=("$1")
        shift
        ;;
    esac
  done

  echo "=========================================================="
  echo "🚀 Launching Harborline Local Infrastructure"
  echo "=========================================================="

  check_prerequisites
  ensure_network
  ensure_env

  log_info "Starting Docker Compose services from $COMPOSE_FILE..."
  docker compose -f "$COMPOSE_FILE" up -d "${compose_args[@]}"

  wait_for_health
  print_summary
}

main "$@"
