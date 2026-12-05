! ifill_l2 - instruction fills through the real L2: cross-line and repeated.
!
! R7 (roadmap D): extends the P0 smoke (one jump into cached text) into the
! coverage the roadmap item names.  main sits in the RED uncached window
! (PA[39]=1) and jumps into .dramtext, linked at PA 0x0f0100000 (PA[39]=0):
! every fetch of the body is an IMISS to sctag (dest {PA[39],PA[7:6]} = 0),
! transformed into a fill on dram_l2mem and read back as instruction words.
!
! Coverage, all inside the cached body (one add of a distinct line id per
! executed line, checksummed in %l0):
!   cross-line  L01-L08   sequential fall-through across 7 line boundaries
!                         (.balign 64 blocks of exactly 16 words)
!             P2LINE/P2B  branch landing mid-line (word 4), then fall-through
!                         out of the same line into the next
!             P3LINE/P3D  `ba` at the last word of a line: its delay slot is
!                         the FIRST word of the NEXT line
!             LOOPBK      backward branch re-targeting L01 (3 passes: pass 1
!                         misses, passes 2-3 are I$ hits - the small loop
!                         body fits - so fill and hit paths execute the same
!                         instructions)
!   repeated    E1-E3     self-modifying-store refills: first pass executes
!                         the lines; E3R then stores each line's first
!                         doubleword back with IDENTICAL data (checksum-
!                         neutral) and `flush`es the line - the correct T1
!                         use of flush, which is an ordering BARRIER (INT_RQ
!                         broadcast -> INT_RET), NOT an icache invalidate
!                         (OpenSPARCT1_Micro_Arch 2.4.14).  The store is what
!                         invalidates: the L2 directory recorded core0's I$
!                         presence when the line was filled, so the store
!                         acknowledgement carries the invalidation
!                         (invctl.v:474-494 stpkt + IINV/word-inv).  The
!                         re-execution re-misses every line: forced refills
!                         through the L2 of lines already seen, visible in
!                         the bench log as a second fill per E-line.
!             C0-C5       six text lines at 4KB stride alias one I$ set
!                         (4-way): the 4-pass cascade evicts itself, so every
!                         pass re-misses and refills from the L2 - repeated
!                         fills of the same lines, visible in the bench log
!                         as repeated Q IFILL captures for the cascade PAs.
! The checksum compare before ta 0 makes corrupted fill data (a wrong
! immediate in an add, or a broken control instruction) trap the diag
! instead of only looking odd in the log.  The identity-store scheme keeps
! the checksum exact: bytes 0-7 of each E line are two copies of the same
! add instruction, so storing back the first doubleword changes nothing.
!
! Deferred (not this round): cross-core/L2-eviction invalidation of the I$
! - a coherence-path feature, tracked with the SMP/coherence roadmap items.
#define THREAD_MASK 0x1
	.section .text
	.global main
main:
	mov	0, %l0			! checksum accumulator
	mov	3, %l3			! loop passes (L01-LOOPBK)
	mov	4, %l4			! cascade passes (C0-C5)
	mov	0, %l5			! E-line refill-pass flag
	mov	1, %g2			! enable the icache (ASI_LSU_CTL_REG bit 0).
	stxa	%g2, [%g0] 0x45		! The boot shim never writes it, so it is
					! still at its reset value 0 (lsu_dctldp.v:
					! lsuctl_ctlbits_wr_data & ~lctl_rst) and
					! lsu_ifu_icache_en = ctl_reg[0] & ~redmode
					! (lsu_dctl.v:1895) is 0: every fill then
					! completes WITHOUT installing (uncached_fill,
					! ifqctl.v:791/834) and every word re-misses -
					! the I$ was never enabled in the port bench
					! before this diag.  Bit 1 (D$) stays 0: the
					! data-cache side is a separate roadmap gap.
	set	0xf0100000, %g1		! PA 0x0f0100000: cacheable, fits 32b, canonical
	jmp	%g1
	 nop

	.section .dramtext,"ax",@progbits

! -------------------------------------------------------- pass loop
	.balign 64
L01:	add	%l0, 0x11, %l0
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop					! w15: falls through into L02
L02:	add	%l0, 0x12, %l0
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
L03:	add	%l0, 0x13, %l0
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
L04:	add	%l0, 0x14, %l0
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
L05:	add	%l0, 0x15, %l0
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
L06:	add	%l0, 0x16, %l0
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
L07:	add	%l0, 0x17, %l0
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
L08:	add	%l0, 0x18, %l0
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	ba	P2MID
	 nop

! ------------------------------------------------ mid-line landing (w4)
	.balign 64
P2LINE:	nop					! w0-w3 never executed
	nop
	nop
	nop
P2MID:	add	%l0, 0x21, %l0			! w4: branch lands mid-line
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop					! w15: falls through into P2B
P2B:	add	%l0, 0x22, %l0
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	ba	P3LINE
	 nop

! --------------------------------------- delay slot in the NEXT line
	.balign 64
P3LINE:	add	%l0, 0x31, %l0
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	ba	LOOPBK				! w15: branch at the line edge
P3D:	add	%l0, 0x32, %l0			! w0 of next line: the DELAY SLOT
	nop					! w1-w15 never executed
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop

! ------------------------------------------------- backward loop branch
	.balign 64
LOOPBK:	add	%l0, 0x41, %l0
	deccc	%l3
	bne	L01
	 nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop					! final pass falls through into EP0

! ------------------------- epilogue: flush-forced refills of E1-E3
EP0:	set	E1, %g1				! free-size block
	jmp	%g1
	 nop
	.balign 64
E1:	add	%l0, 0x61, %l0
	add	%l0, 0x61, %l0			! duplicate: bytes 0-7 are two
	sub	%l0, 0x61, %l0			! copies of the add + its undo,
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop					! falls through into E2
	.balign 64
E2:	add	%l0, 0x62, %l0
	add	%l0, 0x62, %l0			! duplicate: bytes 0-7 are two
	sub	%l0, 0x62, %l0			! copies of the add + its undo,
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop					! falls through into E3
E3:	add	%l0, 0x63, %l0
	add	%l0, 0x63, %l0
	sub	%l0, 0x63, %l0
	cmp	%l5, 0
	be	E3R				! first pass: SMC-invalidate and re-execute
	 nop
	ba	C0				! second pass: on to the cascade
	 nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop

	.balign 64				! own line: the invalidations must not
E3R:	mov	1, %l5				! invalidate the line they run in.
	set	E1, %g1				! Self-modifying-store invalidate,
	ldx	[%g1], %g3			! checksum-neutral: rewrite each
	stx	%g3, [%g1]			! line's first doubleword with its
	flush	%g1				! own data, then flush = barrier
	set	E2, %g1				! (the architected pairing).  The
	ldx	[%g1], %g3			! store hits the L2 directory's
	stx	%g3, [%g1]			! I$ presence vector, so the ack
	flush	%g1				! carries the icache invalidate.
	set	E3, %g1
	ldx	[%g1], %g3
	stx	%g3, [%g1]
	flush	%g1
	set	E1, %g1
	jmp	%g1
	 nop

! --------------------- cascade: six same-set aliases at 4KB stride, 4 passes
	.balign 4096
C0:	add	%l0, 0x71, %l0
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	ba	C1
	 nop
	.balign 4096
C1:	add	%l0, 0x72, %l0
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	ba	C2
	 nop
	.balign 4096
C2:	add	%l0, 0x73, %l0
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	ba	C3
	 nop
	.balign 4096
C3:	add	%l0, 0x74, %l0
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	ba	C4
	 nop
	.balign 4096
C4:	add	%l0, 0x75, %l0
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	ba	C5
	 nop
	.balign 4096
C5:	add	%l0, 0x76, %l0
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	nop
	deccc	%l4
	bne	C0
	 nop
	ba	FINL
	 nop

! ------------------------------------------------------- verdict
	.balign 64
FINL:	set	0x11c1, %l6
	cmp	%l0, %l6
	bne	bad9
	 nop
	ta	0x00
	 nop
bad9:	ta	0x01
	 nop
