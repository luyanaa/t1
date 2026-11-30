! Two stores to one line, then exit.  If this wedges, the second store to an
! already-written line is the trigger by itself (no following fill needed).
#define THREAD_MASK 0x1
	.section .text
	.global main
main:
	set	0xf0000000, %g1
	set	0x11110000, %l4
	set	0x22220000, %l5
	ldx	[%g1], %g2		! fill the line
	stx	%l4, [%g1]		! store #1, word0
	stx	%l5, [%g1+8]		! store #2, word1, same line
	ldx	[%g1], %g3		! read it back
	ta	0x00
	 nop
