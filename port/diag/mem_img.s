! Read the preloaded pattern line in the DRAM window and report the raw
! value through a store the bench logs.  This isolates the *fill* data
! path: lines written by the diag itself are masked by write-allocate +
! byte merge, so a wrong chunk order still reads back correctly.  A line
! that comes straight from the image is the only honest probe.
#define THREAD_MASK 0x1
	.section .text
	.global main
main:
	set	0xf0000000, %g1		! buf: PA 0x0f000000, PA[39]=0
	ldx	[%g1], %g2
	! RED window address: sethi cannot reach 0xfff0_0000_00 in one step,
	! build it as 0xfff00200 << 8 = 0xfff0020000.
	set	0xfff00200, %o1
	sllx	%o1, 8, %o1
	add	%o1, 8, %o2		! 0xfff0020008, logged but not the verdict
	st	%g2, [%o2]		! low  32 bits of the line word
	srlx	%g2, 32, %g3
	st	%g3, [%o2 + 4]		! high 32 bits
	ta	0x00
	 nop

	.section .drambuf,"aw",@progbits
	.global buf
buf:	.word	0x11223344, 0x55667788
