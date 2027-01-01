! =====================================================================
! VIS2 G2-b: FPU-enable / PEF legality matrix for VIS2 int-class
! instructions (EDGE / ARRAY / BMASK) and for rd/wr %gsr (new file).
!
! Fact F1/F2: the IFU puts visop_d (and rd/wr %gsr) into any_fpinst_d
! with NO v2_int exclusion, so when the thread's FPU is not enabled
! (PSTATE.PEF==0 or FPRS.FEF==0) these instructions take FP_DISABLED
! (tt 0x20) even though EDGE/ARRAY/BMASK write integer registers.
! Trap entry sets PEF=1 for the trapped thread (tlu_tdp.v:
! ntrap_pstate* has the "fp turned on" bit set); this diag reads PSTATE
! back after every trap and checks PEF==1.
!
! Matrix (each instruction executed under every state):
!   (a) PEF=1, FEF=1 : EXECUTES (no trap; result / GSR checked)
!   (b) PEF=0, FEF=1 : tt 0x20 expected, dest/GSR NOT written, PEF=1 after
!   (c) PEF=1, FEF=0 : tt 0x20 expected, dest/GSR NOT written, PEF=1 after
!   (d) PEF read back == 1 after every trap (part of (b)/(c) checks)
!
! Single thread (THREAD_MASK 1 -> run with CMP_THREADS=1).  The diag
! patches trap slot tt 0x20 (offset 0x400) at runtime with a handler
! that records tt + count, skips the trapping instruction (tpc += 4)
! and returns with `done`.  Single-thread failure verdict goes straight
! to thread_status_mem (upper word = fail step code).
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

#define ENABLE_FPU \
	wr	%g0, 4, %fprs			; \
	rdpr	%pstate, %g1			; \
	or	%g1, 0x10, %g1			; \
	wrpr	%g1, 0, %pstate

#define CLEAR_PEF \
	rdpr	%pstate, %g1			; \
	andn	%g1, 0x10, %g1			; \
	wrpr	%g1, 0, %pstate

#define SET_PEF \
	rdpr	%pstate, %g1			; \
	or	%g1, 0x10, %g1			; \
	wrpr	%g1, 0, %pstate

! after an expected trap: count==expected++, last tt==0x20, PEF==1
#define CHK_TRAP(c1, c2, c3) \
	membar	#Sync				; \
	set	0x00f0000700, %g5		; \
	ldx	[%g5], %g6			; \
	add	%l7, 1, %l7			; \
	mov	c1, %l6			; \
	cmp	%g6, %l7			; \
	bne	%xcc, vg2_fail			; \
	 nop					; \
	set	0x00f0000710, %g5		; \
	ldx	[%g5], %g6			; \
	mov	c2, %l6			; \
	cmp	%g6, 0x20			; \
	bne	%xcc, vg2_fail			; \
	 nop					; \
	set	0x00f0000720, %g5		; \
	ldx	[%g5], %g6			; \
	and	%g6, 0x10, %g6			; \
	mov	c3, %l6			; \
	cmp	%g6, 0x10			; \
	bne	%xcc, vg2_fail			; \
	 nop

	.section .text
	.global main
main:
	ENABLE_FPU
	PATCH_SLOT(0x0400, vg2_fpdis_hdlr)
	set	0x00f0000700, %g5
	stx	%g0, [%g5]
	stx	%g0, [%g5 + 8]
	stx	%g0, [%g5 + 16]
	stx	%g0, [%g5 + 24]
	stx	%g0, [%g5 + 32]
	membar	#Sync
	mov	0, %l7

	! =============================================================
	! (a) PEF=1, FEF=1: all five execute, no trap
	! =============================================================
	! EDGE8 same 8B block: result 0x1c, CCR low byte 0x99
	set	0x1003, %g1
	set	0x1005, %g2
	edge8	%g1, %g2, %g3
	rd	%ccr, %g4
	and	%g4, 0xff, %g4
	mov	10, %l6
	cmp	%g3, 0x1c
	bne	%xcc, vg2_fail
	 nop
	mov	11, %l6
	cmp	%g4, 0x99
	bne	%xcc, vg2_fail
	 nop

	! ARRAY8 rs2=5 clamp
	setx	0x0123456789abcdef, %g5, %g1
	mov	5, %g2
	array8	%g1, %g2, %g3
	setx	0x0000000002aa39cd, %g5, %l1
	mov	12, %l6
	cmp	%g3, %l1
	bne	%xcc, vg2_fail
	 nop

	! BMASK sum + GSR.MASK = rd[31:0]
	setx	0x1122334455667788, %g5, %g1
	setx	0x0f0f0f0f0f0f0f0f, %g5, %g2
	bmask	%g1, %g2, %g3
	setx	0x2031425364758697, %g5, %l1
	mov	13, %l6
	cmp	%g3, %l1
	bne	%xcc, vg2_fail
	 nop
	rd	%gsr, %g4
	srlx	%g4, 32, %g4
	setx	0x0000000064758697, %g5, %l1
	mov	14, %l6
	cmp	%g4, %l1
	bne	%xcc, vg2_fail
	 nop

	! wr %gsr then rd %gsr: GSR.MASK = rs1[63:32]
	setx	0x1234567800000000, %g5, %g1
	wr	%g1, 0, %gsr
	rd	%gsr, %g4
	srlx	%g4, 32, %g4
	setx	0x0000000012345678, %g5, %l1
	mov	15, %l6
	cmp	%g4, %l1
	bne	%xcc, vg2_fail
	 nop

	! no trap may have fired in (a); PEF stays 1
	membar	#Sync
	set	0x00f0000700, %g5
	ldx	[%g5], %g6
	mov	16, %l6
	cmp	%g6, 0
	bne	%xcc, vg2_fail
	 nop
	rdpr	%pstate, %g6
	and	%g6, 0x10, %g6
	mov	17, %l6
	cmp	%g6, 0x10
	bne	%xcc, vg2_fail
	 nop

	! =============================================================
	! (b) PEF=0, FEF=1: each traps tt 0x20, dest/GSR untouched,
	!     PEF restored to 1 by trap entry
	! =============================================================
	! --- EDGE8 ---
	set	0x1003, %g1
	set	0x1005, %g2
	setx	0x1111111111111111, %g5, %g3
	CLEAR_PEF
	edge8	%g1, %g2, %g3
	CHK_TRAP(20, 21, 22)
	setx	0x1111111111111111, %g5, %l1
	mov	23, %l6
	cmp	%g3, %l1
	bne	%xcc, vg2_fail
	 nop

	! --- ARRAY8 ---
	setx	0x0123456789abcdef, %g5, %g1
	mov	5, %g2
	setx	0x2222222222222222, %g5, %g3
	CLEAR_PEF
	array8	%g1, %g2, %g3
	CHK_TRAP(24, 25, 26)
	setx	0x2222222222222222, %g5, %l1
	mov	27, %l6
	cmp	%g3, %l1
	bne	%xcc, vg2_fail
	 nop

	! --- BMASK ---
	setx	0x1122334455667788, %g5, %g1
	setx	0x0f0f0f0f0f0f0f0f, %g5, %g2
	setx	0x3333333333333333, %g5, %g3
	CLEAR_PEF
	bmask	%g1, %g2, %g3
	CHK_TRAP(28, 29, 30)
	setx	0x3333333333333333, %g5, %l1
	mov	31, %l6
	cmp	%g3, %l1
	bne	%xcc, vg2_fail
	 nop
	! GSR.MASK must still be the last value written in (a): 0x12345678
	! (main PEF was restored to 0 by done; re-enable for the FP read)
	SET_PEF
	rd	%gsr, %g4
	srlx	%g4, 32, %g4
	setx	0x0000000012345678, %g5, %l1
	mov	32, %l6
	cmp	%g4, %l1
	bne	%xcc, vg2_fail
	 nop

	! --- rd %gsr ---
	setx	0x4444444444444444, %g5, %g4
	CLEAR_PEF
	rd	%gsr, %g4
	CHK_TRAP(33, 34, 35)
	setx	0x4444444444444444, %g5, %l1
	mov	36, %l6
	cmp	%g4, %l1
	bne	%xcc, vg2_fail
	 nop

	! --- wr %gsr ---
	setx	0x5555555500000000, %g5, %g1
	CLEAR_PEF
	wr	%g1, 0, %gsr
	CHK_TRAP(37, 38, 39)
	! after the trap PEF restored to 0 (pre-trap), FEF=1; re-enable
	! PEF for the FP read and check GSR still holds the old value
	SET_PEF
	rd	%gsr, %g4
	srlx	%g4, 32, %g4
	setx	0x0000000012345678, %g5, %l1
	mov	40, %l6
	cmp	%g4, %l1
	bne	%xcc, vg2_fail
	 nop

	! =============================================================
	! (c) PEF=1, FEF=0: each traps tt 0x20, dest/GSR untouched,
	!     PEF==1 after
	! =============================================================
	! --- EDGE8 ---
	set	0x1003, %g1
	set	0x1005, %g2
	setx	0x6666666666666666, %g5, %g3
	SET_PEF
	wr	%g0, 0, %fprs
	edge8	%g1, %g2, %g3
	CHK_TRAP(50, 51, 52)
	setx	0x6666666666666666, %g5, %l1
	mov	53, %l6
	cmp	%g3, %l1
	bne	%xcc, vg2_fail
	 nop

	! --- ARRAY8 ---
	setx	0x0123456789abcdef, %g5, %g1
	mov	5, %g2
	setx	0x7777777777777777, %g5, %g3
	SET_PEF
	wr	%g0, 0, %fprs
	array8	%g1, %g2, %g3
	CHK_TRAP(54, 55, 56)
	setx	0x7777777777777777, %g5, %l1
	mov	57, %l6
	cmp	%g3, %l1
	bne	%xcc, vg2_fail
	 nop

	! --- BMASK ---
	setx	0x1122334455667788, %g5, %g1
	setx	0x0f0f0f0f0f0f0f0f, %g5, %g2
	setx	0x8888888888888888, %g5, %g3
	SET_PEF
	wr	%g0, 0, %fprs
	bmask	%g1, %g2, %g3
	CHK_TRAP(58, 59, 60)
	setx	0x8888888888888888, %g5, %l1
	mov	61, %l6
	cmp	%g3, %l1
	bne	%xcc, vg2_fail
	 nop
	! main PEF restored=1 (pre-trap PEF=1), FEF restored=0; set FEF
	wr	%g0, 4, %fprs
	rd	%gsr, %g4
	srlx	%g4, 32, %g4
	setx	0x0000000012345678, %g5, %l1
	mov	62, %l6
	cmp	%g4, %l1
	bne	%xcc, vg2_fail
	 nop

	! --- rd %gsr ---
	setx	0x9999999999999999, %g5, %g4
	SET_PEF
	wr	%g0, 0, %fprs
	rd	%gsr, %g4
	CHK_TRAP(63, 64, 65)
	setx	0x9999999999999999, %g5, %l1
	mov	66, %l6
	cmp	%g4, %l1
	bne	%xcc, vg2_fail
	 nop

	! --- wr %gsr ---
	setx	0xaaaaaaa000000000, %g5, %g1
	SET_PEF
	wr	%g0, 0, %fprs
	wr	%g1, 0, %gsr
	CHK_TRAP(67, 68, 69)
	! now PEF=1, FEF is still 0; restore FEF and check GSR unchanged
	wr	%g0, 4, %fprs
	rd	%gsr, %g4
	srlx	%g4, 32, %g4
	setx	0x0000000012345678, %g5, %l1
	mov	70, %l6
	cmp	%g4, %l1
	bne	%xcc, vg2_fail
	 nop

	! total traps must be exactly 10 (5 in (b) + 5 in (c))
	membar	#Sync
	set	0x00f0000700, %g5
	ldx	[%g5], %g6
	mov	71, %l6
	cmp	%g6, 10
	bne	%xcc, vg2_fail
	 nop

	ta	0x00
	 nop

! ---- fail: write {fail_code, one-hot tid 1} to thread_status_mem ----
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
! tt 0x20 FP_DISABLED handler: record tt + count, skip the trapping
! instruction (tpc += 4), return.  Uses alternate globals %g1/%g2 only.
! =====================================================================
vg2_fpdis_hdlr:
	rdpr	%tt, %g1
	and	%g1, 0x1ff, %g1
	set	0x00f0000710, %g2
	stx	%g1, [%g2]
	rdpr	%tpc, %g1
	set	0x00f0000718, %g2
	stx	%g1, [%g2]
	rdpr	%pstate, %g1
	set	0x00f0000720, %g2
	stx	%g1, [%g2]
	set	0x00f0000700, %g2
	ldx	[%g2], %g1
	add	%g1, 1, %g1
	stx	%g1, [%g2]
	membar	#Sync
	rdpr	%tpc, %g1
	add	%g1, 4, %g1
	wrpr	%g1, 0, %tpc
	done
	 nop
