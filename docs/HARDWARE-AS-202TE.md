# Observações da placa (fotos do usuário)

- Silkscreen da placa: `MB,AS-30XT,V1.5` / `P/N:08D1-L0401001-150`.
- Memórias Samsung K4B2G1646Q (DDR3) visíveis; SoC sob dissipador; HDMI,
  RJ45, USB, SATA, bateria CR2032, buzzer.
- Na borda inferior (foto 1/2), lado a lado:
  - **J1**: header preto 2×4 (8 pinos), sem rótulo de função;
  - **CON3**: conector branco 4 pinos, ao lado do J1;
  - **CON8**: footprint de 4 pads sem conector, à esquerda.
- Medições iniciais do usuário no J1 (2×4): apenas 1 pino GND por
  continuidade; com o NAS ligado nenhum pino fica em 3,3 V "cheio"
  (≈3,1 V no máximo).
- Em ASUSTOR, o console serial costuma ser um header de **4 pinos**
  (ex.: AS604T `J6`, pinout aproximado `TX,GND,RX,VCC`, 3,3 V TTL; AS5304T
  `SIO UART` 4 pinos), muitas vezes sem rótulo. Portanto **não é garantido
  que o console esteja no J1 2×4**: CON3 (4 pinos) é um candidato
  alternativo a medir, mas pode ser conector de fan (risco de 5/12 V) ou
  outra função — medir tensões com multímetro antes de encostar o adaptador.
- Nunca conectar VCC do adaptador; FT232 em 3,3 V; começar somente com
  RX+GND, um pino por vez, 115200 8N1.

## Correção (confirmado pelo usuário)
- **CON3 é o conector do painel frontal**, não UART. Descartar CON3 para o
  console serial.
- O candidato a UART/console continua sendo o **J1 (2×4, 8 pinos)**, ainda
  sem pinagem publicada; CON8 (footprint de 4 pads) e outros headers da placa
  ficam como candidatos alternativos caso o J1 não apresente tráfego de
  console no boot.

## Candidato adicional observado em foto (2026-12-29)
- Na borda superior da placa (foto nova), próximo ao dissipador, há um
  **header preto de 4 pinos sem qualquer silkscreen**, ao lado de um conector
  branco de 4 pinos (provável fan) e de fileiras de furos não populados.
- Pela aparência (header macho 4 pinos sem rótulo, padrão de debug UART da
  ASUSTOR; comparar com AS604T `J6` ~`TX,GND,RX,VCC`), é um candidato forte
  a ser o console serial (`ttyS0`, 3,3 V TTL, 115200 8N1). Medir antes:
  continuidade com GND, tensões dos 4 pinos com NAS ligado; descartar se
  houver 5 V/12 V; depois captura somente-leitura com RX do FT232 em 3,3 V.
