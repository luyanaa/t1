! mmio_xcore.s - post-D P0-1b reproducer: per-core IOB/MMIO store+load
! coverage.  STATUS: RED in both proto and legacy modes by a
! pre-existing sim-only artifact in the io-ack IFU forwarding path
! (TODO P0-1b) - NOT by the P0-1 cpuid defect this diag was written
! for; the P0-1 acceptance diag is st_xcore.s.  Kept green-field:
! the ~3 first io stores+acks complete cleanly before the wedge, and
! the TBPROTO census non-vacuity evidence stands.
! The first diag that data-verifies IOB traffic issued by BOTH cores
! (before it, no dual-core diag ever sent a load or store to the
! bench responder from core1 - the TBPROTO ld_rq/st_rq census is the
! non-vacuity proof).
!
! The bug class under test (post-D review P0-1): a CPX ST_ACK must
! echo the requesting cpu's id in CPX[120:118].  RTL evidence on the
! impact, refined after the first draft of this diag:
!   - DFQ admission is UNGATED (dfq_wr_en uses bare cpx_st_ack_type,
!     lsu_qctl2.v:1426) and STB read-pointer retirement
!     (st_ack_dq_stb -> stb_rptr_dfq, lsu_stb_ctl.v:446-455) is
!     cpuid-independent, so a cpuid-mismatched ack still retires the
!     store: the thread does NOT wedge.  (Verified empirically: an
!     early version of this diag ran green on the unfixed responder.)
!   - What the cpuid gate (cpx_local_st_ack_type, lsu_qctl2.v:2110)
!     actually feeds is cpx_st_ack_tid -> stb_state_ack
!     (lsu_stb_ctl.v:947), the packet-id ordering bookkeeping that
!     lets the PCX picker issue a dependent next store early.
!   So the defect is architectural-correctness-narrow, not a wedge:
!   the enforcement point is the tb_proto_unit/tb_proto_dual cpuid
!   matrix (RED before the fix, PASS after).  This system diag is the
!   coverage guarantee that core1 IOB/MMIO traffic exists at all -
!   before it, no diag ever data-verified a core1 IOB store+load.
!
! Addressing pitfall this diag exists in part to document: with
! translation enabled, RED-window data accesses must use the
! SIGN-EXTENDED 64-bit VA form 0xfffffffff000xxxx - the exact idiom
! the R12-R14 PATCH_SLOT macro uses for the trap-vector patch.  Both
! shorter forms silently fail in different ways: a zero-extended
! 64-bit VA (0x0000fffff000xxxx) misses the DTLB outright, and the
! 32-bit `set` form (0xfff000xxxx) - which IS the correct physical
! address in translation-off legacy diags (mem_img precedent) - is
! just the zero-extended VA once the TLB is active.  The non-vacuity
! enforcement is the TBPROTO ld_rq/st_rq census: io-routed traffic
! must appear there.
!
! Vehicle notes:
!   - RED-window (PA 0xffxfxxxx) accesses are non-L2 IOB traffic in
!     both transport modes (pa[39:37]=111): the load/store responses
!     are fabricated by the bench responder - exactly the component
!     under test.  Cacheable DRAM traffic is L2-served and does not
!     exercise this path.
!   - 8-byte accesses only: the MMIO shadow subword-store semantics
!     are a separate known bug (post-D P0-2) - this diag must not
!     depend on them.
!   - Both cores run the SAME body shape; core0 is the control group
!     and core1 the coverage target.  Non-vacuity is enforced by the
!     TBPROTO ld_rq/st_rq census, not assumed.
!
! Memory layout (RED window sign-extended VAs, 8B objects):
!   0xfffffffff0008000..  core0 burst area (16 x 8B)
!   0xfffffffff0009000..  core1 burst area (16 x 8B)
! (PA 0xff_f000_8000+, inside the bench boot_mem_red shadow.)
! P0-2: relocated from 0x2000/0x2100 - red offsets 0x2000-0x3fff ARE
! the software trap vector slots (tt 0x100+), and 0x2000 is exactly
! the ta 0x00 good-trap vector.  Pre-relocation the worker bursts
! overwrote the vector in the bench shadow; every thread that trapped
! after the first store landed executed store data as instructions
! (ld [%g0],%g0 -> dmmu_miss at 0x4d00 -> illtrap loop at 0x4200 ->
! TL5 -> RED tt5 -> SLOT_BAD -> FAIL).  0x8000-0xffff is the only
! red band free of vectors (0x0-0x7fff incl. the TL>0 space), boot
! body (0x4000-0x415f), .text/.data (0x10000+) and .iodata (0x18000).

#define THREAD_MASK 0xff
	.section .text
	.global main
main:
	! thread id first, translation off (ras_ceue precedent)
	ta	0x2e			! T_RD_THID: %o1 = global thread id
	nop
	mov	%o1, %l6

	! common prologue (R13/R14 shape)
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
! body macro-in-structure: both cores run the identical sequence
! against their own burst area.  Step codes in %l7 (+0x10 on core1)
! so a wedge is attributable in the MT trace.
!   step x0  8 back-to-back 8B MMIO stores, DISTINCT data
!   step x1  membar #Sync  <- the pre-fix wedge point on core1
!   step x2  load-back all 8 words, exact compare
!   step x3  second burst (16 stores - beyond the 8-entry STB if
!            retirement were completely broken; with correct acks
!            this is ordinary pipelining)
!   step x4  membar #Sync + full load-back
!   done     ta 0x00
! ===================================================================

! ---- core0 thread0 ------------------------------------------------
t0_body:
	mov	1, %l7
	setx	0xfffffffff0008000, %l1, %l0
	setx	0xc000000000000001, %l1, %l2
	stx	%l2, [%l0]
	add	%l2, 1, %l2
	stx	%l2, [%l0+8]
	add	%l2, 1, %l2
	stx	%l2, [%l0+16]
	add	%l2, 1, %l2
	stx	%l2, [%l0+24]
	add	%l2, 1, %l2
	stx	%l2, [%l0+32]
	add	%l2, 1, %l2
	stx	%l2, [%l0+40]
	add	%l2, 1, %l2
	stx	%l2, [%l0+48]
	add	%l2, 1, %l2
	stx	%l2, [%l0+56]
	mov	2, %l7
	membar	#Sync
	mov	3, %l7
	! load-back + exact compare of all 8 words
	setx	0xc000000000000001, %l1, %l2
	mov	0, %l5			! index
t0_lb1:
	sllx	%l5, 3, %l4
	add	%l0, %l4, %l4
	ldx	[%l4], %l3
	add	%l2, %l5, %l1		! expected = base + index
	cmp	%l3, %l1
	bne	%xcc, fail
	 nop
	add	%l5, 1, %l5
	cmp	%l5, 8
	bne	%xcc, t0_lb1
	 nop
	mov	4, %l7
	! second burst: 16 stores - STB must retire continuously
	mov	0, %l5
t0_burst2:
	sllx	%l5, 3, %l4
	add	%l0, %l4, %l4
	setx	0xd000000000000000, %l1, %l2
	add	%l2, %l5, %l2
	stx	%l2, [%l4]
	add	%l5, 1, %l5
	cmp	%l5, 16
	bne	%xcc, t0_burst2
	 nop
	mov	5, %l7
	membar	#Sync
	mov	6, %l7
	mov	0, %l5
t0_lb2:
	sllx	%l5, 3, %l4
	add	%l0, %l4, %l4
	ldx	[%l4], %l3
	setx	0xd000000000000000, %l1, %l2
	add	%l2, %l5, %l1
	cmp	%l3, %l1
	bne	%xcc, fail
	 nop
	add	%l5, 1, %l5
	cmp	%l5, 16
	bne	%xcc, t0_lb2
	 nop
	mov	7, %l7
	ta	0x00			! core0 done
	 nop

! ---- core1 thread0 (identical shape, own burst area) ---------------
! %l7 step codes are +0x10 so the wedge localizes to this core.
t4_body:
	mov	0x11, %l7
	setx	0xfffffffff0009000, %l1, %l0
	setx	0xc100000000000001, %l1, %l2
	stx	%l2, [%l0]
	add	%l2, 1, %l2
	stx	%l2, [%l0+8]
	add	%l2, 1, %l2
	stx	%l2, [%l0+16]
	add	%l2, 1, %l2
	stx	%l2, [%l0+24]
	add	%l2, 1, %l2
	stx	%l2, [%l0+32]
	add	%l2, 1, %l2
	stx	%l2, [%l0+40]
	add	%l2, 1, %l2
	stx	%l2, [%l0+48]
	add	%l2, 1, %l2
	stx	%l2, [%l0+56]
	mov	0x12, %l7
	membar	#Sync			! drains the STB - see header for
					! why this does NOT wedge pre-fix
	mov	0x13, %l7
	setx	0xc100000000000001, %l1, %l2
	mov	0, %l5
t4_lb1:
	sllx	%l5, 3, %l4
	add	%l0, %l4, %l4
	ldx	[%l4], %l3
	add	%l2, %l5, %l1
	cmp	%l3, %l1
	bne	%xcc, fail
	 nop
	add	%l5, 1, %l5
	cmp	%l5, 8
	bne	%xcc, t4_lb1
	 nop
	mov	0x14, %l7
	mov	0, %l5
t4_burst2:
	sllx	%l5, 3, %l4
	add	%l0, %l4, %l4
	setx	0xd100000000000000, %l1, %l2
	add	%l2, %l5, %l2
	stx	%l2, [%l4]
	add	%l5, 1, %l5
	cmp	%l5, 16
	bne	%xcc, t4_burst2
	 nop
	mov	0x15, %l7
	membar	#Sync
	mov	0x16, %l7
	mov	0, %l5
t4_lb2:
	sllx	%l5, 3, %l4
	add	%l0, %l4, %l4
	ldx	[%l4], %l3
	setx	0xd100000000000000, %l1, %l2
	add	%l2, %l5, %l1
	cmp	%l3, %l1
	bne	%xcc, fail
	 nop
	add	%l5, 1, %l5
	cmp	%l5, 16
	bne	%xcc, t4_lb2
	 nop
	mov	0x17, %l7
	ta	0x00			! core1 done
	 nop

fail:
	ta	0x01			! T_BAD_TRAP
	nop
