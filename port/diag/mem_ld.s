! Load-only test: the data the core reads out of the L2 must match what
! the DRAM model holds, on a cold fill, on a repeat access that should
! hit the tag array, and on a line that is also being instruction-fetched.
! The old version compared against %g2, which on this port holds the
! diag entry PC, not a data value.
#define THREAD_MASK 0x1
	.section .text
	.global main
main:
	set	0x00f0030000, %o0	! nothing ever wrote this: model reads zero
	ldx	[%o0], %g3
	cmp	%g3, 0			! cold fill out of DRAM
	bne	bad
	 nop
	ldx	[%o0], %g3
	cmp	%g3, 0			! second pass, L2 tag hit
	bne	bad
	 nop
	set	buf, %o0		! word baked into the image, same line as code
	ldx	[%o0], %g3
	cmp	%g3, 0
	bne	bad
	 nop
	ta	0x00
	 nop
bad:	ta	0x01
	 nop
	.align 8
buf:	.word 0,0
