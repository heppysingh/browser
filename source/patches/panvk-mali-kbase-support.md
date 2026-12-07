# Mali GPU support via Mesa PanVK (`mali_kbase`)

This build replaces the Adreno Turnip Vulkan ICD (`libvulkan_freedreno.so`)
with a pure-musl ARM64 **Mesa PanVK** Vulkan ICD (`libvulkan_panfrost.so`)
built from [`zenithblue-oss/panvk-kbase-android`](https://github.com/zenithblue-oss/panvk-kbase-android)
(universal `g615-v11-csf` profile covering Mali Bifrost v6/v7, Valhall v9 JM
including MediaTek MT6835 Mali-G57 MC2, and Valhall/5th-Gen v10–v14 CSF).

WebKit's compositing pipeline becomes:

```text
WebKit coordinated graphics -> Mesa EGL (surfaceless) -> Zink -> PanVK (mali_kbase) -> /dev/mali0
```

Mesa 26.2.2 is still built with `-Dgallium-drivers=zink,softpipe`, so if
`/dev/kgsl-3d0` is not backed by a Mali kbase device (or PanVK fails), Mesa
`eglInitialize()` automatically falls back to `softpipe` CPU rendering.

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
(`.github/workflows/build-mali-browser.yml`) to produce `AERA-Browser-1.5.6-mali.aerap`.
