#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Cloudflare Podcast Edge Worker Deployer
# ==============================================================================
# Deploys the harborline-podcast-edge Cloudflare Worker (edge audio streaming,
# zero-transcode DAI stitching, and HMAC-signed IAB telemetry) and binds its
# EDGE_WORKER_HMAC_SECRET secret for staging or production.
#
# Usage:
#   ./scripts/cloud/deploy-cloudflare-worker.sh [--env staging|production] [--dry-run]
# ==============================================================================

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT_DIR="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
WORKER_DIR="${ROOT_DIR}/harborline-infrastructure/cloudflare/podcast-stream-worker"

if [[ -f "${ROOT_DIR}/.env.cloud" ]]; then
  set -a && source "${ROOT_DIR}/.env.cloud" && set +a
fi

TARGET_ENV="staging"
DRY_RUN=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --env)
      TARGET_ENV="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --help|-h)
      echo "Usage: $0 [--env staging|production] [--dry-run]"
      exit 0
      ;;
    *)
      echo "[ERROR] Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

if [[ "$TARGET_ENV" != "staging" && "$TARGET_ENV" != "production" ]]; then
  echo "[ERROR] --env must be 'staging' or 'production' (got: ${TARGET_ENV})" >&2
  exit 1
fi

if [[ ! -d "$WORKER_DIR" ]]; then
  echo "[ERROR] Worker directory not found: ${WORKER_DIR}" >&2
  exit 1
fi

if [[ -z "${CLOUDFLARE_API_TOKEN:-}" ]]; then
  echo "[ERROR] CLOUDFLARE_API_TOKEN must be set (e.g. in .env.cloud)" >&2
  exit 1
fi

if [[ -z "${CLOUDFLARE_ACCOUNT_ID:-}" ]]; then
  CLOUDFLARE_ACCOUNT_ID="$(curl -fsS -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" \
    "https://api.cloudflare.com/client/v4/accounts?per_page=1" 2>/dev/null | jq -r '.result[0].id // empty' || true)"
fi

if [[ -z "${CLOUDFLARE_ACCOUNT_ID:-}" ]]; then
  CLOUDFLARE_ACCOUNT_ID="$(curl -fsS -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" \
    "https://api.cloudflare.com/client/v4/zones?name=harborline.social" 2>/dev/null | jq -r '.result[0].account.id // empty' || true)"
fi

if [[ -z "${CLOUDFLARE_ACCOUNT_ID:-}" ]]; then
  echo "[ERROR] Could not resolve CLOUDFLARE_ACCOUNT_ID. Export CLOUDFLARE_ACCOUNT_ID or grant Account:Read on CLOUDFLARE_API_TOKEN." >&2
  exit 1
fi

if [[ -n "${CLOUDFLARE_API_TOKEN:-}" ]]; then
  workers_ok="$(curl -fsS -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" \
    "https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/workers/scripts" 2>/dev/null | jq -r '.success // false' || echo "false")"
  if [[ "$workers_ok" == "true" ]]; then
    export CLOUDFLARE_API_TOKEN
  else
    echo "[INFO] CLOUDFLARE_API_TOKEN lacks Workers Scripts permission; falling back to Wrangler OAuth session."
    unset CLOUDFLARE_API_TOKEN
  fi
fi
export CLOUDFLARE_ACCOUNT_ID

cd "$WORKER_DIR"
npm ci --silent
npm run typecheck
npm test

if [[ "$DRY_RUN" == "true" ]]; then
  echo "[DRY-RUN] npx wrangler deploy --env ${TARGET_ENV} --dry-run"
  npx wrangler deploy --env "$TARGET_ENV" --dry-run
  exit 0
fi

npx wrangler deploy --env "$TARGET_ENV"

if [[ -n "${EDGE_WORKER_HMAC_SECRET:-}" ]]; then
  printf '%s' "$EDGE_WORKER_HMAC_SECRET" | npx wrangler secret put EDGE_WORKER_HMAC_SECRET --env "$TARGET_ENV"
  echo "[SUCCESS] Bound EDGE_WORKER_HMAC_SECRET on Cloudflare Worker (${TARGET_ENV})."
else
  echo "[WARN] EDGE_WORKER_HMAC_SECRET not set in environment; skipping secret upload."
fi
