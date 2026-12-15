#!/usr/bin/env bash
set -euo pipefail

if [ "$(id -u)" -eq 0 ]; then
    echo "ERROR: Do not run as root." >&2
    exit 1
fi

TARGET_DEVICE="${TARGET_DEVICE:-a12s}"
BUILD_VARIANT="${BUILD_VARIANT:-userdebug}"
JOBS="${JOBS:-$(nproc)}"
EVO_RELEASE="${EVO_RELEASE:-}"
BUILD_LOCK="${BUILD_LOCK:-$HOME/.a12s-build.lock}"

VBMETA_URL="https://github.com/a12s-dev/android_device_samsung_a12s/releases/download/vbmeta-a12s/vbmeta.img"
VBMETA_SHA256="2c64f6e34b478c2d4eafcbd555f09d56738d973e967bda27e8de78bc97092ccf"

if command -v flock >/dev/null 2>&1; then
    mkdir -p "$(dirname "$BUILD_LOCK")"
    exec 9>"$BUILD_LOCK"
    if ! flock -n 9; then
        echo "ERROR: Another build is already running ($BUILD_LOCK)." >&2
        exit 1
    fi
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
            declared="$(sed -nE 's/^[[:space:]]*name:[[:space:]]*"((M12|F12)[A-Za-z0-9_]*Overlay)".*/\1/p' device/samsung/a12s/rro_overlays/Android.bp | sort -u || true)"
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
        "$out_dir"/lineage-*"$TARGET_DEVICE"*.zip \
        "$out_dir"/lineage_*"$TARGET_DEVICE"*.zip; do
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
ACTUAL_SHA="$(sha256sum device/samsung/a12s/prebuilt/vbmeta.img | awk '{print $1}')"
if [ "$ACTUAL_SHA" != "$VBMETA_SHA256" ]; then
    echo "ERROR: vbmeta.img SHA-256 mismatch ($ACTUAL_SHA != $VBMETA_SHA256)" >&2
    exit 1
fi

if [ -x device/samsung/a12s/patches/apply.sh ]; then
    bash device/samsung/a12s/patches/apply.sh "$(pwd)"
fi

AOSP_RELEASE="$(detect_aosp_release)"

# Relax nounset around envsetup/lunch because AOSP scripts read unset vars.
set +u
. build/envsetup.sh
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
