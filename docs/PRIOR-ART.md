# Trabalhos anteriores de RE em NAS ASUSTOR (revisão de literatura)

Pesquisa feita em 2026-12-29 (GitHub search + web search). Foco: o que existe
para ASUSTOR em geral e o que é diretamente aplicável ao **AS-202TE**
(CE5315/Evansport, SPI NOR 16 MB, CEFDK/MFH, ADM 3.5.9 i386).

## 1. Mesma família (AS-202T / AS-204TE / CE5300) — mais relevantes

### mologie — "Reviving an ASUSTOR NAS" (AS-202T, 2018)
https://mologie.github.io/blog/hardware/2018/03/01/reviving-an-asustor-nas.html
- Mesmo modelo base AS-202T/AS-202TE (i686, flash interna com mini-OS,
  rootfs completo no disco).
- `.img` = header de 21 linhas (`tail -n+21`), tar com `initramfs`.
- Mini-OS tem SSH (root/admin), `fwupdate`, `libnasman.so`, `libmfh.so`.
- `fwupdate`/`libnasman` = lógica de atualização; `libmfh` escreve a flash
  interna; **sem método de recuperação documentado** se a flash corromper.
- É a base do nosso entendimento e a fonte do alerta de risco de brick.

### liwei/asustor-kbl — kexec bootloader para AS-204TE
https://github.com/liwei/asustor-kbl
- Kernel 3.4.26 + busybox initramfs mínimo que procura `/boot/bzImage` e
  `/boot/cmdline` em `/dev/sda1`/`/dev/sdb1` e faz `kexec`.
- Carregado via console **CEFDK**:
  `mfh list`, `ymodem 0x200000`, `bootkernel -b 0x200000 "console=tty0 console=ttyS0,115200"`.
- **É o caminho direto para o bootstrap kexec do Alpine no USB** (mesmo SoC
  CE5310/CE5315, mesma flash 16 MB, mesma família AS-2xx).
- Contém patch ASUSTOR no driver `e1000` e config `kbl_defconfig` (USB 2.0,
  kexec, ext4, bzImage).

### liwei/asustor-linux-3.4.26 — kernel ASUSTOR do AS-204TE
https://github.com/liwei/asustor-linux-3.4.26
- Cópia do kernel 3.4.26 da ASUSTOR com patches/plataforma do AS-204TE
  (mesmo kernel do AS-202TE): base para portar drivers para um kernel
  moderno (e1000/PHY, GPIO CE5300, SATA etc).
- O `asustor-kbl` foi derivado dele.

### liwei/asustor-xpenology — kernel Synology 3.10.35 para AS-204TE
https://github.com/liwei/asustor-xpenology
- Kernel 3.10.35 (base Synology) adaptado ao AS-204TE.
- Inclui `drivers/spi/ce5xx_spi_flash.c` /
  `drivers/spi/ce5xx_spi_slv.{c,h}`: driver GPL da Intel para o controlador
  **SPI flash do CE5300/CE2600**.
- Relevância: é uma fonte pronta para expor/ler/gravar a SPI NOR via MTD em
  kernel Linux; útil para dump/recovery e para o L3 (emular flash), embora o
  kernel 3.10 também seja antigo.
- `SynoBuildConf` mostra build cross-compilado (x86 32-bit `cedarview` etc.).

## 2. Mesmo SoC CE5310/CE5335, outra placa (Control4) — openHC

### openHC — CE5310/CE5335 com Linux 7.3.3 (2026)
https://telaak.dev/openHC/ (repo: https://github.com/The1TrueJoe/openHC)
- Documenta CEFDK, MFH (offset 0x80000, itens `kernel`/`ramdisk`/`script`,
  SHA-256), SPI NOR 16 MB S25FL127S, janela de cópia do `bootlinux`
  (~7,4 MB), `pci=realloc,nocrs`, console `ttyS0` 115200 e quirks do
  CE5300 (UART 8×, GPIO `gpio-intelce`, I²C PXA, PWM/fan `pwm-ce5300`,
  SPI NOR `spi-ea-ce5xx`, e1000, SGX545).
- **Mesmo SoC**, mas board Control4 (sem SATA/AS-202TE). Prova que um kernel
  moderno roda no Evansport; drivers/patches são adaptáveis, mas precisamos
  do board support ASUSTOR (DT/ACPI, SATA, PHY RTL8211E, LEDs/fan AU6004T).

## 3. Família AS-6xx / AS31xx (UEFI/GRUB, x86_64) — abordagem diferente

### mafredri/asustor_as-6xxt + asustor-platform-driver + lcm
https://github.com/mafredri/asustor_as-6xxt
https://github.com/mafredri/asustor-platform-driver
https://github.com/mafredri/lcm
- AS-604T → Debian: o firmware tem EFI + `asloader.efi` (GRUB) na flash
  interna; desabilitar renomeando `asloader.efi` e bootar Debian por USB
  (`/boot/asloader.efi` + GRUB, `console=tty0 console=ttyS0,115200n8`).
- `asustor-platform-driver`: módulo de kernel para LEDs/botões/fan (IT87/GPIO)
  em AS-6xx, AS61xx, AS62xx, AS66xx, AS67xx, AS54xx, FS67xx (NÃO cobre
  AS-20xx/30xx).
- `lcm`: protocolo serial do LCD/botões via `/dev/ttyS1` (lcmd); reimplementação
  em Go para Debian/TrueNAS.
- **Não se aplica ao boot do AS-202TE** (que não tem EFI/GRUB, e sim
  CEFDK/MFH), mas serve de referência para substituir `emboardmand`/fan/LEDs
  em usuário e para entender `lcmd`/`ttyS1`.

### rgsilva.com — RE do firmware ASUSTOR (AS3104T, ADM 3.5.4) partes 1 e 2
https://rgsilva.com/blog/running-my-nas-os-on-a-vm-part-1/
https://rgsilva.com/blog/running-my-nas-os-on-a-vm-part-2/
https://github.com/rgsilva/asustor-tools
- Boota ADM em QEMU x86_64; o AS3104T usa **USB DOM ADATA 512 MB com GPT +
  EFI + GRUB**; `.img` extraído por `dd`/`binwalk`; initramfs patchado com
  dummies (`nasmand`/`stormand`) e depois `LD_PRELOAD` (`Is_System_Disk_Available`,
  `Probe_Booting_Device`, `Probe_Nas_Pch`, `Probe_Nas_Attribute`).
- Documenta shared memories: `.nas.summary` 0x3a18, `.nas.diskstat` 0xee0,
  `.nas.partstat` 0xff0; `_T_NAS_PROP_` em +0x0c, SATA count em struct+4
  (arquivo +0x10), modelo em +0x84; `Create_Nas_Summary` mora no `nasmand`.
- `asustor-tools` só tem `fan-control.c` + `build.sh` (controle de fan via
  `libnhal`; compila linkando contra todas as `.so` do NAS).
- **Não publicou instalação de firmware custom no hardware real**; parte 2
  termina com o instalador falhando no ambiente patchado.

### ruza.eu — AS3102T → Debian 13 (2026)
https://ruza.eu/articles/asustor-as3102t-debian.html
- AS3102T (Braswell, Insyde UEFI, USB DOM ADATA 512 MB, IT8728F, serial
  ttyS0 115200). Guia detalhado de migração para Debian: BIOS/UEFI, live USB,
  fan via `it87`, LEDs via GPIO/IT87, `emboardmand` substituído por scripts,
  RAID/mdadm, ajustes de console serial.
- **Não se aplica ao boot do AS-202TE** (UEFI vs CEFDK), mas é a melhor
  referência de pós-instalação (fan/LEDs/serial) para ASUSTOR.

### Outros (novos modelos, EFI)
- Reddit r/asustor "Quick guide on how to install a Alternative OS on
  Asustor NAS" e séries "Installing Alternate OSs on ASUSTOR NAS"
  (TrueNAS/UnRAID em Flashstor/Lockerstor Gen2/AS54xx): todos usam
  UEFI/GRUB/asloader.efi dos modelos novos, não o CEFDK do AS-202TE.
- CVE-2026-6643/6644 (ADM 5.1.x, RCE web) e repos de exploit: contexto de
  segurança, não de boot/instalação.

## Lacuna que este projeto cobre
Nenhum trabalho encontrado descreve **instalar/usar Linux moderno no
AS-202TE (CE5315, SPI NOR/CEFDK)**. O que existe:
- RE do mesmo modelo/família: mologie (AS-202T), liwei (AS-204TE: kbl,
  kernel 3.4.26, xpenology com driver SPI CE5300);
- SoC CE5300 moderno: openHC (Linux 7.3.3, CEFDK/MFH/SPI);
- modelos x86_64 com UEFI/GRUB: mafredri, rgsilva, ruza.eu (não aplicáveis
  ao boot do AS-202TE, mas úteis para fan/LED/serial e técnicas de VM/LD_PRELOAD).

Próximos usos práticos dessas fontes:
1. Adaptar o `asustor-kbl` + `liwei/asustor-linux-3.4.26` para gerar o
   bootstrap i386 (CEFDK YMODEM → kexec) para o Alpine no USB.
2. Portar `drivers/spi/ce5xx_spi_flash.c` (xpenology) e os patches do openHC
   para um kernel moderno, obtendo acesso MTD à SPI NOR no Linux.
3. Usar `LD_PRELOAD`/mocks estilo rgsilva para o L2/L3 (já aplicado em parte
   no nosso simulador; próximo: mock de MTD para validar escrita MFH).

## Pinagem do UART / serial nos guias ASUSTOR (nota)

Nenhum guia publica a pinagem do header UART do **AS-202TE**. O que existe:
- `mafredri/asustor_as-6xxt` issue #3 (https://github.com/mafredri/asustor_as-6xxt/issues/3):
  headers sem rótulo claro; no AS-604T o `J6` teria pinout `TX, GND, RX, VCC`
  (o próprio autor diz que pode ter trocado TX/RX); AS6204T seria J2/J3 (incerto);
  AS1002T tem UART TTL 3,3 V; o adaptador original da ASUSTOR usa MAX3232/TRS3232
  (conversão RS-232), mas os pinos da placa são **TTL 3,3 V** (medido 3,3 V por
  outro usuário). Alguém relata ter **queimado a porta serial de um AS1002T**
  usando adaptador USB-TTL com pinout/tensão errada.
- `ruza.eu` (AS3102T): só informa `ttyS0` 115200 8N1, sem pinout do header.
- `rgsilva.com`: não documenta pinout.
- Reddit (modelos AMD novos, ex. FS6806X): header 4 pinos
  `RX, GND, TX, VCC`, 3,3 V — não vale para o AS-202TE.
- Conclusão: para o AS-202TE (J1 2x4, 1 GND conhecido) o mapeamento
  TX/RX/GND precisa ser feito por medição + captura somente-leitura, com
  adaptador em 3,3 V e sem conectar VCC; o histórico de queima recomenda
  resistor em série e nunca ligar o TX do adaptador antes de achar o TX da placa.
