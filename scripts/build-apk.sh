#!/usr/bin/env bash

# Exit immediately if a command exits with a non-zero status
set -e

# cleanup config cache before building
rm -rf alldare-mobile/.gradle/configuration-cache

# Path configurations relative to script location
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOBILE_DIR="${SCRIPT_DIR}/../alldare-mobile"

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
./gradlew clean :androidApp:assembleDebug -Pbuildkonfig.flavor=local

echo "=== Build Completed Successfully! ==="
