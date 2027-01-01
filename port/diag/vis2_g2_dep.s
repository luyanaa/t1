! =====================================================================
! VIS2 G2-d: BMASK -> BSHUFFLE tight dependency + cross-thread
! GSR.MASK isolation (new file, THREAD_MASK 0x3 -> CMP_THREADS=2).
!
! F4: BMASK commits GSR.MASK at W2->W3; there is no interlock and no
! forwarding bypass, so the ordering is a pipeline property.  Tested:
!   (a) BMASK immediately followed by BSHUFFLE (adjacent), thread 0.
!   (b) BMASK followed by a branch with BSHUFFLE in the delay slot:
!       (b1) not annulled (BMAKSHUFFLE executes, must use new mask);
!       (b2) annulled (`ba,a`; BSHUFFLE must NOT execute, %f4 and
!            GSR.MASK keep their expected values).
!   (c) two threads concurrently doing BMASK/BSHUFFLE with DIFFERENT
!       masks, rendezvous in DRAM, each checking its own result
!       (per-thread GSR is F3: isolation, NOT mask sharing).
!   (d) second rendezvous round with the masks SWAPPED between the
!       threads, proving selection is by thread id, not by last writer.
!
! Masks/expected results for operand bytes 00 11 22 33 44 55 66 77 /
! 88 99 aa bb cc dd ee ff:
!   M0 = 0x76543210 -> R0 = 0x0011223344556677
!   M1 = 0xFEDCBA98 -> R1 = 0x8899aabbccddeeff
! Stores used for result readback are followed by membar #Sync (the
! full-chip 8B-store / 4B-load store-buffer hazard, see vis2_g2_smoke).
! =====================================================================
#ifndef THREAD_MASK
#define THREAD_MASK 0x3
#endif

#define ENABLE_FPU \
	wr	%g0, 4, %fprs			; \
	rdpr	%pstate, %g1			; \
	or	%g1, 0x10, %g1			; \
	wrpr	%g1, 0, %pstate

#define CHECK_F4(code) \
	set	scratch, %g6			; \
	std	%f4, [%g6]			; \
	membar	#Sync				; \
	ld	[%g6], %g7			; \
	membar	#Sync				; \
	sllx	%g7, 32, %g7			; \
	ld	[%g6 + 4], %g5			; \
	or	%g7, %g5, %g7			; \
	mov	code, %l6			; \
	cmp	%g7, %l1			; \
	bne	%xcc, dep_fail			; \
	 nop

	.section .text
	.global main
main:
	ENABLE_FPU
	th_fork(dep_t)

dep_t_0:
	mov	0, %l7
	ba	dep_common
	 nop
dep_t_1:
	mov	1, %l7
	ba	dep_common
	 nop

dep_common:
	cmp	%l7, 0
	bne	%xcc, dep_round1
	 nop

	! =============================================================
	! Thread 0 only: (a) and (b)
	! =============================================================
	set	bshuf_data, %g5
	ldd	[%g5], %f0
	ldd	[%g5 + 8], %f2

	! --- (a) adjacent BMASK ; BSHUFFLE ---
	setx	0xFEDCBA9800000000, %g5, %g1	! old mask M1
	wr	%g1, 0, %gsr
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	setx	0x0000000076543210, %g5, %l0	! new mask M0
	bmask	%g0, %l0, %g3
	bshuffle %f0, %f2, %f4
	setx	0x0011223344556677, %g5, %l1
	CHECK_F4(10)

	! --- (b1) BMASK ; ba ; delay-slot BSHUFFLE (not annulled) ---
	setx	0xFEDCBA9800000000, %g5, %g1
	wr	%g1, 0, %gsr
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	setx	0x0000000076543210, %g5, %l0
	bmask	%g0, %l0, %g3
	ba	dep_b_target
	 bshuffle %f0, %f2, %f4
dep_b_target:
	setx	0x0011223344556677, %g5, %l1
	CHECK_F4(11)

	! --- (b2) BMASK ; ba,a ; annulled BSHUFFLE must not execute ---
	setx	0xFEDCBA9800000000, %g5, %g1
	wr	%g1, 0, %gsr
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	set	sent_data, %g5
	ldd	[%g5], %f4		! sentinel into %f4
	nop
	nop
	nop
	nop
	setx	0x0000000076543210, %g5, %l0
	bmask	%g0, %l0, %g3
	ba,a	dep_annul_target
	 bshuffle %f0, %f2, %f4
dep_annul_target:
	setx	0xdeadbeefcafef00d, %g5, %l1
	CHECK_F4(12)
	! BMASK executed: GSR.MASK must be M0
	rd	%gsr, %g4
	srlx	%g4, 32, %g4
	setx	0x0000000076543210, %g5, %l1
	mov	13, %l6
	cmp	%g4, %l1
	bne	%xcc, dep_fail
	 nop

	! =============================================================
	! Rounds 1 and 2: both threads
	! =============================================================
dep_round1:
	! --- (c) different masks per thread ---
	cmp	%l7, 0
	bne	%xcc, dep_r1_t1
	 nop
	setx	0x0000000076543210, %g5, %l0
	setx	0x0011223344556677, %g5, %l1
	ba	dep_r1_go
	 nop
dep_r1_t1:
	setx	0x00000000FEDCBA98, %g5, %l0
	setx	0x8899aabbccddeeff, %g5, %l1
dep_r1_go:
	bmask	%g0, %l0, %g3
	! rendezvous: bar_r1[tid] = 1, wait both
	set	bar_r1, %g2
	sllx	%l7, 3, %g3
	add	%g2, %g3, %g4
	mov	1, %g1
	stx	%g1, [%g4]
	membar	#Sync
dep_r1_wait:
	set	bar_r1, %g2
	ldx	[%g2], %g3
	ldx	[%g2 + 8], %g4
	cmp	%g3, 1
	bne	%xcc, dep_r1_wait
	 nop
	cmp	%g4, 1
	bne	%xcc, dep_r1_wait
	 nop
	set	bshuf_data, %g5
	ldd	[%g5], %f0
	ldd	[%g5 + 8], %f2
	bshuffle %f0, %f2, %f4
	set	scratch, %g6
	sllx	%l7, 4, %g7
	add	%g6, %g7, %g6
	add	%g6, 64, %g6
	std	%f4, [%g6]
	membar	#Sync
	ld	[%g6], %g7
	membar	#Sync
	sllx	%g7, 32, %g7
	ld	[%g6 + 4], %g5
	or	%g7, %g5, %g7
	mov	20, %l6
	cmp	%g7, %l1
	bne	%xcc, dep_fail
	 nop
	rd	%gsr, %g4
	srlx	%g4, 32, %g4
	mov	21, %l6
	cmp	%g4, %l0
	bne	%xcc, dep_fail
	 nop

	! --- (d) swapped mask assignment per thread ---
	cmp	%l7, 0
	bne	%xcc, dep_r2_t1
	 nop
	setx	0x00000000FEDCBA98, %g5, %l0
	setx	0x8899aabbccddeeff, %g5, %l1
	ba	dep_r2_go
	 nop
dep_r2_t1:
	setx	0x0000000076543210, %g5, %l0
	setx	0x0011223344556677, %g5, %l1
dep_r2_go:
	bmask	%g0, %l0, %g3
	set	bar_r2, %g2
	sllx	%l7, 3, %g3
	add	%g2, %g3, %g4
	mov	1, %g1
	stx	%g1, [%g4]
	membar	#Sync
dep_r2_wait:
	set	bar_r2, %g2
	ldx	[%g2], %g3
	ldx	[%g2 + 8], %g4
	cmp	%g3, 1
	bne	%xcc, dep_r2_wait
	 nop
	cmp	%g4, 1
	bne	%xcc, dep_r2_wait
	 nop
	set	bshuf_data, %g5
	ldd	[%g5], %f0
	ldd	[%g5 + 8], %f2
	bshuffle %f0, %f2, %f4
	set	scratch, %g6
	sllx	%l7, 4, %g7
	add	%g6, %g7, %g6
	add	%g6, 96, %g6
	std	%f4, [%g6]
	membar	#Sync
	ld	[%g6], %g7
	membar	#Sync
	sllx	%g7, 32, %g7
	ld	[%g6 + 4], %g5
	or	%g7, %g5, %g7
	mov	22, %l6
	cmp	%g7, %l1
	bne	%xcc, dep_fail
	 nop
	rd	%gsr, %g4
	srlx	%g4, 32, %g4
	mov	23, %l6
	cmp	%g4, %l0
	bne	%xcc, dep_fail
	 nop

	ta	0x00
	 nop

! ---- fail: per-thread one-hot + fail code to thread_status_mem ----
dep_fail:
	mov	1, %g3
	sll	%g3, %l7, %g3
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
dep_halt:
	ba	dep_halt
	 nop

	.section .drambuf,"aw",@progbits
	.align	8
bshuf_data:
	.word	0x00112233, 0x44556677
	.word	0x8899aabb, 0xccddeeff

	.align	8
sent_data:
	.word	0xdeadbeef, 0xcafef00d

	.align	8
scratch:
	.skip	128

	.align	8
bar_r1:
	.skip	16

	.align	8
bar_r2:
	.skip	16
