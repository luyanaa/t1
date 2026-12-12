! =====================================================================
! mmu_wprot (TODO 5.1, round 1): read-only page write protection.
!
! RTL basis (recon): a store to a page whose TTE has W=0 raises the
! precise DMMU trap data_access_protection tt 0x6c
! (lsu_excpctl.v:508-515 nonwr_pg_st_access -> tt 0x6c mux at :1033-1039).
! No port diag has ever tested a protection fault: every mapping so far
! has been W=1 and privileged.
!
! What this diag proves, exactly:
!   1.  a store to the W=0 page delivers tt 0x6c exactly once;
!   2.  the trap is PRECISE and the handler can resume the program:
!       the handler counts and executes `done`, which for a precise
!       trap restarts at TNPC = faulting PC + 4 - the faulting store
!       is skipped, control continues with the next instruction
!       (same skip idiom the silicon-truth err_dram_ld_dacc_in.s
!       0x32 handler uses).  Reaching the post-store step code is
!       itself the proof of correct resumption;
!   3.  the faulting store is architecturally SUPPRESSED: a load of
!       the same VA afterwards returns the pre-store golden value,
!       not the stored one (and loads are unaffected by W=0);
!   4.  the trap is attribute-caused, not noise: after rewriting the
!       same TTE entry with W=1, the identical store completes with
!       no further trap, and the data lands in memory.
!
! TTE bit map (sun4u, tlu_mmu_dp.v:618-634): V=63 size=62:61 PA=39:13
! L=6 CP=5 CV=4 E=3 P=2 W=1 G=0.  The proven mmu_xlate remap used
! 0x80000000f0200002 (V sz=8K PA=0x00f0200000 W=1); the W=0 variant
! here clears bit1.
!
! THREAD_MASK 0x1, single thread, same prologue shape as mmu_xlate.
!
! step codes (%l7):
!   1  golden identity store done
!   2  RO remap TTE inserted
!   3  tt 0x6c slot patched
!   4  survived the faulting store (done-skip resumption works)
!   5  load from RO page returns the golden value (store suppressed)
!   6  trap count exactly 1
!   7  W=1 rewrite inserted
!   8  store completed without a second trap (count still 1)
!   9  data verified through the identity VA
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
	ta	0x2e			! T_RD_THID: %o1 = global thread id
	nop
	cmp	%o1, 0
	bne	%xcc, idle_exit
	 nop
	mov	1, %l7
	! golden data into the target physical page through the untranslated
	! identity (translation is still off)
	set	0x00f0240000, %l0
	setx	0x6070a1d0000aaaaa, %l1, %l2
	stx	%l2, [%l0]
	membar	#Sync
	mov	0x8, %l1
	stxa	%g0, [%l1] 0x21		! primary context = 0
	mov	0x10, %l1
	stxa	%g0, [%l1] 0x21		! secondary context = 0
	mov	0x30, %l3
	setx	0x0000fffff0000000, %l4, %l5	! RED-window tag
	stxa	%l5, [%l3] 0x50		! IMMU tag access
	setx	0xe00000fff0000002, %l4, %l6	! V sz=4M PA=0xfff0000000 W
	stxa	%l6, [%g0] 0x55		! ITLB entry 0
	stxa	%l5, [%l3] 0x58		! DMMU tag access
	stxa	%l6, [%g0] 0x5d		! DTLB entry 0
	setx	0x00000000f0000000, %l4, %l5	! DRAM-window tag
	stxa	%l5, [%l3] 0x50
	setx	0xe0000000f0000002, %l4, %l6	! V sz=4M PA=0x00f0000000 W
	mov	0x8, %l1
	stxa	%l6, [%l1] 0x55		! ITLB entry 1
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d		! DTLB entry 1
	wrhpr	%g0, 0x4, %hpstate	! PRIV=1 ENB=0 (sun4u IM/DM control)
	mov	0xc, %g2
	stxa	%g2, [%g0] 0x45		! LSU CR: IM|DM
	membar	#Sync
	mov	2, %l7
	! RO remap: VA 0x4400000 (8K) -> PA 0x00f0240000, W=0.
	! DTLB only: nothing executes from this page.
	setx	0x0000000004400000, %l4, %l5	! 8K tag, ctx 0
	stxa	%l5, [%l3] 0x58		! DMMU tag access
	setx	0x80000000f0240000, %l4, %l6	! V sz=8K PA=0x00f0240000, W=0
	mov	0x18, %l1
	stxa	%l6, [%l1] 0x5d		! DTLB data access, entry 3
	membar	#Sync
	mov	3, %l7
	PATCH_SLOT(0x0d80, wprot_hdlr)	! tt 0x6c x 0x20 = 0xd80
	! ---- the faulting store ------------------------------------
	setx	0xdead000000000001, %l1, %l2
	set	0x4400000, %l0
	stx	%l2, [%l0]		! must trap tt 0x6c, store suppressed
	membar	#Sync
	mov	4, %l7			! resumption proof: reached only via
					! the handler's done (TNPC = PC+4)
	mov	5, %l7
	ldx	[%l0], %l3		! load must succeed (W only gates stores)
	setx	0x6070a1d0000aaaaa, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail		! the golden must be intact
	 nop
	mov	6, %l7
	set	0x00f0020008, %l0	! trap counter
	ldx	[%l0], %l3
	cmp	%l3, 1
	bne	%xcc, fail		! exactly one protection trap
	 nop
	mov	7, %l7
	! upgrade the same entry to W=1 (data-access write auto-demaps the
	! overlapping entry first)
	mov	0x30, %l3
	setx	0x0000000004400000, %l4, %l5
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f0240002, %l4, %l6	! same page, W=1
	mov	0x18, %l1
	stxa	%l6, [%l1] 0x5d
	membar	#Sync
	set	0x4400000, %l0
	setx	0xdead000000000001, %l1, %l2
	stx	%l2, [%l0]		! must complete silently now
	membar	#Sync
	mov	8, %l7
	set	0x00f0020008, %l0
	ldx	[%l0], %l3
	cmp	%l3, 1			! still exactly one trap total
	bne	%xcc, fail
	 nop
	mov	9, %l7
	set	0x00f0240000, %l1	! identity VA of the same PA
	ldx	[%l1], %l3
	cmp	%l3, %l2
	bne	%xcc, fail		! the W=1 store landed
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
! wprot_hdlr: precise protection fault.  Count and skip the faulting
! access: for a precise trap TPC is the faulting PC and TNPC = TPC+4,
! so `done` resumes at the instruction AFTER the faulting store.
! (Same skip semantics the legacy err_dram_ld_dacc_in.s 0x32 handler
! relies on.)  Handler scratch must live in the DRAM window: the trap
! handler runs with translation on.
	.global wprot_hdlr
wprot_hdlr:
	set	0x00f0020008, %g2
	ldx	[%g2], %g3
	add	%g3, 1, %g3
	stx	%g3, [%g2]
	membar	#Sync
	done
	nop
