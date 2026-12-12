! =====================================================================
! mmu_nfo (TODO 5.1, round 1): no-fault-only page semantics.
!
! RTL basis (recon, cited):
!   - any ld/st to a page whose TTE has NFO=1 with an ASI other than a
!     no-fault ASI raises the precise data_access_exception tt 0x30
!     (lsu_excpctl.v:521-537 nfo_pg_nonnfo_asi, gated by
!     tlb_rd_tte_data_nfobit; ttype mux 9'h030 at lsu_excpctl.v:1033).
!     This covers BOTH the implicit primary-space access (~lsu_alt_space)
!     and explicit non-NF ldxa/stxa.
!   - no-fault ASIs are 0x82/0x8A (primary) and 0x83/0x8B (secondary)
!     (lsu_asi_decode.v:293-297).  An NF-ASI access to the NFO page is
!     exempt and translates normally.
!   - TTE bit 60 = NFO (sun4u format, written via tlu_mmu_dp.v:626).
!
! What this diag proves, exactly:
!   1.  a normal load from the NFO page delivers tt 0x30 exactly once;
!   2.  resumption works: the handler counts and `done`-skips the
!       faulting access (precise trap -> TNPC = faulting PC + 4);
!   3.  a normal STORE to the NFO page delivers a second tt 0x30 and
!       has zero memory effect (golden data intact afterwards);
!   4.  ldxa with ASI 0x82 (primary-no-fault) to the SAME page
!       succeeds with no further trap and returns the correct golden
!       data - proving both the NF-ASI escape and that the mapping
!       itself is a working translation, not a broken page.
!
! step codes (%l7):
!   1  prologue mappings done (same shape as mmu_xlate/mmu_wprot)
!   2  NFO remap TTE inserted (VA 0x440000 -> PA 0x00f0260000, NFO|W)
!   3  tt 0x30 slot patched
!   4  survived faulting load (done-skip resumption)
!   5  survived faulting store, trap count exactly 2
!   6  store had no memory effect (golden intact via NF load)
!   7  NF load returned correct data, count still 2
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
	! golden data into the target physical page, translation still off
	set	0x00f0260000, %l0
	setx	0x0f0e1a2b3c4d5e6f, %l1, %l2
	stx	%l2, [%l0]
	membar	#Sync
	mov	0x8, %l1
	stxa	%g0, [%l1] 0x21		! primary context = 0
	mov	0x10, %l1
	stxa	%g0, [%l1] 0x21		! secondary context = 0
	mov	0x30, %l3
	setx	0x0000fffff0000000, %l4, %l5	! RED-window tag
	stxa	%l5, [%l3] 0x50
	setx	0xe00000fff0000002, %l4, %l6	! V sz=4M PA=0xfff0000000 W
	stxa	%l6, [%g0] 0x55		! ITLB entry 0
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%g0] 0x5d		! DTLB entry 0
	setx	0x00000000f0000000, %l4, %l5	! DRAM-window tag
	stxa	%l5, [%l3] 0x50
	setx	0xe0000000f0000002, %l4, %l6	! V sz=4M PA=0x00f0000000 W
	mov	0x8, %l1
	stxa	%l6, [%l1] 0x55		! ITLB entry 1
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d		! DTLB entry 1
	wrhpr	%g0, 0x4, %hpstate	! PRIV=1 ENB=0
	mov	0xc, %g2
	stxa	%g2, [%g0] 0x45		! LSU CR: IM|DM
	membar	#Sync
	mov	1, %l7
	mov	2, %l7
	! NFO remap: VA 0x440000 (8K) -> PA 0x00f0260000, NFO=1 W=1.
	! TTE: V(63) | NFO(60) | PA | W(1) = 0x90000000f0260002
	mov	0x30, %l3
	setx	0x0000000004400000, %l4, %l5	! 8K tag, ctx 0
	stxa	%l5, [%l3] 0x58		! DMMU tag access
	setx	0x90000000f0260002, %l4, %l6
	mov	0x18, %l1
	stxa	%l6, [%l1] 0x5d		! DTLB data access, entry 3
	membar	#Sync
	mov	3, %l7
	PATCH_SLOT(0x0600, nfo_hdlr)	! tt 0x30 x 0x20 = 0x600
	! ---- fault 1: normal load --------------------------------
	set	0x4400000, %l0
	ldx	[%l0], %l3		! must trap tt 0x30
	nop
	mov	4, %l7			! resumption proof
	! ---- fault 2: normal store -------------------------------
	setx	0xdeadbeef00000002, %l1, %l2
	stx	%l2, [%l0]		! must trap tt 0x30, no memory effect
	nop
	mov	5, %l7
	set	0x00f0020008, %l0	! trap counter
	ldx	[%l0], %l3
	cmp	%l3, 2
	bne	%xcc, fail		! exactly two tt 0x30 traps
	 nop
	mov	6, %l7
	! ---- the NF-ASI escape -----------------------------------
	set	0x4400000, %l0
	ldxa	[%l0] 0x82, %l3		! primary-no-fault: no trap
	setx	0x0f0e1a2b3c4d5e6f, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail		! golden intact AND correctly read:
	 nop				! the store was suppressed and the
				! NF load translates correctly
	mov	7, %l7
	set	0x00f0020008, %l0
	ldx	[%l0], %l3
	cmp	%l3, 2			! NF load caused no further trap
	bne	%xcc, fail
	 nop
	ta	0			! pass
	nop
idle_exit:
	ta	0
	nop
fail:
	set	0x00f0020020, %l0
	stx	%l7, [%l0]		! autopsy step code
	membar	#Sync
	ta	1
	nop

! ----------------------------------------------------------------
! nfo_hdlr: precise data_access_exception.  Count and done-skip the
! faulting access (TNPC = faulting PC + 4 for a precise trap).
	.global nfo_hdlr
nfo_hdlr:
	set	0x00f0020008, %g2
	ldx	[%g2], %g3
	add	%g3, 1, %g3
	stx	%g3, [%g2]
	membar	#Sync
	done
	nop
