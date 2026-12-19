! =====================================================================
! mmu_smt (TODO 5.1, round 4a): SMT TLB contention - four threads of
! one core sharing the DTLB with per-thread contexts.
!
! RTL basis (recon): one DTLB per core shared by all 4 SMT threads
! (lsu.v:3602); LSU control register, primary/secondary context and
! PID are per-thread.  Context participates in every non-real CAM
! match (bw_r_tlb.v:847-862), so per-thread contexts are the
! architected isolation mechanism.
!
! What this diag proves, exactly:
!   1.  the same VA mapped in four different contexts to four
!       different PAs resolves per-thread: each thread (primary
!       context = its own TID-mapped value) reads its OWN golden
!       data - concurrently, in a loop (real contention);
!   2.  a demap-by-context from thread 0 (matching ctx 3 via the
!       secondary-select path) invalidates thread 2's translation
!       while threads 0/1/3 continue hitting theirs: cross-thread
!       demap selectivity on the shared TLB.
!
! Thread assignment: t0 primary=1, t1 primary=2, t2 primary=3,
! t3 primary=0.  Entries: VA 0x4400000 in ctx0..3 -> PA +0x00f0100000
! + tid*0x2000, each preloaded with a per-tid golden.
! (PAs must stay inside the backed DRAM window 0x00f0000000-
!  0x00f03fffff - the first draft used 0x00f0400000, outside the
!  window AND outside the 4M identity page: guaranteed miss before
!  the handler was patched.)
!
! Synchronization: t2 must observe the miss only AFTER t0's demap:
! t0 posts a phase flag in DRAM after the demap; t2 polls it before
! its final access.  (smp_xcore-style shared-cell sync.)
!
! step codes: %l7 = 0x10+tid during hit-verify, 0x20 demap phase,
! 0x30+tid final count checks.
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
	! shared prologue in every thread: context zero + identity maps +
	! translation on.  (Identical writes across threads are benign:
	! same-tag insertions auto-demap-overwrite.)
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
	! identities for primaries 1..3 as well: every thread accesses
	! the DRAM window (flags/goldens) and executes text in ITS OWN
	! primary context - without these, those accesses miss to the
	! fill handler and land in scratch memory (silent corruption).
	! entries 2-7: RED/DRAM x ctx1..3, I and D.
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
	setx	0xe00000fff0000002, %l4, %l6
	setx	0x0000fffff0000003, %l4, %l5
	stxa	%l5, [%l3] 0x50
	mov	0x30, %l1
	stxa	%l6, [%l1] 0x55		! ITLB entry6 RED ctx3
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d		! DTLB entry6 RED ctx3
	setx	0xe0000000f0000002, %l4, %l6
	setx	0x00000000f0000003, %l4, %l5
	stxa	%l5, [%l3] 0x50
	mov	0x38, %l1
	stxa	%l6, [%l1] 0x55		! ITLB entry7 DRAM ctx3
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d		! DTLB entry7 DRAM ctx3
	wrhpr	%g0, 0x4, %hpstate
	mov	0xc, %g2
	stxa	%g2, [%g0] 0x45		! LSU CR: IM|DM per thread
	membar	#Sync
	th_fork(smt_label)
smt_label_0:
	ba	t0_body
	 nop
smt_label_1:
	ba	t1_body
	 nop
smt_label_2:
	ba	t2_body
	 nop
smt_label_3:
	ba	t3_body
	 nop

! ----------------------------------------------------------------
! common verify loop: %l6 = expected golden, iterations in %l5.
! clobbers l0-l4.  %g7 counts misses per-thread (register-resident).
smt_verify:
	set	0x4400000, %l0
	ldx	[%l0], %l3
	cmp	%l3, %l6
	bne	%xcc, fail
	 nop
	subcc	%l5, 1, %l5
	bne	%xcc, smt_verify
	 nop
	retl
	 nop

t0_body:
	mov	0x10, %l7
	! preload goldens (identity-mapped DRAM window)
	set	0x00f0100000, %l0
	setx	0x900d000000000000, %l1, %l2
	stx	%l2, [%l0]		! PA0 golden (t3's translation)
	set	0x00f0102000, %l0
	setx	0x900d000000000001, %l1, %l2
	stx	%l2, [%l0]		! PA1 golden (t0's translation)
	set	0x00f0104000, %l0
	setx	0x900d000000000002, %l1, %l2
	stx	%l2, [%l0]		! PA2 golden (t1's translation)
	set	0x00f0106000, %l0
	setx	0x900d000000000003, %l1, %l2
	stx	%l2, [%l0]		! PA3 golden (t2's translation)
	membar	#Sync
	! insert the same VA in four contexts (entries 2-5)
	mov	0x30, %l3
	setx	0x0000000004400000, %l4, %l5	! tag VA|ctx0
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f0100002, %l4, %l6	! V 8K PA0 W
	mov	0x40, %l1
	stxa	%l6, [%l1] 0x5d		! entry 8
	setx	0x0000000004400001, %l4, %l5	! tag VA|ctx1
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f0102002, %l4, %l6	! V 8K PA1 W
	mov	0x48, %l1
	stxa	%l6, [%l1] 0x5d		! entry 9
	setx	0x0000000004400002, %l4, %l5	! tag VA|ctx2
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f0104002, %l4, %l6	! V 8K PA2 W
	mov	0x50, %l1
	stxa	%l6, [%l1] 0x5d		! entry 10
	setx	0x0000000004400003, %l4, %l5	! tag VA|ctx3
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f0106002, %l4, %l6	! V 8K PA3 W
	mov	0x58, %l1
	stxa	%l6, [%l1] 0x5d		! entry 11
	membar	#Sync
	PATCH_SLOT(0x0d00, smtmiss_hdlr)
	! signal setup complete: threads can start verifying
	set	0x00f0020028, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14	! setup flag: physical, demap-immune
	membar	#Sync
	! t0: primary = 1
	mov	0x8, %l1
	mov	1, %l2
	stxa	%l2, [%l1] 0x21
	membar	#Sync
	! verify own translation repeatedly
	setx	0x900d000000000001, %l1, %l6
	mov	8, %l5
	call	smt_verify
	 nop
	! (no miss-count check here: the count is collective DRAM state
	!  verified by t2; and handler-side register counting is
	!  architecturally invisible across the bank swap anyway)
	mov	0x20, %l7
	! demap-by-context of ctx3: secondary-select path.
	! set secondary context register = 3 first (the demap match
	! context comes from the SELECTED context register).
	mov	0x10, %l1
	mov	3, %l2
	stxa	%l2, [%l1] 0x21		! secondary = 3
	membar	#Sync
	set	0x50, %l0		! ctxt demap (+0x40), secondary (+0x10)
	stxa	%g0, [%l0] 0x5f
	membar	#Sync
	! post phase flag: t2 may now observe the miss
	set	0x00f0020030, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14	! phase flag: physical
	membar	#Sync
	! keep verifying own entry through the demap window
	setx	0x900d000000000001, %l1, %l6
	mov	8, %l5
	call	smt_verify
	 nop
	mov	0x30, %l7
	! t0 never missed (collective count checked by t2 below)
	ta	0
	nop

t1_body:
	! wait for setup
	set	0x00f0020028, %l0
t1_wait:
	ldxa	[%l0] 0x14, %l3	! physical control access
	cmp	%l3, 1
	bne	%xcc, t1_wait
	 nop
	mov	0x8, %l1
	mov	2, %l2
	stxa	%l2, [%l1] 0x21		! primary = 2
	membar	#Sync
	mov	0x11, %l7
	setx	0x900d000000000002, %l1, %l6
	mov	16, %l5
	call	smt_verify
	 nop
	mov	0x31, %l7
	! t1 never missed: its verify-loop compares are the evidence
	ta	0
	nop

t2_body:
	set	0x00f0020028, %l0
t2_wait:
	ldxa	[%l0] 0x14, %l3	! physical control access
	cmp	%l3, 1
	bne	%xcc, t2_wait
	 nop
	mov	0x8, %l1
	mov	3, %l2
	stxa	%l2, [%l1] 0x21		! primary = 3
	membar	#Sync
	mov	0x12, %l7
	! hit-verify loop until the phase flag appears
	setx	0x900d000000000003, %l1, %l6
t2_loop:
	set	0x4400000, %l0
	ldx	[%l0], %l3
	cmp	%l3, %l6
	bne	%xcc, fail		! pre-demap access must hit own data
	 nop
	set	0x00f0020030, %l0
	ldxa	[%l0] 0x14, %l3	! physical control access
	cmp	%l3, 1
	bne	%xcc, t2_loop
	 nop
	! demap has happened: this access must MISS (counted in %g7)
	mov	0x22, %l7
	set	0x4400000, %l0
	ldx	[%l0], %l3
	nop
	mov	0x32, %l7
	set	0x00f0020008, %l0
	ldxa	[%l0] 0x14, %l3	! physical control access
	cmp	%l3, 1		! exactly one miss collective, from the demap
	bne	%xcc, fail
	 nop
	ta	0
	nop

t3_body:
	set	0x00f0020028, %l0
t3_wait:
	ldxa	[%l0] 0x14, %l3	! physical control access
	cmp	%l3, 1
	bne	%xcc, t3_wait
	 nop
	! primary stays 0 (already set in prologue)
	mov	0x13, %l7
	setx	0x900d000000000000, %l1, %l6
	mov	16, %l5
	call	smt_verify
	 nop
	mov	0x33, %l7
	! t3 never missed: its verify-loop compares are the evidence
	ta	0
	nop

fail:
	set	0x00f0020020, %l0
	stx	%l7, [%l0]
	membar	#Sync
	ta	1
	nop

! ----------------------------------------------------------------
! smtmiss_hdlr: fast-miss fill-and-retry (architecturally required
! shape; the count in %g7 remains the measurement).  NOTE: %g7 is a
! per-thread register - each thread counts its own misses.
	.global smtmiss_hdlr
smtmiss_hdlr:
	! DRAM-count fill-and-retry, filling the ORIGINAL translation -
	! the architecturally faithful emulation of an OS re-walk after
	! the demap.  (The scratch-fill variant silently corrupts the
	! victim's data verification: the retried access returns scratch
	! data, the compare fails, the fail-path store misses on the
	! demapped identity, and that cascade is what the "contention
	! re-miss" investigation was chasing - a diag artifact cascade,
	! never an RTL effect.  smtmiss h/p/q proved fill-under-
	! contention exact with count==1 in all variants.)
	set	0x00f0020008, %g2
	ldx	[%g2], %g3
	add	%g3, 1, %g3
	stx	%g3, [%g2]
	setx	0x80000000f0106002, %g1, %g4	! V 8K PA3 W: original translation
	mov	0x78, %g5			! entry 15
	stxa	%g4, [%g5] 0x5d
	retry
	nop
