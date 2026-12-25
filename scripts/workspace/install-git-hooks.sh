#!/usr/bin/env bash
# ==============================================================================
# Install Harborline Git Hooks across all workspace repositories
# ==============================================================================

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
else
  ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
fi
HOOK_SRC="${ROOT_DIR}/.githooks/pre-push"

if [ ! -f "$HOOK_SRC" ]; then
    echo "❌ Error: Hook source '$HOOK_SRC' not found."
    exit 1
fi

chmod +x "$HOOK_SRC"

echo "================================================="
echo "   Installing Harborline Pre-Push Hooks"
echo "================================================="

# 1. Install in root parent repository
echo "📦 Configuring parent repository..."
mkdir -p "${ROOT_DIR}/.git/hooks"
cp "$HOOK_SRC" "${ROOT_DIR}/.git/hooks/pre-push"
chmod +x "${ROOT_DIR}/.git/hooks/pre-push"
git config core.hooksPath .githooks
echo "  ✓ Installed in root (core.hooksPath = .githooks)"

# 2. Install across all child repositories
if [ -f "${ROOT_DIR}/scripts/workspace/repos.sh" ]; then
    source "${ROOT_DIR}/scripts/workspace/repos.sh"
elif [ -f "${ROOT_DIR}/scripts/repos.sh" ]; then
    source "${ROOT_DIR}/scripts/repos.sh"
fi

if [ ${#REPOS[@]} -gt 0 ]; then
    for repo in "${REPOS[@]}"; do
        REPO_DIR="${ROOT_DIR}/${repo}"
        if [ -d "${REPO_DIR}/.git" ]; then
            mkdir -p "${REPO_DIR}/.git/hooks"
            cp "$HOOK_SRC" "${REPO_DIR}/.git/hooks/pre-push"
            chmod +x "${REPO_DIR}/.git/hooks/pre-push"
            echo "  ✓ Installed in ${repo}"
        fi
    done
fi

echo "================================================="
echo "✅ Git pre-push hook installed across all repos!"
echo "   Direct pushes to 'master' are now blocked."
echo "================================================="
