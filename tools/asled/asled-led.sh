#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# asled-led.sh - drive the AS-202TE front-panel LEDs through the ported
# CE5300 GPIO driver, using the LED->GPIO map extracted from asleddrv.ko
# (docs/ASLED-MAP.md).
#
# Usage: asled-led.sh <led 0..7> on|off|blink [times]
# LED->GPIO map (docs/ASLED-MAP.md), active-low (Flag bit0 = 1):
#   LED0 gpio27, LED1 gpio28, LED2 gpio25, LED3 gpio26,
#   LED4 gpio29, LED5 gpio30, LED6 gpio31, LED7 gpio32
set -eu
LEDS="27 28 25 26 29 30 31 32"

usage() { echo "usage: $0 <led 0..7> on|off|blink [count]" >&2; exit 2; }
[ $# -ge 2 ] || usage
idx=$1; op=$2; count=${3:-3}
case "$idx" in [0-7]) ;; *) usage;; esac

i=0; gpio=""
for g in $LEDS; do [ "$i" = "$idx" ] && gpio=$g; i=$((i+1)); done
base=${GPIO_BASE:-0}          # sysfs gpiochip base (dynamic on modern kernels)
num=$((base + gpio))
d=/sys/class/gpio/gpio$num

[ -d "$d" ] || echo "$num" > /sys/class/gpio/export 2>/dev/null || true
echo out > "$d/direction"

# active-low: logical ON = physical 0
setled() { echo "$((1 - $1))" > "$d/value"; }

case "$op" in
on)  setled 1 ;;
off) setled 0 ;;
blink)
    n=0
    while [ "$n" -lt "$count" ]; do
        setled 1; sleep 0.1; setled 0; sleep 0.1; n=$((n+1))
    done
    ;;
*) usage ;;
esac
