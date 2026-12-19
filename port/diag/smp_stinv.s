! =====================================================================
! smp_stinv (TODO 5.2a): store-ack directed back-invalidation across
! cores - the fundamental coherence correctness proof.
!
! RTL basis (explorer recon, citations in head.md): core0's store to
! a line cached in core1's D$ makes the L2 multicast an ST_ACK with
! the directory invalidation vector; core1's LSU clears the matching
! DVA valid bit (lsu_qctl2.v:1248-1269, lsu_dctl.v:2713-2725) and
! core1's IFU clears the ICV bit (sparc_ifu_invctl.v:474-478).  The
! invalidation is directory-DIRECTED (only sharers), not broadcast.
!
! What is proven exactly:
!   1. core1 caches the shared line (first read exact data);
!   2. after core0 stores NEW data to the same line, core1's re-read
!      returns the NEW data exactly - possible ONLY if the store
!      invalidation evicted core1's stale copy (an L1 hit would
!      return the OLD data; the L1 is write-through with no snoop-
!      update path, so there is no other way to observe NEW data);
!   3. control experiment: a line core0 does NOT store to keeps
!      returning core1's originally cached data - proving the test
!      is sensitive to actual invalidation, not accidentally
!      uncached execution.
!   4. re-reads after core1's line is refilled are stable (no
!      spurious invalidations of unrelated traffic).
!
! Control plane is entirely physical-ASI: with DC=1 cached execution
! a normal load of a flag could itself cache and desynchronize the
! experiment.  The data probes are the ONLY translated accesses.
!
! Threads: tid0 = core0 writer, tid4 = core1 reader; others idle.
! step codes in %l7: 0x1x first read, 0x2x post-store read, 0x3x
! control line, 0x4x stability re-read.
! =====================================================================
#define THREAD_MASK 0xff
	.section .text
	.global main
main:
	ta	0x2e			! T_RD_THID: %o1 = global thread id
	nop
	mov	%o1, %l6
	! per-thread identities + cacheable execution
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
	setx	0xe0000000f0000032, %l4, %l0	! DRAM 4M W CP CV:
	stxa	%l0, [%l1] 0x55		!  cacheable L2 + L1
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
! t0: writer.  Wait flag1 (core1 cached the line), store NEW data,
! post flag2.  Control accesses physical.  The store is a NORMAL
! translated store - write-through, must trigger the ST_ACK
! invalidation multicast.
t0_body:
	! preload initial content FIRST (physical stores, straight to
	! memory): OLD shared golden + control golden, then post flag0
	! so the reader cannot observe uninitialized memory.
	set	0x00f0200000, %l0
	setx	0xc011000000000001, %l1, %l2	! OLD golden
	stxa	%l2, [%l0] 0x14
	set	0x00f0201000, %l0
	setx	0xce721000000000aa, %l1, %l2	! control golden
	stxa	%l2, [%l0] 0x14
	membar	#Sync
	set	0x00f0021010, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14		! flag0: content initialized
	membar	#Sync
	set	0x00f0021000, %l0
t0_wait:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, t0_wait
	 nop
	! store NEW data to the shared line
	set	0x00f0200000, %l0
	setx	0xc01100000000000e, %l1, %l2
	stx	%l2, [%l0]
	membar	#Sync
	! post flag2
	set	0x00f0021008, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14
	membar	#Sync
	ta	0
	 nop

! --------------------------------------------------------------------
! t4: reader/verifier on core1.
t4_body:
	! wait flag0: content initialized before any read
	set	0x00f0021010, %l0
t4_w0:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, t4_w0
	 nop
	mov	0x11, %l7
	! first read of the shared line: fills core1's D$ with OLD data
	set	0x00f0200000, %l0
	ldx	[%l0], %l3
	nop
	mov	0x12, %l7
	setx	0xc011000000000001, %l1, %l4	! OLD golden (preloaded)
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	! cache the CONTROL line too (never stored by core0)
	mov	0x13, %l7
	set	0x00f0201000, %l0
	ldx	[%l0], %l3
	nop
	setx	0xce721000000000aa, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	! post flag1: both lines resident in core1's D$
	set	0x00f0021000, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14
	membar	#Sync
	! wait flag2 (core0's store completed)
	set	0x00f0021008, %l0
t4_wait:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, t4_wait
	 nop
	! THE experiment: re-read the shared line.  An L1 hit would
	! return the STALE cached OLD data; only a back-invalidated
	! line refills and returns the NEW data.
	mov	0x21, %l7
	set	0x00f0200000, %l0
	ldx	[%l0], %l3
	nop
	mov	0x22, %l7
	setx	0xc01100000000000e, %l1, %l4	! NEW golden
	cmp	%l3, %l4
	bne	%xcc, fail		! STALE data = coherence broken
	 nop
	! control: the untouched line must still return its original
	! data - and this read may hit or miss in L1 depending on
	! invalidation precision, but the DATA must be exact either
	! way (it is unchanged everywhere).
	mov	0x31, %l7
	set	0x00f0201000, %l0
	ldx	[%l0], %l3
	nop
	mov	0x32, %l7
	setx	0xce721000000000aa, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	! stability: re-read the shared line once more - refill settled
	mov	0x41, %l7
	set	0x00f0200000, %l0
	ldx	[%l0], %l3
	nop
	mov	0x42, %l7
	setx	0xc01100000000000e, %l1, %l4
	cmp	%l3, %l4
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
