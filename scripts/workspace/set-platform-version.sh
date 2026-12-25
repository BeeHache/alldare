#!/usr/bin/env bash
# ==============================================================================
# Harborline Platform — Maven Version Manager
# Governs the platform release version via the central ${revision} property in
# harborline-parent/pom.xml.
#
# Usage:
#   ./scripts/set-platform-version.sh              # Display current version
#   ./scripts/set-platform-version.sh <new_version> # Set new version and compile foundations
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
else
  ROOT_DIR="$(cd -- "${SCRIPT_DIR}/.." && pwd -P)"
fi
cd "$ROOT_DIR"

STATELESS_POM="harborline-parent/pom.xml"

if [ ! -f "$STATELESS_POM" ]; then
    echo "❌ Error: $STATELESS_POM not found from root directory." >&2
    exit 1
fi

get_current_version() {
    grep -E "<revision>[^<]+</revision>" "$STATELESS_POM" | head -n 1 | sed -E 's/.*<revision>([^<]+)<\/revision>.*/\1/'
}

CURRENT_VERSION="$(get_current_version)"

if [ $# -eq 0 ]; then
    echo "==================================================================="
    echo " Harborline Platform Version Status"
    echo "==================================================================="
    echo "  Current Platform Version (revision): ${CURRENT_VERSION}"
    echo "  Governing POM: ${STATELESS_POM}"
    echo ""
    echo "To update the platform version across all modules:"
    echo "  $0 <new_version>"
    echo "Example: $0 0.1.1"
    exit 0
fi

NEW_VERSION="$1"

# Validate Semantic Versioning format (e.g. 0.1.0, 1.0.0, 0.2.0-rc1)
SEMVER_REGEX="^[0-9]+\.[0-9]+\.[0-9]+(-[a-zA-Z0-9.]+)?$"
if [[ ! "$NEW_VERSION" =~ $SEMVER_REGEX ]]; then
    echo "❌ Error: Version '$NEW_VERSION' does not match Semantic Versioning format (X.Y.Z or X.Y.Z-prerelease)." >&2
    exit 1
fi

echo "==================================================================="
echo " Updating Harborline Platform Version: ${CURRENT_VERSION} -> ${NEW_VERSION}"
echo "==================================================================="

# Update <revision> in harborline-parent/pom.xml
sed -i -E "s|<revision>[^<]+</revision>|<revision>${NEW_VERSION}</revision>|g" "$STATELESS_POM"

echo "✓ Updated <revision>${NEW_VERSION}</revision> in ${STATELESS_POM}"

echo ""
echo "==================================================================="
echo " Compiling & Installing Maven Foundations with Version ${NEW_VERSION}"
echo "==================================================================="

echo "📦 1/4 Installing harborline-parent..."
mvn -f harborline-parent/pom.xml install -N -DskipTests -q

echo "📦 2/4 Installing harborline-parent-stateful..."
mvn -f harborline-parent-stateful/pom.xml install -N -DskipTests -q

echo "📦 3/4 Installing harborline-common..."
mvn -f harborline-common/pom.xml install -DskipTests -q

echo "📦 4/4 Installing harborline-common-stateful..."
mvn -f harborline-common-stateful/pom.xml install -DskipTests -q

echo ""
echo "==================================================================="
echo " ✅ Platform Version Successfully Set to ${NEW_VERSION}"
echo "==================================================================="
