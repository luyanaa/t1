! =====================================================================
! soc_tsb_hw.s - real-core integration diag for the hardware TSB miss
! assist (TLU descriptor shadow + t1_tsb_tlu_unit + PCX/L2 TTE requester
! + indexed DTLB fill).
!
! Phase 1 (hardware hit):
!   * TSB descriptor programmed through the real T1 software ASIs:
!       ASI 0x31 (D zctxt ps0 TSB base = PA 0xf0000000, size 0)
!       ASI 0x33 (D zctxt cfg: ps0=8K)
!   * TSB entry at index (VA1>>13)&0x1ff is preloaded with the T1 sun4r
!     software TTE tag/data mapping VA1=0x04410000 -> PA 0xf0002000.
!   * DMMU miss on VA1 triggers the TLU miss path; the hardware walker
!     fetches the TTE through the PCX/L2 TTE requester and fills the
!     real DTLB.  The trap handler polls the status MMIO register
!     (0xfff0025000) until the walk completes, then retries; the retry
!     hits the hardware-filled DTLB and returns the DRAM data.
!   * A second load on VA1 must not trap again.
!
! Phase 2 (software trap fallback):
!   * VA2=0x04420000 has no valid TSB entry -> hardware walker completes
!     with fallback (TTE miss), no TLB fill.
!   * The trap handler sees fallback, installs the software mapping
!     VA2 -> PA 0xf0004000 via the architectural ASIs, and retries.
!   * The load returns the known DRAM word and checks that exactly one
!     software fallback occurred while the hardware filled VA1.
!
! Scratch (PA):
!   0x00f0003000 last hardware-hit status word
!   0x00f0003008 last fallback status word
!   0x00f0003010 DMMU miss trap count
!   0x00f0003018 software fallback count
!   0x00f0003030 phase1 load result
!   0x00f0003038 phase2 load result
!   0x00f0003040 phase1 second-load result
!   0x00f0003048 phase2 second-load result
!   0x00f0003050 failing step code (on failure)
! =====================================================================
#define THREAD_MASK 0x1
#define SOC_DIAG_TSB_TRAPS 1
	.section .text
	.global main
main:
	! clear scratch words 3000..3057
	set	0xf0003000, %l0
	stx	%g0, [%l0+0]
	stx	%g0, [%l0+8]
	stx	%g0, [%l0+16]
	stx	%g0, [%l0+24]
	stx	%g0, [%l0+32]
	stx	%g0, [%l0+40]
	stx	%g0, [%l0+48]
	stx	%g0, [%l0+56]
	stx	%g0, [%l0+64]
	stx	%g0, [%l0+72]
	stx	%g0, [%l0+80]
	membar	#Sync

	! zero primary/secondary contexts (ASI 0x21)
	mov	0x8, %l1
	stxa	%g0, [%l1] 0x21
	mov	0x10, %l1
	stxa	%g0, [%l1] 0x21

	! program D zero-context ps0 TSB descriptor and context config
	mov	1, %l7
	setx	0x00000000f0000000, %l4, %l5
	stxa	%l5, [%g0] 0x31		! DMMU ZCTXT PS0 TSB base, size=0
	stxa	%g0, [%g0] 0x33		! DMMU ZCTXT cfg: ps0=8K, ps1=8K
	membar	#Sync

	! insert RED + DRAM 4M identity ITLB/DTLB entries (same as mmu_xlate)
	mov	2, %l7
	mov	0x30, %l3
	setx	0x0000fffff0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50		! IMMU tag access
	setx	0xe00000fff0000002, %l4, %l6
	stxa	%l6, [%g0] 0x55		! ITLB entry 0
	stxa	%l5, [%l3] 0x58		! DMMU tag access
	stxa	%l6, [%g0] 0x5d		! DTLB entry 0
	setx	0x00000000f0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe0000000f0000002, %l4, %l6
	mov	0x8, %l1
	stxa	%l6, [%l1] 0x55		! ITLB entry 1
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d		! DTLB entry 1

	! leave hypervisor-lite mode and enable I/D translation
	mov	3, %l7
	wrhpr	%g0, 0x4, %hpstate
	mov	0xc, %g2
	stxa	%g2, [%g0] 0x45
	membar	#Sync

	! ---- Phase 1: hardware TSB hit fills DTLB ----
	mov	4, %l7
	set	0x04410000, %l0
	ldx	[%l0], %l3
	set	0xf0003030, %l1
	stx	%l3, [%l1]
	setx	0x1122334455667788, %l4, %l5
	cmp	%l3, %l5
	bne	%xcc, fail
	 nop

	! second load must hit the hardware-filled DTLB (no new trap)
	mov	5, %l7
	set	0x04410000, %l0
	ldx	[%l0], %l3
	set	0xf0003040, %l1
	stx	%l3, [%l1]
	cmp	%l3, %l5
	bne	%xcc, fail
	 nop

	! exactly one DMMU trap so far
	mov	6, %l7
	set	0xf0003010, %l1
	ldx	[%l1], %l2
	set	1, %l3
	cmp	%l2, %l3
	bne	%xcc, fail
	 nop

	! hit status bits [4:0] = desc_ok(1), side0, fallback0, hit1, busy0 = 0x12
	mov	7, %l7
	set	0xf0003000, %l1
	ldx	[%l1], %l2
	and	%l2, 0x1f, %l2
	set	0x12, %l3
	cmp	%l2, %l3
	bne	%xcc, fail
	 nop

	! ---- Phase 2: TTE miss -> software trap fallback ----
	mov	8, %l7
	set	0x04420000, %l0
	ldx	[%l0], %l3
	set	0xf0003038, %l1
	stx	%l3, [%l1]
	setx	0xdeadbeefcafebabe, %l4, %l5
	cmp	%l3, %l5
	bne	%xcc, fail
	 nop

	! second load must hit the software-filled DTLB (no new trap)
	mov	9, %l7
	set	0x04420000, %l0
	ldx	[%l0], %l3
	set	0xf0003048, %l1
	stx	%l3, [%l1]
	cmp	%l3, %l5
	bne	%xcc, fail
	 nop

	! exactly two DMMU traps total
	mov	10, %l7
	set	0xf0003010, %l1
	ldx	[%l1], %l2
	set	2, %l3
	cmp	%l2, %l3
	bne	%xcc, fail
	 nop

	! exactly one software fallback
	mov	11, %l7
	set	0xf0003018, %l1
	ldx	[%l1], %l2
	set	1, %l3
	cmp	%l2, %l3
	bne	%xcc, fail
	 nop

	! fallback status bits [4:0] = desc_ok(1), side0, fallback1, hit0, busy0 = 0x14
	mov	12, %l7
	set	0xf0003008, %l1
	ldx	[%l1], %l2
	and	%l2, 0x1f, %l2
	set	0x14, %l3
	cmp	%l2, %l3
	bne	%xcc, fail
	 nop

	ta	0x00
	 nop
fail:
	set	0xf0003050, %l1
	stx	%l7, [%l1]
	membar	#Sync
	ta	0x01
	 nop

! ---------------- preloaded DRAM TSB / data pages ----------------
	.section .drambuf,"aw"
	.global tsb_area
tsb_area:
	! TSB base PA 0xf0000000, 8K entries; VA 0x04410000 index 0x08
	.org 0x80
	.xword	0x0000000004410000	! TTE tag: VA[47:13]|context0
	.xword	0x80000000f0002002	! TTE data: V,8K,PA=0xf0002000,W
	.org 0x2000
	.xword	0x1122334455667788	! phase1 mapped data page
	.org 0x4000
	.xword	0xdeadbeefcafebabe	! phase2 software-fallback page
