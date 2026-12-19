! =====================================================================
! mmu_pagesz (TODO 5.1, round 3b): 64K page-size encoding and the
! invalid-TTE (V=0) no-hit rule.
!
! RTL basis (recon + reading, cited):
!   - supported sizes in this RTL: 8K (size bits 62:61 = 00), 64K (01),
!     4M (11).  512K (010 with size2) is ILLEGAL - in the illegal-size
!     trap list lsu_excpctl.v:884-892.  256M is broken-by-omission
!     (page_256m commented out tlu_mmu_ctl.v:2323-2324).  Neither is
!     tested here as a VALID size.
!   - the size participates in the CAM compare through the per-field
!     valid masks: VA[27:22]/[21:16]/[15:13] compare-valid bits come
!     from the tag's size encoding (bw_r_tlb.v:853-861).  Wrong size
!     matching => wrong compare granularity.
!   - cam_hit requires tlb_entry_vld[n] (bw_r_tlb.v:868): a TTE with
!     V=0 never hits - it is architecturally no translation at all.
!
! What this diag proves, exactly:
!   1.  a 64K TTE translates across its whole extent: stores at
!       offsets 0x0000, 0x2000 (beyond 8K - the discriminator), and
!       0xf000 all land in the right physical page (verified through
!       the identity mapping);
!   2.  the page boundary is exactly 64K: access at base+0x10000
!       misses (counted by the patched tt 0x68 handler, register-
!       resident count in %g7 as in mmu_ctx);
!   3.  a V=0 TTE never hits: access to its VA misses even though the
!       entry physically occupies a TLB slot (count increments);
!   4.  rewriting the same slot V=1 heals it: the access then hits
!       with correct data.
!
! step codes (%l7):
!   1  prologue done            4  beyond-64K miss counted
!   2  64K intra-page verifies  5  V=0 no-hit miss counted
!   3  (unused)                 6  V=1 heal verified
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
	! prologue: ctx 0, RED + DRAM identity 4M entries (context 0 covers
	! all access classes in this diag: primary is never changed from
	! its POR 0, and nucleus is POR 0 too)
	mov	0x8, %l1
	stxa	%g0, [%l1] 0x21		! primary context = 0
	mov	0x10, %l1
	stxa	%g0, [%l1] 0x21		! secondary context = 0
	mov	0x30, %l3
	setx	0x0000fffff0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe00000fff0000002, %l4, %l6
	stxa	%l6, [%g0] 0x55		! ITLB entry 0
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%g0] 0x5d		! DTLB entry 0
	setx	0x00000000f0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe0000000f0000002, %l4, %l6
	mov	0x8, %l1
	stxa	%l6, [%l1] 0x55		! ITLB entry 1
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d		! DTLB entry 1
	wrhpr	%g0, 0x4, %hpstate
	mov	0xc, %g2
	stxa	%g2, [%g0] 0x45		! LSU CR: IM|DM
	membar	#Sync
	mov	1, %l7
	! 64K remap: VA 0x4600000 (64K-aligned) -> PA 0x00f0340000.
	! TTE size bits 62:61 = 01 for 64K: bit61 set.
	! V(63)|sz01(bit61)|PA|W = 0xa0000000f0340002
	mov	0x30, %l3
	setx	0x0000000004600000, %l4, %l5	! 64K-aligned tag
	stxa	%l5, [%l3] 0x58
	setx	0xa0000000f0340002, %l4, %l6	! V sz=64K PA W
	mov	0x18, %l1
	stxa	%l6, [%l1] 0x5d		! DTLB entry 3
	membar	#Sync
	PATCH_SLOT(0x0d00, pszmiss_hdlr)
	! intra-page stores at offsets 0x0000 / 0x2000 / 0xf000
	set	0x4600000, %l0
	setx	0x5151000000000000, %l1, %l2
	stx	%l2, [%l0]		! offset 0x0000
	setx	0x5151000000002000, %l1, %l2
	set	0x4602000, %l4
	stx	%l2, [%l4]		! offset 0x2000 - beyond 8K: the
				! discriminator.  an 8K-mistranslation
				! would miss here.  (absolute set: ALL
				! immediates incl. add are simm13)
	setx	0x515100000000f000, %l1, %l2
	set	0x460f000, %l4
	stx	%l2, [%l4]		! offset 0xf000 - near top of 64K
	membar	#Sync
	mov	2, %l7
	! verify through the identity mapping at the right offsets
	set	0x00f0340000, %l1
	ldx	[%l1], %l3
	setx	0x5151000000000000, %l4, %l5
	cmp	%l3, %l5
	bne	%xcc, fail
	 nop
	set	0x00f0342000, %l4
	ldx	[%l4], %l3
	setx	0x5151000000002000, %l4, %l5
	cmp	%l3, %l5
	bne	%xcc, fail
	 nop
	set	0x00f034f000, %l4
	ldx	[%l4], %l3
	setx	0x515100000000f000, %l4, %l5
	cmp	%l3, %l5
	bne	%xcc, fail
	 nop
	set	0x00f0020008, %l0
	ldx	[%l0], %l3
	cmp	%l3, 0		! no misses inside the page
	bne	%xcc, fail
	 nop
	mov	4, %l7
	! page boundary proof: base+0x10000 is OUTSIDE the 64K page
	set	0x4600000, %l0
	set	0x4610000, %l4
	ldx	[%l4], %l3		! base+64K: must MISS (g7 -> 1)
	nop
	set	0x00f0020008, %l0
	ldx	[%l0], %l3
	cmp	%l3, 1		! exactly one miss: the 64K boundary
	bne	%xcc, fail
	 nop
	mov	5, %l7
	! invalid-TTE: VA 0x4680000, V=0.  Occupies entry 4, must never
	! hit.  TTE identical to a valid one except bit63 clear.
	mov	0x30, %l3
	setx	0x0000000004680000, %l4, %l5
	stxa	%l5, [%l3] 0x58
	setx	0x20000000f0360002, %l4, %l6	! V=0 sz=8K PA=0x00f0360000 W
	mov	0x20, %l1
	stxa	%l6, [%l1] 0x5d		! entry 4, INVALID
	membar	#Sync
	set	0x4680000, %l0
	ldx	[%l0], %l3		! must MISS despite the entry (g7 -> 2)
	nop
	set	0x00f0020008, %l0
	ldx	[%l0], %l3
	cmp	%l3, 2		! second miss: V=0 never hits
	bne	%xcc, fail
	 nop
	mov	6, %l7
	! heal: rewrite the same slot V=1, same PA
	mov	0x30, %l3
	setx	0x0000000004680000, %l4, %l5
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f0360002, %l4, %l6	! V=1 sz=8K PA W
	mov	0x20, %l1
	stxa	%l6, [%l1] 0x5d		! entry 4, now VALID
	membar	#Sync
	! golden write direct to PA then read through the remap
	set	0x00f0360000, %l1
	setx	0x5252525252525252, %l4, %l2
	stx	%l2, [%l1]
	membar	#Sync
	set	0x4680000, %l0
	ldx	[%l0], %l3		! must HIT now
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop
	set	0x00f0020008, %l0
	ldx	[%l0], %l3
	cmp	%l3, 2		! count unchanged: hit confirmed
	bne	%xcc, fail
	 nop
	! count evidence already lives at 0x00f0020008 (the
	! handler cell); the value 2 is verified above.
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
! pszmiss_hdlr: register-only counting, done-skip (same contract as
! mmu_ctx: the miss is the measurement).
	.global pszmiss_hdlr
pszmiss_hdlr:
	! DRAM-count fill-and-retry.  Trap entry swaps to the alternate
	! global bank (uninitialized X in the behavioral IRF): every
	! global used here is written before being read.  Count lives in
	! DRAM because retry swaps the bank back anyway - a register-
	! resident count is architecturally unobservable by the body.
	! The count store is safe even in this diag: the DRAM identity
	! mapping is never demapped here (unlike mmu_ctx).
	set	0x00f0020008, %g2
	ldx	[%g2], %g3
	add	%g3, 1, %g3
	stx	%g3, [%g2]
	setx	0x80000000f03e0002, %g1, %g4	! V sz=8K PA=scratch W
	mov	0x58, %g5			! entry 11
	stxa	%g4, [%g5] 0x5d
	retry
	nop
