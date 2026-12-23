! Multi-bank dirty-eviction self-check (round 30 signoff item:
! multi-bank dirty eviction).  mem_evict covers ONE bank/set; this
! diag pressures ALL FOUR banks concurrently.
! L2: index PA[17:8], 12 ways, partition PA[7:6] (bank select).
!   1. k-loop 0..15, inner bank-loop 0..3: line at
!      base + bank*64 + k*256KB is filled then one doubleword written.
!      bank*64 selects PA[7:6] (64B line granule), the 256KB stride
!      keeps PA[17:8]=0, so each bank accumulates 16 dirty aliases of
!      the same set - ways 0..11 fill, aliases 13..16 evict IN EVERY
!      BANK AT THE SAME TIME.
!   2. all 64 aliases are re-read.  Eviction victims are replacement-
!      policy chosen, so every alias is re-read: a victim can only
!      return its pattern if the write-back really committed, a
!      survivor is an L2 hit that must also match.
! Pattern per alias: 0x22220000 + bank*16 + k, so a cross-bank fill
! swap, a lost write-back or a wrong victim traps the diag.
! Read-backs are stored through the L2 into a log window (set 0x300,
! no alias collision) so the log carries Q STL2 lines as in mem_evict,
! AND every loaded doubleword is compared in-register.
#define THREAD_MASK 0x1
	.section .text
	.global main
main:
	set	0x40000, %l5		! 256KB stride: PA[17:8] and PA[7:6] fixed
	set	0xf0000000, %l6		! base
	clr	%l1			! row index k
	mov	16, %l3			! k loop: 16 aliases per bank
1:
	mov	4, %l2			! bank loop
	mov	%l6, %g1		! bank base: base + bank*64
	set	0x22220000, %l4
	add	%l4, %l1, %l4		! pattern (bank,k) = 0x22220000+bank*16+k
2:
	ldx	[%g1], %g2		! fill
	stx	%l4, [%g1]		! dirty one dw
	add	%l4, 16, %l4		! next bank's pattern
	add	%g1, 64, %g1		! next bank (PA[7:6] += 1)
	deccc	%l2
	bne	2b
	 nop
	add	%l6, %l5, %l6		! next alias row (k+1)*256KB
	inc	%l1
	deccc	%l3
	bne	1b
	 nop

	! stage 2: re-read all 64 aliases and compare
	set	0xf0000000, %l6
	set	0xf03f0000, %o2		! log window: PA[17:8]=0x300, no collision
	clr	%l1
	mov	16, %l3
3:
	mov	4, %l2
	mov	%l6, %g1
	set	0x22220000, %l4
	add	%l4, %l1, %l4
4:
	ldx	[%g1], %g2
	stx	%g2, [%o2]		! log through L2
	cmp	%g2, %l4
	bne	bad7
	 nop
	add	%l4, 16, %l4
	add	%g1, 64, %g1
	add	%o2, 8, %o2
	deccc	%l2
	bne	4b
	 nop
	add	%l6, %l5, %l6
	inc	%l1
	deccc	%l3
	bne	3b
	 nop
	ta	0x00
	 nop
bad7:	ta	0x01
	 nop
