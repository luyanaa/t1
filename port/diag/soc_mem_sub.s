! Subword store byte-lane merge test for the round-34 small SoC.
! Derived from port/diag/mem_sub.s; the L2 eviction half is omitted
! because the small SoC has no L2 (every store is an IOB RMW into the
! external AXI SRAM model).  Checks that byte/halfword/word stores at
! unaligned offsets within a 16B/64B line land in the correct big-endian
! PCX lanes and read back through ldx.
#define THREAD_MASK 0x1
	.section .text
	.global main
main:
	set	0xf0004000, %g1		! line base
	set	0x11110000, %l4
	stx	%l4, [%g1]		! word0 = 0x11110000
	set	0x00000005, %l6
	set	0x00000006, %l7
	set	0x00000708, %o0
	set	0x090a0b0c, %o1
	stb	%l6, [%g1+8]
	stb	%l7, [%g1+9]
	sth	%o0, [%g1+10]
	st	%o1, [%g1+12]
	ldx	[%g1+8], %g2
	set	0x05060708, %g3
	sllx	%g3, 32, %g3
	set	0x090a0b0c, %g4
	or	%g3, %g4, %g3
	cmp	%g2, %g3
	bne	bad
	 nop

	! word store at +4 (lane offset 4) and byte store at +7
	set	0x11223344, %g5
	st	%g5, [%g1+4]
	set	0x000000aa, %g6
	stb	%g6, [%g1+7]
	ldx	[%g1], %g2
	setx	0x11110000112233aa, %g7, %g3
	cmp	%g2, %g3
	bne	bad
	 nop

	! halfword store at +2
	set	0x0000beef, %g5
	sth	%g5, [%g1+2]
	ldx	[%g1], %g2
	setx	0x1111beef112233aa, %g7, %g3
	cmp	%g2, %g3
	bne	bad
	 nop

	ta	0x00
	 nop
bad:	ta	0x01
	 nop
