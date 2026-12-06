! smp_xcore.s - R11: dual-core coherence through the real L2 directory.
!
! The first diag in this port to boot sparc1 and to enable the L1 caches
! (LSU CR IC|DC|IM|DM = 0xf).  Everything before it ran either single-core
! or with IC=DC=0, and with caches off there is NO coherence state at
! all: a non-cacheable access neither allocates in the L1 nor creates an
! L2 directory entry (lsu_dctl.v:6066-6075 ncache term ~dcache_enable_g;
! sctag_arbctl.v:2035 directory write-enable gated by ~nc), so no
! invalidation packet is ever generated and "cross-core visibility" is
! trivially true through the L2.  Coherence only exists once a line is
! valid in another core's L1.
!
! The mechanism under test (Micro_Arch sec 1.3.4 / 4.1.4.3):
!   * the L2 shadows every L1 tag in per-cpu directory entries;
!   * a store cams ALL cpus' directory entries; the ACK returns to the
!     storing cpu while an INVALIDATE goes to every other cpu whose copy
!     bit is set (sctag_arbctl.v:1896-1916 others_inval_mask,
!     sctag_oqctl.v:723-731 bcast_st_req = all cpus except requester);
!   * the invalidate carries only index+way (no tag): the L1 never
!     compares, it just clears the valid bit of the pointed line
!     (lsu_qctl2.v:1223-1230 dva_svld_e, lsu_dctl.v:2718-2725 snp writes 0);
!   * the SAME broadcast packet invalidates I$ copies too (CPX_IINV,
!     sparc_ifu_invctl.v:322-336) - the cross-core self-modifying-code
!     path.
!
! THREAD_MASK 0xff: all 8 threads of both cores boot (t0..t3 core0,
! t4..t7 core1; global id = {cpuid[2:0],tid[1:0]}).  t0 is the writer,
! t4 the observer; t1-t3/t5-t7 exit immediately through T_GOOD_TRAP.
!
! Passes:
!   P1  core0 store -> core1 cacheable load sees it (basic visibility;
!       the poll loops themselves depend on working invalidation: the
!       first poll fills the L1 line, later polls hit it, so a broken
!       invalidate wedges the poll into the timeout FAIL - the test
!       cannot pass vacuously).
!   P2  stale-line invalidation: t4 pre-reads shared2 into its L1 D$,
!       t0 overwrites it, t4 re-reads and MUST see the new value.
!   P3  cross-core self-modifying code: t4 builds a 4-instruction blob
!       in cacheable DRAM, executes it once (I$ fill), t0 patches the
!       first instruction word with a plain data store, t4 re-executes
!       and MUST observe the patched immediate - proof the I$ copy was
!       invalidated.
!
! Memory layout (DRAM identity window, VA=PA, page 0x00f0000000 4M):
!   0x00f0000000  flag_a    t0 -> t4: V1/VA published
!   0x00f0000040  flag_b    t4 -> t0: shared2 pre-read done (line in L1)
!   0x00f0000080  flag_c    t0 -> t4: shared2 overwritten with VB
!   0x00f00000c0  flag_d    t4 -> t0: P2 observed, blob built+run once
!   0x00f0000100  shared1   P1 visibility value
!   0x00f0000140  shared2   P2 stale-invalidation line
!   0x00f0000180  flag_e    t0 -> t4: blob patched
!   0x00f0010000  blob      4-word executable blob (own region)
! 64-byte object spacing: the invalidation granularity is the 64B line
! quadrant (PA[5:4] sub-block valid bits) - spacing avoids false sharing
! artifacts polluting the verdicts.

#define THREAD_MASK 0xff
	.section .text
	.global main
main:
	! ---- all threads: contexts zeroed (per-thread management regs) --
	mov	0x8, %l1
	stxa	%g0, [%l1] 0x21		! primary context = 0
	mov	0x10, %l1
	stxa	%g0, [%l1] 0x21		! secondary context = 0
	! ---- TTE insertion: per-core TLBs, identical values, benign
	! write-write race among same-core siblings (same entry, same
	! value, last writer wins).  mmu_xlate.s documents the indexed
	! data-access form; the ONLY change here is CP=1 (bit 7) in the
	! DRAM data TTE so the shared lines are actually cacheable -
	! without it the whole diag would be vacuous (see header).
	mov	0x30, %l3
	setx	0x0000fffff0000000, %l4, %l5	! RED-window tag
	stxa	%l5, [%l3] 0x50		! IMMU tag access
	setx	0xe00000fff0000002, %l4, %l6	! V sz=4M PA=0xfff0000000 W
	stxa	%l6, [%g0] 0x55		! ITLB data access, entry 0
	stxa	%l5, [%l3] 0x58		! DMMU tag access
	stxa	%l6, [%g0] 0x5d		! DTLB data access, entry 0
	setx	0x00000000f0000000, %l4, %l5	! DRAM-window tag
	stxa	%l5, [%l3] 0x50
	setx	0xe0000000f0000022, %l4, %l6	! V sz=4M PA=0x00f0000000 W CP=1
					! CP is TTE bit 5, NOT bit 7: the raw
					! data-access format maps [5:4] -> CP/CV
					! (tlu_mmu_dp.v:626); bit 7 is the FORMATTED
					! position (lsu.h:155) after tlu translation.
					! Oracle R11-#1: bit 7 here makes every
					! access non-cacheable and the whole diag
					! vacuous.
	mov	0x8, %l1
	stxa	%l6, [%l1] 0x55		! ITLB entry 1
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d		! DTLB entry 1
	! ---- sun4u-style enablement, constant write (mmu_xlate P1
	! rationale: xor form is X-immune; HPRIV=1 keeps ASI 0x5x legal)
	wrhpr	%g0, 0x4, %hpstate
	! ---- LSU control: IC|DC|IM|DM - FIRST cache-enabled diag ------
	mov	0xf, %g2
	stxa	%g2, [%g0] 0x45
	membar	#Sync

	th_fork(xc_label)
	! (THREAD_MASK covers all 8 threads, so no thread falls through;
	! the expansion's trailing ta T_BAD_TRAP is unreachable.)
xc_label_0:
	ba	t0_body
	 nop
xc_label_4:
	ba	t4_body
	 nop
xc_label_1:
xc_label_2:
xc_label_3:
xc_label_5:
xc_label_6:
xc_label_7:
	ta	0x00			! T_GOOD_TRAP: idle threads report pass

! ===================================================================
! t0 (core0 thread0): the writer.
! ===================================================================
t0_body:
	mov	1, %l7
	! ---- publish V1 (P1) and VA (P2 preload) ----------------------
	set	0x00f0000100, %l0
	setx	0x1111111111111111, %l1, %l2
	stx	%l2, [%l0]		! shared1 = V1
	set	0x00f0000140, %l0
	setx	0xaaaaaaaa00000001, %l1, %l2
	stx	%l2, [%l0]		! shared2 = VA
	membar	#Sync
	mov	1, %l2
	set	0x00f0000000, %l0
	stx	%l2, [%l0]		! flag_a = 1
	membar	#Sync

	mov	2, %l7
	! ---- wait flag_b: t4 has pre-read shared2 into its L1 ---------
	set	0x00f0000040, %l0
	set	0x4000, %l6		! poll timeout bound
t0_poll_b:
	ldx	[%l0], %l3
	cmp	%l3, 1
	be	%xcc, t0_p2
	 nop
	sub	%l6, 1, %l6
	cmp	%l6, 0
	be	%xcc, fail		! timeout: store visibility broken
	 nop
	ba	t0_poll_b
	 nop

t0_p2:
	mov	3, %l7
	! ---- overwrite shared2: must invalidate t4's L1 copy ----------
	set	0x00f0000140, %l0
	setx	0xbbbbbbbb00000002, %l1, %l2
	stx	%l2, [%l0]		! shared2 = VB
	membar	#Sync
	mov	1, %l2
	set	0x00f0000080, %l0
	stx	%l2, [%l0]		! flag_c = 1
	membar	#Sync

	mov	4, %l7
	! ---- wait flag_d: t4 observed P2 and ran the blob once --------
	set	0x00f00000c0, %l0
	set	0x4000, %l6
t0_poll_d:
	ldx	[%l0], %l3
	cmp	%l3, 1
	be	%xcc, t0_p3
	 nop
	sub	%l6, 1, %l6
	cmp	%l6, 0
	be	%xcc, fail
	 nop
	ba	t0_poll_d
	 nop

t0_p3:
	mov	5, %l7
	! ---- patch the blob's first instruction: mov 0x11 -> mov 0x22 -
	set	0x00f0010000, %l0
	set	0xaa102022, %l2		! or %g0,0x22,%l5 encoding
	st	%l2, [%l0]		! 32-bit store over word0
	membar	#Sync
	mov	1, %l2
	set	0x00f0000180, %l0
	stx	%l2, [%l0]		! flag_e = 1
	membar	#Sync
	mov	6, %l7
	ta	0x00			! t0 done

! ===================================================================
! t4 (core1 thread0): the observer.  %l7 step codes are +0x10 so a
! wedge is attributable in the MT trace.
! ===================================================================
t4_body:
	mov	0x11, %l7
	! ---- wait flag_a ----------------------------------------------
	set	0x00f0000000, %l0
	set	0x4000, %l6
t4_poll_a:
	ldx	[%l0], %l3
	cmp	%l3, 1
	be	%xcc, t4_p1
	 nop
	sub	%l6, 1, %l6
	cmp	%l6, 0
	be	%xcc, fail
	 nop
	ba	t4_poll_a
	 nop

t4_p1:
	mov	0x12, %l7
	! ---- P1: core0's store must be visible ------------------------
	set	0x00f0000100, %l0
	ldx	[%l0], %l3
	setx	0x1111111111111111, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop

	mov	0x13, %l7
	! ---- P2 setup: pre-read shared2, filling this core's L1 D$ ----
	set	0x00f0000140, %l0
	ldx	[%l0], %l3
	setx	0xaaaaaaaa00000001, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail		! VA must be there pre-overwrite
	 nop
	! the line is now valid in core1's L1 D$ and shadowed in the L2
	! directory entry for cpu1.
	mov	1, %l2
	set	0x00f0000040, %l0
	stx	%l2, [%l0]		! flag_b = 1
	membar	#Sync

	mov	0x14, %l7
	! ---- wait flag_c: shared2 has been overwritten ----------------
	set	0x00f0000080, %l0
	set	0x4000, %l6
t4_poll_c:
	ldx	[%l0], %l3
	cmp	%l3, 1
	be	%xcc, t4_p2
	 nop
	sub	%l6, 1, %l6
	cmp	%l6, 0
	be	%xcc, fail
	 nop
	ba	t4_poll_c
	 nop

t4_p2:
	mov	0x15, %l7
	! ---- P2: re-read MUST return VB, not the stale VA.  Oracle R11:
	! the invalidation of shared2's line is NOT ordered against the
	! invalidation of flag_c's line (different L2 partitions, no
	! invalidate acks), so a single read here could hit the still-
	! stale line on CORRECT silicon.  Poll the data itself, bounded:
	! a broken invalidation mechanism leaves the line stale FOREVER
	! and the loop times out to FAIL; correct coherence converges as
	! soon as the invalidate lands.  Each iteration either hits the
	! stale L1 copy (pre-invalidate) or misses to the L2 (post-
	! invalidate) - the non-vacuity argument is unchanged.
	set	0x00f0000140, %l0
	setx	0xbbbbbbbb00000002, %l1, %l4
	set	0x4000, %l6
t4_poll_vb:
	ldx	[%l0], %l3
	cmp	%l3, %l4
	be	%xcc, t4_p2_done
	 nop
	sub	%l6, 1, %l6
	cmp	%l6, 0
	be	%xcc, fail		! stale forever: invalidation broken
	 nop
	ba	t4_poll_vb
	 nop
t4_p2_done:

	mov	0x16, %l7
	! ---- P3 setup: build the blob in cacheable DRAM ---------------
	set	0x00f0010000, %l0
	set	0xaa102011, %l2		! or %g0,0x11,%l5 (mov 0x11,%l5)
	st	%l2, [%l0]
	set	0x8143e040, %l2		! membar #Sync
	st	%l2, [%l0+4]
	set	0x81c3e008, %l2		! retl
	st	%l2, [%l0+8]
	set	0x01000000, %l2		! nop
	st	%l2, [%l0+12]
	membar	#Sync
	! ---- execute it once: fills this core's I$ --------------------
	jmpl	%l0, %o7
	 nop
	cmp	%l5, 0x11
	bne	%xcc, fail		! baseline execution must yield 0x11
	 nop
	mov	1, %l2
	set	0x00f00000c0, %l0
	stx	%l2, [%l0]		! flag_d = 1
	membar	#Sync

	mov	0x17, %l7
	! ---- wait flag_e: blob patched by core0 -----------------------
	set	0x00f0000180, %l0
	set	0x4000, %l6
t4_poll_e:
	ldx	[%l0], %l3
	cmp	%l3, 1
	be	%xcc, t4_p3
	 nop
	sub	%l6, 1, %l6
	cmp	%l6, 0
	be	%xcc, fail
	 nop
	ba	t4_poll_e
	 nop

t4_p3:
	mov	0x18, %l7
	! ---- P3: re-execute.  Without the cross-core I$ invalidation
	! the fetch hits the stale I$ line forever and %l5 keeps coming
	! back 0x11.  Same partition-reorder race as P2: one execution
	! could hit stale on correct silicon, so loop bounded - broken
	! invalidation times out, correct coherence converges.
	set	0x00f0010000, %l0
	set	0x4000, %l6
t4_rexec:
	mov	0, %l5			! clobber so a no-op blob can't fake it
	jmpl	%l0, %o7
	 nop
	cmp	%l5, 0x22
	be	%xcc, t4_done
	 nop
	sub	%l6, 1, %l6
	cmp	%l6, 0
	be	%xcc, fail
	 nop
	ba	t4_rexec
	 nop
t4_done:
	mov	0x19, %l7
	ta	0x00			! t4 done

fail:
	ta	0x01			! T_BAD_TRAP
	nop
