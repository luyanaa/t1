! =====================================================================
! fp_cmp (TODO 5.4 round 9): FPU on the real CMP path.
!
! R4/R5 FP signoff ran on the stripped tb_diag.v harness.  This diag
! executes the FP battery inside cmp-diag, so every FPop traverses
! core -> PCX -> CCX -> shared FPU -> CPX -> FRF for real:
!
!   A. exact arithmetic: faddd/fsubd/fmuld/fdivd, integer-verified
!      through std + ldx (the cross FP<->integer memory path itself);
!   B. rounding modes: FSR.RD = RN/RP/RM/RZ on 1.0/3.0, whose binary
!      expansion is a non-terminating 0101.. tail - per-mode results
!      differ in exactly the last ulp, checked bit-exact;
!   C. specials: +Inf arithmetic sign preservation, +Inf + -Inf ->
!      NaN with ieee-754 invalid aexc flag (FSR bit 9), 3.0/0.0 ->
!      +Inf with division-by-zero flag (bit 6), NaN unordered fcmpd
!      (fcc0 == 3);
!   D. long-latency divide chain: 16 dependent halving fdivd ops
!      (7.0 / 2^16), bit-exact - pipeline depth and busy handling
!      under back-to-back dependent divides.
!
! Thread 0 only; all operands built in integer registers and parked
! in a DRAM scratch page (no .data dependency), results integer-
! verified.  step codes in %l7: 0x1x arith, 0x2x rounding, 0x3x
! specials, 0x4x divide chain.
! =====================================================================
#define THREAD_MASK 0xff
	.section .text
	.global main
main:
	ta	0x2e
	nop
	mov	%o1, %l6
	mov	0x8, %l1
	stxa	%g0, [%l1] 0x21
	mov	0x10, %l1
	stxa	%g0, [%l1] 0x21
	mov	0x30, %l3
	setx	0x0000fffff0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe00000fff0000032, %l4, %l0	! RED 4M W CP CV
	stxa	%l0, [%g0] 0x55
	stxa	%l5, [%l3] 0x58
	stxa	%l0, [%g0] 0x5d
	setx	0x00000000f0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe0000000f0000032, %l4, %l0	! DRAM 4M W CP CV
	stxa	%l0, [%l1] 0x55
	stxa	%l5, [%l3] 0x58
	stxa	%l0, [%l1] 0x5d
	wrhpr	%g0, 0x4, %hpstate
	mov	0xf, %g2
	stxa	%g2, [%g0] 0x45		! LSU CR: IC|DC|IM|DM
	membar	#Sync
	cmp	%l6, 0
	bne	%xcc, idle_exit
	 nop

	! ---- enable FP: FPRS.FEF=1 and PSTATE.PEF=1 -------------------
	wr	%g0, 4, %fprs
	rdpr	%pstate, %l1
	or	%l1, 0x10, %l1
	wrpr	%l1, 0, %pstate
	nop
	nop

	! scratch page layout at 0x00f02c0000:
	!   +0x00 operand slot A   +0x08 operand slot B
	!   +0x10 result store     +0x18 expected compare
	!   +0x20 fsr slot
#define SCRATCH 0x00f02c0000

! helper inline: park %l2 (constant) at slot A, %l3 at slot B
! then ldd into %f0/%f2.

! ================= A. exact arithmetic ================================
	! operands: A=3.0 B=2.0
	mov	0x11, %l7
	set	SCRATCH, %l0
	setx	0x4008000000000000, %l1, %l2	! 3.0
	stx	%l2, [%l0]
	setx	0x4000000000000000, %l1, %l2	! 2.0
	stx	%l2, [%l0+8]
	membar	#Sync
	ldd	[%l0], %f0
	ldd	[%l0+8], %f2

	! 3.0 + 2.0 = 5.0
	faddd	%f0, %f2, %f4
	std	%f4, [%l0+16]
	membar	#Sync
	ldx	[%l0+16], %l3
	nop
	setx	0x4014000000000000, %l1, %l2	! 5.0
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop

	! 5.5 - 2.25 = 3.25
	mov	0x12, %l7
	setx	0x4016000000000000, %l1, %l2	! 5.5
	stx	%l2, [%l0]
	setx	0x4002000000000000, %l1, %l2	! 2.25
	stx	%l2, [%l0+8]
	membar	#Sync
	ldd	[%l0], %f0
	ldd	[%l0+8], %f2
	fsubd	%f0, %f2, %f4
	std	%f4, [%l0+16]
	membar	#Sync
	ldx	[%l0+16], %l3
	nop
	setx	0x400a000000000000, %l1, %l2	! 3.25
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop

	! 1.5 * 4.0 = 6.0
	mov	0x13, %l7
	setx	0x3ff8000000000000, %l1, %l2	! 1.5
	stx	%l2, [%l0]
	setx	0x4010000000000000, %l1, %l2	! 4.0
	stx	%l2, [%l0+8]
	membar	#Sync
	ldd	[%l0], %f0
	ldd	[%l0+8], %f2
	fmuld	%f0, %f2, %f4
	std	%f4, [%l0+16]
	membar	#Sync
	ldx	[%l0+16], %l3
	nop
	setx	0x4018000000000000, %l1, %l2	! 6.0
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop

	! 7.0 / 2.0 = 3.5
	mov	0x14, %l7
	setx	0x401c000000000000, %l1, %l2	! 7.0
	stx	%l2, [%l0]
	setx	0x4000000000000000, %l1, %l2	! 2.0
	stx	%l2, [%l0+8]
	membar	#Sync
	ldd	[%l0], %f0
	ldd	[%l0+8], %f2
	fdivd	%f0, %f2, %f4
	std	%f4, [%l0+16]
	membar	#Sync
	ldx	[%l0+16], %l3
	nop
	setx	0x400c000000000000, %l1, %l2	! 3.5
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop

! ================= B. rounding modes: 1.0 / 3.0 =======================
	! v2/v3 evidence of record: the add pipe HONORS all rounding
	! modes exactly (RN up 3ff0000000000001, RZ trunc 3ff00000000
	! 00000 - green), and 1/3 as the divide operand was a broken
	! discriminator: its binary tail is 0101.. so the round bit is
	! 0 and RZ truncation COINCIDES with the RN result - the RZ
	! failure at step 0x22 was the test's arithmetic error, not an
	! RTL defect.  Exact analysis: RN/RZ/RM(1/3) = ...5555 and
	! RP(1/3) = ...5555 as well for a positive operand with
	! round-bit 0 (RP only rounds up if inexact - it IS inexact, so
	! RP(1/3) = ...5556; but RN=RZ=RM makes 1/3 useless).
	! The divide battery therefore uses 1.0/10.0: bits are
	! ..10011001 repeating, bit52=1 bit53(round)=1 sticky=1, so
	!   RN -> 0x3fb999999999999a  (round up)
	!   RZ -> 0x3fb9999999999999  (truncate)
	!   RM -> 0x3fb9999999999999  (toward -inf, positive operand)
	!   RP -> 0x3fb999999999999a  (toward +inf, round up)
	! operands A=1.0 B=10.0 stay fixed for all four modes.
	mov	0x21, %l7
	set	SCRATCH, %l0
	setx	0x3ff0000000000000, %l1, %l2	! 1.0
	stx	%l2, [%l0]
	setx	0x4008000000000000, %l1, %l2	! 3.0
	stx	%l2, [%l0+8]
	membar	#Sync
	ldd	[%l0], %f0
	ldd	[%l0+8], %f2

	! mode loop unrolled: RD in bits 31:30 (RN=0 RZ=1 RP=2 RM=3).
	! write FSR via stxfsr through the fsr slot.
	! add-mode discrimination first (v1 evidence: the RZ divide at
	! step 0x22 returned the RN value 3fd5555555555555 - either the
	! FSR.RD update never reached the FPU or divide rounding ignores
	! it.  faddd with 1.0 + (2^-53+2^-55) discriminates ALL modes:
	! exact sum is above the midway point, so RN/RP -> 1+2^-52 and
	! RZ/RM -> 1.0).
	mov	0x20, %l7
	setx	0x3ff0000000000000, %l1, %l2	! 1.0
	stx	%l2, [%l0]
	setx	0x3ca4000000000000, %l1, %l2	! 2^-53 + 2^-55
	stx	%l2, [%l0+8]
	membar	#Sync
	ldd	[%l0], %f0
	ldd	[%l0+8], %f2
	! RN add: expect 3ff0000000000001
	stx	%g0, [%l0+32]
	membar	#Sync
	ldx	[%l0+32], %fsr
	faddd	%f0, %f2, %f4
	std	%f4, [%l0+16]
	membar	#Sync
	ldx	[%l0+16], %l3
	nop
	setx	0x3ff0000000000001, %l1, %l2
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop
	! RZ add: expect 3ff0000000000000 (mode must APPLY here)
	mov	0x2f, %l7
	setx	0x0000000040000000, %l1, %l2
	stx	%l2, [%l0+32]
	membar	#Sync
	ldx	[%l0+32], %fsr
	faddd	%f0, %f2, %f4
	std	%f4, [%l0+16]
	membar	#Sync
	ldx	[%l0+16], %l3
	nop
	setx	0x3ff0000000000000, %l1, %l2
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop
	! reload the divide operands (%f0/%f2 were overwritten by the
	! add battery's slot reuse? no - registers unchanged; but the
	! memory slots were.  regs still hold add operands, so reload)
	mov	0x21, %l7
	setx	0x3ff0000000000000, %l1, %l2	! 1.0
	stx	%l2, [%l0]
	setx	0x4024000000000000, %l1, %l2	! 10.0
	stx	%l2, [%l0+8]
	membar	#Sync
	ldd	[%l0], %f0
	ldd	[%l0+8], %f2
	! --- RN (RD=0) ---
	stx	%g0, [%l0+32]
	membar	#Sync
	ldx	[%l0+32], %fsr
	fdivd	%f0, %f2, %f4
	std	%f4, [%l0+16]
	membar	#Sync
	ldx	[%l0+16], %l3
	nop
	setx	0x3fb999999999999a, %l1, %l2	! RN(1/10)
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop

	! --- RZ (RD=1): FSR = 1<<30 ---
	mov	0x22, %l7
	setx	0x0000000040000000, %l1, %l2
	stx	%l2, [%l0+32]
	membar	#Sync
	ldx	[%l0+32], %fsr
	fdivd	%f0, %f2, %f4
	std	%f4, [%l0+16]
	membar	#Sync
	ldx	[%l0+16], %l3
	nop
	setx	0x3fb9999999999999, %l1, %l2	! RZ(1/10)
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop

	! --- RP (RD=2): FSR = 2<<30 ---
	mov	0x23, %l7
	setx	0x0000000080000000, %l1, %l2
	stx	%l2, [%l0+32]
	membar	#Sync
	ldx	[%l0+32], %fsr
	fdivd	%f0, %f2, %f4
	std	%f4, [%l0+16]
	membar	#Sync
	ldx	[%l0+16], %l3
	nop
	setx	0x3fb999999999999a, %l1, %l2	! RP(1/10)
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop

	! --- RM (RD=3): FSR = 3<<30 ---
	mov	0x24, %l7
	setx	0x00000000c0000000, %l1, %l2
	stx	%l2, [%l0+32]
	membar	#Sync
	ldx	[%l0+32], %fsr
	fdivd	%f0, %f2, %f4
	std	%f4, [%l0+16]
	membar	#Sync
	ldx	[%l0+16], %l3
	nop
	setx	0x3fb9999999999999, %l1, %l2	! RM(1/10)
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop

	! restore RN and CLEAR all aexc flags for phase C isolation
	stx	%g0, [%l0+32]
	membar	#Sync
	ldx	[%l0+32], %fsr

! ================= C. specials ========================================
	! +Inf + +Inf = +Inf
	mov	0x31, %l7
	set	SCRATCH, %l0
	setx	0x7ff0000000000000, %l1, %l2	! +Inf
	stx	%l2, [%l0]
	stx	%l2, [%l0+8]
	membar	#Sync
	ldd	[%l0], %f0
	ldd	[%l0+8], %f2
	faddd	%f0, %f2, %f4
	std	%f4, [%l0+16]
	membar	#Sync
	ldx	[%l0+16], %l3
	nop
	setx	0x7ff0000000000000, %l1, %l2
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop

	! +Inf + -Inf = NaN, invalid flag must accumulate (aexc nv bit 9)
	mov	0x32, %l7
	setx	0xfff0000000000000, %l1, %l2	! -Inf
	stx	%l2, [%l0+8]
	membar	#Sync
	ldd	[%l0+8], %f2
	faddd	%f0, %f2, %f4
	std	%f4, [%l0+16]
	membar	#Sync
	ldx	[%l0+16], %l3
	nop
	! NaN check: exponent all-ones AND mantissa nonzero
	setx	0x7ff0000000000000, %l1, %l4
	and	%l3, %l4, %l5
	cmp	%l5, %l4
	bne	%xcc, fail			! exponent not all-ones
	 nop
	setx	0x000fffffffffffff, %l1, %l4
	and	%l3, %l4, %l5
	cmp	%l5, 0
	be	%xcc, fail			! mantissa zero = Inf, not NaN
	 nop
	! invalid aexc flag: read FSR, bit 9 must be set
	mov	0x33, %l7
	stx	%fsr, [%l0+32]
	membar	#Sync
	ldx	[%l0+32], %l3
	nop
	and	%l3, 0x200, %l5			! aexc nv = bit 9
	cmp	%l5, 0
	be	%xcc, fail
	 nop
	! clear flags for next check
	stx	%g0, [%l0+32]
	membar	#Sync
	ldx	[%l0+32], %fsr

	! 3.0 / 0.0 = +Inf, division-by-zero aexc flag (bit 6)
	mov	0x34, %l7
	setx	0x4008000000000000, %l1, %l2	! 3.0
	stx	%l2, [%l0]
	stx	%g0, [%l0+8]			! +0.0
	membar	#Sync
	ldd	[%l0], %f0
	ldd	[%l0+8], %f2
	fdivd	%f0, %f2, %f4
	std	%f4, [%l0+16]
	membar	#Sync
	ldx	[%l0+16], %l3
	nop
	setx	0x7ff0000000000000, %l1, %l2	! +Inf
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop
	mov	0x35, %l7
	stx	%fsr, [%l0+32]
	membar	#Sync
	ldx	[%l0+32], %l3
	nop
	and	%l3, 0x40, %l5			! aexc dz = bit 6
	cmp	%l5, 0
	be	%xcc, fail
	 nop

	! NaN unordered fcmpd: fcc0 must be 3 (FSR bits 11:10)
	mov	0x36, %l7
	! %f4 still holds NaN from the inf-inf; refabricate to be safe
	setx	0x7ff8000000000001, %l1, %l2	! qNaN
	stx	%l2, [%l0]
	stx	%l2, [%l0+8]
	membar	#Sync
	ldd	[%l0], %f0
	ldd	[%l0+8], %f2
	fcmpd	%fcc0, %f0, %f2
	stx	%fsr, [%l0+32]
	membar	#Sync
	ldx	[%l0+32], %l3
	nop
	srlx	%l3, 10, %l5
	and	%l5, 3, %l5
	cmp	%l5, 3				! fcc0 == unordered
	bne	%xcc, fail
	 nop

! ================= D. long-latency divide chain =======================
	! 16 dependent halving divides: 7.0 / 2.0 x16 = 7.0/65536
	mov	0x41, %l7
	set	SCRATCH, %l0
	setx	0x401c000000000000, %l1, %l2	! 7.0
	stx	%l2, [%l0]
	setx	0x4000000000000000, %l1, %l2	! 2.0
	stx	%l2, [%l0+8]
	membar	#Sync
	ldd	[%l0], %f0
	ldd	[%l0+8], %f2
	fdivd	%f0, %f2, %f0
	fdivd	%f0, %f2, %f0
	fdivd	%f0, %f2, %f0
	fdivd	%f0, %f2, %f0
	fdivd	%f0, %f2, %f0
	fdivd	%f0, %f2, %f0
	fdivd	%f0, %f2, %f0
	fdivd	%f0, %f2, %f0
	fdivd	%f0, %f2, %f0
	fdivd	%f0, %f2, %f0
	fdivd	%f0, %f2, %f0
	fdivd	%f0, %f2, %f0
	fdivd	%f0, %f2, %f0
	fdivd	%f0, %f2, %f0
	fdivd	%f0, %f2, %f0
	fdivd	%f0, %f2, %f0
	std	%f0, [%l0+16]
	membar	#Sync
	ldx	[%l0+16], %l3
	nop
	setx	0x3f1c000000000000, %l1, %l2	! 7.0/65536 exactly
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop

	ta	0
	 nop

fail:
	set	0x00f0021020, %l0
	stxa	%l7, [%l0] 0x14
	membar	#Sync
	ta	1
	 nop
idle_exit:
	ta	0
	 nop
