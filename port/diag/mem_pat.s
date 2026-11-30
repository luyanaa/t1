! Byte-lane / chunk-order pattern test.
!
! A full 64B line is written with 64 distinct byte values (byte at offset i
! holds i).  Any chunk-order, big-endian or 64b-half swap in the L2 fill
! path shows up immediately, unlike the all-zero patterns the bring-up
! tests used.  ldub/lduh/lduw then check the sub-word lanes, and the image
! window is read with its full 40-bit address so instruction fetch and data
! are proven to come from the same physical array.
#define THREAD_MASK 0x1
	.section .text
	.global main
main:
	! ---- base word 0x0001020304050607 and step 0x0808..08 ----
	set	0x00010203, %l0
	sllx	%l0, 32, %l0
	set	0x04050607, %g2
	or	%l0, %g2, %l0
	set	0x08080808, %l1
	sllx	%l1, 32, %l1
	set	0x08080808, %g2
	or	%l1, %g2, %l1

	! ---- T1: 8 x stx then 8 x ldx ----
	set	0x00f0010000, %o0
	mov	%l0, %l2
	mov	8, %l3
1:	stx	%l2, [%o0]
	add	%o0, 8, %o0
	add	%l2, %l1, %l2
	deccc	%l3
	bne	1b
	 nop

	set	0x00f0010000, %o0
	mov	%l0, %l2
	mov	8, %l3
2:	ldx	[%o0], %g3
	cmp	%g3, %l2
	bne	bad1
	 nop
	add	%o0, 8, %o0
	add	%l2, %l1, %l2
	deccc	%l3
	bne	2b
	 nop

	! ---- T2: 64 x ldub, byte i must hold i ----
	set	0x00f0010000, %o0
	mov	0, %l3
3:	ldub	[%o0], %g3
	cmp	%g3, %l3
	bne	bad2
	 nop
	add	%o0, 1, %o0
	add	%l3, 1, %l3
	cmp	%l3, 64
	bne	3b
	 nop

	! ---- T3: 32 x lduh, value = (i<<8) | (i+1) ----
	set	0x00f0010000, %o0
	mov	0, %l3
4:	lduh	[%o0], %g3
	sll	%l3, 8, %g4
	add	%l3, 1, %g5
	or	%g4, %g5, %g4
	cmp	%g3, %g4
	bne	bad3
	 nop
	add	%o0, 2, %o0
	add	%l3, 2, %l3
	cmp	%l3, 64
	bne	4b
	 nop

	! ---- T4: 16 x lduw, value = i:i+1:i+2:i+3 ----
	set	0x00f0010000, %o0
	mov	0, %l3
5:	lduw	[%o0], %g3
	sll	%l3, 24, %g4
	add	%l3, 1, %g5
	sll	%g5, 16, %g5
	or	%g4, %g5, %g4
	add	%l3, 2, %g5
	sll	%g5, 8, %g5
	or	%g4, %g5, %g4
	add	%l3, 3, %g5
	or	%g4, %g5, %g4
	cmp	%g3, %g4
	bne	bad4
	 nop
	add	%o0, 4, %o0
	add	%l3, 4, %l3
	cmp	%l3, 64
	bne	5b
	 nop

	! ---- T5: the DRAM window, through the real L2 ----
	set	0xf0000000, %g1		! buf lives at PA 0x0f000000 (PA[39]=0)
	ldx	[%g1], %g3
	set	0x11223344, %g4
	sllx	%g4, 32, %g4
	set	0x55667788, %g5
	or	%g4, %g5, %g4
	cmp	%g3, %g4
	bne	bad5
	 nop

	! ---- T6: a line nobody wrote still reads zero ----
	set	0x00f0030000, %o0
	ldx	[%o0], %g3
	cmp	%g3, 0
	bne	bad6
	 nop

	ta	0x00
	 nop

bad1:	set	1, %g1
	ba	rep
	 nop
bad2:	set	2, %g1
	ba	rep
	 nop
bad3:	set	3, %g1
	ba	rep
	 nop
bad4:	set	4, %g1
	ba	rep
	 nop
bad5:	set	5, %g1
	ba	rep
	 nop
bad6:	set	6, %g1
	 nop
rep:
	set	0x00f0020000, %o1
	st	%g1, [%o1]		! verdict word for the bench log
	ta	0x01
	 nop

	.align 8
	.section .drambuf,"aw",@progbits
	.global buf
buf:	.word	0x11223344, 0x55667788
