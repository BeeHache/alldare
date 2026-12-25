#!/usr/bin/env bash

# Exit immediately if a command exits with a non-zero status
set -e

# Source shared repository configuration
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "${SCRIPT_DIR}/repos.sh" ]; then
    source "${SCRIPT_DIR}/repos.sh"
else
    echo "Error: Shared configuration file 'repos.sh' not found."
    exit 1
fi

# Check if commit message is provided
if [ $# -eq 0 ]; then
    echo "Usage: $0 <commit-message>"
    echo "Example: $0 \"chore: align configuration properties\""
    exit 1
fi

COMMIT_MSG="$1"
COMMITTED_REPOS=()

# The script is run from inside scripts/ directory, so subdirectories are parent to scripts/
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  PARENT_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
else
  PARENT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
fi

echo "========================================="
echo "Committing modified files in all repositories"
echo "Commit Message: '$COMMIT_MSG'"
echo "========================================="

# 1. Commit modified changes in subdirectories
for repo in "${REPOS[@]}"; do
    REPO_DIR="${PARENT_DIR}/${repo}"
    if [ -d "$REPO_DIR" ]; then
        if [ -d "$REPO_DIR/.git" ]; then
            # Check if there are modified tracked files or staged files
            if ! git -C "$REPO_DIR" diff --quiet || ! git -C "$REPO_DIR" diff --cached --quiet; then
                echo ""
                echo "-----------------------------------------"
                echo "📂 Repository: $repo"
                echo "-----------------------------------------"
                git -C "$REPO_DIR" commit -a -m "$COMMIT_MSG"
                echo "✓ Committed modified files."
                COMMITTED_REPOS+=("$repo")
            fi
        fi
    fi
done

# 2. Commit modified changes in root repository
if [ -d "$PARENT_DIR/.git" ]; then
    if ! git -C "$PARENT_DIR" diff --quiet || ! git -C "$PARENT_DIR" diff --cached --quiet; then
        echo ""
        echo "-----------------------------------------"
        echo "📂 Repository: root (harborline)"
        echo "-----------------------------------------"
        git -C "$PARENT_DIR" commit -a -m "$COMMIT_MSG"
        echo "✓ Committed modified files."
        COMMITTED_REPOS+=("root")
    fi
fi

echo ""
echo "========================================="
if [ ${#COMMITTED_REPOS[@]} -eq 0 ]; then
    echo "ℹ️ No modified files found to commit."
else
    echo "🎉 Successfully committed modified files in:"
    for repo in "${COMMITTED_REPOS[@]}"; do
        echo "  - $repo"
    done
fi
echo "========================================="
