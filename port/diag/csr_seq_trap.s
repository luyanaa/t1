! =====================================================================
! csr_seq_trap.s - arch 4.2 context experiment, level 2:
! does error TRAP DELIVERY (tt 0x63 into the core) break back-to-back
! CSR read serialization?
!
! Ladder position: csr_ldxa_seq (clean) PASS; csr_seq_ce (recording
! only, EE=0) PASS.  This variant reproduces the R14 ras_ceue context
! faithfully but minimally: L2 EE=3 on all banks, core ceen=1, CE
! victim read delivers exactly one tt 0x63 (handler increments a
! counter and drops ceen for exactly-once semantics), then the exact
! same CSR phase battery.  If this wedges in a CSR phase, trap
! delivery is the serialization-breaking context and the defect
! lives in the trap/CSR interaction; if it passes, the remaining R14
! difference (UE delivery, longer error history) is implicated, or
! mechanism B was never separable from mechanism A after all.
! Requires +ras_inject.
! =====================================================================
#define THREAD_MASK 0xff
	.section .text
	.global main
main:
	ta	0x2e			! T_RD_THID: %o1 = global thread id
	nop
	mov	%o1, %l6
	mov	0x30, %l3
	setx	0x0000fffff0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe00000fff0000002, %l4, %l0
	stxa	%l0, [%g0] 0x55
	stxa	%l5, [%l3] 0x58
	stxa	%l0, [%g0] 0x5d
	setx	0x00000000f0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe0000000f0000022, %l4, %l0
	mov	0x8, %l1
	stxa	%l0, [%l1] 0x55
	stxa	%l5, [%l3] 0x58
	stxa	%l0, [%l1] 0x5d
	wrhpr	%g0, 0x4, %hpstate
	mov	0xc, %g2
	stxa	%g2, [%g0] 0x45		! LSU CR: IM|DM, IC=DC=0
	membar	#Sync
	wrpr	%g0, 0, %pil
	cmp	%l6, 0
	bne	%xcc, idle_exit
	 nop
	ba	master
	 nop
idle_exit:
	ta	0x00
	nop
master:
	set	0x00f0000600, %l7	! sentinel base

	! ---- context: full CE delivery, ras_ceue shape --------------
	! patch tt 0x63 slot, L2 EE=3 on all four banks, core ceen=1,
	! read the CE victim: exactly one tt 0x63 trap, handler drops
	! ceen.  This is the full R14 trap-delivery context.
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
	PATCH_SLOT(0x0c60, tt63_hdlr)
	mov	3, %l2
	setx	0xAA00000000, %l0, %l1
	stxa	%l2, [%l1] 0x15		! L2 EE=3, all four banks
	setx	0xAA00000040, %l0, %l1
	stxa	%l2, [%l1] 0x15
	setx	0xAA00000080, %l0, %l1
	stxa	%l2, [%l1] 0x15
	setx	0xAA000000C0, %l0, %l1
	stxa	%l2, [%l1] 0x15
	membar	#Sync
	mov	1, %l2
	stxa	%l2, [%g0] 0x4b		! core EE: ceen
	membar	#Sync
	set	0x00f0000800, %l0	! CE victim line (bench-injected)
	ldx	[%l0], %l1		! expect exactly one tt 0x63
	membar	#Sync
	! wait for the trap counter == 1, bounded (fail on timeout)
	set	0x2000, %l4
waitce:
	set	0x00f0000500, %l5
	ldx	[%l5], %l3
	cmp	%l3, 1
	be	%xcc, cedone
	 nop
	deccc	%l4
	bne	waitce
	 nop
	ba	fail
	 nop
cedone:
	mov	1, %l4
	stx	%l4, [%l7-8]		! context-done sentinel (0x5f8)
	membar	#Sync

	! ---- phase A: ESR bank0 twice, back-to-back ------------------
	setx	0xAB00000000, %l0, %l1
	ldxa	[%l1] 0x15, %l2
	ldxa	[%l1] 0x15, %l3
	mov	0xA, %l4
	stx	%l4, [%l7]
	membar	#Sync

	! ---- phase B: ESR bank0 then bank1 ---------------------------
	setx	0xAB00000040, %l0, %l5
	ldxa	[%l1] 0x15, %l2
	ldxa	[%l5] 0x15, %l3
	mov	0xB, %l4
	stx	%l4, [%l7+8]
	membar	#Sync

	! ---- phase C: EE bank0 write 3, read back twice --------------
	! NOTE: this write ENABLES error reporting - but the victim was
	! already consumed, and no further victim reads happen, so no
	! trap can fire even with EE=3.  Recording context is unchanged.
	setx	0xAA00000000, %l0, %l1
	mov	3, %l2
	stxa	%l2, [%l1] 0x15
	membar	#Sync
	ldxa	[%l1] 0x15, %l2
	set	0x00f0000650, %l4
	stx	%l2, [%l4]
	ldxa	[%l1] 0x15, %l3
	set	0x00f0000658, %l4
	stx	%l3, [%l4]
	membar	#Sync
	and	%l2, 3, %l2
	cmp	%l2, 3
	bne	%xcc, fail
	 nop
	and	%l3, 3, %l3
	cmp	%l3, 3
	bne	%xcc, fail
	 nop
	mov	0xC, %l4
	stx	%l4, [%l7+16]
	membar	#Sync

	! ---- phase D: cacheable memory ops between ESR reads ---------
	setx	0xAB00000000, %l0, %l1
	ldxa	[%l1] 0x15, %l2
	set	0x00f0000700, %l4
	set	0x55, %l5
	stx	%l5, [%l4]
	ldx	[%l4], %l5
	ldxa	[%l1] 0x15, %l3
	mov	0xD, %l4
	stx	%l4, [%l7+24]
	membar	#Sync

	! ---- phase E: membar #Sync between ESR reads -----------------
	ldxa	[%l1] 0x15, %l2
	membar	#Sync
	ldxa	[%l1] 0x15, %l3
	mov	0xE, %l4
	stx	%l4, [%l7+32]
	membar	#Sync

	mov	10, %l7
	ta	0x00			! master pass
	nop

fail:
	mov	0xF0, %l4
	stx	%l4, [%l7+40]
	membar	#Sync
	ta	0x01			! fail
	nop

! ==================================================================
! tt 0x63 handler (correcting error) - ras_ceue shape: increments
! ce_count, drops ceen for exactly-once, retry.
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
