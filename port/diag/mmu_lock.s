! =====================================================================
! mmu_lock (TODO 5.1, round 5c): locked-entry semantics.
!
! RTL basis (bw_r_tlb.v:1555-1575): demap-all matches only UNLOCKED
! entries (demap_all_but_locked_hit = ~L & demap_all); demap-by-page
! and demap-by-context do NOT check the lock bit at all
! (demap_hit = ~mismatch & demap_other & vld).  So the architected
! semantics in THIS implementation are:
!   1. an L=1 entry survives demap-all;
!   2. an L=1 entry does NOT survive a matching demap-by-page;
!   3. an L=0 control entry dies in both.
!
! What is proven exactly: three entries (locked victim, unlocked
! victim, locked page-target) with exact distinct data; miss counts
! in DRAM cells at every step.
!
! step codes in %l7: 0x10 setup verify, 0x20 post-demap-all locked
! survival, 0x30 unlocked-victim miss count, 0x40 locked page-demap
! death, 0x50 final counts.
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
	mov	0x8, %l1
	stxa	%g0, [%l1] 0x21		! primary context = 0
	mov	0x10, %l1
	stxa	%g0, [%l1] 0x21		! secondary context = 0
	mov	0x30, %l3
	setx	0x0000fffff0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe00000fff0000002, %l4, %l6
	stxa	%l6, [%g0] 0x55		! ITLB entry 0 RED
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%g0] 0x5d		! DTLB entry 0 RED
	setx	0x00000000f0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe0000000f0000002, %l4, %l6
	mov	0x8, %l1
	stxa	%l6, [%l1] 0x55		! ITLB entry 1 DRAM
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d		! DTLB entry 1 DRAM
	wrhpr	%g0, 0x4, %hpstate
	mov	0xc, %g2
	stxa	%g2, [%g0] 0x45		! LSU CR: IM|DM
	membar	#Sync
	PATCH_SLOT(0x0d00, lockmiss_hdlr)
	mov	0x10, %l7
	! preload goldens
	set	0x00f0110000, %l0
	setx	0x10cc00000000000a, %l1, %l2
	stx	%l2, [%l0]		! PA-A: locked victim golden
	set	0x00f0112000, %l0
	setx	0x10cc00000000000b, %l1, %l2
	stx	%l2, [%l0]		! PA-B: unlocked victim golden
	set	0x00f0114000, %l0
	setx	0x10cc00000000000c, %l1, %l2
	stx	%l2, [%l0]		! PA-C: locked page-target golden
	membar	#Sync
	! insert: entry8 VA-A 0x4600000 L=1, entry9 VA-B 0x4620000 L=0,
	! entry10 VA-C 0x4640000 L=1.  TTE L bit = bit 6 (sun4u map).
	mov	0x30, %l3
	setx	0x0000000004600000, %l4, %l5
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f0110042, %l4, %l6	! V 8K PA-A W L=1 (bit6)
	mov	0x40, %l1
	stxa	%l6, [%l1] 0x5d		! entry 8
	setx	0x0000000004620000, %l4, %l5
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f0112002, %l4, %l6	! V 8K PA-B W L=0
	mov	0x48, %l1
	stxa	%l6, [%l1] 0x5d		! entry 9
	setx	0x0000000004640000, %l4, %l5
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f0114042, %l4, %l6	! V 8K PA-C W L=1
	mov	0x50, %l1
	stxa	%l6, [%l1] 0x5d		! entry 10
	membar	#Sync
	! setup verify: all three hit with exact data, zero misses
	set	0x4600000, %l0
	ldx	[%l0], %l3
	setx	0x10cc00000000000a, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	set	0x4620000, %l0
	ldx	[%l0], %l3
	setx	0x10cc00000000000b, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	set	0x4640000, %l0
	ldx	[%l0], %l3
	setx	0x10cc00000000000c, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	set	0x00f0020008, %l6
	ldxa	[%l6] 0x14, %l5
	cmp	%l5, 0
	bne	%xcc, fail
	 nop
	! ---- phase 1: demap-all --------------------------------------
	mov	0x20, %l7
	set	0x80, %l0		! VA[7:6]=10 demap-all
	stxa	%g0, [%l0] 0x5f
	membar	#Sync
	! demap-all killed the DRAM/RED identities (unlocked): restore
	! them before any further normal access.  NOTE: the count cell
	! reads are ASI-physical, but the verdict path and the golden
	! accesses need translations.  Restore DRAM ctx0 only; RED is
	! not needed until exit and is restored there too (entry0/1).
	mov	0x30, %l3
	setx	0x00000000f0000000, %l4, %l5
	stxa	%l5, [%l3] 0x58
	setx	0xe0000000f0000002, %l4, %l6
	mov	0x70, %l1
	stxa	%l6, [%l1] 0x5d		! DTLB entry14: DRAM ctx0
	setx	0x0000fffff0000000, %l4, %l5
	stxa	%l5, [%l3] 0x58
	setx	0xe00000fff0000002, %l4, %l6
	mov	0x60, %l1
	stxa	%l6, [%l1] 0x5d		! DTLB entry12: RED ctx0
	membar	#Sync
	! locked victim must STILL hit with exact data, no miss
	mov	0x21, %l7
	set	0x4600000, %l0
	ldx	[%l0], %l3
	nop
	mov	0x22, %l7
	setx	0x10cc00000000000a, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	! locked page-target likewise (demap-all is not a page demap)
	set	0x4640000, %l0
	ldx	[%l0], %l3
	nop
	setx	0x10cc00000000000c, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
lock_c_done:
	! unlocked victim must MISS exactly once (count 0->1)
	mov	0x30, %l7
	set	0x4620000, %l0
	ldx	[%l0], %l3
	nop
	mov	0x31, %l7
	set	0x00f0020008, %l6
	ldxa	[%l6] 0x14, %l5
	cmp	%l5, 1			! exactly one miss: the unlocked victim
	bne	%xcc, fail
	 nop
	! ---- phase 2: demap-by-page of the locked page-target ---------
	! the fill-and-retry above refilled VA-B as UNLOCKED scratch; a
	! demap-by-page of VA-C must invalidate the LOCKED C entry too
	! (page demaps do not check L).  count must go 1->2.
	mov	0x40, %l7
	set	0x4640000, %l0
	stxa	%g0, [%l0] 0x5f		! demap page primary-select
	membar	#Sync
	ldx	[%l0], %l3		! locked entry must be DEAD: miss
	nop
	mov	0x50, %l7
	set	0x00f0020008, %l6
	ldxa	[%l6] 0x14, %l5
	cmp	%l5, 2			! exactly two collective misses
	bne	%xcc, fail
	 nop
	! final: the locked victim STILL hits (survived everything)
	mov	0x51, %l7
	set	0x4600000, %l0
	ldx	[%l0], %l3
	nop
	setx	0x10cc00000000000a, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	set	0x00f0020008, %l6
	ldxa	[%l6] 0x14, %l5
	cmp	%l5, 2			! count unchanged: still exactly 2
	bne	%xcc, fail
	 nop
	ta	0			! pass
	 nop

! lockmiss_hdlr: count + fill-and-retry, rules of record (write-
! before-read, DRAM count, fill first).
	.global lockmiss_hdlr
lockmiss_hdlr:
	set	0x00f0020008, %g2
	ldxa	[%g2] 0x14, %g3
	add	%g3, 1, %g3
	stxa	%g3, [%g2] 0x14
	setx	0x80000000f03e0002, %g1, %g4	! V 8K scratch W
	mov	0x78, %g5			! entry 15
	stxa	%g4, [%g5] 0x5d
	retry
	nop
! ----------------------------------------------------------------
fail:
	set	0x00f0020020, %l0
	stx	%l7, [%l0]
	membar	#Sync
	ta	1
	 nop
idle_exit:
	ta	0
	 nop
