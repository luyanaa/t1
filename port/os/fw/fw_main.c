/* fw_main.c - firmware main flow (round 63, F1/F2).  Entered from the
 * asm boot stub once %tba/%hpstate/%sp are set up. */
#include "fw_of.h"

void fwmain(void)
{
	fw_con_puts("T1-OSFW round63 F2 mini-OF alive\n");
	fw_of_selftest();
	fw_con_puts("fw: requesting platform reset\n");
	*(volatile u64 *)(0xfff0021000UL + 0x20) = 1;
	for (;;) ;
}
