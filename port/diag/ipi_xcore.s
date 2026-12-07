! ipi_xcore.s - R13: cross-thread and cross-core interrupt dispatch
! (ASI 0x73 INDR -> PCX INT_RQ -> sctag -> CPX INT_RET -> INRR -> tt 0x60).
!
! The interrupt lane's second peel.  R12 proved the supervisor-class
! delivery pipeline (tick/softint/mondo); this round proves the
! HYPERVISOR-class hwint pipeline END TO END through real silicon:
!   stxa [%g0] 0x73          data = {type=00, target gth[4:0] << 8, vec[5:0]}
!     -> per-source-thread INDR holding register (tlu_hyperv.v:1957-1995)
!     -> PCX INT_RQ packet: PCX_CP = target cpuid, DA[17:0] = {type,thr,vec},
!        L2 bank steered by cpuid[1:0] (lsu_qdp1.v:1540-1556,
!        lsu_qctl1.v:2646-2725)
!     -> sctag tagctl_int_ack_c5: NO tag lookup, pure pipeline ack
!        (sctag_tagctl.v:1827-1838) -> CPX INT_RET echoing DA[17:0]
!        (sctag_arbdatadp.v:336) to the core named in PCX_CP
!        (sctag_oqctl.v:410-417)
!     -> target core: DFQ -> lsu_tlu_intpkt -> INRR one-hot bit vec
!        (sparc_tlu_intdp.v:320-324), cpuid-filtered
!        (sparc_tlu_intctl.v:226-290)
!     -> hypervisor-class hwint (hypv_int_en, NOT pil-sensitive,
!        sparc_ifu_fcl.v:2362-2385) -> tt 0x60 (hardwired HWINT_INT,
!        tlu.h:281)
!     -> handler acks by READING ASI 0x74 (INVR): the read returns the
!        highest pending vector and clears exactly that bit
!        (sparc_tlu_intdp.v:549-560).  Level-sensitive: nothing else
!        clears INRR.
!
! Why this round needs zero bench changes: the INT_RQ is L2-steered
! (never IOB-destined), so the protocol responder never captures it,
! and the sctag INT path is real RTL in this build.  The CCX cpx
! arbitration that delivers INT_RET is the same hardware the R11
! invalidation packets already traverse in both modes.
!
! Mode: same hypervisor-lite as R12 (hpstate PRIV=1,ENB=0).  Unlike the
! supervisor classes, hwint is NOT masked in full hypervisor mode
! either (hypv_int_en = ~priv&enb | ie&active - the second clause
! covers both), but hyper-lite keeps the R12 slot-patch idiom valid:
! tt 0x60 vectors through HTBA here, and t1boot_min.s:359 initialises
! %htba == %tba == 0xfffff0000000, so slot 0x60*0x20 = 0x0c00 of the
! same shim table serves it.
!
! THREAD_MASK 0xff, dual-core.  Roles:
!   t0 (gth 0, core0): master.  Sends, polls, final verdict.
!   t1 (gth 1, core0): same-core receiver (vec 0x11).
!   t5 (gth 5, core1): cross-core receiver (vec 0x22).
!   t0 also receives its own self-IPI (vec 0x33).
!   t2,t3,t4,t6,t7: exit immediately.  They are never targets: a
!   halted/reported thread would WAKE on int_activate
!   (sparc_ifu_thrfsm.v:88-96) - documented, not exercised.
!
! Synchronisation: receivers publish a ready flag in DRAM only after
! their own prologue; t0 patches the trap slot BEFORE polling readiness
! and sending, so no interrupt can ever arrive at an unpatched table.
! All observation is through DRAM counters only the handler increments,
! vector-indexed so the shared handler needs no thread identity:
! vec 0x11 -> slot A, 0x22 -> slot B, 0x33 -> slot C.  Non-vacuous by
! construction: a missing or misdelivered INT_RET wedges a bounded
! poll into FAIL.
!
! Vector-set semantics documented, not tested: INRR is a bitmap, so
! two sends of the SAME vector collapse into one bit
! (sparc_tlu_intdp.v:324).  Every vector here is sent exactly once.
!
! Scratch (uncached DRAM window VA=PA, R12 shape):
!   0x00f0000400 + gth*8   ready flags
!   0x00f0000440           count for vec 0x11 (handler increments)
!   0x00f0000448           last vector the 0x11 path acked
!   0x00f0000450           count for vec 0x22
!   0x00f0000458           last vector the 0x22 path acked
!   0x00f0000460           count for vec 0x33
!   0x00f0000468           last vector the 0x33 path acked
!   0x00f0000480           unexpected-vector flag (handler writes vec)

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
	! thread id FIRST, before translation: the hypercall's shim service
	! is only proven with translation off (smp_xcore precedent).  %l6
	! survives the whole prologue (which clobbers only %l0-%l5,%g2).
	ta	0x2e			! T_RD_THID: %o1 = global thread id
	nop
	mov	%o1, %l6
	! ==============================================================
	! common prologue (every thread: per-thread/per-core registers,
	! benign write-write races on shared TTE insertion - R11 shape)
	! ==============================================================
	mov	1, %l7
	mov	0x8, %l1
	stxa	%g0, [%l1] 0x21		! primary context = 0
	mov	0x10, %l1
	stxa	%g0, [%l1] 0x21		! secondary context = 0

	mov	2, %l7
	mov	0x30, %l3
	setx	0x0000fffff0000000, %l4, %l5	! RED-window tag
	stxa	%l5, [%l3] 0x50		! IMMU tag access
	setx	0xe00000fff0000002, %l4, %l0	! V sz=4M PA=0xfff0000000 W
	stxa	%l0, [%g0] 0x55		! ITLB data access, entry 0
	stxa	%l5, [%l3] 0x58		! DMMU tag access
	stxa	%l0, [%g0] 0x5d		! DTLB data access, entry 0
	setx	0x00000000f0000000, %l4, %l5	! DRAM-window tag
	stxa	%l5, [%l3] 0x50
	setx	0xe0000000f0000022, %l4, %l0	! V sz=4M PA=0x00f0000000 W CP=1
	mov	0x8, %l1
	stxa	%l0, [%l1] 0x55		! ITLB entry 1
	stxa	%l5, [%l3] 0x58
	stxa	%l0, [%l1] 0x5d		! DTLB entry 1
	! ---- translation on, caches off (IM|DM); hypervisor-lite -------
	wrhpr	%g0, 0x4, %hpstate	! PRIV=1 ENB=0: the R12-proven mode.
	mov	0xc, %g2
	stxa	%g2, [%g0] 0x45		! LSU CR: IM|DM, IC=DC=0
	membar	#Sync
	wrpr	%g0, 0, %pil		! X-pil landmine (R12); hwint is not
					! pil-sensitive but zero it anyway.

	! ---- role dispatch --------------------------------------------
	mov	3, %l7
	cmp	%l6, 0
	be	%xcc, master
	 nop
	cmp	%l6, 1
	be	%xcc, receiver
	 nop
	cmp	%l6, 5
	be	%xcc, receiver
	 nop
	! non-participants exit pass immediately (never IPI targets)
	ta	0x00
	nop

! ==================================================================
! receivers (t1 same-core, t5 cross-core): publish ready, wait for
! the handler to count their vector, verify, exit.
! ==================================================================
receiver:
	mov	4, %l7
	! publish ready at 0x00f0000400 + gth*8
	set	0x00f0000400, %l0
	sllx	%l6, 3, %l1
	add	%l0, %l1, %l0
	mov	1, %l2
	stx	%l2, [%l0]
	membar	#Sync
	! pick this thread's count/vec slots by role
	cmp	%l6, 1
	bne	%xcc, recv_t5
	 nop
	set	0x00f0000440, %l2	! t1: vec 0x11 slots
	set	0x00f0000448, %l3
	ba	recv_wait
	 nop
recv_t5:
	set	0x00f0000450, %l2	! t5: vec 0x22 slots
	set	0x00f0000458, %l3
recv_wait:
	mov	5, %l7
	set	0x2000, %l4		! bounded: missing INT_RET -> FAIL,
				! never a silent hang past the watchdog
recv_poll:
	ldx	[%l2], %l5
	cmp	%l5, 1
	be	%xcc, recv_check
	 nop
	sub	%l4, 1, %l4
	cmp	%l4, 0
	be	%xcc, fail
	 nop
	ba	recv_poll
	 nop
recv_check:
	! the acked vector must be exactly ours
	cmp	%l6, 1
	bne	%xcc, recv_check_t5
	 nop
	mov	0x11, %l5
	ba	recv_vecchk
	 nop
recv_check_t5:
	mov	0x22, %l5
recv_vecchk:
	ldx	[%l3], %l0
	cmp	%l0, %l5
	bne	%xcc, fail
	 nop
	! exactly once: the level-sensitive INRR bit was cleared by the
	! ack read, so a second count means a duplicate delivery
	set	0x20, %l4
recv_quiet:
	ldx	[%l2], %l5
	cmp	%l5, 1
	bne	%xcc, fail
	 nop
	sub	%l4, 1, %l4
	cmp	%l4, 0
	bne	%xcc, recv_quiet
	 nop
	mov	6, %l7
	ta	0x00			! receiver pass
	nop

! ==================================================================
! master (t0): patch slot, then three deliveries in sequence.
! ==================================================================
master:
	mov	7, %l7
	! patch tt 0x60 slot: HTBA==TBA==0xfffff0000000, offset 0x0c00.
	! Done BEFORE any send: no interrupt can arrive at an unpatched
	! table.
	PATCH_SLOT(0x0c00, lvl60_hdlr)

	! ---- P1: same-core cross-thread IPI, t0 -> t1 vec 0x11 -------
	mov	8, %l7
	set	0x00f0000408, %l0	! t1 ready flag (gth1*8)
	mov	1, %l1
	call	master_wait_ready
	 nop
	mov	1, %l0			! target gth 1
	sllx	%l0, 8, %l0
	or	%l0, 0x11, %l0		! vec 0x11, type bits 17:16 = 0
	stxa	%l0, [%g0] 0x73		! INDR write -> PCX INT_RQ
	membar	#Sync
	set	0x00f0000440, %l2
	mov	1, %l3
	call	master_wait_count
	 nop
	set	0x00f0000448, %l2
	ldx	[%l2], %l0
	cmp	%l0, 0x11
	bne	%xcc, fail
	 nop

	! ---- P2: cross-core IPI, t0(core0) -> t5(core1) vec 0x22 -----
	mov	9, %l7
	set	0x00f0000428, %l0	! t5 ready flag (gth5*8)
	mov	1, %l1
	call	master_wait_ready
	 nop
	mov	5, %l0			! target gth 5 = {cpuid 1, tid 1}
	sllx	%l0, 8, %l0
	or	%l0, 0x22, %l0
	stxa	%l0, [%g0] 0x73
	membar	#Sync
	set	0x00f0000450, %l2
	mov	1, %l3
	call	master_wait_count
	 nop
	set	0x00f0000458, %l2
	ldx	[%l2], %l0
	cmp	%l0, 0x22
	bne	%xcc, fail
	 nop

	! ---- P3: self-IPI, t0 -> t0 vec 0x33 -------------------------
	mov	10, %l7
	mov	0, %l0			! target gth 0 = self
	or	%l0, 0x33, %l0
	stxa	%l0, [%g0] 0x73
	membar	#Sync
	set	0x00f0000460, %l2
	mov	1, %l3
	call	master_wait_count
	 nop
	set	0x00f0000468, %l2
	ldx	[%l2], %l0
	cmp	%l0, 0x33
	bne	%xcc, fail
	 nop

	! ---- final: no unexpected vector ever arrived anywhere -------
	mov	11, %l7
	set	0x00f0000480, %l2
	ldx	[%l2], %l4
	cmp	%l4, 0
	bne	%xcc, fail
	 nop

	mov	12, %l7
	ta	0x00			! master pass
	nop

! ---- helpers ------------------------------------------------------
! master_wait_ready: poll [%l0] == %l1, bounded.  clobbers %l4,%l5.
master_wait_ready:
	set	0x2000, %l4
mwr_poll:
	ldx	[%l0], %l5
	cmp	%l5, %l1
	be	%xcc, mwr_done
	 nop
	sub	%l4, 1, %l4
	cmp	%l4, 0
	be	%xcc, fail
	 nop
	ba	mwr_poll
	 nop
mwr_done:
	retl
	 nop

! master_wait_count: poll [%l2] == %l3, bounded.  clobbers %l4,%l5.
master_wait_count:
	set	0x2000, %l4
mwc_poll:
	ldx	[%l2], %l5
	cmp	%l5, %l3
	be	%xcc, mwc_done
	 nop
	sub	%l4, 1, %l4
	cmp	%l4, 0
	be	%xcc, fail
	 nop
	ba	mwc_poll
	 nop
mwc_done:
	retl
	 nop

fail:
	ta	0x01
	nop

! ==================================================================
! shared tt 0x60 handler.  Hardware interrupt: ends in retry.
! Scratch %g4/%g5/%g6 only.  Reads INVR (ASI 0x74): the read returns
! the highest pending vector AND clears its INRR bit - the ack.
! Vector-indexed dispatch; an unexpected vector sets the error flag
! (the master catches it) rather than wedging.
! ==================================================================
	.align 32
lvl60_hdlr:
	ldxa	[%g0] 0x74, %g4		! INVR: vec + implicit ack
	cmp	%g4, 0x11
	be	%xcc, hdl_slotA
	 nop
	cmp	%g4, 0x22
	be	%xcc, hdl_slotB
	 nop
	cmp	%g4, 0x33
	be	%xcc, hdl_slotC
	 nop
	! unexpected vector: record and leave; INRR bit is already
	! cleared by the read, so no re-trap storm
	set	0x00f0000480, %g5
	stx	%g4, [%g5]
	membar	#Sync
	retry
	nop
hdl_slotA:
	set	0x00f0000448, %g5
	stx	%g4, [%g5]		! record acked vector
	set	0x00f0000440, %g5
	ba	hdl_count
	 nop
hdl_slotB:
	set	0x00f0000458, %g5
	stx	%g4, [%g5]
	set	0x00f0000450, %g5
	ba	hdl_count
	 nop
hdl_slotC:
	set	0x00f0000468, %g5
	stx	%g4, [%g5]
	set	0x00f0000460, %g5
hdl_count:
	ldx	[%g5], %g6
	add	%g6, 1, %g6
	stx	%g6, [%g5]
	membar	#Sync
	retry
	nop
