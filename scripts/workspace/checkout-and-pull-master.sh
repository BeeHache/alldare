#!/usr/bin/env bash
# ==============================================================================
# Harborline Multi-Repository — Checkout and Pull Master Script
# Iterates across the parent workspace and all platform microservices/clients,
# checks out 'master', and fast-forward pulls the latest commits from origin.
# ==============================================================================

set -euo pipefail

# ANSI color codes
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  WORKSPACE_ROOT="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
else
  WORKSPACE_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd -P)"
fi

# Source shared repository definitions if present
if [ -f "${SCRIPT_DIR}/repos.sh" ]; then
  # shellcheck source=/dev/null
  source "${SCRIPT_DIR}/repos.sh"
else
  REPOS=()
fi

AUTO_STASH=false

show_help() {
  echo -e "${BOLD}Usage:${NC} $0 [options]"
  echo ""
  echo -e "${BOLD}Description:${NC}"
  echo -e "  Iterates across the Harborline parent repository and all sub-repositories,"
  echo -e "  checks out the 'master' branch, and fast-forward pulls from 'origin/master'."
  echo ""
  echo -e "${BOLD}Options:${NC}"
  echo -e "  --stash      Automatically stash unstaged/staged changes before checkout"
  echo -e "               and pop afterwards."
  echo -e "  -h, --help   Display this help message and exit."
}

# Parse command line flags
while [[ $# -gt 0 ]]; do
  case "$1" in
    --stash)
      AUTO_STASH=true
      shift
      ;;
    -h|--help)
      show_help
      exit 0
      ;;
    *)
      echo -e "${RED}Unknown argument:${NC} $1" >&2
      show_help
      exit 1
      ;;
  esac
done

# Collect all git repositories to process
TARGET_REPOS=(".")

if [ ${#REPOS[@]} -gt 0 ]; then
  for r in "${REPOS[@]}"; do
    TARGET_REPOS+=("$r")
  done
else
  # Fallback: scan any directory with a .git subdirectory
  while IFS= read -r -d '' git_dir; do
    repo_dir="$(dirname "$git_dir")"
    rel_path="${repo_dir#"${WORKSPACE_ROOT}"/}"
    if [ "$rel_path" != "." ]; then
      TARGET_REPOS+=("$rel_path")
    fi
  done < <(find "${WORKSPACE_ROOT}" -maxdepth 2 -type d -name ".git" -print0)
fi

echo -e "${BOLD}${BLUE}===================================================================${NC}"
echo -e "${BOLD}${BLUE}   Harborline Workspace: Checkout & Pull Master (${#TARGET_REPOS[@]} Repositories)   ${NC}"
echo -e "${BOLD}${BLUE}===================================================================${NC}"

TOTAL=0
SUCCESS=0
SKIPPED=0
FAILED=0
declare -a FAILED_REPOS=()
declare -a SKIPPED_REPOS=()

process_repo() {
  local repo="$1"
  local repo_path="${WORKSPACE_ROOT}/${repo}"
  local display_name="$repo"

  if [ "$repo" = "." ]; then
    display_name="harborline (parent coordination)"
    repo_path="${WORKSPACE_ROOT}"
  fi

  if [ ! -d "$repo_path/.git" ]; then
    return 0
  fi

  TOTAL=$((TOTAL + 1))
  echo -e "\n${BOLD}${CYAN}--> Processing [${display_name}]${NC}"

  # Check for working tree dirtiness
  local is_dirty=false
  if [ -n "$(git -C "$repo_path" status --porcelain 2>/dev/null)" ]; then
    is_dirty=true
  fi

  local stashed=false
  if [ "$is_dirty" = true ]; then
    if [ "$AUTO_STASH" = true ]; then
      echo -e "  ${YELLOW}ℹ Uncommitted changes detected. Auto-stashing...${NC}"
      git -C "$repo_path" stash push -u -m "Auto-stashed by checkout-and-pull-master.sh" >/dev/null 2>&1 || true
      stashed=true
    else
      echo -e "  ${YELLOW}⚠ Working tree has uncommitted modifications. Skipping checkout/pull.${NC}"
      echo -e "    ${YELLOW}(Use --stash to automatically stash changes before pulling)${NC}"
      SKIPPED=$((SKIPPED + 1))
      SKIPPED_REPOS+=("$display_name (dirty working tree)")
      return 0
    fi
  fi

  # Checkout master
  local current_branch
  current_branch="$(git -C "$repo_path" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "HEAD")"
  if [ "$current_branch" != "master" ]; then
    echo -e "  Checking out ${BOLD}master${NC} (was on: ${current_branch})..."
    if ! git -C "$repo_path" checkout master 2>/dev/null; then
      echo -e "  ${RED}✖ Failed to checkout master${NC}"
      FAILED=$((FAILED + 1))
      FAILED_REPOS+=("$display_name (checkout failed)")
      if [ "$stashed" = true ]; then git -C "$repo_path" stash pop >/dev/null 2>&1 || true; fi
      return 0
    fi
  else
    echo -e "  Already on ${BOLD}master${NC}"
  fi

  # Pull origin master
  echo -e "  Pulling origin master..."
  local pull_output
  if pull_output="$(git -C "$repo_path" pull --ff-only origin master 2>&1)"; then
    local commit_hash
    commit_hash="$(git -C "$repo_path" rev-parse --short HEAD)"
    if echo "$pull_output" | grep -q "Already up to date."; then
      echo -e "  ${GREEN}✓ Up to date (${commit_hash})${NC}"
    else
      echo -e "  ${GREEN}✓ Updated to commit ${commit_hash}${NC}"
    fi
    SUCCESS=$((SUCCESS + 1))
  else
    echo -e "  ${RED}✖ Pull failed:${NC}"
    echo "$pull_output" | sed 's/^/    /'
    FAILED=$((FAILED + 1))
    FAILED_REPOS+=("$display_name (pull failed)")
  fi

  # Pop stash if stashed
  if [ "$stashed" = true ]; then
    echo -e "  Restoring stashed changes..."
    git -C "$repo_path" stash pop >/dev/null 2>&1 || echo -e "  ${YELLOW}⚠ Stash pop had conflicts. Check stash list.${NC}"
  fi
}

for r in "${TARGET_REPOS[@]}"; do
  process_repo "$r"
done

echo -e "\n${BOLD}${BLUE}===================================================================${NC}"
echo -e "${BOLD}${BLUE}                         Summary Report                            ${NC}"
echo -e "${BOLD}${BLUE}===================================================================${NC}"
echo -e "  Total Repositories Processed : ${BOLD}${TOTAL}${NC}"
echo -e "  Successfully Up-To-Date      : ${GREEN}${BOLD}${SUCCESS}${NC}"

if [ ${SKIPPED} -gt 0 ]; then
  echo -e "  Skipped (Dirty Trees)        : ${YELLOW}${BOLD}${SKIPPED}${NC}"
  for item in "${SKIPPED_REPOS[@]}"; do
    echo -e "    ${YELLOW}• ${item}${NC}"
  done
fi

if [ ${FAILED} -gt 0 ]; then
  echo -e "  Failed                       : ${RED}${BOLD}${FAILED}${NC}"
  for item in "${FAILED_REPOS[@]}"; do
    echo -e "    ${RED}• ${item}${NC}"
  done
  exit 1
fi

echo -e "${BOLD}${GREEN}All repositories are synchronized with master!${NC}\n"
