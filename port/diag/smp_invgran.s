! =====================================================================
! smp_invgran (TODO 5.2a follow-up): back-invalidation GRANULARITY.
!
! smp_stinv evidence showed the never-stored same-set control line
! refilling alongside the victim.  This probe discriminates:
!   victim line     PA 0x00f0200000  (stored by core0)
!   same-set ctrl   PA 0x00f0201000  (bit12 differs: TAG bit, same
!                                     D$ set bits[10:6]=0)
!   diff-set ctrl   PA 0x00f0200040  (bit6 differs: different D$ set,
!                                     different 64B line)
! All three are cached by core1 first.  Core0 stores ONLY the victim.
! The diag itself verifies data correctness everywhere (coherence);
! the GRANULARITY verdict is extracted post-run from the PCX tap:
! which control lines refill.  same-set-only refill -> set-granular
! or way-imprecise invalidation; no control refill -> exact victim-
! way invalidation; both refill -> coarser than set.
!
! step codes in %l7 mirror smp_stinv.
! =====================================================================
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
	setx	0xe00000fff0000032, %l4, %l0	! RED 4M W CP CV: text
					! cacheable - these SMP diags
					! patch no trap slots, and the
					! uncached-text L2 round trip
					! per loop iteration is pure cost
	stxa	%l0, [%g0] 0x55
	stxa	%l5, [%l3] 0x58
	stxa	%l0, [%g0] 0x5d
	setx	0x00000000f0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe0000000f0000032, %l4, %l0	! DRAM 4M W CP CV
	stxa	%l0, [%l1] 0x55
	stxa	%l5, [%l3] 0x58
	stxa	%l0, [%l1] 0x5d
	wrhpr	%g0, 0x4, %hpstate
	mov	0xf, %g2
	stxa	%g2, [%g0] 0x45		! LSU CR: IC|DC|IM|DM
	membar	#Sync
	cmp	%l6, 0
	be	%xcc, t0_body
	 nop
	cmp	%l6, 4
	be	%xcc, t4_body
	 nop
	ba	idle_exit
	 nop

t0_body:
	! preload initial content (physical stores): victim + both
	! control lines, then flag0
	set	0x00f0200000, %l0
	setx	0xc011000000000001, %l1, %l2	! victim OLD
	stxa	%l2, [%l0] 0x14
	set	0x00f0201000, %l0
	setx	0xce721000000000aa, %l1, %l2	! same-set ctrl
	stxa	%l2, [%l0] 0x14
	set	0x00f0200040, %l0
	setx	0xce721000000000bb, %l1, %l2	! diff-set ctrl
	stxa	%l2, [%l0] 0x14
	membar	#Sync
	set	0x00f0021010, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14		! flag0
	membar	#Sync
	! wait flag1 (core1 cached all three), store NEW victim data
	set	0x00f0021000, %l0
t0_wait:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, t0_wait
	 nop
	set	0x00f0200000, %l0
	setx	0xc01100000000000e, %l1, %l2	! victim NEW
	stx	%l2, [%l0]
	membar	#Sync
	set	0x00f0021008, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14		! flag2
	membar	#Sync
	ta	0
	 nop

t4_body:
	set	0x00f0021010, %l0
t4_w0:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, t4_w0
	 nop
	mov	0x11, %l7
	! cache all three lines: victim first, then both controls
	set	0x00f0200000, %l0
	ldx	[%l0], %l3
	nop
	setx	0xc011000000000001, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	mov	0x12, %l7
	set	0x00f0201000, %l0
	ldx	[%l0], %l3
	nop
	setx	0xce721000000000aa, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	mov	0x13, %l7
	set	0x00f0200040, %l0
	ldx	[%l0], %l3
	nop
	setx	0xce721000000000bb, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	! post flag1, wait flag2
	set	0x00f0021000, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14
	membar	#Sync
	set	0x00f0021008, %l0
t4_wait:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, t4_wait
	 nop
	! re-read all three: data must be exact everywhere; refill or
	! not is the tap-visible granularity evidence.
	mov	0x21, %l7
	set	0x00f0200000, %l0
	ldx	[%l0], %l3
	nop
	setx	0xc01100000000000e, %l1, %l4	! victim NEW required
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	mov	0x22, %l7
	set	0x00f0201000, %l0
	ldx	[%l0], %l3
	nop
	setx	0xce721000000000aa, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	mov	0x23, %l7
	set	0x00f0200040, %l0
	ldx	[%l0], %l3
	nop
	setx	0xce721000000000bb, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	ta	0
	 nop

fail:
	set	0x00f0021020, %l0
	stxa	%l7, [%l0] 0x14
	membar	#Sync
	ta	1
	 nop
idle_exit:
	ta	0
	 nop
