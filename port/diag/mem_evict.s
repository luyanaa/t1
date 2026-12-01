! Dirty-eviction self-check (three stages).
! L2: index PA[17:8], 12 ways, partition PA[7:6].
!   1. 16 lines at 256KB stride share the set; each is filled, then one
!      doubleword is written, so ways 0..11 hold dirty lines.
!   2. the 13th..16th fills evict; the port must see 8-beat write-backs.
!   3. all 16 lines are read again.  Which ones were evicted is chosen by
!      the replacement policy, not by this test, so every alias is re-read:
!      a victim can only return its pattern if the write-back really
!      committed to memory, a survivor is an L2 hit that must also match.
! Each read-back is stored through the L2 to a log line, so the whole line
! shows up as "Q STL2 pa=.. data=.." lines in the bench log, AND every
! loaded doubleword is compared against the stored pattern (0x11110000+i)
! so a wrong victim, a lost write-back or a fill-data swap traps the diag
! instead of only looking odd in the log.
#define THREAD_MASK 0x1
	.section .text
	.global main
main:
	set	0x40000, %l5		! 256KB stride, PA[17:8] stays 0
	set	0x11110000, %l4
	mov	16, %l3
	set	0xf0000000, %g1		! stage 1+2: fill and dirty 16 aliases
1:	ldx	[%g1], %g2
	stx	%l4, [%g1]
	add	%l4, 1, %l4
	add	%g1, %l5, %g1
	deccc	%l3
	bne	1b
	 nop

	mov	16, %l3
	set	0xf0000000, %g1		! stage 3: re-read every alias
	set	0xf03f0000, %o2		! log line inside the window
	set	0x11110000, %l4		! expected dw: alias i wrote i
2:	ldx	[%g1], %g2
	stx	%g2, [%o2]
	cmp	%g2, %l4
	bne	bad7
	 nop
	add	%g1, %l5, %g1
	add	%o2, 8, %o2
	add	%l4, 1, %l4
	deccc	%l3
	bne	2b
	 nop
	ta	0x00
	 nop
bad7:	ta	0x01
	 nop
