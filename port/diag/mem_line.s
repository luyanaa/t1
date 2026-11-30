! Dump the whole 64B line at PA 0x0f000000 as the L2 delivers it.
! Eight ldx + sixteen 32-bit stores into the RED window, so every word
! shows up in the bench log.  The image preloads 0x1122334455667788 at
! offset 0 and zeros elsewhere; any chunk order, byte lane or "fill never
! happened" bug is visible in the dumped words.
#define THREAD_MASK 0x1
	.section .text
	.global main
main:
	set	0xf0000000, %g1
	set	0xfff00200, %o1
	sllx	%o1, 8, %o1		! 0xfff0020000
	add	%o1, 16, %o2		! 0xfff0020010: log area
	mov	8, %l3
1:	ldx	[%g1], %g2
	st	%g2, [%o2]
	srlx	%g2, 32, %g3
	st	%g3, [%o2 + 4]
	add	%g1, 8, %g1
	add	%o2, 8, %o2
	deccc	%l3
	bne	1b
	 nop
	ta	0x00
	 nop

	.section .drambuf,"aw",@progbits
	.global buf
buf:	.word	0x11223344, 0x55667788
