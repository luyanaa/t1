! =====================================================================
! int_smp: INTEGER MIRROR CONTROL of fp_smp_pure (round-11 anomaly
! bisection).  Identical skeleton: all 8 hardware threads run independent
! EXACT-arithmetic chains (K=64+tid forward, K reverse), final value must
! be exactly 0, failure parks residue+step at RED cells.  NO floating
! point anywhere.  If this fails under the same concurrency the fp_smp
! anomaly is SMT/interconnect-side with FP as incidental timing
! participant; if it passes the FP pipeline involvement is load-bearing.
!
! exact chain: x=0; K times { x+=1; x=(x^0x55)^0x55 } - the xor pair is
! the exact-identity mirror of the (acc/2)*2 roundtrip - then K times
! x-=1; final x must be exactly 0.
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
	! INTEGER control: no %fprs / PEF enable - the FP units are
	! entirely idle in this run by construction.

	! per-thread scratch line: 0x00f02c0000 + tid*0x100
	!   +0x00 const 0.5   +0x08 const 2.0   +0x10 acc copy
	!   +0x18 const min_normal   +0x20 result store
	set	0x00f02c0000, %l0
	sllx	%l6, 8, %l1
	add	%l0, %l1, %l0
	membar	#Sync

	! x = 0 in %l3 (integer acc)
	mov	%g0, %l3

	! K = 64 + tid
	mov	0x11, %l7
	mov	64, %o5
	add	%o5, %l6, %o5
fwd_loop:
	add	%l3, 1, %l3
	xor	%l3, 0x55, %l2
	xor	%l2, 0x55, %l3
	subcc	%o5, 1, %o5
	bne	%xcc, fwd_loop
	 nop

	! reverse: same count, acc -= 0.5
	mov	0x21, %l7
	mov	64, %o5
	add	%o5, %l6, %o5
rev_loop:
	sub	%l3, 1, %l3
	subcc	%o5, 1, %o5
	bne	%xcc, rev_loop
	 nop

	! zero verify: x must be exactly 0, through the same memory path
	mov	0x31, %l7
	stx	%l3, [%l0+32]
	membar	#Sync
	ldx	[%l0+32], %l2
	nop
	cmp	%l2, 0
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
