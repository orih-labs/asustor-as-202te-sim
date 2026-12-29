# STATUS do simulador (histórico de sessão)

## Feito
- Imagem oficial do AS-202TE baixada/extraída: `X86_3.5.9.RWM1.img`.
- RE de `fwupdate`/`libnasman`/`libmfh`: fluxo, checks, MD5 embutido (regra
  ASUSTOR+9 NULs), MFH SHA-256 4 cópias sem RSA.
- Simulador L1/L2 em `sim/`:
  - `tools/fwimg.py` — parse/verify/build/sidecar de `.img` (build testado
    contra o fwupdate real: aceito).
  - `tools/mfhtool.py` — verify/show/resign MFH (selftest PASS).
  - `tools/sandbox.sh` — sandbox proot + qemu-i386 + tmpfs privado `/dev/shm`.
  - `tools/l2test.py` — matriz do `check_fw_valid` real: ALL PASS (9 casos).
  - `seed/shm/` — mocks `.nas.summary/.nas.diskstat/.nas.partstat`.
- `L2.md` documenta ambiente, códigos de saída, quirks e resultado do fluxo
  `fwupdate fwupdate` (parou por mock sem discos/volumes).
- `sysroot_update/` — cópia para testes de update (com busybox applets
  instalados via `busybox --install -s`).

## Pendências / bloqueios
- Mock de disco/volume nas shared memories para o fluxo de update chegar à
  extração/MFH; mock de `/dev/mtd`/`/proc/mtd_access`.
- L3 (QEMU system): instalar/extrair `qemu-system-i386` e validar boot do
  bootstrap+Alpine em VM.
- Hardware: pinagem do J1 (2x4, 1 GND), loopback FT232, captura serial 115200.
