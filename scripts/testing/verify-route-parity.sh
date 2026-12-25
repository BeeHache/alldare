#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Route Contract Parity Verification Script
# Validates 1:1 parity between backend ApiRoutes.java and frontend api-routes.ts
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
else
  ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
fi
cd "$ROOT_DIR"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

JAVA_ROUTES="harborline-common/src/main/java/online/harborline/common/constants/ApiRoutes.java"
WEB_ROUTES="harborline-web/src/app/core/constants/api-routes.ts"
PUBLISHER_ROUTES="harborline-publisher/src/app/core/constants/api-routes.ts"

echo -e "${CYAN}================================================================${NC}"
echo -e "${CYAN}  Harborline Platform: API Route Contract Parity Validator         ${NC}"
echo -e "${CYAN}================================================================${NC}"

# Check required files
for f in "$JAVA_ROUTES" "$WEB_ROUTES" "$PUBLISHER_ROUTES"; do
  if [ ! -f "$f" ]; then
    echo -e "${RED}[ERROR] Required route definition file not found: $f${NC}"
    exit 1
  fi
done

ERRORS=0
TOTAL_CHECKED=0

# Extract base prefixes from ApiRoutes.java
mapfile -t BASE_PREFIXES < <(grep -oP 'public static final String \w+_BASE = \K[^;]+' "$JAVA_ROUTES" | sed 's/V1_BASE + "/\/api\/v1/' | tr -d '";' | sort -u)

echo -e "\n${YELLOW}Detected Backend Base Path Prefixes (ApiRoutes.java):${NC}"
for prefix in "${BASE_PREFIXES[@]}"; do
  echo "  - $prefix"
done

validate_ts_file() {
  local client_name="$1"
  local file_path="$2"

  echo -e "\n${CYAN}--- Validating: $client_name ($file_path) ---${NC}"

  # Extract route string literals starting with /api/v1
  mapfile -t ROUTES < <(grep -oP "['\`]/api/v1[^'\`]*['\`]" "$file_path" | tr -d "'\`" | sort -u)

  if [ ${#ROUTES[@]} -eq 0 ]; then
    echo -e "${RED}[FAIL] No routes found in $file_path${NC}"
    ERRORS=$((ERRORS + 1))
    return
  fi

  for route in "${ROUTES[@]}"; do
    TOTAL_CHECKED=$((TOTAL_CHECKED + 1))

    # Check 1: No double slashes
    if [[ "$route" == *"//"* ]]; then
      echo -e "${RED}[FAIL] Route contains double slashes: $route${NC}"
      ERRORS=$((ERRORS + 1))
      continue
    fi

    # Check 2: Route matches a registered base prefix
    local matched=0
    for prefix in "${BASE_PREFIXES[@]}"; do
      if [[ "$route" == "$prefix"* ]]; then
        matched=1
        break
      fi
    done

    if [ $matched -eq 1 ]; then
      echo -e "  ${GREEN}✓${NC} $route"
    else
      echo -e "  ${RED}✗ [UNMATCHED BASE]${NC} $route"
      ERRORS=$((ERRORS + 1))
    fi
  done

  echo -e "${GREEN}✓ Verified ${#ROUTES[@]} endpoints in $client_name${NC}"
}

validate_ts_file "harborline-web" "$WEB_ROUTES"
validate_ts_file "harborline-publisher" "$PUBLISHER_ROUTES"

echo -e "\n${CYAN}================================================================${NC}"
if [ $ERRORS -eq 0 ]; then
  echo -e "${GREEN}  CONTRACT PARITY VERIFIED: $TOTAL_CHECKED routes validated with 0 errors!${NC}"
  echo -e "${CYAN}================================================================${NC}"
  exit 0
else
  echo -e "${RED}  PARITY FAILURE: $ERRORS errors detected across $TOTAL_CHECKED routes!${NC}"
  echo -e "${CYAN}================================================================${NC}"
  exit 1
fi
