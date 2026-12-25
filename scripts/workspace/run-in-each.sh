#!/usr/bin/env bash

# Color codes for pretty printing
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color
BOLD='\033[1m'

show_help() {
  echo -e "${BOLD}Usage:${NC} $0 [flags] <command...>"
  echo ""
  echo -e "${BOLD}Flags:${NC}"
  echo "  --fail-fast      Exit immediately if the command fails in any repository."
  echo "  --exclude=<list> Comma-separated list of repository directories to exclude."
  echo "  -h, --help       Show this help message."
  echo ""
  echo -e "${BOLD}Examples:${NC}"
  echo "  $0 git status"
  echo "  $0 --fail-fast mvn clean compile"
  echo "  $0 --exclude=harborline-mobile,harborline-web git pull"
}

# Parse flags
FAIL_FAST=false
EXCLUDE_LIST=""
COMMAND=()

while [[ $# -gt 0 ]]; do
  case $1 in
    --fail-fast)
      FAIL_FAST=true
      shift
      ;;
    --exclude=*)
      EXCLUDE_LIST="${1#*=}"
      shift
      ;;
    -h|--help)
      show_help
      exit 0
      ;;
    *)
      COMMAND+=("$1")
      shift
      ;;
  esac
done

if [ ${#COMMAND[@]} -eq 0 ]; then
  echo -e "${RED}Error: No command specified.${NC}"
  show_help
  exit 1
fi

# Discover subrepositories dynamically
discovered_repos=()

# 1. Add directories containing .git
while IFS= read -r line; do
  discovered_repos+=("$line")
done < <(find . -maxdepth 2 -name ".git" -not -path "./.git" -type d | sed 's|/\.git||' | sed 's|^\./||' | sort)

# 2. Add directories from repos.sh if they exist
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "${SCRIPT_DIR}/repos.sh" ]; then
  source "${SCRIPT_DIR}/repos.sh"
elif [ -f "${SCRIPT_DIR}/scripts/repos.sh" ]; then
  source "${SCRIPT_DIR}/scripts/repos.sh"
elif [ -f "./scripts/repos.sh" ]; then
  source "./scripts/repos.sh"
fi

if [ -n "${REPOS[*]}" ]; then
  for r in "${REPOS[@]}"; do
    if [ -d "$r" ] && [ "$r" != "." ]; then
      discovered_repos+=("$r")
    fi
  done
fi

# 3. Deduplicate and sort
if [ ${#discovered_repos[@]} -gt 0 ]; then
  discovered_repos=($(echo "${discovered_repos[@]}" | tr ' ' '\n' | sort -u))
fi

if [ ${#discovered_repos[@]} -eq 0 ]; then
  echo -e "${YELLOW}No repositories found.${NC}"
  exit 0
fi

# Convert comma-separated exclusions to an array/map check
is_excluded() {
  local repo="$1"
  if [ -n "$EXCLUDE_LIST" ]; then
    IFS=',' read -ra ADDR <<< "$EXCLUDE_LIST"
    for excl in "${ADDR[@]}"; do
      if [ "$excl" = "$repo" ]; then
        return 0 # True (is excluded)
      fi
    done
  fi
  return 1 # False (is not excluded)
}

success_repos=()
failed_repos=()
skipped_repos=()

start_time=$(date +%s)

for repo in "${discovered_repos[@]}"; do
  if is_excluded "$repo"; then
    skipped_repos+=("$repo")
    continue
  fi

  echo -e "\n${BOLD}${CYAN}=== Executing in: $repo ===${NC}"
  
  # Run command inside sub-shell
  (
    cd "$repo" || exit 1
    if [ ${#COMMAND[@]} -eq 1 ]; then
      eval "${COMMAND[0]}"
    else
      cmd_str=""
      for arg in "${COMMAND[@]}"; do
        cmd_str="$cmd_str $(printf %q "$arg")"
      done
      eval "$cmd_str"
    fi
  )
  
  status=$?
  if [ $status -eq 0 ]; then
    success_repos+=("$repo")
    echo -e "${GREEN}✓ Success${NC}"
  else
    failed_repos+=("$repo (exit code: $status)")
    echo -e "${RED}✗ Failed with exit code: $status${NC}"
    if [ "$FAIL_FAST" = true ]; then
      echo -e "\n${BOLD}${RED}Error: Command failed in $repo and --fail-fast is enabled. Terminating execution.${NC}"
      exit $status
    fi
  fi
done

end_time=$(date +%s)
duration=$((end_time - start_time))

echo -e "\n${BOLD}${BLUE}=======================================${NC}"
echo -e "${BOLD}${BLUE}           EXECUTION SUMMARY           ${NC}"
echo -e "${BOLD}${BLUE}=======================================${NC}"
echo -e "Command run: ${BOLD}${COMMAND[*]}${NC}"
echo -e "Total duration: ${BOLD}${duration}s${NC}"
echo ""

if [ ${#success_repos[@]} -gt 0 ]; then
  echo -e "${GREEN}${BOLD}Succeeded (${#success_repos[@]}):${NC}"
  for r in "${success_repos[@]}"; do
    echo -e "  - $r"
  done
fi

if [ ${#failed_repos[@]} -gt 0 ]; then
  echo -e "\n${RED}${BOLD}Failed (${#failed_repos[@]}):${NC}"
  for r in "${failed_repos[@]}"; do
    echo -e "  - $r"
  done
fi

if [ ${#skipped_repos[@]} -gt 0 ]; then
  echo -e "\n${YELLOW}${BOLD}Skipped (${#skipped_repos[@]}):${NC}"
  for r in "${skipped_repos[@]}"; do
    echo -e "  - $r"
  done
fi

echo -e "${BOLD}${BLUE}=======================================${NC}"

if [ ${#failed_repos[@]} -gt 0 ]; then
  exit 1
else
  exit 0
fi
