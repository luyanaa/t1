! =====================================================================
! smp_wrwr (TODO 5.2d): two cores writing the SAME line - write-write
! serialization witness.
!
! No-MESI write-through design means both cores may write the same
! line concurrently; correctness requires the L2 to serialize the
! stores and the invalidations to keep every observer converged.
!
! What is proven exactly:
!   1. core0 stores W0=0xww00000000000000 and core1 stores
!      W1=0xww11000000000000 to the same line in the same window,
!      each after a rendezvous flag (maximal overlap);
!   2. after both report done, both cores re-read the line: BOTH
!      must observe the SAME final value (converged, no stale
!      copies - any L1 hit on a pre-invalidation copy diverges);
!   3. the winner is either W0 or W1 exactly (no torn/merged data);
!   4. a post-pass tap extraction confirms which store ordered last
!      (evidence quote in the closeout; the diag accepts either -
!      winner-determinism is a scheduling artifact, not a verdict).
!
! Rendezvous without spin-wait desync: both threads wait on a
! physical flag posted by core0 after BOTH have armed their own
! armed-flag.  Arming+release is exact.
!
! step codes in %l7: 0x1x armed/first phase, 0x2x final reads.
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
	setx	0xe00000fff0000032, %l4, %l0	! RED 4M W CP CV: text
					! cacheable - these SMP diags
					! patch no trap slots, and the
					! uncached-text L2 round trip
					! per loop iteration is pure cost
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
	be	%xcc, t0_body
	 nop
	cmp	%l6, 4
	be	%xcc, t4_body
	 nop
	ba	idle_exit
	 nop

! --------------------------------------------------------------------
! t0 (core0): arm, wait for core1 armed, release, write W0, report.
t0_body:
	! zero the line physically first (defined pre-state)
	set	0x00f0240000, %l0
	stxa	%g0, [%l0] 0x14
	membar	#Sync
	set	0x00f0021100, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14		! armed0
	membar	#Sync
	! wait armed1
	set	0x00f0021108, %l0
t0_wait_arm:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, t0_wait_arm
	 nop
	! release both
	set	0x00f0021110, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14		! go flag
	membar	#Sync
	! write W0 immediately (overlap window with core1's write)
	set	0x00f0240000, %l0
	setx	0xcc00000000000000, %l1, %l2
	stx	%l2, [%l0]
	membar	#Sync
	! report done0
	set	0x00f0021118, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14
	membar	#Sync
	! wait done1 then final read
	set	0x00f0021120, %l0
t0_wait_done:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, t0_wait_done
	 nop
	mov	0x21, %l7
	set	0x00f0240000, %l0
	ldx	[%l0], %l3
	nop
	! record core0's observed final value for the verdict merge,
	! THEN post obs-ready (core1 must not compare early)
	set	0x00f0021128, %l0
	stxa	%l3, [%l0] 0x14
	membar	#Sync
	set	0x00f0021130, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14		! obs-ready
	membar	#Sync
	ta	0
	 nop

! --------------------------------------------------------------------
! t4 (core1): arm, wait go, write W1, report, verify convergence.
t4_body:
	set	0x00f0021108, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14		! armed1
	membar	#Sync
	set	0x00f0021110, %l0
t4_wait_go:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, t4_wait_go
	 nop
	! write W1
	set	0x00f0240000, %l0
	setx	0xcc11000000000000, %l1, %l2
	stx	%l2, [%l0]
	membar	#Sync
	! report done1
	set	0x00f0021120, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14
	membar	#Sync
	! wait done0 then final read + verdict
	set	0x00f0021118, %l0
t4_wait_done:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, t4_wait_done
	 nop
	mov	0x21, %l7
	set	0x00f0240000, %l0
	ldx	[%l0], %l4		! core1's observed final value
	nop
	! verdict part 1: the final value is exactly W0 or W1
	mov	0x22, %l7
	setx	0xcc00000000000000, %l1, %l5
	cmp	%l4, %l5
	be	%xcc, t4_val_ok
	 nop
	setx	0xcc11000000000000, %l1, %l5
	cmp	%l4, %l5
	bne	%xcc, fail		! torn or merged data
	 nop
t4_val_ok:
	! verdict part 2: core0's observed value must be IDENTICAL
	! (converged; a stale L1 copy on either core diverges)
	mov	0x23, %l7
	set	0x00f0021130, %l0
t4_wait_obs:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, t4_wait_obs
	 nop
	set	0x00f0021128, %l0
	ldxa	[%l0] 0x14, %l5
	nop
	cmp	%l4, %l5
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
