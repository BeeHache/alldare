#!/usr/bin/env bash

# Exit immediately if a command exits with a non-zero status
set -e

# Path configurations relative to script location
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOBILE_DIR="${SCRIPT_DIR}/../alldare-mobile"
APK_PATH="${MOBILE_DIR}/androidApp/build/outputs/apk/debug/androidApp-debug.apk"
PACKAGE_NAME="online.alldare.mobile"

if [ ! -f "${APK_PATH}" ]; then
    echo "Error: APK not found at ${APK_PATH}"
    echo "Please build the APK first using ./build-apk.sh"
    exit 1
fi

echo "=== Finding Running Emulator/Device ==="
# Find emulator devices first, then fall back to any active device
DEVICE=$(adb devices | grep "emulator-" | head -n1 | cut -f1 || true)
if [ -z "$DEVICE" ]; then
    DEVICE=$(adb devices | grep -v "List of devices" | grep "device" | head -n1 | cut -f1 || true)
fi

if [ -z "$DEVICE" ]; then
    echo "No devices or emulators detected via ADB. Please start the emulator first using ./start-emulator.sh"
    exit 1
fi

echo "Targeting device: $DEVICE"

echo "=== Waiting for Emulator to Complete Boot ==="
adb -s "$DEVICE" wait-for-device

booted=""
while [ "$booted" != "1" ]; do
    booted=$(adb -s "$DEVICE" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')
    if [ "$booted" != "1" ]; then
        echo "Emulator is still booting... waiting 3 seconds"
        sleep 3
    fi
done
echo "Emulator is ready!"

echo "=== Installing APK ==="
adb -s "$DEVICE" install -r "${APK_PATH}"

echo "=== Launching the App ==="
adb -s "$DEVICE" shell monkey -p "${PACKAGE_NAME}" -c android.intent.category.LAUNCHER 1

echo "=== Attaching Logcat ==="
# Wait a brief moment for the app process to launch and get its PID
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
    # Clear logcat buffer first so we only see new logs
    adb -s "$DEVICE" logcat -c
    # Run logcat filtered by PID
    adb -s "$DEVICE" logcat --pid="$PID"
else
    echo "Warning: Could not detect running process for ${PACKAGE_NAME} to attach logcat."
fi
