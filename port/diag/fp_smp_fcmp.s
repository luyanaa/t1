! =====================================================================
! fp_smp_fcmp: BISECTION2 - memory-free verify (fcmpd); loop pure arithmetic: dual-core shared-FPU
! concurrency.  fp_cmp proves the FP battery correct on the real
! core->PCX->CCX->FPU->CPX->FRF path single-threaded; this diag runs
! ALL 8 hardware threads (2 cores x 4 strands) through independent
! FP batteries SIMULTANEOUSLY on the one shared FPU, so every result
! is arbitrated, tagged and returned across the real CPX under
! contention from both cores.
!
! Per-thread battery (no shared state, no rendezvous - concurrency
! is maximal by construction):
!
!   forward:  acc = 0.0; K = 64+tid times:
!               acc += 0.5            (exact)
!               acc = (acc / 2) * 2   (exact roundtrip - long-latency
!                                       divide in the contention mix)
!               std/ldd scratch       (FP store+load memory traffic
!                                       concurrent with the FP pipe)
!   reverse:  K times: acc -= 0.5     (exact)
!   verify:   acc must be EXACTLY 0.0 - every operation in both
!             directions is exact binary arithmetic, so ANY lost/
!             misdelivered/corrupted FP result anywhere in the chain
!             leaves a nonzero residue.  Per-thread K (64+tid) makes
!             a cross-thread result misdelivery visible even when two
!             threads are mid-chain: their live acc values differ.
!
!   subnormal:  min_normal / 2.0 must be the exact subnormal
!               0x0008000000000000 and half+half must recompose to
!               min_normal - detects flush-to-zero hardware.
!
! step codes in %l7: 1x forward, 2x reverse, 3x zero verify,
!                    4x subnormal halving, 5x subnormal recombine.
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

	! all 8 threads run the battery; %l6 = tid
	! enable FP on THIS thread
	wr	%g0, 4, %fprs
	rdpr	%pstate, %l1
	or	%l1, 0x10, %l1
	wrpr	%l1, 0, %pstate
	nop
	nop

	! per-thread scratch line: 0x00f02c0000 + tid*0x100
	!   +0x00 const 0.5   +0x08 const 2.0   +0x10 acc copy
	!   +0x18 const min_normal   +0x20 result store
	set	0x00f02c0000, %l0
	sllx	%l6, 8, %l1
	add	%l0, %l1, %l0
	setx	0x3fe0000000000000, %l1, %l2	! 0.5
	stx	%l2, [%l0]
	setx	0x4000000000000000, %l1, %l2	! 2.0
	stx	%l2, [%l0+8]
	setx	0x0010000000000000, %l1, %l2	! min normal 2^-1022
	stx	%l2, [%l0+24]
	membar	#Sync
	ldd	[%l0], %f2			! 0.5
	ldd	[%l0+8], %f4			! 2.0

	! acc = 0.0 in %f0: build through memory (no fzero reliance)
	stx	%g0, [%l0+16]
	membar	#Sync
	ldd	[%l0+16], %f0

	! K = 64 + tid
	mov	0x11, %l7
	mov	64, %o5
	add	%o5, %l6, %o5
fwd_loop:
	faddd	%f0, %f2, %f0
	fdivd	%f0, %f4, %f6
	fmuld	%f6, %f4, %f0
	subcc	%o5, 1, %o5
	bne	%xcc, fwd_loop
	 nop

	! reverse: same count, acc -= 0.5
	mov	0x21, %l7
	mov	64, %o5
	add	%o5, %l6, %o5
rev_loop:
	fsubd	%f0, %f2, %f0
	subcc	%o5, 1, %o5
	bne	%xcc, rev_loop
	 nop

	! zero verify WITHOUT memory: fcmpd against a zero built in
	! FP registers only (fsubd %f2,%f2 is exact +0.0 for any
	! finite nonzero input).  The entire verify chain stays
	! inside the FPU/FFU path - a failure here is FP result
	! corruption with no LSU/D$/L2 visibility in the loop.
	mov	0x31, %l7
	fsubd	%f2, %f2, %f10			! +0.0 exactly (f2=0.5)
	fcmpd	%fcc0, %f0, %f10
	nop
	fbne	%fcc0, fail
	 nop
	! park acc for the residue cell anyway (failure forensics)
	std	%f0, [%l0+32]
	membar	#Sync

	! subnormal halving: min_normal / 2.0 == 0x0008000000000000
	mov	0x41, %l7
	ldd	[%l0+24], %f0			! min normal
	fdivd	%f0, %f4, %f6
	std	%f6, [%l0+32]
	membar	#Sync
	ldx	[%l0+32], %l3
	nop
	setx	0x0008000000000000, %l1, %l2	! exact subnormal half
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop

	! subnormal recombine: half + half == min_normal exactly
	mov	0x51, %l7
	faddd	%f6, %f6, %f4
	std	%f4, [%l0+32]
	membar	#Sync
	ldx	[%l0+32], %l3
	nop
	setx	0x0010000000000000, %l1, %l2	! min normal
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop

	ta	0
	 nop

fail:
	! forensics: park the residue acc bits AND the step code at
	! per-thread RED cells before the verdict - the exact corruption
	! pattern (off-by-0.5 vs garbage) discriminates a lost FP update
	! from a cross-thread result misdelivery.
	set	0x00f0021040, %l4
	sllx	%l6, 3, %l5
	add	%l4, %l5, %l4
	ldx	[%l0+32], %l3			! residue (still in scratch)
	nop
	stxa	%l3, [%l4] 0x14
	membar	#Sync
	set	0x00f0021020, %l0
	stxa	%l7, [%l0] 0x14
	membar	#Sync
	ta	1
	nop
