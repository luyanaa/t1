! =====================================================================
! ospg_tsb_idxw.s - TSB index-width characterization (>512 entries)
!
! THIS IS NOT AN OS BOOT.  Synthetic full-chip diagnostic that builds a
! TSB whose descriptor entry mask is LARGER than 512 (TSB size N=1 =>
! 1024 entries, index width 10 bits) with distinguishable TTEs at index
! 0, 511, 512 and 513, and measures the software-walk index behaviour in
! two modes:
!   mode 0: handler honours the descriptor size mask (10 bits):
!           all four VAs reach their own TTE and read the right pattern.
!   mode 1: handler masks the index to 9 bits (simulating a TSB_IDX_W=9
!           indexer): index 512 truncates to 0 and index 513 to 1, so the
!           fetched TTE tag belongs to another VA.  The tag comparison
!           rejects it -> TSB miss/fallback, NOT a wrong-data hit.
! The same handler also checks ps1 after ps0 (both descriptors point to
! the same 1024-entry TSB, pgsz=8K).
!
! Hardware-walker comparison (RTL, not exercised in this bench because
! TSB_HW_EN=0 here): t1_tsb_tlu_bridge.v has TSB_IDX_W=9 and
! desc_supported = (9 + tsb_size <= 9) && pgsz_ok; size=1 is rejected as
! unsupported and falls back to the software trap path.  So the software
! walk tested here can honour a >512-entry descriptor mask, whereas the
! hardware walker will NOT walk it and falls back.  An OS must not rely
! on the hardware walker for TSBs larger than 512 entries (size field
! must be 0 for hw-walk assist); the software handler must implement the
! full (9+N)-bit formula.
!
! Built at runtime before translation:
!   TSB     PA 0x00f0000000  size=1, 1024 entries (16KB)
!   patterns PA 0x00f0008000, 0x00f000a000, 0x00f000c000, 0x00f000e000
!   poison  PA 0x00f0010000  (sentinel page for no-TTE fallback)
!   scratch PA 0x00f0006000
!     +0x00 traps, +0x08 fills, +0x10 fallbacks,
!     +0x20 ps0 probes, +0x28 ps1 probes, +0x30 last fault VA,
!     +0x40 mode, +0x100.. result words (Q STL2 log lines)
! =====================================================================
#define THREAD_MASK 0x1
	.section .text
	.global main

#define PATCH_SLOT(slotva, handler) \
	setx	0xfffffffff0000000+slotva, %l1, %l0	; \
	setx	handler, %l1, %l2			; \
	setx	0x0000fffff0000000+slotva, %l1, %l3	; \
	sub	%l2, %l3, %l3				; \
	sra	%l3, 2, %l3				; \
	sllx	%l3, 42, %l3				; \
	srlx	%l3, 42, %l3				; \
	sethi	%hi(0x30800000), %l4			; \
	or	%l4, %l3, %l4				; \
	st	%l4, [%l0]				; \
	membar	#Sync

main:
	ta	0x2e
	nop
	cmp	%o1, 0
	bne	%xcc, idle_exit
	 nop
	mov	1, %g2
	stxa	%g2, [%g0] 0x45		! enable I$ early (runtime build loops)

	! zero scratch 0x00..0x180
	mov	1, %l7
	set	0x00f0006000, %l0
	mov	0, %l1
	mov	0x40, %l2
1:	stx	%l1, [%l0]
	add	%l0, 8, %l0
	deccc	%l2
	bne	1b
	 nop

	! --- runtime build of the 1024-entry TSB (size N=1) ------------
	set	0x00f0000000, %l0
	! idx 0: VA 0x04000000 -> PA 0x00f0008000
	setx	0x0000000004000000, %l1, %l2
	stx	%l2, [%l0 + 0x0000]
	setx	0x80000000f0008002, %l1, %l2
	stx	%l2, [%l0 + 0x0008]
	! idx 1 (only reached by the 9-bit truncation test): valid TTE with
	! a deliberately wrong tag so aliasing produces a tag miss
	setx	0x0000000012340000, %l1, %l2
	stx	%l2, [%l0 + 0x0010]
	setx	0x80000000f000a002, %l1, %l2
	stx	%l2, [%l0 + 0x0018]
	! offsets >=0x1000 do not fit the 13-bit stx displacement (GNU as
	! wraps them), so re-base for idx511 and idx512/513.
	! idx 511: base 0x00f0000000 + 0x1ff0 -> set base 0x00f0001000 + 0xff0
	set	0x00f0001000, %l0
	setx	0x00000000043FE000, %l1, %l2
	stx	%l2, [%l0 + 0x0ff0]
	setx	0x80000000f000a002, %l1, %l2
	stx	%l2, [%l0 + 0x0ff8]
	! idx 512 (offset 0x2000): base 0x00f0002000
	set	0x00f0002000, %l0
	setx	0x0000000004400000, %l1, %l2
	stx	%l2, [%l0 + 0x0000]
	setx	0x80000000f000c002, %l1, %l2
	stx	%l2, [%l0 + 0x0008]
	! idx 513 (offset 0x2010): base 0x00f0002000 + 0x10
	setx	0x0000000004402000, %l1, %l2
	stx	%l2, [%l0 + 0x0010]
	setx	0x80000000f000e002, %l1, %l2
	stx	%l2, [%l0 + 0x0018]

	! --- distinct physical patterns -------------------------------
	set	0x00f0008000, %l0
	setx	0xaa00000000000001, %l1, %l2
	stx	%l2, [%l0]
	set	0x00f000a000, %l0
	setx	0xaa00000000000002, %l1, %l2
	stx	%l2, [%l0]
	set	0x00f000c000, %l0
	setx	0xaa00000000000003, %l1, %l2
	stx	%l2, [%l0]
	set	0x00f000e000, %l0
	setx	0xaa00000000000004, %l1, %l2
	stx	%l2, [%l0]
	! poison page for handler no-TTE fallback
	set	0x00f0010000, %l0
	setx	0xdeaddeaddeaddead, %l1, %l2
	mov	4, %l3
2:	stx	%l2, [%l0]
	add	%l0, 8, %l0
	deccc	%l3
	bne	2b
	 nop

	membar	#Sync

	! contexts 0
	mov	0x8, %l1
	stxa	%g0, [%l1] 0x21
	mov	0x10, %l1
	stxa	%g0, [%l1] 0x21

	! identity ITLB/DTLB entries RED + DRAM, locked
	mov	0x30, %l3
	setx	0x0000fffff0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe00000fff0000042, %l4, %l6
	stxa	%l6, [%g0] 0x55
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%g0] 0x5d
	setx	0x00000000f0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe0000000f0000042, %l4, %l6
	mov	0x8, %l1
	stxa	%l6, [%l1] 0x55
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d

	wrhpr	%g0, 0x4, %hpstate
	mov	0xd, %g2		! IM|DM + I$ enable (sim speed)
	stxa	%g2, [%g0] 0x45
	membar	#Sync

	PATCH_SLOT(0x0d00, dmmu_miss_hdlr)

	! program both ps0 and ps1 TSB pointers: base 0xf0000000, size N=1
	setx	0x00000000f0000001, %l1, %l2
	stxa	%l2, [%g0] 0x31
	stxa	%l2, [%g0] 0x32
	mov	0, %l2
	stxa	%l2, [%g0] 0x33		! ps0=8K, ps1=8K
	membar	#Sync

	! ================================================================
	! Phase A (mode 0): descriptor mask = 10 bits, all four indices hit
	! ================================================================
	mov	0x21, %l7
	set	0x00f0006000, %l0
	ldx	[%l0 + 0x00], %l5	! traps before
	stx	%l5, [%l0 + 0x1a0]
	ldx	[%l0 + 0x08], %l5	! fills before
	stx	%l5, [%l0 + 0x1a8]
	mov	0, %l6
	mov	2, %l2		! two rounds
pA_loop:
	set	0x04000000, %l1
	ldx	[%l1], %l4
	setx	0xaa00000000000001, %l5, %l3
	cmp	%l4, %l3
	bne	%xcc, fail
	 nop
	set	0x043FE000, %l1
	ldx	[%l1], %l4
	setx	0xaa00000000000002, %l5, %l3
	cmp	%l4, %l3
	bne	%xcc, fail
	 nop
	set	0x04400000, %l1
	ldx	[%l1], %l4
	setx	0xaa00000000000003, %l5, %l3
	cmp	%l4, %l3
	bne	%xcc, fail
	 nop
	set	0x04402000, %l1
	ldx	[%l1], %l4
	setx	0xaa00000000000004, %l5, %l3
	cmp	%l4, %l3
	bne	%xcc, fail
	 nop
	add	%l6, 4, %l6
	deccc	%l2
	bne	pA_loop
	 nop
	ldx	[%l0 + 0x1a0], %l5
	ldx	[%l0 + 0x00], %l4
	sub	%l4, %l5, %l4		! traps delta
	sub	%l6, %l4, %l5		! hits
	stx	%l6, [%l0 + 0x100]	! accesses
	stx	%l4, [%l0 + 0x108]	! traps
	stx	%l5, [%l0 + 0x110]	! hits
	ldx	[%l0 + 0x1a8], %l5
	ldx	[%l0 + 0x08], %l4
	sub	%l4, %l5, %l4		! fills delta
	stx	%l4, [%l0 + 0x118]
	ldx	[%l0 + 0x10], %l4
	stx	%l4, [%l0 + 0x120]	! fallbacks total (expected 0)
	ldx	[%l0 + 0x20], %l4
	stx	%l4, [%l0 + 0x128]	! ps0 probes total

	! ================================================================
	! Phase B (mode 1): 9-bit truncated index, alias caught by tag
	! ================================================================
	! demap the four pages so phase B starts cold
	set	0x04000000, %l1
	stxa	%g0, [%l1] 0x5f
	set	0x043FE000, %l1
	stxa	%g0, [%l1] 0x5f
	set	0x04400000, %l1
	stxa	%g0, [%l1] 0x5f
	set	0x04402000, %l1
	stxa	%g0, [%l1] 0x5f
	membar	#Sync
	mov	1, %l1
	stx	%l1, [%l0 + 0x40]	! mode = 1 (9-bit mask)
	membar	#Sync

	mov	0x22, %l7
	ldx	[%l0 + 0x00], %l5
	stx	%l5, [%l0 + 0x1b0]	! traps before
	ldx	[%l0 + 0x08], %l5
	stx	%l5, [%l0 + 0x1b8]	! fills before
	ldx	[%l0 + 0x10], %l5
	stx	%l5, [%l0 + 0x1c0]	! fallbacks before
	mov	0, %l6
	mov	2, %l2
pB_loop:
	! VA 0: index 0 -> entry 0, tag matches -> pattern 1
	set	0x04000000, %l1
	ldx	[%l1], %l4
	setx	0xaa00000000000001, %l5, %l3
	cmp	%l4, %l3
	bne	%xcc, fail
	 nop
	add	%l6, 1, %l6
	! VA 511: index 511 -> entry 511, tag matches -> pattern 2
	set	0x043FE000, %l1
	ldx	[%l1], %l4
	setx	0xaa00000000000002, %l5, %l3
	cmp	%l4, %l3
	bne	%xcc, fail
	 nop
	add	%l6, 1, %l6
	! VA 512: truncated index 0 -> entry 0 tag mismatch -> fallback
	set	0x04400000, %l1
	ldx	[%l1], %l4
	setx	0xdeaddeaddeaddead, %l5, %l3
	cmp	%l4, %l3
	bne	%xcc, fail
	 nop
	stx	%l4, [%l0 + 0x150]	! measured VA512 returned word
	add	%l6, 1, %l6
	! VA 513: truncated index 1 -> entry 1 wrong tag -> fallback
	set	0x04402000, %l1
	ldx	[%l1], %l4
	setx	0xdeaddeaddeaddead, %l5, %l3
	cmp	%l4, %l3
	bne	%xcc, fail
	 nop
	stx	%l4, [%l0 + 0x158]	! measured VA513 returned word
	add	%l6, 1, %l6
	deccc	%l2
	bne	pB_loop
	 nop
	ldx	[%l0 + 0x1b0], %l5
	ldx	[%l0 + 0x00], %l4
	sub	%l4, %l5, %l4
	sub	%l6, %l4, %l5
	stx	%l6, [%l0 + 0x130]	! accesses
	stx	%l4, [%l0 + 0x138]	! traps
	stx	%l5, [%l0 + 0x140]	! hits
	ldx	[%l0 + 0x1b8], %l5
	ldx	[%l0 + 0x08], %l4
	sub	%l4, %l5, %l4		! fills during phase B (expect 2)
	stx	%l4, [%l0 + 0x148]
	ldx	[%l0 + 0x1c0], %l5
	ldx	[%l0 + 0x10], %l4
	sub	%l4, %l5, %l4		! fallbacks during phase B (expect 2)
	stx	%l4, [%l0 + 0x160]
	ldx	[%l0 + 0x28], %l4
	stx	%l4, [%l0 + 0x168]	! ps1 probes total
	ldx	[%l0 + 0x00], %l4
	stx	%l4, [%l0 + 0x170]	! total DMMU traps
	ldx	[%l0 + 0x08], %l4
	stx	%l4, [%l0 + 0x178]	! total fills
	ldx	[%l0 + 0x30], %l4
	stx	%l4, [%l0 + 0x180]	! last fault VA
	membar	#Sync
	ta	0
	 nop

fail:
	set	0x00f0006100, %l0
	stx	%l7, [%l0]
	ldx	[%l0 - 0xd0], %l1	! last fault VA at scratch+0x30 (0x6030)
	stx	%l1, [%l0 + 8]
	membar	#Sync
	ta	1
	 nop

idle_exit:
	ta	0
	 nop

! =====================================================================
! tt 0x68 fast_dmmu_miss software handler with mode-controlled mask.
! =====================================================================
	.align 32
	.global dmmu_miss_hdlr
dmmu_miss_hdlr:
	set	0x00f0006000, %g7
	ldx	[%g7 + 0x00], %g1
	add	%g1, 1, %g1
	stx	%g1, [%g7 + 0x00]
	mov	0x30, %g1		! DMMU tag-access (auto-written on miss)
	ldxa	[%g1] 0x58, %g2
	stx	%g2, [%g7 + 0x30]

	! ---------------- probe ps0 -----------------------------------
	mov	0, %g1
	ldxa	[%g1] 0x33, %g3
	and	%g3, 7, %g5
	ldxa	[%g1] 0x31, %g4
	ldx	[%g7 + 0x20], %g6
	add	%g6, 1, %g6
	stx	%g6, [%g7 + 0x20]
	cmp	%g5, 0
	be	%xcc, p0_ok
	 nop
	cmp	%g5, 1
	be	%xcc, p0_ok
	 nop
	cmp	%g5, 3
	be	%xcc, p0_ok
	 nop
	cmp	%g5, 5
	be	%xcc, p0_ok
	 nop
	ba	p1_start
	 nop
p0_ok:
	add	%g5, %g5, %g3
	add	%g3, %g5, %g3
	add	%g3, 13, %g3
	srl	%g2, %g3, %g1
	and	%g4, 0xf, %g3
	add	%g3, 9, %g3
	mov	1, %g5
	sll	%g5, %g3, %g5
	sub	%g5, 1, %g5
	! mode 1 truncates the mask to 9 bits
	ldx	[%g7 + 0x40], %g6
	cmp	%g6, 0
	be	%xcc, p0_mask
	 nop
	mov	0x1ff, %g5
p0_mask:
	and	%g1, %g5, %g1
	set	0x1fff, %g3
	andn	%g4, %g3, %g4
	sll	%g1, 4, %g1
	add	%g4, %g1, %g4
	ldx	[%g4], %g1
	ldx	[%g4 + 8], %g5
	srlx	%g5, 63, %g3
	and	%g3, 1, %g3
	cmp	%g3, 0
	be	%xcc, p1_start
	 nop
	set	0x1fff, %g3
	and	%g1, %g3, %g3
	cmp	%g3, 0
	bne	%xcc, p1_start
	 nop
	srlx	%g1, 48, %g3
	cmp	%g3, 0
	bne	%xcc, p1_start
	 nop
	srlx	%g5, 61, %g3
	and	%g3, 3, %g3
	srlx	%g5, 48, %g6
	and	%g6, 1, %g6
	sll	%g6, 2, %g6
	or	%g3, %g6, %g3
	cmp	%g3, 0
	be	%xcc, p0_sizeok
	 nop
	cmp	%g3, 1
	be	%xcc, p0_sizeok
	 nop
	cmp	%g3, 3
	be	%xcc, p0_sizeok
	 nop
	cmp	%g3, 5
	be	%xcc, p0_sizeok
	 nop
	ba	p1_start
	 nop
p0_sizeok:
	add	%g3, %g3, %g6
	add	%g6, %g3, %g6
	add	%g6, 13, %g6
	srl	%g2, %g6, %g3
	srl	%g1, %g6, %g6
	cmp	%g3, %g6
	bne	%xcc, p1_start
	 nop
	ba	hdl_fill
	 nop

	! ---------------- probe ps1 -----------------------------------
p1_start:
	mov	0, %g1
	ldxa	[%g1] 0x33, %g3
	srl	%g3, 8, %g5
	and	%g5, 7, %g5
	ldxa	[%g1] 0x32, %g4
	ldx	[%g7 + 0x28], %g6
	add	%g6, 1, %g6
	stx	%g6, [%g7 + 0x28]
	cmp	%g5, 0
	be	%xcc, p1_ok
	 nop
	cmp	%g5, 1
	be	%xcc, p1_ok
	 nop
	cmp	%g5, 3
	be	%xcc, p1_ok
	 nop
	cmp	%g5, 5
	be	%xcc, p1_ok
	 nop
	ba	p1_fail
	 nop
p1_ok:
	add	%g5, %g5, %g3
	add	%g3, %g5, %g3
	add	%g3, 13, %g3
	srl	%g2, %g3, %g1
	and	%g4, 0xf, %g3
	add	%g3, 9, %g3
	mov	1, %g5
	sll	%g5, %g3, %g5
	sub	%g5, 1, %g5
	ldx	[%g7 + 0x40], %g6
	cmp	%g6, 0
	be	%xcc, p1_mask
	 nop
	mov	0x1ff, %g5
p1_mask:
	and	%g1, %g5, %g1
	set	0x1fff, %g3
	andn	%g4, %g3, %g4
	sll	%g1, 4, %g1
	add	%g4, %g1, %g4
	ldx	[%g4], %g1
	ldx	[%g4 + 8], %g5
	srlx	%g5, 63, %g3
	and	%g3, 1, %g3
	cmp	%g3, 0
	be	%xcc, p1_fail
	 nop
	set	0x1fff, %g3
	and	%g1, %g3, %g3
	cmp	%g3, 0
	bne	%xcc, p1_fail
	 nop
	srlx	%g1, 48, %g3
	cmp	%g3, 0
	bne	%xcc, p1_fail
	 nop
	srlx	%g5, 61, %g3
	and	%g3, 3, %g3
	srlx	%g5, 48, %g6
	and	%g6, 1, %g6
	sll	%g6, 2, %g6
	or	%g3, %g6, %g3
	cmp	%g3, 0
	be	%xcc, p1_sizeok
	 nop
	cmp	%g3, 1
	be	%xcc, p1_sizeok
	 nop
	cmp	%g3, 3
	be	%xcc, p1_sizeok
	 nop
	cmp	%g3, 5
	be	%xcc, p1_sizeok
	 nop
	ba	p1_fail
	 nop
p1_sizeok:
	add	%g3, %g3, %g6
	add	%g6, %g3, %g6
	add	%g6, 13, %g6
	srl	%g2, %g6, %g3
	srl	%g1, %g6, %g6
	cmp	%g3, %g6
	bne	%xcc, p1_fail
	 nop
	ba	hdl_fill
	 nop

hdl_fill:
	set	0x1fff, %g3
	andn	%g2, %g3, %g1
	mov	0x30, %g3
	stxa	%g1, [%g3] 0x58
	stxa	%g5, [%g0] 0x5c
	ldx	[%g7 + 0x08], %g1
	add	%g1, 1, %g1
	stx	%g1, [%g7 + 0x08]
	retry
	 nop

p1_fail:
	ldx	[%g7 + 0x10], %g1
	add	%g1, 1, %g1
	stx	%g1, [%g7 + 0x10]
	set	0x1fff, %g3
	andn	%g2, %g3, %g1
	mov	0x30, %g3
	stxa	%g1, [%g3] 0x58
	setx	0x80000000f0010002, %g1, %g5	! 8K -> poison page
	stxa	%g5, [%g0] 0x5c
	retry
	 nop
