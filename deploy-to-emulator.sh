#!/usr/bin/env bash

# Exit immediately if a command exits with a non-zero status
set -e

# Path configurations relative to script location
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# 1. Build the APK
"${SCRIPT_DIR}/build-apk.sh"

# 2. Deploy the APK
"${SCRIPT_DIR}/deploy-apk.sh"
