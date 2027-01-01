! =====================================================================
! ospg_oswalk.s - synthetic OS-style page-table workload (full-chip bench)
!
! THIS IS NOT AN OS BOOT.  It is a synthetic diagnostic that implements the
! software TSB-walk part of an OS's MMU (a DMMU-miss handler that reads
! SFAR, the TSB pointer/config ASIs, walks a TSB of T1 sun4r software TTEs
! with the documented index formula and fills the DTLB through the D-TLB
! data-in ASI), then runs a small page-access workload and measures
! fallback (DMMU-miss trap) and TLB-hit counts per phase.
!
! Format reference: port/TSB_WALKER.md.
!   TSB descriptor (per ASI):
!     ASI 0x31 DMMU zero-context ps0 TSB ptr: base[47:13] | split bit12 |
!     size[3:0] (TSB has 2^(9+size) 16-byte entries)
!     ASI 0x32 ps1 TSB ptr, ASI 0x33 cfg: ps0 page size [2:0], ps1 [10:8]
!     page-size codes: 0=8K, 1=64K, 3=4M, 5=256M (2/4/6/7 illegal)
!   Index = low (9+size) bits of va[page_shift + (9+size) - 1 :
!                       page_shift], masked by (entries-1).
!   TTE address = TSB base + index*16 (16-byte entry, big-endian words):
!     tag  = {16{va[47]}, va[47:13], ctx[12:0]}
!     data = V[63], size[62:61], size[48], PA[39:13], L[6], W[1]
!   A software walk tries ps0 then ps1, matches the TTE value/context/tag
!   with page-size-aware comparison, and fills the DTLB using the tag-access
!   ASI 0x58 offset 0x30 + D-TLB data-in ASI 0x5c (replacement algorithm).
!
! Built at runtime before translation is enabled:
!   TSB8K   PA 0x00f0000000  entries for VA 0x04400000 (idx 0),
!                                VA 0x04410000 (idx 8)
!   TSB64K  PA 0x00f0002000  entries for VA 0x04600000 (idx 96),
!                                VA 0x04620000 (idx 98)
!   TSB4M   PA 0x00f0004000  entry idx 18 (VA page 0x04800000,
!                                accessed as 0x04806000/0x04806008)
!   patterns: PA 0x00f0008000.. (8K A), 0x00f000a000.. (8K B),
!             0x00f0010000/0x00f0012000 (64K C), 0x00f0020000 (64K D),
!             0x00f0006000/0x00f0006008 (4M E)
!   poison page PA 0x00f000c000 (for handler no-TTE sentinel)
!   scratch  PA 0x00f0007000
!     +0x00..0x180 counters/results (see evidence address map at end)
!
! Phases and measured results of the recorded run (not hard-coded checks
! of trap counts; the run's own trap counter is snapshotted before/after):
!   1 sequential over one 8K page: 8 reads, 1 miss (first), 7 hits
!   2 interleaved across the four mapped pages (+ 64K intra-page offset):
!     20 reads, 4 misses (first touch of each mapped page), 16 hits
!   3 repeated re-access loop over the already-resident 5 addresses:
!     20 reads, 0 misses, 20 hits
!   4 4M page after re-programming ps0 descriptor to 4M TSB:
!     5 reads, 1 miss, 4 hits
!
! Measured evidence cells are emitted to the full-chip log as Q STL2
! store lines (PA=0x00f0007xxx data=...); see the address map below.
! %tick is zeroed before measurement and handler entry->retry deltas are
! accumulated in scratch+0x90 (last in +0x98); tick is not core cycles.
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
	ta	0x2e			! T_RD_THID
	nop
	cmp	%o1, 0
	bne	%xcc, idle_exit
	 nop
	mov	1, %g2
	stxa	%g2, [%g0] 0x45		! enable I$ early (runtime build loops)

	! ----------------------------------------------------------------
	! Runtime build of the soft page tables and physical patterns
	! (MMU is still off: VA == PA).
	! ----------------------------------------------------------------
	mov	1, %l7
	set	0x00f0007000, %l0
	mov	0, %l1
	mov	0x40, %l2
1:	stx	%l1, [%l0]
	add	%l0, 8, %l0
	deccc	%l2
	bne	1b
	 nop

	! --- 8K TSB at 0x00f0000000 ------------------------------------
	set	0x00f0000000, %l0
	! index 0: VA 0x04400000 -> PA 0x00f0008000
	setx	0x0000000004400000, %l1, %l2
	stx	%l2, [%l0 + 0x0000]
	setx	0x80000000f0008002, %l1, %l2
	stx	%l2, [%l0 + 0x0008]
	! index 8: VA 0x04410000 -> PA 0x00f000a000
	setx	0x0000000004410000, %l1, %l2
	stx	%l2, [%l0 + 0x0080]
	setx	0x80000000f000a002, %l1, %l2
	stx	%l2, [%l0 + 0x0088]
	! explicit invalid (V=0) entries for the ps0 probe indices that the
	! 64K VAs select (must be present, else the probe would read X).
	! NOTE offsets above 0xfff do not fit the 13-bit stx displacement
	! (GNU as silently wraps 0x1000 to -4096), so re-base first.
	set	0x00f0001000, %l0	! TSB8K base + 0x1000 (idx 256)
	stx	%g0, [%l0 + 0x0]	! idx 256 (VA_C 0x04600000 >> 13 & 511)
	stx	%g0, [%l0 + 0x8]
	stx	%g0, [%l0 + 0x10]	! idx 257 (VA_C+0x2000)
	stx	%g0, [%l0 + 0x18]
	set	0x00f0001100, %l0	! TSB8K base + 0x1100 (idx 272)
	stx	%g0, [%l0 + 0x0]	! idx 272 (VA_D 0x04620000)
	stx	%g0, [%l0 + 0x8]

	! --- 64K TSB at 0x00f0002000 -----------------------------------
	set	0x00f0002000, %l0
	! index 96 (offset 0x600): VA 0x04600000 -> PA 0x00f0010000 (64K)
	setx	0x0000000004600000, %l1, %l2
	stx	%l2, [%l0 + 0x0600]
	setx	0xa0000000f0010002, %l1, %l2
	stx	%l2, [%l0 + 0x0608]
	! index 98 (offset 0x620): VA 0x04620000 -> PA 0x00f0020000 (64K)
	setx	0x0000000004620000, %l1, %l2
	stx	%l2, [%l0 + 0x0620]
	setx	0xa0000000f0020002, %l1, %l2
	stx	%l2, [%l0 + 0x0628]
	! invalid entry for the ps1 probe of the 4M VA if ps0 fails:
	! (VA 0x04806000 >> 16) & 511 = 176 (0xb0 -> offset 0xb00)
	stx	%g0, [%l0 + 0x0b00]
	stx	%g0, [%l0 + 0x0b08]

	! --- 4M TSB at 0x00f0004000 ------------------------------------
	set	0x00f0004000, %l0
	! index 18 (offset 0x120): VA 0x04b00000 -> PA 0x00f0000000 (4M)
	setx	0x0000000004b00000, %l1, %l2
	stx	%l2, [%l0 + 0x0120]
	setx	0xe0000000f0000002, %l1, %l2
	stx	%l2, [%l0 + 0x0128]

	! --- physical patterns -----------------------------------------
	! 8K page A: 16 qwords 0x1111000000000000 + i
	set	0x00f0008000, %l0
	setx	0x1111000000000000, %l1, %l2
	mov	16, %l3
2:	stx	%l2, [%l0]
	add	%l0, 8, %l0
	add	%l2, 1, %l2
	deccc	%l3
	bne	2b
	 nop
	! 8K page B: 4 qwords 0x2222000000000000 + i
	set	0x00f000a000, %l0
	setx	0x2222000000000000, %l1, %l2
	mov	4, %l3
3:	stx	%l2, [%l0]
	add	%l0, 8, %l0
	add	%l2, 1, %l2
	deccc	%l3
	bne	3b
	 nop
	! 64K page C: offset 0 and offset 0x2000
	set	0x00f0010000, %l0
	setx	0x3333000000000021, %l1, %l2
	stx	%l2, [%l0]
	set	0x00f0012000, %l0
	setx	0x3333000000000022, %l1, %l2
	stx	%l2, [%l0]
	! 64K page D: offset 0
	set	0x00f0020000, %l0
	setx	0x4444000000000031, %l1, %l2
	stx	%l2, [%l0]
	! 4M page E: two words at PA 0x00f0006000 / +8
	set	0x00f0006000, %l0
	setx	0x5555000000000041, %l1, %l2
	stx	%l2, [%l0]
	setx	0x6666000000000051, %l1, %l2
	stx	%l2, [%l0 + 8]
	! poison page PA 0x00f000c000: 16 qwords 0xDEADDEADDEADDEAD
	set	0x00f000c000, %l0
	setx	0xdeaddeaddeaddead, %l1, %l2
	mov	16, %l3
4:	stx	%l2, [%l0]
	add	%l0, 8, %l0
	deccc	%l3
	bne	4b
	 nop

	membar	#Sync

	! --- contexts 0 ------------------------------------------------
	mov	0x8, %l1
	stxa	%g0, [%l1] 0x21
	mov	0x10, %l1
	stxa	%g0, [%l1] 0x21

	! --- identity ITLB/DTLB entries: RED + DRAM, locked ------------
	mov	0x30, %l3
	setx	0x0000fffff0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe00000fff0000042, %l4, %l6	! V 4M PA fff0000000 W L
	stxa	%l6, [%g0] 0x55
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%g0] 0x5d
	setx	0x00000000f0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe0000000f0000042, %l4, %l6	! V 4M PA 00f0000000 W L
	mov	0x8, %l1
	stxa	%l6, [%l1] 0x55
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d

	! --- leave hypervisor-lite mode, zero tick, enable translation
	wrhpr	%g0, 0x4, %hpstate	! HPRIV=1 ENB=0
	wrpr	%g0, %g0, %tick
	mov	0xd, %g2		! IM|DM + I$ enable (sim speed)
	stxa	%g2, [%g0] 0x45		! LSU CR: IM|DM
	membar	#Sync

	! --- install the software DMMU-miss handler -------------------
	PATCH_SLOT(0x0d00, dmmu_miss_hdlr)	! tt 0x68 fast_dmmu_miss

	! --- program TSB pointers and cfg (ps0=8K, ps1=64K) -----------
	mov	2, %l7
	setx	0x00000000f0000000, %l1, %l2
	stxa	%l2, [%g0] 0x31		! ps0 TSB base (size=0)
	setx	0x00000000f0002000, %l1, %l2
	stxa	%l2, [%g0] 0x32		! ps1 TSB base (size=0)
	mov	0x100, %l2
	stxa	%l2, [%g0] 0x33		! cfg: ps0=8K(0), ps1=64K(1)
	membar	#Sync

	! ================================================================
	! Phase 1: sequential over one mapped 8K page (VA 0x04400000)
	! ================================================================
	mov	0x11, %l7
	set	0x00f0007000, %l0
	ldx	[%l0 + 0x60], %l5	! trap count before
	set	0x04400000, %l1		! VA_A pointer
	setx	0x1111000000000000, %l2, %l3	! expected pattern base
	mov	8, %l2
	mov	0, %l6		! access counter
p1_loop:
	ldx	[%l1], %l4
	cmp	%l4, %l3
	bne	%xcc, fail
	 nop
	add	%l1, 8, %l1
	add	%l3, 1, %l3
	add	%l6, 1, %l6
	deccc	%l2
	bne	p1_loop
	 nop
	ldx	[%l0 + 0x60], %l4
	sub	%l4, %l5, %l4		! traps during phase 1
	sub	%l6, %l4, %l5		! hits = accesses - traps
	stx	%l6, [%l0 + 0x100]	! accesses
	stx	%l4, [%l0 + 0x108]	! traps
	stx	%l5, [%l0 + 0x110]	! hits

	! ================================================================
	! Phase 2: interleaved across pages (+ 64K intra-page offset)
	! ================================================================
	! demap the 8K page VA_A so phase 2 starts with all pages cold
	set	0x04400000, %l1
	stxa	%g0, [%l1] 0x5f
	membar	#Sync

	mov	0x12, %l7
	set	0x00f0007000, %l0
	ldx	[%l0 + 0x60], %l5
	mov	0, %l6
	mov	4, %l2
p2_loop:
	! VA_A + 0x10 -> 0x1111000000000002
	set	0x04400010, %l1
	ldx	[%l1], %l4
	setx	0x1111000000000002, %l1, %l3
	cmp	%l4, %l3
	bne	%xcc, fail
	 nop
	! VA_B + 0 -> 0x2222000000000000
	set	0x04410000, %l1
	ldx	[%l1], %l4
	setx	0x2222000000000000, %l1, %l3
	cmp	%l4, %l3
	bne	%xcc, fail
	 nop
	! VA_C + 0 -> 0x3333000000000021
	set	0x04600000, %l1
	ldx	[%l1], %l4
	setx	0x3333000000000021, %l1, %l3
	cmp	%l4, %l3
	bne	%xcc, fail
	 nop
	! VA_C + 0x2000 (same 64K page) -> 0x3333000000000022
	set	0x04602000, %l1
	ldx	[%l1], %l4
	setx	0x3333000000000022, %l1, %l3
	cmp	%l4, %l3
	bne	%xcc, fail
	 nop
	! VA_D + 0 -> 0x4444000000000031
	set	0x04620000, %l1
	ldx	[%l1], %l4
	setx	0x4444000000000031, %l1, %l3
	cmp	%l4, %l3
	bne	%xcc, fail
	 nop
	add	%l6, 5, %l6
	deccc	%l2
	bne	p2_loop
	 nop
	ldx	[%l0 + 0x60], %l4
	sub	%l4, %l5, %l4
	sub	%l6, %l4, %l5
	stx	%l6, [%l0 + 0x118]
	stx	%l4, [%l0 + 0x120]
	stx	%l5, [%l0 + 0x128]

	! ================================================================
	! Phase 3: repeated re-access loop over resident addresses
	! ================================================================
	mov	0x13, %l7
	ldx	[%l0 + 0x60], %l5
	mov	0, %l6
	mov	4, %l2
p3_loop:
	set	0x04400010, %l1
	ldx	[%l1], %l4
	setx	0x1111000000000002, %l1, %l3
	cmp	%l4, %l3
	bne	%xcc, fail
	 nop
	set	0x04410000, %l1
	ldx	[%l1], %l4
	setx	0x2222000000000000, %l1, %l3
	cmp	%l4, %l3
	bne	%xcc, fail
	 nop
	set	0x04600000, %l1
	ldx	[%l1], %l4
	setx	0x3333000000000021, %l1, %l3
	cmp	%l4, %l3
	bne	%xcc, fail
	 nop
	set	0x04602000, %l1
	ldx	[%l1], %l4
	setx	0x3333000000000022, %l1, %l3
	cmp	%l4, %l3
	bne	%xcc, fail
	 nop
	set	0x04620000, %l1
	ldx	[%l1], %l4
	setx	0x4444000000000031, %l1, %l3
	cmp	%l4, %l3
	bne	%xcc, fail
	 nop
	add	%l6, 5, %l6
	deccc	%l2
	bne	p3_loop
	 nop
	ldx	[%l0 + 0x60], %l4
	sub	%l4, %l5, %l4
	sub	%l6, %l4, %l5
	stx	%l6, [%l0 + 0x130]
	stx	%l4, [%l0 + 0x138]
	stx	%l5, [%l0 + 0x140]

	! ================================================================
	! Phase 4: 4M page after re-programming ps0 descriptor to 4M
	! ================================================================
	mov	0x14, %l7
	setx	0x00000000f0004000, %l1, %l2
	stxa	%l2, [%g0] 0x31		! ps0 TSB = TSB4M
	mov	0x103, %l2
	stxa	%l2, [%g0] 0x33		! cfg: ps0=4M(3), ps1=64K(1)
	membar	#Sync
	set	0x00f0007000, %l0
	ldx	[%l0 + 0x60], %l5
	mov	0, %l6
	! VA_E + 0x6000 -> PA 0x00f0006000 pattern E0
	set	0x04806000, %l1
	ldx	[%l1], %l4
	setx	0x5555000000000041, %l1, %l3
	cmp	%l4, %l3
	bne	%xcc, fail
	 nop
	add	%l6, 1, %l6
	! VA_E + 0x6008 -> PA 0x00f0006008 pattern E1
	set	0x04806008, %l1
	ldx	[%l1], %l4
	setx	0x6666000000000051, %l1, %l3
	cmp	%l4, %l3
	bne	%xcc, fail
	 nop
	add	%l6, 1, %l6
	! repeated accesses: hits
	mov	3, %l2
p4_loop:
	set	0x04806000, %l1
	ldx	[%l1], %l4
	setx	0x5555000000000041, %l1, %l3
	cmp	%l4, %l3
	bne	%xcc, fail
	 nop
	add	%l6, 1, %l6
	deccc	%l2
	bne	p4_loop
	 nop
	ldx	[%l0 + 0x60], %l4
	sub	%l4, %l5, %l4
	sub	%l6, %l4, %l5
	stx	%l6, [%l0 + 0x148]
	stx	%l4, [%l0 + 0x150]
	stx	%l5, [%l0 + 0x158]

	! ================================================================
	! Final evidence copies + verdict
	! ================================================================
	mov	0x1f, %l7
	ldx	[%l0 + 0x60], %l1	! total DMMU-miss traps
	ldx	[%l0 + 0x08], %l2	! handler TSB fills (walker hits)
	ldx	[%l0 + 0x70], %l3	! handler no-TTE fallbacks
	stx	%l1, [%l0 + 0x160]
	stx	%l2, [%l0 + 0x168]
	stx	%l3, [%l0 + 0x170]
	ldx	[%l0 + 0x90], %l4	! accumulated tick delta
	ldx	[%l0 + 0x98], %l5	! last handler tick delta
	ldx	[%l0 + 0x88], %l6	! last fault VA
	stx	%l4, [%l0 + 0x178]
	stx	%l5, [%l0 + 0x180]
	stx	%l3, [%l0 + 0x188]	! re-emit fallbacks at end
	membar	#Sync
	ta	0
	 nop

fail:
	! rolling step code to autopsy cell, then bad trap
	set	0x00f0007100, %l0
	stx	%l7, [%l0]
	ldx	[%l0 - 0x78], %l1	! last fault VA (scratch+0x88)
	stx	%l1, [%l0 + 8]
	membar	#Sync
	ta	1
	 nop

idle_exit:
	ta	0
	 nop

! =====================================================================
! tt 0x68 fast_dmmu_miss software handler.
! Uses %g1-%g7 only (trap global window), all persistent state in the
! DRAM scratch area base 0x00f0007000 (translated by the locked DRAM
! identity DTLB entry).
! =====================================================================
	.align 32
	.global dmmu_miss_hdlr
dmmu_miss_hdlr:
	set	0x00f0007000, %g7
	! count total DMMU-miss traps
	ldx	[%g7 + 0x60], %g1
	add	%g1, 1, %g1
	stx	%g1, [%g7 + 0x60]
	! handler entry tick
	rd	%tick, %g1
	stx	%g1, [%g7 + 0xa8]
	! fault VA from SFAR: ASI 0x58, offset 0x20
	mov	0x30, %g1		! DMMU tag-access (auto-written on miss)
	ldxa	[%g1] 0x58, %g2
	stx	%g2, [%g7 + 0x88]

	! ---------------- probe ps0 -----------------------------------
	mov	0, %g1
	ldxa	[%g1] 0x33, %g3		! cfg: ps0 pgsz at [2:0]
	and	%g3, 7, %g5
	ldxa	[%g1] 0x31, %g4		! ps0 TSB pointer
	ldx	[%g7 + 0x78], %g6
	add	%g6, 1, %g6
	stx	%g6, [%g7 + 0x78]	! ps0 probe count
	! validate page size {0,1,3,5}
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
	! shift = 13 + 3*pgsz
	add	%g5, %g5, %g3
	add	%g3, %g5, %g3
	add	%g3, 13, %g3
	srl	%g2, %g3, %g1		! va >> shift
	! mask = (1 << (9 + size)) - 1
	and	%g4, 0xf, %g3
	add	%g3, 9, %g3
	mov	1, %g5
	sll	%g5, %g3, %g5
	sub	%g5, 1, %g5
	and	%g1, %g5, %g1		! index
	! base = ptr & ~0x1fff; TTE addr = base + index*16
	set	0x1fff, %g3
	andn	%g4, %g3, %g4
	sll	%g1, 4, %g1
	add	%g4, %g1, %g4
	ldx	[%g4], %g1		! TTE tag
	ldx	[%g4 + 8], %g5		! TTE data
	! V bit (data[63]) must be 1
	srlx	%g5, 63, %g3
	and	%g3, 1, %g3
	cmp	%g3, 0
	be	%xcc, p1_start
	 nop
	! tag context [12:0] must match ctx 0
	set	0x1fff, %g3
	and	%g1, %g3, %g3
	cmp	%g3, 0
	bne	%xcc, p1_start
	 nop
	! canonical tag upper [63:48] = sign extension of va[47] (=0 here)
	srlx	%g1, 48, %g3
	cmp	%g3, 0
	bne	%xcc, p1_start
	 nop
	! decode TTE size = {data[48], data[62:61]}
	srlx	%g5, 61, %g3
	and	%g3, 3, %g3
	srlx	%g5, 48, %g6
	and	%g6, 1, %g6
	sll	%g6, 2, %g6
	or	%g3, %g6, %g3		! tte_pgsz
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
	! page-size-aware tag compare: shift = 13 + 3*tte_pgsz
	add	%g3, %g3, %g6
	add	%g6, %g3, %g6
	add	%g6, 13, %g6
	srl	%g2, %g6, %g3		! VA page bits
	srl	%g1, %g6, %g6		! TTE tag page bits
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
	and	%g5, 7, %g5		! ps1 pgsz
	ldxa	[%g1] 0x32, %g4		! ps1 TSB pointer
	ldx	[%g7 + 0x80], %g6
	add	%g6, 1, %g6
	stx	%g6, [%g7 + 0x80]	! ps1 probe count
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

	! ---------------- fill DTLB (data-in ASI 0x5c) ----------------
hdl_fill:
	! tag-access = {va[47:13], ctx 0}; write ASI 0x58 offset 0x30
	set	0x1fff, %g3
	andn	%g2, %g3, %g1
	mov	0x30, %g3
	stxa	%g1, [%g3] 0x58
	stxa	%g5, [%g0] 0x5c		! D-TLB data-in write
	! walker-hit counter
	ldx	[%g7 + 0x08], %g1
	add	%g1, 1, %g1
	stx	%g1, [%g7 + 0x08]
	ba	hdl_done
	 nop

	! ---------------- no TTE match: sentinel fill ----------------
	! Count the fallback and install an 8K mapping to the poison page
	! so a wrong index/tag is visible as wrong data (and cannot loop).
p1_fail:
	ldx	[%g7 + 0x70], %g1
	add	%g1, 1, %g1
	stx	%g1, [%g7 + 0x70]
	set	0x1fff, %g3
	andn	%g2, %g3, %g1
	mov	0x30, %g3
	stxa	%g1, [%g3] 0x58
	setx	0x80000000f000c002, %g1, %g5	! 8K -> PA 0x00f000c000
	stxa	%g5, [%g0] 0x5c

hdl_done:
	rd	%tick, %g1
	ldx	[%g7 + 0xa8], %g3
	sub	%g1, %g3, %g1		! handler entry->retry tick delta
	ldx	[%g7 + 0x90], %g3
	add	%g3, %g1, %g3
	stx	%g3, [%g7 + 0x90]	! accumulated
	stx	%g1, [%g7 + 0x98]	! last
	retry
	 nop
