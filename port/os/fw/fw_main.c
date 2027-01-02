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
		/* the boot contract is that the kernel's ENTIRE image extent
		 * is already translated at entry: head_64.S translate()s
		 * only its own PC to DISCOVER the existing mapping base,
		 * but execution roams the whole image (data + text span
		 * ~20MB) long before the map() sequence completes.  The
		 * kboot19 one-granule experiment died at tt 0x05 (ITLB
		 * miss) immediately after entry - live evidence that the
		 * single granule was insufficient.  Six 4MB granules
		 * cover the kernel image end 0x17caec8 with margin; the
		 * kernel's own map() calls merge onto these entries. */
		int gsi;
		/* seed coverage re-analysis (round 63): identity translations
		 * only matter BEFORE the kernel registers its TSBs - after
		 * that, kernel-linear-map accesses are high-VA and miss
		 * regardless (the hypervisor TSB walk is the S4 boundary,
		 * planned).  The pre-registration identity touches are the
		 * kernel image itself plus early memblock allocations, and
		 * memblock allocates bottom-up right after the image end.
		 * Eight granules = 32MB covers the image (~20MB) with
		 * allocation margin; the kboot25 32-granule seed was
		 * over-insurance at 4x the wall cost of this one.  If a
		 * later boot experiment dies on an identity access above
		 * 32MB before tsb registration, THAT is the evidence to
		 * widen again - not speculation. */
		for (gsi = 0; gsi < 8; gsi++)
			fw_map_install((u64)gsi * 0x400000UL,
			               (u64)gsi * 0x400000UL,
			               0x400000UL);
	}
	/* round-63 perf-correctness: hypervisor service code runs from a
	 * cacheable DRAM copy.  Live failure evidence (kboot14): the
	 * first kernel window spill entered fw_spill_normal correctly,
	 * but every uncached RED-window instruction fetch costs ~1500
	 * sim-ticks and kernel boot invokes thousands of fills/spills -
	 * boot unfinishable in any feasible wall time.  The image layout
	 * is branch-relative within .boot/.text/.hvectors (inspection
	 * verified); absolute references are data-only and data stays
	 * behind in the RED copy, so the flat copy is a valid service
	 * body.  The copy itself is BENCH-PRELOADED (+hv_copy in
	 * cmp_top_env): the kboot16 runtime memcpy measured minutes of
	 * wall time for 24KB of uncached-executed copy loop, and its
	 * 0x6000 length never even covered the hypercall entry slot
	 * (tt 0x180 at table offset 0x3000).  Copy base PA 0x17c0000:
	 * INSIDE the kernel image's final locked granule (0x1400000-
	 * 0x17fffff).  Placement rationale (round 63): the granule is
	 * the kernel's own permanent locked mapping, never freed and
	 * never re-allocated - hypervisor memory is thereby carved out
	 * without touching the mdesc memblock shape, and the table copy
	 * at base+0x4000 = 0x1800000 is exactly 32KB-aligned as %htba
	 * requires.  The kernel's final-granule bytes 0x17caf00..
	 * 0x17fffff are padding in the image, so nothing collides. */
	{
		extern void fw_relocate_hv(unsigned long htba);
		extern void fw_map_commit(void);
		/* copy relocation re-enabled: the kboot22/23 freezes turned
		 * out to be an infinite self-loop in the copy-jump target
		 * (jumped to the copy of fw_start itself), not a memory
		 * system wedge - see fw_boot.s.  Copy base 0x8004000:
		 * outside the memblock, table copy at 0x8008000 32KB
		 * aligned. */
		fw_relocate_hv(0x8004000UL + 0x4000UL);
		/* one hardware pass over the seeded table: every granule
		 * lands in the real TLBs here, right before MMU enable. */
		fw_map_commit();
	}
	fw_con_puts("fw: jumping to kernel at 0x404000\n");
	fw_boot_kernel();
	fw_con_puts("fw: kernel returned - impossible\n");
	for (;;) ;
#endif
}
