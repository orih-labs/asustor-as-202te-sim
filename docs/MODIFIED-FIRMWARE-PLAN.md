# Modifying the original firmware: external boot and boot-time HDMI

## 1. External boot by modifying the firmware

### What the original firmware allows

- The ADM 3.5.9 kernel is a customized 3.4.26; the extracted vmlinux has **no
  kexec support** (only unrelated `forkexec_idx`; no kexec symbols). So a
  modified initramfs on the original kernel **cannot** load a modern kernel
  via kexec.
- With only the original initramfs modified (same bzImage), one can mount USB
  and `pivot_root`/`chroot` into an Alpine rootfs — but the kernel stays
  3.4.26 (no security fixes; does not meet the goal).
- The `.img` format accepts replacing `bzImage` and `initramfs` (`fwupdate`
  only validates header/architecture/model/version/MD5; `fwimg.py build`
  already generates an `.img` accepted by the real `fwupdate` in the L2
  simulator).
- The serial boot log (`docs/serial-console/`) and L2 simulation now give the
  real flash layout: MFH at `0x80000`, `bl_params` at `0xb15f0` (0x80000),
  script at `0x170a04` (0xaa), kernel at `0x170aae` (0x27c730), ramdisk at
  `0x3ed1de` (0xc12278). The real `fwupdate` update flow ran end-to-end in the
  simulator and wrote exactly these offsets (`sim/tools/l2update.py` PASS).

### Viable path for a modern external boot

1. Build a small **i386 bzImage** bootstrap with:
   - `CONFIG_KEXEC=y`;
   - USB (EHCI/Etron xHCI/UAS/storage), ext4/vfat, SCSI/block;
   - embedded initramfs (BusyBox + kexec) — base: `liwei/asustor-kbl`
     (`arch/x86/configs/kbl_defconfig` already has `USB_ETRON_HCD`,
     `USB_ETRON_UAS`, `USB_STORAGE`, `EXT4_FS`, `KEXEC`).
2. Adjust the bootstrap initramfs boot script to:
   - look for the USB by UUID/label (the original `kbl/init` only tests
     `/dev/sda1`/`sdb1`; with internal disks the USB may be `sdc`/`sdd`);
   - mount it, read `/boot/bzImage`, `/boot/ramdisk`, `/boot/cmdline` and run
     `kexec -l ...; kexec -e` into Alpine.
3. Package the new `bzImage` + `initramfs` into `.img` with `fwimg.py build`
   (keeping the original `builtin.tgz` or a dummy) and flash via `fwupdate`
   (or the CEFDK/MFH path).
   - Toolchain note: **solved** — `bootstrap/patches/asustor-kbl-modern-gcc.patch`
     plus the build flags in `scripts/build_bootstrap.sh` make the 3.4.26 tree
     build with gcc 14/binutils 2.44 (small asm/constraint/PIE fixes; see
     `docs/BOOTSTRAP.md`).
   - Status: the patched stage-1 `bzImage` + external initramfs (`bootstrap/init`,
     USB-by-UUID/label kexec) build cleanly, pass the QEMU L3 test against the
     official ADM kernel as stage 2, and the custom 3.6.0.RAAA `.img` passes
     the real `fwupdate` update flow in the L2 sandbox. Full QEMU L3 now also
     boots **Alpine Linux 3.25.1 x86** (`7.3.9-0-lts` + initramfs + ext4 root)
     to userspace on ttyS0 (`scripts/test_alpine_l3.sh` PASS). Remaining
     offline: turn the test Alpine image into a persistent production USB setup
     (OpenRC/network/SSH/storage/fan/LEDs), then test on real hardware after
     the flash dump.
4. **Safety prerequisites:** working serial console + full 16 MB flash dump +
   tested recovery before any write. The serial RX path is working and shows
   the root console/CEFDK/RedBoot shells; the immediate next step is the
   read-only dump via `docs/serial-console/NEXT-STEPS.md`. Until that dump is
   captured, stick to L2 simulation.

## 2. Enabling HDMI during boot (in addition to serial)

### What was discovered in firmware 3.5.9

- CEFDK only talks to `ttyS0` at 115200 (there is no BIOS/UEFI with HDMI
  console).
- Kernel 3.4.26 has **no fbcon/simplefb/vesafb** and no built-in CE5300
  display driver; only generic DRM core. CE5300 video output is provided by
  proprietary **SMD/GDL** modules in the full rootfs
  (`/usr/builtin/lib/modules/smd`: `pd_hdmi.ko`, `gdl_server.ko`, `galcore.ko`,
  `pvrsrvkm.ko`, `ismd*`, `ismdvid*`, `platform_config.ko`, etc.), loaded by
  `/usr/builtin/etc.default/init.d/S99intel_smd_init`.
- That script only runs when `chknasmode` (`Check_Nas_Mode` in `libnasman`)
  detects **Media mode**. `Check_Nas_Mode` reads `/proc/cmdline` (`phymem=` and
  `memmap=`); the firmware contains strings `phymem=1024M`,
  `memmap=1023M@1M` (Pure NAS) and `memmap=711M@1M` (Media mode, ~312 MB
  carve-out for media). The captured boot log shows
  `memmap=128K@128K memmap=711M@1M vmalloc=586M`, i.e. the booted system used
  the Media-mode-style memory map.
- `hdmi_hpd.cfg` in the image contains `hdmi_video_pref enabled = 0`
  (modules loaded only on demand/portal).

### Consequence

- Merely changing `console=ttyS0` to `console=tty0` on the kernel cmdline will
  **not** show anything on HDMI: there is no framebuffer console or display
  driver in the original kernel.
- To get **boot logs on HDMI**, a custom kernel with CE5300 display support +
  fbcon/simplefb is required (openHC has display/KMS work for the same CE5300
  SoC on a Control4 board; porting it to ASUSTOR is a separate sub-project),
  or load the SMD/GDL modules very early and write to a framebuffer via
  proprietary ioctl (complex and dependent on the Media-mode memory layout).
- Enabling Media mode/portal later inside ADM is possible in theory, but it
  does not give a boot console (CEFDK/early kernel still serial only).

## Recommendation

Prioritize path 1 (bootstrap kexec replacing the firmware `bzImage`/`initramfs`)
for modern external boot; leave HDMI as a separate kernel display port
(openHC as base). Nothing must be written to the real flash before a working
serial console + full dump/backup and tested recovery. The serial RX path is
now decoded; the next hardware step is the read-only flash dump.
