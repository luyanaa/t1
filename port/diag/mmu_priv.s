! =====================================================================
! mmu_priv (TODO 5.1, round 2): user/supervisor privilege enforcement.
!
! RTL basis (recon, cited):
!   - a user-mode (pstate.PRIV=0, HPSTATE.PRIV=0) ld/st to a page with
!     TTE P=1 (privileged page) raises the precise data_access_exception
!     tt 0x30: priv_pg_usr_mode_m qualifies on
!     ~(pstate_priv | hpv_priv) & tte P (lsu_excpctl.v:497) and funnels
!     into daccess_excptn -> ttype 9'h030 (lsu_excpctl.v:1037).
!   - user-mode use of privileged ASIs (0x4?/5?/6?/7? hypervisor range,
!     or supervisor ASIs) raises privileged_action tt 0x37
!     (spv_use_hpv_m lsu_excpctl.v:783-786, priv_action_sel mux).
!   - all ASI 0x5x TLB work must be done BEFORE dropping privilege:
!     once HPRIV=0 those ASIs trap (same mechanism).
!
! Sequencing constraints honored here:
!   - every TLB insertion (incl. the test mappings) happens hyperpriv;
!   - the drop to user mode is a one-way door for the test body: the
!     trap HANDLER still runs at hyperprivilege (trap entry sets TL+1,
!     handler state is privileged - no extra work needed);
!   - user-mode entry uses the boot shim service ta 0x103
!     (T_CHANGE_NONPRIV: clears priv in %tstate, done) followed by
!     ta 0x22?? no - HPRIV drop needs explicit hpstate write first.
!
! What this diag proves, exactly:
!   1.  privileged mode: access to a P=1 page works (control);
!   2.  user mode: a load from the same P=1 page delivers tt 0x30,
!       precisely, with done-skip resumption;
!   3.  user mode: a load from a P=0 page still works (the trap is
!       the P bit, not user-mode itself);
!   4.  user mode: an ldxa to a privileged ASI (DTLB data access
!       0x5d) delivers tt 0x37 privileged_action;
!   5.  exactly one 0x30 and one 0x37 counted across the whole body.
!
! step codes (%l7):
!   1  prologue done, test mappings inserted (hyperpriv)
!   2  tt 0x30 and tt 0x37 slots patched
!   3  privileged-mode control access to P=1 page passed
!   4  dropped to user mode (pstate.PRIV=0, hpstate.PRIV=0)
!   5  survived faulting load (done-skip resumption)
!   6  user access to P=0 page correct
!   7  survived the 0x5x-ASI access (tt 0x37 counted)
!   8  counts exact: one 0x30, one 0x37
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
	! golden data into two physical pages, translation still off
	set	0x00f0280000, %l0
	setx	0x5151515151515151, %l1, %l2
	stx	%l2, [%l0]		! privileged page content
	set	0x00f02a0000, %l0
	setx	0x6a6a6a6a6a6a6a6a, %l1, %l2
	stx	%l2, [%l0]		! user page content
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
	wrhpr	%g0, 0x4, %hpstate	! HPRIV=1 ENB=0
	mov	0xc, %g2
	stxa	%g2, [%g0] 0x45		! LSU CR: IM|DM
	membar	#Sync
	mov	1, %l7
	! test mappings (still hyperpriv: ASI 0x5x unrestricted)
	mov	0x30, %l3
	setx	0x0000000004400000, %l4, %l5	! 8K tag, ctx 0
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f0280006, %l4, %l6	! V sz=8K PA=0x00f0280000 P=1 W=1
	mov	0x18, %l1
	stxa	%l6, [%l1] 0x5d		! DTLB entry 3: priv page
	setx	0x0000000004480000, %l4, %l5	! 8K tag, ctx 0
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f02a0002, %l4, %l6	! V sz=8K PA=0x00f02a0000 P=0 W=1
	mov	0x20, %l1
	stxa	%l6, [%l1] 0x5d		! DTLB entry 4: user page
	membar	#Sync
	mov	2, %l7
	PATCH_SLOT(0x0600, priv30_hdlr)	! tt 0x30 x 0x20 = 0x600
	PATCH_SLOT(0x06e0, priv37_hdlr)	! tt 0x37 x 0x20 = 0x6e0
	mov	3, %l7
	! control: privileged access to the P=1 page must work
	set	0x4400000, %l0
	ldx	[%l0], %l3
	setx	0x5151515151515151, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	mov	4, %l7
	! drop privilege, two independent bits:
	!   - hpstate.HPRIV: wrhpr is XOR-write for hpstate; hpstate is
	!     currently exactly 0x4, so writing 0x4 toggles HPRIV off.
	!     (The shim's ta 0x22 does NOT do this - it only clears the
	!     tstate priv bit and deliberately leaves htstate alone.)
	!   - pstate.PRIV: the shim service ta 0x3 (tt 0x103) clears it
	!     in the saved tstate and done-resumes in user mode.
	! After these two, the test body is fully nonprivileged.
	wrhpr	%g0, 0x4, %hpstate	! HPRIV 1 -> 0
	ta	0x3			! T_CHANGE_NONPRIV: pstate.PRIV 1 -> 0
	nop
	mov	5, %l7
	! user mode now: load from the P=1 page must trap tt 0x30
	set	0x4400000, %l0
	ldx	[%l0], %l3		! must trap
	nop
	mov	6, %l7			! resumption proof
	! user access to the P=0 page must still work
	set	0x4480000, %l0
	ldx	[%l0], %l3
	setx	0x6a6a6a6a6a6a6a6a, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	mov	7, %l7
	! user-mode ldxa to a privileged ASI must trap tt 0x37
	mov	0x18, %l1
	ldxa	[%l1] 0x5d, %l3		! DTLB data access: must trap
	nop
	mov	8, %l7			! resumption proof
	! verify counts in the handler cells (normal-space DRAM:
	! user-mode CAN read these - P=0 page of DRAM window... note:
	! the DRAM identity mapping is W=1 P=0, so user loads work)
	set	0x00f0020008, %l0
	ldx	[%l0], %l3
	cmp	%l3, 1			! exactly one tt 0x30
	bne	%xcc, fail
	 nop
	set	0x00f0020010, %l0
	ldx	[%l0], %l3
	cmp	%l3, 1			! exactly one tt 0x37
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
! Handlers run privileged (trap entry): count and done-skip the
! faulting access.  The user-mode test body resumes at fault+4.
	.global priv30_hdlr
priv30_hdlr:
	set	0x00f0020008, %g2
	ldx	[%g2], %g3
	add	%g3, 1, %g3
	stx	%g3, [%g2]
	membar	#Sync
	done
	nop
	.global priv37_hdlr
priv37_hdlr:
	set	0x00f0020010, %g2
	ldx	[%g2], %g3
	add	%g3, 1, %g3
	stx	%g3, [%g2]
	membar	#Sync
	done
	nop
