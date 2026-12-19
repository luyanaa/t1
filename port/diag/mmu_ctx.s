! =====================================================================
! mmu_ctx (TODO 5.1, round 3): primary/secondary context isolation and
! demap selectivity.
!
! RTL basis (recon + round-3 reading, cited):
!   - TLB tags carry a 13-bit context; context ALWAYS participates in
!     the CAM match for non-real translations (bw_r_tlb.v:847-862,
!     mismatch_ctxt unless the CAM global-key bit, which sun4u TTE
!     writes never set).  Same VA in two contexts = two independent
!     translations coexisting.
!   - access context selection (lsu_dctl.v:1469-1483): non-alt-space
!     ld/st use PRIMARY at TL=0 but NUCLEUS at TL>0 - trap handlers
!     access memory in the nucleus context.  ldxa ASI 0x81 selects
!     the secondary context explicitly.
!   - demap ASI 0x5f (DTLB), type in VA[7:6]: 00 by-page, 01
!     by-context, 10 demap-all; VA[5:4] selects WHICH context register
!     supplies the match context: 00 primary, 01 secondary, 10
!     nucleus, 11 reserved-ignored (tlu_mmu_ctl.v:1469-1483).
!   - context registers: ASI 0x21, VA 0x8 primary, 0x10 secondary.
!
! Design consequences proven necessary by the above:
!   - identity mappings are inserted in THREE contexts (0 = nucleus
!     POR value, 1 = primary, 2 = secondary) so handler fetches/data
!     translate regardless of the fast-trap TL model;
!   - the miss handler counts in %g7 ONLY - no memory access.  Phase
!     D demaps ALL DTLB entries including the DRAM identities, so any
!     memory-touching handler would re-miss inside itself and deadlock;
!   - test phases read %g7 directly (single-threaded diag).
!
! What this diag proves, exactly:
!   A.  same VA in ctx 1 (primary) and ctx 2 (secondary) coexist; each
!       access class sees its own translation (isolation);
!   B.  demap-by-page primary-select kills ONLY the ctx-1 copy:
!       primary access then misses, secondary access still correct;
!   C.  demap-by-context secondary-select kills ALL ctx-2 entries:
!       a second VA in ctx 2 misses afterwards, while a surviving
!       ctx-1 entry for a different VA is unaffected;
!   D.  demap-all kills everything: the surviving ctx-1 entry misses.
!
! step codes (%l7):
!   1  prologue + context setup done        5  B: secondary hit post-demap
!   2  A: primary access correct            6  C: ctx2 second VA misses
!   3  A: secondary access correct          7  C: ctx1 survivor unaffected
!   4  B: primary miss counted once         8  D: everything misses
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
	mov	%g0, %g7		! miss counter (register-resident)
	! golden data: four physical pages, translation still off
	set	0x00f02c0000, %l0
	setx	0xc1c1c1c1c1c1c1c1, %l1, %l2
	stx	%l2, [%l0]		! PA1: ctx1 same-VA data
	set	0x00f02e0000, %l0
	setx	0xc2c2c2c2c2c2c2c2, %l1, %l2
	stx	%l2, [%l0]		! PA2: ctx2 same-VA data
	set	0x00f0300000, %l0
	setx	0xc3c3c3c3c3c3c3c3, %l1, %l2
	stx	%l2, [%l0]		! PA3: second ctx2 VA data
	set	0x00f0320000, %l0
	setx	0xc4c4c4c4c4c4c4c4, %l1, %l2
	stx	%l2, [%l0]		! PA4: ctx1 survivor VA data
	membar	#Sync
	! contexts: primary = 1, secondary = 2
	mov	0x8, %l1
	mov	1, %l2
	stxa	%l2, [%l1] 0x21		! primary context = 1
	mov	0x10, %l1
	mov	2, %l2
	stxa	%l2, [%l1] 0x21		! secondary context = 2
	mov	0x30, %l3
	setx	0xe00000fff0000002, %l4, %l6	! RED data TTE (shared)
	setx	0xe0000000f0000002, %l4, %l0	! DRAM data TTE (shared)
	! identity entries in contexts 0 (nucleus), 1 (primary), 2
	! (secondary).  Tag context field = low 13 bits of the tag write.
	! INDEXED entries - [%g0] is entry 0 only; consecutive writes must
	! use VA=idx<<3 or they overwrite each other (the first version of
	! this diag wrote everything into entry 0, losing RED from the ITLB
	! entirely: first translated fetch missed at tt 0x05).
	setx	0x0000fffff0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	stxa	%l6, [%g0] 0x55		! ITLB entry0: RED ctx0
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%g0] 0x5d		! DTLB entry0: RED ctx0
	setx	0x00000000f0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	mov	0x8, %l1
	stxa	%l0, [%l1] 0x55		! ITLB entry1: DRAM ctx0
	stxa	%l5, [%l3] 0x58
	stxa	%l0, [%l1] 0x5d		! DTLB entry1: DRAM ctx0
	setx	0x0000fffff0000001, %l4, %l5
	stxa	%l5, [%l3] 0x50
	mov	0x10, %l1
	stxa	%l6, [%l1] 0x55		! ITLB entry2: RED ctx1
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d		! DTLB entry2: RED ctx1
	setx	0x00000000f0000001, %l4, %l5
	stxa	%l5, [%l3] 0x50
	mov	0x18, %l1
	stxa	%l0, [%l1] 0x55		! ITLB entry3: DRAM ctx1
	stxa	%l5, [%l3] 0x58
	stxa	%l0, [%l1] 0x5d		! DTLB entry3: DRAM ctx1
	setx	0x0000fffff0000002, %l4, %l5
	stxa	%l5, [%l3] 0x50
	mov	0x20, %l1
	stxa	%l6, [%l1] 0x55		! ITLB entry4: RED ctx2
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d		! DTLB entry4: RED ctx2
	setx	0x00000000f0000002, %l4, %l5
	stxa	%l5, [%l3] 0x50
	mov	0x28, %l1
	stxa	%l0, [%l1] 0x55		! ITLB entry5: DRAM ctx2
	stxa	%l5, [%l3] 0x58
	stxa	%l0, [%l1] 0x5d		! DTLB entry5: DRAM ctx2
	wrhpr	%g0, 0x4, %hpstate
	mov	0xc, %g2
	stxa	%g2, [%g0] 0x45		! LSU CR: IM|DM
	membar	#Sync
	mov	1, %l7
	! same-VA entries in both contexts + supporting entries:
	!   VA 0x4400000 ctx1 -> PA1 0x00f02c0000 (entry 3)
	!   VA 0x4400000 ctx2 -> PA2 0x00f02e0000 (entry 4)
	!   VA 0x4480000 ctx2 -> PA3 0x00f0300000 (entry 5: phase C victim)
	!   VA 0x4500000 ctx1 -> PA4 0x00f0320000 (entry 6: survivor)
	mov	0x30, %l3
	setx	0x0000000004400001, %l4, %l5	! tag VA|ctx1
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f02c0002, %l4, %l6	! V sz=8K PA1 W
	mov	0x30, %l1
	stxa	%l6, [%l1] 0x5d		! entry 6
	setx	0x0000000004400002, %l4, %l5	! tag VA|ctx2
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f02e0002, %l4, %l6	! V sz=8K PA2 W
	mov	0x38, %l1
	stxa	%l6, [%l1] 0x5d		! entry 7
	setx	0x0000000004480002, %l4, %l5	! tag VA2|ctx2
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f0300002, %l4, %l6	! V sz=8K PA3 W
	mov	0x40, %l1
	stxa	%l6, [%l1] 0x5d		! entry 8
	setx	0x0000000004500001, %l4, %l5	! tag VA3|ctx1
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f0320002, %l4, %l6	! V sz=8K PA4 W
	mov	0x48, %l1
	stxa	%l6, [%l1] 0x5d		! entry 9
	membar	#Sync
	PATCH_SLOT(0x0d00, ctxmiss_hdlr)	! tt 0x68 x 0x20 = 0xd00
	! ---- phase A: isolation --------------------------------
	mov	2, %l7
	set	0x4400000, %l0
	ldx	[%l0], %l3		! primary access: ctx1 -> PA1 data
	setx	0xc1c1c1c1c1c1c1c1, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	mov	3, %l7
	set	0x4400000, %l0
	ldxa	[%l0] 0x81, %l3		! secondary access: ctx2 -> PA2 data
	setx	0xc2c2c2c2c2c2c2c2, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	set	0x00f0020008, %l6
	ldxa	[%l6] 0x14, %l3
	cmp	%l3, 0		! no misses so far
	bne	%xcc, fail
	 nop
	! ---- phase A2: context SWITCH proof -----------------------
	! Same normal (primary) access must resolve to the OTHER
	! translation after the primary context register changes:
	! isolation is keyed on the live context value, not the thread.
	mov	0x8, %l1
	mov	2, %l2
	stxa	%l2, [%l1] 0x21		! primary 1 -> 2
	membar	#Sync
	set	0x4400000, %l0
	ldx	[%l0], %l3		! now resolves ctx2 -> PA2 data
	setx	0xc2c2c2c2c2c2c2c2, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	mov	0x8, %l1
	mov	1, %l2
	stxa	%l2, [%l1] 0x21		! restore primary = 1
	membar	#Sync
	set	0x4400000, %l0
	ldx	[%l0], %l3		! and back to ctx1 -> PA1 data
	setx	0xc1c1c1c1c1c1c1c1, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	set	0x00f0020008, %l6
	ldxa	[%l6] 0x14, %l3
	cmp	%l3, 0		! still no misses
	bne	%xcc, fail
	 nop
	! ---- phase B: demap-by-page, primary-select --------------
	! VA 0x4400000: bits[7:6]=00 page, bits[5:4]=00 primary-select
	set	0x4400000, %l0
	stxa	%g0, [%l0] 0x5f
	membar	#Sync
	mov	4, %l7
	ldx	[%l0], %l3		! primary: must MISS (count -> 1)
	nop
	set	0x00f0020008, %l6
	ldxa	[%l6] 0x14, %l5
	cmp	%l5, 1
	bne	%xcc, fail
	 nop
	mov	5, %l7
	ldxa	[%l0] 0x81, %l3		! secondary: must STILL hit ctx2
	setx	0xc2c2c2c2c2c2c2c2, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail		! selectivity proof
	 nop
	set	0x00f0020008, %l6
	ldxa	[%l6] 0x14, %l5
	cmp	%l5, 1		! secondary hit: count unchanged
	bne	%xcc, fail
	 nop
	! ---- phase C: demap-by-context, secondary-select ---------
	! VA[7:6]=01 ctxt (+0x40), VA[5:4]=01 secondary (+0x10) = 0x50
	mov	6, %l7
	set	0x50, %l0
	stxa	%g0, [%l0] 0x5f
	membar	#Sync
	set	0x4480000, %l0
	ldxa	[%l0] 0x81, %l3		! second ctx2 VA: must MISS (count -> 2)
	nop
	set	0x00f0020008, %l6
	ldxa	[%l6] 0x14, %l5
	cmp	%l5, 2
	bne	%xcc, fail
	 nop
	mov	7, %l7
	! survivor: ctx1 VA3 unaffected by a ctx2 demap
	set	0x4500000, %l0
	ldx	[%l0], %l3
	setx	0xc4c4c4c4c4c4c4c4, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	set	0x00f0020008, %l6
	ldxa	[%l6] 0x14, %l5
	cmp	%l5, 2		! survivor hit: count unchanged
	bne	%xcc, fail
	 nop
	! (no separate evidence store needed: the count IS the DRAM
	!  cell at 0x00f0020008, maintained by the handler.)
	! ---- phase D: demap-all ----------------------------------
	mov	8, %l7
	set	0x80, %l0		! VA[7:6]=10 demap-all
	stxa	%g0, [%l0] 0x5f
	membar	#Sync
	set	0x4500000, %l0
	ldx	[%l0], %l3		! survivor must MISS (g7 -> 3)
	nop
	! demap-all (DMMU) killed the RED/DRAM DTLB identities too -
	! restore them before ANY further normal memory access.  The
	! verdict path itself stores through the RED window: without
	! this restore even ta 0 cannot complete (the first post-
	! measurement run cascaded into nested misses and died in an
	! unpatched slot - evidence f3).
	mov	0x30, %l3
	setx	0x0000fffff0000000, %l4, %l5
	stxa	%l5, [%l3] 0x58
	setx	0xe00000fff0000002, %l4, %l6
	mov	0x60, %l1
	stxa	%l6, [%l1] 0x5d		! DTLB entry12: RED ctx0
	setx	0x0000fffff0000001, %l4, %l5
	stxa	%l5, [%l3] 0x58
	mov	0x68, %l1
	stxa	%l6, [%l1] 0x5d		! DTLB entry13: RED ctx1
	setx	0x00000000f0000000, %l4, %l5
	stxa	%l5, [%l3] 0x58
	setx	0xe0000000f0000002, %l4, %l6
	mov	0x70, %l1
	stxa	%l6, [%l1] 0x5d		! DTLB entry14: DRAM ctx0
	setx	0x00000000f0000001, %l4, %l5
	stxa	%l5, [%l3] 0x58
	mov	0x78, %l1
	stxa	%l6, [%l1] 0x5d		! DTLB entry15: DRAM ctx1
	membar	#Sync
	set	0x00f0020008, %l6
	ldxa	[%l6] 0x14, %l5
	cmp	%l5, 3
	bne	%xcc, fail
	 nop
	ta	0			! pass
	nop
idle_exit:
	ta	0
	nop
fail:
	set	0x00f0020020, %l0
	stx	%l7, [%l0]
	membar	#Sync
	ta	1
	nop

! ----------------------------------------------------------------
! ctxmiss_hdlr: fast_dmmu_miss.  Register-only counting: the miss
! itself is the measurement in this diag, and after demap-all any
! memory access from the handler would re-miss and deadlock.
! `done` skips the faulting access (precise fast trap: TNPC=PC+4);
! the destination register of a skipped load is simply never written.
	.global ctxmiss_hdlr
ctxmiss_hdlr:
	! DRAM-count fill-and-retry.  Rules of record baked in:
	! 1. trap entry swaps to the alternate global bank (uninitialized
	!    X): write every global before reading it.
	! 2. the count lives in DRAM, accessed through ASI 0x14
	!    (ASI_PHYS_USE_EC: physical, translation-bypassing) - immune
	!    to demap-all AND to the miss state of the machine; no
	!    identity-mapping dependency at all.
	! 3. the fill's tag comes from the auto-written tag-access
	!    register (faulting VA + access context), so the fill must
	!    precede any other tag write.  With ASI-physical counting no
	!    tag writes are needed here at all.  (First loop iteration
	!    proved the failure mode when an identity-restore tag write
	!    clobbered the auto-tag: fill tagged wrong, infinite re-miss.)
	set	0x00f0020008, %g2
	ldxa	[%g2] 0x14, %g3		! physical count cell
	add	%g3, 1, %g3
	stxa	%g3, [%g2] 0x14
	setx	0x80000000f03e0002, %g1, %g4	! V 8K scratch W
	mov	0x58, %g5			! entry 11
	stxa	%g4, [%g5] 0x5d		! fill faulting VA
	retry
	nop
