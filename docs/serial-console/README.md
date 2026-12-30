# Asustor AS-202TE — console serial invertido

Descobertas e ferramenta para acessar o console serial (ttyS0) do Asustor AS-202TE
pela porta COM4 (adaptador USB-serial FTDI FT232) neste PC.

## O que foi descoberto

- O console da placa é **UART 115200 8N1, sem flow control**, com **polaridade INVERTIDA**
  em relação ao TTL padrão: a linha fica em **nível baixo** em repouso, o **start bit é
  nível alto** e o bit lógico 1 é nível baixo.
- Por isso o modo UART normal do FT232 (e qualquer terminal serial) mostra só lixo em
  qualquer baud: o receptor de hardware espera idle alto.
- O sinal decodificado começa com o log do kernel Linux:
  `[    0.000000] Initializing cgroup subsys cpuset ...` → confirmação de que é o console.
- Fiação usada (provavelmente já correta): adaptador **RX → pino TX** da placa,
  adaptador **GND → GND** da placa (3 fios; VCC não conectado).
  Causa provável da inversão: o header passa por buffer/transceiver inversor ou é RS-232
  (medi com multímetro: idle ~0 V = TTL invertido; tensão negativa = RS-232).

## Fluxo de boot observado (resumo do log completo em `boot-log-3.5.9.RWM1.txt`)

1. **CEFDK/BIOS v0.28** (Intel Consumer Electronics Firmware Dev Kit, build 04/08/13),
   Atom CE5310 @1,2 GHz (4 threads), 1 GB DDR3-1600, boot por SPI-NOR (16 MB, S25FL129P1).
   Mensagem `Press 'Enter' within 2 seconds...` / `Hit a key to start the shell...`
   → há um shell interativo antes do OS.
2. **RedBoot 1.0023** (Plataforma: Intel Evansport I386, AS-3XX series) com shell `shell>`
   e comandos `spi_flash rd` / `bootflash`. Auto script lê kernel (base 0x200000, ~2,6 MB)
   e initramfs (base 0x2000000, ~12,6 MB) da flash SPI.
3. **Linux 3.4.26** (build 22/08/2022, ADM 3.5.9.RWM1), cmdline:
   `console=ttyS0,115200 ramdisk_size=16384 init=/init memmap=exactmap memmap=128K@128K memmap=711M@1M vmalloc=586M bootdev=flash ...`
4. Serviços ADM sobem e o console mostra `Please press Enter to activate this console.`
   → shell interativo (busybox) no ttyS0.

Firmware na flash confirmado: **ADM 3.5.9.RWM1** (última versão oficial para o modelo;
linha ADM 3.5 encerrada em 01/09/2022 — não existe firmware mais novo).

## Ferramenta: `inverted-uart.ps1`

Requisitos: Windows, driver FTDI D2XX (`C:\Windows\System32\ftd2xx.dll`, instalado junto
com o driver VCP), COM4 livre (feche PuTTY/terminais antes).

```powershell
# capturar N segundos e decodificar (grava <OutBase>.raw.csv e <OutBase>.decoded.txt)
..\..\scripts\inverted-uart.ps1 capture 300 boot1

# enviar texto (ex.: Enter) e ler a resposta por 3 s
..\..\scripts\inverted-uart.ps1 send -Text "`r" -WaitAfter 3

# terminal interativo (Ctrl+C sai; grava log se SessionLog informado)
..\..\scripts\inverted-uart.ps1 terminal -SessionLog sessao.txt
```

Parâmetros úteis:
- `-IdleRaw 0` (padrão): nível bruto do lógico 1 = baixo (protocolo invertido).
  Se algum dia a placa se comportar como TTL normal, use `-IdleRaw 1`.
- `-K 6.90`: força amostras/bit (auto ~6,90 na prática). `-K 0` = auto-calibrar (capture).

### Como funciona (sem hardware extra)

- **RX**: modo bit-bang do FT232R a 800 kbaud ⇒ ~807,5 kSa/s uniformes; o laço amostra o
  pino RXD (D1), reconstrói a forma de onda e decodifica 8N1 invertido por software,
  ressincronizando a cada start bit.
- **TX**: no async bit-bang, cada byte escrito via `FT_Write` sai no pino TXD (D0) como
  **uma amostra** no clock de amostragem. Um caractere 8N1 = 10 bits × 7 amostras = 70
  bytes por caractere (start + 8 dados LSB-first + stop + 1 idle), com polaridade invertida.
- Alternativa "de fábrica" (se quiser terminal com ferramenta padrão): inverter o sinal
  em hardware (transistor NPN + 2 resistores, porta 74HC14/74HC04) ou, se o nível for
  RS-232 bipolar, usar adaptador USB-RS232 (MAX3232).

## Avisos / segurança

- Este script **só lê** da placa e envia caracteres de teclado; **não grava flash**.
  Cuidado ao interagir com o shell do RedBoot/CEFDK durante o boot: comandos de gravação
  (`fconfig`, `spi_flash wr`, etc.) podem inutilizar o aparelho se executados errado.
- Para entrar no shell do bootloader de propósito: abra o `terminal`, reinicie o NAS e
  tecle Enter quando aparecer `Hit a key...` (CEFDK) — ou deixe passar para ver o boot
  normal.
- Capturas de referência anteriores (janela de teste) estão nas pastas de output do shell
  da sessão; o log de referência completo é `boot-log-3.5.9.RWM1.txt`.
