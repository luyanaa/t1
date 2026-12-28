! =====================================================================
! Minimal standalone SoC boot program (round 32).
!
! Linked by soc_boot.ld at:
!   VA 0xfffff0000000  .vectors  trap table (0x200 slots x 0x20 = 0x4000)
!   VA 0xfffff0004000  .boot     reset preamble + pass/fail/trap handlers
!   VA 0xfffff0008000  .text     boot tests (all inside the 64KB ROM
!                                window, PA 0xfff000xxxx)
!   VA 0xfffff0020000  .tstatus  thread_status_mem (status sink in IOB)
!
! The boot program runs on thread 0 only (single CPX reset packet), in
! TL0 privileged non-RED mode, with MMU left off (VA low 40 bits == PA).
! It performs three functional checks:
!   1. UART loopback through 0xfff0021000: transmit 0xA5, poll TXSTAT,
!      poll RXDATA for valid, verify byte, verify the read cleared valid.
!   2. Timer through 0xfff0022000: read COUNTER, write COMPARE, verify
!      COMPARE readback, poll STATUS pending, write STATUS to clear,
!      verify cleared.
!   3. Cacheable DRAM round-trip at PA 0x00f0000000 through the
!      sctag-facing bridge into t1_axi_mem / AXI: aligned stx/ldx
!      round-trip, then stb partial store (RMW full-line write path),
!      verifying the merged word.
!   4. Round-37 IRQ/error block at 0xfff0023000: ERR_MASK RW check,
!      timer and UART hardware interrupts delivered through CPX INT_RET
!      type 00 (tt 0x60 handler clears the peripheral source, INRR and
!      remembers the received UART byte), and final IRQ_STATUS clear.
! PASS writes status 0x1 (upper32==0), FAIL any diagnostic/trap writes
! 0xf00000001; both then halt through ASR26 bit0.
! =====================================================================

	.macro SETXVA sym, tmp, rd
	 setx	\sym, \tmp, \rd
	 mov	-1, \tmp
	 sllx	\tmp, 48, \tmp
	 or	\rd, \tmp, \rd
	.endm

	! 32-byte trap slot: branch first, delay-slot nop, rest zero.
	! The trailing words are never executed (the branch is taken), so
	! zeros keep the ROM image sparse in the word generator.
	.macro SLOT target
	 ba	\target
	 nop
	 .skip 24, 0
	.endm

	.section .vectors, "ax"
	.global Power_On_Reset

	! tt 0x00 (offset 0x00): reserved -> fail
	SLOT proc_bad_trap

	! tt 0x01 (offset 0x20): reset fetch slot used by the core
	SLOT boot_main

	! tt 0x02 (offset 0x40): POR/RST slot
Power_On_Reset:
	SLOT boot_main

	! tt 0x03 .. 0x5f : unhandled -> fail
	.rept 0x5d
	SLOT proc_bad_trap
	.endr

	! tt 0x60 : hardware interrupt (timer/UART/error CPX INT_RET)
	SLOT proc_hwint_trap

	! tt 0x61 .. 0x0ff : unhandled -> fail
	.rept 0x9f
	SLOT proc_bad_trap
	.endr

	! tt 0x100 .. 0x1ff : software `ta` slots -> fail (boot uses none)
	.rept 0x100
	SLOT proc_bad_trap
	.endr

! =====================================================================
! boot body + handlers (.boot, PA 0xfff0004000)
! =====================================================================
	.section .boot, "ax"
	.global boot_main
boot_main:
	setx	0xfffff0000000, %g1, %g2
	wrpr	%g2, 0, %tba
	 wrhpr	%g2, 0, %htba
	rdhpr	%hpstate, %l1
	 wrhpr	%l1, 0x820, %hpstate
	wrpr	%g0, 0, %tl
	 wrpr	%g0, 0, %cwp
	 wrpr	%g0, 0, %gl
	mov	0x16, %g1
	 wrpr	%g1, 0, %pstate
	wr	%g0, 0, %ccr
	 wr	%g0, 0x80, %asi
	SETXVA	main, %g1, %g2
	jmp	%g2
	 nop

	.align 32
	.global boot_pass
boot_pass:
	or	%g0, 1, %g3
	SETXVA	thread_status_mem, %g1, %g2
	stx	%g3, [%g2]
	membar	#Sync
	 rd %asr26, %g1
boot_pass_loop:
	rd	%asr26, %g1
	wr	%g1, 1, %asr26
	 nop
	ba	boot_pass_loop
	 nop

	.align 32
	.global boot_fail
boot_fail:
	or	%g0, 0xf, %g4
	sllx	%g4, 0x20, %g4
	or	%g4, 1, %g4
	SETXVA	thread_status_mem, %g1, %g2
	stx	%g4, [%g2]
	membar	#Sync
boot_fail_loop:
	rd	%asr26, %g1
	wr	%g1, 1, %asr26
	 nop
	ba	boot_fail_loop
	 nop

	.align 32
	.global proc_bad_trap
proc_bad_trap:
	rd	%asr26, %g1
	srl	%g1, 0x8, %g1
	and	%g1, 0x1f, %g1
	or	%g0, 1, %g3
	sll	%g3, %g1, %g3
	or	%g0, 0xf, %g4
	sllx	%g4, 0x20, %g4
	or	%g4, %g3, %g4
	SETXVA	thread_status_mem, %g1, %g2
	stx	%g4, [%g2]
	membar	#Sync
proc_bad_trap_loop:
	rd	%asr26, %g1
	wr	%g1, 1, %asr26
	 nop
	ba	proc_bad_trap_loop
	 nop

	.align 32
	.global proc_hwint_trap
proc_hwint_trap:
	! Read IOB IRQ_STATUS (PA 0xfff0023000): [2] error, [1] uart, [0] timer.
	setx	0xfff0023000, %g1, %g2
	ldx	[%g2], %g3
	! error source (not enabled by this boot, still clear cleanly)
	btst	4, %g3
	bz	1f
	 nop
	setx	0xfff0023018, %g1, %g2	! ERR_STATUS
	ldx	[%g2], %g4
	setx	0xfff0023028, %g1, %g2	! ERR_CLEAR W1C
	stx	%g4, [%g2]
1:
	btst	2, %g3
	bz	2f
	 nop
	setx	0xfff0021010, %g1, %g2	! UART RXDATA (read clears rx_valid)
	ldx	[%g2], %g4
	or	%g4, %g0, %l5		! save received byte for main
	add	%l6, 1, %l6		! uart irq count
2:
	btst	1, %g3
	bz	3f
	 nop
	setx	0xfff0022010, %g1, %g2	! TIMER STATUS (W bit0=1 clears)
	or	%g0, 1, %g1
	stx	%g1, [%g2]
	add	%l7, 1, %l7		! timer irq count
3:
	! clear TLU INRR (ASI 0x72: write zeros clears pending bits)
	stxa	%g0, [%g0] 0x72
	membar	#Sync
	retry
	 nop

! =====================================================================
! test program (.text, PA 0xfff0008000)
! =====================================================================
	.section .text, "ax"
	.global main
main:
	! Cache MMIO word addresses in locals.  All are 40-bit RED-window
	! PAs; zero-extended they satisfy the canonical-VA check (bits
	! 63:47 all zero) and their low 40 bits reach the IOB decoder.
	setx	0xfff0021000, %g1, %l0		! UART TXDATA
	setx	0xfff0021008, %g1, %l1		! UART TXSTAT
	setx	0xfff0021010, %g1, %l2		! UART RXDATA
	setx	0xfff0022000, %g1, %l3		! TIMER COUNTER
	setx	0xfff0022008, %g1, %l4		! TIMER COMPARE
	setx	0xfff0022010, %g1, %l5		! TIMER STATUS

	! ---------------- 1. UART loopback ---------------------------
	or	%g0, 0xA5, %g1
	stx	%g1, [%l0]		! TXDATA <- 0xA5, starts a frame
uart_txwait:
	ldx	[%l1], %g1		! TXSTAT
	andcc	%g1, 1, %g2
	bnz	uart_txwait
	 nop
uart_rxwait:
	ldx	[%l2], %g1		! RXDATA (this read clears valid)
	andcc	%g1, 0x100, %g2
	be	uart_rxwait
	 nop
	and	%g1, 0xff, %g3
	cmp	%g3, 0xA5
	bne	boot_fail
	 nop
	and	%g1, 0x100, %g3
	cmp	%g3, 0x100
	bne	boot_fail
	 nop
	ldx	[%l2], %g1		! second read must report valid=0
	andcc	%g1, 0x100, %g2
	bnz	boot_fail
	 nop

	! ---------------- 2. timer compare / pending ----------------
	ldx	[%l3], %g1		! c0
	add	%g1, 0x400, %g2		! expected = c0 + 1024
	stx	%g2, [%l4]		! COMPARE <- expected
	ldx	[%l4], %g3		! COMPARE readback
	xor	%g3, %g2, %g4
	srlx	%g4, 32, %g5
	or	%g4, %g5, %g4
	tst	%g4
	bnz	boot_fail
	 nop
timer_wait:
	ldx	[%l5], %g1		! STATUS
	andcc	%g1, 1, %g2
	be	timer_wait
	 nop
	or	%g0, 1, %g1
	stx	%g1, [%l5]		! clear pending
	ldx	[%l5], %g1		! must read back cleared
	andcc	%g1, 1, %g2
	bnz	boot_fail
	 nop

	! ---------------- 3. cacheable DRAM through AXI ------------
	setx	0x00000000f0000000, %g1, %l6	! DRAM line (PA[39]=0)
	setx	0x1122334455667788, %g1, %g2
	stx	%g2, [%l6]		! full-line RMW / write path
	ldx	[%l6], %g4
	xor	%g4, %g2, %g5
	srlx	%g5, 32, %g7
	or	%g5, %g7, %g5
	tst	%g5
	bnz	boot_fail
	 nop
	! byte store into the same line: RMW merges one byte lane
	or	%g0, 0xAA, %g1
	stb	%g1, [%l6+3]
	ldx	[%l6], %g4
	setx	0x112233AA55667788, %g1, %g2
	xor	%g4, %g2, %g5
	srlx	%g5, 32, %g7
	or	%g5, %g7, %g5
	tst	%g5
	bnz	boot_fail
	 nop

	! ---------------- 4. IRQ / error register block ------------
	! Reset counters used by proc_hwint_trap (l5=uart byte, l6=uart
	! count, l7=timer count).  IRQ_STATUS must initially be clear.
	or	%g0, 0, %l5
	or	%g0, 0, %l6
	or	%g0, 0, %l7
	setx	0xfff0023000, %g1, %g2	! IRQ_STATUS
	ldx	[%g2], %g1
	andcc	%g1, 7, %g0
	bnz	boot_fail
	 nop
	! ERR_MASK read/write/clear software path
	setx	0xfff0023020, %g1, %g2	! ERR_MASK
	or	%g0, 0x55, %g1
	stx	%g1, [%g2]
	ldx	[%g2], %g3
	cmp	%g3, 0x55
	bne	boot_fail
	 nop
	stx	%g0, [%g2]
	! Timer hardware interrupt (vector 16) through CPX INT_RET
	setx	0xfff0023008, %g1, %g2	! IRQ_ENABLE
	or	%g0, 1, %g1
	stx	%g1, [%g2]
	ldx	[%l3], %g1		! COUNTER
	add	%g1, 0x400, %g2
	stx	%g2, [%l4]		! arm COMPARE
timer_irq_wait:
	andcc	%l7, %l7, %g0
	be	timer_irq_wait
	 nop
	cmp	%l7, 1
	bne	boot_fail
	 nop
	setx	0xfff0023008, %g1, %g2
	stx	%g0, [%g2]		! disable IRQ
	setx	0xfff0023000, %g1, %g2
	ldx	[%g2], %g1		! status must be clear
	andcc	%g1, 5, %g0
	bnz	boot_fail
	 nop
	! UART RX hardware interrupt (vector 17) through CPX INT_RET
	setx	0xfff0023008, %g1, %g2
	or	%g0, 2, %g1
	stx	%g1, [%g2]
	or	%g0, 0x3C, %g1
	stx	%g1, [%l0]		! UART TXDATA starts frame/delivery
uart_irq_wait:
	andcc	%l6, %l6, %g0
	be	uart_irq_wait
	 nop
	cmp	%l6, 1
	bne	boot_fail
	 nop
	and	%l5, 0xff, %g1		! byte captured by IRQ handler
	cmp	%g1, 0x3C
	bne	boot_fail
	 nop
	setx	0xfff0023008, %g1, %g2
	stx	%g0, [%g2]		! disable IRQ
	setx	0xfff0023000, %g1, %g2
	ldx	[%g2], %g1
	andcc	%g1, 7, %g0
	bnz	boot_fail
	 nop

	! ---------------- PASS --------------------------------------
	ba	boot_pass
	 nop

! =====================================================================
! thread_status_mem: linked at PA 0xfff0020000 (MMIO status sink);
! the image word itself is filtered out of the ROM by the generator.
! =====================================================================
	.section .tstatus, "aw"
	.global thread_status_mem
	.align 8
thread_status_mem:
	.xword	0
