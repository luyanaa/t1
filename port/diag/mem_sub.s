! Subword store merging, checked through a real dirty eviction.
! L2: index PA[17:8], 12 ways, partition PA[7:6].
!
! Word 0 of every line is written with `stx` (the value the store-intent
! scoreboard already checks).  Word 1 of the first four lines is built from
! four subword stores - byte, byte, halfword, word - so the line the L2
! writes back has to carry the merged bytes at the right lanes:
!
!     stb 5  @+8, stb 6 @+9, sth 0x0708 @+10, st 0x090a0b0c @+12
!     => word1 = 0x05060708_090a0b0c
!
! 16 lines at 256KB stride share the set, so filling them forces dirty
! evictions and every line reaches memory through a write-back.
#define THREAD_MASK 0x1
	.section .text
	.global main
main:
	set	0x40000, %l5			! 256KB stride, PA[17:8] stays 0
	set	0xf0000000, %g1
	set	0x11110000, %l4
	set	0x00000005, %l6			! byte 0 of word 1
	set	0x00000006, %l7			! byte 1
	set	0x00000708, %o0			! halfword at +10
	set	0x090a0b0c, %o1			! word at +12
	mov	4, %l3
1:	ldx	[%g1], %g2			! fill
	stx	%l4, [%g1]			! word 0, doubleword store
	stb	%l6, [%g1+8]
	stb	%l7, [%g1+9]
	sth	%o0, [%g1+10]
	st	%o1, [%g1+12]
	add	%l4, 1, %l4
	add	%g1, %l5, %g1
	deccc	%l3
	bne	1b
	 nop

	mov	12, %l3
2:	ldx	[%g1], %g2			! fill
	stx	%l4, [%g1]
	add	%l4, 1, %l4
	add	%g1, %l5, %g1
	deccc	%l3
	bne	2b
	 nop

	mov	16, %l3
	set	0xf0000000, %g1			! re-read every alias
	set	0xf03f0000, %o2			! log line inside the window
3:	ldx	[%g1], %g2
	stx	%g2, [%o2]
	add	%g1, %l5, %g1
	add	%o2, 8, %o2
	deccc	%l3
	bne	3b
	 nop
	ta	0x00
	 nop
