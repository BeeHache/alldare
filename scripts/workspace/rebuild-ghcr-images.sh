#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — GHCR Container Image Rebuild Orchestrator
# ==============================================================================
# Triggers GitHub Actions `workflow_dispatch` on `master` across downstream
# platform microservices and web SPAs so every GHCR `:latest` image compiles
# against the latest `harborline-common` and `harborline-common-stateful` artifacts.
#
# Usage:
#   ./scripts/rebuild-ghcr-images.sh [--java-only | --all] [--dry-run] [--help]
# ==============================================================================

set -Eeuo pipefail

if [[ -t 1 ]]; then
  GREEN=$'\033[0;32m'
  YELLOW=$'\033[1;33m'
  BLUE=$'\033[0;34m'
  CYAN=$'\033[0;36m'
  RED=$'\033[0;31m'
  BOLD=$'\033[1m'
  NC=$'\033[0m'
else
  GREEN='' YELLOW='' BLUE='' CYAN='' RED='' BOLD='' NC=''
fi

DRY_RUN=false
INCLUDE_UI=true

readonly JAVA_CONTAINER_REPOS=(
  "harborline-api"
  "harborline-admin-api"
  "harborline-admin"
  "harborline-auth"
  "harborline-posts"
  "harborline-feeds"
  "harborline-profiles"
  "harborline-comments"
  "harborline-media"
  "harborline-podcasts"
  "harborline-financial"
  "harborline-notifications"
  "harborline-statistics"
  "harborline-ads"
)

readonly UI_CONTAINER_REPOS=(
  "harborline-publisher"
  "harborline-web"
  "harborline-admin-ui"
)

usage() {
  cat <<EOF
${BOLD}Harborline GHCR Container Image Rebuild Orchestrator${NC}
Usage: ./scripts/rebuild-ghcr-images.sh [options]

${BOLD}Options:${NC}
  --java-only    Rebuild only the 14 Java microservice images (+ media-worker).
  --all          Rebuild Java microservices + Angular UI images (default).
  --dry-run      Preview workflow dispatch commands without triggering GitHub Actions.
  --help, -h     Show this help message.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --java-only)
      INCLUDE_UI=false
      shift
      ;;
    --all)
      INCLUDE_UI=true
      shift
      ;;
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      printf "${RED}[ERROR]${NC} Unknown option: %s\n" "$1" >&2
      usage
      exit 1
      ;;
  esac
done

TARGETS=("${JAVA_CONTAINER_REPOS[@]}")
if [[ "$INCLUDE_UI" == "true" ]]; then
  TARGETS+=("${UI_CONTAINER_REPOS[@]}")
fi

printf "\n${CYAN}${BOLD}===================================================================${NC}\n"
printf "${CYAN}${BOLD}  Harborline Platform — Dispatching GHCR Container Rebuilds (%d repos) ${NC}\n" "${#TARGETS[@]}"
printf "${CYAN}${BOLD}===================================================================${NC}\n\n"

FAILED=0
for repo in "${TARGETS[@]}"; do
  if [[ "$DRY_RUN" == "true" ]]; then
    printf "  ${CYAN}[DRY-RUN]${NC} gh -R BeeHache/%s workflow run ci.yml --ref master\n" "$repo"
  else
    printf "  ${BLUE}→${NC} Triggering ${BOLD}%s${NC} (master)... " "$repo"
    if gh -R "BeeHache/${repo}" workflow run ci.yml --ref master 2>/dev/null; then
      printf "${GREEN}dispatched${NC}\n"
    else
      printf "${RED}failed${NC}\n"
      FAILED=$((FAILED + 1))
    fi
  fi
done

echo ""
if [[ "$FAILED" -eq 0 ]]; then
  printf "${GREEN}${BOLD}✅ Dispatched GHCR container rebuild workflows across %d repositories.${NC}\n\n" "${#TARGETS[@]}"
  exit 0
else
  printf "${YELLOW}${BOLD}⚠ Completed with %d dispatch error(s).${NC}\n\n" "$FAILED"
  exit 1
fi
