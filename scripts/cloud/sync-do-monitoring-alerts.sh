#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — DigitalOcean Host Monitoring Alert Policy Synchronizer
# ==============================================================================
# Idempotently ensures out-of-band DigitalOcean Cloud Alert Policies (powered by
# do-agent / --enable-monitoring) exist for tagged Harborline Droplets so Host RAM,
# Disk, and CPU paging continues even if Docker or Droplet B is unreachable.
#
# Usage:
#   ./scripts/cloud/sync-do-monitoring-alerts.sh [--tag <tag>] [--email <email>] [--dry-run]
# ==============================================================================

set -Eeuo pipefail

TARGET_TAG="${DO_ALERT_TAG:-production}"
ALERT_EMAIL="${DO_ALERT_EMAIL:-}"
SLACK_WEBHOOK_URL="${SLACK_WEBHOOK_URL:-}"
SLACK_CHANNEL="${DO_ALERT_SLACK_CHANNEL:-alerts-critical}"
DRY_RUN=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --tag)
      TARGET_TAG="$2"
      shift 2
      ;;
    --email)
      ALERT_EMAIL="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --help|-h)
      echo "Usage: $0 [--tag <tag>] [--email <email>] [--dry-run]"
      exit 0
      ;;
    *)
      echo "[ERROR] Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

if ! command -v doctl >/dev/null 2>&1; then
  echo "[ERROR] doctl CLI is required to synchronize DigitalOcean monitoring alerts." >&2
  exit 1
fi

if [[ -z "$ALERT_EMAIL" && "$DRY_RUN" != "true" ]]; then
  ALERT_EMAIL="$(doctl account get --format Email --no-header 2>/dev/null | tr -d '[:space:]' || true)"
fi

if [[ -z "$ALERT_EMAIL" && "$DRY_RUN" != "true" ]]; then
  echo "[ERROR] Could not resolve alert email from DO_ALERT_EMAIL or 'doctl account get'." >&2
  exit 1
fi

EXISTING_JSON="[]"
if [[ "$DRY_RUN" != "true" ]]; then
  EXISTING_JSON="$(doctl monitoring alert list --output json 2>/dev/null || echo '[]')"
fi

ensure_policy() {
  local description="$1"
  local metric_type="$2"
  local threshold="$3"
  local window="$4"

  if [[ "$DRY_RUN" == "true" ]]; then
    echo "[DRY-RUN] doctl monitoring alert create --description \"${description}\" --type \"${metric_type}\" --compare GreaterThan --value ${threshold} --window ${window} --tags \"${TARGET_TAG}\" --emails \"${ALERT_EMAIL:-ops@harborline.social}\" --enabled"
    return 0
  fi

  local existing_uuid
  existing_uuid="$(echo "$EXISTING_JSON" | jq -r --arg desc "$description" --arg tag "$TARGET_TAG" '
    .[] | select(.description == $desc and ((.tags // []) | index($tag) != null)) | .uuid
  ' | head -n 1)"

  if [[ -n "$existing_uuid" && "$existing_uuid" != "null" ]]; then
    echo "[OK] Alert policy already active (${existing_uuid}): ${description} [tag=${TARGET_TAG}]"
    return 0
  fi

  local args=(
    monitoring alert create
    --description "$description"
    --type "$metric_type"
    --compare GreaterThan
    --value "$threshold"
    --window "$window"
    --tags "$TARGET_TAG"
    --emails "$ALERT_EMAIL"
    --enabled
  )

  if [[ -n "$SLACK_WEBHOOK_URL" && -n "$SLACK_CHANNEL" ]]; then
    args+=(--slack-urls "$SLACK_WEBHOOK_URL" --slack-channels "$SLACK_CHANNEL")
  fi

  doctl "${args[@]}" >/dev/null
  echo "[CREATED] Alert policy provisioned: ${description} (${metric_type} > ${threshold}% for ${window}, tag=${TARGET_TAG})"
}

ensure_policy "Harborline [${TARGET_TAG}] Host Memory > 85%" "v1/insights/droplet/memory_utilization_percent" 85 "5m"
ensure_policy "Harborline [${TARGET_TAG}] Host Disk > 85%" "v1/insights/droplet/disk_utilization_percent" 85 "10m"
ensure_policy "Harborline [${TARGET_TAG}] Host CPU > 90%" "v1/insights/droplet/cpu" 90 "5m"
