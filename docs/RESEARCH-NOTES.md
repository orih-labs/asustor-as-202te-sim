# Notas de pesquisa externa e comparação

## rgsilva.com — Reverse engineering Asustor's NAS firmware

Fontes analisadas:
- Parte 1: https://rgsilva.com/blog/running-my-nas-os-on-a-vm-part-1/
- Parte 2: https://rgsilva.com/blog/running-my-nas-os-on-a-vm-part-2/

### Modelo/hardware do artigo
- **AS3104T** (x86_64, ADM 3.5.4.RE11, kernel 4.14.x), **não** o AS-202TE.
- Armazenamento de boot: um **pen drive USB interno A-DATA IUM01-512MFHL
  (512 MB)** com GPT + partição EFI + **GRUB** (`grub.cfg` com `serial --unit=0
  --speed=115200`, `linux (hd0,gpt2)/bzImage console=ttyS0,115200n8`,
  `initrd`). Duas partições de ~244 MB com cópias do firmware.
- Portanto o boot chain é **GRUB/EFI + USB DOM**, muito diferente do
  AS-202TE (SPI NOR 16 MB + CEFDK/MFH). O que é reutilizável são as ideias de
  RE (initramfs, libnasman, shared memory, patches para VM), não os offsets
  de disco nem o bootloader.

### O que confere com o nosso AS-202TE (ADM 3.5.9)
- `.img` = header shell + tar com `bzImage`, `initramfs`, `builtin.tgz` e
  sidecars `.cksum`/`.md5sum` (o artigo usou `dd`/`binwalk`; nós usamos
  `tail -n +21 | tar`).
- **Shared memories** criadas por `Create_Nas_Summary` (em `nasmand`):
  - `.nas.summary` = **0x3a18** (14872) bytes; `_T_NAS_PROP_` começa em
    `base+0x0c`; `_T_NAS_STAT_` em `base+0xb8` (do `Dump_Nas_Summary`).
  - `.nas.diskstat` = **0xee0** (3808) bytes.
  - `.nas.partstat` = **0xff0** (4080) bytes.
  - `struct _T_NAS_PROP_ + 0x04` = contagem de portas SATA
    (arquivo = `0x0c + 0x04 = 0x10`); isto bate com o nosso palpite
    anterior de `shared+0x10` e com o modelo em `struct+0x78` (arquivo
    `0x84`), confirmado por disassembly no ADM 3.5.9.
- O artigo usou `LD_PRELOAD` para:
  - bypassar `Is_System_Disk_Available` no `nasmand` (retornar 0) e assim
    permitir que ele crie as shared memories no VM;
  - patch de `Probe_Booting_Device` lendo `__patch-system-disk` da
    cmdline;
  - patch de `Probe_Nas_Pch`/lista de PCI IDs (`8086:0601`, etc.) e
    `Probe_Nas_Attribute` para o hardware da VM.
- Nosso AS-202TE (kernel 3.4.26, libnasman da 3.5.9) tem a mesma família de
  APIs (`Lookup_Nas_Info`, `Create_Nas_Summary`, `Probe_Nas_Pch`,
  `Probe_Booting_Device`, `Lookup_Nas_Property`, `Lookup_Nas_Disk_Info`).

### Diferenças que importam para o nosso plano
- AS-202TE não tem GRUB/EFI/USB DOM; o boot é CEFDK na SPI NOR + MFH, com
  kernel/initramfs na flash e `builtin.tgz` no disco (`/volume0/usr/builtin`).
- O artigo boota o próprio ADM (modificado) em QEMU x86_64; nosso objetivo
  final é Alpine/i386 moderno via USB/kexec, mas a técnica de **L3** (bootar
  kernel + initramfs em QEMU system) é aplicável: podemos usar QEMU i386 com
  o `bzImage`/`initramfs` extraídos para validar o boot e capturar serial.
- O artigo mostra que `Probe_Nas_Pch` exige IDs PCI específicos (Intel PCH
  8086:0601) e que `libnasman` usa `/sys/block` para detectar SATA; em QEMU
  isso falha sem mocks/patch. No nosso caso o CEFDK/SoC CE5315 também precisa
  de drivers/mocks específicos (ver openHC).
- O artigo confirma que `fwupdate`/`nasmand`/`stormand` são binários centrais
  do ecossistema ADM; substituir/patchear daemons é uma opção de L3 para
  obter shell/console no VM, análoga ao que o openHC faz com autoscript.

### Impacto no nosso simulador L2
- Ajustamos `scripts/make_seed_shm.py` para gerar `.nas.summary` com
  0x3a18 bytes (antes 0x400), `.nas.diskstat` 0xee0, `.nas.partstat` 0xff0,
  e preencher `shared+0x10` (SATA count) = 2 e o modelo em `0x84`.
- Isso não muda o `check_fw_valid` (já validado), mas deixa o mock mais
  fiel para o fluxo de update (`Lookup_Nas_Property`/`Disk_Info`) e para
  eventual VM L3.

## rgsilva/asustor-tools

Repositório: https://github.com/rgsilva/asustor-tools (clone analisado em
`/tmp/opencode/asustor-tools`, commit `b4b7d4e`).

Conteúdo: apenas `fan-control.c`, `build.sh` e `README.md`. É uma ferramenta
de controle de ventoinha (curva temperatura→PWM) para o AS3104T (ADM ≥4.0.0),
não um simulador. Usa símbolos das libs proprietárias da ASUSTOR via
`extern`:
- `Hal_Fan_Get_Raw_Value`, `Hal_Fan_Set_Raw_Value` (libnhal)
- `Hal_Sensor_Get_Thermal_Status` (`_Z29Hal_Sensor_Get_Thermal_Status18HAL_EN_SENSOR_TYPERi`)
- `Hal_Disk_Get_Temperature`, `Get_Disk_Device_Name`
  (`_Z20Get_Disk_Device_NameiiPc`)

`build.sh` compila com `gcc` (no container Ubuntu 20.04 do autor) linkando
contra **todas** as libs do NAS montadas em `/mnt/lib` (`libnhal.so`,
`libnasman.so`, `libndal.so`, `libmfh` não está na lista, etc.). O README
explica que o código é livre para uso com crédito.

### Relevância para o AS-202TE
- Confirma o padrão de ABI/exportação das libs ASUSTOR (`Hal_*`, `Ndal_*`,
  `Lookup_Nas_*`) que já estamos mapeando no initramfs 3.5.9.
- Sugere uma via prática para construir helpers/preloads **i386** (nosso
  caso) mais tarde: usar um container/toolchain i386 com as libs do ADM
  3.5.9 como sysroot (ou compilar estático com `-nostdlib`), permitindo
  implementar o mock de MTD (`LD_PRELOAD`) e o controle de fan/LED no Alpine.
- No AS-202TE o fan/LED do ADM 3.5.9 também envolve o driver USB `au6004t.ko`
  e `fanctrl`/`ledctrl`; a API `libnhal` pode não ser idêntica à do AS3104T
  (ADM 4.x). Validar em runtime antes de reutilizar.
