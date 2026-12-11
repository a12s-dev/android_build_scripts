#!/usr/bin/env bash
# One-shot LineageOS 22.2 (Android 15) bringup build script for Galaxy A12s + Galaxy M12
# Usage:
#   TARGET_DEVICE=a12s bash build_lineage_22_2.sh   # Galaxy A12s (SM-A127F)
#   TARGET_DEVICE=m12  bash build_lineage_22_2.sh   # Galaxy M12  (SM-M127F/G/N)
set -euo pipefail

WORK_DIR="${WORK_DIR:-$HOME/los22-a12s}"
TARGET_DEVICE="${TARGET_DEVICE:-a12s}"
BUILD_VARIANT="${BUILD_VARIANT:-userdebug}"
JOBS="${JOBS:-$(nproc)}"
SYNC_JOBS="${SYNC_JOBS:-8}"

export PATH="$HOME/bin:$HOME/.local/bin:$PATH"
if command -v ccache >/dev/null 2>&1; then
  export USE_CCACHE=1
  export CCACHE_EXEC="$(command -v ccache)"
  export CCACHE_DIR="${CCACHE_DIR:-$HOME/.ccache}"
  ccache -M 50G || true
fi

mkdir -p "$WORK_DIR"
cd "$WORK_DIR"

echo "=== [1/4] Initializing LineageOS 22.2 (Android 15) ==="
repo init -u https://github.com/LineageOS/android.git -b lineage-22.2 --git-lfs --depth=1

echo "=== [2/4] Installing unified A12s + M12 local manifest (lineage-22.2-a12s) ==="
mkdir -p .repo/local_manifests
curl -fsSL https://raw.githubusercontent.com/a12s-dev/local_manifests/lineage-22.2-a12s/a12s.xml \
  -o .repo/local_manifests/a12s.xml

echo "=== [3/4] Syncing LineageOS 22.2 + a12s-dev trees ==="
repo sync -c --no-clone-bundle --no-tags --optimized-fetch --prune -j"$SYNC_JOBS"

echo "=== [4/4] Building LineageOS 22.2 for ${TARGET_DEVICE} ==="
[ -x device/samsung/a12s/patches/apply.sh ] && bash device/samsung/a12s/patches/apply.sh || true

set +u
source build/envsetup.sh
breakfast "${TARGET_DEVICE}" "${BUILD_VARIANT}" || lunch "lineage_${TARGET_DEVICE}-${BUILD_VARIANT}"
m bacon -j"$JOBS"
set -u

ls -lh "out/target/product/${TARGET_DEVICE}/"lineage-22.2-*.zip 2>/dev/null || true
