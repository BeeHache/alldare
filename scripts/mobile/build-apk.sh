#!/usr/bin/env bash

# Exit immediately if a command exits with a non-zero status
set -e

# Path configurations relative to script location
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "${SCRIPT_DIR}/../../setup-workspace.sh" ]]; then
  ROOT_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
else
  ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
fi
MOBILE_DIR="${ROOT_DIR}/harborline-mobile"

CLEAN_BUILD=false
if [ "$1" = "--clean" ]; then
    CLEAN_BUILD=true
    echo "=== Cleaning Gradle Configuration Cache ==="
    rm -rf "${MOBILE_DIR}/.gradle/configuration-cache"
fi

echo "=== Building the Android Application ==="
# Locate JDK 21
if [ -z "$JAVA_HOME" ]; then
    if [ -d "/usr/lib/jvm/java-21-openjdk-amd64" ]; then
        export JAVA_HOME="/usr/lib/jvm/java-21-openjdk-amd64"
    else
        echo "Warning: JAVA_HOME is not set and /usr/lib/jvm/java-21-openjdk-amd64 was not found."
        echo "Attempting to use system default Java..."
    fi
fi

cd "${MOBILE_DIR}"

if [ "$CLEAN_BUILD" = "true" ]; then
    echo "Executing clean build..."
    ./gradlew clean :androidApp:assembleDebug -Pbuildkonfig.flavor=local
else
    echo "Executing incremental build (fast)..."
    ./gradlew :androidApp:assembleDebug -Pbuildkonfig.flavor=local
fi

echo "=== Build Completed Successfully! ==="
