! =====================================================================
! mmu_smtmiss_q (TODO 5.1, round 5a): focused fill-under-contention
! experiment isolating the mmu_smt re-miss phenomenon.
! Variant q: 4 threads - victim plus THREE concurrent hammering
! siblings (all in ctx2 on the same translation) reproducing the
! mmu_smt contention density on one core.
!
! Setup: 2 threads of one core, same VA 0x4400000 in two contexts:
!   t0 victim: primary ctx1 -> PA1 (golden 0x900d...11)
!   t1 sibling: primary ctx2 -> PA2 (golden 0x900d...22)
! Victim sequence: verify hit -> demap-by-page own translation ->
! access (must miss, exactly once) -> fill-and-retry handler ->
! access again (must hit immediately) -> count check == 1.
! Sibling t1 hammers the shared TLB with own-translation lookups in a tight loop overlapping the victim's miss/fill/retry window.
!
! Discriminant: if the hammer variant re-misses (count > 1) while the
! park variant counts exactly 1, sibling CAM lookups during the fill/
! retry window interfere with a concurrent fill - then the artifact-
! vs-RTL question moves into bw_r_tlb write/cam overlap timing.  If
! both count 1, the mmu_smt re-misses come from a different mechanism
! (demap/fill race or the 4-thread scale) and the next experiment
! re-runs this exact diag at 4 threads.
!
! step codes: victim 0x10 pre-demap verify, 0x18 first post-miss
! return, 0x20 second post-miss access, 0x30 count check; sibling
! 0x40 data verify inside its loop.
! =====================================================================
#define THREAD_MASK 0xf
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
	! shared prologue: context zero + identity maps ctx0..2 + IM|DM.
	! (mmu_smt-proven sequence, reduced to three contexts.)
	mov	0x8, %l1
	stxa	%g0, [%l1] 0x21		! primary context = 0 (for now)
	mov	0x10, %l1
	stxa	%g0, [%l1] 0x21		! secondary context = 0
	mov	0x30, %l3
	setx	0x0000fffff0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe00000fff0000002, %l4, %l6
	stxa	%l6, [%g0] 0x55		! ITLB entry 0 RED ctx0
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%g0] 0x5d		! DTLB entry 0 RED ctx0
	setx	0x00000000f0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe0000000f0000002, %l4, %l6
	mov	0x8, %l1
	stxa	%l6, [%l1] 0x55		! ITLB entry 1 DRAM ctx0
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d		! DTLB entry 1 DRAM ctx0
	! identities for primaries 1..2 (all thread traffic incl. fetch
	! runs in the thread's own primary once set - mmu_smt lesson)
	setx	0xe00000fff0000002, %l4, %l6
	setx	0x0000fffff0000001, %l4, %l5
	stxa	%l5, [%l3] 0x50
	mov	0x10, %l1
	stxa	%l6, [%l1] 0x55		! ITLB entry2 RED ctx1
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d		! DTLB entry2 RED ctx1
	setx	0xe0000000f0000002, %l4, %l6
	setx	0x00000000f0000001, %l4, %l5
	stxa	%l5, [%l3] 0x50
	mov	0x18, %l1
	stxa	%l6, [%l1] 0x55		! ITLB entry3 DRAM ctx1
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d		! DTLB entry3 DRAM ctx1
	setx	0xe00000fff0000002, %l4, %l6
	setx	0x0000fffff0000002, %l4, %l5
	stxa	%l5, [%l3] 0x50
	mov	0x20, %l1
	stxa	%l6, [%l1] 0x55		! ITLB entry4 RED ctx2
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d		! DTLB entry4 RED ctx2
	setx	0xe0000000f0000002, %l4, %l6
	setx	0x00000000f0000002, %l4, %l5
	stxa	%l5, [%l3] 0x50
	mov	0x28, %l1
	stxa	%l6, [%l1] 0x55		! ITLB entry5 DRAM ctx2
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d		! DTLB entry5 DRAM ctx2
	wrhpr	%g0, 0x4, %hpstate
	mov	0xc, %g2
	stxa	%g2, [%g0] 0x45		! LSU CR: IM|DM per thread
	membar	#Sync
	th_fork(sm_label)
sm_label_0:
	ba	t0_body
	 nop
sm_label_1:
	ba	t1_body
	 nop
sm_label_2:
	ba	t1_body
	 nop
sm_label_3:
	ba	t1_body
	 nop
! ----------------------------------------------------------------
t0_body:
	mov	0x10, %l7
	! preload goldens through the identity window
	set	0x00f0102000, %l0
	setx	0x900d000000000011, %l1, %l2
	stx	%l2, [%l0]		! PA1 victim golden
	set	0x00f0104000, %l0
	setx	0x900d000000000022, %l1, %l2
	stx	%l2, [%l0]		! PA2 sibling golden
	set	0x00f03e0000, %l0
	setx	0x5caa7c5caa7c5c01, %l1, %l2
	stx	%l2, [%l0]		! scratch-fill golden: the fill remaps the
				! faulting VA HERE, so the retried access must
				! return THIS data, not the original golden
	membar	#Sync
	! insert VA 0x4400000 in ctx1 and ctx2 (entries 8/9)
	mov	0x30, %l3
	setx	0x0000000004400001, %l4, %l5	! tag VA|ctx1
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f0102002, %l4, %l6	! V 8K PA1 W
	mov	0x40, %l1
	stxa	%l6, [%l1] 0x5d		! entry 8
	setx	0x0000000004400002, %l4, %l5	! tag VA|ctx2
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f0104002, %l4, %l6	! V 8K PA2 W
	mov	0x48, %l1
	stxa	%l6, [%l1] 0x5d		! entry 9
	membar	#Sync
	PATCH_SLOT(0x0d00, smtmiss_hdlr)
	! signal setup complete
	set	0x00f0020028, %l0
	mov	1, %l2
	stx	%l2, [%l0]
	membar	#Sync
	! victim: primary = 1
	mov	0x8, %l1
	mov	1, %l2
	stxa	%l2, [%l1] 0x21
	membar	#Sync
	! wait until the sibling is inside its hammer/park window so the
	! miss+fill+retry overlaps it maximally
	set	0x00f0020030, %l0
t0_wait:
	ldx	[%l0], %l3
	cmp	%l3, 1
	bne	%xcc, t0_wait
	 nop
	! verify the hit BEFORE the demap
	set	0x4400000, %l0
	ldx	[%l0], %l3
	setx	0x900d000000000011, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	! demap-by-page, primary-select: match context = primary reg = 1
	stxa	%g0, [%l0] 0x5f		! VA bits[7:6]=00 [5:4]=00
	membar	#Sync
	! the miss access: fill-and-retry must land exactly once
	mov	0x18, %l7
	set	0x4400000, %l0
	ldx	[%l0], %l3
	nop
	mov	0x20, %l7
	! retried data must be the scratch-fill golden (the fill remaps
	! the VA; comparing the ORIGINAL golden here was the r1 diag bug)
	setx	0x5caa7c5caa7c5c01, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	! second access: must hit without any further miss
	set	0x4400000, %l0
	ldx	[%l0], %l3
	nop
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	mov	0x30, %l7
	set	0x00f0020008, %l6
	ldxa	[%l6] 0x14, %l5
	cmp	%l5, 1			! exactly one collective miss
	bne	%xcc, fail
	 nop
	ta	0
	 nop
t1_body:
	! wait for setup
	set	0x00f0020028, %l0
t1_wait:
	ldx	[%l0], %l3
	cmp	%l3, 1
	bne	%xcc, t1_wait
	 nop
	mov	0x8, %l1
	mov	2, %l2
	stxa	%l2, [%l1] 0x21		! primary = 2
	membar	#Sync
	! HAMMER variant: announce the window, then pound the shared TLB
	! with own-translation lookups while the victim misses/fills.
	set	0x00f0020030, %l0
	mov	1, %l2
	stx	%l2, [%l0]
	membar	#Sync
	mov	0x40, %l7
	set	0x8, %l5			! 8 iterations: covers the
				! victim window with margin
	set	0x4400000, %l0
	setx	0x900d000000000022, %l1, %l6
t1_hammer:
	ldx	[%l0], %l3
	cmp	%l3, %l6
	bne	%xcc, fail
	 nop
	subcc	%l5, 1, %l5
	bne	%xcc, t1_hammer
	 nop
	ta	0
	 nop
! ----------------------------------------------------------------
	.global smtmiss_hdlr
smtmiss_hdlr:
	! DRAM-count fill-and-retry (rules of record: write-before-read
	! on every global; count in memory; fill first, no other tag
	! writes in the handler at all).
	set	0x00f0020008, %g2
	ldxa	[%g2] 0x14, %g3		! physical count cell
	add	%g3, 1, %g3
	stxa	%g3, [%g2] 0x14
	setx	0x80000000f03e0002, %g1, %g4	! V 8K scratch W
	mov	0x78, %g5			! entry 15
	stxa	%g4, [%g5] 0x5d		! fill faulting VA (auto tag: access ctx)
	retry
	nop
! ----------------------------------------------------------------
fail:
	set	0x00f0020020, %l0
	stx	%l7, [%l0]			! step evidence
	membar	#Sync
	ta	1
	 nop
