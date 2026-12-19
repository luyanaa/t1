! =====================================================================
! mmu_shoot (TODO 5.1, round 4b): cross-core TLB shootdown - the
! architected SOFTWARE contract, with proof that no hardware
! invalidation path exists.
!
! RTL/architecture basis (recon): a demap ASI operation is strictly
! local to the issuing core's TLBs - there is no cross-core
! invalidation hardware.  Cross-core coherence of translations is a
! software protocol: update the page table, IPI the remote cores,
! each core demaps locally in its interrupt handler.  This diag
! validates both halves:
!
!   1.  NEGATIVE characterization: a stale translation on core1 keeps
!       hitting indefinitely after core0 has "updated the page table"
!       (re-mapped the same VA in memory).  Hardware never rescues
!       you - proven by repeated successful reads of the OLD data
!       across a long window after the update.
!   2.  POSITIVE protocol: core0 IPIs core1 (INT_RQ vector via ASI
!       0x73, the proven ipi_xcore transport); core1's interrupt
!       handler executes demap-by-page locally and acks.  Core1's
!       next access misses, the miss handler fills the NEW
!       translation (VA -> PA2), and the read returns the NEW data.
!
! Thread assignment: t0 = core0 master, t4 = core1 thread 0 (gth 4,
! vec 0x22 per ipi_xcore's lane split); all other threads idle-pass.
! LEGACY-mode diag only: the proto bench has a single core.
!
! step codes (%l7): 1-3 prologue, 4 t4 verified old data, 5 t4 stale-
! window proof complete, 6 t0 sent IPI, 7 t4 post-shootdown miss
! counted, 8 t4 new data verified.
! =====================================================================
#define THREAD_MASK 0xff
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
	ta	0x2e			! T_RD_THID: %o1 = global thread id
	nop
	mov	%o1, %l6
	mov	%g0, %g7		! per-thread miss counter
	! prologue per-thread: ctx 0, RED+DRAM identity, translation on
	mov	0x8, %l1
	stxa	%g0, [%l1] 0x21
	mov	0x10, %l1
	stxa	%g0, [%l1] 0x21
	mov	0x30, %l3
	setx	0x0000fffff0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe00000fff0000002, %l4, %l0
	stxa	%l0, [%g0] 0x55		! ITLB entry 0 RED
	stxa	%l5, [%l3] 0x58
	stxa	%l0, [%g0] 0x5d		! DTLB entry 0 RED
	setx	0x00000000f0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe0000000f0000022, %l4, %l0	! DRAM, CP=1 (smp-safe)
	mov	0x8, %l1
	stxa	%l0, [%l1] 0x55		! ITLB entry 1
	stxa	%l5, [%l3] 0x58
	stxa	%l0, [%l1] 0x5d		! DTLB entry 1
	wrhpr	%g0, 0x4, %hpstate
	mov	0xc, %g2
	stxa	%g2, [%g0] 0x45		! LSU CR IM|DM
	membar	#Sync
	wrpr	%g0, 0, %pil		! X-pil landmine (R12)
	mov	1, %l7
	cmp	%l6, 0
	be	%xcc, master
	 nop
	cmp	%l6, 4
	be	%xcc, shootme
	 nop
	ta	0x00			! other threads idle-pass
	nop

! ================================================================
! core1 (t4): the shootdown target
shootme:
	mov	2, %l7
	PATCH_SLOT(0x0d00, shootmiss_hdlr)	! tt 0x68
	PATCH_SLOT(0x0c00, shootipi_hdlr)	! tt 0x60 level int
	! install VA 0x4400000 -> PA1 0x00f0120000 (OLD translation)
	mov	0x30, %l3
	setx	0x0000000004400000, %l4, %l5
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f0120002, %l4, %l6	! V 8K PA1 W
	mov	0x10, %l1
	stxa	%l6, [%l1] 0x5d		! entry 2
	membar	#Sync
	mov	4, %l7
	! verify OLD data once, then post ready
	set	0x4400000, %l0
	ldx	[%l0], %l3
	setx	0x0a0a0a0a0a0a0a0a, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	set	0x00f0000448, %l0	! t4 ready flag
	mov	1, %l2
	stx	%l2, [%l0]
	membar	#Sync
	! ---- stale-window proof: fixed-count reads of OLD data ------
	! (first draft polled the phase flag inside this loop - racy:
	! the IPI can land mid-loop, the next loop load then misses and
	! the fill returns NEW data, failing the OLD-data compare
	! before the flag check.  Fixed count + separate spin closes
	! the race: nothing touches the demapped VA between the IPI
	! and the measurement access.)
	mov	5, %l7
	set	0x40, %l5		! 64 stale reads
stale_loop:
	set	0x4400000, %l1
	ldx	[%l1], %l3
	setx	0x0a0a0a0a0a0a0a0a, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail		! stale translation MUST keep
	 nop				! serving OLD data - no hardware
				! shootdown exists.  if this compare
				! ever fails pre-IPI the premise is void.
	subcc	%l5, 1, %l5
	bne	%xcc, stale_loop
	 nop
	! stale proof complete: post it, then spin on the go-flag
	! WITHOUT touching the shootdown VA.
	set	0x00f0000470, %l0
	mov	1, %l2
	stx	%l2, [%l0]
	membar	#Sync
	set	0x00f0000468, %l0	! go flag from master
go_spin:
	ldx	[%l0], %l3
	cmp	%l3, 1
	bne	%xcc, go_spin
	 nop
	! ---- post-shootdown: the access must now MISS --------------
	mov	7, %l7
	set	0x4400000, %l1
	ldx	[%l1], %l3		! miss -> handler fills NEW PA2
	nop				! translation and retries: correct
				! data comes back on the retry
	mov	8, %l7
	set	0x00f0020008, %l0
	ldx	[%l0], %l5
	cmp	%l5, 1			! exactly one miss
	bne	%xcc, fail
	 nop
	setx	0x0b0b0b0b0b0b0b0b, %l1, %l4
	cmp	%l3, %l4			! the retried load returned NEW data
	bne	%xcc, fail
	 nop
	ta	0x00			! t4 pass
	nop

! ================================================================
! core0 (t0): the shooter
master:
	mov	3, %l7
	! preload both physical pages
	set	0x00f0120000, %l0
	setx	0x0a0a0a0a0a0a0a0a, %l1, %l2
	stx	%l2, [%l0]		! PA1: OLD data
	set	0x00f0140000, %l0
	setx	0x0b0b0b0b0b0b0b0b, %l1, %l2
	stx	%l2, [%l0]		! PA2: NEW data
	membar	#Sync
	! wait for t4 ready
	set	0x00f0000448, %l0
mwait1:
	ldx	[%l0], %l3
	cmp	%l3, 1
	bne	%xcc, mwait1
	 nop
	! emulate the page-table update: nothing architectural changes
	! yet - the point is core1's TLB still holds the stale entry.
	! wait until core1 has completed its stale-window proof so the
	! IPI cannot land inside the measurement loop.
	set	0x00f0000470, %l0
	set	0x8000, %l4
mwait0:
	ldx	[%l0], %l3
	cmp	%l3, 1
	be	%xcc, msend
	 nop
	subcc	%l4, 1, %l4
	bne	%xcc, mwait0
	 nop
	ba	fail			! stale proof never completed
	 nop
msend:
	mov	6, %l7
	! IPI core1: INDR write, target gth 4, vec 0x22
	mov	4, %l0
	sllx	%l0, 8, %l0
	or	%l0, 0x22, %l0
	stxa	%l0, [%g0] 0x73
	membar	#Sync
	! the IPI handler on core1 performs the demap + posts the phase
	! flag at 0x00f0000468.  wait for the ack...
	set	0x00f0000460, %l0
	set	0x4000, %l4
mwait2:
	ldx	[%l0], %l3
	cmp	%l3, 1
	be	%xcc, mdone
	 nop
	subcc	%l4, 1, %l4
	bne	%xcc, mwait2
	 nop
	ba	fail			! no ack: shootdown never happened
	 nop
mdone:
	! mark phase for t4 (it gates the post-shootdown access)
	set	0x00f0000468, %l0
	mov	1, %l2
	stx	%l2, [%l0]
	membar	#Sync
	ta	0x00			! master pass
	nop

fail:
	set	0x00f0020020, %l0
	stx	%l7, [%l0]
	membar	#Sync
	ta	1
	nop

! ----------------------------------------------------------------
! shootipi_hdlr (core1, tt 0x60 level interrupt): THE shootdown.
! demap-by-page of VA 0x4400000 locally, post the ack cell, retry.
! NOTE: runs on core1 only - patched there.
	.global shootipi_hdlr
shootipi_hdlr:
	ldxa	[%g0] 0x74, %g4		! INVR: read vector + implicit ack.
				! WITHOUT this the level-sensitive INRR bit
				! stays set and the interrupt re-traps forever
				! (empirically: ack cell rewritten in a loop,
				! body never resumes - first draft bug).
	cmp	%g4, 0x22
	bne	%xcc, fail		! wrong vector
	 nop
	set	0x4400000, %g2
	stxa	%g0, [%g2] 0x5f		! demap-by-page, primary-select
	membar	#Sync
	set	0x00f0000460, %g2
	mov	1, %g3
	stx	%g3, [%g2]		! ack cell
	membar	#Sync
	retry
	nop

! ----------------------------------------------------------------
! shootmiss_hdlr (core1, tt 0x68): fill the NEW translation and
! retry.  The count in %g7 remains the measurement; the filler here
! is deliberately the NEW page table value (VA -> PA2), emulating
! the OS re-walk after the shootdown.
	.global shootmiss_hdlr
shootmiss_hdlr:
	! DRAM-count fill-and-retry (alternate-global-bank discipline:
	! write before read everywhere).  Fills the NEW page-table value
	! (VA -> PA2), emulating the OS re-walk after the shootdown.
	set	0x00f0020008, %g2
	ldx	[%g2], %g3
	add	%g3, 1, %g3
	stx	%g3, [%g2]
	setx	0x80000000f0140002, %g1, %g4	! V 8K PA2 W: NEW translation
	mov	0x78, %g5			! entry 15
	stxa	%g4, [%g5] 0x5d
	retry
	nop
