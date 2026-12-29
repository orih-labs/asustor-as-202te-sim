# Alterar o firmware original: boot externo e HDMI no boot

## 1. Boot externo alterando o firmware

### O que o firmware original permite
- O kernel do ADM 3.5.9 é 3.4.26 customizado; no vmlinux extraído **não há
  suporte a kexec** (só aparece `forkexec_idx`; nenhum símbolo/caminho de
  kexec). Portanto um initramfs modificado no kernel original **não consegue**
  carregar um kernel moderno via kexec.
- O que dá para fazer só mexendo no initramfs original (mesmo bzImage):
  montar o USB e fazer `pivot_root`/`chroot` para um rootfs Alpine — mas o
  kernel continua 3.4.26 (sem correções de segurança; não atende o objetivo).
- O `.img` aceita substituição de `bzImage` e `initramfs` (o `fwupdate` só
  valida header/arquitetura/modelo/versão/MD5; `fwimg.py build` já gera um
  `.img` aceito pelo `fwupdate` real no simulador).

### Caminho viável para boot externo moderno
1. Compilar um **bzImage i386** pequeno de bootstrap com:
   - `CONFIG_KEXEC=y`;
   - USB (EHCI/Etron xHCI/UAS/storage), ext4/vfat, SCSI/block;
   - initramfs embutido (BusyBox + kexec) — base: `liwei/asustor-kbl`
     (`arch/x86/configs/kbl_defconfig` já tem `USB_ETRON_HCD`,
     `USB_ETRON_UAS`, `USB_STORAGE`, `EXT4_FS`, `KEXEC`).
2. Ajustar o script de boot do initramfs do bootstrap para:
   - procurar o USB por UUID/label (o `kbl/init` original só testa
     `/dev/sda1`/`sdb1`; com discos internos o USB pode ser `sdc`/`sdd`);
   - montar, ler `/boot/bzImage`, `/boot/ramdisk`, `/boot/cmdline` e fazer
     `kexec -l ...; kexec -e` para o Alpine.
3. Empacotar `bzImage` + `initramfs` novos no `.img` com `fwimg.py build`
   (mantendo `builtin.tgz` original ou um dummy) e gravar via `fwupdate`
   (ou console CEFDK/MFH).
4. **Pré-requisitos de segurança:** serial funcionando + dump completo da
   flash (16 MB) + recuperação testada antes de qualquer escrita; no momento
   sem serial, seguir validando no simulador L2 (mock MTD + MFH).

## 2. Habilitar HDMI no boot (além do serial)

### O que foi descoberto no firmware 3.5.9
- O CEFDK só fala `ttyS0` 115200 (não há BIOS/UEFI com console HDMI).
- O kernel 3.4.26 **não tem fbcon/simplefb/vesafb** nem driver de display
  CE5300 embutido; só há o núcleo DRM genérico. A saída de vídeo do CE5300 é
  feita por módulos proprietários **SMD/GDL** no rootfs completo
  (`/usr/builtin/lib/modules/smd`: `pd_hdmi.ko`, `gdl_server.ko`,
  `galcore.ko`, `pvrsrvkm.ko`, `ismd*`, `ismdvid*`, `platform_config.ko`,
  etc.), carregados por
  `/usr/builtin/etc.default/init.d/S99intel_smd_init`.
- Esse script só roda quando `chknasmode` (`Check_Nas_Mode` em
  `libnasman`) detecta **Media mode**. O `Check_Nas_Mode` lê
  `/proc/cmdline` (`phymem=` e `memmap=`); no firmware há strings
  `phymem=1024M`, `memmap=1023M@1M` (Pure NAS) e `memmap=711M@1M`
  (Media mode, ~312 MB de carve-out para mídia).
- `hdmi_hpd.cfg` da imagem traz `hdmi_video_pref enabled = 0` (módulos
  carregados só por demanda/portal).

### Consequência
- Apenas trocar `console=ttyS0` por `console=tty0` no cmdline **não** mostra
  nada no HDMI: não existe console de framebuffer nem driver de display no
  kernel original.
- Para ter **logs de boot no HDMI**, seria necessário kernel customizado com
  suporte a display CE5300 + fbcon/simplefb (o projeto openHC tem trabalho de
  display/KMS para o mesmo SoC CE5300, mas para placas Control4; portar para
  a placa ASUSTOR é um subprojeto à parte), ou carregar os módulos SMD/GDL
  bem cedo e escrever num framebuffer via ioctl proprietário (complexo e
  dependente do memory layout de Media mode).
- Habilitar Media mode/portal mais tarde no ADM é possível em tese, mas não
  dá console de boot (CEFDK/kernel inicial continuam só no serial).

## Recomendação
Priorizar o caminho 1 (bootstrap kexec no lugar do bzImage/initramfs do
firmware) para boot externo moderno; deixar HDMI como projeto separado de
porta de kernel (openHC como base). Nada deve ser gravado na flash real antes
de serial funcional + dump/backup completo.
