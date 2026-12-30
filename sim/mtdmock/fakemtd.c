/* SPDX-License-Identifier: GPL-2.0-or-later */

/* Minimal i386 LD_PRELOAD shim emulating the two MTD ioctls used by libmfh.
 * Built freestanding (-nostdlib) so no 32-bit libc/toolchain is needed.
 * Backed by a regular file (e.g. /dev/mtd0) inside the sandbox.
 */
typedef unsigned int u32;
typedef unsigned long long u64;

struct mtd_info_user {
    unsigned char type;   /* 3 = MTD_NORFLASH */
    u32 flags;
    u32 size;
    u32 erasesize;
    u32 writesize;
    u32 oobsize;
    u64 padding;
};

struct erase_info_user {
    u32 start;
    u32 length;
};

#define MEMGETINFO 0x80204d01UL
#define MEMERASE   0x40084d02UL

int ioctl(int fd, unsigned long req, ...) {
    __builtin_va_list ap;
    __builtin_va_start(ap, req);
    void *arg = __builtin_va_arg(ap, void *);
    __builtin_va_end(ap);
    (void)fd;
    if (req == MEMGETINFO) {
        struct mtd_info_user *m = (struct mtd_info_user *)arg;
        m->type = 3;             /* MTD_NORFLASH */
        m->flags = 0x400;        /* MTD_WRITEABLE */
        m->size = 16u * 1024u * 1024u;
        m->erasesize = 64u * 1024u;
        m->writesize = 1;
        m->oobsize = 0;
        m->padding = 0;
        return 0;
    }
    if (req == MEMERASE) {
        /* Pretend erase succeeded; regular file writes overwrite the rest. */
        (void)arg;
        return 0;
    }
    return -1; /* ENOTTY-ish; tests will show if other ioctls are needed */
}
