# Pre-flash simulator — AS-202TE / ADM 3.5.9.RWM1

Goal: validate **before writing any byte to the NAS flash** that
(a) a custom ADM image would be accepted by the real `fwupdate`,
(b) the reconstructed MFH block passes CEFDK's SHA-256 verification, and
(c) the bootstrap + Alpine USB boot chain actually boots. Nothing here
touches hardware.

## Layered architecture

```
sim/
  DESIGN.md                 <- this document
  tools/
    fwimg.py                <- L1: .img format (parse/verify/build/sidecar)
    mfhtool.py              <- L1: MFH raw format (parse/build/verify/resign/selftest)
    harness.py              <- L2: pure-Python acceptance model (early work)
    l2test.py               <- L2: real fwupdate check_fw_valid test matrix
    l2update.py             <- L2: real fwupdate full update-flow test with fake MTD
    sandbox.sh              <- proot + qemu-i386 isolated runner
  mtdmock/fakemtd.c         <- i386 LD_PRELOAD MTD ioctl shim
  seed/shm/                 <- synthetic NAS shared memories/semaphores
  sysroot/, sysroot_update/ <- extracted ADM initramfs + mocks (gitignored)
```

## Layer L1 — file formats (done)

### ADM `.img`

Facts from `fwupdate`/`libnasman` RE and observation of
`X86_3.5.9.RWM1.img`:

- Shell-script text header of **exactly 20 lines** (`kernel_skip=21` ->
  `tail -n +21`), followed by a **tar** containing:
  `initramfs`, `initramfs.cksum`, `initramfs.md5sum`,
  `builtin.tgz`, `builtin.tgz.cksum`, `builtin.tgz.md5sum`,
  `bzImage`, `bzImage.cksum`, `bzImage.md5sum`.
- Header keys: `image_type=firmware`, `architecture=x86`,
  `support_models=as-2xx as-3xx`, `version`, `base_version`,
  `initramfs_size/initramfs_skip`, `builtinfs_size/builtinfs_skip`,
  `kernel_skip`, `body_skip`, `script_line`, `md5sum`.
- **Embedded header MD5 rule** (`0x8050ea0`): replace the 32 hex chars after
  `md5sum=` with `md5("ASUSTOR" + 9 NULs)` =
  `9e43e45f1befa4851add69ce458f9290`, MD5 the whole file, restore the field,
  compare.
- **Component MD5 check** (`Check_Firmware_Md5sum`): compares
  `md5(file)` with the first line of the sidecar `<file>.md5sum` (the sidecar
  is inside the tar for the three components).
- `fwimg.py` implements parse/verify/build/sidecar. `fwimg.build` produces an
  `.img` accepted by the real `fwupdate` (`check_fw_valid` exit 0).

### MFH block (SPI flash, offset 0x80000)

Facts from `libmfh.so` symbols/disassembly, confirmed by boot log and network:

- At flash `0x80000`: **4 redundant 0x200-byte copies** (`+0x000`, `+0x200`,
  `+0x400`, `+0x600`).
- Per-copy 0x14-byte header: present flag `1`, reserved `0`, next-copy
  absolute flash address (`0x80200`, `0x80400`, `0x80600`, `0`), entry count,
  boot-list index count.
- Entries are **32 bytes**: `type`, `id`, `flags` (`0x80000000` = active),
  `offset`, `size`, and a **12-byte label**.
- Per-copy `SHA-256` of the first `0x1e0` bytes stored at `+0x1e0`. No RSA;
  signatures can be recomputed by us.
- `0xDEADD00D` is only the in-memory empty-slot sentinel in libmfh, not the
  raw magic.
- Reconstructed AS-202TE layout from the serial boot log:
  `bl_params` at `0xb15f0` size `0x80000`; `script` at `0x170a04` size
  `0xaa`; `kernel` at `0x170aae` size `0x27c730`; `ramdisk` at `0x3ed1de`
  size `0xc12278`.

## Layer L2 — fwupdate acceptance and update flow (done in emulation)

`harness.py` was the early pure-Python model of the checks. It has been
superseded by running the **real binary** in the sandbox:

1. `l2test.py` — `check_fw_valid` exit-code matrix (9 cases), ALL PASS.
2. `l2update.py` — real `fwupdate fwupdate` with fake `/dev/mtd0`,
   `libfakemtd.so`, reconstructed signed MFH, fake `/proc/socinfo`, fake
   NAS shared memories and semaphores. It completes exit 0 and writes matching
   MFH entries, autoscript, sysparam, kernel and initramfs into the fake
   flash. PASS.

See `docs/L2.md` for the full details.

## Layer L3 — full-system boot (pending)

- **QEMU** (`qemu-system-i386`, TCG) with:
  - a virtual disk containing the ADM disk layout;
  - a "USB" drive with the Alpine image;
  - bootstrap kernel + equivalent cmdline;
  - serial redirected to a file (`-serial file:...`).
- Goal: see the bootstrap initialize USB/ext4, run `kexec`, and boot Alpine to
  a login prompt without hardware. If the bootstrap works in QEMU, it is
  strong evidence before writing/flashing.
- Known limitation: QEMU does not emulate CEFDK quirks (e820, copy window,
  `pci=realloc,nocrs`); final validation must still happen on real hardware
  over the serial console.

## Current state / readiness criteria

| Item | State |
|---|---|
| `fwimg.py` parse/verify/build/sidecar | implemented; tested against real fwupdate |
| `mfhtool.py` raw MFH parse/build/resign/selftest | implemented; selftest PASS |
| `l2test.py` real `check_fw_valid` matrix | implemented; ALL PASS (9 cases) |
| `l2update.py` real full update flow on fake flash | implemented; PASS |
| Reconstructed flash/MFH layout | confirmed for kernel/ramdisk/bl_params/script; unknown gaps await real dump |
| Real serial console | decoded (115200 8N1 inverted); root shell/RedBoot visible |
| Full real flash dump | pending (blocked only on interactive serial TX check) |
| QEMU L3 boot of bootstrap + Alpine | pending |

**Golden rule:** none of these layers has permission to write to `/dev/mtd*`,
`/dev/sd*` or the NAS COM port. Only files inside `sim/` (and `/tmp/opencode`)
are touched.
