! =====================================================================
! smp_casx_solo (5.2e isolation: single-thread CAS): 8-thread CAS fetch-add storm on one counter.
!
! ALL 8 hardware threads (2 cores x 4 strands) hammer a single shared
! counter with casxa fetch-add +1, K=32 successful increments each.
! Final counter value must be EXACTLY 8*32 = 256.  Any lost update,
! torn atomic or cross-core serialization failure shows up as a
! deficit, step-encoded exact.  This is the first diagnostic to run
! genuinely concurrent same-address atomics across BOTH cores.
!
! memory layout:
!   counter        0x00f02a0000
!   go             0x00f0021100
!   armed[tid]     0x00f0021108 + tid*8   (tids 1..7)
!   done[tid]      0x00f0021150 + tid*8   (tids 0..7)
!
! Roles: t0 zeroes the counter, waits for 7 armed peers, releases go.
! tid1 is the verdict owner: after its own storm it waits for all 8
! done cells then reads the counter exactly.
!
! step codes in %l7: 0x1x storm, 0x2x verdict.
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
	be	%xcc, t0_body
	 nop
	! all other threads: post armed[tid], wait go, storm
	sllx	%l6, 3, %l1
	set	0x00f0021108, %l0
	add	%l0, %l1, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14		! armed[tid]
	membar	#Sync
	set	0x00f0021100, %l0
tx_wait_go:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, tx_wait_go
	 nop
	cmp	%l6, 1
	be	%xcc, storm
	 nop
	ta	0		! SOLO VARIANT: only tid1 storms
	 nop

! --------------------------------------------------------------------
! t0: zero counter, release go once all 7 peers armed, then storm.
t0_body:
	set	0x00f02a0000, %l0
	stxa	%g0, [%l0] 0x14
	membar	#Sync
t0_wait_all:
	mov	%g0, %l4
	mov	1, %l5
t0_check:
	sllx	%l5, 3, %l1
	set	0x00f0021108, %l0
	add	%l0, %l1, %l0
	ldxa	[%l0] 0x14, %l3
	nop
	add	%l4, %l3, %l4
	add	%l5, 1, %l5
	cmp	%l5, 8
	bl	%xcc, t0_check
	 nop
	cmp	%l4, 7
	bne	%xcc, t0_wait_all
	 nop
	set	0x00f0021100, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14		! go
	membar	#Sync
	! fall through to storm

! --------------------------------------------------------------------
! storm: K=32 successful casxa fetch-add +1 on the counter, then post
! done[tid].  tid1 continues to the verdict, everyone else exits.
storm:
	mov	0x11, %l7
	mov	%g0, %o5			! success count
	set	0x00f02a0000, %l0
storm_loop:
	! guess via PHYSICAL read: solo-p1 evidence shows the translated
	! ldx hits the core's own stale D$ copy after the first CAS
	! success (a self-store does not update/invalidate the local L1),
	! so every subsequent guess disagrees with memory and the CAS
	! fails forever even single-threaded.  Physical reads bypass D$.
	ldxa	[%l0] 0x14, %l1
	nop
	add	%l1, 1, %l2
	casxa	[%l0] 0x80, %l1, %l2
	nop
	cmp	%l2, %l1
	bne	%xcc, storm_loop		! lost the race: retry
	 nop
	add	%o5, 1, %o5
	cmp	%o5, 32
	bl	%xcc, storm_loop
	 nop
	membar	#Sync
	! post done[tid]
	sllx	%l6, 3, %l1
	set	0x00f0021150, %l0
	add	%l0, %l1, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14
	membar	#Sync
	cmp	%l6, 1
	be	%xcc, t1_verdict
	 nop
	ta	0
	 nop

! --------------------------------------------------------------------
! tid1 verdict: wait all 8 done cells, then counter must be 256.
t1_verdict:
	ba	t1_final		! SOLO VARIANT: skip done-wait
	 nop
	mov	0x21, %l7
	mov	%g0, %l5			! tid index 0..7
t1_wait_one:
	sllx	%l5, 3, %l1
	set	0x00f0021150, %l0
	add	%l0, %l1, %l0
t1_poll:
	ldxa	[%l0] 0x14, %l3
	nop
	cmp	%l3, 1
	bne	%xcc, t1_poll
	 nop
	add	%l5, 1, %l5
	cmp	%l5, 8
	bl	%xcc, t1_wait_one
	 nop
	! all 8 threads done: the counter is final
t1_final:
	mov	0x22, %l7
	set	0x00f02a0000, %l0
	ldxa	[%l0] 0x14, %l3
	nop
	cmp	%l3, 32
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
