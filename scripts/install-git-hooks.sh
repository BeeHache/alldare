#!/usr/bin/env bash
# ==============================================================================
# Install Alldare Git Hooks across all workspace repositories
# ==============================================================================

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK_SRC="${SCRIPT_DIR}/.githooks/pre-push"

if [ ! -f "$HOOK_SRC" ]; then
    echo "❌ Error: Hook source '$HOOK_SRC' not found."
    exit 1
fi

chmod +x "$HOOK_SRC"

echo "================================================="
echo "   Installing Alldare Pre-Push Hooks"
echo "================================================="

# 1. Install in root parent repository
echo "📦 Configuring parent repository..."
mkdir -p "${SCRIPT_DIR}/.git/hooks"
cp "$HOOK_SRC" "${SCRIPT_DIR}/.git/hooks/pre-push"
chmod +x "${SCRIPT_DIR}/.git/hooks/pre-push"
git config core.hooksPath .githooks
echo "  ✓ Installed in root (core.hooksPath = .githooks)"

# 2. Install across all child repositories
if [ -f "${SCRIPT_DIR}/scripts/repos.sh" ]; then
    source "${SCRIPT_DIR}/scripts/repos.sh"
    
    for repo in "${REPOS[@]}"; do
        REPO_DIR="${SCRIPT_DIR}/${repo}"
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
