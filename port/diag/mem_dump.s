! Dump the 64B line at PA 0x0f000000 by reading it through the L2 and
! re-storing each doubleword to PA 0x0f000100 (also in the DRAM window, so
! the store is served by the L2 and the bench only observes it).  Every
! store prints "Q STL2 pa=.. data=..", so the whole line shows up in the log
! without touching the uncached RED window.
! The image preloads 64B of distinct words at offset 0, so every chunk
! and every dword inside a chunk is checkable.
#define THREAD_MASK 0x1
	.section .text
	.global main
main:
	set	0xf0000000, %g1		! source line
	set	0xf0000100, %o2		! log line, same window
	mov	8, %l3
1:	ldx	[%g1], %g2
	stx	%g2, [%o2]
	add	%g1, 8, %g1
	add	%o2, 8, %o2
	deccc	%l3
	bne	1b
	 nop
	ta	0x00
	 nop

	.section .drambuf,"aw",@progbits
	.global buf
buf:	.word	0x01020304, 0x05060708, 0x090a0b0c, 0x0d0e0f10
	.word	0x11121314, 0x15161718, 0x191a1b1c, 0x1d1e1f20
	.word	0x21222324, 0x25262728, 0x292a2b2c, 0x2d2e2f30
	.word	0x31323334, 0x35363738, 0x393a3b3c, 0x3d3e3f40
