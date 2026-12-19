! =====================================================================
! mmu_missprobeb (5.1 diagnostic instrument): LOAD-fault fill-and-retry, pure handler
!
! Dec-12 probe evidence: handler entered on a STORE-fault miss (entry
! count store landed in DRAM) then total silence before the next
! marker store.  mmu_xlate proves LOAD-fault fill-and-retry PASSES
! with a membar-free handler.  This probe isolates the variables:
! the handler here is PURE - counting in %g7 only, fill, retry - with
! zero memory access inside.  Variant b: faulting access is a LOAD.
! Pass contract: body completes, g7 == 1, verdict ta 0.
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
	mov	%g0, %g7
	mov	0x8, %l1
	stxa	%g0, [%l1] 0x21		! primary context = 0
	mov	0x10, %l1
	stxa	%g0, [%l1] 0x21		! secondary context = 0
	mov	0x30, %l3
	setx	0x0000fffff0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe00000fff0000002, %l4, %l6
	stxa	%l6, [%g0] 0x55		! ITLB entry 0 RED
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%g0] 0x5d		! DTLB entry 0 RED
	setx	0x00000000f0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe0000000f0000002, %l4, %l6
	mov	0x8, %l1
	stxa	%l6, [%l1] 0x55		! ITLB entry 1 DRAM
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d		! DTLB entry 1 DRAM
	wrhpr	%g0, 0x4, %hpstate
	mov	0xc, %g2
	stxa	%g2, [%g0] 0x45
	membar	#Sync
	mov	1, %l7
	PATCH_SLOT(0x0d00, probe_hdlr)
	! variant d: reproduce mmu_xlate's exact lifecycle before the
	! miss - insert VA 0x4420000, hit it once, demap-by-page, THEN
	! take the miss.  Isolates virgin-VA vs mapped-history as the
	! wedge differentiator.
	set	0x00f0300000, %l0	! golden preload
	setx	0x5a5a5a5a12345678, %l1, %l2
	stx	%l2, [%l0]
	membar	#Sync
	mov	0x30, %l3
	setx	0x0000000004420000, %l4, %l5
	stxa	%l5, [%l3] 0x58		! tag VA ctx0
	setx	0x80000000f0300002, %l4, %l6	! V 8K PA=0x00f0300000 W
	mov	0x20, %l1
	stxa	%l6, [%l1] 0x5d		! entry 4
	membar	#Sync
	set	0x4420000, %l0
	ldx	[%l0], %l3		! HIT once (warms whatever state)
	nop
	set	0x4420000, %l0
	stxa	%g0, [%l0] 0x5f		! demap-by-page primary-select
	membar	#Sync
	mov	2, %l7
	set	0x4420000, %l0
	ldx	[%l0], %l3		! LOAD miss: fill, retry, return
	nop
	mov	3, %l7
	cmp	%g7, 1
	bne	%xcc, fail
	 nop
	set	0x00f0020040, %l0	! completion evidence
	stx	%g7, [%l0]
	membar	#Sync
	ta	0
	nop

idle_exit:
	ta	0
	nop
fail:
	set	0x00f0020020, %l0
	stx	%l7, [%l0]
	membar	#Sync
	ta	1
	nop

! ----------------------------------------------------------------
! probe_hdlr: PURE fill-and-retry.  No memory access, no membar.
	.global probe_hdlr
probe_hdlr:
	add	%g7, 1, %g7
	setx	0x80000000f03e0002, %g1, %g4	! V 8K scratch W
	mov	0x28, %g5		! entry 5 - mmu_xlate's PROVEN fill
				! index (entry 11 wedges; the TLB entry
				! geometry in this build is unproven)
	stxa	%g4, [%g5] 0x5d
	retry
	nop
