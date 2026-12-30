# External research notes and comparison

## rgsilva.com — Reverse engineering ASUSTOR's NAS firmware

Sources analyzed:
- Part 1: https://rgsilva.com/blog/running-my-nas-os-on-a-vm-part-1/
- Part 2: https://rgsilva.com/blog/running-my-nas-os-on-a-vm-part-2/

### Model/hardware in the article
- **AS3104T** (x86_64, ADM 3.5.4.RE11, kernel 4.14.x), **not** the AS-202TE.
- Boot storage: an **internal ADATA IUM01-512MFHL USB stick (512 MB)** with
  GPT + EFI partition + **GRUB** (`grub.cfg` with `serial --unit=0
  --speed=115200`, `linux (hd0,gpt2)/bzImage console=ttyS0,115200n8`,
  `initrd`). Two ~244 MB partitions with firmware copies.
- Therefore the boot chain is **GRUB/EFI + USB DOM**, very different from the
  AS-202TE (16 MB SPI NOR + CEFDK/MFH). What is reusable are the RE ideas
  (initramfs, libnasman, shared memory, VM patches), not the disk offsets or
  bootloader.

### What matches our AS-202TE (ADM 3.5.9)
- `.img` = shell header + tar with `bzImage`, `initramfs`, `builtin.tgz` and
  `.cksum`/`.md5sum` sidecars (the article used `dd`/`binwalk`; we use
  `tail -n +21 | tar`).
- **Shared memories** created by `Create_Nas_Summary` (in `nasmand`):
  - `.nas.summary` = **0x3a18** (14872) bytes; `_T_NAS_PROP_` starts at
    `base+0x0c`; `_T_NAS_STAT_` at `base+0xb8` (from `Dump_Nas_Summary`).
  - `.nas.diskstat` = **0xee0** (3808) bytes.
  - `.nas.partstat` = **0xff0** (4080) bytes.
  - `struct _T_NAS_PROP_ + 0x04` = SATA port count
    (file = `0x0c + 0x04 = 0x10`); this matches our earlier guess of
    `shared+0x10`, and the model at `struct+0x78` (file `0x84`), confirmed by
    disassembly in ADM 3.5.9.
- The article used `LD_PRELOAD` to:
  - bypass `Is_System_Disk_Available` in `nasmand` (return 0) so it creates
    the shared memories in the VM;
  - patch `Probe_Booting_Device` reading `__patch-system-disk` from cmdline;
  - patch `Probe_Nas_Pch`/PCI ID list (`8086:0601`, etc.) and
    `Probe_Nas_Attribute` for the VM hardware.
- Our AS-202TE (kernel 3.4.26, libnasman from 3.5.9) has the same API family
  (`Lookup_Nas_Info`, `Create_Nas_Summary`, `Probe_Nas_Pch`,
  `Probe_Booting_Device`, `Lookup_Nas_Property`, `Lookup_Nas_Disk_Info`).

### Differences that matter for our plan
- AS-202TE has no GRUB/EFI/USB DOM; boot is CEFDK in SPI NOR + MFH, with
  kernel/initramfs in flash and `builtin.tgz` on disk
  (`/volume0/usr/builtin`).
- The article boots ADM itself (modified) in QEMU x86_64; our final goal is a
  modern i386 Alpine via USB/kexec, but the **L3** technique (booting kernel +
  initramfs in QEMU system) applies: we can use QEMU i386 with the extracted
  `bzImage`/`initramfs` to validate boot and capture serial.
- The article shows `Probe_Nas_Pch` requires specific PCI IDs (Intel PCH
  8086:0601) and `libnasman` uses `/sys/block` to detect SATA; in QEMU this
  fails without mocks/patches. In our case CEFDK/CE5315 SoC also needs
  specific drivers/mocks (see openHC).
- The article confirms `fwupdate`/`nasmand`/`stormand` are central binaries of
  the ADM ecosystem; replacing/patching daemons is an L3 option to get a
  shell/console in the VM, analogous to what openHC does with autoscript.

### Impact on our L2 simulator
- We adjusted `scripts/make_seed_shm.py` to generate `.nas.summary` with
  0x3a18 bytes (previously 0x400), `.nas.diskstat` 0xee0, `.nas.partstat`
  0xff0, and fill `shared+0x10` (SATA count) = 2 and the model at `0x84`.
- This does not change `check_fw_valid` (already validated), but makes the
  mock more faithful for the update flow (`Lookup_Nas_Property`/`Disk_Info`)
  and eventual L3 VM.

## rgsilva/asustor-tools

Repository: https://github.com/rgsilva/asustor-tools (cloned at
`/tmp/opencode/asustor-tools`, commit `b4b7d4e`).

Contents: only `fan-control.c`, `build.sh` and `README.md`. It is a fan
control tool (temperature->PWM curve) for the AS3104T (ADM >=4.0.0), not a
simulator. It uses symbols from ASUSTOR proprietary libs via `extern`:
- `Hal_Fan_Get_Raw_Value`, `Hal_Fan_Set_Raw_Value` (libnhal)
- `Hal_Sensor_Get_Thermal_Status` (`_Z29Hal_Sensor_Get_Thermal_Status18HAL_EN_SENSOR_TYPERi`)
- `Hal_Disk_Get_Temperature`, `Get_Disk_Device_Name`
  (`_Z20Get_Disk_Device_NameiiPc`)

`build.sh` compiles with `gcc` (in the author's Ubuntu 20.04 container)
linking against **all** NAS libs mounted at `/mnt/lib` (`libnhal.so`,
`libnasman.so`, `libndal.so`, libmfh is not listed, etc.). The README says the
code is free to use with credit.

### Relevance to the AS-202TE
- Confirms the ABI/export pattern of ASUSTOR libs (`Hal_*`, `Ndal_*`,
  `Lookup_Nas_*`) that we are already mapping in the 3.5.9 initramfs.
- Suggests a practical route to build **i386** helpers/preloads (our case)
  later: use an i386 container/toolchain with the ADM 3.5.9 libs as sysroot
  (or compile freestanding with `-nostdlib`), allowing the MTD mock
  (`LD_PRELOAD`) and fan/LED control in Alpine.
- On the AS-202TE, ADM 3.5.9 fan/LED handling also involves the USB driver
  `au6004t.ko` and `fanctrl`/`ledctrl`; the `libnhal` API may differ from the
  AS3104T (ADM 4.x). Validate at runtime before reusing.
