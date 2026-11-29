! =====================================================================
! Four-thread shared-L2 memory test for the minimal T1 port harness.
!
! Each thread writes a private line, drains its store buffer with a
! membar, reads the line back and compares.  All four lines are 64 B
! apart in the same 4 KB page, so the four store misses hit one L2 bank
! at the same time - that is the point: per-thread miss buffers, the
! fill return path and ST_ACK arbitration all have to sort them out.
!
! Second pass: every thread writes a line 8 KB above its own line (same
! bank, different tag) and then re-reads the first line, so at least one
! of the four original lines has to be evicted and written back to the
! DRAM model before it can be read again.
!
!   make -C port diag-build DIAG=port/diag/mt_mem.s
!   vvp ... +boot_mem=port/build/diag/mt_mem/mt_mem.mem +threads=4
!
! THREAD_MASK must match the number of threads started by the bench.
! =====================================================================

#define THREAD_MASK 0xf

	.section .text
	.global main
main:
	th_fork(mt_label)
	ta	0x01			! T_BAD_TRAP: TID not in THREAD_MASK

! --- thread 0: line 0x00f0010000, alias 0x00f0012000 ------------------
mt_label_0:
	set	0x00f0010000, %o0
	set	0x00f0012000, %o1
	sethi	%hi(0x11115000), %g2
	or	%g2, 0x678, %g2		! 0x11115678
	sethi	%hi(0x11117000), %g3
	or	%g3, 0x678, %g3		! 0x11117678
	ba	mt_body
	 nop

! --- thread 1: line 0x00f0010040, alias 0x00f0012040 ------------------
mt_label_1:
	set	0x00f0010040, %o0
	set	0x00f0012040, %o1
	sethi	%hi(0x22225000), %g2
	or	%g2, 0x678, %g2		! 0x22225678
	sethi	%hi(0x22227000), %g3
	or	%g3, 0x678, %g3		! 0x22227678
	ba	mt_body
	 nop

! --- thread 2: line 0x00f0010080, alias 0x00f0012080 ------------------
mt_label_2:
	set	0x00f0010080, %o0
	set	0x00f0012080, %o1
	sethi	%hi(0x33335000), %g2
	or	%g2, 0x678, %g2		! 0x33335678
	sethi	%hi(0x33337000), %g3
	or	%g3, 0x678, %g3		! 0x33337678
	ba	mt_body
	 nop

! --- thread 3: line 0x00f00100c0, alias 0x00f00120c0 ------------------
mt_label_3:
	set	0x00f00100c0, %o0
	set	0x00f00120c0, %o1
	sethi	%hi(0x44445000), %g2
	or	%g2, 0x678, %g2		! 0x44445678
	sethi	%hi(0x44447000), %g3
	or	%g3, 0x678, %g3		! 0x44447678
	ba	mt_body
	 nop

! --- common body ----------------------------------------------------
! %o0 = own line, %o1 = aliasing line, %g2 = value, %g3 = alias value
mt_body:
	stx	%g2, [%o0]		! line fill + write, L2 store miss
	membar	#Sync			! wait for the store buffer to drain
	ldx	[%o0], %o2
	cmp	%o2, %g2
	bne	bad
	 nop

	stx	%g3, [%o1]		! same bank, different tag
	membar	#Sync
	ldx	[%o0], %o2		! original line must survive the eviction
	cmp	%o2, %g2
	bne	bad
	 nop
	ldx	[%o1], %o2
	cmp	%o2, %g3
	bne	bad
	 nop

	ta	0x00			! T_GOOD_TRAP -> thread_status_mem
	 nop
bad:
	ta	0x01			! T_BAD_TRAP -> fail code 0xf
	 nop
