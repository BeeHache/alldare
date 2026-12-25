#!/usr/bin/env bash

# Exit immediately if a command exits with a non-zero status
set -e

# Source shared repository configuration
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "${SCRIPT_DIR}/scripts/repos.sh" ]; then
    source "${SCRIPT_DIR}/scripts/repos.sh"
else
    echo "Error: Shared configuration file 'scripts/repos.sh' not found."
    exit 1
fi

echo "========================================="
echo "   Setting up Harborline Dev Workspace"
echo "========================================="

# Loop and clone each repository if not already present
for repo in "${REPOS[@]}"; do
    if [ -d "$repo" ]; then
        echo "✓ Repository '$repo' already exists. Skipping."
    else
        echo "⬇️ Cloning $repo..."
        # We allow cloning to fail and continue if a private repo isn't published yet
        git clone "${GITHUB_ORG}/${repo}.git" || echo "⚠️ Warning: Failed to clone $repo. Make sure it exists on GitHub."
    fi
done

# Initialize development cryptographic keys if harborline-infrastructure exists
if [ -f "${SCRIPT_DIR}/harborline-infrastructure/scripts/generate-dev-keys.sh" ]; then
    echo "-----------------------------------------"
    "${SCRIPT_DIR}/harborline-infrastructure/scripts/generate-dev-keys.sh"
fi

# Initialize development TLS certificates if harborline-infrastructure exists
if [ -f "${SCRIPT_DIR}/harborline-infrastructure/scripts/generate-dev-certs.sh" ]; then
    echo "-----------------------------------------"
    "${SCRIPT_DIR}/harborline-infrastructure/scripts/generate-dev-certs.sh"
fi

# Install Git pre-push hooks to enforce Trunk-Based Development
if [ -f "${SCRIPT_DIR}/scripts/install-git-hooks.sh" ]; then
    echo "-----------------------------------------"
    "${SCRIPT_DIR}/scripts/install-git-hooks.sh"
fi

echo "========================================="
echo "      Workspace Setup Complete!"
echo "========================================="

