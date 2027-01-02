! =====================================================================
! cache_jump (round 63, kboot22/23 wedge isolation, matrix revision):
! three independent DRAM-resident bodies isolate WHICH aspect of the
! firmware sequence traps.  Each body is entered once; markers:
!   '1' start          '2' copies done       '3' icache+dcache enabled
!   'A' body-A entered (no membar)           'a' body-A survived
!   'B' body-B entered (membar mid-loop)     'b' body-B survived
!   'C' body-C entered (returns to RED)      '6' back in RED + PASS
! Verdict matrix:
!   freeze/trap before A  -> jump-into-DRAM mechanism
!   trap in A             -> cached DRAM execution fundamentally broken
!   trap in B, not A      -> membar in cached execution
!   trap in C, not A/B    -> the return jump into the RED window
! =====================================================================
#define THREAD_MASK 0x1
	.section .text
	.global main

#define MARK(ch) \
	setx	0xfff0021000, %l1, %l0		; \
	mov	ch, %l1				; \
	stb	%l1, [%l0]			; \
	membar	#Sync

	! copy N doublewords from %l2-src to %l3-dst
#define COPYN(srcsym, dstpa, ndw) \
	setx	srcsym, %l1, %l2			; \
	setx	dstpa, %l1, %l3			; \
	mov	ndw, %l4			; \
1:	ldx	[%l2], %l5			; \
	stx	%l5, [%l3]			; \
	add	%l2, 8, %l2			; \
	add	%l3, 8, %l3			; \
	sub	%l4, 1, %l4			; \
	cmp	%l4, 0				; \
	bne	%xcc, 1b			; \
	 nop

main:
	ta	0x2e
	nop
	cmp	%o1, 0
	bne	%xcc, slave_idle
	 nop

	mov	1, %l7
	MARK(0x31)			! '1'

	! copies must cover whole bodies: 24 doublewords each is a
	! generous bound for these small bodies incl. setx expansions.
	COPYN(body_a, 0x1000000, 24)
	COPYN(body_b, 0x1000200, 24)
	COPYN(body_c, 0x1000400, 24)
	membar	#Sync

	mov	2, %l7
	MARK(0x32)			! '2'

	mov	3, %l2
	stxa	%l2, [%g0] 0x45		! icache+dcache on, MMU off
	membar	#Sync

	mov	3, %l7
	MARK(0x33)			! '3'

	! phase A: DRAM execution, NO membar, returns via local jump
	setx	0x1000000, %l1, %l2
	jmp	%l2
	 nop

	.align 8
after_a:
	mov	4, %l7
	! phase B: same but with membar in the loop
	setx	0x1000200, %l1, %l2
	jmp	%l2
	 nop

	.align 8
after_b:
	mov	5, %l7
	! phase C: full firmware sequence incl. membar, return to RED
	setx	0x1000400, %l1, %l2
	jmp	%l2
	 nop

	.align 8
back_in_red:
	mov	6, %l7
	MARK(0x36)			! '6'
	stxa	%g0, [%g0] 0x45		! caches back off
	membar	#Sync

	! phase D (round-63 high-PA probe): the kboot22/23 freezes cluster
	! at PA 0x8004000 while cache_jump's 0x1000000 bodies pass -
	! possibly a DRAM/AXI addressing hole above some PA bound.  Direct
	! uncached store+load+verify at a ladder of high PAs; each PA gets
	! its own marker nibble pair written to the console before the
	! probe so a freeze is attributable.  step codes:
	!   0x40..0x43 probe index in %l7 high nibble.
	mov	0x40, %l7
	MARK(0x44)			! 'D' ladder start
	setx	0x8004000, %l1, %l2	! THE kboot freeze address
	call	probe_pa
	 nop
	mov	0x41, %l7
	setx	0x17c0000, %l1, %l2	! alternate copy candidate
	call	probe_pa
	 nop
	mov	0x42, %l7
	setx	0x3fff000, %l1, %l2	! just below 64MB
	call	probe_pa
	 nop
	mov	0x43, %l7
	setx	0x7fff000, %l1, %l2	! just below 128MB
	call	probe_pa
	 nop
	MARK(0x45)			! 'E' ladder complete

	mov	10, %l7
	ta	0x00			! master pass
	nop

! probe_pa(%l2 = pa): store 0xdead0000|index, load back, compare.
! clobbers %l3,%l4,%l5.  On mismatch: store 'X' to console, then the
! index+actual byte to %l7-bit-positioned cell, and fail.
probe_pa:
	mov	0xdead, %l4
	sllx	%l4, 16, %l4
	or	%l4, %l7, %l4		! pattern = dead00xx
	stx	%l4, [%l2]
	membar	#Sync
	ldx	[%l2], %l5
	cmp	%l5, %l4
	be	%xcc, 1f
	 nop
	setx	0xfff0021000, %l1, %l3
	mov	0x58, %l4		! 'X' = mismatch marker
	stb	%l4, [%l3]
	membar	#Sync
	mov	0xee, %l7
	ta	0x01			! fail service
	nop
1:	retl
	 nop

slave_idle:
	mov	9, %l7
	ta	0x00
	nop

! ---------------------------------------------------------------------
! body A: write 'A', spin 64 (no membar), write 'a', jump to after_a
	.align 8
body_a:
	setx	0xfff0021000, %l1, %l0
	mov	0x41, %l1
	stb	%l1, [%l0]
	mov	64, %l6
ba_spin:
	sub	%l6, 1, %l6
	cmp	%l6, 0
	bne	%xcc, ba_spin
	 nop
	mov	0x61, %l1
	stb	%l1, [%l0]
	setx	after_a, %l1, %l2
	jmp	%l2
	 nop
	nop
	nop
	nop
	nop

! ---------------------------------------------------------------------
! body B: identical but a membar inside the loop
	.align 8
body_b:
	setx	0xfff0021000, %l1, %l0
	mov	0x42, %l1
	stb	%l1, [%l0]
	mov	64, %l6
bb_spin:
	membar	#Sync
	sub	%l6, 1, %l6
	cmp	%l6, 0
	bne	%xcc, bb_spin
	 nop
	mov	0x62, %l1
	stb	%l1, [%l0]
	setx	after_b, %l1, %l2
	jmp	%l2
	 nop
	nop
	nop
	nop
	nop

! ---------------------------------------------------------------------
! body C: firmware-exact sequence - write 'C', membar, spin with
! membar inside, write 'c', jump back to the RED window
	.align 8
body_c:
	setx	0xfff0021000, %l1, %l0
	mov	0x43, %l1
	stb	%l1, [%l0]
	membar	#Sync
	mov	64, %l6
bc_spin:
	sub	%l6, 1, %l6
	cmp	%l6, 0
	bne	%xcc, bc_spin
	 nop
	mov	0x63, %l1
	stb	%l1, [%l0]
	membar	#Sync
	setx	back_in_red, %l1, %l2
	jmp	%l2
	 nop
	nop
	nop
	nop
	nop
