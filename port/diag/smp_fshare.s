! =====================================================================
! smp_fshare (TODO 5.2d): 16B-subline false sharing on one 64B line.
!
! core0 and core1 concurrently write DIFFERENT 16B sublines of the
! SAME 64-byte line, K=64 iterations each:
!   core0: subline 0 (bytes 0..15),  iteration value 0xc000000000000000+i
!   core1: subline 1 (bytes 16..31), iteration value 0xc011000000000000+i
! Both values go in as two 8B stores per iteration (bytes 0-7/8-15
! for core0, 16-23/24-31 for core1).
!
! What is proven exactly:
!   after both report done, core1 reads all four quadwords physically:
!   every core0-owned word must carry iteration K-1's value and every
!   core1-owned word likewise - any byte-mask collision, lost update
!   or write-merge corruption at L1->L2 write-through granularity
!   shows up as a wrong value, step-encoded exact.
!
! Overlap is maximal: rendezvous before the write loops, no per-
! iteration sync (free-running contention - exactly what false
! sharing stress needs).
!
! step codes in %l7: 0x1x write phase, 0x2x verdict.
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
	cmp	%l6, 4
	be	%xcc, t4_body
	 nop
	ba	idle_exit
	 nop

! victim line: 0x00f0280000.  subline0 = +0x00/+0x08 (core0),
! subline1 = +0x10/+0x18 (core1).  Iteration count K=64 in %o5 loop.

! --------------------------------------------------------------------
! t0 (core0): zero line, arm, wait armed1, release go, write loop,
! report done0, wait done1, ta 0.
t0_body:
	! zero the whole victim line physically
	set	0x00f0280000, %l0
	stxa	%g0, [%l0] 0x14
	add	%l0, 8, %l0
	stxa	%g0, [%l0] 0x14
	add	%l0, 8, %l0
	stxa	%g0, [%l0] 0x14
	add	%l0, 8, %l0
	stxa	%g0, [%l0] 0x14
	membar	#Sync
	set	0x00f0021100, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14		! armed0
	membar	#Sync
	set	0x00f0021108, %l0
t0_wait_arm:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, t0_wait_arm
	 nop
	set	0x00f0021110, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14		! go
	membar	#Sync
	! write loop: K=64 iterations, subline 0
	mov	0x11, %l7
	mov	%g0, %o5
t0_wr:
	mov	0xc0, %l1
	sllx	%l1, 56, %l2		! 0xc000000000000000
	add	%l2, %o5, %l2
	set	0x00f0280000, %l0
	stx	%l2, [%l0]
	stx	%l2, [%l0+8]
	add	%o5, 1, %o5
	cmp	%o5, 64
	bl	%xcc, t0_wr
	 nop
	membar	#Sync
	set	0x00f0021118, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14		! done0
	membar	#Sync
	set	0x00f0021120, %l0
t0_wait_done:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, t0_wait_done
	 nop
	ta	0
	 nop

! --------------------------------------------------------------------
! t4 (core1): arm, wait go, write loop subline 1, report done1,
! wait done0, verdict on all four quadwords.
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
	mov	0x11, %l7
	mov	%g0, %o5
t4_wr:
	setx	0xc011000000000000, %l1, %l2
	add	%l2, %o5, %l2
	set	0x00f0280000, %l0
	stx	%l2, [%l0+16]
	stx	%l2, [%l0+24]
	add	%o5, 1, %o5
	cmp	%o5, 64
	bl	%xcc, t4_wr
	 nop
	membar	#Sync
	set	0x00f0021120, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14		! done1
	membar	#Sync
	set	0x00f0021118, %l0
t4_wait_done:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, t4_wait_done
	 nop
	! verdict: all four quadwords exact final values
	mov	0x21, %l7
	set	0x00f0280000, %l0
	ldxa	[%l0] 0x14, %l3
	nop
	setx	0xc000000000000000, %l1, %l2
	add	%l2, 63, %l2		! core0 final: base + K-1
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop
	mov	0x22, %l7
	set	0x00f0280008, %l0
	ldxa	[%l0] 0x14, %l3
	nop
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop
	mov	0x23, %l7
	set	0x00f0280010, %l0
	ldxa	[%l0] 0x14, %l3
	nop
	setx	0xc011000000000000, %l1, %l2
	add	%l2, 63, %l2		! core1 final
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop
	mov	0x24, %l7
	set	0x00f0280018, %l0
	ldxa	[%l0] 0x14, %l3
	nop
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
