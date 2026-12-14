#!/usr/bin/env bash
# Evolution X (24.0) OTA + Vmuru (KSU + SuSFS) + vmuru-module v2.2 build script
# Target: Galaxy A12s (SM-A127*) / Galaxy M12 (SM-M127*) / Galaxy F12 (SM-F127*)
# Server constraints (waffle.serverhive.in):
#   - Non-root only (no sudo)
#   - All work under $HOME (~)
#   - Max 2 ROM source trees (los, evox)
#   - Strictly 1 build process at a time (enforced via flock)
#
# To build unpushed local branches on a rental SSH host without GitHub pushes,
# rsync local repos under ~ and run:
#   SKIP_REPO_SYNC=1 VMURU_SRC=~/src/vmuru VMURU_MODULE_SRC=~/src/vmuru-module \
#     bash build_evox_and_vmuru.sh
set -euo pipefail

if [ "$(id -u)" -eq 0 ]; then
  echo "ERROR: Do not run as root." >&2
  exit 1
fi

require_under_home() {
  local label="$1"
  local target="$2"
  python3 - "$HOME" "$label" "$target" <<'PY'
import os, sys

home = os.path.realpath(sys.argv[1])
label = sys.argv[2]
path = os.path.realpath(sys.argv[3])
if path != home and not path.startswith(home + os.sep):
    raise SystemExit(f"ERROR: {label} ({path}) must stay within $HOME ({home})")
PY
}

WORK_DIR="${WORK_DIR:-$HOME/evox-a12s}"
VMURU_DIR="${VMURU_DIR:-$HOME/vmuru-build}"
EVO_BRANCH="${EVO_BRANCH:-cnb}"
EVO_RELEASE="${EVO_RELEASE:-}"
TARGET_DEVICE="${TARGET_DEVICE:-a12s}"
BUILD_VARIANT="${BUILD_VARIANT:-userdebug}"
JOBS="${JOBS:-$(nproc)}"
SYNC_JOBS="${SYNC_JOBS:-8}"
VMURU_PROFILES="${VMURU_PROFILES:-both}"
SKIP_REPO_SYNC="${SKIP_REPO_SYNC:-0}"
LOCAL_MANIFEST_SRC="${LOCAL_MANIFEST_SRC:-}"
VMURU_SRC="${VMURU_SRC:-}"
VMURU_MODULE_SRC="${VMURU_MODULE_SRC:-}"
ANYKERNEL3_SRC="${ANYKERNEL3_SRC:-}"
BUILD_LOCK="${BUILD_LOCK:-$HOME/.a12s-build.lock}"

VBMETA_URL="https://github.com/a12s-dev/android_device_samsung_a12s/releases/download/vbmeta-a12s/vbmeta.img"
VBMETA_SHA256="2c64f6e34b478c2d4eafcbd555f09d56738d973e967bda27e8de78bc97092ccf"

require_under_home "WORK_DIR" "$WORK_DIR"
require_under_home "VMURU_DIR" "$VMURU_DIR"
require_under_home "BUILD_LOCK" "$BUILD_LOCK"
if [ -n "${CCACHE_DIR:-}" ]; then
  require_under_home "CCACHE_DIR" "$CCACHE_DIR"
fi

if command -v flock >/dev/null 2>&1; then
  mkdir -p "$(dirname "$BUILD_LOCK")"
  exec 9>"$BUILD_LOCK"
  if ! flock -n 9; then
    echo "ERROR: Another build is already running ($BUILD_LOCK)." >&2
    exit 1
  fi
fi

if command -v pgrep >/dev/null 2>&1 && pgrep -u "$(id -u)" -x soong_ui >/dev/null 2>&1; then
  echo "ERROR: Another Soong build process is already running." >&2
  exit 1
fi

verify_fstab_erofs_order() {
  local fstab="$1"
  python3 - "$fstab" <<'PY'
import sys

path = sys.argv[1]
logical = ("system", "system_ext", "vendor", "product", "odm")
seen = {p: [] for p in logical}
with open(path, encoding="utf-8") as f:
    for raw in f:
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        cols = line.split()
        if len(cols) >= 3 and cols[0] in seen:
            seen[cols[0]].append(cols[2])

for part in logical:
    fstypes = seen[part]
    if "erofs" not in fstypes or "ext4" not in fstypes:
        raise SystemExit(f"ERROR: {path}: {part} missing erofs/ext4 ({fstypes})")
    if fstypes.index("erofs") > fstypes.index("ext4"):
        raise SystemExit(f"ERROR: {path}: {part} lists ext4 before erofs ({fstypes})")
PY
}

detect_aosp_release() {
  if [ -n "$EVO_RELEASE" ]; then
    printf '%s\n' "$EVO_RELEASE"
    return 0
  fi
  local vars_file="vendor/lineage/vars/aosp_target_release"
  local rel=""
  if [ -f "$vars_file" ]; then
    rel="$(sed -n 's/^[[:space:]]*aosp_target_release[[:space:]]*=[[:space:]]*//p' "$vars_file" | tail -n 1 | tr -d '[:space:]"'"'")"
    if [ -n "$rel" ] && { [ ! -d build/release/release_configs ] || [ -f "build/release/release_configs/${rel}.textproto" ]; }; then
      printf '%s\n' "$rel"
      return 0
    fi
  fi
  if [ -d build/release/release_configs ]; then
    rel="$(ls build/release/release_configs/*.textproto 2>/dev/null \
      | xargs -r -n1 basename \
      | sed 's/\.textproto$//' \
      | grep -E '^[a-z]{2}[0-9][a-z]$' \
      | sort -V \
      | tail -n 1 || true)"
    if [ -n "$rel" ]; then
      printf '%s\n' "$rel"
      return 0
    fi
  fi
  if [ -f build/release/build_config/ap2a.scl ]; then
    printf '%s\n' "ap2a"
    return 0
  fi
  printf '%s\n' "cp2a"
}

sync_local_dir() {
  local src="$1"
  local dst="$2"
  shift 2
  if command -v rsync >/dev/null 2>&1; then
    mkdir -p "$dst"
    rsync -a --delete "$@" "$src/" "$dst/"
  else
    rm -rf "$dst"
    cp -a "$src" "$dst"
  fi
}

verify_unified_ota_artifacts() {
  local out_dir="$1"
  if [ ! -d "$out_dir" ]; then
    echo "ERROR: Build output directory missing: $out_dir" >&2
    exit 1
  fi

  cp -f device/samsung/a12s/prebuilt/vbmeta.img "$out_dir/vbmeta.img"
  local out_vbmeta_sha
  out_vbmeta_sha="$(sha256sum "$out_dir/vbmeta.img" | awk '{print $1}')"
  if [ "$out_vbmeta_sha" != "$VBMETA_SHA256" ]; then
    echo "ERROR: $out_dir/vbmeta.img SHA-256 mismatch ($out_vbmeta_sha != $VBMETA_SHA256)" >&2
    exit 1
  fi

  if [ ! -f "$out_dir/vendor/etc/fstab.exynos850" ]; then
    echo "ERROR: Missing $out_dir/vendor/etc/fstab.exynos850" >&2
    exit 1
  fi
  verify_fstab_erofs_order "$out_dir/vendor/etc/fstab.exynos850"
  if [ -f "$out_dir/ramdisk/fstab.exynos850" ]; then
    verify_fstab_erofs_order "$out_dir/ramdisk/fstab.exynos850"
  fi

  if [ "$TARGET_DEVICE" = "a12s" ]; then
    for img in dtbo.img dtbo_m12.img; do
      if [ ! -s "$out_dir/$img" ]; then
        echo "ERROR: Missing or empty unified DTBO artifact: $out_dir/$img" >&2
        exit 1
      fi
    done

    local overlay_list="M12FrameworkOverlay M12SettingsOverlay M12SettingsProviderOverlay"
    if [ -f device/samsung/a12s/rro_overlays/Android.bp ]; then
      local declared
      declared="$(sed -n 's/^[[:space:]]*name:[[:space:]]*"\((M12\|F12)[A-Za-z0-9_]*Overlay\)".*/\1/p' device/samsung/a12s/rro_overlays/Android.bp | sort -u || true)"
      if [ -n "$declared" ]; then
        overlay_list="$(printf '%s\n%s\n' "$overlay_list" "$declared" | tr ' ' '\n' | sort -u)"
      fi
    fi
    for ov in $overlay_list; do
      if [ -z "$(find "$out_dir/vendor" -type f -name "${ov}.apk" 2>/dev/null | head -n 1)" ]; then
        echo "ERROR: Missing built RRO overlay ${ov}.apk under $out_dir/vendor" >&2
        exit 1
      fi
    done
  fi

  local -a ota_zips=()
  local z
  for z in \
    "$out_dir"/EvolutionX-*"$TARGET_DEVICE"*.zip \
    "$out_dir"/evolution_*"$TARGET_DEVICE"*.zip \
    "$out_dir"/lineage-*"$TARGET_DEVICE"*.zip; do
    if [ -f "$z" ]; then
      ota_zips+=("$z")
    fi
  done

  if [ "${#ota_zips[@]}" -eq 0 ]; then
    echo "ERROR: No OTA zip produced in $out_dir" >&2
    exit 1
  fi

  for z in "${ota_zips[@]}"; do
    local zip_vbmeta_sha
    zip_vbmeta_sha="$(python3 - "$z" "$VBMETA_SHA256" "$TARGET_DEVICE" <<'PY'
import hashlib, sys, zipfile

zip_path, expected_sha, target_dev = sys.argv[1], sys.argv[2], sys.argv[3]
with zipfile.ZipFile(zip_path) as zf:
    names = set(zf.namelist())
    if "vbmeta.img" not in names:
        raise SystemExit(f"ERROR: {zip_path} missing vbmeta.img")
    actual = hashlib.sha256(zf.read("vbmeta.img")).hexdigest()
    if actual != expected_sha:
        raise SystemExit(f"ERROR: {zip_path} vbmeta.img SHA-256 mismatch ({actual} != {expected_sha})")
    if target_dev == "a12s":
        for req in ("dtbo_a12s.img", "dtbo_m12.img", "vbmeta.img"):
            if req not in names:
                raise SystemExit(f"ERROR: {zip_path} missing required unified artifact: {req}")
    print(actual)
PY
)"
    echo "Verified OTA pre-flash artifacts in $z (vbmeta=$zip_vbmeta_sha)"
  done
}

export PATH="$HOME/bin:$HOME/.local/bin:$PATH"
if [ "$SKIP_REPO_SYNC" != "1" ] && ! command -v repo >/dev/null 2>&1; then
  mkdir -p "$HOME/bin"
  curl -fsSL https://storage.googleapis.com/git-repo-downloads/repo -o "$HOME/bin/repo"
  chmod +x "$HOME/bin/repo"
fi

if command -v ccache >/dev/null 2>&1; then
  export USE_CCACHE=1
  export CCACHE_EXEC="$(command -v ccache)"
  export CCACHE_DIR="${CCACHE_DIR:-$HOME/.ccache}"
  ccache -M 50G || true
fi

mkdir -p "$WORK_DIR"
cd "$WORK_DIR"

if [ "$SKIP_REPO_SYNC" = "1" ]; then
  echo "=== [1-3/5] SKIP_REPO_SYNC=1: using existing/rsynced tree in $WORK_DIR ==="
else
  if [ ! -d "$WORK_DIR/.repo" ]; then
    rom_tree_count="$(find "$HOME" -maxdepth 2 -name .repo -type d 2>/dev/null | wc -l | tr -d '[:space:]')"
    if [ "${rom_tree_count:-0}" -ge 2 ]; then
      echo "ERROR: Already $rom_tree_count ROM .repo trees under $HOME (max 2 allowed)." >&2
      exit 1
    fi
  fi
  echo "=== [1/5] Initializing Evolution X ($EVO_BRANCH) ==="
  repo init -u https://github.com/Evolution-X/manifest -b "$EVO_BRANCH" --git-lfs --depth=1

  echo "=== [2/5] Installing a12s-dev local manifest (evolution-24.0 + vmuru-evo-perf) ==="
  mkdir -p .repo/local_manifests
  if [ -n "$LOCAL_MANIFEST_SRC" ]; then
    if [ ! -f "$LOCAL_MANIFEST_SRC" ]; then
      echo "ERROR: LOCAL_MANIFEST_SRC not found: $LOCAL_MANIFEST_SRC" >&2
      exit 1
    fi
    cp -f "$LOCAL_MANIFEST_SRC" .repo/local_manifests/a12s.xml
  else
    cat > .repo/local_manifests/a12s.xml << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<manifest>
  <project name="a12s-dev/android_device_samsung_a12s" path="device/samsung/a12s" revision="evolution-24.0" />
  <project name="a12s-dev/android_device_samsung_a12s-common" path="device/samsung/a12s-common" revision="evolution-24.0" />
  <project name="a12s-dev/vmuru" path="kernel/samsung/exynos850" revision="vmuru-evo-perf" />
  <project name="a12s-dev/proprietary_vendor_samsung_a12s-common" path="vendor/samsung/a12s-common" revision="evolution-24.0" />
  <project name="a12s-dev/proprietary_vendor_samsung_a12s" path="vendor/samsung/a12s" revision="evolution-24.0" />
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
  fi

  echo "=== [3/5] Syncing Evolution X + a12s-dev trees ==="
  repo sync -c --no-clone-bundle --no-tags --optimized-fetch --prune -j"$SYNC_JOBS"
fi

echo "=== [4/5] Verifying prebuilt vbmeta/fstab, applying patches & building Evolution X OTA ==="
if [ -f device/samsung/a12s-common/configs/init/fstab.exynos850 ]; then
  verify_fstab_erofs_order device/samsung/a12s-common/configs/init/fstab.exynos850
fi

# Fetch and verify working flags=3 vbmeta.img so S-Boot accepts unsigned images.
mkdir -p device/samsung/a12s/prebuilt
if [ ! -f device/samsung/a12s/prebuilt/vbmeta.img ] || \
   [ "$(sha256sum device/samsung/a12s/prebuilt/vbmeta.img | awk '{print $1}')" != "$VBMETA_SHA256" ]; then
  echo "Downloading verified vbmeta.img from GitHub Releases..."
  curl -fsSL "$VBMETA_URL" -o device/samsung/a12s/prebuilt/vbmeta.img
fi
ACTUAL_VBMETA_SHA="$(sha256sum device/samsung/a12s/prebuilt/vbmeta.img | awk '{print $1}')"
if [ "$ACTUAL_VBMETA_SHA" != "$VBMETA_SHA256" ]; then
  echo "ERROR: vbmeta.img SHA-256 mismatch ($ACTUAL_VBMETA_SHA != $VBMETA_SHA256)" >&2
  exit 1
fi

if [ -x device/samsung/a12s/patches/apply.sh ]; then
  bash device/samsung/a12s/patches/apply.sh "$(pwd)"
fi

AOSP_RELEASE="$(detect_aosp_release)"

# Relax nounset around envsetup/lunch because AOSP scripts read unset vars.
set +u
source build/envsetup.sh
lunch "lineage_${TARGET_DEVICE}-${AOSP_RELEASE}-${BUILD_VARIANT}" \
  || lunch "lineage_${TARGET_DEVICE}-${BUILD_VARIANT}" \
  || breakfast "$TARGET_DEVICE" "$BUILD_VARIANT"
if [ -f vendor/lineage/build/tasks/evolution.mk ]; then
  m evolution -j"$JOBS"
else
  m bacon -j"$JOBS"
fi
set -u

verify_unified_ota_artifacts "out/target/product/${TARGET_DEVICE}"

echo "=== Evolution X OTA artifacts ==="
ls -lh "out/target/product/${TARGET_DEVICE}/"*Evolution*.zip "out/target/product/${TARGET_DEVICE}/"lineage*.zip 2>/dev/null || true

echo "=== [5/5] Building standalone Vmuru Kernel (KSU + SuSFS) + vmuru-module v2.2 ==="
rm -rf "$VMURU_DIR"
mkdir -p "$VMURU_DIR"
cd "$VMURU_DIR"

if [ -n "$VMURU_SRC" ]; then
  if [ ! -d "$VMURU_SRC" ]; then
    echo "ERROR: VMURU_SRC directory not found: $VMURU_SRC" >&2
    exit 1
  fi
  echo "Using local vmuru source: $VMURU_SRC"
  sync_local_dir "$VMURU_SRC" "$VMURU_DIR/kernel" --exclude='ci-obj' --exclude='ci-dist' --exclude='out'
else
  git clone --depth=1 -b vmuru-evo-perf https://github.com/a12s-dev/vmuru kernel
fi
cd "$VMURU_DIR/kernel"

if [ -n "$ANYKERNEL3_SRC" ]; then
  if [ ! -d "$ANYKERNEL3_SRC" ]; then
    echo "ERROR: ANYKERNEL3_SRC directory not found: $ANYKERNEL3_SRC" >&2
    exit 1
  fi
  sync_local_dir "$ANYKERNEL3_SRC" "$VMURU_DIR/kernel/AnyKernel3" --exclude='.git'
  cp -f ci/anykernel.sh AnyKernel3/anykernel.sh
elif [ ! -d AnyKernel3/tools ]; then
  rm -rf AnyKernel3 AnyKernel3-arm64
  git clone --depth=1 https://github.com/osm0sis/AnyKernel3 AnyKernel3
  git clone --depth=1 --branch arm64-tools https://github.com/osm0sis/AnyKernel3 AnyKernel3-arm64
  cp -rf AnyKernel3-arm64/* AnyKernel3/tools/
  cp -f ci/anykernel.sh AnyKernel3/anykernel.sh
fi

PROFILES="$VMURU_PROFILES" bash ci/build.sh

cd "$VMURU_DIR"
if [ -n "$VMURU_MODULE_SRC" ]; then
  if [ ! -d "$VMURU_MODULE_SRC" ]; then
    echo "ERROR: VMURU_MODULE_SRC directory not found: $VMURU_MODULE_SRC" >&2
    exit 1
  fi
  echo "Using local vmuru-module source: $VMURU_MODULE_SRC"
  sync_local_dir "$VMURU_MODULE_SRC" "$VMURU_DIR/vmuru-module" --exclude='.git'
else
  git clone --depth=1 -b main https://github.com/a12s-dev/vmuru-module vmuru-module
fi
(cd vmuru-module && zip -r9 "$VMURU_DIR/vmuru-module-v2.2.zip" . -x ".git/*" ".gitignore")

echo ""
echo "=============================================================================="
echo "ALL BUILDS COMPLETE!"
echo "  Evolution X OTA : $WORK_DIR/out/target/product/${TARGET_DEVICE}/"
echo "  Vmuru KSU zips  : $VMURU_DIR/kernel/ci-dist/"
echo "  Vmuru Module    : $VMURU_DIR/vmuru-module-v2.2.zip"
echo "=============================================================================="
