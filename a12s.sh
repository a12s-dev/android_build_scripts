#!/usr/bin/env bash
set -euo pipefail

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
