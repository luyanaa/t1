! Dirty-eviction 17-alias round-trip diagnostic (L2 12-way -> 16-way).
! L2 index PA[17:8], partition PA[7:6].  All 17 aliases share index 0 and
! bank 0 at 256KB stride.  Each alias is loaded, then one doubleword is
! written (dirty).  The 17th alias forces eviction on both geometries
! (1 victim / 5 victims at first pass), and every alias is then re-read
! and compared so each evicted survivor must round-trip through DRAM
! write-back/fill with the stored pattern.  The exact first-pass eviction
! count is measured separately by mem_evict17.s.
#define THREAD_MASK 0x1
	.section .text
	.global main
main:
	set	0x40000, %l5		! 256KB stride, PA[17:8] and PA[7:6] fixed
	set	0x11110000, %l4
	mov	17, %l3
	set	0xf0000000, %g1		! stage 1: fill and dirty 17 aliases
1:	ldx	[%g1], %g2
	stx	%l4, [%g1]
	add	%l4, 1, %l4
	add	%g1, %l5, %g1
	deccc	%l3
	bne	1b
	 nop

	mov	17, %l3
	set	0xf0000000, %g1		! stage 2: re-read every alias
	set	0x11110000, %l4
2:	ldx	[%g1], %g2
	cmp	%g2, %l4
	bne	bad7
	 nop
	add	%g1, %l5, %g1
	add	%l4, 1, %l4
	deccc	%l3
	bne	2b
	 nop
	ta	0x00
	 nop
bad7:	ta	0x01
	 nop
