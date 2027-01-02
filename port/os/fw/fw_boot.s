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

! Reset entries: tt 0x01 power-on-reset, 0x02 watchdog, 0x03 externally
! initiated, 0x04 software initiated.  Hardware evidence (round 63 F1):
! the T1 thread starts fetching at TBA+0x20 for POR - tt 0x01, not the
! tt 0x02 the legacy harness comment suggested.  All four reset slots
! enter the same reset flow, which is also the only correct treatment:
! a reset must reinitialize regardless of which reset type fired.
	.macro FW_SLOT_RESET
	ba	fw_start
	 nop
	 nop
	 nop
	 nop
	 nop
	 nop
	 nop
	.endm

	.org 0x20			! tt 0x01 - power-on reset (the real entry)
Power_On_Reset:
	FW_SLOT_RESET

	.org 0x40			! tt 0x02 - watchdog reset
	FW_SLOT_RESET

	! fill remaining hw slots + the ta slots lazily: any other trap
	! lands at its vector, which aliases into fw_bad_trap through the
	! default slots below.  Use .org sparingly: the ta slots start at
	! TBA+0x2000.
	.org 0x60			! tt 0x03 - externally initiated reset
	FW_SLOT_RESET
	.org 0x80			! tt 0x04 - software initiated reset
	FW_SLOT_RESET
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

	! register window state is architecturally UNDEFINED after POR
	! (round-63 F2 evidence: the first C save trapped window-fill).
	! Establish the canonical empty-octet state at cwp=0 before any
	! save/restore: NWINDOWS=8 on T1, so cansave=6 canrestore=0
	! otherwin=0 cleanwin=7, wstate normal+other zeroed, fprs off.
	wrpr	%g0, 0, %cwp
	wrpr	%g0, 6, %cansave
	wrpr	%g0, 0, %canrestore
	wrpr	%g0, 0, %otherwin
	wrpr	%g0, 7, %cleanwin
	wrpr	%g0, 0, %wstate
	wr	%g0, 0, %fprs

	! %tba = our vector table base (PA == VA here, sign-extended)
	setx	0xfffff0000000, %l1, %l0
	wrpr	%l0, %g0, %tba

	! stack for the C firmware: the bss-resident fw_stack region,
	! SPARCv9 stack bias 2047 applied (a 64-bit %sp must be biased).
	! Keep 16-byte alignment through the bias.
	setx	fw_stack_top, %l1, %l2
	sub	%l2, 2047, %sp

	! hand off to the C main flow; it never returns
	call	fwmain
	 nop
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

	.section .bss
	.align 16
fw_stack:
	.skip	16384
fw_stack_top:
