! mmio_sub.s - post-D P0-2 acceptance diag: MMIO shadow subword store
! semantics.  First diag to exercise byte/halfword/word stores against
! the bench io shadow and verify that untouched bytes survive.
!
! Defect under test (TODO P0-2): pre-fix mmio_shadow_write wrote the
! whole 64-bit doubleword for any store size, so a byte store clobbered
! its seven neighbors.  Post-fix it must merge exactly the addressed
! bytes (size+address byte enables, silicon: jbi_ncio_prqq_ctl.v:436-455).
!
! Addressing notes (mmio_xcore precedent):
!   - RED-window sign-extended VAs 0xfffffffff000xxxx; the bench
!     responder is the component under test.
!   - Test areas at red offsets 0x8000/0x8100: clear of the trap table
!     (0x0000-0x3fff), the boot body (0x4000-0x415f), .text/.data
!     (0x10000+) and the .tstatus verdict alias.  mmio_xcore's areas
!     (0x2000/0x2100) sit INSIDE the software trap vector slots - its
!     residual failures are tracked separately in P0-2's precondition
!     investigation (DIAG_STATUS post-D P0-1b).
!   - core0 writes 0xfffffffff0008000+; core1 writes 0xfffffffff0008100+.
!     No overlap, no vector aliasing.
!
! Expected-value construction.  Memory is big-endian: byte lane k of a
! doubleword is bits [63-8k -: 8].  A naturally aligned stX at address
! A = {X8, k} writes nby bytes into lanes k..k+nby-1.  Fill bytes are
! the index value (0xAA, 0xBB, ...) so any clobber is visible.
!
!   step 1  stx fill 0xAAAAAAAAAAAAAAAA at [X]
!   step 2  stb 0xC1 at [X+0]      -> byte0 = C1
!   step 3  sth 0xC2C3 at [X+2]    -> byte2/3 = C2 C3
!   step 4  st  0xC4C5C6C7 at [X+4]-> byte4-7 = C4 C5 C6 C7
!   step 5  load-back, expect 0xC1AAC2C3_C4C5C6C7
!   step 6  stx fill2 0xBBBBBBBBBBBBBBBB at [X+8]
!   step 7  stb 0xD7 at [X+15]     -> byte7 of word1 = D7
!   step 8  sth 0xD5D6 at [X+14]   -> overwrites byte6/7: D5 D6
!   step 9  stb 0xD0 at [X+8]      -> byte0 of word1 = D0
!   step 10 load-back word1, expect 0xD0BBBBBB_BBBBD5D6
!   step 11 cross-check the OTHER core's area reads as its final
!           values only after that core published a done-flag -
!           no wait: disjointness is enough, cross-core visibility of
!           MMIO stores is already mmio_xcore's job; here each core
!           verifies only its own area and reports.

#define THREAD_MASK 0xff
	.section .text
	.global main
main:
	ta	0x2e			! T_RD_THID: %o1 = global thread id
	nop
	mov	%o1, %l6

	! common prologue (mmio_xcore shape)
	mov	0x8, %l1
	stxa	%g0, [%l1] 0x21		! primary context = 0
	mov	0x10, %l1
	stxa	%g0, [%l1] 0x21		! secondary context = 0
	mov	0x30, %l3
	setx	0x0000fffff0000000, %l4, %l5	! RED-window tag
	stxa	%l5, [%l3] 0x50		! IMMU tag access
	setx	0xe00000fff0000002, %l4, %l0	! V sz=4M PA=0xfff0000000 W
	stxa	%l0, [%g0] 0x55		! ITLB data access, entry 0
	stxa	%l5, [%l3] 0x58		! DMMU tag access
	stxa	%l0, [%g0] 0x5d		! DTLB data access, entry 0
	setx	0x00000000f0000000, %l4, %l5	! DRAM-window tag
	stxa	%l5, [%l3] 0x50
	setx	0xe0000000f0000022, %l4, %l0	! V sz=4M PA=0x00f0000000 W CP=1
	mov	0x8, %l1
	stxa	%l0, [%l1] 0x55		! ITLB entry 1
	stxa	%l5, [%l3] 0x58
	stxa	%l0, [%l1] 0x5d		! DTLB entry 1
	wrhpr	%g0, 0x4, %hpstate	! hypervisor-lite (R12-proven mode)
	mov	0xc, %g2
	stxa	%g2, [%g0] 0x45		! LSU CR: IM|DM, IC=DC=0
	membar	#Sync
	wrpr	%g0, 0, %pil

	th_fork(mm_label)
mm_label_0:
	ba	t0_body
	 nop
mm_label_4:
	ba	t4_body
	 nop
mm_label_1:
mm_label_2:
mm_label_3:
mm_label_5:
mm_label_6:
mm_label_7:
	ta	0x00			! idle threads report pass

! ===================================================================
! body macro: %l0 = test area base (this core), %l7 = step code
! (+0x10 on core1).  The sequence is position-independent.
! ===================================================================

! ---- core0 thread0 ------------------------------------------------
t0_body:
	mov	1, %l7
	setx	0xfffffffff0008000, %l1, %l0
	ba	mm_body
	 nop

! ---- core1 thread0 (identical shape, own area) --------------------
t4_body:
	mov	0x11, %l7
	setx	0xfffffffff0008100, %l1, %l0
	ba	mm_body
	 nop

! ---- shared body --------------------------------------------------
mm_body:
	! step x1: fill word0 with 0xAA bytes
	setx	0xaaaaaaaaaaaaaaaa, %l1, %l2
	stx	%l2, [%l0]
	membar	#Sync
	mov	2, %l7
	! step x2: stb 0xC1 at [X+0]  (byte0)
	mov	0xc1, %l3
	stb	%l3, [%l0]
	mov	3, %l7
	! step x3: sth 0xC2C3 at [X+2]  (byte2/3)
	setx	0x000000000000c2c3, %l1, %l3
	sth	%l3, [%l0+2]
	mov	4, %l7
	! step x4: st 0xC4C5C6C7 at [X+4]  (byte4-7)
	setx	0x00000000c4c5c6c7, %l1, %l3
	st	%l3, [%l0+4]
	membar	#Sync
	mov	5, %l7
	! step x5: load-back, expect 0xC1AAC2C3_C4C5C6C7
	ldx	[%l0], %l4
	setx	0xc1aac2c3c4c5c6c7, %l1, %l5
	cmp	%l4, %l5
	bne	%xcc, fail
	 nop
	mov	6, %l7
	! step x6: fill word1 with 0xBB bytes
	setx	0xbbbbbbbbbbbbbbbb, %l1, %l2
	stx	%l2, [%l0+8]
	membar	#Sync
	mov	7, %l7
	! step x7: stb 0xD7 at [X+15] (byte7 of word1)
	mov	0xd7, %l3
	stb	%l3, [%l0+15]
	mov	8, %l7
	! step x8: sth 0xD5D6 at [X+14] (byte6/7, overwrites D7)
	setx	0x000000000000d5d6, %l1, %l3
	sth	%l3, [%l0+14]
	mov	9, %l7
	! step x9: stb 0xD0 at [X+8] (byte0 of word1)
	mov	0xd0, %l3
	stb	%l3, [%l0+8]
	membar	#Sync
	mov	10, %l7
	! step x10: load-back word1, expect 0xD0BBBBBB_BBBBD5D6
	ldx	[%l0+8], %l4
	setx	0xd0bbbbbbbbbbd5d6, %l1, %l5
	cmp	%l4, %l5
	bne	%xcc, fail
	 nop
	mov	11, %l7
	ta	0x00			! done
	 nop

fail:
	ta	0x01			! T_BAD_TRAP
	nop
