# Metodologia — como o console serial do AS-202TE foi decodificado

Este documento registra **como cada resultado foi obtido**, com os arquivos brutos
(`captures/`) que sobreviveram de cada experimento executado em 29/12/2026.

## 1. Cadeia física

```
NAS Asustor AS-202TE (header serial da placa)
   ├── TX da placa ───► RX do adaptador FT232RL (VID 0403 / PID 6001)
   ├── GND ────────────► GND do adaptador
   └── (VCC não conectado)
Adaptador FT232RL ── USB ──► PC Windows (COM4, driver FTDI VCP + ftd2xx.dll)
```

- Hardware: Intel Atom CE5315 (Evansport, i686), 1 GB DDR3, ADM 3.5.9.RWM1.
- Sem transmissão de dados para o NAS em nenhuma etapa de descoberta (somente leitura).

## 2. Etapas da descoberta (arquivos em `captures/`)

| # | Experimento | Configuração | Resultado | Arquivo |
|---|---|---|---|---|
| 01 | Varredura de bauds (UART hw) em repouso | .NET SerialPort 115200→9600, 8N1, DTR/RTS off, somente leitura | 0 bytes em todos (linha só fala no boot) | `01_sweep-5bauds-idle-zero.out` |
| 02 | Boot @115200 (UART hw), 100 s | idem | 120 bytes de lixo (30% imprimível) | `02_boot-115200-100s-120bytes-garbage.out` |
| 03 | Boot @115200 (UART hw), 60 s | idem | **82 KB de lixo aleatório** (41% imprimível ≈ aleatório de 8 bits) | `03_boot-115200-60s-82KB-garbage.out` |
| 04 | Varredura 14 bauds (230400→9600) durante boot | janelas de 8 s por baud | só fragmentos minúsculos; nunca texto | `04_sweep-14bauds-boot-fragments.out` |
| 05 | Monitor 8 bauds por 6,5 min | loop 8 s/baud | 0 bytes (boot fora das janelas) | `05_monitor-8bauds-6.5min-zero.out` |
| 06 | Repouso @115200 e 57600 | UART hw | 0 bytes | `06_uart-idle-115200-57600-zero.out` |
| 07 | Enumeração D2XX | `FT_CreateDeviceInfoList` | 1 dispositivo, FT232R (id 04036001) | `07_d2xx-enum-ft232r.out` |
| 08 | **Bit-bang**: 3 Mbaud, 1 s | `FT_SetBitMode(mask 0x01, mode 1)`, TXD (D0) em 1, leitura de D1 (RXD) | 262.144 amostras/s; pino RXD = **0xFD** (RXD em BAIXO com placa ligada → idle invertido) | `08_bitbang-3M-first-262k-samples-FD.out` |
| 09 | Teste de transições em repouso | bit-bang 3M | transições só em rajadas curtas (linha quieta quando idle) | `09_bitbang-ratetest-idle-transitions.out` |
| 10–12 | Calibração da taxa efetiva | bit-bang 3M/1.5M/6M/12M/2.5s | teto ~1,0 MB/s (USB full-speed); >3 M rejeitado (r=7); em 2,5 s sem transições | `10`, `11`, `12` |
| 13 | Boot 240 s bit-bang 3M | taxa efetiva 1,027 MSa/s | 7,6 M transições; histograma com pulsos de 1–3 "amostras" (não confiável: **perda de amostras** pelo USB) | `13_bitbang-3M-240s-histogram.out` |
| 14 | Boot 300 s bit-bang 1M | taxa 1,014 MSa/s | histograma dominado por 1–7 µs e bumps em 10–12/31–40 µs; decodificação limitada aos primeiros 40 s não deu texto | `14_bitbang-1M-300s-histogram-decode-40s.out` |
| 15 | Boot 300 s bit-bang 1M + forma de onda | idem | repouso: pulsos negativos de ~2–3 µs a ~100 Hz (ruído/interferência); rajada do boot em 115–140 s | `15_bitbang-1M-300s-waveform-glitch2us.out` |
| 16 | Boot 300 s bit-bang 1M, onda do pico | idem | RLE: pulsos de ~11 µs e múltiplos (2/3/4/5×) — **não** correspondia a 115200 (8,68 µs); varreduras de enquadramento não deram texto | `16_bitbang-1M-300s-peak-waveform-11us.out` |
| 17 | Boot 300 s bit-bang **800 kbaud** | taxa uniforme 807.374 Sa/s (sem perda: abaixo do teto USB) | RLE limpo: pulsos de **7 amostras** e múltiplos exatos ⇒ bit = 8,67 µs = **115200 baud**; varredura de formato ⇒ **8N1 INVERTIDO** → texto `[    0.000000] Initi` (log do kernel!) | `17_bitbang-800k-300s-found-115200-inverted.out` |
| 18 | Boot completo 300 s bit-bang 800k | idem + decodificação com auto-calibração de k | **k=6,90 amostras/bit (≈117 kbaud; desvio = clock do FT232), 33.902 frames válidos, 33.890 legíveis (99,96%), 2.179 erros de enquadramento (glitches)**; texto: CEFDK/BIOS → RedBoot → kernel 3.4.26 → ADM 3.5.9.RWM1 | `18_bitbang-800k-300s-full-boot-decoded.out` |

**Causa raiz do "lixo":** o console é 115200 8N1 com **polaridade invertida** (idle baixo,
start bit alto, 1 lógico = baixo). O receptor de UART de hardware do FT232 espera idle
alto ⇒ qualquer terminal serial mostra caracteres estranhos em qualquer baud.

## 3. Detalhe técnico do método que funcionou (RX)

1. Abre o dispositivo via **D2XX** (`ftd2xx.dll`), `FT_Open(0)`.
2. `FT_SetBitMode(handle, 0x01, 0x01)` — async bit-bang; D0 (TXD) saída, D1 (RXD) entrada.
3. `FT_SetBaudRate(handle, 800000)` — a taxa de amostragem fica em ~807,5 kSa/s
   (1 amostra ≈ 1,238 µs). Em 1 Mbaud+ o USB full-speed (~1,03 MB/s) **descarta amostras**
   e distorce o timing — por isso 800 kbaud, e não 1 M/3 M.
4. Laço `FT_Read` (4096 bytes) acumulando transições de D1 (índice da amostra + nível).
5. Decodificação por software: bordas de subida brutas = start bits lógicos; amostra dos
   8 bits de dados em `t0 + (1,5 + j)·k`; stop em `t0 + 9,5·k`; **nível lógico = nível bruto
   invertido**; k varrido 6,5–7,4 (melhor = 6,90) pontuando por % de ASCII comum.

**Importante:** o conjunto completo de transições da captura do boot (experimento 18)
ficou **somente em memória** do processo — o que sobreviveu é o resumo + texto decodificado
(`18_...out`) e o log extraído (`boot-log-3.5.9.RWM1.txt`). **Não há .raw.csv dessa sessão.**
Para gerar um arquivo bruto de verdade, com o adaptador reconectado, rodar:

```powershell
.\inverted-uart.ps1 capture 300 boot-raw    # grava boot-raw.raw.csv + boot-raw.decoded.txt
```

## 4. TX (envio de teclas) — como é feito em `inverted-uart.ps1`

No async bit-bang, cada byte escrito via `FT_Write` sai no pino TXD como **uma amostra** no
clock de amostragem. Um caractere 8N1 = 10 bits × 7 amostras = 70 bytes (start + 8 dados
LSB-first + stop + 1 idle), com polaridade invertida (`-IdleRaw 0` ⇒ lógico 1 = nível 0).
O laço do `terminal` decodifica incrementalmente com k fixo (6,90).

## 5. Sanitização das amostras (antes do push público)

Varredura completa dos 22 arquivos em busca de dados sensíveis, executada em 29/12/2026.
Itens encontrados e **mascarados no lugar** (os valores originais não estão em nenhum
arquivo deste repositório):

| Item | Onde aparecia | Substituição |
|---|---|---|
| MAC address da placa (eth0, e1000) | `boot-log-3.5.9.RWM1.txt`, `captures/18_...out` | `10:bf:48:XX:XX:XX` (OUI preservado) |
| ASUSTOR MD-UUID (instalação/volume) | mesmos arquivos | `XXXXXXXX:XXXXXXXX:XXXXXXXX:XXXXXXXX` |
| Nome de usuário local do PC em caminho Windows | `captures/06_...out` | `C:\Users\<user>\...` |

Falsos positivos verificados (não sensíveis, mantidos): linhas `SerialNumber:` do log do
kernel são endereços PCI dos controladores USB (boilerplate do kernel); não há endereços
IP, senhas, tokens ou chaves em nenhum arquivo.

## 6. Inventário

```
docs/serial-console/
├── README.md                    # resumo, uso e avisos
├── metodologia.md               # este documento
├── boot-log-3.5.9.RWM1.txt      # log de boot completo decodificado (34 KB)
└── captures/                    # registros brutos dos experimentos (ver tabela acima)
scripts/inverted-uart.ps1      # ferramenta (capture / send / terminal)
```

## 7. Reprodução (resumo)

1. Conectar adaptador FT232 na COM4 e os 3 fios no header do NAS (RX↔TX, GND↔GND).
2. Fechar qualquer programa usando a COM4.
3. `.\inverted-uart.ps1 capture 300 <base>` e reiniciar o NAS durante a captura.
4. A ferramenta grava `.raw.csv` (transições) e `.decoded.txt` (texto) e imprime o log.
