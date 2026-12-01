#define THREAD_MASK 0x1
	.section .text
	.global main
main:
	set	0xf0000000, %g1
	set	0x11110000, %l4
	set	0x22220000, %l5
	set	0x55, %l6
	set	0x55000000, %l7
	sllx	%l7, 32, %l7
	stx	%l4, [%g1]
	stb	%l6, [%g1 + 8]
	ldx	[%g1], %g3
	cmp	%g3, %l4
	bne	bad
	 nop
	ldub	[%g1 + 8], %g3
	cmp	%g3, %l6
	bne	bad
	 nop
	ldx	[%g1 + 8], %g3
	cmp	%g3, %l7
	bne	bad
	 nop
	ta	0x00
	 nop
bad:	ta	0x01
	 nop
