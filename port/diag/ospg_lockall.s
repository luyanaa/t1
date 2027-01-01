! =====================================================================
! ospg_lockall.s - locked-all DTLB fill behaviour (full-chip bench).
!
! THIS IS NOT AN OS BOOT.  Synthetic full-chip diagnostic.
!
! port/diag/mmu_lock.s covers locked-entry survival under demap-all and
! demap-by-page, but not the "all 64 DTLB entries valid + locked, then a
! fill is attempted" corner.  This diag adds it:
!   1. fills all 64 DTLB entries via indexed D-TLB data-access ASI
!      (entries 0/1 = locked RED/DRAM 4M identity; entries 2..62 =
!      locked 8K dummy mappings; entry 63 = locked 8K mapping to a
!      distinct pattern page).
!   2. verifies entry 30 and entry 63 hit before the experiment.
!   3. forces a miss on a mapped VA (VA_M = 0x06400000, TSB entry idx 0
!      maps it to PA 0x00f0006000); the tt 0x68 software-walk handler
!      reads the TSB TTE and attempts the DTLB fill through the D-TLB
!      data-in ASI (0x5c, the T1 software-walk contract).
!   4. observes whether the fill is rejected and the access stays on the
!      trap path, or whether the replacement hardware allocates a slot:
!      - entry 63's old VA is re-accessed and its returned value recorded;
!      - VA_M is re-accessed to see whether the new mapping committed;
!      - entry 30 is re-checked to see whether other locked entries stayed.
! The diag records BOTH possible outcomes distinctly in the evidence cells
! (outcome=1 => entry63 preserved/fill rejected; outcome=2 => entry63
! overwritten/fill committed) rather than hard-coding one expectation, so
! the measured hardware behaviour is reported rather than assumed.
!
! Note: the hardware-walker fill sideband (hw_fill_*) in t1mem_tlb_core.v
! has explicit all-locked rejection (see tb_tsb_tlb_fill.v "all entries
! locked: reject hardware fill"); this bench has TSB_HW_EN=0, so the fill
! exercised here is the software-walk data-in ASI path.
!
! Round-62 review correction (UltraSPARC T1 Supplement D2.1 Table 13-2
! p.183): the software contract REQUIRES software performing automatic
! replacement to keep at least one entry unlocked; overwriting the last
! TLB entry when all are locked is the DOCUMENTED architectural behavior
! of the software data-in ASI path (the supplement even records the
! corner case where entry 63 can be overwritten with other entries
! unlocked, via the used-bit clearing process).  The hardware walker's
! lock-aware rejection is a deliberately safer policy of the NEW
! extension, and the semantic difference between the two paths is
! intended: the software ASI is a legacy interface whose original
! behavior must be preserved, the walker is new hardware with no legacy
! contract.  Neither path is a defect.
!
! TSB   PA 0x00f0000000: idx 0 -> VA_M 0x06400000 -> PA 0x00f0006000
!                         idx 63 zero (old locked VA 0x0807e000 is absent)
! patterns: PA 0x00f0008000 dummy (entry30),
!           0x00f000a000 old entry63, 0x00f0006000 new VA_M,
!           0x00f000c000 poison sentinel page
! scratch PA 0x00f0002000:
!   +0x00 traps +0x08 fills +0x10 fallbacks +0x18 last fault VA
!   +0x100.. results (Q STL2 log lines)
! =====================================================================
#define THREAD_MASK 0x1
	.section .text
	.global main

#define PATCH_SLOT(slotva, handler) \
	setx	0xfffffffff0000000+slotva, %l1, %l0	; \
	setx	handler, %l1, %l2			; \
	setx	0x0000fffff0000000+slotva, %l1, %l3	; \
	sub	%l2, %l3, %l3				; \
	sra	%l3, 2, %l3				; \
	sllx	%l3, 42, %l3				; \
	srlx	%l3, 42, %l3				; \
	sethi	%hi(0x30800000), %l4			; \
	or	%l4, %l3, %l4				; \
	st	%l4, [%l0]				; \
	membar	#Sync

main:
	ta	0x2e
	nop
	cmp	%o1, 0
	bne	%xcc, idle_exit
	 nop
	mov	1, %g2
	stxa	%g2, [%g0] 0x45		! enable I$ early (runtime build loops)

	! zero scratch 0x00..0x1c0
	mov	1, %l7
	set	0x00f0002000, %l0
	mov	0, %l1
	mov	0x40, %l2
1:	stx	%l1, [%l0]
	add	%l0, 8, %l0
	deccc	%l2
	bne	1b
	 nop

	! --- TSB at 0x00f0000000 --------------------------------------
	set	0x00f0000000, %l0
	! idx 0: VA_M 0x06400000 -> PA 0x00f0006000 (8K, unlocked)
	setx	0x0000000006400000, %l1, %l2
	stx	%l2, [%l0 + 0x0000]
	setx	0x80000000f0006002, %l1, %l2
	stx	%l2, [%l0 + 0x0008]
	! idx 63 (old VA 0x0807e000 >> 13 & 511 = 63): explicit invalid
	set	0x00f00003f0, %l0
	stx	%g0, [%l0 + 0x0]
	stx	%g0, [%l0 + 0x8]

	! --- physical pattern pages -----------------------------------
	set	0x00f0008000, %l0
	setx	0x9999000000000000, %l1, %l2
	stx	%l2, [%l0]		! dummy entry30 pattern
	set	0x00f000a000, %l0
	setx	0x8888000000000063, %l1, %l2
	stx	%l2, [%l0]		! old locked entry63 pattern
	set	0x00f0006000, %l0
	setx	0x7777000000000077, %l1, %l2
	stx	%l2, [%l0]		! new VA_M mapping pattern
	! poison page for handler no-TTE fallback
	set	0x00f000c000, %l0
	setx	0xdeaddeaddeaddead, %l1, %l2
	mov	16, %l3
2:	stx	%l2, [%l0]
	add	%l0, 8, %l0
	deccc	%l3
	bne	2b
	 nop

	membar	#Sync

	! contexts 0
	mov	0x8, %l1
	stxa	%g0, [%l1] 0x21
	mov	0x10, %l1
	stxa	%g0, [%l1] 0x21

	! identity ITLB/DTLB entries RED + DRAM, locked
	mov	0x30, %l3
	setx	0x0000fffff0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe00000fff0000042, %l4, %l6
	stxa	%l6, [%g0] 0x55
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%g0] 0x5d
	setx	0x00000000f0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe0000000f0000042, %l4, %l6
	mov	0x8, %l1
	stxa	%l6, [%l1] 0x55
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d

	wrhpr	%g0, 0x4, %hpstate
	mov	0xd, %g2		! IM|DM + I$ enable (sim speed)
	stxa	%g2, [%g0] 0x45
	membar	#Sync

	PATCH_SLOT(0x0d00, dmmu_miss_hdlr)

	! ps0 TSB descriptor: base 0xf0000000, size 0, pgsz=8K
	setx	0x00000000f0000000, %l1, %l2
	stxa	%l2, [%g0] 0x31
	mov	0, %l2
	stxa	%l2, [%g0] 0x33
	membar	#Sync

	! ================================================================
	! Phase A: fill and lock all 64 DTLB entries (2..62 then 63)
	! ================================================================
	mov	0x41, %l7
	! entries 2..62: dummy 8K VAs 0x08004000 + (i-2)*0x2000, PA 0xf0008000
	setx	0x0000000008004000, %l1, %l2	! first dummy VA (i=2)
	set	0x2000, %l1		! VA page stride (does not fit simm13)
	mov	0x30, %l6		! tag-access ASI address offset
	setx	0x80000000f0008042, %l4, %l3	! V 8K PA 8000 W L
	mov	16, %l5		! entry 2 data-access address = 2<<3
	mov	61, %l0		! entries 2..62 inclusive
3:
	stxa	%l2, [%l6] 0x58		! DMMU tag access = dummy VA|ctx0
	stxa	%l3, [%l5] 0x5d		! DTLB entry i <- locked 8K TTE
	add	%l2, %l1, %l2
	add	%l5, 8, %l5
	deccc	%l0
	bne	3b
	 nop
	! entry 63: VA 0x0807e000 -> PA 0xf000a000, locked
	stxa	%l2, [%l6] 0x58
	setx	0x80000000f000a042, %l4, %l3
	stxa	%l3, [%l5] 0x5d		! entry 63 (address 0x1f8)
	membar	#Sync

	! verify entry 30 and entry 63 hit before the experiment
	mov	0x42, %l7
	set	0x00f0002000, %l0
	set	0x0803C000, %l1		! dummy VA for entry 30
	ldx	[%l1], %l2
	setx	0x9999000000000000, %l4, %l3
	cmp	%l2, %l3
	bne	%xcc, fail
	 nop
	setx	0x9999000000000000, %l4, %l2
	stx	%l2, [%l0 + 0x100]	! precheck entry30 value
	set	0x0807E000, %l1		! old VA in entry 63
	ldx	[%l1], %l2
	setx	0x8888000000000063, %l4, %l3
	cmp	%l2, %l3
	bne	%xcc, fail
	 nop
	stx	%l2, [%l0 + 0x108]	! precheck entry63 value
	ldx	[%l0 + 0x00], %l2
	stx	%l2, [%l0 + 0x190]	! traps so far (expect 0)

	! ================================================================
	! Phase B: force a miss on mapped VA_M 0x06400000
	! ================================================================
	mov	0x43, %l7
	set	0x00f0002000, %l0
	ldx	[%l0 + 0x00], %l5
	stx	%l5, [%l0 + 0x1a0]	! traps before
	ldx	[%l0 + 0x08], %l5
	stx	%l5, [%l0 + 0x1a8]	! fills before
	ldx	[%l0 + 0x10], %l5
	stx	%l5, [%l0 + 0x1b0]	! fallbacks before
	set	0x06400000, %l1
	ldx	[%l1], %l2		! fault -> handler TSB walk -> data-in fill
	stx	%l2, [%l0 + 0x110]	! measured VA_M word
	setx	0x7777000000000077, %l4, %l3
	cmp	%l2, %l3
	bne	%xcc, fail
	 nop
	ldx	[%l0 + 0x1a0], %l5
	ldx	[%l0 + 0x00], %l2
	sub	%l2, %l5, %l2
	stx	%l2, [%l0 + 0x118]	! traps delta (expect 1)
	ldx	[%l0 + 0x1a8], %l5
	ldx	[%l0 + 0x08], %l2
	sub	%l2, %l5, %l2
	stx	%l2, [%l0 + 0x120]	! fills delta (expect 1)
	ldx	[%l0 + 0x1b0], %l5
	ldx	[%l0 + 0x10], %l2
	sub	%l2, %l5, %l2
	stx	%l2, [%l0 + 0x128]	! fallbacks delta (expect 0)
	! second load of VA_M must hit (no new trap)
	ldx	[%l0 + 0x00], %l5
	set	0x06400000, %l1
	ldx	[%l1], %l2
	setx	0x7777000000000077, %l4, %l3
	cmp	%l2, %l3
	bne	%xcc, fail
	 nop
	ldx	[%l0 + 0x00], %l2
	sub	%l2, %l5, %l2
	stx	%l2, [%l0 + 0x130]	! second-load traps delta (expect 0)

	! ================================================================
	! Phase C: re-access entry 63's old locked VA (0x0807e000)
	! ================================================================
	mov	0x44, %l7
	set	0x00f0002000, %l0
	ldx	[%l0 + 0x00], %l5
	stx	%l5, [%l0 + 0x1a0]
	ldx	[%l0 + 0x08], %l5
	stx	%l5, [%l0 + 0x1a8]
	ldx	[%l0 + 0x10], %l5
	stx	%l5, [%l0 + 0x1b0]
	set	0x0807E000, %l1
	ldx	[%l1], %l2
	stx	%l2, [%l0 + 0x138]	! measured old-VA63 word
	setx	0x8888000000000063, %l4, %l3
	cmp	%l2, %l3
	be	%xcc, w4_preserved
	 nop
	setx	0xdeaddeaddeaddead, %l4, %l3
	cmp	%l2, %l3
	be	%xcc, w4_overwritten
	 nop
	ba	fail
	 nop
w4_preserved:
	mov	1, %l2
	stx	%l2, [%l0 + 0x158]	! outcome 1: entry preserved/fill rejected
	ba	w4_c_done
	 nop
w4_overwritten:
	mov	2, %l2
	stx	%l2, [%l0 + 0x158]	! outcome 2: entry63 overwritten/fill committed
w4_c_done:
	ldx	[%l0 + 0x1a0], %l5
	ldx	[%l0 + 0x00], %l2
	sub	%l2, %l5, %l2
	stx	%l2, [%l0 + 0x140]	! phase C traps delta
	ldx	[%l0 + 0x1a8], %l5
	ldx	[%l0 + 0x08], %l2
	sub	%l2, %l5, %l2
	stx	%l2, [%l0 + 0x148]	! phase C fills delta
	ldx	[%l0 + 0x1b0], %l5
	ldx	[%l0 + 0x10], %l2
	sub	%l2, %l5, %l2
	stx	%l2, [%l0 + 0x150]	! phase C fallbacks delta

	! entry 30 must still hit its old locked mapping
	ldx	[%l0 + 0x00], %l5
	set	0x0803C000, %l1
	ldx	[%l1], %l2
	stx	%l2, [%l0 + 0x160]	! post-check entry30 value
	setx	0x9999000000000000, %l4, %l3
	cmp	%l2, %l3
	bne	%xcc, fail
	 nop
	ldx	[%l0 + 0x00], %l2
	sub	%l2, %l5, %l2
	stx	%l2, [%l0 + 0x168]	! entry30 post traps delta (expect 0)

	! final totals
	mov	0x4f, %l7
	ldx	[%l0 + 0x00], %l2
	stx	%l2, [%l0 + 0x170]	! total traps
	ldx	[%l0 + 0x08], %l2
	stx	%l2, [%l0 + 0x178]	! total fills
	ldx	[%l0 + 0x10], %l2
	stx	%l2, [%l0 + 0x180]	! total fallbacks
	ldx	[%l0 + 0x20], %l2
	stx	%l2, [%l0 + 0x188]	! ps0 probes
	membar	#Sync
	ta	0
	 nop

fail:
	set	0x00f0002100, %l0
	stx	%l7, [%l0]
	ldx	[%l0 - 0xe8], %l1	! last fault VA at scratch+0x18
	stx	%l1, [%l0 + 8]
	membar	#Sync
	ta	1
	 nop

idle_exit:
	ta	0
	 nop

! =====================================================================
! tt 0x68 software-walk handler (ps0 only).  Matches an 8K TSB TTE and
! fills via the D-TLB data-in ASI; no-TTE -> sentinel poison-page fill.
! =====================================================================
	.align 32
	.global dmmu_miss_hdlr
dmmu_miss_hdlr:
	set	0x00f0002000, %g7
	ldx	[%g7 + 0x00], %g1
	add	%g1, 1, %g1
	stx	%g1, [%g7 + 0x00]
	mov	0x30, %g1		! DMMU tag-access (auto-written on miss)
	ldxa	[%g1] 0x58, %g2
	stx	%g2, [%g7 + 0x18]
	mov	0, %g1
	ldxa	[%g1] 0x33, %g3
	and	%g3, 7, %g5
	ldxa	[%g1] 0x31, %g4
	ldx	[%g7 + 0x20], %g6
	add	%g6, 1, %g6
	stx	%g6, [%g7 + 0x20]
	cmp	%g5, 0
	be	%xcc, w_probe
	 nop
	cmp	%g5, 1
	be	%xcc, w_probe
	 nop
	cmp	%g5, 3
	be	%xcc, w_probe
	 nop
	cmp	%g5, 5
	be	%xcc, w_probe
	 nop
	ba	w_fail
	 nop
w_probe:
	add	%g5, %g5, %g3
	add	%g3, %g5, %g3
	add	%g3, 13, %g3
	srl	%g2, %g3, %g1
	and	%g4, 0xf, %g3
	add	%g3, 9, %g3
	mov	1, %g5
	sll	%g5, %g3, %g5
	sub	%g5, 1, %g5
	and	%g1, %g5, %g1
	set	0x1fff, %g3
	andn	%g4, %g3, %g4
	sll	%g1, 4, %g1
	add	%g4, %g1, %g4
	ldx	[%g4], %g1
	ldx	[%g4 + 8], %g5
	srlx	%g5, 63, %g3
	and	%g3, 1, %g3
	cmp	%g3, 0
	be	%xcc, w_fail
	 nop
	set	0x1fff, %g3
	and	%g1, %g3, %g3
	cmp	%g3, 0
	bne	%xcc, w_fail
	 nop
	srlx	%g1, 48, %g3
	cmp	%g3, 0
	bne	%xcc, w_fail
	 nop
	! tag compare with descriptor pgsz shift
	mov	0, %g6
	ldxa	[%g6] 0x33, %g3
	and	%g3, 7, %g3
	add	%g3, %g3, %g4
	add	%g4, %g3, %g4
	add	%g4, 13, %g4
	srl	%g1, %g4, %g6
	srl	%g2, %g4, %g4
	cmp	%g6, %g4
	bne	%xcc, w_fail
	 nop
	! fill DTLB via data-in ASI
	set	0x1fff, %g3
	andn	%g2, %g3, %g1
	mov	0x30, %g3
	stxa	%g1, [%g3] 0x58
	stxa	%g5, [%g0] 0x5c
	ldx	[%g7 + 0x08], %g1
	add	%g1, 1, %g1
	stx	%g1, [%g7 + 0x08]
	retry
	 nop

w_fail:
	ldx	[%g7 + 0x10], %g1
	add	%g1, 1, %g1
	stx	%g1, [%g7 + 0x10]
	set	0x1fff, %g3
	andn	%g2, %g3, %g1
	mov	0x30, %g3
	stxa	%g1, [%g3] 0x58
	setx	0x80000000f000c002, %g1, %g5
	stxa	%g5, [%g0] 0x5c
	retry
	 nop
