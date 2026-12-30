# ASUSTOR AS-202TE — reverse engineering & pre-flash simulator

Research workspace for reviving an ASUSTOR AS-202TE (Intel Atom CE5315
"Evansport", 1 GB RAM, 16 MB SPI boot flash, ADM 3.5.9.RWM1, EOL since
2022-09-01) with a modern, maintained Linux (target: Alpine Linux x86 on USB).

**Nothing in this repository writes to a real device.**  The simulator is for
validating custom firmware images and boot ideas offline before touching the
NAS flash.

## Why

ADM 3.5.9.RWM1 is the last official build for the AS-20/30/60 series.  It ships
a Linux 3.4.26 kernel with glibc 2.22, OpenSSL 1.0.2n, PHP 5.6.30, Samba 4.4.3,
OpenSSH 7.9p1, BusyBox 1.19.3, lighttpd 1.4.29 — all EOL and unpatched.  The
goal is to run modern software with security updates instead (Alpine x86 +
modern kernel), keeping the internal disks intact and booting from USB.

## Repository layout

- `docs/DESIGN.md` — 3-layer simulator architecture (L1 formats, L2 fwupdate
  validation, L3 QEMU full-system boot).
- `docs/L2.md` — deep RE notes: official `.img` format, embedded MD5 rule,
  MFH format, `fwupdate` CLI and exit codes, quirks, tests.
- `docs/STATUS.md` — current status / open items.
- `docs/RESEARCH-NOTES.md` — análise comparativa de fontes externas
  (rgsilva.com part 1/2, openHC, mologie, asustor-kbl, hardware).
- `docs/PRIOR-ART.md` — levantamento de trabalhos anteriores de RE em NAS
  ASUSTOR (mologie, liwei/*, openHC, mafredri/*, rgsilva, ruza.eu).
- `docs/MODIFIED-FIRMWARE-PLAN.md` — análise de alterar o firmware para boot
  externo (kexec/USB) e para habilitar HDMI no boot.
- `sim/tools/fwimg.py` — parse/verify/build/sidecar for ASUSTOR ADM `.img`.
- `sim/tools/mfhtool.py` — CEFDK Master Flash Header verifier/re-signer
  (0x1e0 bytes + SHA-256, 4 copies, magic 0xDEADD00D, no RSA).
- `sim/tools/l2test.py` — runs the **real** `/usr/sbin/fwupdate` (i386, from
  ADM 3.5.9.RWM1) under qemu-i386 against synthetic images and checks exit codes.
- `sim/tools/sandbox.sh` — isolated proot + qemu-i386 runner with a private
  tmpfs `/dev/shm` (see docs/L2.md).
- `sim/tools/harness.py` — pure-Python acceptance-check model (used before the
  real binary was runnable).
- `docs/serial-console/` — decodificação do console serial (ttyS0): UART 115200 8N1 com
  **polaridade invertida**, metodologia completa, log de boot decodificado (ADM 3.5.9.RWM1)
  e registros brutos (sanitizados).
- `scripts/inverted-uart.ps1` — ferramenta para ler/enviar no console com polaridade
  invertida via bit-bang no FT232 (800 kbaud), substitui/complementa `serial_listen.ps1`.
- `scripts/install_tooling.sh` — fetches `qemu-user` + `proot` into
  `sim/tools/` without root.
- `scripts/prepare_sysroot.sh` — rebuilds `sim/sysroot` from the official
  `X86_3.5.9.RWM1.img`.
- `scripts/prepare_update_sysroot.sh` — creates `sim/sysroot_update` for
  `fwupdate fwupdate` flow tests.
- `sim/seed/shm/` — synthetic `.nas.summary/.nas.diskstat/.nas.partstat` mocks.

## Quick start (L2)

```bash
# 1. get tooling (network + Debian apt sources; no sudo)
scripts/install_tooling.sh
# 2. download the official AS-202TE image (X86, NOT X64_G1 which is as-6xx)
curl -LO https://downloadgb.asustor.com/download/adm/X86_3.5.9.RWM1.img
sha256sum X86_3.5.9.RWM1.img   # 5d8ccdb96baa840f906cb849675a8850aa9a6925d2628007cf134499108069e1
# 3. extract initramfs and build the mocked sysroot
scripts/prepare_sysroot.sh X86_3.5.9.RWM1.img
# 4. run the L2 test matrix against the real fwupdate
python3 sim/tools/l2test.py
```

Expected: `RESULT: ALL PASS` (same-version=75, newer=0, older=70,
wrong-model=76, wrong-arch=71, bad-md5=74, built-from-scratch=0).

## Key findings so far

- Correct image for AS-202TE is `X86_3.5.9.RWM1.img` (architecture=x86,
  support_models=as-2xx as-3xx).  `X64_G1_3.5.9.RWM1.img` is for AS-6xx/x86_64.
- The ADM `.img` header is 20 lines (`kernel_skip=21` -> `tail -n +21`), then a
  tar with `initramfs`, `builtin.tgz`, `bzImage` and `.cksum`/`.md5sum` sidecars.
- Embedded image MD5 rule: MD5 of the whole file after replacing the 32 hex
  chars after `md5sum=` with `md5("ASUSTOR" + 9 NULs)`
  (`9e43e45f1befa4851add69ce458f9290`).
- MFH blocks: 0x1e0 bytes data + SHA-256 at +0x1e0; 4 copies at +0x000..+0x600;
  no RSA (SHA-256 only), so blocks can be re-signed.
- `fwupdate check_fw_valid` rejects same version (exit 75), too-old (70),
  wrong model (76), wrong arch (71 when checked), bad md5 (74).  A quirk: when
  `support_models` is present, the architecture check is skipped in that path.
- Internal flash holds CEFDK + MFH + kernel + initramfs (mini-OS); full ADM
  rootfs (`builtin.tgz`) lives on the first disk partition.  `libmfh` writes
  SPI flash via `Mfh_Write_MTD`.

## Hardware / safety notes

- Serial header `J1` is 2x4; only one GND found so far; pinout not yet mapped.
  Use 3.3 V FT232 (TX/RX crossed, common GND, never VCC, 1 kΩ series on TX).
- The UART/CEFDK console is the recovery path; do not write to the flash
  before a full dump and a verified recovery path.
- No vendor binaries, firmware images or extracted rootfs are committed here.
