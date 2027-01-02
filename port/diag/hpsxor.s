! hpsxor (round 63): measure wrhpr write semantics directly.
! hpstate starts 0x4 (PRIV, diags-proven).  Write/readback sequence:
!   step1: write 0x4,   rdhpr -> print low nibble of readback
!   step2: write 0x800, rdhpr -> print low nibble of readback[11:8]
!   step3: write 0x0,   rdhpr -> print low nibble of readback
! XOR-with-old predicts: step1 reads 0 (4^4), step2 0x8, step3 0x8.
! REPLACE predicts:      step1 reads 4, step2 0x8, step3 0.
! Readbacks go to thread-local DRAM cells (hex digit per cell).
	.section .text
	.global main
main:
	ta	0x2e
	nop
	cmp	%o1, 0
	bne	%xcc, slave_idle
	 nop

	! readback helper: write low-hex-digit of %l3 to console
	mov	1, %l7
	wrhpr	%g0, 0x4, %hpstate	! write 0x4
	rdhpr	%hpstate, %l3
	call	emithex
	 nop
	mov	2, %l7
	wrhpr	%g0, 0x804, %hpstate	! ENB=1, PRIV KEPT
	rdhpr	%hpstate, %l3
	srlx	%l3, 8, %l3
	call	emithex
	 nop
	mov	3, %l7
	! discrimination: if '8' printed above, ENB activation is fine
	! and dropping PRIV is the killer.  now drop PRIV:
	wrhpr	%g0, 0x800, %hpstate
	rdhpr	%hpstate, %l3
	srlx	%l3, 8, %l3
	call	emithex
	 nop
	! restore sane hyperpriv state before pass-exit
	wrhpr	%g0, 0x0, %hpstate
	mov	10, %l7
	ta	0x00
	nop

emithex:
	and	%l3, 0xf, %l3
	cmp	%l3, 10
	bl	%xcc, 1f
	 nop
	add	%l3, 0x57, %l3		! a-f
	ba	2f
	 nop
1:	add	%l3, 0x30, %l3		! 0-9
2:	setx	0xfff0021000, %l1, %l0
	stb	%l3, [%l0]
	membar	#Sync
	retl
	 nop

slave_idle:
	mov	9, %l7
	ta	0x00
	nop
