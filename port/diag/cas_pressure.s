! =====================================================================
! CAS-under-miss-buffer-saturation pressure diag (arch 4.1 reproduction
! vehicle).  R8 showed: 16 same-set aliases + CASXA wedged
! INTERMITTENTLY, 13 aliases + membar passed.  The RTL chain (recon,
! arch-4.1): CAS2 is readied through a fixed-pipeline-delay copy of
! the miss-buffer insertion pointer valid only when the pair is
! exactly 2 pipe stages apart (sctag_mbctl.v:1944-2026); atomics
! bypass the mbfull admission gate (sctag_arbctl.v:1124-1133); a
! saturated insertion is silently dropped while mb_count increments
! anyway.  Intermittent means the original diag asked once and
! sometimes got unlucky.  This diag asks 16 times, every round
! identical:
!   1. CASXA victim A -> B (hit in L2)
!   2. 16 same-set aliases by clean loads (saturate the victim's
!      bank miss buffer; 256KB stride keeps PA[17:8] AND PA[7:6]
!      constant, cyclic scan of 16 lines in a 12-way set keeps them
!      missing every round)
!   3. NO MEMBAR - immediate CASXA B -> A, inserted into the fill
!      burst exactly like the R8 wedge setup
!   4. settle, verify rd at each CASXA AND memory content with ldx.
!      CASXA overwrites rd with the old value, so the memory check
!      compares against constants, never against rd.
! PASS = all 16 rounds complete with correct data.  FAIL = wrong
! data (mis-paired CAS2 corruption signature).  WEDGE = drain
! timeout in the bench with the microstate probe.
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
	! ---- step 1: CASXA victim A -> B (memory holds A).
	mov	1, %l7
	mov	%i0, %g3		! compare = A
	mov	%i1, %l0		! swap-in = B
	casxa	[%l4] 0x80, %g3, %l0
	cmp	%l0, %i0		! rd must return the OLD value A
	bne	bad
	 nop

	! ---- step 2: 16-alias saturation burst, NO membar afterwards.
	! Same 16 aliases every round: they share ONE set in a 12-way
	! L2, so the cyclic scan thrashes replacement - after round 1
	! the lines never all reside and the burst keeps missing.  All
	! addresses stay inside the 4MB DRAM window (victim at the
	! drambuf base 0xf0000000, top alias at +3.75MB).
	add	%l4, %l5, %g4		! victim + 256KB = first alias
	mov	16, %l2
1:	ldx	[%g4], %g5		! clean load, fills the bank
	add	%g4, %l5, %g4
	deccc	%l2
	bne	1b
	 nop
	! NO MEMBAR HERE - the whole point of the pressure vehicle.

	! ---- step 3: immediate CASXA B -> A into the saturated bank.
	mov	2, %l7
	mov	%i1, %g3		! memory now holds B
	mov	%i0, %l0		! swap A back in
	casxa	[%l4] 0x80, %g3, %l0
	cmp	%l0, %i1		! rd must return B
	bne	bad
	 nop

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
