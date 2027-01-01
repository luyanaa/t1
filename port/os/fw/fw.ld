/* Linker script for the OS platform firmware image (round 63+, F0).
 *
 * Memory map (VA == PA, MMU off at reset; RED window):
 *   0xfffff0000000  trap vector table (0x4000: 256 hw slots + ta slots)
 *   0xfffff0004000  firmware boot body / text / data
 *
 * The kernel image does NOT live here: it is preloaded into the low
 * cacheable DRAM window separately (PA[39]=0 region) and entered with
 * the documented handoff.  The firmware itself must stay in the RED
 * window because that is where the core starts fetching in RED mode.
 */
ENTRY(Power_On_Reset)
SECTIONS
{
  . = 0xfffff0000000;
  .vectors : { *(.vectors) }
  . = 0xfffff0004000;
  .boot : { *(.boot) }
  .text : { *(.text*) }
  .data : { *(.data*) *(.rodata*) }
  .bss  : { *(.bss) }
}
