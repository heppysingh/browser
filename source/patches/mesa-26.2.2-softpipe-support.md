# Software rendering support (Mali and non-Adreno devices)

Published browser 1.5.x builds ship Mesa 26.2.2 with only the Zink Gallium
driver and the Adreno Turnip Vulkan ICD (`/dev/kgsl-3d0`). Non-Adreno devices
(including ARM Mali GPUs such as MediaTek MT6835 Mali-G57 MC2) have neither
`/dev/kgsl-3d0` nor a musl-compatible vendor EGL driver inside AERA's isolated
browser jail.

Software rendering requires two small changes:

1. **AERA Recovery host (`aera-browser-jail`)** — apply
   `source/patches/aera-recovery-jail-software-rendering.patch` to
   `bootable/recovery/aeraui/features/browser/jail_main.cpp`.
   - Upstream `jail_main.cpp` unconditionally calls
     `minijail_bind("/dev/kgsl-3d0", ...)` and aborts with exit code 78 before
     `aera-browser-worker` runs when `/dev/kgsl-3d0` is absent.
   - The patch makes `/dev/kgsl-3d0` optional and switches the browser jail's
     environment to Mesa `softpipe` (`LIBGL_ALWAYS_SOFTWARE=1`,
     `GALLIUM_DRIVER=softpipe`, `AERA_BROWSER_SOFTWARE=1`, without
     `MESA_LOADER_DRIVER_OVERRIDE=zink`) when `/dev/kgsl-3d0` is not present.
   - Adreno devices with `/dev/kgsl-3d0` retain the exact upstream Zink/Turnip
     behavior.

2. **Browser runtime (`Mesa softpipe` + `worker.cpp` fallback)** — rebuild Mesa
   26.2.2 with `-Dgallium-drivers=zink,softpipe` (pure C, `-Dllvm=disabled`, no
   LLVM size penalty).
   - Because `libgallium-26.2.2.so` is Mesa's unified Gallium megadriver, adding
     `softpipe` keeps Adreno Zink compositing intact while allowing surfaceless
     EGL + GLES2 software compositing via `swrast` (`softpipe`) with the
     existing `libWPEWebKit-2.0.so.1` binary unchanged.
   - You do **not** need to rebuild WPE WebKit 2.52.6 for Mesa `softpipe` mode.
   - Rebuilding `aera-browser-worker` with the updated `source/worker.cpp` adds:
     - Isolated `fork()`-based EGL probing at startup so a missing or
       unsupported GPU driver automatically falls back from hardware Zink to
       Mesa `softpipe` and then WPE Cairo fallback without crashing.
     - Reduced-motion CSS stylesheet injection in software modes so decorative
       infinite animations do not starve touch scrolling.
     - Software-friendly `SnapshotTick` cadence matching browser 1.1.0.
   - If you also rebuild WPE WebKit 2.52.6 from source and want pure
     non-composited Cairo fallback (`AERA_BROWSER_CAIRO=1`), apply
     `source/patches/wpe-2.52.6-aera-software-fallback.patch` after
     `source/patches/wpe-2.52.6-aera-gpu-compositing.patch`.

## Building on GitHub Actions

Push this repository (or your fork) to GitHub and trigger the
**Build AERA Browser (Software Rendering)** workflow
(`.github/workflows/build-software-browser.yml`) via **Actions → Run workflow**.
It automatically:
- sets up an Alpine `v3.23` `aarch64` musl cross-sysroot on `ubuntu-24.04`,
- downloads and verifies the official `v1.5.6` `runtime.xz` and unpacks it,
- builds Mesa 26.2.2 with `-Dgallium-drivers=zink,softpipe` (`-Dllvm=disabled`),
- stages the libraries, repacks `runtime.xz`, verifies round-trip unpacking,
- generates an updated `plugin.json` and bundles `AERA-Browser-<version>.aerap`
  alongside `aera-recovery-jail-software-rendering.patch` as a downloadable
  workflow artifact (and optional GitHub Release).

## Building and repacking locally from v1.5.6

1. Download the official `v1.5.6` `runtime.xz` and unpack it:

   ```sh
   python3 source/unpack.py runtime.xz /tmp/staged-runtime
   ```

2. Build Mesa 26.2.2 with `zink,softpipe` and stage it into `/tmp/staged-runtime`
   (pass `--with-turnip` only if you also want to rebuild `libvulkan_freedreno.so`):

   ```sh
   bash source/build-mesa-software.sh /path/to/mesa-26.2.2 /tmp/mesa-softpipe \
       /path/to/aarch64-musl.cross --stage /tmp/staged-runtime
   ```

3. *(Optional, recommended if you have the WPE 2.52.6 sysroot)* Rebuild
   `aera-browser-worker` and install it into the staged runtime:

   ```sh
   bash source/build-worker.sh /tmp/aera-worker
   install -m 0755 /tmp/aera-worker/aera-browser-worker \
       /tmp/staged-runtime/usr/bin/aera-browser-worker
   ```

4. Repack the runtime:

   ```sh
   python3 source/pack.py /tmp/staged-runtime /tmp/out
   ```

5. Update `payload_size`, `payload_sha256`, `expanded_size`, `expanded_sha256`,
   and `member_count` in `plugin.json` using `/tmp/out/aera_browser_payload.hpp`
   and the JSON output printed by `pack.py`, then bundle an installable `.aerap`
   archive for AERA Plugin Manager (installed locally as an unofficial package
   without `plugin.json.sig`):

   ```sh
   zip -j -0 /tmp/out/AERA-Browser-1.5.6-sw.aerap plugin.json /tmp/out/runtime.xz
   ```
