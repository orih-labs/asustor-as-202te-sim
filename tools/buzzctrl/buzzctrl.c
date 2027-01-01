// SPDX-License-Identifier: GPL-2.0-or-later
/* buzzctrl - AS-202TE buzzer control (PC-speaker mechanism).
 *
 * The board's buzzer is wired to the classic PC-speaker circuit: PIT 8254
 * channel 2 (ports 0x42/0x43) generates the tone, port 0x61 gates it.
 * This is the userspace equivalent of the ADM vendor tool (`buzzctrl
 * -error|-warning|...`), written from the RE of the vendor HAL
 * (docs/ALPINE-HW-PORT.md 3.1) - no vendor code used.
 *
 * Patterns (from the vendor tool's event vocabulary):
 *   poweron poweroff shutdown reboot restart warning error disable
 *   recovery findme
 *
 * Requires root (ioperm). Safe default: short "warning" pattern.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/io.h>

#define PIT_DATA	0x42
#define PIT_CTRL	0x43
#define SPEAKER		0x61

struct beep {
	unsigned freq_hz;		/* 0 = silence */
	unsigned ms;
};

/* each pattern: sequence of tones/silences */
static const struct beep pat_warning[] = { {1000, 120}, {0, 80}, {1000, 120}, {0, 0} };
static const struct beep pat_error[] = { {1250, 150}, {0, 60}, {1250, 150}, {0, 60}, {1250, 150}, {0, 0} };
static const struct beep pat_poweron[] = { {600, 80}, {900, 80}, {1200, 120}, {0, 0} };
static const struct beep pat_poweroff[] = { {1200, 80}, {900, 80}, {600, 120}, {0, 0} };
static const struct beep pat_shutdown[] = { {800, 100}, {800, 100}, {800, 100}, {0, 0} };
static const struct beep pat_reboot[] = { {1000, 100}, {1000, 100}, {0, 0} };
static const struct beep pat_restart[] = { {1400, 80}, {1400, 80}, {0, 0} };
static const struct beep pat_disable[] = { {500, 200}, {0, 0} };
static const struct beep pat_recovery[] = { {1100, 100}, {0, 50}, {1100, 100}, {0, 50}, {1100, 100}, {0, 50}, {1100, 300}, {0, 0} };
static const struct beep pat_findme[] = { {1500, 100}, {0, 100}, {1500, 100}, {0, 100}, {1500, 100}, {0, 100}, {1500, 100}, {0, 0} };

static void tone(unsigned hz, unsigned ms)
{
	if (hz) {
		unsigned divisor = 1193182 / hz;	/* PIT 1.193182 MHz */
		outb(0xB6, PIT_CTRL);			/* ch2, mode 3, lo/hi */
		outb(divisor & 0xff, PIT_DATA);
		outb((divisor >> 8) & 0xff, PIT_DATA);
		unsigned st = inb(SPEAKER);
		outb(st | 0x03, SPEAKER);		/* gate + speaker data on */
	}
	usleep(ms * 1000);
	if (hz) {
		unsigned st = inb(SPEAKER);
		outb(st & ~0x02, SPEAKER);		/* speaker data off */
	}
	usleep(ms * 1000);
}

static const struct beep *pattern(const char *name)
{
	if (!strcmp(name, "warning"))	return pat_warning;
	if (!strcmp(name, "error"))	return pat_error;
	if (!strcmp(name, "poweron"))	return pat_poweron;
	if (!strcmp(name, "poweroff"))	return pat_poweroff;
	if (!strcmp(name, "shutdown"))	return pat_shutdown;
	if (!strcmp(name, "reboot"))	return pat_reboot;
	if (!strcmp(name, "restart"))	return pat_restart;
	if (!strcmp(name, "disable"))	return pat_disable;
	if (!strcmp(name, "recovery"))	return pat_recovery;
	if (!strcmp(name, "findme"))	return pat_findme;
	return NULL;
}

int main(int argc, char **argv)
{
	const struct beep *p;

	if (argc != 2) {
		printf("Buuzer utility (AS-202TE revival; PC-speaker mechanism).\n"
		       "Usage: buzzctrl <event>\n"
		       "Events: poweron poweroff shutdown reboot restart warning "
		       "error disable recovery findme\n");
		return argc > 2 ? 0 : 2;
	}
	p = pattern(argv[1]);
	if (!p) {
		fprintf(stderr, "buzzctrl: unknown event '%s'\n", argv[1]);
		return 2;
	}
	if (ioperm(SPEAKER, 1, 1) || ioperm(PIT_DATA, 2, 1)) {
		perror("ioperm");
		return 1;
	}
	for (; p->ms; p++)
		tone(p->freq_hz, p->ms);
	{	unsigned st = inb(SPEAKER); outb(st & ~0x03, SPEAKER); }
	return 0;
}
