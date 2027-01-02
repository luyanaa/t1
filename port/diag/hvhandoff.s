! =====================================================================
! hvhandoff (round 63): exact firmware kernel-handoff replication with
! per-step console markers.  kboot27/28 evidence: immediately after the
! 'jumping to kernel' message, a trap vectors to the PRIVILEGED table
! slot 5 (%tba+0xa0) even with hpstate ENB=1 - impossible for a guest
! trap under the sun4v contract, implicating a FIRMWARE-side fault in
! the handoff sequence itself.  Each step gets a marker byte:
!   '1' start                '2' sun4v seed entries written (idx 62/63)
!   '3' contexts zeroed      '4' LSU CR 0xf written
!   '5' pstate 0x16 written  '6' hpstate 0x800 written (guest state)
!   '7' jump target REACHED (translation + fetch at the seeded page)
!   '8' back + PASS
! The digit at which output stops names the faulting step.
! =====================================================================
	.section .text
	.global main

#define MARK(ch) \
	setx	0xfff0021000, %l1, %l0		; \
	mov	ch, %l1				; \
	stb	%l1, [%l0]			; \
	membar	#Sync

main:
	ta	0x2e
	nop
	cmp	%o1, 0
	bne	%xcc, slave_idle
	 nop

	mov	1, %l7
	MARK(0x31)			! '1'

	! --- RED window lock entries, exactly as fw_boot.s writes them ---
	! (sun4u format, entry 0 indexed) - the hypothesis under test is
	! whether these entries actually serve GUEST-state RED fetches.
	mov	0x30, %l3
	setx	0x0000fffff0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50		! ITLB tag: VA=RED window, ctx 0
	setx	0xe00000fff0000042, %l4, %l6	! RED data TTE + L
	stxa	%l6, [%g0] 0x55		! ITLB entry 0
	setx	0x0000fffff0000000, %l4, %l5
	stxa	%l5, [%l3] 0x58		! DTLB tag
	stxa	%l6, [%g0] 0x5d		! DTLB entry 0
	membar	#Sync

	! --- replicate fw seed write: tag + data, sun4v format bit10 ----
	! target page: VA=PA 0x800000 (2nd granule, inside DRAM, unused
	! by this diag's own image), TTE = FW_TTE_4MB_BASE shape with
	! phys 0x800000, entries 62/63 (I/D).
	mov	0x30, %l3
	setx	0x0000000000800000, %l1, %l5	! tag: VA 0x800000 ctx 0
	stxa	%l5, [%l3] 0x50		! ITLB tag access
	setx	0xe0000000080000fb, %l1, %l6	! TTE: V+L+cp/cv/p/w + size3 (4MB) | phys
	mov	62, %l4
	sllx	%l4, 3, %l4
	or	%l4, 0x400, %l4		! idx<<3 | bit10 format select
	stxa	%l6, [%l4] 0x55		! ITLB entry 62
	setx	0x0000000000800000, %l1, %l5
	stxa	%l5, [%l3] 0x58		! DTLB tag access
	mov	63, %l4
	sllx	%l4, 3, %l4
	or	%l4, 0x400, %l4
	stxa	%l6, [%l4] 0x5d		! DTLB entry 63
	membar	#Sync

	mov	2, %l7
	MARK(0x32)			! '2'

	! --- context zeroing ------------------------------------------------
	mov	8, %l1
	stxa	%g0, [%l1] 0x21
	mov	0x10, %l1
	stxa	%g0, [%l1] 0x21
	membar	#Sync

	mov	3, %l7
	MARK(0x33)			! '3'

	! --- LSU CR 0xf -----------------------------------------------------
	mov	0xf, %l1
	stxa	%l1, [%g0] 0x45
	membar	#Sync

	mov	4, %l7
	MARK(0x34)			! '4'

	! --- copy a landing pad into the target page, then handoff writes --
	! pad content: infinite loop writing nothing - reaching it is the
	! proof; use marker '7' via a store first.
	setx	pad_src, %l1, %l2
	setx	0x800000, %l1, %l3
	mov	6, %l4
1:	ldx	[%l2], %l5
	stx	%l5, [%l3]
	add	%l2, 8, %l2
	add	%l3, 8, %l3
	sub	%l4, 1, %l4
	cmp	%l4, 0
	bne	%xcc, 1b
	 nop
	membar	#Sync

	! pstate 0x16 (PRIV|PEF|IE per OF contract)
	mov	0x16, %l1
	wrpr	%l1, 0x0, %pstate

	mov	5, %l7
	MARK(0x35)			! '5'

	! hpstate ENB=1 PRIV=0 - THE guest state transition.
	! Micro-markers: 'a' survives wrhpr itself, 'b' survives membar.
	mov	0x800, %l1
	wrhpr	%l1, %g0, %hpstate
	MARK(0x61)			! 'a'
	membar	#Sync
	MARK(0x62)			! 'b'

	mov	6, %l7
	MARK(0x36)			! '6'

	! the handoff jump: fetch from the seeded page as a guest
	setx	0x800000, %l1, %l2
	jmp	%l2
	 nop

	.align 8
pad_src:
	! pad body: write '7' to console, then restore hyperprivilege and
	! jump back for PASS.  Runs as guest (PRIV=0): the console store
	! is a normal physical store - fine; the wrhpr needs hpriv, so
	! instead of wrhpr just jump back - the RED page is covered by
	! the firmware's own locked ctx0 entries... NO - this is a diag,
	! the RED entries are NOT pre-installed here.  Simplest: the pad
	! spins after writing '7'; reaching '7' at all proves the chain.
	setx	0xfff0021000, %l1, %l0
	mov	0x37, %l1
	stb	%l1, [%l0]
	membar	#Sync
2:	ba	2b
	 nop
	nop
	nop

slave_idle:
	mov	9, %l7
	ta	0x00
	nop
