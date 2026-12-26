#!/usr/bin/env bash
set -euo pipefail

ROM_NAME="${ROM_NAME:-pixelos}"
MANIFEST_BRANCH="${MANIFEST_BRANCH:-pixelos-17.0}"
ROMS_BASE_URL="https://raw.githubusercontent.com/a12s-dev/local_manifests/${MANIFEST_BRANCH}/ROMS/${ROM_NAME}"
VBMETA_URL="https://github.com/a12s-dev/android_device_samsung_a12s/releases/download/vbmeta-a12s/vbmeta.img"
VBMETA_SHA256="2c64f6e34b478c2d4eafcbd555f09d56738d973e967bda27e8de78bc97092ccf"

apply_remote_patch() {
    local repo="$1"
    local patch_name="$2"
    local patch_file="${TMPDIR:-/tmp}/${ROM_NAME}-${patch_name}"
    if [ ! -d "$repo" ]; then
        echo "Skipping (missing repo): $repo"
        return 0
    fi
    curl -fsSL "${ROMS_BASE_URL}/${patch_name}" -o "$patch_file"
    if git -C "$repo" apply --reverse --check "$patch_file" 2>/dev/null; then
        echo "Already applied: ${patch_name} -> $repo"
    else
        git -C "$repo" apply --3way "$patch_file"
        echo "Applied: ${patch_name} -> $repo"
    fi
}

# Fetch and verify working disabled vbmeta.img from GitHub Releases
mkdir -p device/samsung/a12s/prebuilt
if [ ! -f device/samsung/a12s/prebuilt/vbmeta.img ] || \
   [ "$(sha256sum device/samsung/a12s/prebuilt/vbmeta.img | awk '{print $1}')" != "$VBMETA_SHA256" ]; then
    echo "Downloading verified vbmeta.img from GitHub Releases..."
    curl -fsSL "$VBMETA_URL" -o device/samsung/a12s/prebuilt/vbmeta.img
fi
ACTUAL_SHA="$(sha256sum device/samsung/a12s/prebuilt/vbmeta.img | awk '{print $1}')"
if [ "$ACTUAL_SHA" != "$VBMETA_SHA256" ]; then
    echo "ERROR: vbmeta.img SHA-256 mismatch ($ACTUAL_SHA != $VBMETA_SHA256)" >&2
    exit 1
fi

# Apply ROM-specific patches from local_manifests/ROMS/<rom>/
if [ "$ROM_NAME" = "pixelos" ]; then
    apply_remote_patch "device/samsung/a12s" "0001-device-a12s-pixelos-product.patch"
    apply_remote_patch "hardware/samsung" "0002-hardware-samsung-drop-lineage-sdk-dep.patch"
fi

# Apply shared device patches (HWC3 brightness, N23 camera HAL + libmfb TDNR, Aperture MFNR/LTM, libbase)
if [ -x device/samsung/a12s/patches/apply.sh ]; then
    bash device/samsung/a12s/patches/apply.sh "$(pwd)"
fi

# Build PixelOS (seventeen) userdebug package for Galaxy A12s (SM-A127F)
set +u
. build/envsetup.sh
lunch custom_a12s-cp2a-userdebug
m pixelos -j"$(nproc)"
set -u

# Replace standalone out/target/product/a12s/vbmeta.img with verified working vbmeta.img
OUT_DIR_A12S="out/target/product/a12s"
if [ -d "$OUT_DIR_A12S" ]; then
    cp -f device/samsung/a12s/prebuilt/vbmeta.img "$OUT_DIR_A12S/vbmeta.img"
    for z in "$OUT_DIR_A12S"/PixelOS_a12s-*.zip; do
        if [ -f "$z" ]; then
            ZIP_VBMETA_SHA="$(unzip -p "$z" vbmeta.img 2>/dev/null | sha256sum | awk '{print $1}')"
            if [ "$ZIP_VBMETA_SHA" != "$VBMETA_SHA256" ]; then
                echo "ERROR: $z vbmeta.img SHA-256 mismatch ($ZIP_VBMETA_SHA != $VBMETA_SHA256)" >&2
                exit 1
            fi
            echo "Verified vbmeta.img inside $z ($ZIP_VBMETA_SHA)"
        fi
    done
fi
