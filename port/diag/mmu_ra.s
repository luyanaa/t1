! =====================================================================
! mmu_ra (TODO 5.1, round 6): sun4v real-address (RA) translation
! semantics in this hyper-lite T1 implementation.
!
! RTL basis (explorer recon + ra-p2/p3 evidence, exact citations in
! head.md):
!   - TLB entries carry an R bit in the TAG (bit 55), matched by XOR
!     against the request's real bit (bw_r_tlb.v:855): R=1 entries
!     can ONLY hit real requests, R=0 entries ONLY virtual ones.
!   - R on insertion is chosen by ADDRESS BIT 9 of the TTE-data write
!     ASI instruction (tlu_mmu_ctl.v:1680), NOT by any data bit.
!   - real-mode misses vector to tt 0x3f, NOT 0x68
!     (lsu_excpctl.v:1004 dmiss_type = cam_real ? 9'h03f : 9'h068).
!   - mode matrix: ENB=1 HPRIV=1 -> normal accesses BYPASS the TLB
!     (RA=PA passthrough); physical-ASI 0x14 at ENB=1 is REAL-
!     TRANSLATED regardless of HPRIV; ENB=1 HPRIV=0 DM=1 -> virtual.
!   - OVERLAPPING TRANSLATIONS ARE FORBIDDEN in this behavioral TLB:
!     a multi-hit X-poisons every hitting entry (bw_r_tlb.v:1446-
!     1455) - the ra-p2/p3 failure mechanism.  This diag therefore
!     uses a ZERO-OVERLAP translation map:
!       * RED window: one 4M identity (disjoint from everything).
!       * control page 0x00f0020000: one 8K VIRTUAL identity
!         (entry 1) + one 8K REAL identity (entry 13, R=1) - these
!         never hit simultaneously because of the R-class XOR.
!       * victim VA 0x4600000: 8K virtual (entry 10) + 8K real
!         (entry 11); NOTHING else covers it in either class.
!       * backing cells are preloaded through PHYSICAL-ASI stores,
!         which bypass translation at ENB=0 - order-independent and
!         translation-free.
!       * the bypass probe uses a SEPARATE in-window direct VA
!         0x00f0130000 that never needs a translation: bypass
!         ignores the TLB entirely, so overlap is impossible.
!
! What is proven exactly (victim VA 0x4600000 for translated
! probes; in-window direct VA 0x00f0130000 for the bypass probe;
! three distinct backing cells, one per access mode):
!   phase A (ENB=0 hyper-lite): virtual hit -> PA-V data aa.
!   phase B (ENB=1 HPRIV=1): normal access BYPASSES -> direct
!     RA=PA data cc - neither TLB entry participates.
!   phase C (ENB=1 HPRIV=1): physical-ASI access is REAL-TRANSLATED
!     -> hits the R=1 entry -> PA-R data bb.
!   phase D: unmapped RA 0x5000000 through the physical ASI takes
!     exactly one real-mode miss (tt 0x3f) - no silent bypass.
!   phase E: after dropping HPRIV (one-way), virtual hits PA-V
!     again and the collective miss count is exactly 1.
!
! step codes in %l7: 0x1x phase A, 0x2x B, 0x3x C, 0x4x D, 0x5x E.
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
	stxa	%l6, [%g0] 0x55		! ITLB entry 0 RED 4M
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%g0] 0x5d		! DTLB entry 0 RED 4M
	! control-page identity: VIRTUAL 8K (entry 1) covering the
	! count/verdict cells - no other entry covers this page.
	mov	0x30, %l3
	setx	0x00000000f0020000, %l4, %l5
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f0020002, %l4, %l6	! V 8K PA=VA W
	mov	0x8, %l1
	stxa	%l6, [%l1] 0x5d		! entry 1: control virt ident
	! control-page REAL identity (entry 13, R=1): physical-ASI
	! accesses at ENB=1 (incl. the handler's count cell) are real-
	! translated and must hit exactly one entry.
	setx	0x00000000f0020000, %l4, %l5
	stxa	%l5, [%l3] 0x58
	mov	0x268, %l1		! entry 13 (0x68) | bit9 (0x200)
	stxa	%l6, [%l1] 0x5d		! entry 13: control real ident
	! instruction-side DRAM identity is NOT inserted: text fetches
	! stay in the RED window throughout.
	wrhpr	%g0, 0x4, %hpstate	! HPRIV=1 ENB=0 (hyper-lite)
	mov	0xc, %g2
	stxa	%g2, [%g0] 0x45		! LSU CR: IM|DM
	membar	#Sync
	PATCH_SLOT(0x0d00, ramiss_hdlr)	! tt 0x68 virtual fast miss
	PATCH_SLOT(0x07e0, ramiss_hdlr)	! tt 0x3f real fast miss
	! preload backing cells through PHYSICAL-ASI stores (bypass at
	! ENB=0, translation-free): PA-V aa, PA-R bb, direct cc
	set	0x00f0116000, %l0
	setx	0x1ea10000000000aa, %l1, %l2
	stxa	%l2, [%l0] 0x14		! PA-V virtual golden
	set	0x00f0118000, %l0
	setx	0x1ea10000000000bb, %l1, %l2
	stxa	%l2, [%l0] 0x14		! PA-R real golden
	set	0x00f0130000, %l0
	setx	0x1ea10000000000cc, %l1, %l2
	stxa	%l2, [%l0] 0x14		! direct/bypass golden
	set	0x00f0020008, %l0
	stxa	%g0, [%l0] 0x14		! zero miss count
	membar	#Sync
	! victim entries for test VA 0x4600000: virtual R=0 entry 10
	! -> PA-V, real R=1 entry 11 -> PA-R (R via write-addr bit 9).
	! Nothing else covers the victim page in either class.
	mov	0x30, %l3
	setx	0x0000000004600000, %l4, %l5
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f0116002, %l4, %l6	! V 8K PA-V W
	mov	0x50, %l1
	stxa	%l6, [%l1] 0x5d		! entry 10: R=0 virtual
	setx	0x0000000004600000, %l4, %l5
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f0118002, %l4, %l6	! V 8K PA-R W
	mov	0x258, %l1		! entry 11 (0x58) | bit9 (0x200)
	stxa	%l6, [%l1] 0x5d		! entry 11: R=1 real
	membar	#Sync
	! ---- phase A: ENB=0 hyper-lite: virtual hit -> aa -----------
	mov	0x11, %l7
	set	0x4600000, %l0
	ldx	[%l0], %l3
	nop
	mov	0x12, %l7
	setx	0x1ea10000000000aa, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	mov	0x13, %l7
	set	0x00f0020008, %l0
	ldxa	[%l0] 0x14, %l5		! physical count read (bypass)
	cmp	%l5, 0
	bne	%xcc, fail
	 nop
	! ---- phase B: ENB=1 HPRIV=1: normal access BYPASSES -> cc ---
	mov	0x21, %l7
	wrhpr	%g0, 0x804, %hpstate	! ENB=1 HPRIV=1
	membar	#Sync
	set	0x00f0130000, %l0
	ldx	[%l0], %l3
	nop
	mov	0x22, %l7
	setx	0x1ea10000000000cc, %l1, %l4	! direct RA=PA golden
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	! ---- phase C: physical-ASI at ENB=1: REAL hit -> bb ---------
	mov	0x31, %l7
	set	0x4600000, %l0
	ldxa	[%l0] 0x14, %l3
	nop
	mov	0x32, %l7
	setx	0x1ea10000000000bb, %l1, %l4	! real golden
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	! ---- phase D: unmapped RA misses exactly once (tt 0x3f) -----
	mov	0x41, %l7
	set	0x5000000, %l0
	ldxa	[%l0] 0x14, %l3		! no real entry covers this RA
	nop
	mov	0x42, %l7
	! ---- phase E: drop HPRIV (one-way): virtual again -----------
	mov	0x50, %l7
	wrhpr	%g0, 0x800, %hpstate	! ENB=1 HPRIV=0
	membar	#Sync
	mov	0x51, %l7
	set	0x4600000, %l0
	ldx	[%l0], %l3
	nop
	mov	0x52, %l7
	setx	0x1ea10000000000aa, %l1, %l4	! virtual golden again
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	mov	0x53, %l7
	set	0x00f0020008, %l0
	ldxa	[%l0] 0x14, %l5		! real-translated at ENB=1:
					! hits the real identity entry
	cmp	%l5, 1		! exactly one miss: the unmapped RA
	bne	%xcc, fail
	 nop
	ta	0			! pass
	 nop

! ramiss_hdlr: count in DRAM + fill-and-retry BOTH classes (virtual
! entry 14 + real entry 15) so the fill is faithful for whichever
! access type missed.  Runs at HPRIV=1 (every miss this diag takes
! is at HPRIV=1, so traps vector to the hyperpriv handler with the
! TLB writes legal).  The physical count access real-translates at
! ENB=1 and hits the control-page real identity.
	.global ramiss_hdlr
ramiss_hdlr:
	set	0x00f0020008, %g2
	ldxa	[%g2] 0x14, %g3
	add	%g3, 1, %g3
	stxa	%g3, [%g2] 0x14
	setx	0x80000000f03e0002, %g1, %g4	! V 8K scratch W
	mov	0x70, %g5			! entry 14: R=0 virtual fill
	stxa	%g4, [%g5] 0x5d
	mov	0x278, %g5			! entry 15 | bit9: R=1 real fill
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
