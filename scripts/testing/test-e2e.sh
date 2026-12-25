#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Playwright E2E Browser Test Runner
#
# Executes headless Chromium and WebKit browser automation tests against local
# development stacks or remote staging environments.
# ==============================================================================

set -euo pipefail

# Determine script and root directories
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
elif [[ -f "${SCRIPT_DIR}/../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/.." && pwd -P)"
else
  ROOT_DIR="$(git rev-parse --show-toplevel 2>/dev/null || (cd -- "${SCRIPT_DIR}/../.." && pwd -P))"
fi

E2E_DIR="${ROOT_DIR}/tests/e2e"

# ANSI Colors
CLR_RESET="\033[0m"
CLR_RED="\033[0;31m"
CLR_GREEN="\033[0;32m"
CLR_YELLOW="\033[1;33m"
CLR_CYAN="\033[0;36m"
CLR_BOLD="\033[1m"

echo -e "\n${CLR_CYAN}${CLR_BOLD}===================================================================${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}  Harborline Platform — Playwright E2E Browser Automation Suite      ${CLR_RESET}"
echo -e "${CLR_CYAN}${CLR_BOLD}===================================================================${CLR_RESET}\n"

if [[ ! -d "$E2E_DIR" ]]; then
  echo -e "${CLR_RED}✖ Error: E2E directory not found at: ${E2E_DIR}${CLR_RESET}" >&2
  exit 1
fi

if ! command -v node &>/dev/null || ! command -v npm &>/dev/null; then
  echo -e "${CLR_RED}✖ Error: Node.js and npm must be installed to run E2E browser tests.${CLR_RESET}" >&2
  exit 1
fi

cd "$E2E_DIR"

# Ensure dependencies are installed
if [[ ! -d "node_modules" ]]; then
  echo -e "${CLR_YELLOW}ℹ Installing E2E testing dependencies...${CLR_RESET}"
  npm install
fi

# Ensure Playwright browsers are installed
if ! npx playwright --version &>/dev/null; then
  echo -e "${CLR_YELLOW}ℹ Installing Playwright browsers (Chromium & WebKit)...${CLR_RESET}"
  npx playwright install --with-deps chromium webkit
fi

TARGET_URL="${E2E_BASE_URL:-http://localhost:3000}"
echo -e "Target Environment URL: ${CLR_BOLD}${TARGET_URL}${CLR_RESET}"
echo -e "Executing test specs...\n"

# Run Playwright test suite with passed arguments
if npx playwright test "$@"; then
  echo -e "\n${CLR_GREEN}${CLR_BOLD}✅ SUCCESS: All Playwright E2E tests passed!${CLR_RESET}\n"
  exit 0
else
  EXIT_CODE=$?
  echo -e "\n${CLR_RED}${CLR_BOLD}✖ FAILURE: One or more Playwright E2E tests failed (exit code: ${EXIT_CODE}).${CLR_RESET}"
  echo -e "Inspect HTML report: ${CLR_BOLD}npx playwright show-report tests/e2e/playwright-report${CLR_RESET}\n"
  exit $EXIT_CODE
fi
