! =====================================================================
! smp_crossmod (TODO 5.2b): cross-core INSTRUCTION-side invalidation -
! the crossmod coherence proof.
!
! RTL basis (recon, citations in head.md): the same ST_ACK directory
! multicast that clears core1's DVA bits also clears the matching ICV
! valid bits in core1's IFU (sparc_ifu_invctl.v:474-478).  Core0
! stores to memory core1 has executed; core1's I$ copy must die.
!
! What is proven exactly:
!   1. core1 executes victim_fn (in DRAM, identity-mapped, CP=1):
!      returns 1 (mov 1,%l3).  The victim line is now in core1's I$.
!   2. core0 patches the first instruction word to mov 2,%l3 with a
!      NORMAL translated store (write-through, ST_ACK multicast).
!   3. core1 re-executes victim_fn with NO flush: must return 2.
!      A stale I$ hit would replay mov 1 and fail - the ONLY way to
!      observe the new instruction is through the ICV invalidation.
!   4. control_fn adjacent but never patched still returns its
!      original value both before and after - exactness control.
!   5. tap non-vacuity (post-run): the victim ifill reappears on
!      core1's PCX after the patch; the control ifill does not.
!
! No software flush is used - the hardware invalidation is the
! mechanism under test.  Core0 inserts a long spin between the patch
! store and the flag2 post so the invalidation has settled before
! core1 re-executes (design margin; exactness is in the end state,
! not in the timing).
!
! Threads: tid0 = core0 patcher, tid4 = core1 executor; others idle.
! step codes in %l7: 0x1x first exec, 0x2x post-patch exec, 0x3x
! control exec.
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
	stxa	%l0, [%l1] 0x55		! ITLB DRAM: executable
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

! victim layout in DRAM (PA=VA, identity):
!   0x00f0220000  mov 1,%l3      <- patched to mov 2,%l3 (victim)
!   0x00f0220004  retl
!   0x00f0220008  nop
!   0x00f0220010  mov 7,%l3      <- control, never patched
!   0x00f0220014  retl
!   0x00f0220018  nop
! encodings: mov N,%l3 = 0xa6102000+N, retl = 0x81c3e008,
! nop = 0x01000000 (verified against sparc64-linux-gnu-as output).

! --------------------------------------------------------------------
! t0: preload code physically, wait flag1, patch, spin, post flag2.
t0_body:
	set	0x00f0220000, %l0
	set	0xa6102001, %l2
	sta	%l2, [%l0] 0x14		! mov 1,%l3
	set	0x81c3e008, %l2
	add	%l0, 4, %l1
	sta	%l2, [%l1] 0x14	! retl
	set	0x01000000, %l2
	add	%l0, 8, %l1
	sta	%l2, [%l1] 0x14	! nop
	set	0x00f0220010, %l0
	set	0xa6102007, %l2
	sta	%l2, [%l0] 0x14		! mov 7,%l3 (control)
	set	0x81c3e008, %l2
	add	%l0, 4, %l1
	sta	%l2, [%l1] 0x14
	set	0x01000000, %l2
	add	%l0, 8, %l1
	sta	%l2, [%l1] 0x14
	membar	#Sync
	set	0x00f0021010, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14		! flag0: code initialized
	membar	#Sync
	! wait flag1 (core1 executed both functions)
	set	0x00f0021000, %l0
t0_wait:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, t0_wait
	 nop
	! THE patch: normal translated store - write-through, must
	! trigger the ST_ACK invalidation multicast incl. ICV.
	! p1 evidence: core0 stalled ~50M time units somewhere between
	! the patch store (visible on PCX at 10.3M) and the flag2 post
	! (59.9M).  Physical DRAM markers at every step isolate the
	! stall site exactly (0x00f0021100 series).
	set	0x00f0021100, %l1
	mov	1, %l2
	stxa	%l2, [%l1] 0x14		! marker A: pre-patch
	set	0x00f0220000, %l0
	set	0xa6102002, %l2
	st	%l2, [%l0]		! mov 1,%l3 -> mov 2,%l3
	set	0x00f0021100, %l1
	mov	2, %l2
	stxa	%l2, [%l1] 0x14		! marker B: post-patch pre-membar
	membar	#Sync
	set	0x00f0021100, %l1
	mov	3, %l2
	stxa	%l2, [%l1] 0x14		! marker C: membar drained
	! settle margin: p2 evidence shows uncached RED text costs
	! ~3200tu per loop iteration - a 1024-deep spin blows the
	! maxcycle budget without adding correctness: the patch store
	! has drained through the same L2 that core1's flag2 poll
	! reads, so the ST_ACK invalidation is ordered ahead of the
	! flag2 data by interconnect construction.  A small margin
	! covers residual pipeline skew.
	set	0x40, %l5
t0_spin:
	subcc	%l5, 1, %l5
	bne	%xcc, t0_spin
	 nop
	set	0x00f0021100, %l1
	mov	4, %l2
	stxa	%l2, [%l1] 0x14		! marker D: spin complete
	set	0x00f0021008, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14		! flag2: patch settled
	membar	#Sync
	ta	0
	 nop

! --------------------------------------------------------------------
! t4: executor on core1.
t4_body:
	set	0x00f0021010, %l0
t4_w0:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, t4_w0
	 nop
	! first execution: fills core1's I$ with mov 1
	mov	0x11, %l7
	set	0x00f0220000, %l0
	jmpl	%l0, %o7
	 nop
	mov	0x12, %l7
	cmp	%l3, 1
	bne	%xcc, fail
	 nop
	! control execution: fills the control line too
	mov	0x13, %l7
	set	0x00f0220010, %l0
	jmpl	%l0, %o7
	 nop
	cmp	%l3, 7
	bne	%xcc, fail
	 nop
	! post flag1, wait flag2
	set	0x00f0021000, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14
	membar	#Sync
	set	0x00f0021008, %l0
t4_wait:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, t4_wait
	 nop
	! THE experiment: re-execute victim_fn.  A stale I$ hit
	! replays mov 1; only the ICV invalidation lets the new
	! mov 2 reach the pipeline.
	mov	0x21, %l7
	set	0x00f0220000, %l0
	jmpl	%l0, %o7
	 nop
	mov	0x22, %l7
	cmp	%l3, 2
	bne	%xcc, fail		! stale mov 1 = coherence broken
	 nop
	! control re-execution: must still be 7
	mov	0x31, %l7
	set	0x00f0220010, %l0
	jmpl	%l0, %o7
	 nop
	mov	0x32, %l7
	cmp	%l3, 7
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
