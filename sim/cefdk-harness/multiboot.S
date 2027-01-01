/* SPDX-License-Identifier: GPL-2.0-or-later
 * Multiboot header + entry + exception stubs for the CEFDK shell harness.
 * QEMU loads this ELF with -kernel; entry runs in flat 32-bit protected
 * mode with paging off (multiboot machine state).
 */
.set MB_MAGIC, 0x1BADB002
.set MB_FLAGS, 0
.set MB_CKSUM, -(MB_MAGIC + MB_FLAGS)

.section .multiboot, "a"
.align 4
.long MB_MAGIC
.long MB_FLAGS
.long MB_CKSUM

.section .text
.global _start
_start:
    cli
    mov $stack_top, %esp
    call harness_main
1:  hlt
    jmp 1b

/* exception stubs: vectors 0..31; error-code vectors: 8,10,11,12,13,14,17,21 */
.macro ISR_NOERR n
.global isr\n
isr\n:
    pushl $0
    pushl $\n
    jmp isr_common
.endm
.macro ISR_ERR n
.global isr\n
isr\n:
    pushl $\n
    jmp isr_common
.endm

ISR_NOERR 0
ISR_NOERR 1
ISR_NOERR 2
ISR_NOERR 3
ISR_NOERR 4
ISR_NOERR 5
ISR_NOERR 6
ISR_NOERR 7
ISR_ERR   8
ISR_NOERR 9
ISR_ERR   10
ISR_ERR   11
ISR_ERR   12
ISR_ERR   13
ISR_ERR   14
ISR_NOERR 15
ISR_NOERR 16
ISR_ERR   17
ISR_NOERR 18
ISR_NOERR 19
ISR_NOERR 20
ISR_ERR   21
ISR_NOERR 22
ISR_NOERR 23
ISR_NOERR 24
ISR_NOERR 25
ISR_NOERR 26
ISR_NOERR 27
ISR_NOERR 28
ISR_NOERR 29
ISR_NOERR 30
ISR_NOERR 31

.extern fault_handler
isr_common:
    pusha
    mov %esp, %eax        /* struct: edi esi ebp esp ebx edx ecx eax vec err eip cs eflags */
    push %eax
    call fault_handler
    cli
1:  hlt
    jmp 1b

.section .bss
.align 16
stack_bottom:
    .skip 0x10000
stack_top:

.section .rodata
.global helpers_blob_start, helpers_blob_end
helpers_blob_start:
    .incbin "helpers.bin"
helpers_blob_end:
.global shell_blob_start, shell_blob_end
shell_blob_start:
    .incbin "shell.bin"
shell_blob_end:

.global s1_blob_start, s1_blob_end
s1_blob_start:
    .incbin "s1.bin"
s1_blob_end:

/* Virtual SPI flash backend stubs (copied over 0xeaef7 read / 0xeaeb2 write
 * in the helpers segment): args (buf, addr, size, extra), flash RAM at
 * physical/virtual 0x300000. */
.section .text
.global spi_rd_stub, spi_rd_stub_end, spi_wr_stub, spi_wr_stub_end
spi_rd_stub:
    push %esi
    push %edi
    push %ecx
    mov 16(%esp), %edi
    mov 20(%esp), %esi
    add $0x300000, %esi
    mov 24(%esp), %ecx
    cld
    rep movsb
    xor %eax, %eax
    pop %ecx
    pop %edi
    pop %esi
    ret
spi_rd_stub_end:

spi_wr_stub:
    push %esi
    push %edi
    push %ecx
    mov 16(%esp), %esi
    mov 20(%esp), %edi
    add $0x300000, %edi
    mov 24(%esp), %ecx
    cld
    rep movsb
    xor %eax, %eax
    pop %ecx
    pop %edi
    pop %esi
    ret
spi_wr_stub_end:
