/* fw_main.c - firmware main flow (round 63, F1/F2).  Entered from the
 * asm boot stub once %tba/%hpstate/%sp are set up. */
#include "fw_of.h"

/* hypercall trampoline: the sun4v calling shape in one instruction
 * sequence.  fncode in %o5, args in o0..o4, ta 0x80; returns status
 * in %o0, ret1 in %o1 per the hypervisor ABI. */
extern unsigned long fw_hvcall(unsigned long fncode, unsigned long a0,
			       unsigned long a1, unsigned long a2,
			       unsigned long a3, unsigned long a4);
/* the trampoline publishes the ret1 register channel here after each
 * hypercall (single-cpu v1, non-nesting) */
extern unsigned long fw_last_hvret1;

void fw_hv_selftest(void)
{
	unsigned long st;

	fw_con_puts("F3 hv selftest: ");

	/* cons_putchar through the hypercall path */
	st = fw_hvcall(0x61, 'V', 0, 0, 0, 0);
	if (st != 0) { fw_con_puts("putchar FAIL\n"); return; }

	/* mach_desc sizing probe: len 0 must return EOK with real_len > 0 */
	{
		fw_last_hvret1 = 0;
		st = fw_hvcall(0x01, 0, 0, 0, 0, 0);
		if (st != 0) { fw_con_puts("mdesc-probe FAIL\n"); return; }
		if (fw_last_hvret1 == 0) { fw_con_puts("mdesc-len FAIL\n"); return; }
		fw_con_puts("mdesc len ok ");
	}

	/* unimplemented function must return ENOTSUPPORTED, not crash */
	st = fw_hvcall(0xfe, 0, 0, 0, 0, 0);
	if (st != 15) { fw_con_puts("unimpl FAIL\n"); return; }

	fw_con_puts("ALL PASS\n");
}

/* kernel handoff shape (OS_SUN4V_SERVICES.md section 6):
 * - entry PA/VA 0x404000 (vmlinux HdrS + sparc64_boot, VA==PA 1:1);
 * - %o4 = the client-interface handler address (fw_cif_dispatch is
 *   directly ABI-compatible: cell-array pointer in %o0);
 * - %sp valid with the standard 2047 bias so the boot-time prom-call
 *   argument arrays can be spilled;
 * - MMU off; the kernel establishes its own mappings through the
 *   OF map/translate dance and the mmu hypercall family. */
extern void fw_boot_kernel(void);	/* fw_boot.s asm entry shim */

void fwmain(void)
{
	fw_con_puts("T1-OSFW round63 F4 alive\n");
#ifdef FW_SELFTEST
	fw_of_selftest();
	fw_hv_selftest();
	fw_con_puts("fw: requesting platform reset\n");
	*(volatile u64 *)(0xfff0021000UL + 0x20) = 1;
	for (;;) ;
#else
	/* seed the boot translation: the kernel's first act after entry is
	 * translate(PC-in-kernel) through the mmu instance, followed by
	 * map(KERNBASE, ksize).  translate must succeed or the boot dies
	 * before the first console line.  Six 4MB granules cover the
	 * kernel image extent (0x400000 + ~20MB); the kernel's own map()
	 * then merges onto the same entries.  These OF-instance mappings
	 * are translations OF is contracted to publish for the boot
	 * client; the kernel replaces them with its own locked entries
	 * as it comes up. */
	{
		/* ONE granule suffices: the kernel translate()s only its own
		 * PC (inside the first granule), reads phys_lo for the 4MB
		 * base, then map()s KERNBASE..roundup(ksize) itself - those
		 * merge onto this entry and extend the table.  Everything
		 * before MMU-enable is physical access anyway, so no other
		 * translation needs to pre-exist.  This cuts the seeding
		 * cost ~6x, and uncached firmware execution time is the
		 * dominant boot-iteration wall cost. */
		fw_map_install(0x400000UL, 0x400000UL, 0x400000UL);
	}
	/* round-63 perf-correctness: hypervisor service code relocates into
	 * cacheable DRAM.  Live failure evidence (kboot14): the first
	 * kernel window spill entered fw_spill_normal correctly, but every
	 * uncached RED-window instruction fetch costs ~1500 sim-ticks and
	 * kernel boot invokes thousands of window fills/spills - the boot
	 * would not finish in any feasible wall time.  The image layout is
	 * branch-relative within .boot/.text/.hvectors (verified by
	 * inspection: all intra-service control flow is pc-relative; only
	 * data references are absolute, and data stays in the RED copy),
	 * so a flat copy of [0x4000, 0xa000) - boot+text+hvectors - is a
	 * valid service body.  %htba repoints at copy+0x4000 (the hvectors
	 * region inside the copy), the CIF pointer becomes copy-based, and
	 * translations for the copy page are locked next to the RED lock.
	 * Copy target PA 0x8000000 (128MB boundary, 32KB-aligned):
	 * deliberately OUTSIDE the mdesc memblock (128MB @ PA0) so the
	 * kernel's allocator can never collide with hypervisor memory -
	 * exactly how real sun4v hypervisor memory is carved out of the
	 * machine description.  Sparse memory serves it physically. */
	{
		extern void *memcpy(void *, const void *, unsigned long);
		extern void fw_relocate_hv(unsigned long htba);
		memcpy((void *)0x8000000UL, (const void *)0xfffff0004000UL,
		       0x6000UL);
		/* the jump slots and hypercall glue are branch-internal;
		 * only %htba and the CIF base move. */
		fw_relocate_hv(0x8000000UL + 0x4000UL);
	}
	fw_con_puts("fw: jumping to kernel at 0x404000\n");
	fw_boot_kernel();
	fw_con_puts("fw: kernel returned - impossible\n");
	for (;;) ;
#endif
}
