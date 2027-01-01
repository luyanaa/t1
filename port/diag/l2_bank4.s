! =====================================================================
! l2_bank4.s - L2 DATA/TAG path consistency across the four banks.
!
! L2 geometry of record (port/diag/smp_evictinv.s:1-25):
!   4 banks selected by PA[7:6], set index PA[17:8], line address
!   PA[39:6] (64 B line).  The 16-way target preset changes only the
!   WAY count (layout/address mapping is identical), so the same
!   addresses select the same banks in both geometries.
!
! The L2 is WRITE-BACK: a store lands in the L2 (dirty) and reaches
! DRAM only on eviction.  Caches stay at their reset state (D$ off:
! the boot shim never writes LSU CR), so every load is an L2 lookup
! and every store goes straight to the L2.  membar #Sync separates
! the store and load phases (no compiler: GNU as text).
!
! Sub-tests (all single thread, PA=VA, MMU off):
!   A  same tag + same set, four banks: A|(b<<6), b=0..3:
!      0x00f0000000, 40, 80, c0   (tag T, set 0, banks 0..3)
!      Four DISTINCT 64-bit values stored, then all four loaded and
!      checked.  If the banks aliased one shared array, the stores
!      would collide and the loads would all return the last value.
!   B  same bank + same tag, four sets (PA[16] and PA[17] toggled):
!      0x00f0000100 + {0, 0x10000, 0x20000, 0x30000}
!      (set 1, 0x101, 0x201, 0x301; bank 0).  Orthogonal sanity.
!   C  cross-bank, same set (2), different tags (T+1..T+4):
!      0x00f0000200 + (b+1)*0x40000 + b*0x40, b=0..3
!      0x00f0040200, 0x00f0080240, 0x00f00c0280, 0x00f01002c0
!      Per-bank tag/directory arrays: no cross-bank replacement leak.
!   D  write-back visibility: after A's stores, read 32 congruent
!      lines in the SAME bank+set for each of the four banks
!      (0x00f0000000 + n*0x40000 + b*0x40, n=1..32).  32 lines exceeds
!      both the 12-way and 16-way capacity by enough to cycle the
!      pseudo-LRU replacement past every way: empirically 17 fills
!      left bank0's line resident (write-backs=3), 32 evicts all four
!      (write-backs=4).  Then re-read A's four lines: the values must come
!      back from DRAM via the per-bank write-back path.  A's four
!      lines are the only dirty lines in set 0, so the bench SCB
!      census should report write-backs=4 with data-mismatch=0.
!
! Verdict: ta 0x00 = PASS, ta 0x01 = FAIL.  %l7 carries the sub-test
! marker (0x0a..0x0d) at the point of failure.
! =====================================================================
#define THREAD_MASK 0x1
	.section .text
	.global main

main:
	! ------------------------------------------------------------
	! A: same tag + set, four banks (distinct values)
	! ------------------------------------------------------------
	mov	0x0a, %l7
	set	0xf0000000, %l0
	setx	0x1111111111111111, %l1, %l2
	stx	%l2, [%l0]
	setx	0x2222222222222222, %l1, %l2
	stx	%l2, [%l0+0x40]
	setx	0x3333333333333333, %l1, %l2
	stx	%l2, [%l0+0x80]
	setx	0x4444444444444444, %l1, %l2
	stx	%l2, [%l0+0xc0]
	membar	#Sync

	ldx	[%l0], %l3
	setx	0x1111111111111111, %l1, %l2
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop
	ldx	[%l0+0x40], %l3
	setx	0x2222222222222222, %l1, %l2
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop
	ldx	[%l0+0x80], %l3
	setx	0x3333333333333333, %l1, %l2
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop
	ldx	[%l0+0xc0], %l3
	setx	0x4444444444444444, %l1, %l2
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop

	! ------------------------------------------------------------
	! B: same bank (0), same tag, four sets (two index bits differ)
	! ------------------------------------------------------------
	mov	0x0b, %l7
	set	0xf0000100, %l0		! set 1, tag T, bank 0
	set	0xf0010100, %l1		! set 0x101
	set	0xf0020100, %l4		! set 0x201
	set	0xf0030100, %l5		! set 0x301
	setx	0x5555555555555555, %l2, %l3
	stx	%l3, [%l0]
	setx	0x6666666666666666, %l2, %l3
	stx	%l3, [%l1]
	setx	0x7777777777777777, %l2, %l3
	stx	%l3, [%l4]
	setx	0x8888888888888888, %l2, %l3
	stx	%l3, [%l5]
	membar	#Sync

	ldx	[%l0], %l3
	setx	0x5555555555555555, %l2, %l6
	cmp	%l3, %l6
	bne	%xcc, fail
	 nop
	ldx	[%l1], %l3
	setx	0x6666666666666666, %l2, %l6
	cmp	%l3, %l6
	bne	%xcc, fail
	 nop
	ldx	[%l4], %l3
	setx	0x7777777777777777, %l2, %l6
	cmp	%l3, %l6
	bne	%xcc, fail
	 nop
	ldx	[%l5], %l3
	setx	0x8888888888888888, %l2, %l6
	cmp	%l3, %l6
	bne	%xcc, fail
	 nop

	! ------------------------------------------------------------
	! C: cross-bank, same set (2), different tags (T+1..T+4)
	! ------------------------------------------------------------
	mov	0x0c, %l7
	set	0xf0040200, %l0		! b0, tag T+1, set 2
	set	0xf0080240, %l1		! b1, tag T+2, set 2
	set	0xf00c0280, %l4		! b2, tag T+3, set 2
	set	0xf01002c0, %l5		! b3, tag T+4, set 2
	setx	0xaaaaaaaaaaaaaaaa, %l2, %l3
	stx	%l3, [%l0]
	setx	0xbbbbbbbbbbbbbbbb, %l2, %l3
	stx	%l3, [%l1]
	setx	0xcccccccccccccccc, %l2, %l3
	stx	%l3, [%l4]
	setx	0xdddddddddddddddd, %l2, %l3
	stx	%l3, [%l5]
	membar	#Sync

	ldx	[%l0], %l3
	setx	0xaaaaaaaaaaaaaaaa, %l2, %l6
	cmp	%l3, %l6
	bne	%xcc, fail
	 nop
	ldx	[%l1], %l3
	setx	0xbbbbbbbbbbbbbbbb, %l2, %l6
	cmp	%l3, %l6
	bne	%xcc, fail
	 nop
	ldx	[%l4], %l3
	setx	0xcccccccccccccccc, %l2, %l6
	cmp	%l3, %l6
	bne	%xcc, fail
	 nop
	ldx	[%l5], %l3
	setx	0xdddddddddddddddd, %l2, %l6
	cmp	%l3, %l6
	bne	%xcc, fail
	 nop

	! ------------------------------------------------------------
	! D: evict A's four dirty lines from all four banks, then read
	!    A's values back from DRAM.
	! ------------------------------------------------------------
	mov	0x0d, %l7
	set	0xf0000000, %l0
	mov	0, %l4			! b = 0..3
	mov	4, %l5
d_bank:
	sllx	%l4, 6, %l1		! b * 0x40 (bank select)
	add	%l0, %l1, %l1		! same tag+set, bank b
	mov	1, %l3			! n = 1..32 congruent tags
d_fill:
	sllx	%l3, 18, %l2		! n * 0x40000 (tag bits PA[18+])
	add	%l1, %l2, %l2
	ldx	[%l2], %l6		! allocate clean line in same bank+set
	add	%l3, 1, %l3
	cmp	%l3, 32
	ble	%xcc, d_fill
	 nop
	add	%l4, 1, %l4
	subcc	%l5, 1, %l5
	bne	%xcc, d_bank
	 nop
	membar	#Sync

	! A's four lines must now have been written back to DRAM and
	! refill from there with the exact stored values.
	set	0xf0000000, %l0
	ldx	[%l0], %l3
	setx	0x1111111111111111, %l1, %l2
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop
	ldx	[%l0+0x40], %l3
	setx	0x2222222222222222, %l1, %l2
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop
	ldx	[%l0+0x80], %l3
	setx	0x3333333333333333, %l1, %l2
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop
	ldx	[%l0+0xc0], %l3
	setx	0x4444444444444444, %l1, %l2
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop

	ta	0x00
	 nop

fail:
	ta	0x01
	 nop
