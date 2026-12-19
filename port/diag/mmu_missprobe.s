! =====================================================================
! mmu_missprobe (5.1 diagnostic instrument, not a validation diag):
! isolates the fast_dmmu_miss fill-and-retry path that wedges mmu_pagesz.
!
! pagesz/r1+r2 evidence: exactly one tt 0x68 entry, handler fetches
! pc+0/pc+4 visible on the PCX tap, then total fetch silence for 45M
! cycles - with BOTH a done-skip handler and a fill-and-retry handler.
! mmu_xlate's fill-and-retry on a demapped page PASSES, so the wedge
! is condition-dependent.  Since icache-resident spinning is invisible
! on the tap, this probe writes progress markers to DRAM scratch from
! inside the handler:
!   cell+0x00  handler entry count (incremented each entry)
!   cell+0x08  last completed handler phase (1=counted 2=filled
!              3=about-to-retry)
!   cell+0x10  body progress: 1=pre-access 2=post-access
!   cell+0x18  the value the retried access returned
! Phases: A = store-miss probe, B = load-miss probe, each on a FRESH
! VA with no neighboring entries beyond the 4M identities.
! Step codes in %l7 as usual; pass = ta 0.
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
	! ---- phase A: STORE miss on VA 0x4400000 (no entry present)
	mov	2, %l7
	set	0x00f0020040, %l0	! body progress cell
	mov	1, %l2
	stx	%l2, [%l0]
	membar	#Sync
	set	0x4400000, %l0
	setx	0xabababababababab, %l1, %l2
	stx	%l2, [%l0]		! must miss once, fill, retry, land
	membar	#Sync
	mov	3, %l7
	set	0x00f0020040, %l0
	mov	2, %l2
	stx	%l2, [%l0]		! post-access marker
	membar	#Sync
	cmp	%g7, 1
	bne	%xcc, fail
	 nop
	! ---- phase B: LOAD miss on VA 0x4420000 (fresh)
	mov	4, %l7
	set	0x4420000, %l0
	ldx	[%l0], %l3		! must miss once, fill, retry
	nop
	mov	5, %l7
	set	0x00f0020048, %l0
	stx	%l3, [%l0]		! what the retried load returned
	membar	#Sync
	cmp	%g7, 2
	bne	%xcc, fail
	 nop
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
! probe_hdlr: instrumented fill-and-retry.  DRAM scratch is
! identity-mapped in ctx 0 = nucleus (handler access context at TL1).
	.global probe_hdlr
probe_hdlr:
	set	0x00f0020050, %g2	! handler entry count cell
	ldx	[%g2], %g3
	add	%g3, 1, %g3
	stx	%g3, [%g2]
	add	%g7, 1, %g7
	mov	1, %g3
	set	0x00f0020058, %g2
	stx	%g3, [%g2]		! phase 1: counted
	membar	#Sync
	setx	0x80000000f03e0002, %g1, %g4	! V 8K scratch W
	mov	0x58, %g5		! entry 11
	stxa	%g4, [%g5] 0x5d
	membar	#Sync
	mov	2, %g3
	set	0x00f0020058, %g2
	stx	%g3, [%g2]		! phase 2: filled
	membar	#Sync
	mov	3, %g3
	set	0x00f0020058, %g2
	stx	%g3, [%g2]		! phase 3: about to retry
	membar	#Sync
	retry
	nop
