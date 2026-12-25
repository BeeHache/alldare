#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Start Droplet B (Staff Operations Node)
# ==============================================================================
# Boots the administrative back-office and operations stack locally:
#   * harborline-admin-gateway (OpenResty unified edge ingress on port 3000)
#   * harborline-admin-ui      (Angular 19 Staff Back-Office SPA on port 3001)
#   * harborline-admin-api     (Staff REST BFF orchestrator on port 8097 / 8095)
#   * harborline-admin         (Stateful moderation & audit engine, gRPC 9095, HTTP 8094)
#   * unleash               (Feature flag control plane on port 4242)
#   * dozzle                (Live container log stream viewer on port 8888)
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
readonly DROPLET_B_DIR="$ROOT_DIR/harborline-infrastructure/droplet-b-admin"
readonly COMPOSE_FILE="$DROPLET_B_DIR/docker-compose.local.yml"
readonly ENV_FILE="$DROPLET_B_DIR/.env"
readonly ENV_TEMPLATE="$DROPLET_B_DIR/.env.admin.local.template"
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
  Starts the Droplet B Staff Operations stack locally for Harborline:
    * Staff Edge Gateway (OpenResty on port 3000)
    * Staff Back-Office UI (Angular 19 on port 3001)
    * Staff REST BFF API (on port 8097 / internal 8095)
    * Core Admin Microservice (HTTP 8094, gRPC 9095)
    * Unleash Feature Flags (on port 4242 / gateway path /flags/)
    * Dozzle Real-Time Log Viewer (on port 8888 / gateway path /logs/)

${BOLD}Options:${NC}
  --build         Build or rebuild container images before starting
  --down, --stop  Cleanly stop all Droplet B services
  --status        Check health and active status of Droplet B services
  -h, --help      Display this help dialog and exit

${BOLD}Examples:${NC}
  ${script_name}                 # Start all Droplet B services
  ${script_name} --build         # Build and start services
  ${script_name} --status        # Probe health of all Droplet B services
  ${script_name} --stop          # Stop all Droplet B services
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
# Network & Dependency Datastores Setup
# ------------------------------------------------------------------------------
ensure_network() {
  if ! docker network inspect "$NETWORK_NAME" >/dev/null 2>&1; then
    log_info "Creating shared bridge network: ${BOLD}$NETWORK_NAME${NC}..."
    docker network create "$NETWORK_NAME" >/dev/null
    log_success "Created network: $NETWORK_NAME"
  fi
}

ensure_dependencies() {
  log_info "Checking prerequisite datastores (PostgreSQL 16)..."
  if ! docker ps --format '{{.Names}}' | grep -q "harborline-postgres-local"; then
    log_warn "harborline-postgres-local is not running (required by harborline-admin & unleash)."
    if [[ -f "$ROOT_DIR/scripts/local/start-local-infrastructure.sh" ]]; then
      log_info "Bootstrapping local infrastructure via start-local-infrastructure.sh..."
      "$ROOT_DIR/scripts/local/start-local-infrastructure.sh" postgres
    elif [[ -f "$ROOT_DIR/scripts/start-local-infrastructure.sh" ]]; then
      log_info "Bootstrapping local infrastructure via start-local-infrastructure.sh..."
      "$ROOT_DIR/scripts/start-local-infrastructure.sh" postgres
    elif [[ -f "$ROOT_DIR/harborline-infrastructure/local-infrastructure/docker-compose.yml" ]]; then
      log_info "Starting postgres container from local-infrastructure compose..."
      docker compose -f "$ROOT_DIR/harborline-infrastructure/local-infrastructure/docker-compose.yml" up -d postgres
    else
      log_error "Could not find local infrastructure configuration to start PostgreSQL."
      exit 1
    fi
  else
    log_success "PostgreSQL 16 datastore is running."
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
# Service Teardown
# ------------------------------------------------------------------------------
stop_droplet_b() {
  echo "=========================================================="
  echo "🛑 Stopping Droplet B (Staff Operations Node)"
  echo "=========================================================="
  docker compose -f "$COMPOSE_FILE" down "$@"
  log_success "Droplet B services stopped successfully."
}

# ------------------------------------------------------------------------------
# Status & Health Probing
# ------------------------------------------------------------------------------
show_status() {
  echo "=========================================================="
  echo "🔍 Probing Droplet B (Staff Operations Node) Health"
  echo "=========================================================="

  docker compose -f "$COMPOSE_FILE" ps

  echo ""
  echo "Probing active ports & endpoints:"

  local gateway_port="${ADMIN_GATEWAY_PORT:-3000}"

  # 1. Staff Edge Gateway (OpenResty)
  if curl -s -I "http://127.0.0.1:${gateway_port}/" 2>&1 | grep -q "Server: openresty"; then
    printf "  * %-26s ${GREEN}HEALTHY${NC} (http://localhost:%s/)\n" "Staff Admin Gateway" "$gateway_port"
  else
    printf "  * %-26s ${RED}OFFLINE${NC} (port %s)\n" "Staff Admin Gateway" "$gateway_port"
  fi

  # 2. Staff Back-Office UI
  if curl -s -I "http://127.0.0.1:3001/" 2>&1 | grep -q "200 OK"; then
    printf "  * %-26s ${GREEN}HEALTHY${NC} (http://localhost:3001/)\n" "Staff Back-Office UI"
  else
    printf "  * %-26s ${RED}OFFLINE${NC} (port 3001)\n" "Staff Back-Office UI"
  fi

  # 3. Staff BFF API
  if curl -s -I "http://127.0.0.1:8097/" 2>&1 | grep -qE "HTTP/1\.[01] [234]"; then
    printf "  * %-26s ${GREEN}HEALTHY${NC} (http://localhost:8097/)\n" "Staff Admin BFF API"
  else
    printf "  * %-26s ${RED}OFFLINE${NC} (port 8097)\n" "Staff Admin BFF API"
  fi

  # 4. Core Admin Service
  if curl -s -I "http://127.0.0.1:8094/actuator/health" 2>&1 | grep -qE "200 OK|401"; then
    printf "  * %-26s ${GREEN}HEALTHY${NC} (HTTP: 8094, gRPC: 9095)\n" "Core Admin Service"
  else
    printf "  * %-26s ${RED}OFFLINE${NC} (HTTP: 8094, gRPC: 9095)\n" "Core Admin Service"
  fi

  # 5. Unleash Feature Flags
  if curl -s "http://127.0.0.1:4242/flags/health" 2>&1 | grep -q '"health":"GOOD"'; then
    printf "  * %-26s ${GREEN}HEALTHY${NC} (http://localhost:4242/flags/)\n" "Unleash Feature Flags"
  else
    printf "  * %-26s ${RED}OFFLINE${NC} (port 4242)\n" "Unleash Feature Flags"
  fi

  # 6. Dozzle Log Streamer
  if curl -s -I "http://127.0.0.1:8888/logs/" 2>&1 | grep -qE "200 OK|405"; then
    printf "  * %-26s ${GREEN}HEALTHY${NC} (http://localhost:8888/logs/)\n" "Dozzle Log Viewer"
  else
    printf "  * %-26s ${RED}OFFLINE${NC} (port 8888)\n" "Dozzle Log Viewer"
  fi
  echo "=========================================================="
}

# ------------------------------------------------------------------------------
# Health Wait Loop
# ------------------------------------------------------------------------------
wait_for_health() {
  local retries=0
  local gateway_port="${ADMIN_GATEWAY_PORT:-3000}"
  local gateway_ready=false

  log_info "Waiting for Staff Admin Gateway to become healthy on port ${gateway_port}..."

  while (( retries < MAX_RETRIES )); do
    if curl -s -I "http://127.0.0.1:${gateway_port}/" 2>&1 | grep -q "Server: openresty"; then
      gateway_ready=true
      break
    fi
    retries=$((retries + 1))
    sleep "$RETRY_INTERVAL_SEC"
  done

  if [[ "$gateway_ready" == true ]]; then
    log_success "Staff Admin Gateway is online and routing traffic!"
  else
    log_warn "Gateway health check timed out after ${MAX_RETRIES} seconds."
    log_warn "Services may still be starting up. Check status via: $(basename "$0") --status"
  fi
}

# ------------------------------------------------------------------------------
# Summary Dashboard
# ------------------------------------------------------------------------------
print_summary() {
  local gateway_port="${ADMIN_GATEWAY_PORT:-3000}"
  echo ""
  printf "${BOLD}${GREEN}==============================================================================${NC}\n"
  printf "${BOLD}${GREEN}✅  Droplet B (Staff Operations Node) is Online & Ready!${NC}\n"
  printf "${BOLD}${GREEN}==============================================================================${NC}\n"
  printf "${BOLD}%-26s %-32s %-24s${NC}\n" "SERVICE" "LOCAL ENDPOINT" "ACCESS / ROLE"
  echo "------------------------------------------------------------------------------"
  printf "%-26s %-32s %-24s\n" "🛡️  Staff Admin Gateway" "http://localhost:${gateway_port}" "Unified edge ingress (Tailscale SSO mock)"
  printf "%-26s %-32s %-24s\n" "🖥️  Staff Back-Office UI" "http://localhost:3001" "Angular 19 SPA (direct host port)"
  printf "%-26s %-32s %-24s\n" "🔌 Staff Admin REST BFF" "http://localhost:8097" "Orchestrator BFF (internal: 8095)"
  printf "%-26s %-32s %-24s\n" "⚙️  Core Admin Engine" "http://localhost:8094" "gRPC: 9095, audit logs & moderation"
  printf "%-26s %-32s %-24s\n" "🚩 Unleash Feature Flags" "http://localhost:${gateway_port}/flags/" "Direct: http://localhost:4242"
  printf "%-26s %-32s %-24s\n" "📜 Dozzle Log Viewer" "http://localhost:${gateway_port}/logs/" "Direct: http://localhost:8888"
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
        stop_droplet_b "$@"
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
  echo "🚀 Launching Droplet B (Staff Operations Node)"
  echo "=========================================================="

  check_prerequisites
  ensure_network
  ensure_dependencies
  ensure_env

  log_info "Starting Docker Compose services from $COMPOSE_FILE..."
  docker compose -f "$COMPOSE_FILE" up -d "${compose_args[@]}"

  wait_for_health
  print_summary
}

main "$@"
