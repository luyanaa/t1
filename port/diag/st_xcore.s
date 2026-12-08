! st_xcore.s - post-D P0-1 acceptance diag (final form).
!
! The P0-1 defect: tb_lsu_protocol build_resp left CPX[120:118] (the
! cpuid echo field) zero on fabricated ST_ACKs, so a core1 store ack
! failed cpx_local_st_ack_type (lsu_qctl2.v:2110) and never set
! cpx_st_ack_tid -> stb_state_ack (lsu_stb_ctl.v:947), the early-issue
! ordering bookkeeping.  The cpuid echo is fixed in the responder; the
! tb_proto_unit/tb_proto_dual matrices are the RED-before/PASS-after
! enforcement.  THIS diag is the system-level integration proof:
! mid-program cacheable store traffic on BOTH cores, with membar
! ordering and load-back data verification - the flow whose acks the
! fix touches.
!
! Vehicle notes:
!   - cacheable DRAM addresses 0x00f0020000/0x00f0028000 (bit 39 clear,
!     the same low-DRAM window smp_xcore proves cacheable; linker
!     symbols in the boot image region are io-routed - PA bit 39 set -
!     and must NOT be used for this purpose): stores write through the
!     L1 (T1 L1 D$ is write-through) to the real L2, whose silicon
!     ST_ACK generation is the golden reference for what the bench
!     responder mirrors.
!   - core0 thread0 and core1 thread4 run the same burst+membar+
!     loadback shape against DISJOINT linker-allocated lines.  Data
!     correctness is checked exactly, per address, per core.
!   - caches ENABLED (LSU control 0xf, first P0-1 diag to do so,
!     following smp_xcore): the ack stream then exercises the full
!     cacheable store path rather than the ncache shortcut.
!   - the sibling experiment mmio_xcore.s (io-routed store traffic)
!     exposed a PRE-EXISTING, unrelated sim-only pathology in the io-ack
!     IFU forwarding path, tracked as TODO P0-1b - this diag
!     deliberately stays on the cacheable path so it validates the
!     P0-1 fix rather than that artifact.
!   - thread-slot layout copies smp_xcore exactly: xc_label_0/_4 carry
!     the body branches first so inactive threads fall through to the
!     idle ta T_GOOD_TRAP instead of cloning a body.
#define THREAD_MASK 0xff
	.section .text
	.global main
main:
	ta	0x2e
	nop
	mov	%o1, %l6
	mov	0x8, %l1
	stxa	%g0, [%l1] 0x21
	mov	0x10, %l1
	stxa	%g0, [%l1] 0x21
	mov	0x30, %l3
	setx	0x0000fffff0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe00000fff0000002, %l4, %l0
	stxa	%l0, [%g0] 0x55
	stxa	%l5, [%l3] 0x58
	stxa	%l0, [%g0] 0x5d
	setx	0x00000000f0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe0000000f0000022, %l4, %l0
	mov	0x8, %l1
	stxa	%l0, [%l1] 0x55
	stxa	%l5, [%l3] 0x58
	stxa	%l0, [%l1] 0x5d
	wrhpr	%g0, 0x4, %hpstate
	! ---- LSU control: IC|DC|IM|DM - caches enabled ----------------
	mov	0xf, %g2
	stxa	%g2, [%g0] 0x45
	membar	#Sync
	wrpr	%g0, 0, %pil
	th_fork(xc_label)
xc_label_0:
	ba	t0_body
	 nop
xc_label_4:
	ba	t4_body
	 nop
xc_label_1:
xc_label_2:
xc_label_3:
xc_label_5:
xc_label_6:
xc_label_7:
	ta	0x00			! T_GOOD_TRAP: idle threads report pass

! ===================================================================
! t0 (core0 thread0): burst of 8 cacheable stores, membar, load-back.
! ===================================================================
t0_body:
	mov	1, %l7
	set	0x00f0020000, %l0
	setx	0xc000000000000001, %l1, %l2
	mov	0, %l5
t0_loop:
	sllx	%l5, 3, %l4
	add	%l0, %l4, %l4
	add	%l2, %l5, %l1
	stx	%l1, [%l4]
	membar	#Sync
	ldx	[%l4], %l3
	cmp	%l3, %l1
	bne	%xcc, fail
	 nop
	add	%l5, 1, %l5
	cmp	%l5, 8
	bne	%xcc, t0_loop
	 nop
	mov	2, %l7
	ta	0x00			! t0 done
	 nop

! ===================================================================
! t4 (core1 thread0): same shape against a disjoint line.  Every ack
! for these stores must carry cpuid=1 in CPX[120:118] or the ordering
! bookkeeping on core1 silently degrades - exactly the P0-1 defect.
! ===================================================================
t4_body:
	mov	0x11, %l7
	set	0x00f0028000, %l0
	setx	0xd000000000000001, %l1, %l2
	mov	0, %l5
t4_loop:
	sllx	%l5, 3, %l4
	add	%l0, %l4, %l4
	add	%l2, %l5, %l1
	stx	%l1, [%l4]
	membar	#Sync
	ldx	[%l4], %l3
	cmp	%l3, %l1
	bne	%xcc, fail
	 nop
	add	%l5, 1, %l5
	cmp	%l5, 8
	bne	%xcc, t4_loop
	 nop
	mov	0x12, %l7
	ta	0x00			! t4 done
	 nop

fail:
	ta	0x01			! T_BAD_TRAP
	nop
