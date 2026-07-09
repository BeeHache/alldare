#!/usr/bin/env bash

# Source shared repository configuration
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "${SCRIPT_DIR}/repos.sh" ]; then
    source "${SCRIPT_DIR}/repos.sh"
else
    echo "Error: Shared configuration file 'repos.sh' not found."
    exit 1
fi

# Check if command is provided
if [ $# -eq 0 ]; then
    echo "Usage: $0 <command>"
    echo "Example: $0 git status"
    exit 1
fi

COMMAND="$@"
FAILED_REPOS=()

# The script is run from inside scripts/ directory, so subdirectories are parent to scripts/
PARENT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

echo "========================================="
echo "Executing: '$COMMAND' in all repositories"
echo "========================================="

for repo in "${REPOS[@]}"; do
    REPO_DIR="${PARENT_DIR}/${repo}"
    if [ -d "$REPO_DIR" ]; then
        echo ""
        echo "-----------------------------------------"
        echo "📂 Repository: $repo"
        echo "-----------------------------------------"
        # Run command in a subshell so directory changes don't affect parent shell
        (
            cd "$REPO_DIR"
            eval "$COMMAND"
        )
        STATUS=$?
        if [ $STATUS -ne 0 ]; then
            echo "❌ Command failed in $repo with exit code $STATUS"
            FAILED_REPOS+=("$repo")
        else
            echo "✓ Success"
        fi
    else
        echo "✓ Repository '$repo' directory not found. Skipping."
    fi
done

echo ""
echo "========================================="
if [ ${#FAILED_REPOS[@]} -ne 0 ]; then
    echo "❌ Execution completed with failures in:"
    for repo in "${FAILED_REPOS[@]}"; do
        echo "  - $repo"
    done
    exit 1
else
    echo "🎉 Execution completed successfully in all repositories!"
    exit 0
fi
