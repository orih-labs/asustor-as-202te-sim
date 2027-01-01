# asleddrv.ko reverse engineering — LED → GPIO map

`asleddrv.ko` (ASUSTOR license, no published source) is the only proprietary
piece of the board-support stack without GPL source. This note records the
clean-room RE of the module from the official ADM 3.5.9.RWM1 image and the
resulting LED→GPIO map used by the Alpine reimplementation.

Module: `extracted/initramfs_root/lib/modules/3.4.26/asleddrv.ko`
(11 876 bytes, vermagic `3.4.26 SMP preempt mod_unload ATOM`).

## Module surface (confirmed from disassembly)

- `init_module`: `create_proc_entry("asled", 0664, NULL)`; `pci_get_device(0x8086, 0x2e67)` (CE GPIO
  controller); reads BAR0 from PCI config `0x10` (masked to 0x100), `ioremap_nocache`;
  `proc_create`-style file ops: `procfs_read` / `procfs_write`.
- `/proc/asled` text format (from `procfs_read` format strings):
  ```
  ################################################
  LED <n> Mode = 0x%08X
  LED <n> Flag = 0x%08X
  LED <n> Status = 0x%08X
  LED <n> pActivity = 0x%08llX
  LED <n> HardwareType = 0x%08X
  LED <n> GpioGroup = 0x%08X
  LED <n> Gpio = 0x%08X
  LED <n> ActivityMsecs = 0x%08X
  LED <n> BlinkMsecs = 0x%08X
  ...
  204RS Model = %d
  ```
  followed by writable fields: `Mode Flag HardwareType GpioGroup Gpio
  ActivityMsecs BlinkMsecs VendorId DeviceId Port`.
- `as_set_led(led, state)` (0x0c) writes the CE5300 GPIO register:
  bank base = `io_base + GpioGroup<<5`, reads/writes the bank OUT register,
  `Gpio` field is used as a **bit mask** (not an index):
  ```
  ebx = .data + 0x134 + led*0x4c       // entry + 0x34
  group = *(u8 *)(ebx + 0)             // entry+0x34  GpioGroup
  mask  = *(u32 *)(ebx + 4)            // entry+0x38  Gpio
  reg   = readl(io_base + (group << 5)) // bank OUT register
  if (Flag & 1) active-low handling...
  ```
- `as_led_settings[8]` table at `.data + 0x100`, stride **0x4c** (76 bytes),
  8 entries (`cmp $7` bound in `as_led_set_timer` / `as_led_timer_func`).
- `as_sw_activity_callback` hooks AHCI/ATAPI activity: entries with a
  non-zero `pActivity` reference a block device and react to I/O.

## Extracted LED descriptor table (initial values)

Fields at offsets from entry base: `+0x20 Flag`, `+0x24 Status`, `+0x28
pActivity (u64)`, `+0x30 Mode`, `+0x34 GpioGroup (u8)`, `+0x38 Gpio (mask)`,
`+0x3c ActivityMsecs`, `+0x40 BlinkMsecs`, `+0x44 VendorId:DeviceId`
(`0x0c828086` = `8086:0c82`, `0x06121b21` = `1b21:0612`).

| LED | GpioGroup | Gpio mask | GPIO (bank*32+bit) | Flag | Activity source |
|---|---|---|---|---|---|
| 0 | 0 | `0x08000000` | **27** | 0x1 | 8086:0c82 |
| 1 | 0 | `0x10000000` | **28** | 0x1 | — |
| 2 | 0 | `0x02000000` | **25** | 0x1 | 8086:0c82 |
| 3 | 0 | `0x04000000` | **26** | 0x1 | — |
| 4 | 0 | `0x20000000` | **29** | 0x1 | 1b21:0612 |
| 5 | 0 | `0x40000000` | **30** | 0x1 | — |
| 6 | 0 | `0x80000000` | **31** | 0x1 | 1b21:0612 |
| 7 | 1 | `0x00000001` | **32** | 0x1 | — |

All LEDs `Flag = 0x1` (active-low handling in `as_set_led`), `Mode = 0x2`
initially (timer-driven), `ActivityMsecs = BlinkMsecs = 0x32` (50 ms).

Reading the table: `GpioGroup` indexes the CE5300 public GPIO bank
(0x20 stride: OUT/OUT_EN/INPUT/…); the mask is the bit inside that bank's
32-bit register. The GPIO controller is the one ported in
`drivers-ce/gpio/intelce-gpio.c` (PCI `8086:2e67`, 4 banks × 32).

## Notes / open items

- The *logical* names (power/status/HDD-eject…) are assigned by the vendor
  userspace (`emboardmand`/`ledctrl` writing `LED <n> …` to `/proc/asled`);
  the driver itself only knows indices 0..7. `emboardmand` drives indices
  0,1,2,3,4,5,7 via `Hal_Led_Set_Mode(idx, mode)`; HDD activity LEDs use
  the `pActivity`-hooked entries (0,2,4,6 — two AHCI sources + two ASMedia
  1061 sources).
- GPIO 25..31 are bank0 bits 25..31; GPIO 32 is bank1 bit 0. In `ce5300-gpio`
  mux semantics these are plain GPIOs (no special mux bits listed in the
  CE5300 mux table for 25..32).
- A future LED daemon in Alpine should reproduce `/proc/asled` semantics
  (or drive the gpiochip sysfs/chardev directly using the table above).
  `tools/asled/asled-led.sh` implements the basic `on|off|blink` operations
  with this map via the legacy sysfs GPIO interface.

## Evidence offsets (in asleddrv.ko)

| Item | File offset / vaddr |
|---|---|
| `as_set_led` | `.text` 0x0c (GpioGroup at entry+0x34, mask +0x38) |
| `as_led_set_timer` | `.text` 0x343 (stride 0x4c, bound 7) |
| `as_led_timer_func` | `.text` 0x418 (Mode/Status/LED states) |
| `procfs_read` | `.text` 0x106 (format strings) |
| LED table | `.data` 0x100 (file 0x1380), 8 × 0x4c |
| `init_module` | `.init.text` 0x0 (PCI 8086:2e67, BAR 0x100) |
