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
APK_PATH="${MOBILE_DIR}/androidApp/build/outputs/apk/debug/androidApp-debug.apk"
PACKAGE_NAME="social.harborline.mobile"

NO_LOGCAT=false
TARGET_PARAM=""

for arg in "$@"; do
    if [ "$arg" = "--no-logcat" ]; then
        NO_LOGCAT=true
    elif [ -z "$TARGET_PARAM" ]; then
        TARGET_PARAM="$arg"
    fi
done

if [ ! -f "${APK_PATH}" ]; then
    echo "Error: APK not found at ${APK_PATH}"
    echo "Please build the APK first using ./scripts/build-apk.sh"
    exit 1
fi

echo "=== Finding Target Device ==="
DEVICE=""

if [ -n "$TARGET_PARAM" ]; then
    DEVICE="$TARGET_PARAM"
elif [ -n "$EMULATOR_HOST" ]; then
    DEVICE="$EMULATOR_HOST"
else
    # Find emulator devices first, then fall back to any active device
    DEVICE=$(adb devices | grep "emulator-" | head -n1 | cut -f1 || true)
    if [ -z "$DEVICE" ]; then
        DEVICE=$(adb devices | grep -v "List of devices" | grep "device" | head -n1 | cut -f1 || true)
    fi
fi

if [ -z "$DEVICE" ]; then
    echo "No devices or emulators detected via ADB. Please start the emulator first using ./scripts/start-emulator.sh"
    exit 1
fi

echo "Targeting device: $DEVICE"

echo "=== Waiting for Device to Complete Boot ==="
adb -s "$DEVICE" wait-for-device

booted=""
while [ "$booted" != "1" ]; do
    booted=$(adb -s "$DEVICE" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')
    if [ "$booted" != "1" ]; then
        echo "Device is still booting... waiting 3 seconds"
        sleep 3
    fi
done
echo "Device is ready!"

echo "=== Installing APK ==="
adb -s "$DEVICE" install -r -t -d "${APK_PATH}"

echo "=== Launching the App ==="
adb -s "$DEVICE" shell monkey -p "${PACKAGE_NAME}" -c android.intent.category.LAUNCHER 1

if [ "$NO_LOGCAT" = "true" ]; then
    echo "=== Deployment Completed Successfully (Logcat Skipped) ==="
    exit 0
fi

echo "=== Attaching Logcat ==="
PID=""
for i in {1..10}; do
    PID=$(adb -s "$DEVICE" shell pidof -s "${PACKAGE_NAME}" 2>/dev/null | tr -d '\r\n')
    if [ -n "$PID" ]; then
        break
    fi
    sleep 0.5
done

if [ -n "$PID" ]; then
    echo "Attaching logcat for process PID: $PID..."
    adb -s "$DEVICE" logcat -c
    adb -s "$DEVICE" logcat --pid="$PID"
else
    echo "Warning: Could not detect running process for ${PACKAGE_NAME} to attach logcat."
fi
