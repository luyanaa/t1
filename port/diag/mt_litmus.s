! =====================================================================
! Four-thread memory-ordering litmus through the real L2 (roadmap D, R9).
!
! Nothing in the port has ever shared a data word between threads:
! mt_mem/mt_uncached use private lines, atomic_l2 is single-thread.
! T1 is fixed-TSO (tlu_tdp.v:3605 ties PSTATE.MM to 0), MEMBAR is a
! per-thread full drain decoded only when the mask carries
! #StoreLoad/#MemIssue/#Sync (sparc_ifu_dec.v:1392-1398,
! lsu_dctl.v:3809-3859), there is NO cross-thread STB forwarding
! (stb_cam is thread-qualified - stb_rwctl.v:802, bw_r_scm.v:296-334),
! and with the D$ disabled every load is an L2 round-trip.  So
! cross-thread visibility is exactly: per-thread in-order STB issue
! (TSO store-store order - lsu_stb_ctl.v:366-372) -> L2 -> peer load.
! That is what this diag orders and checks, for the first time.
!
! Phases (all threads, rolling step codes in %l7, per-thread failing
! step stored to 0x00f0020000+tid*4 on trap):
!   B0  start-alignment barrier: the bench releases threads 16 cycles
!       apart (tb_diag.v THREAD_GAP); without alignment the ordering
!       windows barely overlap.  One-shot sum barrier: 4 arrival slots
!       written once each, spin until they add to 4 - no reset needed.
!   M   CAS-mutex correctness: K=4 rounds of acquire(casa 0->1 retry) /
!       plain load-increment-store of a shared counter / release
!       (casa 1->0, the owned old value must come back).  Release is
!       atomic so the lock word stays atomic-only: the scoreboard never
!       records atomic stores, and a plain-store record stale against
!       a CAS write would false-fail a write-back (R8 hygiene rule).
!       Mutual exclusion proven by exact count after B1; the plain
!       counter increment inside the CS is itself a TSO store-store
!       ordering test (counter store must be visible before the
!       release for the next owner's read to be correct).
!   M2  lock-free CAS-retry fetch-add on a second counter, K2=4 rounds
!       per thread - atomicity under maximal contention: all four
!       threads hammer one xword with no mutex at all.
!   B1  barrier, then EVERY thread verifies both counters exact
!       (4*K each) - cross-thread visibility of the final values in
!       all four threads, not just one.
!   SB  store-buffer litmus, R=8 rounds, two independent pairs in
!       parallel (0<->1 on xa/ya, 2<->3 on xa2/ya2):
!         X-side: stx xa[r]=1; membar 0x02; ldx ya[r]
!         Y-side: stx ya[r]=1; membar 0x02; ldx xa[r]
!       Fresh zero slots per round (no reset traffic).  Proof
!       obligation: with the fence, both loads returning 0 is
!       architecturally impossible - the membar drains the store to
!       the L2 before the load issues, both stores complete in some
!       order, and the later-completing side's load must then observe
!       the earlier store.  Each thread records per-round observe bits
!       into a mask; the X-side of each pair validates
!       (maskX|maskY) == 0xff - every round at least one side saw the
!       peer's store.  This is the first real ordering check of the
!       MEMBAR drain path (mt_mem only used it as a private-line
!       flush).  #StoreLoad (0x02) is the precise TSO ordering point;
!       any decoded mask drains the same way in this implementation.
!   PC  producer/consumer publish ordering, Rp=6 rounds, T0->T1 and
!       T2->T3: producer stores data[r]=magic+r then flag[r]=r with NO
!       membar - TSO store-store order must publish data before the
!       flag; consumer spins on flag[r]==r then checks data[r]
!       exactly.  A peek-ahead failure means stores became visible
!       out of order.
!
! Cost note: every load/store here is an L2 round-trip (D$ disabled),
! so iteration counts are small on purpose; the verdict is exactness,
! not stress volume.
!
! Scoreboard hygiene: lock/counter2 are atomic-only xwords, everything
! else plain-only; no word is ever written by both kinds, so a
! write-back can never false-fail the SCB (atomic stores unrecorded,
! plain stores recorded last-wins per word - cmp_top_env.v scb_record).
! =====================================================================
#define THREAD_MASK 0xf
	.section .text
	.global main
main:
	th_fork(mt_label)
	ta	0x01			! TID outside THREAD_MASK

mt_label_0:
	mov	0, %l6
	ba	start_common
	 nop
mt_label_1:
	mov	1, %l6
	ba	start_common
	 nop
mt_label_2:
	mov	2, %l6
	ba	start_common
	 nop
mt_label_3:
	mov	3, %l6
	ba	start_common
	 nop

! ---------------------------------------------------------------------
! common start: B0 barrier, mutex phase, fetch-add phase, B1, verify
! %l6 = tid (per-thread, constant), %l7 = rolling step code
! ---------------------------------------------------------------------
start_common:
	! ============ B0: start-alignment barrier ============
	mov	1, %l7
	set	bar0, %g2
	sll	%l6, 3, %l0
	add	%g2, %l0, %l0
	mov	1, %l1
	stx	%l1, [%l0]		! arrive (plain store, slot written once)
1:	ldx	[%g2], %l0
	ldx	[%g2+8], %l1
	ldx	[%g2+16], %l2
	ldx	[%g2+24], %l3
	add	%l0, %l1, %l0
	add	%l2, %l3, %l2
	add	%l0, %l2, %l0
	cmp	%l0, 4			! all four arrived exactly once
	bne	1b
	 nop

	! ============ Phase M: CAS mutex, K=4 rounds ============
	mov	4, %l5
	set	lock, %g3
	set	counter, %g4
m_round:
	mov	2, %l7			! step: acquire
m_acq:
	mov	0, %l1			! cmp = 0 (free)
	add	%l6, 1, %l2		! swap = tid+1 (thread-distinct)
	casa	[%g3] 0x80, %l1, %l2
	cmp	%l2, 0
	bne	m_acq
	 nop
	mov	3, %l7			! step: critical section
	ldx	[%g4], %l0
	add	%l0, 1, %l0
	stx	%l0, [%g4]
	mov	4, %l7			! step: release
	add	%l6, 1, %l1		! cmp = tid+1 (we own it)
	mov	0, %l2			! swap = 0 (free)
	casa	[%g3] 0x80, %l1, %l2
	add	%l6, 1, %l3		! the owned value must come back
	cmp	%l2, %l3
	bne	bad4
	 nop
	deccc	%l5
	bne	m_round
	 nop

	! ============ Phase M2: lock-free fetch-add, K2=4 rounds ========
	mov	4, %l5
	set	counter2, %g4
m2_round:
	mov	5, %l7			! step: fetch-add
	ldx	[%g4], %l0		! seed compare value
m2_retry:
	add	%l0, 1, %l1
	casxa	[%g4] 0x80, %l0, %l1
	cmp	%l1, %l0		! success iff returned old == cmp
	bne	m2_retry
	 mov	%l1, %l0		! retry with observed value
	deccc	%l5
	bne	m2_round
	 nop

	! ============ B1: barrier ============
	mov	6, %l7
	set	bar1, %g2
	sll	%l6, 3, %l0
	add	%g2, %l0, %l0
	mov	1, %l1
	stx	%l1, [%l0]
2:	ldx	[%g2], %l0
	ldx	[%g2+8], %l1
	ldx	[%g2+16], %l2
	ldx	[%g2+24], %l3
	add	%l0, %l1, %l0
	add	%l2, %l3, %l2
	add	%l0, %l2, %l0
	cmp	%l0, 4
	bne	2b
	 nop

	! ============ verify exact counts in every thread ===============
	mov	7, %l7			! step: counter check
	set	counter, %g4
	ldx	[%g4], %l0
	cmp	%l0, 16			! 4 threads x K=4
	bne	bad
	 nop
	mov	8, %l7			! step: counter2 check
	set	counter2, %g4
	ldx	[%g4], %l0
	cmp	%l0, 16			! 4 threads x K2=4
	bne	bad
	 nop

	! ============ Phase SB: store-buffer litmus ====================
	! X-sides validate, Y-sides don't.  %g5 = own store array,
	! %g6 = peer store array (read back), %o2 = validator flag.
	cmp	%l6, 0
	be	sb_x01
	 nop
	cmp	%l6, 1
	be	sb_y01
	 nop
	cmp	%l6, 2
	be	sb_x23
	 nop
	ba	sb_y23
	 nop

sb_x01:
	set	xa, %g5
	set	ya, %g6
	mov	1, %o2
	ba	sb_body
	 nop
sb_y01:
	set	ya, %g5
	set	xa, %g6
	mov	0, %o2
	ba	sb_body
	 nop
sb_x23:
	set	xa2, %g5
	set	ya2, %g6
	mov	1, %o2
	ba	sb_body
	 nop
sb_y23:
	set	ya2, %g5
	set	xa2, %g6
	mov	0, %o2
	ba	sb_body
	 nop

sb_body:
	mov	10, %l7			! step: SB rounds
	mov	8, %l5			! R rounds
	mov	0, %l2			! r = 0..7
	mov	0, %l3			! observe-mask accumulator
sb_loop:
	sll	%l2, 3, %l0
	add	%g5, %l0, %l1
	mov	1, %l4
	stx	%l4, [%l1]		! publish own store xa/ya[r] = 1
	membar	0x02			! #StoreLoad: drain before reading peer
	add	%g6, %l0, %l1
	ldx	[%l1], %l4		! observe peer store
	sll	%l3, 1, %l3
	cmp	%l4, 0
	be	3f
	 nop
	or	%l3, 1, %l3		! bit: peer store observed
3:	add	%l2, 1, %l2
	deccc	%l5
	bne	sb_loop
	 nop

	! publish own mask then own ready flag (TSO store-store order
	! is itself part of what this diag relies on and checks)
	mov	11, %l7			! step: mask publish
	set	mask, %l0
	sll	%l6, 3, %l1
	add	%l0, %l1, %l0
	stx	%l3, [%l0]
	set	mready, %l0
	add	%l0, %l1, %l0
	mov	1, %l1
	stx	%l1, [%l0]

	cmp	%o2, 0			! Y-sides are done with SB
	be	pc_role
	 nop

	! validator: spin peer ready, then every round must have had at
	! least one observer in the pair: (maskX | maskY) == 0xff
	mov	12, %l7			! step: SB validation spin
	sll	%l6, 3, %l1
	add	%l1, 8, %l1		! peer slot offset (validators even)
4:	set	mready, %l0
	add	%l0, %l1, %l0
	ldx	[%l0], %l2
	cmp	%l2, 0
	be	4b
	 nop
	mov	13, %l7			! step: SB validation check
	set	mask, %l0
	add	%l0, %l1, %l0
	ldx	[%l0], %l2		! peer mask
	or	%l3, %l2, %l2
	cmp	%l2, 0xff
	bne	bad
	 nop

	! ============ Phase PC: producer/consumer publish order =========
pc_role:
	cmp	%l6, 0
	be	pc_prod1
	 nop
	cmp	%l6, 1
	be	pc_cons1
	 nop
	cmp	%l6, 2
	be	pc_prod2
	 nop
	ba	pc_cons2
	 nop

pc_prod1:
	set	data1, %g5
	set	flag1, %g6
	ba	pc_prod
	 nop
pc_prod2:
	set	data2, %g5
	set	flag2, %g6
	ba	pc_prod
	 nop
pc_cons1:
	set	data1, %g5
	set	flag1, %g6
	ba	pc_cons
	 nop
pc_cons2:
	set	data2, %g5
	set	flag2, %g6
	ba	pc_cons
	 nop

pc_prod:
	mov	20, %l7			! step: produce
	mov	6, %l5			! Rp rounds
	mov	1, %l2			! r = 1..6 (flag values nonzero)
pc_ploop:
	sll	%l2, 3, %l0
	add	%l0, -8, %l0		! (r-1)*8
	setx	0x5a5a5a5a00000000, %l4, %l3
	add	%l3, %l2, %l3		! magic + r
	add	%g5, %l0, %l1
	stx	%l3, [%l1]		! data[r] first
	add	%g6, %l0, %l1
	stx	%l2, [%l1]		! flag[r] = r publishes it
	add	%l2, 1, %l2
	deccc	%l5
	bne	pc_ploop
	 nop
	ba	fin
	 nop

pc_cons:
	mov	6, %l5
	mov	1, %l2
pc_cloop:
	mov	21, %l7			! step: spin flag[r]
	sll	%l2, 3, %l0
	add	%l0, -8, %l0
	add	%g6, %l0, %l1
5:	ldx	[%l1], %l3
	cmp	%l3, %l2
	bne	5b
	 nop
	mov	22, %l7			! step: check data[r]
	add	%g5, %l0, %l1
	ldx	[%l1], %l3
	setx	0x5a5a5a5a00000000, %o3, %o4
	add	%o4, %l2, %o4
	cmp	%l3, %o4
	bne	bad
	 nop
	add	%l2, 1, %l2
	deccc	%l5
	bne	pc_cloop
	 nop

fin:
	ta	0x00
	 nop

	! release-failure autopsy (step 4): the returned old value and a
	! fresh non-atomic re-read of the lock go to the print window -
	! addresses past 0x00f0020000 sign-extend into the IOB verdict
	! page where every observed store prints with data (boot window
	! is beyond all shim text, so the shadow writes corrupt nothing
	! executable - same argument as the verdict word itself).
bad4:	set	0x00f0020020, %o1
	stx	%l2, [%o1]		! what the release CAS actually returned
	set	lock, %o2
	ldx	[%o2], %l0		! non-atomic re-read of the lock line
	set	0x00f0020028, %o1
	stx	%l0, [%o1]
	mov	4, %l7
	ba	bad_common
	 nop

bad:
bad_common:
	set	0x00f0020000, %o1
	sll	%l6, 2, %o2
	add	%o1, %o2, %o1
	st	%l7, [%o1]		! failing step, per-thread slot
	ta	0x01
	 nop

! ---------------------------------------------------------------------
! Shared litmus state.  Line placement is deliberate: xa/ya (and
! xa2/ya2) are on DIFFERENT lines so the SB load of the peer's word is
! not serialized behind the own-line store at the L2 - the reordering
! under test happens core-side.  Atomic-only words (lock, counter2)
! share line 0 with the plain counter: write-back safety is per-word.
! ---------------------------------------------------------------------
	.align 8
	.section .drambuf,"aw",@progbits
	.balign 64
	.global lock
lock:	.xword	0x000000005a5a5a5a	! upper word = the atomic-only lock;
					! lower word = never-written sentinel:
					! a wrong-half CAS return extraction
					! reads 0x5a5a5a5a, a dropped rd
					! writeback leaves the pre-set 0
	.global counter
counter:.xword	0			! plain-only (inside CS)
	.global counter2
counter2:.xword	0			! atomic-only (casxa fetch-add)
	.balign 64
bar0:	.xword	0, 0, 0, 0		! one-shot arrival slots
bar1:	.xword	0, 0, 0, 0
	.balign 64
xa:	.xword	0, 0, 0, 0, 0, 0, 0, 0
	.balign 64
ya:	.xword	0, 0, 0, 0, 0, 0, 0, 0
	.balign 64
xa2:	.xword	0, 0, 0, 0, 0, 0, 0, 0
	.balign 64
ya2:	.xword	0, 0, 0, 0, 0, 0, 0, 0
	.balign 64
data1:	.xword	0, 0, 0, 0, 0, 0, 0, 0
	.balign 64
flag1:	.xword	0, 0, 0, 0, 0, 0, 0, 0
	.balign 64
data2:	.xword	0, 0, 0, 0, 0, 0, 0, 0
	.balign 64
flag2:	.xword	0, 0, 0, 0, 0, 0, 0, 0
	.balign 64
mask:	.xword	0, 0, 0, 0		! per-thread SB observe masks
mready:	.xword	0, 0, 0, 0		! per-thread mask-ready flags
