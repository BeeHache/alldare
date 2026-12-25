#!/usr/bin/env bash
# Shared DigitalOcean Managed PostgreSQL discovery and .env DSN injection helpers.

get_managed_db_cluster_id() {
  if [[ "${DRY_RUN:-false}" == "true" ]]; then
    echo "mock-cluster-id-harborline-postgres-prod"
    return 0
  fi
  local cluster_id
  cluster_id=$(doctl databases list --format ID,Name --no-header 2>/dev/null \
    | awk '$2 ~ /harborline-postgres/ {print $1}' | head -n 1 || true)
  if [[ -z "$cluster_id" ]]; then
    cluster_id=$(doctl databases list --format ID --no-header 2>/dev/null | head -n 1 || true)
  fi
  echo "$cluster_id"
}

get_managed_db_private_uri() {
  if [[ "${DRY_RUN:-false}" == "true" ]]; then
    echo "postgresql://mock@private-harborline-postgres-prod:25060/defaultdb?sslmode=require"
    return 0
  fi
  local cluster_id
  cluster_id=$(get_managed_db_cluster_id)
  if [[ -z "$cluster_id" ]]; then
    return 0
  fi
  doctl databases get "$cluster_id" -o json 2>/dev/null \
    | jq -r '.[0].private_connection.uri // empty' 2>/dev/null || true
}

inject_postgres_exporter_dsn() {
  local public_ip="$1"
  local ssh_user="${2:-${SSH_USER:-root}}"
  local dsn="${POSTGRES_EXPORTER_DSN:-}"
  if [[ -z "$dsn" ]]; then
    dsn=$(get_managed_db_private_uri)
  fi
  if [[ -z "$dsn" ]]; then
    log_warn "Could not resolve Managed PostgreSQL private URI; skipping POSTGRES_EXPORTER_DSN injection."
    return 0
  fi
  log_info "Injecting live DO Managed PostgreSQL private DSN into droplet-a-core/.env..."
  if printf '%s\n' "$dsn" | ssh -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR "${ssh_user}@${public_ip}" '
    set -euo pipefail
    IFS= read -r dsn_val
    ENV_FILE="/opt/harborline/harborline-infrastructure/droplet-a-core/.env"
    if [[ -f "$ENV_FILE" ]]; then
      grep -v "^POSTGRES_EXPORTER_DSN=" "$ENV_FILE" > "${ENV_FILE}.tmp" || true
      printf "POSTGRES_EXPORTER_DSN=%s\n" "$dsn_val" >> "${ENV_FILE}.tmp"
      mv "${ENV_FILE}.tmp" "$ENV_FILE"
    fi
  '; then
    log_success "Injected POSTGRES_EXPORTER_DSN into droplet-a-core/.env."
  else
    log_warn "Failed to inject POSTGRES_EXPORTER_DSN into droplet-a-core/.env."
  fi
}
