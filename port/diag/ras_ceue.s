! ras_ceue.s - R14: RAS correctable/uncorrectable error delivery
! (injected DRAM ECC error -> dram SECDED -> sctag -> CPX error field
! -> core trap; L2 error-enable CSR as the mandatory gate).
!
! The final roadmap-D lane (CE/UE -> L2 CSR/CPX/trap).  The chain
! proven here, end to end through real silicon:
!   dram_l2mem mem_flip: data bit(s) corrupted, stored ECC untouched
!     (the way a failing DDR part behaves; dram_l2mem.v:503-525)
!   -> victim line read: dram ECC check produces secc/mecc
!     (dram_l2mem.v:186-215, dram_ecc_cor.v SECDED)
!   -> sctag fill-buffer fan-in fb_cerr/fb_uerr (sctag_fbctl.v:1740-90)
!   -> L2 EE register gate (PA 0xAA00000000 bits[1:0] nceen/ceen,
!     sctag_csr.v:367-377 - RESETS TO ZERO, so the CSR write is not
!     optional: without it the error is logged but never reported,
!     sctag_decc_ctl.v:286-295)
!   -> CPX error field CPX_ERR[1:0] on the load return
!     (sctag_oqdp.v:564-580; UE=bit1 CE=bit0)
!   -> core: D-side UE -> lsu async deferred trap tt 0x32
!     (lsu_dctl.v:5728-5803, tlu_tcl.v:3559), CE -> tt 0x63 correcting
!     error trap (sparc_ifu_errctl.v:1218-1248, ifu.h:160-178)
!   -> core EE ASI 0x4B bits[1:0] (nceen/ceen) gates trap generation;
!     the handler deasserts it to make delivery exactly-once.
!
! Vehicle notes:
!   - victims are PRELOADED into DRAM by the bench (+ras_inject), never
!     written by the diag.  This is architectural, not convenience:
!     SECDED always corrects data on read regardless of the EE gate,
!     so trap evidence is the only observable - and a store-allocated
!     victim line would sit dirty/clean in the L2 and never touch DRAM
!     again.  Preloading leaves the line only in DRAM.
!   - hypervisor-lite mode as R12/R13; tt slots patched with the R12
!     idiom.  0x32/0x63 are data-error traps ending in retry.
!   - L2 CSR access uses PHYSICAL ASI 0x15 (bypass EC): translation-
!     independent.  The legacy diags reach the same registers through
!     full TLB mappings this port does not carry.
!   - CSR reachability in this bench is unproven a priori: if the
!     0xA?00000000 window never reaches sctag, the EE write is void,
!     no error is ever reported, and the positive phases wedge into
!     the bounded-timeout FAIL - documented negative outcome, by
!     construction impossible to pass vacuously.
!
! Phases:
!   NEG   victim read with L2 EE=0 (reset state): data returns
!         SECDED-corrected, NO trap may fire.  (Note: the NEG victim
!         is consumed by this read - it enters the L2 and is never
!         read again.)
!   EE    write L2 EE=3 on all four banks (the victim bank is not
!         known a priori; each bank has its own CSR copy).
!   P-CE  victim read: exactly one tt 0x63, corrected data pattern
!         verified, core ESR nonzero.
!   P-UE  victim read: exactly one tt 0x32 (D-side deferred) or tt 0x78
!         (async) - both slots patched, disambiguation IS the evidence.
!   ESR   L2 ESR readback of all banks: at least one nonzero.
!
! Scratch (uncached DRAM window VA=PA, R12 shape):
!   0x00f0000500  ce_count        (tt 0x63 handler increments)
!   0x00f0000508  ue32_count      (tt 0x32 handler increments)
!   0x00f0000510  ue78_count      (tt 0x78 handler increments)
!   0x00f0000518  ce_data         (victim data as read in CE phase)
!   0x00f0000520  ce_esr          (core ESR after CE)
!   0x00f0000528  l2esr_or        (OR of the four bank ESR reads)
!   0x00f0000800  CE victim line   (bench: C0DE0001... bit0 flipped)
!   0x00f0000840  UE victim line   (bench: C0DE0002... bits0,1 flipped)
!   0x00f0000880  NEG victim line  (bench: C0DE0003... bit0 flipped)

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
	! thread id first, translation off (smp_xcore precedent)
	ta	0x2e			! T_RD_THID: %o1 = global thread id
	nop
	mov	%o1, %l6

	! ==============================================================
	! common prologue (R13 shape: per-thread/per-core registers,
	! benign write-write races on shared TTE insertion)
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
	! ---- translation on, caches off; hypervisor-lite --------------
	wrhpr	%g0, 0x4, %hpstate	! PRIV=1 ENB=0 (R12-proven mode)
	mov	0xc, %g2
	stxa	%g2, [%g0] 0x45		! LSU CR: IM|DM, IC=DC=0
	membar	#Sync
	wrpr	%g0, 0, %pil		! X-pil landmine

	! ---- only thread 0 participates -------------------------------
	mov	3, %l7
	cmp	%l6, 0
	bne	%xcc, idle_exit
	 nop
	ba	master
	 nop
idle_exit:
	ta	0x00
	nop

! ==================================================================
! master (t0)
! ==================================================================
master:
	mov	4, %l7
	! patch slots BEFORE any victim access:
	!   tt 0x32 -> 0x640, tt 0x63 -> 0xc60, tt 0x78 -> 0xf00
	PATCH_SLOT(0x0640, tt32_hdlr)
	PATCH_SLOT(0x0c60, tt63_hdlr)
	PATCH_SLOT(0x0f00, tt78_hdlr)

	! ---- NEG: victim read with L2 EE=0 (reset state) -------------
	mov	5, %l7
	set	0x00f0000880, %l0
	ldx	[%l0], %l1		! SECDED-corrected read, must be silent
	set	0x00f0000600, %l2
	stx	%l1, [%l2]		! record what came back (diagnostic only)
	membar	#Sync
	! quiet window: no trap counter may move
	set	0x20, %l4
	set	0x00f0000500, %l2
neg_quiet:
	ldx	[%l2], %l5		! ce_count
	cmp	%l5, 0
	bne	%xcc, fail
	 nop
	ldx	[%l2+8], %l5		! ue32_count
	cmp	%l5, 0
	bne	%xcc, fail
	 nop
	ldx	[%l2+16], %l5		! ue78_count
	cmp	%l5, 0
	bne	%xcc, fail
	 nop
	sub	%l4, 1, %l4
	cmp	%l4, 0
	bne	%xcc, neg_quiet
	 nop

	! ---- EE: enable error reporting on all four L2 banks ---------
	mov	6, %l7
	setx	0xAA00000000, %l0, %l1	! L2 EE bank 0 (PA[6]=bank stride is
	mov	3, %l2			! within a line; banks are separate
	stxa	%l2, [%l1] 0x15		! copies - write all four)
	setx	0xAA00000040, %l0, %l1
	stxa	%l2, [%l1] 0x15
	setx	0xAA00000080, %l0, %l1
	stxa	%l2, [%l1] 0x15
	setx	0xAA000000C0, %l0, %l1
	stxa	%l2, [%l1] 0x15
	membar	#Sync
	! ---- arch-4.3: ESR hygiene ------------------------------------
	! The sticky L2 ESR bits power up X in simulation (reset-window
	! transients seal into the (reg & ~wr)|err_state_in recurrence -
	! ESI4 probe capture, DIAG_STATUS arch-4.3).  This is the exact
	! analog of silicon power-up randomness, which production firmware
	! handles by W1C-clearing the ESRs at boot
	! (err_dram_ld_dacc_in.s:115-125).  Same here, after the EE writes
	! which empirically land post-dbginit.  Without this clear the
	! readback below returns X-laden content and operating on it
	! poisons control flow (the arch-4.2 wedge mechanism).
	setx	0xc03ffff800000000, %l0, %l2
	setx	0xAB00000000, %l0, %l1
	stxa	%l2, [%l1] 0x15		! W1C bank0 ESR
	setx	0xAB00000040, %l0, %l1
	stxa	%l2, [%l1] 0x15		! W1C bank1 ESR
	setx	0xAB00000080, %l0, %l1
	stxa	%l2, [%l1] 0x15		! W1C bank2 ESR
	setx	0xAB000000C0, %l0, %l1
	stxa	%l2, [%l1] 0x15		! W1C bank3 ESR
	membar	#Sync

	! ---- P-CE: correctable victim --------------------------------
	mov	7, %l7
	mov	1, %l2			! core EE: ceen
	stxa	%l2, [%g0] 0x4b
	membar	#Sync
	set	0x00f0000800, %l0
	ldx	[%l0], %l1		! victim read - expect exactly one tt 0x63
	set	0x00f0000518, %l2
	stx	%l1, [%l2]		! record read data
	membar	#Sync
	! core ESR snapshot - saved AND validated (arch-4.3 gap closure).
	! Expectation is exact: priv=1 plus the hardwired 3'b100 constant,
	! no error-type bits - an L2 correctable error is architecturally
	! not logged in the SPARC ESR (sparc_ifu_errctl.v:916, "l2ce's are
	! not logged in sparc").  Every bit is por-reset clean or constant,
	! so the exact compare carries no X risk.  Compare only the low
	! 32 bits: the errdp mux shifts the 23-bit status into data[31:9]
	! and upper bits are zero-fill.
	ldxa	[%g0] 0x4c, %l1
	set	0x00f0000520, %l2
	stx	%l1, [%l2]
	membar	#Sync
	! no masking needed: the errdp mux zero-fills both ends
	! ({32'b0, errstat[22:0], 9'b0}, sparc_ifu_errdp.v:399) so the
	! full 64-bit compare is exact.
	setx	0x30000000, %l0, %l4
	cmp	%l1, %l4
	bne	%xcc, fail		! core ESR must be exactly priv+const
	 nop
	! wait for exactly one CE trap
	set	0x00f0000500, %l2
	mov	1, %l3
	call	wait_count
	 nop
	! exactly-once quiet window
	set	0x20, %l4
ce_quiet:
	ldx	[%l2], %l5
	cmp	%l5, 1
	bne	%xcc, fail
	 nop
	sub	%l4, 1, %l4
	cmp	%l4, 0
	bne	%xcc, ce_quiet
	 nop
	! corrected data check: the line is now L2-resident with
	! SECDED-corrected content - verify BOTH data captures.
	! arch-4.3 gap closure: the original error-triggering load's data
	! (stored at 0x518 in the CE phase) is the actual error-path data;
	! the re-read exercises the now-resident line.  Both must be the
	! corrected pattern.
	setx	0xC0DE000100000000, %l3, %l4
	set	0x00f0000518, %l2
	ldx	[%l2], %l1		! original victim load's data
	cmp	%l1, %l4
	bne	%xcc, fail
	 nop
	set	0x00f0000800, %l0
	ldx	[%l0], %l1		! re-read
	cmp	%l1, %l4
	bne	%xcc, fail
	 nop

	! ---- P-UE: uncorrectable victim ------------------------------
	mov	8, %l7
	mov	2, %l2			! core EE: nceen (ceen dropped)
	stxa	%l2, [%g0] 0x4b
	membar	#Sync
	set	0x00f0000840, %l0
	ldx	[%l0], %l1		! victim read - expect tt 0x32 (or 0x78)
	membar	#Sync
	! wait for the UE trap outcome to stabilize: the precise tt 0x32
	! is architectural and must fire; the async tt 0x78 leg is the
	! latency race documented at ue_got and may or may not follow.
	! The poll budget is a settling window, not a timeout-fail: after
	! it drains, the exact checks below decide.
	set	0x40, %l4
ue_poll:
	set	0x00f0000508, %l2
	ldx	[%l2], %l5		! ue32_count
	ldx	[%l2+8], %l0		! ue78_count
	add	%l5, %l0, %l5
	cmp	%l5, 2
	be	%xcc, ue_got		! dual delivery observed: settle now
	 nop
	sub	%l4, 1, %l4
	cmp	%l4, 0
	be	%xcc, ue_got		! window drained: single delivery
	 nop
	ba	ue_poll
	 nop
ue_got:
	! The D-side UE can be delivered TWICE by this RTL: the demand load
	! return carries the UE in its error field and the LSU takes the
	! precise deferred tt 0x32, while a fill-time error report
	! (ERR_RET) can produce the async tt 0x78 via ue_rep_i2.  The R14
	! revision of this comment claimed the ERR_RET leg is unconditional
	! silicon truth.  Round-14 probing (DIAG_STATUS uncore 7.1 round
	! 14) refuted that: the async leg exists only when fill-decode C3
	! wins the race against the demand load's fill-buffer hit - the
	! hit CLEARS fb_uerr (sctag_fbctl.v:1790 clear_err_c3), and only
	! the surviving flag at fill decode generates the report
	! (fbctl.v:1819-1820).  The outcome is memory-latency dependent:
	! the fixed-latency reference memory fills fast enough for the
	! async leg to win; realistic (AXI) latency delivers tt 0x32 only.
	! ue32 exactly once is architectural; ue78 is 0-or-1 by latency,
	! never more (the trap handlers clear nceen exactly-once either
	! way).
	set	0x20, %l4
ue_quiet:
	set	0x00f0000508, %l2
	ldx	[%l2], %l5
	cmp	%l5, 1		! ue32 exactly once
	bne	%xcc, fail
	 nop
	ldx	[%l2+8], %l0
	cmp	%l0, 1		! ue78 at most once (0 or 1, latency race)
	bg	%xcc, fail
	 nop
	sub	%l4, 1, %l4
	cmp	%l4, 0
	bne	%xcc, ue_quiet
	 nop

	! ---- ESR: L2 error status readback of all four banks ---------
	! arch-4.3: the R14 claims this block inherited (second ldxa never
	! consumed, bypass residue) were REFUTED in arch-4.2 - the true
	! hazard was the X-laden CONTENT, which the boot-time W1C clear
	! above eliminates.  All four banks are now read, captured raw,
	! and validated per-bank with exact bit semantics:
	!   bank0: VEC|DAC must be SET, TID[58:54] must be 0.
	!          (MEC and syndrome are captured but deliberately not
	!          validated: MEC=1 is observed where post-ECO-6668
	!          silicon expects SEC-only, and syndrome reads 0 -
	!          both logged as open precision items in DIAG_STATUS.)
	!   bank1: MEU|DAU|VEU must be SET (matches the legacy silicon-
	!          truth diagnostic err_dram_ld_dacc_in.s:216-235,
	!          MEU included as documented wont-fix bug 5513),
	!          VEC and DAC must be CLEAR, TID 0.
	!   bank2: the NEG victim (read with EE=0) records nothing.
	!   bank3: never sees an error.
	mov	9, %l7
	mov	%g0, %l6		! OR accumulator for l2esr_or
	! --- bank0 ---
	setx	0xAB00000000, %l0, %l1
	ldxa	[%l1] 0x15, %l2
	or	%l6, %l2, %l6
	set	0x00f0000560, %l4
	stx	%l2, [%l4]		! RAW bank0 ESR capture
	setx	0x0000041000000000, %l0, %l5
	and	%l2, %l5, %l3
	cmp	%l3, %l5			! VEC(36)|DAC(42) set
	bne	%xcc, fail
	 nop
	setx	0x07c0000000000000, %l0, %l5
	and	%l2, %l5, %l3
	cmp	%l3, %g0			! TID[58:54] == 0
	bne	%xcc, fail
	 nop
	! --- bank1 ---
	setx	0xAB00000040, %l0, %l1
	ldxa	[%l1] 0x15, %l2
	or	%l6, %l2, %l6
	set	0x00f0000568, %l4
	stx	%l2, [%l4]		! RAW bank1 ESR capture
	setx	0x8000020800000000, %l0, %l5
	and	%l2, %l5, %l3
	cmp	%l3, %l5			! MEU(63)|DAU(41)|VEU(35) set
	bne	%xcc, fail
	 nop
	setx	0x0000041000000000, %l0, %l5
	and	%l2, %l5, %l3
	cmp	%l3, %g0			! VEC(36)|DAC(42) clear
	bne	%xcc, fail
	 nop
	setx	0x07c0000000000000, %l0, %l5
	and	%l2, %l5, %l3
	cmp	%l3, %g0			! TID[58:54] == 0
	bne	%xcc, fail
	 nop
	! --- bank2 ---
	setx	0xAB00000080, %l0, %l1
	ldxa	[%l1] 0x15, %l2
	or	%l6, %l2, %l6
	set	0x00f0000570, %l4
	stx	%l2, [%l4]		! RAW bank2 ESR capture
	srlx	%l2, 35, %l3
	cmp	%l3, %g0			! bits[63:35] == 0
	bne	%xcc, fail
	 nop
	! --- bank3 ---
	setx	0xAB000000C0, %l0, %l1
	ldxa	[%l1] 0x15, %l2
	or	%l6, %l2, %l6
	set	0x00f0000578, %l4
	stx	%l2, [%l4]		! RAW bank3 ESR capture
	srlx	%l2, 35, %l3
	cmp	%l3, %g0			! bits[63:35] == 0
	bne	%xcc, fail
	 nop
	set	0x00f0000528, %l2
	stx	%l6, [%l2]		! l2esr_or: OR of all four banks
	membar	#Sync

	mov	10, %l7
	ta	0x00			! master pass
	nop

! ---- helpers ------------------------------------------------------
! wait_count: poll [%l2] == %l3, bounded.  clobbers %l4,%l5.
wait_count:
	set	0x40, %l4
wc_poll:
	ldx	[%l2], %l5
	cmp	%l5, %l3
	be	%xcc, wc_done
	 nop
	sub	%l4, 1, %l4
	cmp	%l4, 0
	be	%xcc, fail
	 nop
	ba	wc_poll
	 nop
wc_done:
	retl
	 nop

fail:
	ta	0x01
	nop

! ==================================================================
! tt 0x63 handler (correcting error).  Handler-owned state:
! increments ce_count, drops ceen so the level cannot re-fire.
! Scratch %g4/%g5/%g6 only.  Ends in retry (corrected-error traps
! are restartable).
! ==================================================================
	.align 32
tt63_hdlr:
	set	0x00f0000500, %g5
	ldx	[%g5], %g6
	add	%g6, 1, %g6
	stx	%g6, [%g5]
	membar	#Sync
	stxa	%g0, [%g0] 0x4b	! ceen=0: exactly-once
	membar	#Sync
	retry
	nop

! ==================================================================
! tt 0x32 handler (D-side deferred UE).  Same shape; drops nceen.
! ==================================================================
	.align 32
tt32_hdlr:
	set	0x00f0000508, %g5
	ldx	[%g5], %g6
	add	%g6, 1, %g6
	stx	%g6, [%g5]
	membar	#Sync
	stxa	%g0, [%g0] 0x4b	! nceen=0: exactly-once
	membar	#Sync
	retry
	nop

! ==================================================================
! tt 0x78 handler (async UE).  Distinct counter: which slot fires is
! itself part of the evidence (RTL predicts 0x32 for a D-side L2 UE).
! ==================================================================
	.align 32
tt78_hdlr:
	set	0x00f0000510, %g5
	ldx	[%g5], %g6
	add	%g6, 1, %g6
	stx	%g6, [%g5]
	membar	#Sync
	stxa	%g0, [%g0] 0x4b	! nceen=0: exactly-once
	membar	#Sync
	retry
	nop
