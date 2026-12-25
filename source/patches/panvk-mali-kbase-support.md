# Mali GPU support via Mesa PanVK (`mali_kbase`)

This build replaces the Adreno Turnip Vulkan ICD (`libvulkan_freedreno.so`)
with a pure-musl ARM64 **Mesa PanVK** Vulkan ICD (`libvulkan_panfrost.so`)
built from [`zenithblue-oss/panvk-kbase-android`](https://github.com/zenithblue-oss/panvk-kbase-android)
pinned to `panvk-kbase-v26.3.1` using `scripts/prepare-rc5-tree.sh`
(the tested universal v6–v14 tree covering Mali Bifrost v6/v7, Valhall v9 JM
including MediaTek MT6835 Mali-G57 MC2 `0x90930010`, and Valhall/5th-Gen
v10–v14 CSF).

WebKit's compositing pipeline becomes:

```text
WebKit coordinated graphics -> Mesa EGL (surfaceless) -> Zink -> PanVK (mali_kbase) -> /dev/mali0
```

Mesa 26.2.2 is still built with `-Dgallium-drivers=zink,softpipe`, so if
no compatible Mali kbase device is present (or PanVK fails), software rendering
falls back cleanly to `softpipe`.

## Using with native `/dev/mali0` (recommended when GPU bringup is already live)

When AERA Recovery already loads `mali_kbase` and exposes `/dev/mali0` (for
example via `aera_gpu_bringup.sh` on MT6835 / Mali-G57 MC2):

1. Apply `source/patches/aera-recovery-jail-mali-gpu.patch` to
   `bootable/recovery/aeraui/features/browser/jail_main.cpp` and rebuild
   recovery. It:
   - keeps `/dev/kgsl-3d0` + `freedreno_icd.json` for Adreno devices,
   - binds `/dev/mali0` (plus `/dev/dma_heap/system` or `/dev/ion`) and sets
     `VK_DRIVER_FILES=/usr/share/vulkan/icd.d/panfrost_icd.json` when
     `/dev/mali0` and `panfrost_icd.json` are present,
   - falls back to Mesa `softpipe` if neither matching GPU/ICD pair is present.
   (`jail_policy.hpp` already permits `SYS_ioctl`, and `kbase_kmod` does not
   require `/sys` unless optional `PANVK_KBASE_DVFS` tuning is enabled.)
2. `source/worker.cpp` also probes `/dev/mali0` directly (alongside
   `/dev/kgsl-3d0`) for source-built `aera-browser-worker` binaries.
3. Install `AERA-Browser-1.5.6-mali.aerap` locally in AERA Plugin Manager.

## Using without modifying or rebuilding recovery

Unmodified AERA Recovery's `aera-browser-jail` only bind-mounts `/dev/kgsl-3d0`
(not `/dev/mali0`) and sets `VK_DRIVER_FILES=/usr/share/vulkan/icd.d/freedreno_icd.json`.

To work with an unmodified recovery image:
1. `source/patches/panvk-kbase-aera-kgsl-alias.patch` makes PanVK also probe
   `/dev/kgsl-3d0` as a fallback `mali_kbase` node when `/dev/mali0` is not
   present inside the jail.
2. `source/build-panvk-mali.sh` points `usr/share/vulkan/icd.d/freedreno_icd.json`
   at `/usr/lib/libvulkan_panfrost.so`.
3. On the device (in AERA Terminal or ADB shell, once per boot before opening
   the browser), bind `/dev/mali0` onto `/dev/kgsl-3d0`:

   ```sh
   touch /dev/kgsl-3d0 && mount --bind /dev/mali0 /dev/kgsl-3d0
   ```

   *(Alternative if `mount --bind` is unavailable: `mknod /dev/kgsl-3d0 c $(stat -c '0x%t 0x%T' /dev/mali0) && chmod 0666 /dev/kgsl-3d0`.)*

## Building on GitHub Actions

Trigger **Actions → Build AERA Browser (Mali GPU + Software Fallback) → Run workflow**
(`.github/workflows/build-mali-browser.yml`) to produce `AERA-Browser-1.5.6-mali.aerap`
and `aera-recovery-jail-mali-gpu.patch`.

> Note: the workflow reuses the prebuilt `v1.5.6` `aera-browser-worker` binary;
> `source/worker.cpp` updates apply when rebuilding the worker from source with
> `source/build-worker.sh`.
