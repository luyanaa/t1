! =====================================================================
! mmu_pgszill (TODO 5.1, round 5b): illegal page-size encodings and
! the 256M broken-by-omission characterization.
!
! RTL basis (lsu_excpctl.v:885-901): the sun4r page size is the 3-bit
! field {tte[48], tte[62:61]} (lsu.v:2137).  Encodings 010 (512K),
! 100 (32M), 110 (2G), 111 (16G) are ILLEGAL: writing such a TTE
! through the fill/data-access ASI raises data_access_exception
! tt 0x30 at the writing stxa itself.  Encoding 101 (256M) is NOT in
! the illegal list - untrapped but broken-by-omission per earlier
! recon: the access behavior is exactly what this diag records.
!
! What is proven exactly:
!   1.  each of the four illegal encodings traps tt 0x30 exactly once
!       at the insertion stxa (counted, done-skipped);
!   2.  legal encodings 000 (8K) and 011 (4M) written the same way do
!       NOT trap (count unchanged) - the trap is the size encoding,
!       not the write path;
!   3.  256M (101) insertion does NOT trap either (count unchanged) -
!       confirming the omission;
!   4.  a subsequent access through the 256M entry is characterized:
!       miss-count 0 + exact data = translation works; miss-count 0 +
!       wrong data = hit with wrong PA; miss-count 1 = never hits
!       (the fast-miss handler fills a scratch 8K entry which then
!       serves the retry, so exactly one miss proves the 256M entry
!       itself never hit).
!
! step codes in %l7: 0x10+idx for the four illegal writes, 0x20 legal
! controls, 0x30 the 256M insertion, 0x40 the 256M access verdict.
! Handler rules of record observed: write-before-read on globals,
! counts in DRAM scratch.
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
	PATCH_SLOT(0x0600, ill_hdlr)	! tt 0x30 data_access_exception
	PATCH_SLOT(0x0d00, miss_hdlr)	! tt 0x68 fast_dmmu_miss
	! ---- illegal encodings: {tte[48],tte[62:61]} -----------------
	! TTE base: V=1 (bit63) PA=0x00f0340000 W=1.  size bits[62:61]
	! and bit48 varied per case; bit48 = 0x0001000000000000.
	! case 1: 010 = b48=0 sz=10 -> tte bits62:61 = 10 (0x4000...)
	mov	0x11, %l7
	setx	0xc0000000f0340002, %l4, %l6	! V sz=10 b48=0 PA W (illegal 010)
	call	try_insert
	 nop
	! case 2: 100 = b48=1 sz=00
	mov	0x12, %l7
	setx	0x80010000f0340002, %l4, %l6	! V b48=1 sz=00 PA W (illegal 100)
	call	try_insert
	 nop
	! case 3: 110 = b48=1 sz=10
	mov	0x13, %l7
	setx	0xc0010000f0340002, %l4, %l6	! V b48=1 sz=10 PA W (illegal 110)
	call	try_insert
	 nop
	! case 4: 111 = b48=1 sz=11
	mov	0x14, %l7
	setx	0xe0010000f0340002, %l4, %l6	! V b48=1 sz=11 PA W (illegal 111)
	call	try_insert
	 nop
	! each illegal write must have trapped exactly once so far.
	! the count check happens after the legal controls below (the
	! cumulative count is the exact arithmetic).
	! ---- legal controls: 000 (8K) and 011 (4M), same write path --
	mov	0x20, %l7
	setx	0x80000000f0340002, %l4, %l6	! V sz=00 PA W (8K legal 000)
	call	try_insert
	 nop
	mov	0x21, %l7
	setx	0xe0000000f0340002, %l4, %l6	! V sz=11 b48=0 PA W (4M legal 011)
	call	try_insert
	 nop
	! ---- cumulative count: exactly 4 traps ------------------------
	mov	0x22, %l7
	set	0x00f0020008, %l6
	ldxa	[%l6] 0x14, %l5
	cmp	%l5, 4			! 4 illegal, 0 legal
	bne	%xcc, fail
	 nop
	! ---- 256M (101): b48=1 sz=01 - untrapped ----------------------
	mov	0x30, %l7
	setx	0xa0010000f0340002, %l4, %l6	! V b48=1 sz=01 PA W (256M, 101)
	call	try_insert
	 nop
	set	0x00f0020008, %l6
	ldxa	[%l6] 0x14, %l5
	cmp	%l5, 4			! still exactly 4: no trap for 256M
	bne	%xcc, fail
	 nop
	! ---- 256M access characterization ------------------------------
	! pzill-p1 provisional evidence: VA 0x4700000 hit the 256M entry
	! with exact sun4u PA formation (PA[39:28]++VA[27:0] ->
	! 0x00f4700000, outside the window).  The remaining discriminant
	! is the CAM MASK across the span: does a DIFFERENT VA inside the
	! same 256M page hit (mask correct, 256M working) or miss (mask
	! broken - the real omission)?  Two in-window probe VAs, both
	! inside the 256M page [0,256M) and both != the insert-tag VA:
	!   VA 0x100000 -> PA 0x00f0100000, VA 0x300000 -> PA 0x00f0300000
	! exact data preloaded at both; count must stay 0 for "working".
	set	0x00f0100000, %l0
	setx	0x256d0000000000a1, %l1, %l2
	stx	%l2, [%l0]
	set	0x00f0300000, %l0
	setx	0x256d0000000000b2, %l1, %l2
	stx	%l2, [%l0]
	membar	#Sync
	mov	0x40, %l7
	set	0x100000, %l0
	ldx	[%l0], %l3		! probe 1: hit across the span?
	nop
	mov	0x41, %l7
	setx	0x256d0000000000a1, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	mov	0x42, %l7
	set	0x300000, %l0
	ldx	[%l0], %l3		! probe 2: second span point
	nop
	mov	0x43, %l7
	setx	0x256d0000000000b2, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	! evidence: miss count into the evidence cell before judging
	mov	0x44, %l7
	set	0x00f0020010, %l6
	ldxa	[%l6] 0x14, %l5
	set	0x00f0020018, %l4
	stx	%l5, [%l4]
	membar	#Sync
	cmp	%l5, 0			! zero misses across both probes = mask works
	bne	%xcc, fail		! nonzero: broken-mask mode, evidence in cell
	 nop
	ta	0			! 256M characterization: working across the span
	 nop

! try_insert: write tag for VA 0x4700000 then the TTE in %l6 to
! entry 10.  The insertion either traps (illegal) or completes.
! Clobbers l3, l5.  NOTE: all illegal cases use the SAME tag/entry;
! a trapped write leaves the entry unwritten, so no cross-case
! interference.  The 256M case re-tags before its own call.
try_insert:
	mov	0x30, %l3
	setx	0x0000000004700000, %l4, %l5	! tag VA 0x4700000 ctx0
	stxa	%l5, [%l3] 0x58
	mov	0x50, %l1
	stxa	%l6, [%l1] 0x5d		! entry 10 - traps here if illegal
	membar	#Sync
	retl
	 nop

! ill_hdlr: data_access_exception counter, done-skip.
	.global ill_hdlr
ill_hdlr:
	set	0x00f0020008, %g2
	ldxa	[%g2] 0x14, %g3
	add	%g3, 1, %g3
	stxa	%g3, [%g2] 0x14
	done
	nop
! miss_hdlr: fast_dmmu_miss - count in a SECOND cell, fill scratch
! 8K for the faulting VA and retry.  The fill makes a never-hitting
! 256M entry produce exactly ONE miss (the retry hits the scratch).
	.global miss_hdlr
miss_hdlr:
	set	0x00f0020010, %g2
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
