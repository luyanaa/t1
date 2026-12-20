! =====================================================================
! smp_tso_nomembar (TODO 5.3 v2 mutation control): store-buffering litmus, chained-load design.
!
!   core0: ST 1 -> [X]; MEMBAR #StoreLoad; then 8 chained LD [Y]
!   core1: ST 1 -> [Y]; MEMBAR #StoreLoad; then 8 chained LD [X]
!
! v1/v2 were VACUOUS: the go-flag release costs one L2 round trip,
! so core1's litmus always started ~91ktu after core0's.  v2 chain
! evidence (tso_p4) is exactly one-sided: core0 sometimes catches
! Y early (leading 0 in it2/it5) but core1 NEVER does - its first
! load always sees X already drained.  The v3 fix sweeps the phase
! offset deterministically: before the litmus, core0 pointer-chases
! i dependent physical loads and core1 chases (7-i), so iteration i
! probes relative offset ~(2i-7) memory latencies.  Overlap in an
! iteration is proven NON-vacuously when BOTH chains show a leading
! zero (both stores still in flight when the peer started looking) -
! extracted post-pass from the result matrix, no verdict dependence.
! The victim lines are cacheable on purpose: a hit observes the L1
! copy, and the peer's store-ack invalidation is exactly what forces
! the next chain load to refill - the chain tests ordering AND the
! invalidation path together.
!
! Forbidden-with-fence outcome generalizes exactly: let VX/VY be the
! cores' store-visibility times and R0/R1 the FIRST chain loads.
! With the fence R0 > VX and R1 > VY; if both first loads read 0
! then R0 < VY and R1 < VX, chaining to VX < VX - contradiction.
! So: ANY iteration with first-loads r0[0]=r1[0]=0 under the fence
! is a coherence/ordering failure, step-encoded exact.  The mutation
! twin (no fence) may legally show it - divergence between the twins
! is the sensitivity evidence, extracted from the result matrix.
!
! Result matrix in the control page, physical cells:
!   r0[iter][k] at 0x00f0021400 + (iter*8+k)*8   (core0's Y loads)
!   r1[iter][k] at 0x00f0021a00 + (iter*8+k)*8   (core1's X loads)
! X = 0x00f0260000 (bank bit6=0), Y = 0x00f0260040 (bit6=1).
! step codes in %l7: 0x1x iteration machinery, 0x2x verdict.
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
	setx	0xe00000fff0000032, %l4, %l0	! RED 4M W CP CV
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

! sync cells (iteration-indexed write-once):
!   armed0 0x00f0021200+i*8  armed1 0x00f0021240+i*8
!   go     0x00f0021280+i*8  done0  0x00f00212c0+i*8
!   done1  0x00f0021300+i*8

! --------------------------------------------------------------------
! t0 (core0)
t0_body:
	mov	%g0, %o5
t0_iter:
	mov	0x11, %l7
	! reset X and Y physically
	set	0x00f0260000, %l0
	stxa	%g0, [%l0] 0x14
	set	0x00f0260040, %l0
	stxa	%g0, [%l0] 0x14
	membar	#Sync
	! arm and wait for peer
	set	0x00f0021200, %l0
	sllx	%o5, 3, %l1
	add	%l0, %l1, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14		! armed0[i]
	membar	#Sync
	set	0x00f0021240, %l0
	sllx	%o5, 3, %l1
	add	%l0, %l1, %l0
t0_wait_arm:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, t0_wait_arm
	 nop
	! release
	set	0x00f0021280, %l0
	sllx	%o5, 3, %l1
	add	%l0, %l1, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14		! go[i]
	membar	#Sync
	! phase-sweep delay: i dependent physical loads.  The scratch
	! cell stays 0 forever, so adding the loaded value to the base
	! leaves the address unchanged - a true pointer-chase chain,
	! each load's issue serialized behind the previous return.
	mov	0x12, %l7
	set	0x00f0260080, %l1	! scratch chase cell (always 0)
	mov	%o5, %l4		! chase depth = iteration index
t0_chase:
	cmp	%l4, 0
	be	%xcc, t0_chase_done
	 nop
	ldxa	[%l1] 0x14, %l3
	nop
	add	%l1, %l3, %l1		! dependent: +0, same address
	sub	%l4, 1, %l4
	ba	t0_chase
	 nop
t0_chase_done:
	! v4 store backlog: 8 unrelated stores into private lines fill
	! the STB ahead of the litmus store, delaying its drain (D)
	! relative to a load round trip (L).  v3 evidence: fenced and
	! no-fence twins were bit-identical across the whole swept
	! phase space - the relaxed outcome needs D-L bigger than the
	! phase granularity, and backlog pressure is exactly the 5.3
	! "writeback pressure" lever.  Lines are per-core private so
	! the burst adds no coherence traffic of its own.
	set	0x00f0260100, %l4
	mov	%o5, %l3
	stx	%l3, [%l4]
	stx	%l3, [%l4+8]
	stx	%l3, [%l4+16]
	stx	%l3, [%l4+24]
	stx	%l3, [%l4+32]
	stx	%l3, [%l4+40]
	stx	%l3, [%l4+48]
	stx	%l3, [%l4+56]
	! THE LITMUS: ST X=1; MEMBAR; 8 chained LD Y
	set	0x00f0260000, %l0
	mov	1, %l2
	stx	%l2, [%l0]
	nop				! MEMBAR removed: mutation control
	! chain: result cell base r0[i] = 0x00f0021400 + i*64
	set	0x00f0021400, %l5
	sllx	%o5, 6, %l1
	add	%l5, %l1, %l5
	set	0x00f0260040, %l4
	ldx	[%l4], %l3		! chain load 0
	nop
	stxa	%l3, [%l5] 0x14
	add	%l5, 8, %l5
	ldx	[%l4], %l3		! chain load 1
	nop
	stxa	%l3, [%l5] 0x14
	add	%l5, 8, %l5
	ldx	[%l4], %l3		! chain load 2
	nop
	stxa	%l3, [%l5] 0x14
	add	%l5, 8, %l5
	ldx	[%l4], %l3		! chain load 3
	nop
	stxa	%l3, [%l5] 0x14
	add	%l5, 8, %l5
	ldx	[%l4], %l3		! chain load 4
	nop
	stxa	%l3, [%l5] 0x14
	add	%l5, 8, %l5
	ldx	[%l4], %l3		! chain load 5
	nop
	stxa	%l3, [%l5] 0x14
	add	%l5, 8, %l5
	ldx	[%l4], %l3		! chain load 6
	nop
	stxa	%l3, [%l5] 0x14
	add	%l5, 8, %l5
	ldx	[%l4], %l3		! chain load 7
	nop
	stxa	%l3, [%l5] 0x14
	add	%l5, 8, %l5
	! report done0[i], wait done1[i]
	mov	0x13, %l7
	set	0x00f00212c0, %l0
	sllx	%o5, 3, %l1
	add	%l0, %l1, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14
	membar	#Sync
	set	0x00f0021300, %l0
	sllx	%o5, 3, %l1
	add	%l0, %l1, %l0
t0_wait_done:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, t0_wait_done
	 nop
	add	%o5, 1, %o5
	cmp	%o5, 8
	bl	%xcc, t0_iter
	 nop
	ta	0
	 nop

! --------------------------------------------------------------------
! t4 (core1)
t4_body:
	! post armed1[0] ONCE at entry (index-0 has no prior re-arm)
	set	0x00f0021240, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14
	membar	#Sync
	mov	%g0, %o5
t4_iter:
	! wait go[i]
	set	0x00f0021280, %l0
	sllx	%o5, 3, %l1
	add	%l0, %l1, %l0
t4_wait_go:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, t4_wait_go
	 nop
	! phase-sweep delay: (7-i) dependent physical loads - the
	! complement of core0's depth, so iteration i probes relative
	! offset (2i-7) latencies and mid iterations straddle zero.
	mov	0x12, %l7
	set	0x00f0260080, %l1
	mov	7, %l4
	sub	%l4, %o5, %l4		! chase depth = 7 - iteration
t4_chase:
	cmp	%l4, 0
	be	%xcc, t4_chase_done
	 nop
	ldxa	[%l1] 0x14, %l3
	nop
	add	%l1, %l3, %l1
	sub	%l4, 1, %l4
	ba	t4_chase
	 nop
t4_chase_done:
	! v4 store backlog (see core0)
	set	0x00f0260200, %l4
	mov	%o5, %l3
	stx	%l3, [%l4]
	stx	%l3, [%l4+8]
	stx	%l3, [%l4+16]
	stx	%l3, [%l4+24]
	stx	%l3, [%l4+32]
	stx	%l3, [%l4+40]
	stx	%l3, [%l4+48]
	stx	%l3, [%l4+56]
	! THE LITMUS: ST Y=1; MEMBAR; 8 chained LD X
	set	0x00f0260040, %l0
	mov	1, %l2
	stx	%l2, [%l0]
	nop				! MEMBAR removed: mutation control
	! chain: result cell base r1[i] = 0x00f0021a00 + i*64
	set	0x00f0021a00, %l5
	sllx	%o5, 6, %l1
	add	%l5, %l1, %l5
	set	0x00f0260000, %l4
	ldx	[%l4], %l3		! chain load 0
	nop
	stxa	%l3, [%l5] 0x14
	add	%l5, 8, %l5
	ldx	[%l4], %l3		! chain load 1
	nop
	stxa	%l3, [%l5] 0x14
	add	%l5, 8, %l5
	ldx	[%l4], %l3		! chain load 2
	nop
	stxa	%l3, [%l5] 0x14
	add	%l5, 8, %l5
	ldx	[%l4], %l3		! chain load 3
	nop
	stxa	%l3, [%l5] 0x14
	add	%l5, 8, %l5
	ldx	[%l4], %l3		! chain load 4
	nop
	stxa	%l3, [%l5] 0x14
	add	%l5, 8, %l5
	ldx	[%l4], %l3		! chain load 5
	nop
	stxa	%l3, [%l5] 0x14
	add	%l5, 8, %l5
	ldx	[%l4], %l3		! chain load 6
	nop
	stxa	%l3, [%l5] 0x14
	add	%l5, 8, %l5
	ldx	[%l4], %l3		! chain load 7
	nop
	stxa	%l3, [%l5] 0x14
	add	%l5, 8, %l5
	! report done1[i], re-arm for next iteration, wait done0[i]
	mov	0x13, %l7
	set	0x00f0021300, %l0
	sllx	%o5, 3, %l1
	add	%l0, %l1, %l0
	mov	1, %l2
	stxa	%l2, [%l0] 0x14
	membar	#Sync
	set	0x00f0021240, %l0
	sllx	%o5, 3, %l1
	add	%l0, %l1, %l2
	add	%l2, 8, %l2
	mov	1, %l3
	stxa	%l3, [%l2] 0x14		! armed1[i+1]
	membar	#Sync
	set	0x00f00212c0, %l0
	sllx	%o5, 3, %l1
	add	%l0, %l1, %l0
t4_wait_done:
	ldxa	[%l0] 0x14, %l3
	cmp	%l3, 1
	bne	%xcc, t4_wait_done
	 nop
	add	%o5, 1, %o5
	cmp	%o5, 8
	bl	%xcc, t4_iter
	 nop
	! ---- verdict: no iteration may have first-loads r0=r1=0 ------
	mov	%g0, %o5
t4_verdict:
	mov	0x21, %l7
	set	0x00f0021400, %l0
	sllx	%o5, 6, %l1
	add	%l0, %l1, %l0
	ldxa	[%l0] 0x14, %l3		! core0's first Y load, iter i
	nop
	cmp	%l3, 0
	bne	%xcc, t4_iter_ok
	 nop
	set	0x00f0021a00, %l0
	sllx	%o5, 6, %l1
	add	%l0, %l1, %l0
	ldxa	[%l0] 0x14, %l4		! core1's first X load, iter i
	nop
	cmp	%l4, 0
	be	%xcc, fail			! r0[0]=r1[0]=0: FORBIDDEN
	 nop
t4_iter_ok:
	add	%o5, 1, %o5
	cmp	%o5, 8
	bl	%xcc, t4_verdict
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
