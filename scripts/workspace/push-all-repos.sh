#!/usr/bin/env bash

# Exit immediately if a command exits with a non-zero status
set -e

# Source shared repository configuration
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
else
  ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
fi
cd "$ROOT_DIR"

if [ -f "${SCRIPT_DIR}/repos.sh" ]; then
    source "${SCRIPT_DIR}/repos.sh"
elif [ -f "${ROOT_DIR}/scripts/workspace/repos.sh" ]; then
    source "${ROOT_DIR}/scripts/workspace/repos.sh"
elif [ -f "${ROOT_DIR}/scripts/repos.sh" ]; then
    source "${ROOT_DIR}/scripts/repos.sh"
else
    echo "Error: Shared configuration file 'repos.sh' not found."
    exit 1
fi

echo "========================================="
echo "   Pushing all repositories to origin"
echo "========================================="

# 1. Push the main coordination directory (harborline root repo)
if [ -d ".git" ]; then
    MAIN_BRANCH=$(git rev-parse --abbrev-ref HEAD)
    echo "Pushing main directory (harborline) [branch: $MAIN_BRANCH]..."
    git push origin "$MAIN_BRANCH" || echo "⚠️ Warning: Failed to push main directory (harborline)."
fi

# 2. Push each subdirectory repository
for repo in "${REPOS[@]}"; do
    if [ -d "$repo" ]; then
        if [ -d "$repo/.git" ]; then
            SUB_BRANCH=$(git -C "$repo" rev-parse --abbrev-ref HEAD)
            echo "Pushing $repo [branch: $SUB_BRANCH]..."
            git -C "$repo" push origin "$SUB_BRANCH" || echo "⚠️ Warning: Failed to push $repo."
        else
            echo "✓ $repo does not have a separate git repository. Skipping."
        fi
    fi
done

echo "========================================="
echo "      All pushes completed!"
echo "========================================="
