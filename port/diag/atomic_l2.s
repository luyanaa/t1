! =====================================================================
! Atomic-instruction coverage through the real L2 (roadmap D, R8).
!
! CAS/CASXA/SWAP/LDSTUB have never been exercised in this port: the
! two-packet CAS scheme (CAS1 in the STB carries the rs2 compare operand,
! CAS2 in the LMQ carries the rd swap data - lsu_stb_rwctl.v:954,
! lsu_dctl.v:6022), the PCX atomic pairing (spc_pcx_atom_pq forces CAS2
! the cycle after CAS1 - lsu_qctl1.v:3381), the sctag miss-buffer
! dependency chain (CAS2 is readied only when CAS1 hits at C9 -
! sctag_mbctl.v:1991-2045), and the two-response completion (LOAD_RET
! with CPX[129] writes rd, ST_ACK with CPX[129] completes the thread -
! Micro_Arch 2.4.11/3.4.9; there is no AT_ACK on the wire).  Atomics
! force NC=1 on the PCX (lsu_dctl.v:6066) - that is the L1 bypass only;
! cacheable PAs still allocate in the L2.
!
! Bench constraint: the scoreboard never records atomic stores, so no
! normal store ever touches these xwords (a write-back would false-fail
! the SCB).  All initial values come from the preloaded image.
!
! Phases (each step compares rd AND memory, so wrong compare logic, a
! lost write, a wrong-half update or a broken old-value return traps
! here instead of only looking odd in the log):
!   A  CASXA xword saga: miss/hit/chain-hit/zero-cmp-miss/hit on one
!      xword - cold miss first (compare against DRAM-fetched data).
!   B  CASA word ops on the same xword: upper/lower half hits+misses;
!      the compare operands have bit31 set so rd zero-extension is
!      checked, not assumed.
!   C  SWAP upper+lower words of a second xword (rd-in is the store
!      data, rd-out the zero-extended old word).
!   D  LDSTUB bytes 0/3/7 of a third xword (byte lanes, hardwired 0xff
!      write data - lsu_stb_rwdp.v:112).
!   E  eviction round-trip: a fourth xword is CASXA-modified (dirty in
!      L2, never store-recorded), then 16 same-set aliases are filled
!      to force the write-back, and two more CASXA + a load verify the
!      atomic data survived the DRAM round-trip.  256KB stride keeps
!      the L2 set index PA[17:8] constant (mem_evict idiom); the alias
!      fills are clean loads, so the atomic-dirty line is the only
!      write-back the bench should count.
!
! Observational evidence in the bench log: the Q capture prints
! "unhandled rq=00010/00011/00110" (CAS1/CAS2/SWAP) - that print is the
! boot shadow responder's default branch, NOT a drop; cacheable atomics
! are answered by the real L2.  One write-back carries the phase-E data.
! =====================================================================
#define THREAD_MASK 0x1
	.section .text
	.global main
main:
	! ================= Phase A: CASXA xword saga @ xword0 ==========
	set	xword0, %g1

	! A1: compare misses (cmp != mem) - no write, rd <- old mem
	setx	0xdeadbeefdeadbeef, %l6, %g3
	setx	0xcafecafecafecafe, %l6, %l0
	mov	1, %l7			! step 1
	casxa	[%g1] 0x80, %g3, %l0
	setx	0x1122334455667788, %l6, %g2
	cmp	%l0, %g2
	bne	bad
	 nop
	mov	2, %l7			! step 2
	ldx	[%g1], %l1		! memory unchanged
	cmp	%l1, %g2
	bne	bad
	 nop

	! A2: hit - mem becomes the rd-in value, rd returns the old mem
	setx	0x1122334455667788, %l6, %g3
	setx	0x4243444546474849, %l6, %l0
	mov	3, %l7			! step 3
	casxa	[%g1] 0x80, %g3, %l0
	setx	0x1122334455667788, %l6, %g2
	cmp	%l0, %g2
	bne	bad
	 nop
	mov	4, %l7			! step 4
	ldx	[%g1], %l1
	setx	0x4243444546474849, %l6, %g2
	cmp	%l1, %g2
	bne	bad
	 nop

	! A3: chain hit - compare against the value A2 installed
	setx	0x4243444546474849, %l6, %g3
	setx	0x5a5a5a5a5a5a5a5a, %l6, %l0
	mov	5, %l7			! step 5
	casxa	[%g1] 0x80, %g3, %l0
	setx	0x4243444546474849, %l6, %g2
	cmp	%l0, %g2
	bne	bad
	 nop
	mov	6, %l7			! step 6
	ldx	[%g1], %l1
	setx	0x5a5a5a5a5a5a5a5a, %l6, %g2
	cmp	%l1, %g2
	bne	bad
	 nop

	! A4: zero-compare miss - rd <- mem, no write
	mov	0, %g3
	setx	0x1111111111111111, %l6, %l0
	mov	7, %l7			! step 7
	casxa	[%g1] 0x80, %g3, %l0
	setx	0x5a5a5a5a5a5a5a5a, %l6, %g2
	cmp	%l0, %g2
	bne	bad
	 nop
	mov	8, %l7			! step 8
	ldx	[%g1], %l1
	cmp	%l1, %g2
	bne	bad
	 nop

	! A5: hit - install 0x8000000100000001 for the word phase
	setx	0x5a5a5a5a5a5a5a5a, %l6, %g3
	setx	0x8000000100000001, %l6, %l0
	mov	9, %l7			! step 9
	casxa	[%g1] 0x80, %g3, %l0
	setx	0x5a5a5a5a5a5a5a5a, %l6, %g2
	cmp	%l0, %g2
	bne	bad
	 nop
	mov	10, %l7			! step 10
	ldx	[%g1], %l1
	setx	0x8000000100000001, %l6, %g2
	cmp	%l1, %g2
	bne	bad
	 nop

	! ================= Phase B: CASA word ops on xword0 ============
	! mem is now 0x8000000100000001: upper word 0x80000001, lower 1.
	! B1: upper-word hit - bit31-set words check rd zero-extension
	set	0x80000001, %g3
	set	0x80000002, %l0
	mov	11, %l7			! step 11
	casa	[%g1] 0x80, %g3, %l0
	set	0x80000001, %g2		! rd zero-extended: hi32 must be 0
	cmp	%l0, %g2
	bne	bad
	 nop
	mov	12, %l7			! step 12
	ldx	[%g1], %l1
	setx	0x8000000200000001, %l6, %g2
	cmp	%l1, %g2
	bne	bad
	 nop

	! B2: upper-word miss - rd still returns the current upper word
	set	0x11111111, %g3
	set	0x22222222, %l0
	mov	13, %l7			! step 13
	casa	[%g1] 0x80, %g3, %l0
	set	0x80000002, %g2		! zero-extended old upper word
	cmp	%l0, %g2
	bne	bad
	 nop
	mov	14, %l7			! step 14
	ldx	[%g1], %l1
	setx	0x8000000200000001, %l6, %g2
	cmp	%l1, %g2
	bne	bad
	 nop

	! B3: lower-word hit at addr+4
	set	0x00000001, %g3
	set	0x00000009, %l0
	mov	15, %l7			! step 15
	add	%g1, 4, %g5
	casa	[%g5] 0x80, %g3, %l0
	set	0x00000001, %g2
	cmp	%l0, %g2
	bne	bad
	 nop
	mov	16, %l7			! step 16
	ldx	[%g1], %l1
	setx	0x8000000200000009, %l6, %g2
	cmp	%l1, %g2
	bne	bad
	 nop

	! B4: lower-word miss - rd returns the current lower word
	set	0xffffffff, %g3
	set	0xeeeeeeee, %l0
	mov	17, %l7			! step 17
	add	%g1, 4, %g5
	casa	[%g5] 0x80, %g3, %l0
	set	0x00000009, %g2
	cmp	%l0, %g2
	bne	bad
	 nop
	mov	18, %l7			! step 18
	ldx	[%g1], %l1
	setx	0x8000000200000009, %l6, %g2
	cmp	%l1, %g2
	bne	bad
	 nop

	! ================= Phase C: SWAP words of xword1 ===============
	set	xword1, %g1
	! C1: upper word - rd-in is the store data, old word zero-extends
	set	0xaabbccdd, %l0
	mov	19, %l7			! step 19
	swapa	[%g1] 0x80, %l0
	set	0x80808080, %g2		! preload upper word, zero-extended
	cmp	%l0, %g2
	bne	bad
	 nop
	mov	20, %l7			! step 20
	ldx	[%g1], %l1
	setx	0xaabbccdd80808080, %l6, %g2
	cmp	%l1, %g2
	bne	bad
	 nop

	! C2: lower word at addr+4
	set	0x11223344, %l0
	mov	21, %l7			! step 21
	add	%g1, 4, %g5
	swapa	[%g5] 0x80, %l0
	set	0x80808080, %g2
	cmp	%l0, %g2
	bne	bad
	 nop
	mov	22, %l7			! step 22
	ldx	[%g1], %l1
	setx	0xaabbccdd11223344, %l6, %g2
	cmp	%l1, %g2
	bne	bad
	 nop

	! ================= Phase D: LDSTUB bytes of xword2 =============
	set	xword2, %g1
	! preload bytes are 01 02 03 04 05 06 07 08; each ldstub reads
	! its byte and writes 0xff regardless of rd-in.
	mov	0, %l0
	mov	23, %l7			! step 23
	ldstuba	[%g1] 0x80, %l0		! byte0: 0x01 -> 0xff
	cmp	%l0, 1
	bne	bad
	 nop
	mov	24, %l7			! step 24
	ldx	[%g1], %l1
	setx	0xff02030405060708, %l6, %g2
	cmp	%l1, %g2
	bne	bad
	 nop

	mov	0, %l0
	mov	25, %l7			! step 25
	add	%g1, 3, %g5
	ldstuba	[%g5] 0x80, %l0	! byte3: 0x04 -> 0xff
	cmp	%l0, 4
	bne	bad
	 nop
	mov	26, %l7			! step 26
	ldx	[%g1], %l1
	setx	0xff0203ff05060708, %l6, %g2
	cmp	%l1, %g2
	bne	bad
	 nop

	mov	0, %l0
	mov	27, %l7			! step 27
	add	%g1, 7, %g5
	ldstuba	[%g5] 0x80, %l0	! byte7: 0x08 -> 0xff
	cmp	%l0, 8
	bne	bad
	 nop
	mov	28, %l7			! step 28
	ldx	[%g1], %l1
	setx	0xff0203ff050607ff, %l6, %g2
	cmp	%l1, %g2
	bne	bad
	 nop

	! ================= Phase E: eviction round-trip ================
	set	xword3, %g1
	! E1: cold-miss CASXA hit - dirty data in the L2 only
	setx	0x0e0e0e0e0e0e0e0e, %l6, %g3
	setx	0xe1e1e1e1e1e1e1e1, %l6, %l0
	mov	29, %l7			! step 29
	casxa	[%g1] 0x80, %g3, %l0
	setx	0x0e0e0e0e0e0e0e0e, %l6, %g2
	cmp	%l0, %g2
	bne	bad
	 nop
	mov	30, %l7			! step 30
	ldx	[%g1], %l1
	setx	0xe1e1e1e1e1e1e1e1, %l6, %g2
	cmp	%l1, %g2
	bne	bad
	 nop

	! E-evict: fill 13 same-set aliases above xword3 (256KB stride
	! keeps PA[17:8] constant; 13 > 12 ways forces the victim out;
	! clean loads, so the atomic-dirty line is the only write-back).
	! The stride also keeps PA[7:6] constant, so every alias targets
	! the victim's own L2 bank: the miss buffer there sees the full
	! burst.  The membar after the loop is load-bearing - CAS2's
	! wakeup in the sctag uses a fixed-pipeline-delay insertion slot
	! (sctag_mbctl.v:1984-2026) and atomics bypass the mbfull gate
	! (sctag_arbctl.v:1124-1133), so the pairing must not be asked to
	! land in a saturated miss buffer (oracle trace, R8).
	set	0x40000, %l5
	add	%g1, %l5, %g4		! first alias above the victim
	mov	13, %l3
1:	ldx	[%g4], %g5
	add	%g4, %l5, %g4
	deccc	%l3
	bne	1b
	 nop
	membar	0x40			! #Sync: drain fills before the atomic

	! E2: if the write-back committed, the line now refills from DRAM
	! with the atomic data - this hit proves the round-trip
	set	xword3, %g1
	setx	0xe1e1e1e1e1e1e1e1, %l6, %g3
	setx	0xe2e2e2e2e2e2e2e2, %l6, %l0
	mov	31, %l7			! step 31
	casxa	[%g1] 0x80, %g3, %l0
	setx	0xe1e1e1e1e1e1e1e1, %l6, %g2
	cmp	%l0, %g2
	bne	bad
	 nop

	! E3: final state check
	mov	32, %l7			! step 32
	ldx	[%g1], %l1
	setx	0xe2e2e2e2e2e2e2e2, %l6, %g2
	cmp	%l1, %g2
	bne	bad
	 nop

	! E4: post-eviction miss semantics - compare fails against the
	! refilled data, rd still returns it, no write
	setx	0xffffffffffffffff, %l6, %g3
	setx	0x3333333333333333, %l6, %l0
	mov	33, %l7			! step 33
	casxa	[%g1] 0x80, %g3, %l0
	setx	0xe2e2e2e2e2e2e2e2, %l6, %g2
	cmp	%l0, %g2
	bne	bad
	 nop
	mov	34, %l7			! step 34
	ldx	[%g1], %l1
	cmp	%l1, %g2
	bne	bad
	 nop

	ta	0x00
	 nop

bad:	set	0x00f0020000, %o1
	st	%l7, [%o1]		! failing step number, for the bench log
	ta	0x01
	 nop

	.align 8
	.section .drambuf,"aw",@progbits
	.global xword0
xword0:	.xword	0x1122334455667788
	.global xword1
xword1:	.xword	0x8080808080808080
	.global xword2
xword2:	.xword	0x0102030405060708
	.balign 64
	.global xword3
xword3:	.xword	0x0e0e0e0e0e0e0e0e
