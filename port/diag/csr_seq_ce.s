! =====================================================================
! csr_seq_ce.s - arch 4.2 context experiment, level 1:
! does L2 error RECORDING activity (no trap delivery) break
! back-to-back CSR read serialization?
!
! csr_ldxa_seq.s passes clean in both modes - the serialization
! defect is not unconditional.  The R14 wedge context had three
! ingredients this ladder separates:
!   (1) CE/UE error recording activity in the sctag ESR pipeline
!       (ESR latching happens even with the EE gate OFF -
!       sctag_decc_ctl.v:286-295 records regardless; the gate only
!       controls reporting)
!   (2) trap delivery into the core (tt 0x63/0x32 handlers)
!   (3) X-laden ESR data poisoning the diag's own control flow
!       (R14 mechanism A - eliminated here by construction: read
!       values are never branch/compared on)
! This variant exercises (1) WITHOUT (2): the CE victim is read with
! the EE gate at its reset value 0, so the error is logged in the
! sctag ESR but never reported and no trap fires.  Then the exact
! csr_ldxa_seq phase battery runs.  If it wedges, recording activity
! alone suffices to break CSR serialization and the defect is in the
! sctag CSR/error interaction.  If it passes, level 2 (trap delivery
! in the context) is implicated.
! Requires +ras_inject (bench preloads + corrupts the victim lines).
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

	! ---- context: CE victim read with EE=0 (reset state) ---------
	! error is RECORDED in sctag ESR but never reported, no trap.
	set	0x00f0000800, %l0	! CE victim line (bench-injected)
	ldx	[%l0], %l1		! SECDED-corrected, silent by design
	membar	#Sync
	! give the sctag recording pipeline a few cycles, then proceed
	set	0x20, %l4
1:	deccc	%l4
	bne	1b
	 nop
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
