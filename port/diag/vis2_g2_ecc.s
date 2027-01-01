! =====================================================================
! VIS2 G2-c: FRF error injection -> correctable-error trap for a VIS fp
! op, DISRUPTING delivery after instruction completion (spec-conformant).
!
! Round-62 review correction (UltraSPARC T1 Supplement D2.1 ch.12 p.118):
! the manual distinguishes FP store from other FP operations for FRF
! correctable ECC errors - an FP store may trap BEFORE the instruction
! completes, while OTHER FP operations raise the CE trap AFTER the
! instruction completes.  The after-completion CE trap is a DISRUPTING
! trap, not a precise exception: tpc points past the victim instruction
! (tpc == victim+4 here) and the destination FRF is already committed
! when the handler runs.  The round-60 version of this diag encoded the
! wrong expectation (precise tpc == victim PC + uncommitted FRF) and was
! therefore red-by-design; the measured RTL behavior was correct all
! along.  G2-c is reclassified from "RTL defect" to the (now fixed) test
! expectation defect.  UE, FP-store and persistent-ECC variants remain
! open follow-up lanes.
!
! Uses the software-reachable ASI 0x43 error-injection path (F5):
!   stxa {ctl[1:0], vec[5:0], ... , ecc_mask[7:0]}, [%g0] 0x43
!   data 0xC1010001 = ctl=2'b11 (enable + single-shot clear),
!                     vec=6'b000001 (bit0 = FRF),
!                     ecc_mask=8'h01 (one flipped bit in the FRF ECC)
! The FFU consumes the injection at an FRF WRITE
! (inject_err_next = ifu_ffu_inj_frferr & rf_wen_next).
!
! Sequence (thread 0 only, THREAD_MASK 1 -> CMP_THREADS=1):
!   1. BMASK sets GSR.MASK=0x76543210 (VIS2 int op; FP enabled).
!   2. ldd sentinel into %f6 (before arming: this is an FRF write that
!      must not consume the one-shot injection).
!   3. stxa core CE enable (ASI 0x4B bit0) then arm ASI 0x43.
!   4. BSHUFFLE #1 (%f0,%f2 -> %f4): its FRF write gets the bad ECC.
!   5. label vg2_bsh_trap: BSHUFFLE #2 (%f4,%f2 -> %f6) reads the
!      poisoned %f4 as rs1.  rs1 CE -> the FFU error path corrects the
!      operand, the instruction COMPLETES and commits %f6, and the CE
!      trap is then delivered as a disrupting tt 0x63 with
!      tpc == vg2_bsh_trap + 4.  Handler captures tt, tpc and %f6,
!      clears CE enable, and returns with `retry` (the retried
!      instruction re-executes benignly from corrected data).
!   6. Checks: exactly one trap, tt 0x63,
!      tpc == vg2_bsh_trap + 4 (disrupting, after completion - a wild
!      or precise-at-victim PC is still a defect),
!      captured %f6 == BSHUFFLE result (committed BEFORE the trap -
!      a non-committed/sentinel value would contradict the documented
!      after-completion semantics),
!      final %f6 == result.
! =====================================================================
#ifndef THREAD_MASK
#define THREAD_MASK 1
#endif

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

	.section .text
	.global main
main:
	wr	%g0, 4, %fprs
	rdpr	%pstate, %g1
	or	%g1, 0x10, %g1
	wrpr	%g1, 0, %pstate

	PATCH_SLOT(0x0c60, vg2_ce_hdlr)

	! zero scratch
	set	0x00f0000600, %g5
	stx	%g0, [%g5]
	stx	%g0, [%g5 + 8]
	stx	%g0, [%g5 + 16]
	stx	%g0, [%g5 + 24]
	stx	%g0, [%g5 + 32]
	membar	#Sync

	! GSR.MASK = 0x76543210 (VIS2 BMASK)
	setx	0x0000000076543210, %g5, %l0
	bmask	%g0, %l0, %g3

	! FRF sources f0,f2 (bshuf_data) and sentinel f6
	set	bshuf_data, %g5
	ldd	[%g5], %f0
	ldd	[%g5 + 8], %f2
	set	sent_data, %g5
	ldd	[%g5], %f6
	nop
	nop
	nop
	nop

	! enable core CE traps (ASI 0x4B bit0 = ceen)
	mov	1, %l2
	stxa	%l2, [%g0] 0x4b
	membar	#Sync

	! arm single-shot FRF CE injection (ASI 0x43)
	setx	0xC1010001, %g5, %l1
	stxa	%l1, [%g0] 0x43
	membar	#Sync

	! BSHUFFLE #1: writes %f4 with corrupted ECC
	bshuffle %f0, %f2, %f4
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop

	! BSHUFFLE #2: reads poisoned %f4 as rs1 -> CE -> rollback/trap
vg2_bsh_trap:
	bshuffle %f4, %f2, %f6

	! after the handler's retry the instruction completed
	membar	#Sync
	set	0x00f0000620, %g5
	std	%f6, [%g5]
	membar	#Sync

	! ---- checks ----
	set	0x00f0000600, %g5
	ldx	[%g5], %g6
	mov	30, %l6
	cmp	%g6, 1
	bne	%xcc, vg2_fail
	 nop

	set	0x00f0000608, %g5
	ldx	[%g5], %g6
	mov	31, %l6
	cmp	%g6, 0x63
	bne	%xcc, vg2_fail
	 nop

	! destination FRF captured at trap time == BSHUFFLE result: the
	! after-completion disrupting trap of Supplement ch.12 p.118 means
	! the victim instruction already committed %f6 when the handler
	! runs.  A sentinel (uncommitted) value here would contradict the
	! documented semantics and must FAIL.
	set	0x00f0000618, %g5
	ldx	[%g5], %g6
	setx	0x0011223344556677, %g5, %l1
	mov	33, %l6
	cmp	%g6, %l1
	bne	%xcc, vg2_fail
	 nop

	! tpc low 32 bits must equal the trapping BSHUFFLE address + 4
	! (disrupting delivery AFTER completion).  Both a precise
	! victim-PC and any wild PC are defects.
	set	0x00f0000610, %g5
	ldx	[%g5], %g6
	setx	vg2_bsh_trap, %g5, %l3
	add	%l3, 4, %l3
	sllx	%l3, 32, %l3
	srlx	%l3, 32, %l3
	sllx	%g6, 32, %g6
	srlx	%g6, 32, %g6
	mov	32, %l6
	cmp	%g6, %l3
	bne	%xcc, vg2_fail
	 nop

	! final destination FRF after retry == BSHUFFLE result (R0)
	set	0x00f0000620, %g5
	ldx	[%g5], %g6
	setx	0x0011223344556677, %g5, %l1
	mov	34, %l6
	cmp	%g6, %l1
	bne	%xcc, vg2_fail
	 nop

	ta	0x00
	 nop

vg2_fail:
	mov	1, %g3
	sllx	%l6, 32, %g4
	or	%g3, %g4, %g4
	setx	thread_status_mem, %g5, %g2
	mov	-1, %g5
	sllx	%g5, 48, %g5
	or	%g2, %g5, %g2
	stx	%g4, [%g2]
	membar	#Sync
	rd	%asr26, %g1
	wr	%g1, 1, %asr26
vg2_halt:
	ba	vg2_halt
	 nop

! =====================================================================
! tt 0x63 correcting-error handler: record tt/tpc, capture destination
! %f6, increment count, drop CE enable, return with `retry`.  For the
! disrupting delivery tpc == victim+4, so retry re-executes the victim's
! fall-through instruction - here a membar, which is idempotent and
! therefore benign in this fixed layout (the BSHUFFLE itself already
! committed before the trap; no re-execution of it is needed or wanted).
! Uses alternate globals %g1/%g2 only.
! =====================================================================
vg2_ce_hdlr:
	rdpr	%tt, %g1
	and	%g1, 0x1ff, %g1
	set	0x00f0000608, %g2
	stx	%g1, [%g2]
	rdpr	%tpc, %g1
	set	0x00f0000610, %g2
	stx	%g1, [%g2]
	set	0x00f0000618, %g2
	std	%f6, [%g2]
	set	0x00f0000600, %g2
	ldx	[%g2], %g1
	add	%g1, 1, %g1
	stx	%g1, [%g2]
	stxa	%g0, [%g0] 0x4b
	membar	#Sync
	retry
	 nop

	.section .drambuf,"aw",@progbits
	.align	8
bshuf_data:
	.word	0x00112233, 0x44556677
	.word	0x8899aabb, 0xccddeeff

	.align	8
sent_data:
	.word	0xdeadbeef, 0xcafef00d
