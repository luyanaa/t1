! =====================================================================
! Round 39 firmware boot-handoff payload (preloaded at PA 0x00f0000400).
! Entered by soc_boot.s `boot` command with:
!   %o0 = descriptor PA 0x00f0000000
!   %o1 = memory base   0x00f0000000
!   %o2 = memory size   0x0000000000010000
! Verifies the handoff arguments, writes status word 2 to the SoC status
! sink (tb_soc_fw observes the boot handoff), then halts the thread.
! =====================================================================

	.macro SETXVA sym, tmp, rd
	 setx	\sym, \tmp, \rd
	 mov	-1, \tmp
	 sllx	\tmp, 48, \tmp
	 or	\rd, \tmp, \rd
	.endm

	.section .text, "ax"
	.global _start
_start:
	setx	0x00000000f0000000, %g1, %g4
	cmp	%o0, %g4
	bne	payload_bad
	 nop
	cmp	%o1, %g4
	bne	payload_bad
	 nop
	setx	0x0000000000010000, %g1, %g4
	cmp	%o2, %g4
	bne	payload_bad
	 nop
	or	%g0, 2, %g3
	setx	0x000000fff0020000, %g1, %g2
	stx	%g3, [%g2]
	membar	#Sync
payload_halt:
	rd	%asr26, %g1
	wr	%g1, 1, %asr26
	 nop
	ba	payload_halt
	 nop
payload_bad:
	or	%g0, 3, %g3
	setx	0x000000fff0020000, %g1, %g2
	stx	%g3, [%g2]
	membar	#Sync
	ba	payload_halt
	 nop
