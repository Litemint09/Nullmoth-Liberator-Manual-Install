# Intel HD Graphics 5500 (Broadwell, 8086:1616) on Golden Gate with NMXGPU: where it stands

Findings from a few days of testing the NullMoth AMD/Intel test driver (NMXGPU, `source/graphics-test` in liberator) on a Broadwell laptop running macOS 27 (Golden Gate, dual-booted with Tahoe). Dates are 16-18 December 2026.

**Short version:** NMXGPU attaches to the HD 5500, i915 initialises, and the display code finds the connector, but the bridge never publishes a framebuffer. Two attempts to get past the first failure are described below. The second one froze the Mac. Nothing here gives acceleration, and the repo's own documentation does not list Broadwell (Gen8) as a supported NMXGPU or Metal target. I am posting the logs and conclusions in case they help someone else, and because there are a few open questions where a developer who knows the port could save a lot of time.

Both patches below were written with an AI assistant (Claude) from reading the source tree, without a kernel build environment on the author's side. Treat them as untested experiments, not fixes.

---

## 1. Setup

| | |
|---|---|
| GPU | Intel HD Graphics 5500, Broadwell-U (PCI `8086:1616`), reported by i915 as `broadwell/ult`, display version 8.00 |
| OS | macOS 27 (Golden Gate), NMXGPU reports `kernel 27.2`; Tahoe on the same machine |
| Driver | NMXGPU from `liberator-main/source/graphics-test`, built on a separate Intel iMac |
| Kit | `v3-kit/driver_test` with `install-igpu.sh` (payload, MANIFEST, auxiliary kernel collection) |
| Boot args under test | `nmxintel=3 nmxfb_pipe=1` (level 3 hands the outputs to the driver; below 3 the log says "Ask for level 3 to hand the outputs over") |
| Upstream trees the build uses | drm-kmod `c16de0f9fa84f70b9551f69fde837a7f3a73c0e9`, freebsd-src `80bc1d0e3ef732c6b58d13d0f223453a2410d8c1`, linux 6.14 `38fec10eb60d687e30c8c6b5420d86e8149f7557`, MacKernelSDK `3f750085caa17ec3a7880f11c11bf4f48cd6a164` |

Fallbacks kept ready: a boot entry with `nmxintel=2`, and a USB stick that boots the stock path.

---

## 2. What works (from the kernel logs)

At every level the driver gets this far:

```
NullMoth Intel: stolen memory 0xde000000, 32 MiB
NullMoth i915: 12 of 12 init steps ran
NullMoth xkpi: 8086:1616: matched by drmn/8086
drmn0: [drm] Found broadwell/ult (device ID 1616) integrated display version 8.00 stepping N/A
<6>[drm] Initialized i915 1.6.0 for drmn0 on minor 0
NullMoth GPU: driving 8086:1616
```

Other observations:

- The firmware's boot framebuffer is at `0x7f80000000`, inside the GPU's 256 MB window (`0x7f80000000`, +0x10000000). The GPU's MMIO BAR is at `0x7f90000000`, 16 MB. The log first says the console is "outside" the 16 MB window and then "inside" the 256 MB one, which is expected.
- Below level 3 the driver brings i915 up for rendering only ("display kept off: skipping display discovery, the firmware keeps the panel"). That mode ran cleanly with no hang.
- At level 3, display discovery runs and one connector hotplugs:

```
drmn0: [drm] [ENCODER:80:DDI A/PHY A] failed to retrieve link info, disabling eDP
NullMoth xkpi: event DRM.CONNECTOR.HOTPLUG cdev=dri/card0 connector=81
```

So i915 disables the internal panel's eDP link at probe, and the only thing left to light is the connector that hotplugs (id 81).

---

## 3. Timeline of the framebuffer problem

### 3.1 Original behaviour at level 3

```
NullMoth display: the scan-out buffer would not map (102)
NullMoth display: no framebuffer (102)
```

`102` is `EOPNOTSUPP` on macOS. In `nmx_fb_open()` (`override/src/nmx_fb_bridge.c`) the bridge creates its scan-out buffer with `drm_client_framebuffer_create()` and maps it with `drm_client_buffer_vmap()`. My reading is that this fails because i915's GEM objects do not define a `.vmap` function for the DRM helper to call. I could not confirm that in i915's source, because the i915 tree was not in the zip I was working from. The result in 3.2 is consistent with it.

### 3.2 Patch 1: map the buffer through i915's own `pin_map`

`nmx-i915-scanout-vmap.patch` adds `nmx_i915_gem_vmap()` / `nmx_i915_gem_vunmap()` in a new `override/i915/nmx_i915_vmap.c` and makes the bridge call it when the DRM helper answers `EOPNOTSUPP`. The bridge keeps a record of which path it used so teardown unmaps the right way.

Result (kernel log, 17 Dec):

```
NullMoth display: the DRM client cannot map the buffer (102); mapping it through i915
NullMoth display: the scan-out buffer is not physically contiguous (page 1)
NullMoth display: no framebuffer (14)
```

So the 102 is solved, and the next check fails. The bridge publishes the buffer to macOS as one physical range and checks every page, and the dumb buffer is ordinary shmem-backed memory, so its pages are scattered; it already breaks at page 1. (Error `14` is `EFAULT`.)

### 3.3 Patch 2: map it through the GPU aperture

`nmx-i915-scanout-aperture.patch` replaces `nmx_i915_vmap.c`. Instead of a plain `pin_map`, it:

1. locks the object and pins it with `i915_gem_object_pin_to_display_plane(obj, &ww, 1 MiB alignment, NULL, PIN_MAPPABLE)`, the way the display does;
2. maps it with `i915_vma_pin_iomap()`, as Linux's fbdev does. The aperture is a contiguous window of the PCI BAR whatever pages sit behind it, so the contiguity check should pass;
3. falls back to the plain `pin_map` if the aperture path fails, and keeps a small table of which objects were mapped through the aperture so unmap can undo the right thing.

One build issue in this tree: `i915_gem_object_unpin_from_display_plane()` does not exist here (it was removed from newer i915). The unpin is just `i915_vma_unpin(vma)`, which is what `intel_unpin_fb_vma()` does. The attached patch has that fix.

**Result:** with the patched kext confirmed in the auxiliary kernel collection (`grep` of the collection for a string only the new code contains), a level-3 boot froze the Mac. On the next start the driver's boot guard reported:

```
NullMoth GPU: the last attach of 8086:1616 never returned (the Mac stopped or restarted); this GPU stays with macOS.
NullMoth GPU: errors of the last attach: drmn0: [drm] [ENCODER:80:DDI A/PHY A] failed to retrieve link info, disabling eDP
  | NullMoth display: the DRM client cannot map the buffer (102); mapping it through i915
  | drmn0: [drm] *ERROR* 0xffffffc7f0347060V
```

What this tells us, and what it doesn't:

- The new kext was running (the patch-1 message is there), and the freeze happened after it, so it is in or right after the aperture code. That is as precise as I can be.
- The last line is a `drm_err` whose text is lost. The port's print path does not render the `%pV` format, so it prints the pointer and a `V`. I do not know what the error said.
- The driver's saved error journal keeps only the first three error-like lines (240 bytes), and that was the third. Nothing after it was saved, so I do not know whether the aperture mapping succeeded or failed before the freeze. The `drm_info` lines I added to the patch do not match the journal's keywords and were not captured either.
- I did not find a panic report. The folders I listed afterwards were Tahoe's own, not the Golden Gate volume's, and only held shutdown-stall reports. So the Mac froze, and I cannot say whether it was a hang or a panic.

---

## 4. Why I am not continuing with this chip

Reading the repo's documentation after the freeze:

- `source/graphics-test/docs/STATUS.md` and the README list NMXGPU's i915 for **Gen9 and later**; the Intel table starts at Skylake. The port's GMCH stub file says the same: it drives Gen9 and later parts. Broadwell is Gen8 and is not in the table.
- The Metal path loads Mesa's ANV, which the project builds and tests for Gen9 to Xe3. As far as I know, Mesa moved Broadwell and older from ANV to a separate driver (hasvk). I found nothing about hasvk in the repo. So even a working framebuffer would not give Metal on this chip.
- `docs/IGPU-GOLDEN-GATE.md` gives Broadwell the **apple path**: carry the macOS 12 Intel drivers over, after applying the OpenCore Legacy Patcher root patches in Tahoe.
- `docs/ghl-causes-1202.md` lists "HD 5500: NMXGPU probes but does not attach" as an open item. My logs show a different picture: the attach runs through i915 initialisation and reaches display discovery, and the failure is the framebuffer bridge.
- `docs/ACCELERATION.md` says a frame reaching the screen has not been run on any AMD or Intel GPU except one old AMD card, so nothing is proven for Intel hardware yet.

The practical result on this laptop: Golden Gate runs on the firmware framebuffer (System Information shows Intel, 1920 x 1080, 24-bit colour, 7 MB VRAM, and no Metal line). Level 2 is stable, and level 3 is not usable. No acceleration.

---

## 5. Open questions for someone who knows the port

1. **What was the `*ERROR*`?** A `%pV` implementation in the port's print path would make every `drm_err` readable, and would help with every other attach problem too.
2. **Is the GGTT aperture usable on this port?** `_intel_gtt_get()` in `bsdcompat/src/nmx_agp.c` returns `mappable_end = 0`, and `init_ggtt` in the drm-kmod patch only sets up the error-capture slot `if (ggtt->mappable_end)`. If `ggtt->iomap` is not initialised on Gen8, `i915_vma_pin_iomap()` could fault. This is a guess, not something I checked.
3. **Cache level.** Pinning with `pin_to_display_plane` changes the object's cache level. I could not check whether that interacts with the display's own pin later, which can return an error if the object is already pinned.
4. **A stolen-memory scan-out object** (`i915_gem_object_create_stolen`) would be physically contiguous by construction, and the log shows 32 MiB of stolen memory is detected. A 1920 x 1080 XRGB8888 buffer is about 8.3 MB. This was my fallback idea and I did not try it.
5. **Serial or crash output.** Without a panic report or serial console, I cannot say where the freeze was. Breadcrumb prints would not land in the three-line saved journal, because the first three slots are already used before the new code runs.

---

## 6. Things that cost time (maybe useful to others)

- **The build needs four upstream trees at pinned commits** in `/opt/nullmoth/build/gpu-src/` (`kpi/drm-kmod`, `kpi/freebsd-src` sparse, `linux-6.14` sparse, `MacKernelSDK`). `tree-setup.sh` stops with `missing ...` lines until they exist. A plain `git fetch --depth 1` of drm-kmod kept failing here with `curl 92 HTTP/2 stream ... CANCEL`; retrying and/or `http.version HTTP/1.1` is the usual workaround.
- **`/opt/homebrew/bin/python3` is hard-coded** in some build scripts, which does not exist on an Intel Mac with Homebrew in `/usr/local`. A symlink works.
- **The build copy under `/opt/nullmoth/build/gpu-src/xkpi` is separate from the checked-out source.** Patching the checkout does nothing until it is rsynced across and rebuilt.
- **The kit's NMXGPU needs the kit's two extra steps** applied to the source before building: `liberator-igpu27-patches/nmx-display-pipe.patch` (`nmxfb_pipe`) and `liberator-igpu27-tools/patch_nmxgpu_darwin27.py`.
- **`install-igpu.sh` checks every payload file against `MANIFEST`.** Swapping the kext means rewriting its md5 lines. If you do it with a shell loop in zsh the word splitting differs; use bash.
- **Check the installed collection, not just the kext folder.** `grep -c "<a string only the new code has>" "<data volume>/Library/KernelCollections/AuxiliaryKernelExtensions.kc"` told me whether the new code was really installed. My first attempt left the old kext in place: the installer had stopped on a MANIFEST mismatch before changing anything, and the collection still held the old code.
- **A parked driver has to be unparked.** After an attach that never returns, the driver stays off until the NVRAM marker is cleared (`sudo nvram -d nullmoth-gpu-attaching`, or toggling the test driver off and on in the app).
- **Reading Golden Gate's kernel log from Tahoe** works if you copy the Data volume's `private/var/db/diagnostics` and `uuidtext` into a log archive that has an `Info.plist` taken from a small `log collect` on the host, then run `log show --archive`. It saves a lot of switching between systems. Wait at least five minutes after a failed boot before powering off, so the last lines reach the disk.
- **`m27-kernel-log-v2.sh` failed here** with `Failed conversion of '--info' using format '%Y-%m-%d'`, which looks like an empty start-date variable passed straight into `log show --start`. `log show --last boot` avoids it.

---

## 7. Attachments

- `nmx-i915-scanout-vmap.patch` (patch 1)
- `nmx-i915-scanout-aperture.patch` (patch 2, applies on top of patch 1)
- kernel log excerpts from the boots above (filtered with `grep -E "NMXGPU|NullMoth|drmn0|\[drm\]"`)

Both patches apply cleanly to a fresh copy of `source/graphics-test` (patch 1, then patch 2). They have only been compiled on the build Mac. Patch 2 froze the machine on first run, so please do not run it on hardware you cannot afford to power-cycle.
