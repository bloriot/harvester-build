#!/bin/bash
# ============================================================================
# Script: patch_qcow2_remove_install_device.sh
# Description: Removes the hardcoded 'device:' line from harvester.config
#              so the installation falls back to the userdata provided by Cloud-Init.
# Usage: sudo ./patch_qcow2_remove_install_device.sh <path-to-image.qcow2>
# ============================================================================

set -e

# 1. Inputs
QCOW_IMAGE="$1"

if [ -z "$QCOW_IMAGE" ]; then
    echo "Usage: sudo $0 <path-to-image.qcow2>"
    echo "Example: sudo $0 build-staging-v1.7.1/harvester-v1.7.1-amd64.qcow2"
    exit 1
fi

if [ ! -f "$QCOW_IMAGE" ]; then
    echo "❌ Error: QCOW2 file '$QCOW_IMAGE' not found."
    exit 1
fi

# 2. Setup
IMG_MOUNT="mnt_oem"
[ -d "$IMG_MOUNT" ] || mkdir -p "$IMG_MOUNT"

cleanup() {
    echo "🧹 Cleaning up..."
    unmount_image || true
    [ -d "$IMG_MOUNT" ] && rmdir "$IMG_MOUNT"
    [ -n "$PID_FILE" ] && rm -f "$PID_FILE"
}
trap cleanup EXIT

# guestunmount returns before the guestmount process has finished writing to
# the image. Wait for that process to exit so the image is final (and can be
# checksummed) when this script returns.
unmount_image() {
    mountpoint -q "$IMG_MOUNT" || return 0
    local pid
    pid=$(cat "$PID_FILE" 2>/dev/null || true)
    guestunmount "$IMG_MOUNT"
    if [ -n "$pid" ]; then
        for _ in $(seq 1 120); do
            kill -0 "$pid" 2>/dev/null || return 0
            sleep 1
        done
        echo "❌ Error: guestmount (pid $pid) did not exit after unmount."
        return 1
    fi
}

echo "🔧 Processing Image: $QCOW_IMAGE"

# 3. Locate the OEM partition by its filesystem label, then mount it
echo "📂 Locating OEM partition (label COS_OEM)..."
OEM_DEV=$(guestfish --ro -a "$QCOW_IMAGE" run : findfs-label COS_OEM)
if [ -z "$OEM_DEV" ]; then
    echo "❌ Error: no partition labelled COS_OEM found in '$QCOW_IMAGE'!"
    exit 1
fi
echo "📂 Mounting OEM partition ($OEM_DEV)..."
PID_FILE=$(mktemp)
guestmount -a "$QCOW_IMAGE" -m "$OEM_DEV" --rw --pid-file "$PID_FILE" "$IMG_MOUNT"

# 4. Apply the Patch
TARGET_FILE="$IMG_MOUNT/harvester.config"
echo "📝 Patching $TARGET_FILE..."

if [ ! -f "$TARGET_FILE" ]; then
    echo "❌ Error: '$TARGET_FILE' not found in the OEM partition!"
    ls -l "$IMG_MOUNT"
    exit 1
fi

# Show before
echo "   🔍 Before patch (checking for 'device:'):"
grep "device:" "$TARGET_FILE" || echo "      (No 'device:' line found)"

# Run sed to delete the device line
# /^[[:space:]]*device:/ matches 'device:' with any leading spaces
# d deletes the matched line
sed -i '/^[[:space:]]*device:/d' "$TARGET_FILE"

# Show after
echo "   ✅ After patch (verifying removal):"
grep "device:" "$TARGET_FILE" || echo "      (Line successfully removed!)"

# 5. Unmount
echo "🔒 Unmounting image..."
unmount_image

echo "🎉 Success! The hardcoded device has been removed from the image."

# Run under sudo (guestmount needs root to read the host kernel): give the image back to the invoking user
if [ -n "$SUDO_UID" ]; then
    chown "$SUDO_UID:$SUDO_GID" "$QCOW_IMAGE"
fi
