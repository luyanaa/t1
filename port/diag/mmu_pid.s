! =====================================================================
! mmu_pid (TODO 5.1, round 6c): the 3-bit partition id - POSITIVE proof.
!
! Established by recon + the v1/v2 failure evidence:
!   - the PID-register write (ASI 0x58 VA 0x80) does NOT trap: it is
!     an LSU-internal ASI, completed locally (lsu_dctl.v:2105-2127,
!     lsu_asi_decode.v:121-160).  The v1/v2 tt-0x5 storms were a RED-
!     mode cascade: after the silent pid switch, instruction fetches
!     at pid!=0 missed the pid-0 ITLB entries (pid match is
!     unconditional, bw_r_tlb.v:854/1548), nested until MAXTL, and
!     trap_to_redmode forced tt 5 at offset 0xa0 (tlu_cl.v:1093-1107,
!     3801-3804).  Partition-id is ENFORCED, not unsupported.
!   - insertion pid is unconditional too: the written tag carries the
!     writing thread's current lsu_pid_state (tlu_mmu_ctl.v:2337-2340)
!     - there is no way to insert a pid!=0 entry while running pid 0.
!   - structural consequence of record: with IM=1 in hyper-lite, code
!     can NEVER execute at pid!=0 (the fill handler's own fetches miss
!     before any fill can exist - chicken-and-egg).  This experiment
!     therefore runs the pid-proof DATA-side with IM=0: instruction
!     fetches bypass the TLB entirely (identity memory), while data
!     accesses stay translated and pid-discriminated.
!
! What is proven exactly (victim VA 0x4600000, context 0):
!   1. entries with the SAME VA in the SAME context inserted at
!      pid 1 (entry 10 -> PA-A) and pid 2 (entry 11 -> PA-B) coexist;
!   2. an access at pid 1 hits the pid-1 entry with exact PA-A data;
!   3. the SAME access VA at pid 2 hits the pid-2 entry with exact
!      DIFFERENT PA-B data - the pid column actively discriminates;
!   4. an access at pid 3 (no entry) misses exactly once (tt 0x68) -
!      the pid column participates in mismatch, not just coexistence;
!   5. back at pid 1 the pid-1 entry still hits exactly.
!
! step codes in %l7: 0x1x pid1, 0x2x pid2, 0x3x pid3-miss, 0x4x pid1
! again.  Control plane is physical-ASI (bypasses translation).
! =====================================================================
#define THREAD_MASK 0x1
	.section .text
	.global main
#define PATCH_SLOT(slotva, handler) \
	setx	0xfffffffff0000000+slotva, %l1, %l0	; \
	setx	handler, %l1, %l2			; \
	setx	0x0000fffff0000000+slotva, %l1, %l3	; \
	sub	%l2, %l3, %l3				; \
	sra	%l3, 2, %l3				; \
	sllx	%l3, 42, %l3				; \
	srlx	%l3, 42, %l3				; \
	sethi	%hi(0x30800000), %l4			; \
	or	%l4, %l3, %l4				; \
	st	%l4, [%l0]				; \
	membar	#Sync
main:
	ta	0x2e
	nop
	cmp	%o1, 0
	bne	%xcc, idle_exit
	 nop
	mov	0x8, %l1
	stxa	%g0, [%l1] 0x21		! primary context = 0
	mov	0x10, %l1
	stxa	%g0, [%l1] 0x21		! secondary context = 0
	mov	0x30, %l3
	setx	0x0000fffff0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe00000fff0000002, %l4, %l6
	stxa	%l6, [%g0] 0x55		! ITLB entry 0 RED (unused with IM=0,
	stxa	%l5, [%l3] 0x58		!  kept for hygiene)
	stxa	%l6, [%g0] 0x5d		! DTLB entry 0 RED
	setx	0x00000000f0000000, %l4, %l5
	stxa	%l5, [%l3] 0x58
	setx	0xe0000000f0000002, %l4, %l6
	mov	0x8, %l1
	stxa	%l6, [%l1] 0x5d		! DTLB entry 1 DRAM identity (pid 0)
	wrhpr	%g0, 0x4, %hpstate	! HPRIV=1 ENB=0 (hyper-lite)
	mov	0x8, %g2
	stxa	%g2, [%g0] 0x45		! LSU CR: DM only - IM=0 so fetches
					! bypass the TLB and the pid chicken-and-
					! egg never engages (see header)
	membar	#Sync
	PATCH_SLOT(0x0d00, pidmiss_hdlr)	! tt 0x68 fast_dmmu_miss
	! preload goldens + zero the count (physical ASI, translation-free)
	set	0x00f0120000, %l0
	setx	0x9d1d0000000000a1, %l1, %l2
	stxa	%l2, [%l0] 0x14		! PA-A: pid1 victim golden
	set	0x00f0122000, %l0
	setx	0x9d1d0000000000b2, %l1, %l2
	stxa	%l2, [%l0] 0x14		! PA-B: pid2 victim golden
	set	0x00f0020008, %l0
	stxa	%g0, [%l0] 0x14		! zero miss count
	membar	#Sync
	! insert victim entries: SAME VA 0x4600000, SAME context 0,
	! entry 10 written at pid 1 -> PA-A, entry 11 at pid 2 -> PA-B.
	! The written tag inherits the writing pid unconditionally
	! (tlu_mmu_ctl.v:2337-2340).
	mov	0x80, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x58		! write pid = 1
	membar	#Sync
	mov	0x30, %l3
	setx	0x0000000004600000, %l4, %l5
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f0120002, %l4, %l6	! V 8K PA-A W
	mov	0x50, %l1
	stxa	%l6, [%l1] 0x5d		! entry 10 (carries pid 1)
	mov	0x80, %l0
	mov	2, %l2
	stxa	%l2, [%l0] 0x58		! write pid = 2
	membar	#Sync
	mov	0x30, %l3
	setx	0x0000000004600000, %l4, %l5
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f0122002, %l4, %l6	! V 8K PA-B W
	mov	0x58, %l1
	stxa	%l6, [%l1] 0x5d		! entry 11 (carries pid 2)
	membar	#Sync
	! ---- phase 1: access at pid=1 -> PA-A data --------------------
	mov	0x80, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x58		! access pid = 1
	membar	#Sync
	mov	0x11, %l7
	set	0x4600000, %l0
	ldx	[%l0], %l3
	nop
	mov	0x12, %l7
	setx	0x9d1d0000000000a1, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	! ---- phase 2: SAME access VA at pid=2 -> PA-B data ------------
	mov	0x80, %l0
	mov	2, %l2
	stxa	%l2, [%l0] 0x58		! access pid = 2
	membar	#Sync
	mov	0x21, %l7
	set	0x4600000, %l0
	ldx	[%l0], %l3
	nop
	mov	0x22, %l7
	setx	0x9d1d0000000000b2, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	! ---- phase 3: access at pid=3 misses exactly once -------------
	mov	0x80, %l0
	mov	3, %l2
	stxa	%l2, [%l0] 0x58		! access pid = 3: no entry
	membar	#Sync
	mov	0x31, %l7
	set	0x4600000, %l0
	ldx	[%l0], %l3
	nop
	mov	0x32, %l7
	! ---- phase 4: back to pid=1, exact data + exactly 1 miss ------
	mov	0x80, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x58		! access pid = 1 again
	membar	#Sync
	mov	0x41, %l7
	set	0x4600000, %l0
	ldx	[%l0], %l3
	nop
	mov	0x42, %l7
	setx	0x9d1d0000000000a1, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	mov	0x43, %l7
	set	0x00f0020008, %l0
	ldxa	[%l0] 0x14, %l5		! physical count read: pid-independent
	cmp	%l5, 1		! exactly one miss: the pid=3 access
	bne	%xcc, fail
	 nop
	mov	0x80, %l0
	mov	%g0, %l2
	stxa	%l2, [%l0] 0x58		! restore pid 0: the shim's verdict
	membar	#Sync			! machinery runs translated accesses
					! against pid-0 identity entries
	ta	0			! pass
	 nop

! pidmiss_hdlr: count in DRAM + fill-and-retry the original mapping.
! The fill inherits the faulting thread's CURRENT pid - exactly the
! pid the faulting access used - so the fill matches architecturally.
	.global pidmiss_hdlr
pidmiss_hdlr:
	set	0x00f0020008, %g2
	ldxa	[%g2] 0x14, %g3
	add	%g3, 1, %g3
	stxa	%g3, [%g2] 0x14
	setx	0x80000000f0120002, %g1, %g4	! V 8K PA-A W (original)
	mov	0x78, %g5			! entry 15
	stxa	%g4, [%g5] 0x5d
	retry
	nop
! ----------------------------------------------------------------
fail:
	set	0x00f0020020, %l0
	stxa	%l7, [%l0] 0x14		! physical: pid-independent verdict
	membar	#Sync
	mov	0x80, %l0
	mov	%g0, %l2
	stxa	%l2, [%l0] 0x58		! restore pid 0 for the shim
	membar	#Sync
	ta	1
	 nop
idle_exit:
	ta	0
	 nop
