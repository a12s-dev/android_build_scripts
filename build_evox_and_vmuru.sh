#!/usr/bin/env bash
# ==============================================================================
# One-shot Evolution X (24.0) OTA + Vmuru (KSU + SuSFS) + vmuru-module v2.2
# Build Script for Galaxy A12s (SM-A127F) / Galaxy M12 (SM-M127F/G/N)
# Designed for non-root rental build servers (e.g. waffle.serverhive.in):
#   - No sudo required
#   - 1 ROM source tree only
#   - Strict sequential execution (1 build at a time)
# ==============================================================================
set -euo pipefail

# --- Configurable parameters --------------------------------------------------
WORK_DIR="${WORK_DIR:-$HOME/evox-a12s}"
EVO_BRANCH="${EVO_BRANCH:-cnb}"          # cnb = Android 17 / 24.0 (override with bka if needed)
TARGET_DEVICE="${TARGET_DEVICE:-a12s}"   # a12s or m12
BUILD_VARIANT="${BUILD_VARIANT:-userdebug}"
JOBS="${JOBS:-$(nproc)}"
SYNC_JOBS="${SYNC_JOBS:-8}"
VMURU_PROFILES="${VMURU_PROFILES:-both}" # both, perf, or balanced

# Ensure ~/bin is in PATH for repo if installed locally
export PATH="$HOME/bin:$HOME/.local/bin:$PATH"
if ! command -v repo >/dev/null 2>&1; then
  mkdir -p "$HOME/bin"
  curl -fsSL https://storage.googleapis.com/git-repo-downloads/repo -o "$HOME/bin/repo"
  chmod +x "$HOME/bin/repo"
fi

# Enable ccache if available on the server
if command -v ccache >/dev/null 2>&1; then
  export USE_CCACHE=1
  export CCACHE_EXEC="$(command -v ccache)"
  export CCACHE_DIR="${CCACHE_DIR:-$HOME/.ccache}"
  ccache -M 50G || true
fi

mkdir -p "$WORK_DIR"
cd "$WORK_DIR"

echo "=== [1/5] Initializing Evolution X ($EVO_BRANCH) ==="
repo init -u https://github.com/Evolution-X/manifest -b "$EVO_BRANCH" --git-lfs --depth=1

echo "=== [2/5] Installing fixed a12s-dev local manifest (evolution-24.0 + vmuru-evo-perf) ==="
mkdir -p .repo/local_manifests
cat > .repo/local_manifests/a12s.xml << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<manifest>
  <project name="a12s-dev/android_device_samsung_a12s" path="device/samsung/a12s" revision="evolution-24.0" />
  <project name="a12s-dev/android_device_samsung_a12s-common" path="device/samsung/a12s-common" revision="evolution-24.0" />
  <project name="a12s-dev/vmuru" path="kernel/samsung/exynos850" revision="vmuru-evo-perf" />
  <project name="a12s-dev/proprietary_vendor_samsung_a12s-common" path="vendor/samsung/a12s-common" revision="evolution-24.0" />
  <project name="a12s-dev/proprietary_vendor_samsung_a12s" path="vendor/samsung/a12s" revision="lineage-24.0" />
  <project name="LineageOS/android_device_samsung_slsi_sepolicy" path="device/samsung_slsi/sepolicy" revision="lineage-24.0" />
  <project name="LineageOS/android_hardware_samsung" path="hardware/samsung" revision="lineage-24.0" />
  <project name="LineageOS/android_hardware_samsung_slsi_libbt" path="hardware/samsung_slsi/libbt" revision="lineage-24.0" />
  <project name="LineageOS/android_hardware_samsung_slsi_nfc" path="hardware/samsung_slsi/nfc" revision="lineage-24.0" />
  <project name="LineageOS/android_hardware_samsung_slsi-linaro_config" path="hardware/samsung_slsi-linaro/config" revision="lineage-24.0" />
  <project name="LineageOS/android_hardware_samsung_slsi-linaro_exynos" path="hardware/samsung_slsi-linaro/exynos" revision="lineage-24.0" />
  <project name="LineageOS/android_hardware_samsung_slsi-linaro_exynos5" path="hardware/samsung_slsi-linaro/exynos5" revision="lineage-24.0" />
  <project name="LineageOS/android_hardware_samsung_slsi-linaro_graphics" path="hardware/samsung_slsi-linaro/graphics" revision="lineage-24.0" />
  <project name="LineageOS/android_hardware_samsung_slsi-linaro_interfaces" path="hardware/samsung_slsi-linaro/interfaces" revision="lineage-24.0" />
  <project name="LineageOS/android_hardware_samsung_slsi-linaro_openmax" path="hardware/samsung_slsi-linaro/openmax" revision="lineage-24.0" />
  <project name="LineageOS/android_hardware_samsung_slsi_scsc_wifibt_wifi_hal" path="hardware/samsung_slsi/scsc_wifibt/wifi_hal" revision="lineage-24.0" />
  <project name="LineageOS/android_hardware_samsung_slsi_scsc_wifibt_wpa_supplicant_lib" path="hardware/samsung_slsi/scsc_wifibt/wpa_supplicant_lib" revision="lineage-24.0" />
  <project name="LineageOS/android_hardware_samsung_slsi-linaro_camera" path="hardware/samsung_slsi-linaro/camera" revision="lineage-24.0" />
  <project name="LineageOS/android_hardware_samsung_slsi-linaro_codec2" path="hardware/samsung_slsi-linaro/codec2" revision="lineage-24.0" />
</manifest>
EOF

echo "=== [3/5] Syncing Evolution X + a12s-dev trees ==="
repo sync -c --no-clone-bundle --no-tags --optimized-fetch --prune -j"$SYNC_JOBS"

echo "=== [4/5] Applying device camera/Aperture patches & building Evolution X OTA zip ==="
if [ -x device/samsung/a12s/patches/apply.sh ]; then
  bash device/samsung/a12s/patches/apply.sh || true
fi

# Build Evolution X OTA zip (single build at a time)
set +u
source build/envsetup.sh
# Auto-detect active release target (e.g. bp2a/cp1a) or fallback to lunch
lunch "lineage_${TARGET_DEVICE}-${BUILD_VARIANT}" || breakfast "$TARGET_DEVICE" "$BUILD_VARIANT"
m evolution -j"$JOBS" || m bacon -j"$JOBS"
set -u

echo "=== Evolution X OTA artifacts ==="
ls -lh "out/target/product/${TARGET_DEVICE}/"*Evolution*.zip "out/target/product/${TARGET_DEVICE}/"lineage*.zip 2>/dev/null || true

echo "=== [5/5] Building standalone Vmuru Kernel (KSU + SuSFS) + vmuru-module v2.2 ==="
VMURU_DIR="$HOME/vmuru-build"
rm -rf "$VMURU_DIR"
mkdir -p "$VMURU_DIR"
cd "$VMURU_DIR"

git clone --depth=1 -b vmuru-evo-perf https://github.com/a12s-dev/vmuru kernel
cd kernel

# Prepare AnyKernel3 with 64-bit tools (matches .github/workflows/build.yml)
git clone --depth=1 https://github.com/osm0sis/AnyKernel3 AnyKernel3
git clone --depth=1 --branch arm64-tools https://github.com/osm0sis/AnyKernel3 AnyKernel3-arm64
cp -f AnyKernel3-arm64/* AnyKernel3/tools/
cp -f ci/anykernel.sh AnyKernel3/anykernel.sh

PROFILES="$VMURU_PROFILES" bash ci/build.sh

# Package vmuru-module v2.2 as a flashable KernelSU/Magisk module zip
cd "$VMURU_DIR"
git clone --depth=1 -b main https://github.com/a12s-dev/vmuru-module vmuru-module
(cd vmuru-module && zip -r9 "$VMURU_DIR/vmuru-module-v2.2.zip" . -x ".git/*" ".gitignore")

echo ""
echo "=============================================================================="
echo "ALL BUILDS COMPLETE!"
echo "  Evolution X OTA : $WORK_DIR/out/target/product/${TARGET_DEVICE}/"
echo "  Vmuru KSU zips  : $VMURU_DIR/kernel/out/"
echo "  Vmuru Module    : $VMURU_DIR/vmuru-module-v2.2.zip"
echo "=============================================================================="
