// SPDX-License-Identifier: GPL-2.0-or-later
/* Bare-metal harness: loads the reconstructed CEFDK runtime segments at
 * their VMAs and calls the real spi_flash command handler in QEMU.
 * Output goes to the QEMU debugcon port 0xE9 (configured by the runner).
 */
typedef unsigned char u8;
typedef unsigned short u16;
typedef unsigned int u32;

static inline void outb(u16 port, u8 v)
{
    __asm__ volatile("outb %0,%1" :: "a"(v), "Nd"(port));
}
static inline void outl(u16 port, u32 v)
{
    __asm__ volatile("outl %0,%1" :: "a"(v), "Nd"(port));
}

static void putc_(char c) { outb(0xE9, (u8)c); }
static void puts_(const char *s) { while (*s) putc_(*s++); }
static void hex(u32 v)
{
    for (int i = 28; i >= 0; i -= 4) {
        int d = (v >> i) & 15;
        putc_(d < 10 ? '0' + d : 'a' + d - 10);
    }
}

#define EXIT_PORT 0x501
static void __attribute__((noreturn)) finish(u32 code)
{
    puts_("\nHARNESS-EXIT ");
    hex(code);
    putc_('\n');
    outl(EXIT_PORT, code & 0xff);
    for (;;)
        __asm__ volatile("hlt");
}

struct idt_entry { u16 off_lo, sel; u8 zero, flags, off_hi; } __attribute__((packed));
struct idt_ptr { u16 limit; u32 base; } __attribute__((packed));
static struct idt_entry idt[256];
static struct idt_ptr idtp;

extern void isr0(void), isr1(void), isr2(void), isr3(void), isr4(void), isr5(void),
    isr6(void), isr7(void), isr8(void), isr9(void), isr10(void), isr11(void),
    isr12(void), isr13(void), isr14(void), isr15(void), isr16(void), isr17(void),
    isr18(void), isr19(void), isr20(void), isr21(void), isr22(void), isr23(void),
    isr24(void), isr25(void), isr26(void), isr27(void), isr28(void), isr29(void),
    isr30(void), isr31(void);

static void *const isrs[32] = {
    isr0, isr1, isr2, isr3, isr4, isr5, isr6, isr7, isr8, isr9, isr10, isr11,
    isr12, isr13, isr14, isr15, isr16, isr17, isr18, isr19, isr20, isr21,
    isr22, isr23, isr24, isr25, isr26, isr27, isr28, isr29, isr30, isr31
};

static void setup_idt(void)
{
    unsigned short cs;
    __asm__ volatile("mov %%cs,%0" : "=r"(cs));
    for (int i = 0; i < 32; i++) {
        u32 a = (u32)isrs[i];
        idt[i].off_lo = a & 0xffff;
        idt[i].sel = cs;
        idt[i].zero = 0;
        idt[i].flags = 0x8E; /* 32-bit interrupt gate, present */
        idt[i].off_hi = a >> 16;
    }
    idtp.limit = sizeof(idt) - 1;
    idtp.base = (u32)idt;
    __asm__ volatile("lidt %0" :: "m"(idtp));
}

/* called from isr_common with pointer to saved regs + vec + err + eip */
void fault_handler(u32 *sp)
{
    /* pusha order: edi esi ebp esp ebx edx ecx eax | vec err eip cs eflags */
    u32 vec = sp[8], err = sp[9], eip = sp[10];
    puts_("FAULT vec="); hex(vec);
    puts_(" err="); hex(err);
    puts_(" eip="); hex(eip);
    puts_("\n");
    finish(0xFA);
}

static u32 pd[1024] __attribute__((aligned(4096)));
static u32 pt[1024] __attribute__((aligned(4096)));

/* QEMU maps 0xC0000..0xFFFFF as ROM (option ROM + BIOS), while the CEFDK
 * memory map expects RAM there (helpers @0xC0000, S1 @0xF0000). Enable
 * 4KB paging: identity for everything except 0xC0000..0xFFFFF, which is
 * remapped onto writable physical RAM at 0x200000 (helpers) and 0x240000
 * (S1). PSE gives 4MB identity pages above the first 4MB. */
static void setup_paging(void)
{
    for (int i = 0; i < 1024; i++)
        pt[i] = ((u32)i << 12) | 3;                 /* identity 4K */
    for (int i = 0xC0; i < 0xF0; i++)               /* 0xC0000..0xEFFFF -> 0x200000 */
        pt[i] = (0x200000 + ((u32)(i - 0xC0) << 12)) | 3;
    for (int i = 0xF0; i < 0x100; i++)              /* 0xF0000..0xFFFFF -> 0x240000 */
        pt[i] = (0x240000 + ((u32)(i - 0xF0) << 12)) | 3;
    for (int i = 0; i < 1024; i++)
        pd[i] = ((u32)i << 22) | 0x83;              /* 4MB PSE identity pages */
    pd[0] = ((u32)pt) | 3;                          /* first 4MB: 4K page table */
    __asm__ volatile("mov %0,%%cr3" :: "r"(pd));
    u32 cr4;
    __asm__ volatile("mov %%cr4,%0" : "=r"(cr4));
    cr4 |= 0x10;                                    /* PSE */
    __asm__ volatile("mov %0,%%cr4" :: "r"(cr4));
    u32 cr0;
    __asm__ volatile("mov %%cr0,%0" : "=r"(cr0));
    cr0 |= 0x80000000u;                             /* PG */
    __asm__ volatile("mov %0,%%cr0" :: "r"(cr0));
}

extern char helpers_blob_start[], helpers_blob_end[];
extern char shell_blob_start[], shell_blob_end[];
extern char s1_blob_start[], s1_blob_end[];
extern char spi_rd_stub[], spi_rd_stub_end[];
extern char spi_wr_stub[], spi_wr_stub_end[];

static void copy_bytes(u32 dst, const char *src, u32 n)
{
    u8 *d = (u8 *)dst;
    for (u32 i = 0; i < n; i++)
        d[i] = src[i];
}

/* the handler under test: int handler(int argc, char **argv) */
typedef int (*cmd_fn)(int, char **);

/* custom write hook installed on the CEFDK libc console stream ops table
 * (0xcb3b0 + 0xc): emits the bytes on the QEMU serial port (COM1). */
static int my_write(void *f, const char *buf, unsigned int len)
{
    (void)f;
    for (unsigned int i = 0; i < len; i++)
        outb(0x3F8, (unsigned char)buf[i]);
    return (int)len;
}

void harness_main(void)
{
    setup_idt();
    puts_("HARNESS-START\n");
    outb(0x3F8, 'S'); outb(0x3F8, 'E'); outb(0x3F8, 'R'); outb(0x3F8, 'I'); outb(0x3F8, 'A'); outb(0x3F8, 'L'); outb(0x3F8, '\n');
    /* stage the low-memory segments in writable RAM and page them in */
    copy_bytes(0x200000, helpers_blob_start, (u32)(helpers_blob_end - helpers_blob_start));
    copy_bytes(0x240000, s1_blob_start, (u32)(s1_blob_end - s1_blob_start));
    setup_paging();
    copy_bytes(0x800000, shell_blob_start, (u32)(shell_blob_end - shell_blob_start));
    /* console port used by the CEFDK printf helper (COM1) */
    *(volatile unsigned short *)0xF6094 = 0x3F8;
    /* TEST PATCH: replace the hardware probe 0xeaf8a (needs the CEFDK
     * device registry) with a stub that reports a synthetic SPI flash ID. */
    const u8 fake_probe[] = {
        0x8b, 0x44, 0x24, 0x04,       /* mov eax,[esp+4] */
        0xc6, 0x00, 0x01,             /* mov byte [eax],0x01 */
        0xc6, 0x40, 0x01, 0x20,       /* mov byte [eax+1],0x20 */
        0xc6, 0x40, 0x02, 0x18,       /* mov byte [eax+2],0x18 */
        0xc3                          /* ret */
    };
    copy_bytes(0xEAF8A, (const char *)fake_probe, sizeof(fake_probe));
    puts_("segments loaded (s1@0xF0000, helpers@0xC0000, shell@0x800000), probe patched\n");

    static char a0[] = "spi_flash";
    static char a1[] = "info";
    static char *argv1[] = { a0, 0 };
    static char *argv2[] = { a0, a1, 0 };
    cmd_fn fn = (cmd_fn)0x813eef;
    /* initialise the CEFDK libc console stream (0xdb46c: lazy open of
     * "/dev/tty" -> stdout fd in 0xcb3c4) */
    { int (*init_stdout)(void) = (int (*)(void))0xdb46c;
      int fd = init_stdout();
      puts_("stdout fd#1="); hex((u32)fd);
      fd = init_stdout();
      puts_(" fd#2="); hex((u32)fd); putc_('\n'); }
    /* redirect the CEFDK console stream write hook to the serial port */
    *(volatile u32 *)0xcb3bc = (u32)&my_write;
    puts_("CALLING spi_flash (argc=1 -> usage)\n");
    int rc1 = fn(1, argv1);
    puts_("RETURNED rc="); hex((u32)rc1); putc_('\n');
    puts_("CALLING spi_flash info (argc=2)\n");
    int rc2 = fn(2, argv2);
    puts_("RETURNED rc="); hex((u32)rc2); putc_('\n');

    static char a2[] = "rd";
    static char abad[] = "zzz";
    static char a3[] = "0x200000";
    static char a4[] = "0x10";
    static char *argv3[] = { a0, a2, abad, a3, a4, 0 };
    puts_("CALLING spi_flash rd <bad addr> (argc=5)\n");
    int rc3 = fn(5, argv3);
    puts_("RETURNED rc="); hex((u32)rc3); putc_('\n');

    static char b2[] = "wr";
    static char b3[] = "0x0";
    static char b4[] = "0x200000";
    static char b5[] = "zzz";
    static char *argv4[] = { a0, b2, b3, b4, b5, 0 };
    puts_("CALLING spi_flash wr <bad size> (argc=5)\n");
    int rc4 = fn(5, argv4);
    puts_("RETURNED rc="); hex((u32)rc4); putc_('\n');

    /* ---- virtual flash backend (0x300000) + real rd/wr paths ---- */
    for (int i = 0; i < 0x100; i++)
        ((volatile u8 *)0x300000)[i] = (u8)(i ^ 0x5A);
    copy_bytes(0xeaef7, spi_rd_stub, (u32)(spi_rd_stub_end - spi_rd_stub));
    copy_bytes(0xeaeb2, spi_wr_stub, (u32)(spi_wr_stub_end - spi_wr_stub));

    static char r2[] = "rd", r3[] = "0x0", r4[] = "0x500000", r5[] = "0x10";
    static char *argv5[] = { a0, r2, r3, r4, r5, 0 };
    puts_("CALLING spi_flash rd 0x0 0x500000 0x10 (real rd branch, virtual flash)\n");
    int rc5 = fn(5, argv5);
    puts_("RETURNED rc="); hex((u32)rc5);
    {
        int ok = 1;
        for (int i = 0; i < 0x10; i++)
            if (((volatile u8 *)0x500000)[i] != (u8)(i ^ 0x5A)) ok = 0;
        puts_(ok ? " RD-MATCH\n" : " RD-MISMATCH\n");
    }

    static char w2[] = "wr", w3[] = "0x10", w4[] = "0x500000", w5[] = "0x4";
    static char *argv6[] = { a0, w2, w3, w4, w5, 0 };
    puts_("CALLING spi_flash wr 0x10 0x500000 0x4 (real wr branch, virtual flash)\n");
    int rc6 = fn(5, argv6);
    puts_("RETURNED rc="); hex((u32)rc6);
    {
        int ok = 1;
        for (int i = 0; i < 4; i++)
            if (((volatile u8 *)0x300010)[i] != (u8)(i ^ 0x5A)) ok = 0;
        puts_(ok ? " WR-MATCH\n" : " WR-MISMATCH\n");
    }
    finish(0);
}
