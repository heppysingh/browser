#!/bin/bash
set -euo pipefail

# Build Mesa 26.2.2 EGL/GLES2 with both Zink (Adreno KGSL) and softpipe
# (CPU software fallback for Mali and other non-Adreno devices), using a fresh
# Mesa 26.2.2 source tree and an ARM64 musl Meson cross file.
#
# Usage:
#   source/build-mesa-software.sh MESA_SOURCE MESA_BUILD CROSS_FILE \
#       [--with-turnip] [--stage STAGED_RUNTIME]
#
# Environment overrides:
#   MESON, NINJA, STRIP, READELF, AERA_BROWSER_JOBS

if [ "$#" -lt 3 ]; then
    echo "Usage: $0 MESA_SOURCE MESA_BUILD CROSS_FILE [--with-turnip] [--stage STAGED_RUNTIME]" >&2
    exit 2
fi

mesa_source=$(realpath -- "$1")
mesa_build=$(realpath -m -- "$2")
cross_file=$(realpath -- "$3")
shift 3

with_turnip=0
stage_root=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --with-turnip)
            with_turnip=1
            shift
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
test "$(cat "$mesa_source/VERSION")" = 26.2.2

if ! grep -q "Falling back to surfaceless %s without DRM." \
    "$mesa_source/src/egl/drivers/dri2/platform_surfaceless.c"; then
    patch --dry-run -d "$mesa_source" -p1 \
        -i "$browser_source/patches/mesa-26.2.2-zink-kgsl-surfaceless.patch"
    patch -d "$mesa_source" -p1 \
        -i "$browser_source/patches/mesa-26.2.2-zink-kgsl-surfaceless.patch"
fi

vulkan_args=(-Dvulkan-drivers=)
if [ "$with_turnip" -eq 1 ]; then
    if ! grep -q 'GPUId(chip_id=0x43020100,' \
        "$mesa_source/src/freedreno/common/freedreno_devices.py"; then
        patch --dry-run -d "$mesa_source" -p1 \
            -i "$browser_source/patches/mesa-26.2.2-a722-support.patch"
        patch -d "$mesa_source" -p1 \
            -i "$browser_source/patches/mesa-26.2.2-a722-support.patch"
    fi
    if ! grep -q 'GPUId(chip_id=0x44030000,' \
        "$mesa_source/src/freedreno/common/freedreno_devices.py"; then
        patch --dry-run -d "$mesa_source" -p1 \
            -i "$browser_source/patches/mesa-26.2.2-a825-support.patch"
        patch -d "$mesa_source" -p1 \
            -i "$browser_source/patches/mesa-26.2.2-a825-support.patch"
    fi
    vulkan_args=(-Dvulkan-drivers=freedreno -Dfreedreno-kmds=msm,kgsl)
fi

"${MESON:-meson}" setup "$mesa_build" "$mesa_source" \
    --cross-file "$cross_file" \
    --buildtype=release \
    --prefix=/usr \
    "${vulkan_args[@]}" \
    -Dgallium-drivers=zink,softpipe \
    -Dplatforms= \
    -Dglvnd=disabled \
    -Dglx=disabled \
    -Degl=enabled \
    -Dgbm=disabled \
    -Dgles1=disabled \
    -Dgles2=enabled \
    -Dopengl=false \
    -Dllvm=disabled \
    -Dxmlconfig=disabled \
    -Dexpat=disabled \
    -Dzstd=disabled \
    -Dlibunwind=disabled \
    -Dvideo-codecs= \
    -Dbuild-tests=false

"${NINJA:-ninja}" -C "$mesa_build" -j"${AERA_BROWSER_JOBS:-8}"

install_root="$mesa_build/install-root"
rm -rf "$install_root"
DESTDIR="$install_root" "${NINJA:-ninja}" -C "$mesa_build" install

find_lib() {
    local pattern="$1"
    find "$install_root/usr" -name "$pattern" \( -type f -o -type l \) | head -n1
}

gallium_so=$(realpath -- "$(find_lib 'libgallium-26.2.2.so')")
egl_so=$(realpath -- "$(find_lib 'libEGL.so.1')")
gles2_so=$(realpath -- "$(find_lib 'libGLESv2.so.2')")

if ! strings "$gallium_so" | grep -qx 'softpipe'; then
    echo "ERROR: softpipe driver not found in $gallium_so" >&2
    exit 1
fi
if ! strings "$gallium_so" | grep -qx 'zink'; then
    echo "ERROR: zink driver not found in $gallium_so" >&2
    exit 1
fi

echo "Built Mesa 26.2.2 (zink + softpipe):"
echo "  libgallium: $gallium_so"
echo "  libEGL:     $egl_so"
echo "  libGLESv2:  $gles2_so"

if [ -n "$stage_root" ]; then
    strip_bin="${STRIP:-llvm-strip}"
    if ! command -v "$strip_bin" >/dev/null 2>&1; then
        strip_bin=strip
    fi
    readelf_bin="${READELF:-llvm-readelf}"
    if ! command -v "$readelf_bin" >/dev/null 2>&1; then
        readelf_bin=readelf
    fi

    mkdir -p "$stage_root/usr/lib/dri"
    install -m 0755 "$gallium_so" "$stage_root/usr/lib/dri/zink_dri.so"
    "$strip_bin" --strip-unneeded "$stage_root/usr/lib/dri/zink_dri.so"
    ln -sf zink_dri.so "$stage_root/usr/lib/dri/swrast_dri.so"
    ln -sf dri/zink_dri.so "$stage_root/usr/lib/libgallium-26.2.2.so"

    install -m 0755 "$egl_so" "$stage_root/usr/lib/libEGL.so.1"
    "$strip_bin" --strip-unneeded "$stage_root/usr/lib/libEGL.so.1"

    install -m 0755 "$gles2_so" "$stage_root/usr/lib/libGLESv2.so.2"
    "$strip_bin" --strip-unneeded "$stage_root/usr/lib/libGLESv2.so.2"

    if [ "$with_turnip" -eq 1 ]; then
        turnip_so=$(realpath -- "$(find_lib 'libvulkan_freedreno.so')")
        install -m 0755 "$turnip_so" "$stage_root/usr/lib/libvulkan_freedreno.so"
        "$strip_bin" --strip-unneeded "$stage_root/usr/lib/libvulkan_freedreno.so"
    fi

    # Verify every DT_NEEDED library resolves inside the staged runtime.
    missing=0
    for lib in \
        "$stage_root/usr/lib/dri/zink_dri.so" \
        "$stage_root/usr/lib/libEGL.so.1" \
        "$stage_root/usr/lib/libGLESv2.so.2"; do
        while read -r needed; do
            if [ ! -e "$stage_root/usr/lib/$needed" ] && [ ! -e "$stage_root/lib/$needed" ]; then
                echo "ERROR: Missing runtime dependency $needed required by $lib" >&2
                missing=1
            fi
        done < <("$readelf_bin" -d "$lib" | sed -n 's/.*(NEEDED).*Shared library: \[\(.*\)\]/\1/p')
    done
    if [ "$missing" -ne 0 ]; then
        exit 1
    fi

    echo "Staged zink+softpipe Mesa runtime into $stage_root"
fi
