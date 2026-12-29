! =====================================================================
! Round 39 multithread reset/wake + interrupt-target self-test firmware.
!
! Thread 0 boots from the IOB initial reset packet, then:
!   - queues THREAD_RESET for threads 1 and 2 (MMIO 0xfff0024000)
!   - polls THREAD_PENDING until both reset packets are delivered
!   - queues THREAD_WAKE (resume type 11) for threads 1 and 2
!   - polls pending clear
!   - sets IRQ_TARGET=1, enables timer IRQ, arms TIMER COMPARE
!   - delays, writes status word 1 from tid 0, then halts.
!
! Each worker thread (tid 1/2) diverges on the ID in %asr26[12:8]:
!   - writes status 0x100|tid (reset/alive) to thread_status_mem
!   - halts via the T1 %asr26 TCR halt idiom
!   - after the resume packet wakes it, writes status 0x200|tid
!   - spins waiting for the timer hardware interrupt
! The hardware interrupt CPX INT_RET is targeted at tid 1 by IRQ_TARGET;
! tid 1's tt 0x60 handler clears the timer source + INRR and writes
! status 0x300|1 before retry.
!
! tb_soc_mt checks the real-core status events and ordering.  The bench
! drives the core through t1_soc_top's PCX/CPX seam with no AXI traffic.
! =====================================================================
	.macro SETXVA sym, tmp, rd
	 setx	\sym, \tmp, \rd
	 mov	-1, \tmp
	 sllx	\tmp, 48, \tmp
	 or	\rd, \tmp, \rd
	.endm

	.macro SLOT target
	 ba	\target
	 nop
	 .skip 24, 0
	.endm

	.section .vectors, "ax"
	.global Power_On_Reset, vector_table
vector_table:
	SLOT proc_bad_trap		! tt 0x00
	SLOT boot_main			! tt 0x01 reset fetch
Power_On_Reset:
	SLOT boot_main			! tt 0x02 POR
	.rept 0x5d
	SLOT proc_bad_trap
	.endr
	SLOT proc_hwint_trap		! tt 0x60 hw interrupt
	.rept 0x9f
	SLOT proc_bad_trap
	.endr
	.rept 0x100
	SLOT proc_bad_trap
	.endr

	.section .boot, "ax"
	.global boot_main
boot_main:
	SETXVA	vector_table, %g1, %g2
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
	! Branch every reset-fetched thread to its role by ID.
	rd	%asr26, %g1
	 srl	%g1, 8, %g1
	and	%g1, 0x1f, %l4		! global id (cpuid 0 + tid)
	tst	%l4
	bnz	worker
	 nop
	SETXVA	main0, %g1, %g2
	jmp	%g2
	 nop

	.align 4
worker:
	! alive status = 0x100 | tid
	or	%l4, 0x100, %g3
	SETXVA	thread_status_mem, %g1, %g2
	stx	%g3, [%g2]
	membar	#Sync
	! halt this thread; resume continues at the next instruction
	rd	%asr26, %g1
	wr	%g1, 1, %asr26
	 nop
	! resumed: wake status = 0x200 | tid
	or	%l4, 0x200, %g3
	SETXVA	thread_status_mem, %g1, %g2
	stx	%g3, [%g2]
	membar	#Sync
	! Halt again so the idle worker generates no PCX/ROM traffic;
	! the targeted hardware interrupt is allowed to wake this thread
	! and enter the tt 0x60 handler.
	rd	%asr26, %g1
	wr	%g1, 1, %asr26
	 nop
worker_spin:
	ba	worker_spin
	 nop

	.align 4
main0:
	! local addresses
	setx	0xfff0024000, %g1, %l0	! THREAD_CTL page (word0 reset)
	setx	0xfff0023000, %g1, %l1	! IRQ page
	setx	0xfff0022000, %g1, %l2	! timer COUNTER
	! queue reset for threads 1 and 2, wait for delivery
	or	%g0, 0x6, %g1
	stx	%g1, [%l0]
wait_reset_sent:
	ldx	[%l0], %g2		! word0 = THREAD_RESET pending
	andcc	%g2, 0x6, %g0
	bnz	wait_reset_sent
	 nop
	! give worker threads time to execute their alive write + halt
	setx	0x10, %g1, %g3
delay_reset:
	subcc	%g3, 1, %g3
	bnz	delay_reset
	 nop
	! queue wake/resume for threads 1 and 2
	add	%l0, 8, %g4		! THREAD_WAKE word1
	or	%g0, 0x6, %g1
	stx	%g1, [%g4]
wait_wake_sent:
	ldx	[%g4], %g2
	andcc	%g2, 0x6, %g0
	bnz	wait_wake_sent
	 nop
	setx	0x10, %g1, %g3
delay_wake:
	subcc	%g3, 1, %g3
	bnz	delay_wake
	 nop
	! IRQ_TARGET word6 at IRQ page+0x30 = tid 1
	add	%l1, 0x30, %g4
	or	%g0, 1, %g1
	stx	%g1, [%g4]
	! IRQ_ENABLE word1 = timer (bit0)
	add	%l1, 8, %g4
	or	%g0, 1, %g1
	stx	%g1, [%g4]
	! arm timer compare = counter + 0x200
	ldx	[%l2], %g1
	add	%g1, 0x80, %g2
	stx	%g2, [%l2 + 8]
	! delay long enough for timer + targeted IRQ handler
	setx	0x10, %g1, %g3
delay_irq:
	subcc	%g3, 1, %g3
	bnz	delay_irq
	 nop
	! thread0 done marker: status 0x1
	or	%g0, 1, %g3
	SETXVA	thread_status_mem, %g1, %g2
	stx	%g3, [%g2]
	membar	#Sync
main0_halt:
	rd	%asr26, %g1
	wr	%g1, 1, %asr26
	 nop
	ba	main0_halt
	 nop

	.align 4
proc_hwint_trap:
	! Read IOB IRQ_STATUS; timer is bit0.
	setx	0xfff0023000, %g1, %g2
	ldx	[%g2], %g3
	btst	1, %g3
	bz	1f
	 nop
	setx	0xfff0022010, %g1, %g2
	or	%g0, 1, %g1
	stx	%g1, [%g2]		! clear timer STATUS pending
1:
	! clear TLU INRR and return
	stxa	%g0, [%g0] 0x72
	membar	#Sync
	! report interrupt handled from this thread: 0x300 | tid
	rd	%asr26, %g1
	 srl	%g1, 8, %g1
	and	%g1, 0x1f, %g1
	or	%g1, 0x300, %g4
	SETXVA	thread_status_mem, %g1, %g2
	stx	%g4, [%g2]
	membar	#Sync
	retry
	 nop

proc_bad_trap:
proc_bad_loop:
	ba	proc_bad_loop
	 nop

	.section .tstatus, "aw"
	.global thread_status_mem
	.align 8
thread_status_mem:
	.xword	0
