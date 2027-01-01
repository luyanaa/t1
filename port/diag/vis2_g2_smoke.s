! =====================================================================
! VIS 2.0 subset G2 full-chip smoke diag (new file; VIS2_SUBSET=1).
!
! Derived from vis2_subset.s (kept untouched) with changes needed for
! the full-chip cmp_top_env:
!   1. the DIAG data (.data) is placed in .drambuf (PA 0x00f0_xxxxxx,
!      the 4 MB RAM window of dram_l2mem_ch) instead of the default
!      .data section at PA 0xfff0_xxxxxx (boot window).  A plain
!      `set symbol` truncates the VA to 32 bits, so the core addresses
!      PA 0x00f0_xxxxxx; the image loader only puts .data into the
!      boot window, so vis2_subset.s reads zeros there and fails in
!      the full chip with DIAG FAIL/fail_code=f (all 4 threads).
!      .drambuf is the cmp-env convention (mt_litmus.s:410) and puts
!      the operands/scratch through the real L2/DRAM path.
!   2. a `membar #Sync` is kept between the BSHUFFLE result store and
!      its 32-bit readback loads.
! Same coverage:
!   * each thread sets its own GSR.MASK via BMASK, verifies rd and
!     GSR.MASK, then executes BSHUFFLE using its own FP operands and
!     verifies the result (thread-id / per-thread GSR state);
!   * thread 0 additionally covers EDGE8/EDGE8L/EDGE8N result and
!     ICC/XCC update/preservation, ARRAY8/16/32, BMASK sum+GSR.MASK,
!     and an annulled delay-slot BMASK (flush/kill, no rd/GSR update).
!
! Only meaningful when the core is built with -DT1_VIS2_SUBSET.
! =====================================================================

#ifndef THREAD_MASK
#define THREAD_MASK 0xf
#endif

	.section .text
	.global main
main:
	wr	%g0, 4, %fprs		! FPRS.FEF
	rdpr	%pstate, %g1
	or	%g1, 0x10, %g1		! PSTATE.PEF
	wrpr	%g1, 0, %pstate

	th_fork(vis2_t)

vis2_t_0:
	setx	0x0000000076543210, %g4, %l0
	setx	0x0011223344556677, %g4, %l1
	ba	vis2_common
	 nop
vis2_t_1:
	setx	0x00000000fedcba98, %g4, %l0
	setx	0x8899aabbccddeeff, %g4, %l1
	ba	vis2_common
	 nop
vis2_t_2:
	setx	0x0000000001234567, %g4, %l0
	setx	0x7766554433221100, %g4, %l1
	ba	vis2_common
	 nop
vis2_t_3:
	setx	0x0000000089abcdef, %g4, %l0
	setx	0xffeeddccbbaa9988, %g4, %l1
	ba	vis2_common
	 nop

vis2_common:
	! Save this thread's tid (low 2 bits of global asr26 id).
	rd	%asr26, %l2
	srl	%l2, 8, %l2
	and	%l2, 3, %l2

	! BMASK: rd = mask, GSR.MASK = mask (thread-local).
	bmask	%g0, %l0, %g3
	cmp	%g3, %l0
	bne	%xcc, vis2_fail
	 nop
	rd	%gsr, %g4
	srlx	%g4, 32, %g4
	cmp	%g4, %l0
	bne	%xcc, vis2_fail
	 nop

	! BSHUFFLE: FP register operands + thread-local GSR.MASK.
	set	bshuf_data, %g5
	ldd	[%g5], %f0
	ldd	[%g5 + 8], %f2
	bshuffle %f0, %f2, %f4
	set	vis2_scratch, %g6
	sllx	%l2, 4, %g7
	add	%g6, %g7, %g6
	std	%f4, [%g6]
	membar	#Sync
	ld	[%g6], %g7
	membar	#Sync
	sllx	%g7, 32, %g7
	ld	[%g6 + 4], %g5
	or	%g7, %g5, %g7
	cmp	%g7, %l1
	bne	%xcc, vis2_fail
	 nop

	! Nonzero threads have completed the per-thread GSR/BSHUFFLE
	! check; thread 0 runs the remaining integer-path vectors.
	cmp	%l2, 0
	bne	vis2_done
	 nop

	! EDGE8 same 8B block: result 0x1c, XCC=ICC=0x9 -> CCR=0x99.
	! Read CCR before any compare instruction clobbers it.
	set	0x1003, %g1
	set	0x1005, %g2
	edge8 %g1, %g2, %g3
	rd	%ccr, %g4
	and	%g4, 0xff, %g4
	cmp	%g3, 0x1c
	bne	%xcc, vis2_fail
	 nop
	cmp	%g4, 0x99
	bne	vis2_fail
	 nop

	! EDGE8 different 64-bit block: left mask 0x1f; XCC=0x0,
	! ICC=0x9 from the low-32 subtraction -> CCR=0x09.
	mov	1, %g1
	sllx	%g1, 32, %g1
	or	%g1, 3, %g1
	set	5, %g2
	edge8 %g1, %g2, %g3
	rd	%ccr, %g4
	and	%g4, 0xff, %g4
	cmp	%g3, 0x1f
	bne	%xcc, vis2_fail
	 nop
	cmp	%g4, 0x09
	bne	vis2_fail
	 nop

	! EDGE8L same block: result 0x38, CCR=0x99.
	set	0x1003, %g1
	set	0x1005, %g2
	edge8l %g1, %g2, %g3
	rd	%ccr, %g4
	and	%g4, 0xff, %g4
	cmp	%g3, 0x38
	bne	%xcc, vis2_fail
	 nop
	cmp	%g4, 0x99
	bne	vis2_fail
	 nop

	! EDGE8N must not update CCR.
	wr	%g0, 0x0f, %ccr
	set	0x1003, %g1
	set	0x1005, %g2
	edge8n %g1, %g2, %g3
	rd	%ccr, %g4
	and	%g4, 0xff, %g4
	cmp	%g3, 0x1c
	bne	%xcc, vis2_fail
	 nop
	cmp	%g4, 0x0f
	bne	vis2_fail
	 nop

	! ARRAY8/16/32 (rs2=5 bit-count clamp).
	setx	0x0123456789abcdef, %g4, %g1
	mov	5, %g2
	array8 %g1, %g2, %g3
	setx	0x0000000002aa39cd, %g4, %g5
	cmp	%g3, %g5
	bne	%xcc, vis2_fail
	 nop
	array16 %g1, %g2, %g3
	setx	0x000000000554739a, %g4, %g5
	cmp	%g3, %g5
	bne	%xcc, vis2_fail
	 nop
	array32 %g1, %g2, %g3
	setx	0x000000000aa8e734, %g4, %g5
	cmp	%g3, %g5
	bne	%xcc, vis2_fail
	 nop

	! BMASK sum + GSR.MASK side effect (G0 unit vector).
	setx	0x1122334455667788, %g4, %g1
	setx	0x0f0f0f0f0f0f0f0f, %g4, %g2
	bmask	%g1, %g2, %g3
	setx	0x2031425364758697, %g4, %g5
	cmp	%g3, %g5
	bne	%xcc, vis2_fail
	 nop
	rd	%gsr, %g4
	srlx	%g4, 32, %g4
	setx	0x0000000064758697, %g5, %g6
	cmp	%g4, %g6
	bne	%xcc, vis2_fail
	 nop

	! Annulled delay-slot BMASK must neither write rd nor GSR.MASK.
	setx	0x0000000012345678, %g4, %g1
	bmask	%g0, %g1, %g3
	mov	0x55, %g7
	ba,a	vis2_annul_done
	 bmask	%g1, %g0, %g7
vis2_annul_done:
	cmp	%g7, 0x55
	bne	%xcc, vis2_fail
	 nop
	rd	%gsr, %g4
	srlx	%g4, 32, %g4
	setx	0x0000000012345678, %g5, %g6
	cmp	%g4, %g6
	bne	%xcc, vis2_fail
	 nop

vis2_done:
	ta	0x00
	 nop

vis2_fail:
	ta	0x01
	 nop

	.section .drambuf,"aw",@progbits
	.align	8
bshuf_data:
	.word	0x00112233, 0x44556677
	.word	0x8899aabb, 0xccddeeff

	.align	8
vis2_scratch:
	.skip	64
