#!/usr/bin/env bash

# Exit immediately if a command exits with a non-zero status
set -e

# 1. Locate Android SDK
if [ -z "$ANDROID_HOME" ] && [ -n "$ANDROID_SDK_ROOT" ]; then
    export ANDROID_HOME="$ANDROID_SDK_ROOT"
fi

if [ -z "$ANDROID_HOME" ]; then
    # Try common default locations
    DEFAULT_PATHS=(
        "$HOME/Android/Sdk"
        "/usr/lib/android-sdk"
        "/opt/android-sdk"
    )
    for path in "${DEFAULT_PATHS[@]}"; do
        if [ -d "$path" ]; then
            export ANDROID_HOME="$path"
            break
        fi
    done
fi

if [ -z "$ANDROID_HOME" ]; then
    # Last ditch attempt: check if emulator is in PATH
    if command -v emulator >/dev/null 2>&1; then
        EMULATOR_BIN="emulator"
    else
        echo "Error: ANDROID_HOME is not set and Android SDK could not be found at standard locations."
        echo "Please set ANDROID_HOME to your Android SDK installation directory."
        exit 1
    fi
else
    # Prefer emulator from emulator subdirectory as per Google recommendations
    if [ -x "$ANDROID_HOME/emulator/emulator" ]; then
        EMULATOR_BIN="$ANDROID_HOME/emulator/emulator"
    elif command -v emulator >/dev/null 2>&1; then
        EMULATOR_BIN="emulator"
    else
        echo "Error: Could not find 'emulator' binary in \$ANDROID_HOME/emulator/ or PATH."
        exit 1
    fi
fi

# 2. Get available AVDs
if [ -n "$EMULATOR_BIN" ] && [ "$EMULATOR_BIN" != "emulator" ]; then
    # Temporarily prepend the emulator directory to PATH to ensure it can find related tools
    export PATH="$(dirname "$EMULATOR_BIN"):$PATH"
fi

AVD_LIST=($($EMULATOR_BIN -list-avds 2>/dev/null || true))

if [ ${#AVD_LIST[@]} -eq 0 ]; then
    echo "Error: No Android Virtual Devices (AVDs) found."
    echo "Please create an AVD using Android Studio or the avdmanager tool."
    echo "Example command:"
    echo "  sdkmanager \"system-images;android-34;google_apis;x86_64\""
    echo "  avdmanager create avd -n test -k \"system-images;android-34;google_apis;x86_64\" --device \"pixel_5\""
    exit 1
fi

# 3. Determine which AVD to run
AVD_NAME=""
if [ -n "$1" ]; then
    AVD_NAME="$1"
    # Check if specified AVD exists
    exists=false
    for avd in "${AVD_LIST[@]}"; do
        if [ "$avd" = "$AVD_NAME" ]; then
            exists=true
            break
        fi
    done
    if [ "$exists" = "false" ]; then
        echo "Error: Specified AVD '$AVD_NAME' does not exist."
        echo "Available AVDs:"
        for avd in "${AVD_LIST[@]}"; do
            echo "  - $avd"
        done
        exit 1
    fi
else
    # Default selection logic
    # 1. Prefer "test" if it exists (for compatibility with the old setup)
    for avd in "${AVD_LIST[@]}"; do
        if [ "$avd" = "test" ]; then
            AVD_NAME="test"
            break
        fi
    done
    
    # 2. Fall back to the first available AVD
    if [ -z "$AVD_NAME" ]; then
        AVD_NAME="${AVD_LIST[0]}"
    fi
fi

echo "=== Starting Android Emulator with AVD: $AVD_NAME ==="
LOG_FILE="/tmp/android-emulator-$AVD_NAME.log"
echo "Logs will be written to: $LOG_FILE"

# Enable local DNS container resolution by default (127.0.0.1:53)
DNS_FLAG="-dns-server 127.0.0.1"

# Check if the local DNS container is running, print a warning if missing
if ! ss -uln | grep -q "127.0.0.1:53" >/dev/null 2>&1 && ! docker ps --filter "name=harborline-dns" --filter "status=running" --format "{{.Names}}" | grep -q "harborline-dns" >/dev/null 2>&1; then
    echo "Warning: Local DNS container not detected on 127.0.0.1:53. Enabling local development resolution by default, but internet inside the emulator might be limited until you start the docker services."
else
    echo "Local DNS container detected on 127.0.0.1:53. Enabling local development domain resolution (*.harborline)."
fi



# Disable DRI3 and MITSHM to prevent host Mesa graphics driver crashes with Intel integrated GPUs
export LIBGL_DRI3_DISABLE=1
export QT_X11_NO_MITSHM=1

nohup "$EMULATOR_BIN" -avd "$AVD_NAME" \
    -no-audio \
    -no-boot-anim \
    -memory 3072 \
    -cores 4 \
    -partition-size 4096 \
    -gpu auto \
    -no-snapshot-load $DNS_FLAG > "$LOG_FILE" 2>&1 &

echo "Emulator started in background (PID: $!)."
echo "Waiting a few seconds to check if it launched successfully..."
sleep 3

if ps -p $! > /dev/null; then
    echo "Emulator is running."
else
    echo "Warning: Emulator process seems to have exited. Check logs at $LOG_FILE:"
    tail -n 10 "$LOG_FILE"
    exit 1
fi
