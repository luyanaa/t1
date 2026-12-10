! =====================================================================
! CONTROL variant of cas_pressure.s (arch 4.1): identical miss-buffer
! saturation pressure - same victim line, same 16-alias cyclic burst,
! same round count, same no-membar timing - but the victim operations
! are plain stx/ldx instead of CASXA pairs.  Purpose: separate
!   (i)  a CAS-pairing-specific deadlock/corruption
! from
!   (ii) a general fill/completion loss under miss-buffer saturation.
! If this control wedges the same way, the mechanism is NOT atomic-
! specific and the investigation redirects to the fill completion
! path.  If it passes while cas_pressure reproduces, the CAS pairing
! chain is implicated by elimination.
! Victim value alternates A -> B -> A per round exactly like the
! CAS version so L2 dirty/writeback behavior matches.
! =====================================================================
#define THREAD_MASK 0x1
	.section .text
	.global main
main:
	set	xword0, %l4		! victim address (drambuf base)
	set	0x40000, %l5		! 256KB stride (set+bank constant)
	mov	16, %l6			! round count
	setx	0xe0e0e0e0e0e0e0e0, %l3, %i0	! victim value A
	setx	0xe1e1e1e1e1e1e1e1, %l3, %i1	! victim value B

round:
	! ---- step 1: store B over A (same dirtying as the CAS write).
	mov	1, %l7
	stx	%i1, [%l4]

	! ---- step 2: 16-alias saturation burst, NO membar afterwards.
	add	%l4, %l5, %g4		! victim + 256KB = first alias
	mov	12, %l2
1:	ldx	[%g4], %g5		! clean load, fills the bank
	add	%g4, %l5, %g4
	deccc	%l2
	bne	1b
	 nop
	! NO MEMBAR - same pressure window as cas_pressure.

	! ---- step 3: immediate dependent load + store-back of A into
	! the saturated bank (the closest non-atomic analog of the
	! pressure-window victim access).
	mov	2, %l7
	ldx	[%l4], %l1
	cmp	%l1, %i1		! must read B
	bne	bad
	 nop
	stx	%i0, [%l4]

	! ---- step 4: settle and verify memory content exactly.
	membar	0x40
	mov	3, %l7
	ldx	[%l4], %l1
	cmp	%l1, %i0		! memory must hold A again
	bne	bad
	 nop

	deccc	%l6
	bne	round
	 nop

	ta	0x00			! all 16 rounds passed
	 nop

bad:	set	0x00f0020000, %o1
	st	%l7, [%o1]		! failing step number, for the bench log
	ta	0x01
	 nop

	.align 8
	.section .drambuf,"aw",@progbits
	.global xword0
xword0:	.xword	0xe0e0e0e0e0e0e0e0
