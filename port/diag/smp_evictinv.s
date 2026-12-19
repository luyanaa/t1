! =====================================================================
! smp_evictinv (TODO 5.2c): L2-eviction-driven back-invalidation.
!
! RTL basis (recon, citations in head.md): an L2 eviction of a line
! with directory sharers emits a CPX EVICT_REQ (RQTYP 0011) carrying
! the victim's directory invalidation vector to exactly those cores;
! the receiving core clears BOTH the D$ (DVA, lsu_qctl2.v:1248-1255)
! and I$ (ICV, sparc_ifu_invctl.v:474-478) copies.  L2 geometry of
! record: 4 banks (PA[7:6]), 12 ways x 1024 sets, set index PA[17:8],
! victim selection round-robin per triads (NOT true LRU,
! sctag_tagdp_ctl.v:727-755) - 13 congruent fills guarantee eviction
! of the whole set regardless of policy details.
!
! Experiment (data verdict + tap proof):
!   victim  V1 = 0x00f0200000  (core1 caches it)
!   control V2 = 0x00f0200100  (different L2 set: bit 8; core1 caches)
!   core0 thrashes V1's set with 13 congruent reads
!     (V1 + n*0x40000, n=1..13: identical PA[17:6], differ only in
!      tag bits PA[18+] - same bank, same set, all within DRAM window)
!   core1 re-reads both: DATA is trivially correct everywhere (the
!   lines are never written) - the science is in the PCX tap:
!   V1's fill must appear a SECOND time (the eviction invalidation
!   killed core1's copy) while V2's fill must NOT (never evicted).
!   Post-run tap extraction is the verdict evidence quoted in the
!   closeout; the diag itself guards gross breakage.
!
! Threads: tid0 = core0 thrasher, tid4 = core1 reader; others idle.
! step codes in %l7: 0x1x first reads, 0x2x re-reads.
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
! t0: preload V1/V2 content physically, wait flag1 (core1 cached
! both), then thrash V1's L2 set with 13 congruent reads, post flag2.
t0_body:
	set	0x00f0200000, %l0
	setx	0xe71c000000000001, %l1, %l2
	stxa	%l2, [%l0] 0x14		! V1 content
	set	0x00f0200100, %l0
	setx	0xe71c000000000002, %l1, %l2
	stxa	%l2, [%l0] 0x14		! V2 content
	membar	#Sync
	set	0x00f0021010, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14		! flag0: initialized
	membar	#Sync
	set	0x00f0021000, %l0
t0_wait:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, t0_wait
	 nop
	! THRASH: read DISTINCT congruent lines (same bank+set as V1).
	! evict-p5 evidence: re-reading the same lines does NOT allocate
	! (L2 hits) - only 7 allocations happened and V1 survived in an
	! 8/12-occupancy set (zero EVICT_REQ packets in the whole run).
	! The congruence class inside the 4M window is page-base-relative:
	! 0x00f0000000 + n*0x40000, n=0..15 - all sharing PA[17:8]=0 and
	! PA[7:6]=0 with V1 (n=8).  Reading n = 1..15 except 8 gives 14
	! DISTINCT allocations into the 12-way round-robin set: V1's
	! eviction is guaranteed in a single pass, no overlap with the
	! control page (n=0 excluded anyway).
	mov	1, %l6			! n = 1..15
t0_thrash:
	cmp	%l6, 8
	be	%xcc, t0_skip		! skip V1 itself
	 nop
	sllx	%l6, 18, %l4		! n * 0x40000
	set	0x00f0000000, %l0
	add	%l0, %l4, %l0
	ldx	[%l0], %l3
	membar	#Sync
t0_skip:
	add	%l6, 1, %l6
	cmp	%l6, 15
	ble	%xcc, t0_thrash
	 nop
	! small settle margin (see smp_crossmod: the eviction
	! invalidation is interconnect-ordered ahead of flag2)
	set	0x40, %l5
t0_spin:
	subcc	%l5, 1, %l5
	bne	%xcc, t0_spin
	 nop
	set	0x00f0021008, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14		! flag2: thrash settled
	membar	#Sync
	ta	0
	 nop

! --------------------------------------------------------------------
! t4: reader on core1.
t4_body:
	set	0x00f0021010, %l0
t4_w0:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, t4_w0
	 nop
	mov	0x11, %l7
	! cache V1 and V2 in core1's D$
	set	0x00f0200000, %l0
	ldx	[%l0], %l3
	nop
	setx	0xe71c000000000001, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	mov	0x12, %l7
	set	0x00f0200100, %l0
	ldx	[%l0], %l3
	nop
	setx	0xe71c000000000002, %l1, %l4
	cmp	%l3, %l4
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
	! re-read both: V1 refills iff the eviction invalidation
	! landed (tap-visible); V2 must NOT refill.  Data is exact
	! either way - the tap carries the verdict.
	mov	0x21, %l7
	set	0x00f0200000, %l0
	ldx	[%l0], %l3
	nop
	setx	0xe71c000000000001, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	mov	0x22, %l7
	set	0x00f0200100, %l0
	ldx	[%l0], %l3
	nop
	setx	0xe71c000000000002, %l1, %l4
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
