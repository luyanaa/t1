#define THREAD_MASK 0x1
	.section .text
	.global main
main:
	set	0xf0000000, %g1
	set	0x11110000, %l4
	set	0x22220000, %l5
	stx	%l4, [%g1]
	ldx	[%g1], %g3
	cmp	%g3, %l4
	bne	bad
	 nop
	stx	%l5, [%g1 + 8]
	ldx	[%g1], %g3
	cmp	%g3, %l4
	bne	bad
	 nop
	ldx	[%g1 + 8], %g3
	cmp	%g3, %l5
	bne	bad
	 nop
	ta	0x00
	 nop
bad:	ta	0x01
	 nop
