/* Linker script for running legacy port/diag sources on the round-32/34
   small SoC.  Matches the SoC ROM window and DRAM/status mapping:
     .vectors  VA 0xfffff0000000 (PA 0xfff0000000)
     .boot     VA 0xfffff0004000
     .text     VA 0xfffff0008000 (inside the 64 KiB ROM window)
     .drambuf  PA 0x00000000f0000000 (preloaded into external axi_sram_model)
     .tstatus  VA 0xfffff0020000 (t1_iob status sink, filtered from ROM)
*/
ENTRY(Power_On_Reset)
SECTIONS
{
  . = 0x00000000f0000000;
  .drambuf : { *(.drambuf) }

  . = 0x00000000f0100000;
  .dramtext : { *(.dramtext) }

  . = 0xfffff0000000;
  .vectors : { *(.vectors) }

  .boot : { *(.boot) }

  . = 0xfffff0008000;
  .text : { *(.text*) }
  .data : { *(.data*) *(.rodata*) }
  .bss : { *(.bss) }

  . = 0xfffff0020000;
  .tstatus : { *(.tstatus*) }
}
