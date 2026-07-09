#!/usr/bin/env bash

# Exit immediately if a command exits with a non-zero status
set -e

GITHUB_ORG="git@github.com:BeeHache"

# Array of all Alldare repositories
REPOS=(
    "alldare-parent"
    "alldare-common"
    "alldare-design-system"
    "alldare-auth"
    "alldare-comments"
    "alldare-feeds"
    "alldare-posts"
    "alldare-profiles"
    "alldare-media"
    "alldare-statistics"
    "alldare-infrastructure"
    "alldare-frontend"
    "alldare-mobile"
    "android-emulator"
)

echo "========================================="
echo "   Setting up Alldare Dev Workspace"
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

echo "========================================="
echo "      Workspace Setup Complete!"
echo "========================================="
