! =====================================================================
! fw_boot.s - OS platform firmware skeleton (round 63+, F0).
!
! F0 scope: correct RED-entry shape (trap table + boot body), banner
! emission to the platform console MMIO page (0xfff0021000 window per
! OS_MEMMAP.md), then a controlled spin.  This file is the seed of the
! boot firmware; the mini-OF client interface, hypercall table and
! kernel handoff grow into it per OS_FIRMWARE_ARCH.md.
!
! Assembled with sparc64-linux-gnu-as -Av9b, linked with fw.ld, imaged
! with elf2hex/diag2hex conventions.  NOTHING here is copied firmware:
! original implementation against the documented T1 reset architecture
! (see t1boot_min.s header for the RED-mode entry contract).
! =====================================================================

	.section .vectors, "ax"
	.global Power_On_Reset

! Hardware trap slots: tt*0x20 apart.  Everything except POR goes to a
! fatal handler in the skeleton (the real table grows with F2/F3).
	.macro FW_SLOT_BAD
	ba	fw_bad_trap
	 nop
	 nop
	 nop
	 nop
	 nop
	 nop
	 nop
	.endm

	.org 0x0			! tt 0x00 - reserved
	FW_SLOT_BAD

	.org 0x20			! tt 0x01
	FW_SLOT_BAD

	.org 0x40			! tt 0x02 - power-on reset
Power_On_Reset:
	ba	fw_start
	 nop
	 nop
	 nop
	 nop
	 nop
	 nop
	 nop

	! fill remaining hw slots + the ta slots lazily: any other trap
	! lands at its vector, which aliases into fw_bad_trap through the
	! default slots below.  Use .org sparingly: the ta slots start at
	! TBA+0x2000.
	.org 0x60
	FW_SLOT_BAD
	.org 0x80
	FW_SLOT_BAD
	.org 0xa0
	FW_SLOT_BAD
	.org 0xc0
	FW_SLOT_BAD
	.org 0xe0
	FW_SLOT_BAD
	.org 0x100
	FW_SLOT_BAD
	.org 0x120
	FW_SLOT_BAD
	.org 0x140
	FW_SLOT_BAD
	.org 0x160
	FW_SLOT_BAD
	.org 0x180
	FW_SLOT_BAD
	.org 0x1a0
	FW_SLOT_BAD
	.org 0x1c0
	FW_SLOT_BAD
	.org 0x1e0
	FW_SLOT_BAD

	! ta 0..7 slots at TBA + 0x2000 + n*0x20 (tt 0x100+n)
	.org 0x2000
	FW_SLOT_BAD
	.org 0x2020
	FW_SLOT_BAD
	.org 0x2040
	FW_SLOT_BAD
	.org 0x2060
	FW_SLOT_BAD

	.section .boot, "ax"

fw_start:
	! drop TL to 0 and clear RED so later traps use %tba
	wrpr	%g0, 0, %tl
	rdhpr	%hpstate, %l0
	andn	%l0, 0x20, %l0		! clear HPSTATE.RED (bit 5)
	wrhpr	%l0, %g0, %hpstate

	! %tba = our vector table base (PA == VA here, sign-extended)
	setx	0xfffff0000000, %l1, %l0
	wrpr	%l0, %g0, %tba

	! emit the banner one byte at a time through the console TXDATA
	! register (offset 0x00 of the platform MMIO page).  The bench
	! device layer (C6) answers these stores; before it exists the
	! stores land in the bench's mmio shadow harmlessly.
	setx	0xfff0021000, %l1, %l2		! console page base
	setx	fw_banner, %l1, %l3
fw_emit:
	ldub	[%l3], %l4
	brz,pt	%l4, fw_emit_done
	 nop
	stb	%l4, [%l2]		! CONSOLE_TXDATA
	add	%l3, 1, %l3
	ba	fw_emit
	 nop
fw_emit_done:

	! platform reset request with exit code 0 (offset 0x20) - the
	! bench device layer turns this into end-of-simulation.  Until
	! the device layer exists this is a harmless MMIO store, so fall
	! through to the spin regardless.
	mov	1, %l4
	stx	%l4, [%l2 + 0x20]	! PLATFORM_RESET = exit(0-ish)
fw_spin:
	ba	fw_spin
	 nop

fw_bad_trap:
	! fatal: write '!' to console then spin
	setx	0xfff0021000, %l1, %l2
	mov	0x21, %l4
	stb	%l4, [%l2]
	mov	2, %l4
	stx	%l4, [%l2 + 0x20]	! PLATFORM_RESET = exit(2)
fw_bad_spin:
	ba	fw_bad_spin
	 nop

	.section .data
fw_banner:
	.asciz	"T1-OSFW round63 skeleton alive\n"

	.align 8
