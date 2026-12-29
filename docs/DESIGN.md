# Simulador pré-flash — AS-202TE / ADM 3.5.9.RWM1

Objetivo: validar, **antes de escrever qualquer byte na flash do NAS**, que
(a) uma imagem ADM customizada seria aceita pelo `fwupdate` real, (b) o bloco
MFH reconstruído passaria na verificação SHA-256 do CEFDK, e (c) o bootstrap
+ Alpine no USB bootariam de fato. Nada aqui toca em hardware.

## Arquitetura em camadas

```
sim/
  DESIGN.md                 <- este documento
  tools/
    fwimg.py                <- camada L1: formato .img (parse/verify/build/sidecar)
    mfhtool.py              <- camada L1: formato MFH (verify/show/resign/selftest)
    harness.py              <- camada L2: simula árvore de aceitação do fwupdate
    vm/                     <- camada L3: QEMU (boot do bootstrap + Alpine USB)
  fixtures/                 <- imagens sintéticas geradas pelos testes
  out/                      <- resultados de execução/relatórios
```

## Camada L1 — formato de arquivo (feito)

### `.img` do ADM
Fatos extraídos por RE de `fwupdate`/`libnasman` + observação do
`X86_3.5.9.RWM1.img`:

- Header shell de texto com **exatamente 21 linhas** (`kernel_skip=21`),
  seguido de um **tar** com:
  `initramfs`, `initramfs.cksum`, `initramfs.md5sum`,
  `builtin.tgz`, `builtin.tgz.cksum`, `builtin.tgz.md5sum`,
  `bzImage`, `bzImage.cksum`, `bzImage.md5sum`.
- Chaves do header: `image_type=firmware`, `architecture=x86`,
  `support_models=as-2xx as-3xx`, `version`, `base_version`,
  `initramfs_size/initramfs_skip`, `builtinfs_size/builtinfs_skip`,
  `kernel_skip`, `body_skip`, `script_line`, `md5sum`.
- **A checagem de MD5 real** (`Check_Firmware_Md5sum` → `Get_File_Md5sum` +
  `Get_Md5file_Md5sum`) compara `md5(arquivo)` com a **primeira linha de
  `<arquivo>.md5sum`** (sidecar). O campo `md5sum=` do header é metadado e
  não é o que decide a aceitação.
- `fwimg.py verify` replica: sidecar, architecture, support_models,
  image_type, conteúdo do tar. `fwimg.py build` gera um `.img` no layout
  oficial; `fwimg.py sidecar` gera o sidecar.

### Bloco MFH (flash SPI)
Fatos extraídos de `libmfh.so`:

- Um bloco = `0x1e0` bytes de dados + `SHA-256(dados)` em `0x1e0..0x200`.
- **4 cópias redundantes** em `+0x000`, `+0x200`, `+0x400`, `+0x600`
  (`chk_mfh_sig` verifica todas; `set_mfh_MD5_signatures` re-assina).
- Magic `0xDEADD00D` (visto em `convert_to_mfh`).
- **Sem RSA** no caminho de assinatura — só hash; portanto conseguimos
  re-assinar um bloco modificado.
- `mfhtool.py`: `selftest` (round-trip sintético: gera 4 cópias válidas,
  corrompe, re-assina, re-verifica), `verify`, `show`, `resign`.
- **Pendente**: offset base do MFH na flash do AS-202TE e layout das
  entradas (só saem do dump real da flash / CEFDK).

## Camada L2 — lógica de aceitação do fwupdate (parcial)

`harness.py` simula, em ordem, o que o binário real checa:

1. `Get_Image_File_Property` — header parseável.
2. `Architecture_Supported` — `architecture` == `x86` (NAS é i686).
3. `Model_Supported` — `support_models` contém `as-2xx` (família do AS-202TE).
4. `Check_Firmware_Md5sum(path)` — `md5(img)` == 1ª linha de `<img>.md5sum`.
5. `Is_Same_Version` — mesma versão é rejeitada
   ("Updating firmware to the same version is not allowed").
6. `Is_Newer_Version` / `Is_Downgradable_To` — precisa ser mais nova que a
   atual; downgrade é rejeitado.
7. `image_type == firmware`, presença dos 3 arquivos do tar.

Saída: PASS/FAIL por checagem + veredito ACCEPTED/REJECTED (exit code).
É uma simulação **lógica** das checagens que lemos no disassembly; ainda não
executa o binário real.

### Próximo passo L2 (mais fiel)
Rodar o `fwupdate` real de 32 bits num **qemu-i386 user-mode** (ou chroot
i386), interceptando `ioctl`/`open` para simular a flash (LD_PRELOAD ou
seccomp/ptrace). Isso valida a imagem contra o binário verdadeiro, não só
contra a nossa leitura dele.

## Camada L3 — boot real em VM (pendente)

- **QEMU** (`qemu-system-i386`, TCG) com:
  - disco virtual contendo o layout do disco do ADM;
  - um "USB" (drive qemu) com a imagem Alpine preparada;
  - kernel de bootstrap + cmdline equivalentes;
  - serial redirecionada para arquivo (`-serial file:...`).
- Objetivo: ver o bootstrap inicializar USB/ext4, fazer `kexec` e o Alpine
  subir até login — sem hardware. Se o bootstrap funcionar em QEMU com o
  layout certo, é forte evidência antes de gravar/flashar.
- Limite conhecido: QEMU não emula as excentricidades do CEFDK (e820,
  janela de cópia, `pci=realloc,nocrs`); isso fica para a validação no
  hardware real via serial.

## Estado atual e critérios de "pronto"

| Item | Estado |
|---|---|
| `fwimg.py` parse/verify/build/sidecar | implementado; corrigindo parser do header |
| `mfhtool.py` SHA-256 4 cópias | implementado; `selftest` PASS |
| `harness.py` checks do fwupdate | implementado; falta rodar os casos de teste |
| `.img` sintético aceito pelo harness | pendente (próximo teste) |
| offset/layout MFH do AS-202TE | bloqueado: precisa do dump da flash |
| VM QEMU boot bootstrap+Alpine | pendente |

**Regra de ouro**: nenhuma das três camadas tem permissão de escrever em
`/dev/mtd*`, `/dev/sd*` ou no COM do NAS. Só arquivos dentro de `sim/`.
