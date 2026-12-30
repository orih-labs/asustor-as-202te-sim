# Status

## Done

- Official AS-202TE image downloaded/extracted: `X86_3.5.9.RWM1.img`
  (kernel 3.4.26 i686, BusyBox 1.19.3, glibc 2.22, OpenSSL 1.0.2n,
  OpenSSH 7.9p1, PHP 5.6.30, Samba 4.4.3, lighttpd 1.4.29).
- RE of `fwupdate`/`libnasman`/`libmfh`: flow, checks, embedded image MD5
  rule, MFH format/entries/signature.
- Serial console decoded (user push `2bb47ee`): `ttyS0` is **115200 8N1 with
  inverted polarity**; full boot log captured and sanitized in
  `docs/serial-console/`. CEFDK/BIOS v0.28, RedBoot 1.0023, Linux 3.4.26,
  ADM 3.5.9.RWM1 and an interactive root console prompt are visible.
- Serial boot log gives the actual flash offsets: kernel `0x170aae`
  (0x27c730), initramfs/ramdisk `0x3ed1de` (0xc12278), `bl_params`
  `0xb15f0` (0x80000), script ending at kernel start.
- Simulator L1/L2 in `sim/`:
  - `tools/fwimg.py` — `.img` parse/verify/build/sidecar (build accepted by
    real `fwupdate`).
  - `tools/mfhtool.py` — raw MFH parse/build/verify/re-sign/selftest
    (4 copies at 0x80000, 0x14 header, 32-byte entries, SHA-256 at +0x1e0).
  - `tools/sandbox.sh` — proot + qemu-i386 isolation with private tmpfs
    `/dev/shm`.
  - `tools/l2test.py` — `check_fw_valid` exit-code matrix: ALL PASS (9 cases).
  - `tools/l2update.py` — **full simulated `fwupdate fwupdate` flow PASS**:
    real fwupdate writes MFH, kernel, ramdisk, autoscript and sysparam into a
    fake 16 MB MTD with reconstructed AS-202TE layout (exit 0).
  - `mtdmock/fakemtd.c` — freestanding i386 `LD_PRELOAD` shim for
    `MEMGETINFO`/`MEMERASE`.
- `docs/L2.md` documents the whole L2 stack, MFH format, reconstructed flash
  layout and test result.
- `docs/serial-console/` contains the decoded boot log, methodology, raw
  captures, and `NEXT-STEPS.md` with the read-only flash dump plan.
- Repository synced at https://github.com/orih-labs/asustor-as-202te-sim.

## Blockers / open items

- **Full real 16 MB SPI flash dump** not yet obtained. Needed to confirm the
  unknown MFH entry ranges and to make a recovery backup before any write.
- Serial **TX** path (`inverted-uart.ps1 send/terminal`) still needs a live
  check (press Enter at the ADM console prompt) and confirmation of the
  board-side RX/TX wiring.
- Unknown MFH entries in `0x80800..0xb15f0`, `0x1315f0..0x170a04` and the
  trailing `0xaa` bytes at `0xffff56..0x1000000`. (The `0..0x80000` CEFDK
  region is inferred from `mfh_cefdk_stages_3` in `libmfh.so`: six stage
  entries totaling exactly `0x80000`; see `docs/L2.md`.)
- HDMI boot console still requires a custom kernel display/fbcon port
  (stock kernel lacks fbcon/simplefb; SMD/GDL modules are proprietary and
  loaded late in Media mode).
- L3 (QEMU full-system) validation of the custom bootstrap `.img`
  (`bzImage` with `CONFIG_KEXEC=y` + USB initramfs scanning by UUID/label,
  then kexec into Alpine) not started yet. Host gcc 14/binutils 2.44 also
  needs an older i686 toolchain (or small kernel build patches) for the
  `asustor-kbl` 3.4.26 tree; see `docs/MODIFIED-FIRMWARE-PLAN.md`.
- Do **not** write real SPI flash until a full dump/backup and recovery path
  are proven.
