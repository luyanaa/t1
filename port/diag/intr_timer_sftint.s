! intr_timer_sftint.s - R12: timer, software and mondo-queue interrupts.
!
! The first diag in this port in which a hardware interrupt actually
! FIRES.  Every earlier diag either never enabled interrupt delivery or
! ran with it architecturally impossible: after boot_main all threads
! are in hypervisor mode (hpstate = ENB|PRIV), and in that mode the IFU
! masks ALL supervisor-class interrupts - softint levels, tick/stick
! compare and mondo-queue traps alike (sparc_ifu_fcl.v:2362-2377
! supv_int_en = (~priv|~enb) & ie & thr_active; only the hypv hwint
! class survives).  tlu_multi_intl_00's log proves the consequence:
! the thread arms %tick_cmpr, spins, and walks straight past its wait
! loop without ever fetching slot 0x4e - a vacuous pass, documented
! as such in the R12 round notes.
!
! Delivery requires all of:
!   * mode:  hypervisor-lite hpstate = PRIV=1,ENB=0 (the R10/R11-proven
!            constant wrhpr 0x4): supervisor-class interrupts unmask,
!            hypervisor ASIs stay legal, and traps keep vectoring
!            through the patched shim table.  The +0x4000-at-TL>0 rule
!            is harmless here: handlers are fault-free and never nest.
!   * %pil:  the shim never initialises it and true_pil is X in this
!            build (dffe_s_por0, POR-init only under RTL_ANY_POR_INIT);
!            an X pil makes sftint_id > pil X and nothing can fire.
!            Written explicitly in this diag - NOT in the shim, so no
!            frozen baseline moves.
!   * int_dis: bit 63 of %tick_cmpr must be 0 - POR re-arms it to 1
!            (tlu_tdp.v:1853-1858).
!   * IE:    already 1 after boot (pstate 0x16) and exercised as a
!            negative gate in P1b.
!
! The vectors under test (tlu_tcl.v:2023-2026, tlu_tdp.v:1333-1370):
!   tick_cmpr match -> softint bit 0 -> folded into level 14 -> tt 0x4e
!   softint bit N (1..13) -> level N -> tt 0x40+N
!   cpu mondo queue head != tail -> tt 0x7c (level-sensitive compare,
!   tlu_hyperv.v:3283-3300; highest-priority supervisor interrupt)
!
! Handler correctness is proven by REACHABILITY, not by in-handler
! ttype reads: only the expected slot is patched for each phase.  A
! wrong vector lands in the shim's unhandled-slot FAIL path; a spurious
! second firing lands in the patched handler and the counter check
! catches it.  (rdpr %tt exists but would only confirm what the trap
! vector itself already proves.)
!
! THREAD_MASK 0x1: single thread, single core (per-thread registers;
! cross-thread/cross-core IPI via ASI 0x73 is the R13 lane).  Trap
! slots are patched at runtime with the R10 ba,a displacement helper.
!
! Passes (step codes in %l7):
!   P1   tick_cmpr fires exactly once at tt 0x4e, softint bit0 observed
!        set inside the handler.  Non-vacuous by construction: the pass
!        check reads a DRAM counter only the handler increments, so a
!        masked or missing interrupt wedges into the timeout FAIL.
!   P1b  IE gate: same arm with PSTATE.IE=0 - no delivery; re-enabling
!        IE delivers the STICKY pending level-14 without re-arming.
!   P1c  PIL gate: arm with %pil=14 - no delivery; dropping to 13
!        delivers (sftint_id > pil, tlu_tcl.v:5212/5233-5236).
!   P2   self softint: wr %set_softint bit1 with %pil=15 - no delivery;
!        drop %pil to 0 - tt 0x41 fires exactly once; handler clears.
!   P4   local mondo-queue trap: cpu-mondo head != tail raises tt 0x7c;
!        the handler restores head==tail and the trap must NOT recur.
!        This is the LOCAL queue-compare path only: no external device
!        mondo exists in this port (IOB/JBI uncompiled).
!
! Scratch memory (DRAM identity window VA=PA, inside the 4M TTE at
! 0x00f0000000; counters only the handlers increment):
!   0x00f0000300  tick_count   level-14 handler counter
!   0x00f0000308  tick_sftint  %softint value recorded at handler entry
!   0x00f0000310  sft_count    level-1 handler counter
!   0x00f0000318  mondo_count  0x7c handler counter

#define THREAD_MASK 0x1
	.section .text
	.global main
main:
	mov	1, %l7
	! ---- zero the primary/secondary context registers (R10 pattern)
	mov	0x8, %l1
	stxa	%g0, [%l1] 0x21		! primary context = 0
	mov	0x10, %l1
	stxa	%g0, [%l1] 0x21		! secondary context = 0

	! ---- RED-window identity entries (fetch must keep translating)
	mov	2, %l7
	mov	0x30, %l3
	setx	0x0000fffff0000000, %l4, %l5	! tag: VA 4M base, ctx 0
	stxa	%l5, [%l3] 0x50		! IMMU tag access
	setx	0xe00000fff0000002, %l4, %l6	! V sz=4M PA=0xfff0000000 W
	stxa	%l6, [%g0] 0x55		! ITLB data access, entry 0
	stxa	%l5, [%l3] 0x58		! DMMU tag access
	stxa	%l6, [%g0] 0x5d		! DTLB data access, entry 0
	! ---- DRAM-window entries for the scratch counters -------------
	setx	0x00000000f0000000, %l4, %l5	! DRAM-window tag
	stxa	%l5, [%l3] 0x50
	setx	0xe0000000f0000022, %l4, %l6	! V sz=4M PA=0x00f0000000 W CP=1
					! CP is TTE bit 5, NOT bit 7: the raw
					! data-access format maps [5:4] -> CP/CV
					! (tlu_mmu_dp.v:626).  Cacheability is
					! irrelevant to the verdicts here; CP=1
					! simply matches the R11-proven shape.
	mov	0x8, %l1
	stxa	%l6, [%l1] 0x55		! ITLB entry 1
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d		! DTLB entry 1
	! ---- translation on, caches off (IM|DM; mmu_xlate shape) ------
	wrhpr	%g0, 0x4, %hpstate	! hypervisor-lite: the R10/R11 constant.
					! This is ALSO the interrupt enablement:
					! supv_int_en needs ~(ENB&PRIV) mode.
	mov	0xc, %g2
	stxa	%g2, [%g0] 0x45		! LSU CR: IM|DM, IC=DC=0
	membar	#Sync

	! ---- %pil: the shim leaves it X in this build ------------------
	! (true_pil is dffe_s_por0, POR-init only under RTL_ANY_POR_INIT).
	! An X pil poisons sftint_id > pil for every level.  Zero it here,
	! diag-local, so no frozen baseline moves.
	wrpr	%g0, 0, %pil

	! ---- patch trap slots (R10 runtime-displacement helper) --------
	! slot VA = table base 0xfffff0000000 + tt*0x20; canonical RED
	! form for the store, zero form for the displacement only.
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

	mov	3, %l7
	PATCH_SLOT(0x09c0, lvl14_hdlr)	! tt 0x4e: tick/bit14 level
	PATCH_SLOT(0x0820, lvl1_hdlr)	! tt 0x41: softint bit1 level
	PATCH_SLOT(0x0f80, mondo_hdlr)	! tt 0x7c: cpu mondo queue

	! ==============================================================
	! P1: tick_cmpr fires exactly once at tt 0x4e
	! ==============================================================
	mov	4, %l7
	! the tick counter is pure X in this build (dffe_s_por0, POR init
	! uncovered) and its X provably wedges the drain-completion
	! handshake of ANY subsequent tick-compare write (R12 probe4 vs
	! probe5/7 evidence).  Arm sequence, order matters:
	!   1. zero %tick first - the write itself completes even against
	!      the X counter and resolves it architecturally;
	!   2. arm a SMALL CONSTANT compare (0x200): tick restarts from 0
	!      and crosses the match within a bounded few hundred ticks
	!      regardless of the exact compare-alignment semantics (the
	!      probe tracer observed match at tick == cmpr>>2; with a
	!      constant arm the distinction is irrelevant).  rd/add-arm
	!      forms can overshoot the compare during the multi-instruction
	!      arming window (instructions cost ~15 ticks uncached here).
	wrpr	%g0, %g0, %tick
	mov	0x200, %l0
	wr	%l0, 0, %tick_cmpr	! int_dis = bit63 = 0

	set	0x00f0000300, %l2
	set	0x2000, %l3
p1_wait:
	ldx	[%l2], %l4
	cmp	%l4, 0
	bne	%xcc, p1_check
	 nop
	sub	%l3, 1, %l3
	cmp	%l3, 0
	be	%xcc, fail		! masked forever -> vacuous-proof FAIL
	 nop
	ba	p1_wait
	 nop
p1_check:
	cmp	%l4, 1
	bne	%xcc, fail		! zero (impossible) or multiple
	 nop
	set	0x00f0000308, %l2
	ldx	[%l2], %l4
	and	%l4, 1, %l4		! softint bit0 was set at entry
	cmp	%l4, 1
	bne	%xcc, fail
	 nop
	! exactly-once: the single match cannot re-fire after the handler
	! cleared bit0 - unless level sensitivity is broken.
	set	0x10, %l3
p1_quiet:
	set	0x00f0000300, %l2
	ldx	[%l2], %l4
	cmp	%l4, 1
	bne	%xcc, fail
	 nop
	sub	%l3, 1, %l3
	cmp	%l3, 0
	bne	%xcc, p1_quiet
	 nop

	! ==============================================================
	! P1b: IE gate - pending level-14 survives IE=0, fires on IE=1
	! ==============================================================
	mov	5, %l7
	wrpr	%g0, 0x14, %pstate	! IE=0 (PRIV|PEF preserved)
	wrpr	%g0, %g0, %tick		! re-zero: bounded re-arm (see P1)
	mov	0x200, %l0
	wr	%l0, 0, %tick_cmpr
	set	0x00f0000300, %l2
	ldx	[%l2], %l5		! baseline count (1)
	set	0x10, %l3
p1b_neg:
	ldx	[%l2], %l4
	cmp	%l4, %l5
	bne	%xcc, fail		! delivered while IE=0
	 nop
	sub	%l3, 1, %l3
	cmp	%l3, 0
	bne	%xcc, p1b_neg
	 nop
	! the match is long past; softint bit0 is sticky-pending.
	! re-enable IE WITHOUT re-arming: it must fire now.
	wrpr	%g0, 0x16, %pstate	! IE=1
	set	0x2000, %l3
p1b_wait:
	ldx	[%l2], %l4
	sub	%l4, %l5, %l6
	cmp	%l6, 1
	be	%xcc, p1b_done
	 nop
	sub	%l3, 1, %l3
	cmp	%l3, 0
	be	%xcc, fail		! sticky bit lost / IE gate broken
	 nop
	ba	p1b_wait
	 nop
p1b_done:

	! ==============================================================
	! P1c: PIL gate - level 14 does not fire at pil=14, fires at 13
	! ==============================================================
	mov	6, %l7
	wrpr	%g0, 14, %pil
	wrpr	%g0, %g0, %tick		! re-zero: bounded re-arm (see P1)
	mov	0x200, %l0
	wr	%l0, 0, %tick_cmpr
	set	0x00f0000300, %l2
	ldx	[%l2], %l5		! baseline (2)
	set	0x10, %l3
p1c_neg:
	ldx	[%l2], %l4
	cmp	%l4, %l5
	bne	%xcc, fail		! delivered at pil == level
	 nop
	sub	%l3, 1, %l3
	cmp	%l3, 0
	bne	%xcc, p1c_neg
	 nop
	wrpr	%g0, 13, %pil		! one below: must fire
	set	0x2000, %l3
p1c_wait:
	ldx	[%l2], %l4
	sub	%l4, %l5, %l6
	cmp	%l6, 1
	be	%xcc, p1c_done
	 nop
	sub	%l3, 1, %l3
	cmp	%l3, 0
	be	%xcc, fail
	 nop
	ba	p1c_wait
	 nop
p1c_done:
	wrpr	%g0, 0, %pil
	! disarm the comparator: bit63 int_dis=1
	mov	1, %l0
	sllx	%l0, 63, %l0
	wr	%l0, 0, %tick_cmpr

	! ==============================================================
	! P2: self softint bit1 -> tt 0x41, level-sensitive set/clear
	! ==============================================================
	mov	7, %l7
	wrpr	%g0, 15, %pil		! everything masked
	mov	2, %l0
	wr	%l0, 0, %set_softint
	rd	%softint, %l1
	and	%l1, 2, %l1
	cmp	%l1, 2
	bne	%xcc, fail		! set_softint did not latch
	 nop
	set	0x00f0000310, %l2
	ldx	[%l2], %l5		! baseline (0)
	set	0x10, %l3
p2_neg:
	ldx	[%l2], %l4
	cmp	%l4, %l5
	bne	%xcc, fail		! fired at pil=15
	 nop
	sub	%l3, 1, %l3
	cmp	%l3, 0
	bne	%xcc, p2_neg
	 nop
	wrpr	%g0, 0, %pil		! now it must fire exactly once
	set	0x2000, %l3
p2_wait:
	ldx	[%l2], %l4
	cmp	%l4, 1
	be	%xcc, p2_check
	 nop
	sub	%l3, 1, %l3
	cmp	%l3, 0
	be	%xcc, fail
	 nop
	ba	p2_wait
	 nop
p2_check:
	! handler cleared bit1; it must not fire again (level-sensitive
	! re-trigger would double-count).
	set	0x10, %l3
p2_quiet:
	set	0x00f0000310, %l2
	ldx	[%l2], %l4
	cmp	%l4, 1
	bne	%xcc, fail
	 nop
	sub	%l3, 1, %l3
	cmp	%l3, 0
	bne	%xcc, p2_quiet
	 nop

	! ==============================================================
	! P4: cpu mondo queue head != tail -> tt 0x7c, level-sensitive
	! ==============================================================
	mov	8, %l7
	! head/tail: ASI 0x25 VA offsets 0x3c0/0x3c8 (tlu.h:268).  tail is
	! written 0 explicitly first: it is a plain flop with no POR init
	! guarantee in this build, and the compare is head^tail.  Hyperv
	! privilege makes both writes legal (the tail exception requires
	! hpstate.enb=1 & priv=0, tlu_tcl.v:1839-1846 - hyper-lite is
	! neither).
	set	0x3c8, %l1
	stxa	%g0, [%l1] 0x25		! tail = 0
	set	0x3c0, %l1
	mov	0x40, %l0		! head = 1: the queue value is data[13:6]
				! (lsu_tlu_rs3_data_g[TLU_ASI_QUE_HI:LO] = [13:6],
				! tlu.v:1647) - bit 0 would write zero.
	stxa	%l0, [%l1] 0x25		! head = 1, tail = 0 -> pending
	membar	#Sync
	set	0x00f0000318, %l2
	set	0x2000, %l3
p4_wait:
	ldx	[%l2], %l4
	cmp	%l4, 1
	be	%xcc, p4_check
	 nop
	sub	%l3, 1, %l3
	cmp	%l3, 0
	be	%xcc, fail
	 nop
	ba	p4_wait
	 nop
p4_check:
	! handler restored head==tail: the level-sensitive compare must
	! NOT re-fire.
	set	0x10, %l3
p4_quiet:
	set	0x00f0000318, %l2
	ldx	[%l2], %l4
	cmp	%l4, 1
	bne	%xcc, fail		! re-fired after queue drained
	 nop
	sub	%l3, 1, %l3
	cmp	%l3, 0
	bne	%xcc, p4_quiet
	 nop

	mov	9, %l7
	ta	0x00			! pass
	nop

fail:
	ta	0x01
	nop

! ==================================================================
! handlers.  Hardware interrupts MUST end in retry (never done): the
! TSA was pushed at entry.  Scratch registers %g4/%g5/%g6 only - the
! mainline never holds live values there.  Handlers are fault-free by
! construction: scratch is translated DRAM, IE=0 on entry blocks
! re-interruption, and no hypercall/fault can nest (a second trap at
! TL>0 would vector +0x4000 outside the table).
! ==================================================================
	.align 32
lvl14_hdlr:
	rd	%softint, %g4
	set	0x00f0000308, %g5
	stx	%g4, [%g5]		! record softint at entry
	mov	1, %g4
	wr	%g4, 0, %clear_softint	! clear tick bit0
	set	0x00f0000300, %g5
	ldx	[%g5], %g4
	add	%g4, 1, %g4
	stx	%g4, [%g5]		! count++
	membar	#Sync
	retry
	nop

	.align 32
lvl1_hdlr:
	mov	2, %g4
	wr	%g4, 0, %clear_softint	! clear bit1 FIRST: level-sensitive
	set	0x00f0000310, %g5
	ldx	[%g5], %g4
	add	%g4, 1, %g4
	stx	%g4, [%g5]
	membar	#Sync
	retry
	nop

	.align 32
mondo_hdlr:
	! drain the queue FIRST: head back to tail(0), clearing the level
	set	0x3c0, %g6
	stxa	%g0, [%g6] 0x25
	set	0x00f0000318, %g5
	ldx	[%g5], %g4
	add	%g4, 1, %g4
	stx	%g4, [%g5]
	membar	#Sync
	retry
	nop
