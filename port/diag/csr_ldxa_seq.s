! =====================================================================
! csr_ldxa_seq.s - arch 4.2: back-to-back L2 CSR ldxa serialization
!
! R14 leftover: in the ras_ceue vehicle the SECOND CSR read's return
! was never consumed even after the X-in-ESR flood mechanism was
! masked out ("mechanism B").  That experiment was confounded twice:
! the ESR content itself was X-laden (error-recording sim artifacts),
! and the vehicle was a long error-injection diag.  This reproducer
! isolates the serialization question with CLEAN CSR content:
!   - NO error injection anywhere: nothing in the error-recording
!     datapath ever fires, so no X can be latched into ESR.
!   - read values are NEVER branch/compared on in a way that X could
!     poison control flow; completion IS the verdict.  The wedge
!     symptom under test is literally "the second return is never
!     consumed -> pipeline stalls -> later phases never execute".
!   - phase C uses the EE register (RW) written then read back twice:
!     a known clean value, so data integrity is checked in addition
!     to mere delivery.  (Write EE=3 is harmless here: with no error
!     injection nothing is ever reported.)
!   - phase sentinels at 0x00f0000600+8*phase record progress, so a
!     wedged run still localizes the exact failing phase.
!   - runs standalone, finishing long before the 36.5us CTU artifact
!     point documented in DIAG_STATUS post-D arch 4.1.
!
! Phases (TODO 4.2 letters in comments):
!   A   ESR bank0 read twice, back-to-back           (same-CSR twice)
!   B   ESR bank0 read then bank1 read               (bank0->bank1)
!   C   EE bank0 write, then read twice back-to-back, both == 3
!   D   cacheable memory ops between two ESR reads   (flush bypass)
!   E   membar #Sync between two ESR reads           (ordering flush)
! PASS: all five sentinels land AND phase C's readbacks both equal 3.
! FAIL (explicit): phase C mismatch -> ta 0x01 path.
! WEDGE (implicit): the run never completes - itself the positive
! finding for the serialization defect.
!
! Scratch (uncached DRAM window VA=PA, R12 shape):
!   0x00f0000600 + 8*phase   phase-A..E completion sentinels (0xA..0xE)
!   0x00f0000650             phase C first readback
!   0x00f0000658             phase C second readback
! =====================================================================
#define THREAD_MASK 0xff
	.section .text
	.global main
main:
	! thread id first (smp_xcore precedent)
	ta	0x2e			! T_RD_THID: %o1 = global thread id
	nop
	mov	%o1, %l6
	! ---- minimal translation setup (R12/R14 shape) ---------------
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
	set	0x00f0000600, %l7	! sentinel base

	! ---- phase A: ESR bank0 twice, back-to-back ------------------
	setx	0xAB00000000, %l0, %l1
	ldxa	[%l1] 0x15, %l2
	ldxa	[%l1] 0x15, %l3		! second read, nothing between
	mov	0xA, %l4
	stx	%l4, [%l7]		! sentinel A
	membar	#Sync

	! ---- phase B: ESR bank0 then bank1 ---------------------------
	setx	0xAB00000040, %l0, %l5
	ldxa	[%l1] 0x15, %l2		! bank0
	ldxa	[%l5] 0x15, %l3		! bank1 (stride 0x40, R14-proven)
	mov	0xB, %l4
	stx	%l4, [%l7+8]		! sentinel B
	membar	#Sync

	! ---- phase C: EE bank0 write 3, read back twice --------------
	setx	0xAA00000000, %l0, %l1
	mov	3, %l2
	stxa	%l2, [%l1] 0x15		! EE=3 bank0 (harmless: no errors)
	membar	#Sync
	ldxa	[%l1] 0x15, %l2		! first readback
	set	0x00f0000650, %l4
	stx	%l2, [%l4]		! record raw first readback
	ldxa	[%l1] 0x15, %l3		! second readback, back-to-back
	set	0x00f0000658, %l4
	stx	%l3, [%l4]		! record raw second readback
	membar	#Sync
	! data-integrity check: low bits of both readbacks must be 3.
	! compare only bits [1:0] - EE reg is 2 meaningful bits; upper
	! bits may carry sim-artifact X/Z in this bench (R14 evidence)
	! which must not poison the control flow of the serialization
	! test itself.  X & 3 = X on a poisoned read and the cmp would
	! resolve X -> but if the read is poisoned that IS a failure
	! worth flagging explicitly rather than wedging silently.
	and	%l2, 3, %l2
	cmp	%l2, 3
	bne	%xcc, fail
	 nop
	and	%l3, 3, %l3
	cmp	%l3, 3
	bne	%xcc, fail
	 nop
	mov	0xC, %l4
	stx	%l4, [%l7+16]		! sentinel C
	membar	#Sync

	! ---- phase D: cacheable memory ops between ESR reads ---------
	setx	0xAB00000000, %l0, %l1
	ldxa	[%l1] 0x15, %l2
	set	0x00f0000700, %l4	! cacheable window (CP=1 map)
	set	0x55, %l5
	stx	%l5, [%l4]
	ldx	[%l4], %l5		! cacheable round-trip in between
	ldxa	[%l1] 0x15, %l3		! second CSR read
	mov	0xD, %l4
	stx	%l4, [%l7+24]		! sentinel D
	membar	#Sync

	! ---- phase E: membar #Sync between ESR reads -----------------
	ldxa	[%l1] 0x15, %l2
	membar	#Sync
	ldxa	[%l1] 0x15, %l3
	mov	0xE, %l4
	stx	%l4, [%l7+32]		! sentinel E
	membar	#Sync

	! ---- pass ----------------------------------------------------
	mov	10, %l7
	ta	0x00			! master pass
	nop

fail:
	mov	0xF0, %l4
	stx	%l4, [%l7+40]		! explicit fail sentinel
	membar	#Sync
	ta	0x01			! fail
	nop
