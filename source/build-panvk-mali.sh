#!/bin/bash
set -euo pipefail

# Build a standalone ARM64 musl Mesa PanVK Vulkan ICD talking to Android's
# proprietary mali_kbase kernel driver (/dev/mali0, plus /dev/kgsl-3d0 alias
# for unmodified AERA Recovery browser jails).
#
# Usage:
#   source/build-panvk-mali.sh PANVK_REPO MESA_SOURCE MESA_BUILD CROSS_FILE \
#       [--profile g615-v11-csf] [--stage STAGED_RUNTIME]
#
# Environment overrides:
#   MESON, NINJA, STRIP, READELF, AERA_BROWSER_JOBS

if [ "$#" -lt 4 ]; then
    echo "Usage: $0 PANVK_REPO MESA_SOURCE MESA_BUILD CROSS_FILE [--profile PROFILE] [--stage STAGED_RUNTIME]" >&2
    exit 2
fi

panvk_repo=$(realpath -- "$1")
mesa_source=$(realpath -- "$2")
mesa_build=$(realpath -m -- "$3")
cross_file=$(realpath -- "$4")
shift 4

profile="g615-v11-csf"
stage_root=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --profile)
            profile="${2:?Pass a panvk-kbase-android profile name after --profile}"
            shift 2
            ;;
        --stage)
            stage_root=$(realpath -- "${2:?Pass a staged runtime directory after --stage}")
            shift 2
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 2
            ;;
    esac
done

browser_source=$(cd -- "$(dirname -- "$0")" && pwd)

# Apply the panvk-kbase-android patch stack if not already applied.
# For the universal g615-v11-csf profile (v6/v7/v9-v14 incl. Mali-G57 MC2),
# prefer scripts/prepare-rc5-tree.sh, which matches the tested
# panvk-kbase-v26.3.1 release tree (csf-v11 <= 233, jm-v9, jm-v7, jm-v7-wip <= 0175).
if [ ! -f "$mesa_source/src/panfrost/lib/kmod/kbase_kmod.c" ]; then
    if [ "$profile" = "g615-v11-csf" ] && [ -x "$panvk_repo/scripts/prepare-rc5-tree.sh" ]; then
        "$panvk_repo/scripts/prepare-rc5-tree.sh" --mesa "$mesa_source"
    else
        "$panvk_repo/scripts/apply-patches.sh" --profile "$profile" --mesa "$mesa_source"
    fi
fi

# Work around upstream panvk-kbase-android csf-v11/226 referencing gs_bo_pool
# when built without the jm-v7-wip geometry-shader pool field.
if grep -q 'pool->gs_bo_pool' "$mesa_source/src/panfrost/vulkan/panvk_cmd_pool.c" && \
   ! grep -q 'gs_bo_pool' "$mesa_source/src/panfrost/vulkan/panvk_cmd_pool.h"; then
    python3 - "$mesa_source/src/panfrost/vulkan/panvk_cmd_pool.c" <<'PYEOF'
import sys
from pathlib import Path
p = Path(sys.argv[1])
src = p.read_text()
assert "#define PANVK_CMD_POOL_BO_POOLS 6" in src
old_body = (
    "   out[0] = &pool->cs_bo_pool;\n"
    "   out[1] = &pool->desc_bo_pool;\n"
    "   out[2] = &pool->varying_bo_pool;\n"
    "   out[3] = &pool->gs_bo_pool;\n"
    "   out[4] = &pool->tls_bo_pool;\n"
    "   out[5] = &pool->tls_big_bo_pool;\n"
)
new_body = (
    "   out[0] = &pool->cs_bo_pool;\n"
    "   out[1] = &pool->desc_bo_pool;\n"
    "   out[2] = &pool->varying_bo_pool;\n"
    "   out[3] = &pool->tls_bo_pool;\n"
    "   out[4] = &pool->tls_big_bo_pool;\n"
)
assert old_body in src, "Expected panvk_cmd_pool_bo_pools body not found"
src = src.replace("#define PANVK_CMD_POOL_BO_POOLS 6", "#define PANVK_CMD_POOL_BO_POOLS 5", 1)
src = src.replace(old_body, new_body, 1)
p.write_text(src)
PYEOF
fi

# Add /dev/kgsl-3d0 fallback node probing so unmodified AERA Recovery jails
# can expose /dev/mali0 via `mount --bind /dev/mali0 /dev/kgsl-3d0`.
if ! grep -q '"/dev/kgsl-3d0"' "$mesa_source/src/panfrost/vulkan/panvk_instance.c"; then
    patch --dry-run -d "$mesa_source" -p1 \
        -i "$browser_source/patches/panvk-kbase-aera-kgsl-alias.patch"
    patch -d "$mesa_source" -p1 \
        -i "$browser_source/patches/panvk-kbase-aera-kgsl-alias.patch"
fi

"${MESON:-meson}" setup "$mesa_build" "$mesa_source" \
    --cross-file "$cross_file" \
    --buildtype=release \
    --prefix=/usr \
    -Dvulkan-drivers=panfrost \
    -Dpanfrost-kmds=kbase \
    -Dgallium-drivers= \
    -Dplatforms= \
    -Dglvnd=disabled \
    -Dglx=disabled \
    -Degl=disabled \
    -Dgbm=disabled \
    -Dgles1=disabled \
    -Dgles2=disabled \
    -Dopengl=false \
    -Dllvm=disabled \
    -Dmesa-clc=system \
    -Dprecomp-compiler=system \
    -Dxlib-lease=disabled \
    -Dxmlconfig=disabled \
    -Dexpat=disabled \
    -Dzstd=disabled \
    -Dlibunwind=disabled \
    -Dvideo-codecs= \
    -Dbuild-tests=false

"${NINJA:-ninja}" -C "$mesa_build" -j"${AERA_BROWSER_JOBS:-8}" \
    src/panfrost/vulkan/libvulkan_panfrost.so

panvk_so="$mesa_build/src/panfrost/vulkan/libvulkan_panfrost.so"
test -f "$panvk_so"

if ! strings "$panvk_so" | grep -q 'kbase_kmod'; then
    echo "ERROR: kbase_kmod symbols missing from $panvk_so" >&2
    exit 1
fi
if ! strings "$panvk_so" | grep -q '/dev/kgsl-3d0'; then
    echo "ERROR: /dev/kgsl-3d0 fallback probe missing from $panvk_so" >&2
    exit 1
fi

echo "Built Mali kbase PanVK ICD: $panvk_so"

if [ -n "$stage_root" ]; then
    strip_bin="${STRIP:-llvm-strip}"
    if ! command -v "$strip_bin" >/dev/null 2>&1; then
        strip_bin=strip
    fi
    readelf_bin="${READELF:-llvm-readelf}"
    if ! command -v "$readelf_bin" >/dev/null 2>&1; then
        readelf_bin=readelf
    fi

    mkdir -p "$stage_root/usr/lib" "$stage_root/usr/share/vulkan/icd.d"
    install -m 0755 "$panvk_so" "$stage_root/usr/lib/libvulkan_panfrost.so"
    "$strip_bin" --strip-unneeded "$stage_root/usr/lib/libvulkan_panfrost.so"

    # Replace the Adreno Turnip binary to stay comfortably under AERA's 256 MiB
    # expanded runtime cap while wiring unmodified recovery's VK_DRIVER_FILES
    # path (freedreno_icd.json) to PanVK.
    rm -f "$stage_root/usr/lib/libvulkan_freedreno.so"

    cat <<'EOF' > "$stage_root/usr/share/vulkan/icd.d/panfrost_icd.json"
{
  "file_format_version": "1.0.0",
  "ICD": {
    "library_path": "/usr/lib/libvulkan_panfrost.so",
    "api_version": "1.4.363"
  }
}
EOF
    cp "$stage_root/usr/share/vulkan/icd.d/panfrost_icd.json" \
        "$stage_root/usr/share/vulkan/icd.d/freedreno_icd.json"

    # Verify every DT_NEEDED library resolves inside the staged runtime.
    missing=0
    while read -r needed; do
        if [ ! -e "$stage_root/usr/lib/$needed" ] && [ ! -e "$stage_root/lib/$needed" ]; then
            echo "ERROR: Missing runtime dependency $needed required by libvulkan_panfrost.so" >&2
            missing=1
        fi
    done < <("$readelf_bin" -d "$stage_root/usr/lib/libvulkan_panfrost.so" \
        | sed -n 's/.*(NEEDED).*Shared library: \[\(.*\)\]/\1/p')
    if [ "$missing" -ne 0 ]; then
        exit 1
    fi

    echo "Staged Mali PanVK ICD into $stage_root"
fi
