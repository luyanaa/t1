! =====================================================================
! soc_tsb_smp.s - R47/P1 real-core SMP TSB walker test (4 threads).
!
! Thread0 boots, initializes per-thread contexts 1..4 identity TLBs,
! programs goldens/preloaded TSB entries, then uses the IOB THREAD_CTL
! page to reset threads 1..3.  Each active thread (tid 0..3) uses primary
! context tid+1 and its own D nzctxt TSB descriptor.
!
! Sequential phase: tid0 miss/hit, then tid1, tid2, tid3 one at a time;
! thread0 checks per-thread owner/last-ps in status word1 after each.
! Concurrent phase: all four threads miss two new VAs simultaneously,
! trap handlers poll the status MMU and retry; all eventually hit via the
! single global outstanding hardware walker.
!
! Final checks (status MMIO 0xfff0025000 words 0..6):
!   word0 = 0x08000812 (global miss=8 hit=8 fallback=0, hit/low bits)
!   word1 owner/side/ps/busy invariant + last-owner onehot matches tid_r
!   word2 = 0x89898989 (all 4 threads valid/desc_ok/hit, side D, done
!                        toggle returned after two completions)
!   word3 = 0x02020202 (2 misses per thread)
!   word4 = 0x02020202 (2 hardware hits per thread)
!   word5 = 0, word6 = 0 (no fallback/cancel)
! and per-thread D trap count >= 2 (handlers may be entered more than
! once when a miss arrives while another thread owns the global walk).
! =====================================================================
#define THREAD_MASK 0xf
#define SOC_DIAG_TSB_R47 1

	.section .text
	.global main

.macro CHECK_MASK reg, mask, exp, step
	set	\step, %l7
	set	\mask, %l6
	and	\reg, %l6, %l6
	set	\exp, %l5
	cmp	%l6, %l5
	be	1f
	 nop
	ba	fail
	 nop
1:
.endm

.macro CHECK_EQ reg, val, step
	set	\step, %l7
	set	\val, %l6
	cmp	\reg, %l6
	be	1f
	 nop
	ba	fail
	 nop
1:
.endm

main:
	rd	%asr26, %g1
	 srl	%g1, 8, %g1
	and	%g1, 0x1f, %l6		! global id (core0: tid 0..3)
	tst	%l6
	bz	thread0_main
	 nop
	cmp	%l6, 3
	bg	%xcc, worker_unused
	 nop
	ba	worker_main
	 nop
thread0_main:
	! ----------------------------------------------------------------
	! Clear thread0 scratch counters, config enables and worker flags.
	! ----------------------------------------------------------------
	set	0x00f0040000, %l0
	stx	%g0, [%l0]
	stx	%g0, [%l0 + 8]
	stx	%g0, [%l0 + 0x40]
	set	0x00f0041000, %l0
	stx	%g0, [%l0 + 0x18]
	stx	%g0, [%l0 + 0x38]
	set	0x00f0048008, %l0
	stx	%g0, [%l0]		! ready1=8008
	stx	%g0, [%l0 + 8]		! ready2=8010
	stx	%g0, [%l0 + 16]		! ready3=8018
	stx	%g0, [%l0 + 0x40]	! seq_done1=8048
	stx	%g0, [%l0 + 0x48]	! seq_done2=8050
	stx	%g0, [%l0 + 0x50]	! seq_done3=8058
	stx	%g0, [%l0 + 0x80]	! conc_done1=8088
	stx	%g0, [%l0 + 0x88]	! conc_done2=8090
	stx	%g0, [%l0 + 0x90]	! conc_done3=8098

	! ----------------------------------------------------------------
	! Physical goldens for k = tid*2 + phase => magic formula
	! golden(k) = 0x10000000000000A5 | (k << 8)
	! ----------------------------------------------------------------
	mov	0, %l0			! k
gold_loop:
	mov	%l0, %l1
	 sll	%l1, 13, %l1		! k * 0x2000
	set	0x00f0020000, %l2
	add	%l2, %l1, %l2
	mov	%l0, %l1
	 sll	%l1, 8, %l1
	setx	0x10000000000000a5, %g1, %l3
	or	%l3, %l1, %l3
	stx	%l3, [%l2]
	add	%l0, 1, %l0
	cmp	%l0, 8
	bne	%xcc, gold_loop
	 nop
	membar	#Sync

	! ----------------------------------------------------------------
	! Identity RED/DRAM mappings for contexts 0..4
	! ----------------------------------------------------------------
	mov	0x8, %l1
	stxa	%g0, [%l1] 0x21
	mov	0x10, %l1
	stxa	%g0, [%l1] 0x21
	mov	0x30, %l6
	! context0 slots 0/1
	setx	0x0000fffff0000000, %l4, %l5
	stxa	%l5, [%l6] 0x50
	setx	0xe00000fff0000002, %l4, %l2
	stxa	%l2, [%g0] 0x55
	stxa	%l5, [%l6] 0x58
	stxa	%l2, [%g0] 0x5d
	setx	0x00000000f0000000, %l4, %l5
	stxa	%l5, [%l6] 0x50
	setx	0xe0000000f0000002, %l4, %l2
	mov	0x8, %l1
	stxa	%l2, [%l1] 0x55
	stxa	%l5, [%l6] 0x58
	stxa	%l2, [%l1] 0x5d
	! contexts 1..4: slots 8..(two per context), ITLB+DTLB
	setx	0x0000fffff0000000, %g2, %l2	! red tag base
	setx	0xe00000fff0000002, %g2, %l3	! red data
	setx	0x00000000f0000000, %g2, %l4	! dram tag base
	setx	0xe0000000f0000002, %g2, %l5	! dram data
	mov	1, %l0			! ctxt 1..4
	mov	0x40, %l1		! slot8<<3
ctx_loop:
	add	%l1, 8, %g2
	mov	%l2, %g1
	 or	%g1, %l0, %g1
	stxa	%g1, [%l6] 0x50
	stxa	%l3, [%l1] 0x55
	mov	%l4, %g1
	 or	%g1, %l0, %g1
	stxa	%g1, [%l6] 0x50
	stxa	%l5, [%g2] 0x55
	mov	%l2, %g1
	 or	%g1, %l0, %g1
	stxa	%g1, [%l6] 0x58
	stxa	%l3, [%l1] 0x5d
	mov	%l4, %g1
	 or	%g1, %l0, %g1
	stxa	%g1, [%l6] 0x58
	stxa	%l5, [%g2] 0x5d
	add	%l1, 0x10, %l1
	add	%l0, 1, %l0
	cmp	%l0, 5
	bne	%xcc, ctx_loop
	 nop
	membar	#Sync

	! enable translation (thread0 context initially 0), then context1
	wrhpr	%g0, 0x4, %hpstate
	mov	0xd, %g2		! IM|DM + I$ enable (sim speed; D$ off)
	stxa	%g2, [%g0] 0x45
	membar	#Sync
	mov	0x8, %l1
	mov	1, %l2
	stxa	%l2, [%l1] 0x21
	setx	0x00000000f0000000, %l4, %l5
	stxa	%l5, [%g0] 0x39
	stxa	%g0, [%g0] 0x3b
	membar	#Sync

	! reset threads 1..3 via THREAD_CTL
	setx	0xfffffffff0024000, %g1, %l0
	mov	0xe, %l1
	stx	%l1, [%l0]
	membar	#Sync
thr_rst_poll:
	ldx	[%l0], %l2
	andcc	%l2, 0xe, %g0
	bnz	thr_rst_poll
	 nop
	! wait till all three worker ready flags are 1
	set	0x00f0048000, %l0
wready1:
	ldx	[%l0 + 8], %l1
	cmp	%l1, 1
	bne	%xcc, wready1
	 nop
wready2:
	ldx	[%l0 + 16], %l1
	cmp	%l1, 1
	bne	%xcc, wready2
	 nop
wready3:
	ldx	[%l0 + 24], %l1
	cmp	%l1, 1
	bne	%xcc, wready3
	 nop

	! ================================================================
	! Sequential phase: thread0 first, then release workers 1,2,3.
	! ================================================================
	mov	0x30, %l7
	set	0x06000000, %l0
	ldx	[%l0], %l1
	setx	0x10000000000000a5, %g1, %l2
	cmp	%l1, %l2
	bne	%xcc, fail
	 nop
	setx	0xfffffffff0025000, %g1, %l0
	ldx	[%l0 + 8], %l1
	CHECK_EQ %l1, 0x1020, 0x31

	set	0x00f0048020, %l0
	mov	1, %l1
	stx	%l1, [%l0 + 8]		! seq_go1
	membar	#Sync
set	0x00f0048040, %l0
wseq1:
	ldx	[%l0 + 8], %l1
	cmp	%l1, 1
	bne	%xcc, wseq1
	 nop
	setx	0xfffffffff0025000, %g1, %l0
	ldx	[%l0 + 8], %l1
	CHECK_EQ %l1, 0x2022, 0x32

	set	0x00f0048020, %l0
	mov	1, %l1
	stx	%l1, [%l0 + 16]		! seq_go2
	membar	#Sync
	set	0x00f0048040, %l0
wseq2:
	ldx	[%l0 + 16], %l1
	cmp	%l1, 1
	bne	%xcc, wseq2
	 nop
	setx	0xfffffffff0025000, %g1, %l0
	ldx	[%l0 + 8], %l1
	CHECK_EQ %l1, 0x4024, 0x33

	set	0x00f0048020, %l0
	mov	1, %l1
	stx	%l1, [%l0 + 24]		! seq_go3
	membar	#Sync
	set	0x00f0048040, %l0
wseq3:
	ldx	[%l0 + 24], %l1
	cmp	%l1, 1
	bne	%xcc, wseq3
	 nop
	setx	0xfffffffff0025000, %g1, %l0
	ldx	[%l0 + 8], %l1
	CHECK_EQ %l1, 0x8026, 0x34

	! ================================================================
	! Concurrent phase: release all workers then miss on thread0.
	! ================================================================
	mov	0x40, %l7
	set	0x00f0048060, %l0
	mov	1, %l1
	stx	%l1, [%l0 + 8]
	stx	%l1, [%l0 + 16]
	stx	%l1, [%l0 + 24]
	membar	#Sync
	set	0x06002000, %l0
	ldx	[%l0], %l1
	setx	0x10000000000001a5, %g1, %l2
	cmp	%l1, %l2
	bne	%xcc, fail
	 nop
	set	0x00f0048080, %l0
wconc1:
	ldx	[%l0 + 8], %l1
	cmp	%l1, 1
	bne	%xcc, wconc1
	 nop
wconc2:
	ldx	[%l0 + 16], %l1
	cmp	%l1, 1
	bne	%xcc, wconc2
	 nop
wconc3:
	ldx	[%l0 + 24], %l1
	cmp	%l1, 1
	bne	%xcc, wconc3
	 nop

	! ================================================================
	! Per-thread trap counts (>= 2) and final status words
	! ================================================================
	mov	0x50, %l7
	set	0x00f0040000, %l0
	set	2, %l6
	ldx	[%l0], %l1
	cmp	%l1, %l6
	blu	%xcc, fail
	 nop
	ldx	[%l0 + 0x80], %l1
	cmp	%l1, %l6
	blu	%xcc, fail
	 nop
	ldx	[%l0 + 0x100], %l1
	cmp	%l1, %l6
	blu	%xcc, fail
	 nop
	ldx	[%l0 + 0x180], %l1
	cmp	%l1, %l6
	blu	%xcc, fail
	 nop

	mov	0x60, %l7
	setx	0xfffffffff0025000, %g1, %l0
	ldx	[%l0], %l1
	ldx	[%l0 + 8], %l2
	ldx	[%l0 + 16], %l3
	CHECK_EQ %l1, 0x08000812, 0x61
	CHECK_MASK %l2, 0x0ff9, 0x20, 0x62
	! All per-thread pending bits must have cleared after acceptance.
	srl	%l2, 16, %l4
	and	%l4, 0xf, %l4
	CHECK_EQ %l4, 0, 0x68
	! last_owner_mask (bits15:12) must equal 1 << owner_tid (bits2:1)
	srl	%l2, 12, %l4
	and	%l4, 0xf, %l4
	srl	%l2, 1, %l5
	and	%l5, 3, %l5
	set	1, %l6
	sll	%l6, %l5, %l6
	cmp	%l4, %l6
	bne	%xcc, fail
	 nop
	CHECK_EQ %l3, 0x89898989, 0x63
	ldx	[%l0 + 24], %l1
	CHECK_EQ %l1, 0x02020202, 0x64
	ldx	[%l0 + 32], %l1
	CHECK_EQ %l1, 0x02020202, 0x65
	ldx	[%l0 + 40], %l1
	CHECK_EQ %l1, 0, 0x66
	ldx	[%l0 + 48], %l1
	CHECK_EQ %l1, 0, 0x67

	ta	0x00
	 nop

fail:
	set	0x00f0048f00, %l0
	stx	%l7, [%l0]
	membar	#Sync
	ta	0x01
	 nop

worker_unused:
	! threads >3 should not exist on one core; halt them quietly.
	ba	worker_unused
	 nop

	! ================================================================
	! Worker threads 1..3
	! ================================================================
worker_main:
	! clear own scratch counts/config enables
	sll	%l6, 7, %l0		! tid*0x80
	set	0x00f0040000, %l1
	add	%l1, %l0, %l1
	stx	%g0, [%l1]
	stx	%g0, [%l1 + 8]
	stx	%g0, [%l1 + 0x40]
	sll	%l6, 6, %l0		! tid*0x40
	set	0x00f0041000, %l1
	add	%l1, %l0, %l1
	stx	%g0, [%l1 + 0x18]
	stx	%g0, [%l1 + 0x38]
	membar	#Sync
	! primary context = tid+1, enable translation
	mov	0x8, %l1
	add	%l6, 1, %l2
	stxa	%l2, [%l1] 0x21
	wrhpr	%g0, 0x4, %hpstate
	mov	0xd, %g2		! IM|DM + I$ enable (sim speed; D$ off)
	stxa	%g2, [%g0] 0x45
	membar	#Sync
	! D nzctxt ps0 TSB = base0, cfg 8K
	setx	0x00000000f0000000, %g1, %l2
	stxa	%l2, [%g0] 0x39
	stxa	%g0, [%g0] 0x3b
	membar	#Sync
	! ready flag
	sll	%l6, 3, %l0		! tid*8
	set	0x00f0048000, %l1
	add	%l1, %l0, %l1
	mov	1, %l2
	stx	%l2, [%l1]
	membar	#Sync
	! wait seq_go
	add	%l1, 0x20, %l1
w_go:
	ldx	[%l1], %l2
	cmp	%l2, 1
	bne	%xcc, w_go
	 nop
	! seq VA = 0x06000000 + tid*0x4000
	sll	%l6, 14, %l2
	set	0x06000000, %l3
	add	%l3, %l2, %l3
	ldx	[%l3], %l4
	! expected k=tid*2
	mov	%l6, %l5
	sll	%l5, 1, %l5
	sll	%l5, 8, %l5
	setx	0x10000000000000a5, %g1, %l7
	or	%l7, %l5, %l7
	cmp	%l4, %l7
	bne	%xcc, fail
	 nop
	! seq_done flag at 0x8040+tid*8 (l1 currently 0x8020+off)
	add	%l1, 0x20, %l1
	mov	1, %l2
	stx	%l2, [%l1]
	membar	#Sync
	! wait conc_go at 0x8060+tid*8
	add	%l1, 0x20, %l1
w_cgo:
	ldx	[%l1], %l2
	cmp	%l2, 1
	bne	%xcc, w_cgo
	 nop
	! conc VA = seq VA + 0x2000 (simm13-safe increments)
	add	%l3, 0x800, %l3
	add	%l3, 0x800, %l3
	add	%l3, 0x800, %l3
	add	%l3, 0x800, %l3
	ldx	[%l3], %l4
	mov	%l6, %l5
	sll	%l5, 1, %l5
	add	%l5, 1, %l5
	sll	%l5, 8, %l5
	setx	0x10000000000000a5, %g1, %l7
	or	%l7, %l5, %l7
	cmp	%l4, %l7
	bne	%xcc, fail
	 nop
	! conc_done flag at 0x8080+tid*8
	add	%l1, 0x20, %l1
	mov	1, %l2
	stx	%l2, [%l1]
	membar	#Sync
worker_halt:
	rd	%asr26, %g1
	wr	%g1, 1, %asr26
	 nop
	ba	worker_halt
	 nop

	! ----------------------------------------------------------------
	! TSB TTE preload (base0 f0000000; entries k=0..7, contexts tid+1)
	! ----------------------------------------------------------------
	.section .drambuf,"aw"
	.global tsb_smp_preload
tsb_smp_preload:
	.org 0x00
	.xword 0x0000000006000001
	.xword 0x80000000f0020002
	.org 0x10
	.xword 0x0000000006002001
	.xword 0x80000000f0022002
	.org 0x20
	.xword 0x0000000006004002
	.xword 0x80000000f0024002
	.org 0x30
	.xword 0x0000000006006002
	.xword 0x80000000f0026002
	.org 0x40
	.xword 0x0000000006008003
	.xword 0x80000000f0028002
	.org 0x50
	.xword 0x000000000600a003
	.xword 0x80000000f002a002
	.org 0x60
	.xword 0x000000000600c004
	.xword 0x80000000f002c002
	.org 0x70
	.xword 0x000000000600e004
	.xword 0x80000000f002e002
