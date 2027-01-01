ENTRY(_start)
PHDRS { text PT_LOAD FLAGS(7); }
SECTIONS {
  . = 0x100000;
  .text : { *(.multiboot) *(.text*) } :text
  .rodata : { *(.rodata*) } :text
  .data : { *(.data*) } :text
  .bss : { *(.bss*) *(COMMON) } :text
}
