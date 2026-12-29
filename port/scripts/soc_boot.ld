/* Linker script for the standalone round-32 SoC boot image.
   See port/scripts/soc_boot.s for the memory map. */
ENTRY(Power_On_Reset)
SECTIONS
{
  /* Trap vector table: 0x200 slots x 0x20 bytes = 0x4000. */
  . = 0xfffff0000000;
  .vectors : { *(.vectors) }

  /* Reset preamble and pass/fail/trap handlers, right after vectors. */
  . = 0xfffff0004000;
  .boot    : { *(.boot) }

  /* Boot test body: still inside the 64KB ROM window
     (PA 0xfff0008000, offset 0x8000). */
  . = 0xfffff0008000;
  .text : { *(.text*) }
  /* diag2hex emits 64-bit words keyed by PA/8; keep data 8-byte aligned
     so packed strings/rodata do not get shifted when the linker places
     .text at a 4-mod-8 end address. */
  . = ALIGN(8);
  .data : { *(.data*) *(.rodata*) }
  .bss  : { *(.bss) }

  /* Status sink symbol; the store is caught by t1_iob's MMIO monitor,
     not by memory.  Out of ROM range (PA 0xfff0020000), filtered by the
     ROM generator. */
  . = 0xfffff0020000;
  .tstatus : { *(.tstatus*) }
}
