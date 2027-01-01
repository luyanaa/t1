! =====================================================================
! VIS2 G2-c: FRF error injection -> precise correctable-error trap,
! rollback, no VIS result commit, retry commits (new file).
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
!      poisoned %f4 as rs1.  rs1 CE -> rollback_rs1_w3 -> precise
!      tt 0x63 trap, %f6 NOT written.  Handler captures tt, tpc and
!      %f6 (the destination FRF), clears CE enable, and returns with
!      `retry`.  The retried instruction completes from the corrected
!      FRF data and writes %f6.
!   6. Checks: exactly one trap, tt 0x63, tpc == address of vg2_bsh_trap,
!      captured %f6 == sentinel (not committed), final %f6 == result.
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

	! destination FRF captured at trap time == sentinel (not committed)
	set	0x00f0000618, %g5
	ldx	[%g5], %g6
	setx	0xdeadbeefcafef00d, %g5, %l1
	mov	33, %l6
	cmp	%g6, %l1
	bne	%xcc, vg2_fail
	 nop

	! tpc low 32 bits must equal the trapping BSHUFFLE address
	set	0x00f0000610, %g5
	ldx	[%g5], %g6
	setx	vg2_bsh_trap, %g5, %l3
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
! %f6, increment count, drop CE enable, retry the instruction.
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
