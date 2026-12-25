#!/bin/bash

# Helper script to tail Android logcat logs for the Harborline mobile application.

# Find the first active adb device
DEVICE=$(adb devices | grep -E "(device|emulator-[0-9]+)\s+device" | head -n 1 | awk '{print $1}')

if [ -z "$DEVICE" ]; then
    echo "Error: No active Android emulator or device found. Make sure the emulator is running."
    exit 1
fi

echo "========================================================================="
echo " Tailing logcat for: social.harborline.mobile"
echo " Target Device:      $DEVICE"
echo "========================================================================="

# Try to find current process ID
PID=$(adb -s "$DEVICE" shell pidof social.harborline.mobile 2>/dev/null)
if [ -n "$PID" ]; then
    echo "Current Process ID:  $PID"
else
    echo "Status:              App is not currently running. Logcat will output once it starts."
fi
echo "========================================================================="
echo "Press Ctrl+C to exit."
echo ""

# Run adb logcat filtering by package name (available on Android 7.0 / API 24+)
exec adb -s "$DEVICE" logcat --package=social.harborline.mobile 
