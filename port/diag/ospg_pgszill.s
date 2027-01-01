! =====================================================================
! ospg_pgszill.s - 512 KiB / 32 MiB TTE page-size illegality via the
! TSB software-walk path (full-chip bench).
!
! THIS IS NOT AN OS BOOT.  Synthetic full-chip diagnostic.
!
! The existing port/diag/mmu_pgszill.s inserts illegal-encoding TTEs
! directly with the DTLB data-access ASI (0x5d) and observes the
! architectural data_access_exception (tt 0x30) at the stxa.  It does NOT
! cover TSB entries or a software TSB walk.  This diag adds that coverage:
!   * builds a TSB at PA 0x00f0000000 with three 8K TSB descriptors:
!       idx 0: VA 0x04400000, TTE size encoding 010 (512 KiB) -> PA 8000
!       idx 1: VA 0x04402000, TTE size encoding 100 (32 MiB)  -> PA a000
!       idx 2: VA 0x04404000, TTE size encoding 000 (8 KiB legal)
!   * installs a tt 0x68 software-walk handler that reads the TTE via the
!     documented TSB index formula/tag layout:
!       - legal supported TTE sizes are filled to the DTLB (data-in ASI
!         0x5c) and the faulting load is retried;
!       - illegal TTE size encodings are recorded (TTE data, pgsz code)
!         and the faulting load is done-skipped (NOT filled and NOT
!         silently treated as an 8K mapping).
!   * main then takes the exact TTE data recorded from the TSB walk and
!     attempts the architectural DTLB fill itself at TL0 (tag-access ASI
!     0x58 + D-TLB data-in ASI 0x5c).  The hardware must reject that write
!     with tt 0x30 (data_access_exception); a second access to the same VA
!     must still miss (no silent 8K mapping was installed).
!   * a legal 8K TSB entry is exercised as the positive control: it fills
!     and reads the real physical pattern from PA 0x00f0010000.
!
! Both tt 0x30 and tt 0x10 slots are patched with counters so the actual
! delivered trap type is measured (RTL lsu_excpctl.v:887-903 predicts
! tt 0x30 at the illegal fill stxa; tt 0x10 is counted too in case the
! architecture reports illegal instruction instead).
!
! Scratch PA 0x00f0002000:
!   +0x00 dmmu traps  +0x08 fills  +0x10 fallbacks  +0x18 illegal_seen
!   +0x20 tt30 count  +0x28 tt10 count
!   +0x30 last fault VA  +0x38 last illegal TTE data  +0x40 last pgsz
!   +0x48 ps0 probes
!   +0x100.. result words (Q STL2 log lines)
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
	set	0x00f0002000, %l0
	mov	0, %l1
	mov	0x40, %l2
1:	stx	%l1, [%l0]
	add	%l0, 8, %l0
	deccc	%l2
	bne	1b
	 nop

	! --- TSB at 0x00f0000000 --------------------------------------
	set	0x00f0000000, %l0
	! idx 0: VA 0x04400000 -> illegal 512K (size encoding 010)
	setx	0x0000000004400000, %l1, %l2
	stx	%l2, [%l0 + 0x00]
	setx	0xc0000000f0008002, %l1, %l2
	stx	%l2, [%l0 + 0x08]
	! idx 1: VA 0x04402000 -> illegal 32M (size encoding 100)
	setx	0x0000000004402000, %l1, %l2
	stx	%l2, [%l0 + 0x10]
	setx	0x80010000f000a002, %l1, %l2
	stx	%l2, [%l0 + 0x18]
	! idx 2: VA 0x04404000 -> legal 8K
	setx	0x0000000004404000, %l1, %l2
	stx	%l2, [%l0 + 0x20]
	setx	0x80000000f0010002, %l1, %l2
	stx	%l2, [%l0 + 0x28]

	! --- patterns --------------------------------------------------
	set	0x00f0010000, %l0
	setx	0xcafe000000000001, %l1, %l2
	stx	%l2, [%l0]
	! poison page for unexpected no-TTE fallback (PA 0x00f000c000)
	set	0x00f000c000, %l0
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

	! identity DTLB/ITLB entries RED + DRAM, locked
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

	PATCH_SLOT(0x0d00, dmmu_miss_hdlr)	! tt 0x68
	PATCH_SLOT(0x0600, tt30_hdlr)		! tt 0x30 data_access_exception
	PATCH_SLOT(0x0200, tt10_hdlr)		! tt 0x10 illegal instruction

	! ps0 TSB descriptor: base 0xf0000000, size 0, pgsz=8K
	mov	3, %l7
	setx	0x00000000f0000000, %l1, %l2
	stxa	%l2, [%g0] 0x31
	mov	0, %l2
	stxa	%l2, [%g0] 0x33
	membar	#Sync

	! ================================================================
	! Phase 1: 512 KiB TTE from the TSB
	! ================================================================
	mov	0x31, %l7
	! 1a: load faults -> handler walks TSB, sees illegal 512K, records
	!     the TTE and done-skips the load; dest stays sentinel.
	set	0x00f0002000, %l0
	mov	0, %l6
	setx	0x5e5e5e5e5e5e5e5e, %l1, %l3	! sentinel
	set	0x04400000, %l1
	ldx	[%l1], %l3		! faulting load (expected: skipped)
	setx	0x5e5e5e5e5e5e5e5e, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	! handler must have seen exactly one illegal TTE and no fill
	ldx	[%l0 + 0x18], %l4
	stx	%l4, [%l0 + 0x100]	! illegal_seen after 512K walk
	ldx	[%l0 + 0x38], %l4
	stx	%l4, [%l0 + 0x108]	! TTE data recorded from TSB
	ldx	[%l0 + 0x40], %l4
	stx	%l4, [%l0 + 0x110]	! TTE pgsz code (expect 2)
	ldx	[%l0 + 0x08], %l4
	stx	%l4, [%l0 + 0x118]	! fills (expect 0)
	! 1b: main itself attempts the architectural fill with that TTE at
	!     TL0; tt 0x30 handler counts and done-skips the stxa.
	ldx	[%l0 + 0x20], %l5	! tt30 before
	stx	%l5, [%l0 + 0x120]
	set	0x1fff, %l3
	set	0x04400000, %l1
	andn	%l1, %l3, %l1		! tag_access = VA[47:13]|ctx0
	mov	0x30, %l3
	stxa	%l1, [%l3] 0x58
	setx	0xc0000000f0008002, %l4, %l6	! 512K TTE data
	stxa	%l6, [%g0] 0x5c		! D-TLB data-in write -> tt 0x30
	ldx	[%l0 + 0x20], %l4
	sub	%l4, %l5, %l4
	stx	%l4, [%l0 + 0x128]	! tt30 delta (expect 1)
	! 1c: access again -> must still miss (no silent mapping).
	ldx	[%l0 + 0x00], %l5	! dmmu traps before
	set	0x04400000, %l1
	setx	0x5e5e5e5e5e5e5e5e, %l2, %l3
	ldx	[%l1], %l3
	setx	0x5e5e5e5e5e5e5e5e, %l2, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	ldx	[%l0 + 0x00], %l4
	sub	%l4, %l5, %l4
	stx	%l4, [%l0 + 0x130]	! dmmu trap delta on repeat (expect 1)

	! ================================================================
	! Phase 2: 32 MiB TTE from the TSB
	! ================================================================
	mov	0x32, %l7
	set	0x00f0002000, %l0
	set	0x04402000, %l1
	setx	0x5e5e5e5e5e5e5e5e, %l2, %l3
	ldx	[%l1], %l3
	setx	0x5e5e5e5e5e5e5e5e, %l2, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	ldx	[%l0 + 0x18], %l4
	stx	%l4, [%l0 + 0x138]	! illegal_seen cumulative (expect 2)
	ldx	[%l0 + 0x38], %l4
	stx	%l4, [%l0 + 0x140]	! TTE data recorded from TSB
	ldx	[%l0 + 0x40], %l4
	stx	%l4, [%l0 + 0x148]	! TTE pgsz code (expect 4)
	ldx	[%l0 + 0x20], %l5
	set	0x1fff, %l3
	set	0x04402000, %l1
	andn	%l1, %l3, %l1
	mov	0x30, %l3
	stxa	%l1, [%l3] 0x58
	setx	0x80010000f000a002, %l4, %l6	! 32M TTE data
	stxa	%l6, [%g0] 0x5c		! D-TLB data-in write -> tt 0x30
	ldx	[%l0 + 0x20], %l4
	sub	%l4, %l5, %l4
	stx	%l4, [%l0 + 0x150]	! tt30 delta (expect 1)
	! repeat access must still miss
	ldx	[%l0 + 0x00], %l5
	set	0x04402000, %l1
	setx	0x5e5e5e5e5e5e5e5e, %l2, %l3
	ldx	[%l1], %l3
	setx	0x5e5e5e5e5e5e5e5e, %l2, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	ldx	[%l0 + 0x00], %l4
	sub	%l4, %l5, %l4
	stx	%l4, [%l0 + 0x158]	! dmmu trap delta on repeat (expect 1)

	! ================================================================
	! Phase 3: legal 8K TTE positive control
	! ================================================================
	mov	0x33, %l7
	set	0x00f0002000, %l0
	ldx	[%l0 + 0x20], %l5	! tt30 before
	stx	%l5, [%l0 + 0x160]
	ldx	[%l0 + 0x28], %l5	! tt10 before
	stx	%l5, [%l0 + 0x168]
	ldx	[%l0 + 0x08], %l5	! fills before
	stx	%l5, [%l0 + 0x170]
	set	0x04404000, %l1
	ldx	[%l1], %l3
	setx	0xcafe000000000001, %l2, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	ldx	[%l0 + 0x08], %l4
	sub	%l4, %l5, %l4
	stx	%l4, [%l0 + 0x178]	! fills delta (expect 1)
	ldx	[%l0 + 0x20], %l4
	stx	%l4, [%l0 + 0x180]	! total tt30 (expect 2)
	ldx	[%l0 + 0x28], %l4
	stx	%l4, [%l0 + 0x188]	! total tt10 (expect 0)
	ldx	[%l0 + 0x48], %l4
	stx	%l4, [%l0 + 0x190]	! ps0 probes
	ldx	[%l0 + 0x00], %l4
	stx	%l4, [%l0 + 0x198]	! total dmmu traps
	membar	#Sync
	ta	0
	 nop

fail:
	set	0x00f0002100, %l0
	stx	%l7, [%l0]
	ldx	[%l0 - 0xd0], %l1	! last fault VA at scratch+0x30
	stx	%l1, [%l0 + 8]
	membar	#Sync
	ta	1
	 nop

idle_exit:
	ta	0
	 nop

! =====================================================================
! tt 0x68 software walk handler (ps0 only; all test entries are ps0).
! On a TTE with an illegal size encoding it records the TTE and skips the
! load via done (no fill, no silent 8K retry).
! =====================================================================
	.align 32
	.global dmmu_miss_hdlr
dmmu_miss_hdlr:
	set	0x00f0002000, %g7
	ldx	[%g7 + 0x00], %g1
	add	%g1, 1, %g1
	stx	%g1, [%g7 + 0x00]
	mov	0x30, %g1		! DMMU tag-access (auto-written on miss)
	ldxa	[%g1] 0x58, %g2
	stx	%g2, [%g7 + 0x30]
	mov	0, %g1
	ldxa	[%g1] 0x33, %g3
	and	%g3, 7, %g5
	ldxa	[%g1] 0x31, %g4
	ldx	[%g7 + 0x48], %g6
	add	%g6, 1, %g6
	stx	%g6, [%g7 + 0x48]
	cmp	%g5, 0
	be	%xcc, w_probe
	 nop
	cmp	%g5, 1
	be	%xcc, w_probe
	 nop
	cmp	%g5, 3
	be	%xcc, w_probe
	 nop
	cmp	%g5, 5
	be	%xcc, w_probe
	 nop
	ba	w_fail
	 nop
w_probe:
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
	ldx	[%g4], %g1		! TTE tag
	ldx	[%g4 + 8], %g5		! TTE data
	srlx	%g5, 63, %g3
	and	%g3, 1, %g3
	cmp	%g3, 0
	be	%xcc, w_fail
	 nop
	set	0x1fff, %g3
	and	%g1, %g3, %g3
	cmp	%g3, 0
	bne	%xcc, w_fail
	 nop
	srlx	%g1, 48, %g3
	cmp	%g3, 0
	bne	%xcc, w_fail
	 nop
	! tag compare using descriptor pgsz shift (13 + 3*pgsz)
	mov	0, %g6
	ldxa	[%g6] 0x33, %g3
	and	%g3, 7, %g3
	add	%g3, %g3, %g4
	add	%g4, %g3, %g4
	add	%g4, 13, %g4
	srl	%g1, %g4, %g6		! tag page bits
	srl	%g2, %g4, %g4		! VA page bits
	cmp	%g6, %g4
	bne	%xcc, w_fail
	 nop
	! decode TTE page-size encoding {data[48], data[62:61]}
	srlx	%g5, 61, %g3
	and	%g3, 3, %g3
	srlx	%g5, 48, %g6
	and	%g6, 1, %g6
	sll	%g6, 2, %g6
	or	%g3, %g6, %g3		! tte_pgsz
	cmp	%g3, 0
	be	%xcc, w_fill
	 nop
	cmp	%g3, 1
	be	%xcc, w_fill
	 nop
	cmp	%g3, 3
	be	%xcc, w_fill
	 nop
	cmp	%g3, 5
	be	%xcc, w_fill
	 nop
	! illegal size: record TTE/pgsz and done-skip the faulting load
w_illegal:
	ldx	[%g7 + 0x18], %g1
	add	%g1, 1, %g1
	stx	%g1, [%g7 + 0x18]
	stx	%g5, [%g7 + 0x38]	! last illegal TTE data
	stx	%g3, [%g7 + 0x40]	! last illegal pgsz code
	membar	#Sync
	done
	 nop

w_fill:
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

	! unexpected no-TTE fallback: poison-page sentinel (8K)
w_fail:
	ldx	[%g7 + 0x10], %g1
	add	%g1, 1, %g1
	stx	%g1, [%g7 + 0x10]
	set	0x1fff, %g3
	andn	%g2, %g3, %g1
	mov	0x30, %g3
	stxa	%g1, [%g3] 0x58
	setx	0x80000000f000c002, %g1, %g5
	stxa	%g5, [%g0] 0x5c
	retry
	 nop

! =====================================================================
! tt 0x30 data_access_exception: count and done-skip the faulting stxa.
! =====================================================================
	.align 32
	.global tt30_hdlr
tt30_hdlr:
	set	0x00f0002000, %g2
	ldx	[%g2 + 0x20], %g3
	add	%g3, 1, %g3
	stx	%g3, [%g2 + 0x20]
	membar	#Sync
	done
	 nop

! =====================================================================
! tt 0x10 illegal instruction: count and done-skip.
! =====================================================================
	.align 32
	.global tt10_hdlr
tt10_hdlr:
	set	0x00f0002000, %g2
	ldx	[%g2 + 0x28], %g3
	add	%g3, 1, %g3
	stx	%g3, [%g2 + 0x28]
	membar	#Sync
	done
	 nop
