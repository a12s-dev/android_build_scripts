#!/usr/bin/env bash
set -euo pipefail

VBMETA_URL="https://github.com/a12s-dev/android_device_samsung_a12s/releases/download/vbmeta-a12s/vbmeta.img"
VBMETA_SHA256="2c64f6e34b478c2d4eafcbd555f09d56738d973e967bda27e8de78bc97092ccf"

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

# Apply device patches (HWC3 brightness, N23 camera HAL + libmfb TDNR, Aperture MFNR/LTM)
if [ -x device/samsung/a12s/patches/apply.sh ]; then
    bash device/samsung/a12s/patches/apply.sh "$(pwd)"
fi

# Ensure AOSPA/PenguinOS barista beans exist for a12s
mkdir -p vendor/aospa/products/a12s
if [ ! -f vendor/aospa/products/a12s/beans.xml ]; then
    printf '<?xml version="1.0" encoding="UTF-8"?>\n<manifest>\n</manifest>\n' > vendor/aospa/products/a12s/beans.xml
fi

# Build PenguinOS (celerity) userdebug GMS package for Galaxy A12s (SM-A127F)
if [ -x ./rom-build.sh ]; then
    ./rom-build.sh a12s -i -t userdebug -g
else
    . build/envsetup.sh
    lunch aospa_a12s-cp2a-userdebug
    m otapackage -j"$(nproc)"
fi

# Replace standalone out/target/product/a12s/vbmeta.img with verified working vbmeta.img
OUT_DIR_A12S="out/target/product/a12s"
if [ -d "$OUT_DIR_A12S" ]; then
    cp -f device/samsung/a12s/prebuilt/vbmeta.img "$OUT_DIR_A12S/vbmeta.img"
    for z in "$OUT_DIR_A12S"/aospa_a12s-ota.zip "$OUT_DIR_A12S"/PenguinOS-*a12s*.zip "$OUT_DIR_A12S"/lineage-*a12s*.zip; do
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
