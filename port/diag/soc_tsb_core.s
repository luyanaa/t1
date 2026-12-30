! =====================================================================
! soc_tsb_core.s - R47/P1 real-core TSB walker tests (single thread 0).
!
! Phases:
!   1 DTLB 8K hardware fill + per-thread status words
!   2 ITLB 8K hardware fill (VA 0x04450000 aliases Boot ROM text page)
!   3 PS1-only descriptor (ps0 split, ps1 valid) hardware fill
!   4 nonzero primary context (ctx=1) descriptor + TTE match/fill
!   5 permission: hardware-filled W=0 page loads, store traps tt 0x6c
!   6 64K large page: intra-page offsets 0 / 0x2000 / 0xf000
!   7 4M large page: offsets 0x300000 / 0x3ff000
!   8 unsupported 512K TTE -> hardware fallback; software handler fill
!   9 per-thread status words (owner/flags/counters) and trap counts
!
! Generic R47 trap handlers live in t1boot_min.s (SOC_DIAG_TSB_R47).
! Scratch: 0x00f0040000 + tid*0x80; config: 0x00f0041000 + tid*0x40;
! I-code marker: 0x00f0048000; fail step: 0x00f0048f00.
! =====================================================================
#define THREAD_MASK 0x1
#define SOC_DIAG_TSB_R47 1

	.section .text
	.global main

.macro SETXRET sym, tmp, rd
	setx	\sym, \tmp, \rd
	mov	-1, \tmp
	sllx	\tmp, 48, \tmp
	or	\rd, \tmp, \rd
.endm

.macro CHECK_MASK reg, mask, exp, step
	set	\step, %l7
	set	\mask, %l6
	and	\reg, %l6, %l6
	set	\exp, %l5
	cmp	%l6, %l5
	be	1f
	 nop
	ba	fail
	 nop
1:
.endm

.macro CHECK_EQ reg, val, step
	set	\step, %l7
	set	\val, %l6
	cmp	\reg, %l6
	be	1f
	 nop
	ba	fail
	 nop
1:
.endm

main:
	ta	0x2e
	nop
	cmp	%o1, 0
	bne	%xcc, idle_exit
	 nop

	! ----------------------------------------------------------------
	! Clear thread0 scratch/status/config words used by the R47 handler.
	! (Individual stores: a 1024-word loop would dominate sim cycles.)
	! ----------------------------------------------------------------
	set	0x00f0040000, %l0
	stx	%g0, [%l0]
	stx	%g0, [%l0 + 8]
	stx	%g0, [%l0 + 0x10]
	stx	%g0, [%l0 + 0x18]
	stx	%g0, [%l0 + 0x20]
	stx	%g0, [%l0 + 0x28]
	stx	%g0, [%l0 + 0x30]
	stx	%g0, [%l0 + 0x38]
	stx	%g0, [%l0 + 0x40]
	set	0x00f0041000, %l0
	stx	%g0, [%l0 + 0x18]
	stx	%g0, [%l0 + 0x38]

	! ----------------------------------------------------------------
	! Runtime physical preloads (translation still OFF)
	! ----------------------------------------------------------------
	! Goldens
	set	0x00f0010000, %l0
	setx	0x1111222233334444, %l1, %l2
	stx	%l2, [%l0]
	set	0x00f0012000, %l0
	setx	0x2222333344445555, %l1, %l2
	stx	%l2, [%l0]
	set	0x00f0014000, %l0
	setx	0x3333444455556666, %l1, %l2
	stx	%l2, [%l0]
	set	0x00f0016000, %l0
	setx	0x4444555566667777, %l1, %l2
	stx	%l2, [%l0]
	set	0x00f0018000, %l0
	setx	0x5555666677778888, %l1, %l2
	stx	%l2, [%l0]
	set	0x00f0200000, %l0
	setx	0xabcdef0123456789, %l1, %l2
	stx	%l2, [%l0]
	set	0x00f0202000, %l0
	setx	0x0badf00dcafebabe, %l1, %l2
	stx	%l2, [%l0]
	set	0x00f020f000, %l0
	setx	0xfeedface12345678, %l1, %l2
	stx	%l2, [%l0]
	set	0x00f0300000, %l0
	setx	0x13579bdf2468ace0, %l1, %l2
	stx	%l2, [%l0]
	set	0x00f03ff000, %l0
	setx	0x2468ace013579bdf, %l1, %l2
	stx	%l2, [%l0]

	membar	#Sync

	! ----------------------------------------------------------------
	! Contexts 0, identity maps for ctx0 + ctx1 (ITLB/DTLB)
	! ----------------------------------------------------------------
	mov	0x8, %l1
	stxa	%g0, [%l1] 0x21
	mov	0x10, %l1
	stxa	%g0, [%l1] 0x21
	mov	0x30, %l3
	! ctx0 RED/DRAM ITLB slots 0/1 and DTLB slots 0/1
	setx	0x0000fffff0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe00000fff0000002, %l4, %l6
	stxa	%l6, [%g0] 0x55
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%g0] 0x5d
	setx	0x00000000f0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe0000000f0000002, %l4, %l6
	mov	0x8, %l1
	stxa	%l6, [%l1] 0x55
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d
	! ctx1 RED/DRAM ITLB slots 0x30/0x31 and DTLB slots 0x30/0x31
	setx	0x0000fffff0000001, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe00000fff0000002, %l4, %l6
	mov	0x180, %l1
	stxa	%l6, [%l1] 0x55
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d
	setx	0x00000000f0000001, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe0000000f0000002, %l4, %l6
	mov	0x188, %l1
	stxa	%l6, [%l1] 0x55
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d

	! Enable translation
	wrhpr	%g0, 0x4, %hpstate
	mov	0xd, %g2		! IM|DM + I$ enable (sim speed; D$ off)
	stxa	%g2, [%g0] 0x45
	membar	#Sync

	! ================================================================
	! Phase 1: DTLB 8K hardware hit
	! ================================================================
	mov	1, %l7
	setx	0x00000000f0000000, %l4, %l5
	stxa	%l5, [%g0] 0x31
	stxa	%g0, [%g0] 0x33
	membar	#Sync
	set	0x04410000, %l0
	ldx	[%l0], %l1
	setx	0x1111222233334444, %l4, %l5
	cmp	%l1, %l5
	bne	%xcc, fail
	 nop
	! status word0/word1/word2
	setx	0xfffffffff0025000, %g1, %l0
	ldx	[%l0], %l1
	ldx	[%l0 + 8], %l2
	ldx	[%l0 + 16], %l3
	CHECK_MASK %l1, 0x3f, 0x12, 0x11
	CHECK_EQ %l2, 0x1020, 0x12
	CHECK_MASK %l3, 0xbf, 0x89, 0x13
	! high bytes of word2 should be zero
	srl	%l3, 8, %l4
	CHECK_EQ %l4, 0, 0x14
	! D trap count=1, I trap count=0
	set	0x00f0040000, %l0
	ldx	[%l0], %l1
	CHECK_EQ %l1, 1, 0x15
	ldx	[%l0 + 8], %l1
	CHECK_EQ %l1, 0, 0x16
	! second load hits, no new trap
	set	0x04410000, %l0
	ldx	[%l0], %l1
	set	0x00f0040000, %l0
	ldx	[%l0], %l2
	CHECK_EQ %l2, 1, 0x17

	! ================================================================
	! Phase 2: ITLB 8K hardware hit (fresh VA aliased to Boot ROM text)
	! ================================================================
	mov	2, %l7
	setx	0x00000000f000e000, %l4, %l5
	stxa	%l5, [%g0] 0x35
	stxa	%g0, [%g0] 0x37
	membar	#Sync
	set	0x00f0048000, %l0
	stx	%g0, [%l0]
	SETXRET	tsb_itext_ret, %g1, %g3
	setx	tsb_itext_rom, %g1, %l1
	set	0x1fff, %l4
	and	%l1, %l4, %l1
	set	0x04450000, %l4
	or	%l1, %l4, %l1
	jmp	%l1
	 nop
tsb_itext_ret:
	set	0x00f0048000, %l0
	ldx	[%l0], %l1
	setx	0x13572468acef1357, %l4, %l5
	cmp	%l1, %l5
	bne	%xcc, fail
	 nop
	setx	0xfffffffff0025000, %g1, %l0
	ldx	[%l0], %l1
	ldx	[%l0 + 8], %l2
	ldx	[%l0 + 16], %l3
	CHECK_MASK %l1, 0x3f, 0x1a, 0x21
	CHECK_EQ %l2, 0x1028, 0x22
	CHECK_MASK %l3, 0xbf, 0x99, 0x23
	set	0x00f0040008, %l0
	ldx	[%l0], %l1
	CHECK_EQ %l1, 1, 0x24
	set	0x00f0040000, %l0
	ldx	[%l0], %l1
	CHECK_EQ %l1, 1, 0x25

	! ================================================================
	! Phase 3: PS1-only (ps0 split, ps1 valid)
	! ================================================================
	mov	3, %l7
	! ps0 base0 with split bit12=1 (base bits [47:13] unchanged)
	setx	0x00000000f0001000, %l4, %l5
	stxa	%l5, [%g0] 0x31
	setx	0x00000000f0002000, %l4, %l5
	stxa	%l5, [%g0] 0x32
	stxa	%g0, [%g0] 0x33
	membar	#Sync
	set	0x04430000, %l0
	ldx	[%l0], %l1
	setx	0x2222333344445555, %l4, %l5
	cmp	%l1, %l5
	bne	%xcc, fail
	 nop
	setx	0xfffffffff0025000, %g1, %l0
	ldx	[%l0], %l1
	ldx	[%l0 + 8], %l2
	ldx	[%l0 + 16], %l3
	CHECK_MASK %l1, 0x3f, 0x12, 0x31
	CHECK_EQ %l2, 0x1040, 0x32
	CHECK_MASK %l3, 0xbf, 0x89, 0x33
	set	0x00f0040000, %l0
	ldx	[%l0], %l1
	CHECK_EQ %l1, 2, 0x34

	! ================================================================
	! Phase 4: nonzero context (ctx=1) hardware hit
	! ================================================================
	mov	4, %l7
	mov	0x8, %l1
	mov	1, %l2
	stxa	%l2, [%l1] 0x21
	setx	0x00000000f0004000, %l4, %l5
	stxa	%l5, [%g0] 0x39
	stxa	%g0, [%g0] 0x3b
	membar	#Sync
	set	0x04440000, %l0
	ldx	[%l0], %l1
	setx	0x3333444455556666, %l4, %l5
	cmp	%l1, %l5
	bne	%xcc, fail
	 nop
	setx	0xfffffffff0025000, %g1, %l0
	ldx	[%l0], %l1
	ldx	[%l0 + 8], %l2
	ldx	[%l0 + 16], %l3
	CHECK_MASK %l1, 0x3f, 0x12, 0x41
	CHECK_EQ %l2, 0x1020, 0x42
	CHECK_MASK %l3, 0xbf, 0x89, 0x43
	mov	0x8, %l1
	stxa	%g0, [%l1] 0x21
	membar	#Sync
	set	0x00f0040000, %l0
	ldx	[%l0], %l1
	CHECK_EQ %l1, 3, 0x44

	! ================================================================
	! Phase 5: permission W=0 hardware fill, store traps tt 0x6c
	! ================================================================
	mov	5, %l7
	setx	0x00000000f0006000, %l4, %l5
	stxa	%l5, [%g0] 0x31
	stxa	%l5, [%g0] 0x32
	stxa	%g0, [%g0] 0x33
	membar	#Sync
	set	0x04460000, %l0
	ldx	[%l0], %l1
	setx	0x4444555566667777, %l4, %l5
	cmp	%l1, %l5
	bne	%xcc, fail
	 nop
	setx	0xfffffffff0025000, %g1, %l0
	ldx	[%l0], %l1
	ldx	[%l0 + 8], %l2
	ldx	[%l0 + 16], %l3
	CHECK_MASK %l1, 0x3f, 0x12, 0x51
	CHECK_EQ %l2, 0x1020, 0x52
	CHECK_MASK %l3, 0xbf, 0x89, 0x53
	set	0x00f0040000, %l0
	ldx	[%l0], %l1
	CHECK_EQ %l1, 4, 0x54
	! store to W=0 page must trap tt 0x6c and be suppressed
	mov	6, %l7
	set	0x04460000, %l0
	setx	0xdeadbeefdeadbeef, %l4, %l2
	stx	%l2, [%l0]
	set	0x00f0040040, %l0
	ldx	[%l0], %l1
	CHECK_EQ %l1, 1, 0x61
	set	0x04460000, %l0
	ldx	[%l0], %l1
	setx	0x4444555566667777, %l4, %l5
	cmp	%l1, %l5
	bne	%xcc, fail
	 nop
	set	0x00f0040000, %l0
	ldx	[%l0], %l1
	CHECK_EQ %l1, 4, 0x62

	! ================================================================
	! Phase 6: 64K large page hardware fill
	! ================================================================
	mov	7, %l7
	setx	0x00000000f0008000, %l4, %l5
	stxa	%l5, [%g0] 0x31
	mov	1, %l3
	stxa	%l3, [%g0] 0x33		! ps0/ps1 descriptor page size 64K
	membar	#Sync
	set	0x04600000, %l0
	ldx	[%l0], %l1
	setx	0xabcdef0123456789, %l4, %l5
	cmp	%l1, %l5
	bne	%xcc, fail
	 nop
	setx	0xfffffffff0025000, %g1, %l0
	ldx	[%l0], %l1
	ldx	[%l0 + 8], %l2
	ldx	[%l0 + 16], %l3
	CHECK_MASK %l1, 0x3f, 0x12, 0x71
	CHECK_EQ %l2, 0x1020, 0x72
	CHECK_MASK %l3, 0xbf, 0x89, 0x73
	set	0x04602000, %l0
	ldx	[%l0], %l1
	setx	0x0badf00dcafebabe, %l4, %l5
	cmp	%l1, %l5
	bne	%xcc, fail
	 nop
	set	0x0460f000, %l0
	ldx	[%l0], %l1
	setx	0xfeedface12345678, %l4, %l5
	cmp	%l1, %l5
	bne	%xcc, fail
	 nop
	set	0x00f0040000, %l0
	ldx	[%l0], %l1
	CHECK_EQ %l1, 5, 0x74

	! ================================================================
	! Phase 7: 4M large page hardware fill
	! ================================================================
	mov	8, %l7
	setx	0x00000000f000a000, %l4, %l5
	stxa	%l5, [%g0] 0x31
	mov	3, %l3
	stxa	%l3, [%g0] 0x33		! ps0/ps1 descriptor page size 4M
	membar	#Sync
	set	0x04b00000, %l0
	ldx	[%l0], %l1
	setx	0x13579bdf2468ace0, %l4, %l5
	cmp	%l1, %l5
	bne	%xcc, fail
	 nop
	setx	0xfffffffff0025000, %g1, %l0
	ldx	[%l0], %l1
	ldx	[%l0 + 8], %l2
	ldx	[%l0 + 16], %l3
	CHECK_MASK %l1, 0x3f, 0x12, 0x81
	CHECK_EQ %l2, 0x1020, 0x82
	CHECK_MASK %l3, 0xbf, 0x89, 0x83
	set	0x04bff000, %l0
	ldx	[%l0], %l1
	setx	0x2468ace013579bdf, %l4, %l5
	cmp	%l1, %l5
	bne	%xcc, fail
	 nop
	set	0x00f0040000, %l0
	ldx	[%l0], %l1
	CHECK_EQ %l1, 6, 0x84

	! ================================================================
	! Phase 8: unsupported 512K TTE -> hardware fallback -> SW fill
	! ================================================================
	mov	9, %l7
	setx	0x00000000f000c000, %l4, %l5
	stxa	%l5, [%g0] 0x31
	stxa	%l5, [%g0] 0x32
	stxa	%g0, [%g0] 0x33
	! configure thread0 D software fill for VA 0x05000000 -> PA f0018000
	set	0x00f0041000, %l0
	setx	0x0000000005000000, %l1, %l2
	stx	%l2, [%l0]
	setx	0x80000000f0018002, %l1, %l2
	stx	%l2, [%l0 + 8]
	set	0x1f0, %l1
	stx	%l1, [%l0 + 16]
	mov	1, %l1
	stx	%l1, [%l0 + 24]
	membar	#Sync
	set	0x05000000, %l0
	ldx	[%l0], %l1
	setx	0x5555666677778888, %l4, %l5
	cmp	%l1, %l5
	bne	%xcc, fail
	 nop
	setx	0xfffffffff0025000, %g1, %l0
	ldx	[%l0], %l1
	ldx	[%l0 + 8], %l2
	ldx	[%l0 + 16], %l3
	CHECK_MASK %l1, 0x3f, 0x14, 0x91
	CHECK_EQ %l2, 0x1040, 0x92
	CHECK_MASK %l3, 0xbf, 0x8a, 0x93
	set	0x00f0040000, %l0
	ldx	[%l0], %l1
	CHECK_EQ %l1, 7, 0x94
	! total status counters: miss=8, hit=7, fallback=1, cancel=0
	setx	0xfffffffff0025000, %g1, %l0
	ldx	[%l0 + 24], %l1
	ldx	[%l0 + 32], %l2
	ldx	[%l0 + 40], %l3
	ldx	[%l0 + 48], %l4
	CHECK_EQ %l1, 8, 0x95
	CHECK_EQ %l2, 7, 0x96
	CHECK_EQ %l3, 1, 0x97
	CHECK_EQ %l4, 0, 0x98

	ta	0x00
	 nop

idle_exit:
	ta	0x00
	 nop
fail:
	set	0x00f0048f00, %l0
	stx	%l7, [%l0]
	membar	#Sync
	ta	0x01
	 nop

	! ----------------------------------------------------------------
	! TSB TTE preload (big-endian memory words; .drambuf base PA f0000000)
	! ----------------------------------------------------------------
	.section .drambuf,"aw"
	.global tsb_preload
tsb_preload:
	.org 0x80		! base0 + 0x80: VA 0x04410000 ctx0 -> PA f0010000 (8K)
	.xword 0x0000000004410000
	.xword 0x80000000f0010002
	.org 0x2180		! base1 + 0x180: VA 0x04430000 -> PA f0012000 (8K)
	.xword 0x0000000004430000
	.xword 0x80000000f0012002
	.org 0x4200		! base2 + 0x200: VA 0x04440000 ctx1 -> PA f0014000
	.xword 0x0000000004440001
	.xword 0x80000000f0014002
	.org 0x6300		! base3 + 0x300: VA 0x04460000 -> PA f0016000 (W=0)
	.xword 0x0000000004460000
	.xword 0x80000000f0016000
	.org 0x8600		! base4 + 0x600 (64K idx 0x60): VA 0x04600000 -> PA f0200000
	.xword 0x0000000004600000
	.xword 0xa0000000f0200002
	.org 0xa120		! base5 + 0x120 (4M idx 0x12): VA 0x04800000 -> PA f0000000
	.xword 0x0000000004800000
	.xword 0xe0000000f0000002
	.org 0xc000		! base6 + 0x0: VA 0x05000000 -> unsupported 512K
	.xword 0x0000000005000000
	.xword 0xc0000000f0018002
	.org 0xe280		! base7 + 0x280: VA 0x04450000 -> PA fff0008000 (ROM)
	.xword 0x0000000004450000
	.xword 0x800000fff0008002

	! ----------------------------------------------------------------
	! ITLB code page target: same Boot ROM text page, aliased at
	! VA 0x04450000 by the I-side TSB TTE (PA 0xfff0008000).
	! ----------------------------------------------------------------
	.section .text
	.global tsb_itext_rom
tsb_itext_rom:
	set	0x00f0048000, %g1
	setx	0x13572468acef1357, %g4, %g5
	stx	%g5, [%g1]
	membar	#Sync
	jmp	%g3
	 nop
