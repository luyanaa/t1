/* Linker script for the round-39 firmware boot-handoff payload. */
ENTRY(_start)
SECTIONS
{
  . = 0x00000000f0000400;
  .text : { *(.text*) }
}
