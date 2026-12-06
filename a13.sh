#!/usr/bin/env bash
set -euo pipefail

# Ensure AOSPA/PenguinOS barista beans exist for a13
mkdir -p vendor/aospa/products/a13
if [ ! -f vendor/aospa/products/a13/beans.xml ]; then
    printf '<?xml version="1.0" encoding="UTF-8"?>\n<manifest>\n</manifest>\n' > vendor/aospa/products/a13/beans.xml
fi

# Build PenguinOS (celerity) userdebug GMS package for Galaxy A13 (SM-A135F)
if [ -x ./rom-build.sh ]; then
    ./rom-build.sh a13 -i -t userdebug -g
else
    . build/envsetup.sh
    lunch aospa_a13-cp2a-userdebug
    m otapackage -j"$(nproc)"
fi
