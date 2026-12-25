#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Cloudflare UFW Perimeter Firewall Synchronizer
# ==============================================================================
# Restricts public HTTP (80) and HTTPS (443) ingress on Droplet A exclusively
# to Cloudflare Edge Proxy IP ranges (Full Strict TLS + Origin Shielding).
#
# Requirements:
#   - Root or sudo privileges (unless running with --dry-run)
#   - curl, ufw
#
# Usage:
#   sudo ./scripts/sync-cloudflare-ufw.sh [--dry-run] [--ssh-ip <admin_ip>]
#
# Options:
#   --dry-run        Print all firewall rules and commands without applying.
#   --ssh-ip <ip>    Explicit IP or CIDR to permit for SSH (port 22).
#   --allow-all-ssh  Permit SSH port 22 from anywhere (default if no admin IP).
#   --help, -h       Display this help message.
# ==============================================================================

set -Eeuo pipefail

# Color codes
if [[ -t 1 ]]; then
  RED=$'\033[0;31m'
  GREEN=$'\033[0;32m'
  YELLOW=$'\033[1;33m'
  BLUE=$'\033[0;34m'
  CYAN=$'\033[0;36m'
  BOLD=$'\033[1m'
  NC=$'\033[0m'
else
  RED='' GREEN='' YELLOW='' BLUE='' CYAN='' BOLD='' NC=''
fi

DRY_RUN=false
SSH_ADMIN_IP=""
ALLOW_ALL_SSH=true
CUSTOM_VPC_CIDRS=()
readonly DEFAULT_VPC_CIDRS=(
  "10.106.0.0/16"
  "10.108.0.0/16"
)

log_info() {
  printf "${BLUE}[INFO]${NC} %s\n" "$*"
}

log_success() {
  printf "${GREEN}[SUCCESS]${NC} %s\n" "$*"
}

log_warn() {
  printf "${YELLOW}[WARN]${NC} %s\n" "$*"
}

log_error() {
  printf "${RED}[ERROR]${NC} %s\n" "$*" >&2
}

log_cmd() {
  printf "${CYAN}[EXEC]${NC} %s\n" "$*"
}

# Fallback Cloudflare CIDRs (used if Cloudflare API is temporarily unreachable)
readonly FALLBACK_IPV4=(
  "173.245.48.0/20"
  "103.21.244.0/22"
  "103.22.200.0/22"
  "103.31.4.0/22"
  "141.101.64.0/18"
  "108.162.192.0/18"
  "190.93.240.0/20"
  "188.114.96.0/20"
  "197.234.240.0/22"
  "198.41.128.0/17"
  "162.158.0.0/15"
  "104.16.0.0/13"
  "104.24.0.0/14"
  "172.64.0.0/13"
  "131.0.72.0/22"
)

readonly FALLBACK_IPV6=(
  "2400:cb00::/32"
  "2606:4700::/32"
  "2803:f800::/32"
  "2405:b500::/32"
  "2405:8100::/32"
  "2a06:98c0::/29"
  "2c0f:f248::/32"
)

usage() {
  cat <<EOF
${BOLD}Cloudflare UFW Perimeter Firewall Synchronizer${NC}
Usage: [sudo] ./scripts/sync-cloudflare-ufw.sh [options]

${BOLD}Options:${NC}
  --dry-run          Preview commands without applying firewall state changes.
  --ssh-ip <ip>      Restrict SSH (port 22) strictly to this admin IP/CIDR.
  --allow-all-ssh    Permit rate-limited SSH from anywhere (default).
  --vpc-cidr <cidr>  Explicit Private VPC CIDR allowed on internal east-west ports
                     (defaults to 10.106.0.0/16 and 10.108.0.0/16; repeatable).
  --help, -h         Show this help message.

${BOLD}Examples:${NC}
  ./scripts/sync-cloudflare-ufw.sh --dry-run
  sudo ./scripts/sync-cloudflare-ufw.sh
  sudo ./scripts/sync-cloudflare-ufw.sh --ssh-ip 203.0.113.50
EOF
}

# Parse CLI arguments
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --ssh-ip)
      SSH_ADMIN_IP="$2"
      ALLOW_ALL_SSH=false
      shift 2
      ;;
    --allow-all-ssh)
      ALLOW_ALL_SSH=true
      shift
      ;;
    --vpc-cidr)
      CUSTOM_VPC_CIDRS+=("$2")
      shift 2
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      log_error "Unknown option: $1"
      usage
      exit 1
      ;;
  esac
done

# Privilege and Dependency Check
if [[ "$DRY_RUN" != "true" ]]; then
  if [[ $EUID -ne 0 ]]; then
    log_error "This script must be run as root or via sudo to modify UFW firewall rules."
    log_info "Try: sudo $0 $*"
    exit 1
  fi
  if ! command -v ufw >/dev/null 2>&1; then
    log_error "ufw command not found. Please install ufw: apt update && apt install -y ufw"
    exit 1
  fi
fi

if ! command -v curl >/dev/null 2>&1; then
  log_error "curl command not found. Please install curl: apt update && apt install -y curl"
  exit 1
fi

log_info "Fetching latest Cloudflare IPv4 CIDR blocks..."
CF_IPV4=()
if raw_v4=$(curl -s --connect-timeout 5 https://www.cloudflare.com/ips-v4); then
  while IFS= read -r line; do
    [[ -n "$line" ]] && CF_IPV4+=("$line")
  done <<< "$raw_v4"
fi

if [[ ${#CF_IPV4[@]} -eq 0 ]]; then
  log_warn "Failed to fetch live IPv4 from Cloudflare. Using fallback known CIDRs."
  CF_IPV4=("${FALLBACK_IPV4[@]}")
else
  log_success "Fetched ${#CF_IPV4[@]} IPv4 ranges from Cloudflare."
fi

log_info "Fetching latest Cloudflare IPv6 CIDR blocks..."
CF_IPV6=()
if raw_v6=$(curl -s --connect-timeout 5 https://www.cloudflare.com/ips-v6); then
  while IFS= read -r line; do
    [[ -n "$line" ]] && CF_IPV6+=("$line")
  done <<< "$raw_v6"
fi

if [[ ${#CF_IPV6[@]} -eq 0 ]]; then
  log_warn "Failed to fetch live IPv6 from Cloudflare. Using fallback known CIDRs."
  CF_IPV6=("${FALLBACK_IPV6[@]}")
else
  log_success "Fetched ${#CF_IPV6[@]} IPv6 ranges from Cloudflare."
fi

run_ufw() {
  if [[ "$DRY_RUN" == "true" ]]; then
    log_cmd "ufw $*"
  else
    ufw "$@"
  fi
}

log_info "Configuring UFW perimeter defense..."

# Set standard base defaults
run_ufw default deny incoming
run_ufw default allow outgoing

# Configure SSH Port 22
if [[ -n "$SSH_ADMIN_IP" ]]; then
  log_info "Permitting SSH (port 22) exclusively from ${SSH_ADMIN_IP}..."
  run_ufw allow proto tcp from "$SSH_ADMIN_IP" to any port 22 comment 'Admin SSH'
elif [[ "$ALLOW_ALL_SSH" == "true" ]]; then
  log_info "Permitting rate-limited SSH (port 22) from all IPs..."
  run_ufw limit 22/tcp comment 'Rate-limited SSH'
fi

# Permit encrypted Tailscale WireGuard Mesh interface (east-west Droplet B <-> Droplet A)
log_info "Permitting encrypted Tailscale WireGuard mesh traffic on tailscale0..."
run_ufw allow in on tailscale0 comment 'Tailscale WireGuard Mesh'

# Add Private VPC East-West Rules (gRPC, ClickHouse, Metrics Proxy, Dozzle Agent)
VPC_CIDRS=("${DEFAULT_VPC_CIDRS[@]}")
if [[ ${#CUSTOM_VPC_CIDRS[@]} -gt 0 ]]; then
  VPC_CIDRS=("${CUSTOM_VPC_CIDRS[@]}")
fi
log_info "Applying DigitalOcean Private VPC east-west rules (${VPC_CIDRS[*]})..."
for cidr in "${VPC_CIDRS[@]}"; do
  run_ufw allow proto tcp from "$cidr" to any port 80 comment 'Private VPC Gateway HTTP'
  run_ufw allow proto tcp from "$cidr" to any port 443 comment 'Private VPC Gateway HTTPS'
  run_ufw allow proto tcp from "$cidr" to any port 9080:9090 comment 'Private VPC gRPC'
  run_ufw allow proto tcp from "$cidr" to any port 9000 comment 'Private VPC Auth JWKS'
  run_ufw allow proto tcp from "$cidr" to any port 6379 comment 'Private VPC Kvrocks Streams'
  run_ufw allow proto tcp from "$cidr" to any port 8123 comment 'Private VPC ClickHouse'
  run_ufw allow proto tcp from "$cidr" to any port 9100 comment 'Private VPC Metrics Proxy'
  run_ufw allow proto tcp from "$cidr" to any port 7007 comment 'Private VPC Dozzle Agent'
done

# Add Cloudflare IPv4 Rules for 80 and 443
log_info "Applying Cloudflare IPv4 ingress rules (Ports 80 & 443)..."
for ip in "${CF_IPV4[@]}"; do
  run_ufw allow proto tcp from "$ip" to any port 80 comment 'Cloudflare IPv4'
  run_ufw allow proto tcp from "$ip" to any port 443 comment 'Cloudflare IPv4'
done

# Add Cloudflare IPv6 Rules for 80 and 443
log_info "Applying Cloudflare IPv6 ingress rules (Ports 80 & 443)..."
for ip in "${CF_IPV6[@]}"; do
  run_ufw allow proto tcp from "$ip" to any port 80 comment 'Cloudflare IPv6'
  run_ufw allow proto tcp from "$ip" to any port 443 comment 'Cloudflare IPv6'
done

# Enable & Reload UFW
if [[ "$DRY_RUN" == "true" ]]; then
  log_cmd "ufw --force enable"
  log_cmd "ufw reload"
  log_success "Dry run complete! All UFW rules simulated successfully."
else
  run_ufw --force enable
  run_ufw reload
  log_success "Cloudflare UFW perimeter defense successfully synchronized and active!"
fi
