! =====================================================================
! mmu_xlate (roadmap D, R10): the MMU enabled for the first
! time in this port - identity translation sanity, then proof that
! translation is REAL by VA-remap aliasing.
!
! Nothing in the port has ever translated an address: the LSU control
! register resets to 0 (lsu_dctldp.v:1038-1070 dff_s_por0 + lctl_rst)
! and only ifill_l2 ever wrote it, bit0 only.  RTL facts this diag is
! built on (recon, cited):
!   - LSU CR ASI 0x45 per-thread: bit0 IC, bit1 DC, bit2 IM, bit3 DM
!     (lsu_dctldp.v:996-1029).  IM=DM=0 at reset.
!   - TLBs are 64-entry fully-associative CAMs, no hardware tablewalk:
!     a miss traps IMMEDIATELY (bw_r_tlb.v compare loop; tlu_mmu_ctl.v
!     generates TSB pointers but never reads memory).
!   - insertion: write the tag-access register stxa [%30] 0x50 (IMMU)
!     / 0x58 (DMMU) = VA[63:13]|context, then stxa the TTE data to the
!     data-in register [%g0] 0x54 / 0x5c (replacement algorithm) or the
!     data-access register [idx<<3] 0x55 / 0x5d.  Every write
!     auto-demaps overlapping entries (bw_r_tlb.v:1580-1645).
!   - TTE data: V=63 size[1:0]=62:61 size2=48 PA[39:13] in bits 39:13,
!     L=6 CP=5 CV=4 E=3 P=2 W=1 G=0.  Sizes: 8K=000 64K=001 4M=011
!     256M=101 (tlu_mmu_ctl.v:2317-2322) - there is NO 512K page in
!     the RTL despite the legacy tlb.h naming.
!   - the internal tag compares VA[47:13]+context+PID only
!     (lsu.h:117-137), so bits 63:48 do not participate: one identity
!     entry covers both the sign-extended data/canonical form and the
!     trap-vector fetch form of the RED window.
!   - a NORMAL trap keeps translation ON (only RED mode disables it,
!     lsu_dctl.v:1828-1833 / sparc_ifu_fcl.v:1041-1043), so the boot
!     harness trap page must stay mapped the whole time - it is inside
!     the RED 4M identity page below.
!
! Verification is exactness-only, no bypass-ASI semantics needed:
!   phase A  after enabling IM|DM with both windows identity-mapped,
!            execution itself is the first proof (every instruction
!            fetch is a translated hit), plus an identity DRAM
!            load/store roundtrip matching a pre-enablement golden.
!   phase B  remap VA 0x04400000 (8K page) -> PA 0x0f0200000 inside the
!            DRAM window; store A via the remap VA, load back via the
!            identity VA of the same PA - equality is possible ONLY if
!            the remap actually happened.  Negative cross-check: the
!            adjacent identity line must NOT show A.
! Rolling step codes in %l7 trap out on failure, same convention as
! mt_litmus; pass/fail through ta 0/1 exactly as every other diag.
!
! pass 2 adds the software tablewalk proof: the boot trap table's
! fast_dmmu_miss slot (0x68) is runtime-patched with a branch to the
! diag's own handler (a plain data store into the bench-served RED
! window - the boot TBA stays authoritative for ta services, no TBA
! switch needed).  The handler relies on the architectural auto-write
! of the DMMU tag-access register on miss (tlu_mmu_ctl.v:716-735:
! faulting VA+context), inserts a hardwired TTE through the indexed
! data-access interface, and retries.  The miss count proves exactly
! one walk happened.
!
! pass 3 adds the ITLB half: a four-instruction trampoline copied as
! DATA into a DRAM page is called through a deliberately unmapped VA;
! the patched fast_immu_miss slot (0x64) vectors into a handler that
! inserts the fetch page's TTE - the IMMU tag-access register is
! auto-written with the faulting fetch VA exactly like the DMMU side -
! and retries.  The trampoline cannot return through %o7 (the miss
! trap clobbers it with the trap PC), so it returns memory-indirect
! through a prefilled DRAM cell; reaching the continuation proves the
! trampoline actually executed translated.
!
! pass 4 closes the lifecycle with demap: invalidating the pass-1
! remap entry by page makes the next load miss again; the miss
! handler's hardwired replacement TTE then serves the SAME VA with a
! DIFFERENT physical page than the original remap - proving both the
! demap (the old translation is gone) and the re-walk (count 2).
!
! THREAD_MASK 0x1: the LSU control register is per-thread
! (lsu_dctl.v:1806-1810) and pass 1 scopes to thread 0 alone; SMT TLB
! sharing is a later-phase item, documented in DIAG_STATUS.
! =====================================================================
#define THREAD_MASK 0x1
	.section .text
	.global main

! step codes (%l7) - failure step readable in the trap store
!   1  pre-enable DRAM golden store
!   2  RED 4M identity TTE inserted (I+D)
!   3  DRAM 4M identity TTE inserted (I+D)
!   4  translation enabled (LSU CR = 0xc)
!   5  identity execution survived (reached here translated)
!   6  identity DRAM data roundtrip correct
!   7  remap TTE inserted
!   8  store via remap VA done
!   9  load via identity VA matches
!  10  negative cross-check (adjacent line clean)
!  11  pass-1 complete
!  12  boot trap-table slot 0x68 patched with branch to handler
!  13  miss load issued to unmapped VA 0x04410000
!  14  handler-inserted translation verified (data + hit count)
!  15  trampoline blob copied into DRAM target page
!  16  ITLB-miss call issued to unmapped VA 0x04420000
!  17  immu-walk translation verified (returned + hit count)
!  18  remap page demapped (DTLB demap-by-page)
!  19  post-demap miss verified: walk re-engaged, handler's
!      replacement translation now serves the VA (demap proof)

main:
	mov	1, %l7
	! ---- phase A: golden data into DRAM BEFORE translation --------
	set	0x00f0000000, %l0	! PA[39:0] 0x00f0000000: cacheable DRAM window
	setx	0x1122334455667788, %l1, %l2
	stx	%l2, [%l0]
	set	0x00f0300000, %l0	! golden for the pass-2 miss test page
	setx	0x5a5a5a5a12345678, %l1, %l2
	stx	%l2, [%l0]
	membar	#Sync

	! ---- zero the primary/secondary context registers -------------
	! (hboot precedent, hred_reset_handler.s: ASI 0x21 VA 0x8/0x10).
	! Lookups match the TTE context field against the access context;
	! our tags all carry ctx 0.
	mov	0x8, %l1
	stxa	%g0, [%l1] 0x21		! primary context = 0
	mov	0x10, %l1
	stxa	%g0, [%l1] 0x21		! secondary context = 0

	! ---- insert the RED-window identity entries -------------------
	! Indexed data-ACCESS writes (entry = address bits [8:3]) rather
	! than data-IN: no dependence on the replacement/unused-bit state.
	mov	2, %l7
	mov	0x30, %l3
	setx	0x0000fffff0000000, %l4, %l5	! tag: VA 4M base, ctx 0
	stxa	%l5, [%l3] 0x50		! IMMU tag access
	setx	0xe00000fff0000002, %l4, %l6	! V sz=4M PA=0xfff0000000 W
	stxa	%l6, [%g0] 0x55		! ITLB data access, entry 0
	stxa	%l5, [%l3] 0x58		! DMMU tag access (same tag value)
	stxa	%l6, [%g0] 0x5d		! DTLB data access, entry 0

	! ---- insert the DRAM-window identity entries ------------------
	mov	3, %l7
	setx	0x00000000f0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50
	setx	0xe0000000f0000002, %l4, %l6	! V sz=4M PA=0x00f0000000 W
	mov	0x8, %l1
	stxa	%l6, [%l1] 0x55		! ITLB entry 1
	stxa	%l5, [%l3] 0x58
	stxa	%l6, [%l1] 0x5d		! DTLB entry 1


	! ---- leave hypervisor-lite mode, then enable translation -------
	! The boot harness leaves HPSTATE.ENB|HPRIV set (mirroring
	! hred_reset_handler.s:585-587).  With ENB=1 translation bypasses
	! entirely for a hyperprivileged thread: the LSU never touches the
	! DTLB (lsu_dctl.v:1861-1866 third term) and the IFU's xlate_en
	! has no ITLB-enable path (sparc_ifu_fcl.v:1041-1043) - IM/DM are
	! dead bits in that state, and dropping HPRIV instead would flip
	! to sun4v always-translate where ASI 0x5x management becomes
	! illegal.  The TTEs must be in place BEFORE the ENB clear: the
	! very next fetch is translated.
	mov	4, %l7
	wrhpr	%g0, 0x4, %hpstate	! wrhpr is XOR: %g0^4 writes the
					! CONSTANT hpstate=0x4 (HPRIV=1,
					! ENB=0, RED=0) immune to any X in
					! the power-up state - an RMW xor
					! would propagate X.  hboot precedent:
					! hred_reset_handler.s:585-587.  ENB=0
					! gives sun4u-style IM/DM control of
					! translation (xlate_en = IM & ~red,
					! fcl.v:1041; dtlb_bypass = ~DM & ~ENB,
					! lsu_dctl.v:1861) and HPRIV=1 keeps
					! ASI 0x5x management legal - from
					! HPRIV=0 those trap
					! data_access_exception
					! (lsu_excpctl.v:772-782).
	mov	0xc, %g2
	stxa	%g2, [%g0] 0x45
	! if the executing page were not ITLB-mapped, the next fetch
	! would already trap tt 0x64 -> SLOT_BAD -> FAIL.  Reaching the
	! step-5 store is itself the first translation proof.
	mov	5, %l7

	! ---- identity DRAM roundtrip under translation ----------------
	set	0x00f0000000, %l0
	ldx	[%l0], %l3
	setx	0x1122334455667788, %l1, %l4
	cmp	%l3, %l4
	bne	%xcc, fail
	 nop
	mov	6, %l7
	setx	0xdeadbeefcafe0001, %l1, %l2
	stx	%l2, [%l0+8]
	membar	#Sync
	ldx	[%l0+8], %l3
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop

	! ---- phase B: the remap proof ---------------------------------
	! VA 0x04400000 (low canonical, currently unmapped) -> PA 0x0f0200000.
	! Any data load/store on that VA must land inside the DRAM window.
	mov	7, %l7
	mov	0x30, %l3		! reload: the roundtrip above used %l3
	setx	0x0000000004400000, %l4, %l5	! 8K tag, ctx 0
	stxa	%l5, [%l3] 0x58
	setx	0x80000000f0200002, %l4, %l6	! V sz=8K PA=0x00f0200000 W
	mov	0x10, %l1
	stxa	%l6, [%l1] 0x5d		! DTLB data access, entry 2

	mov	8, %l7
	setx	0xaaaabbbbccccdddd, %l1, %l2
	set	0x4400000, %l0		! the remapped VA
	stx	%l2, [%l0]
	membar	#Sync

	mov	9, %l7
	set	0x00f0200000, %l1	! identity VA of the same PA
	ldx	[%l1], %l3
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop

	! negative cross-check: adjacent line must not carry the value
	mov	10, %l7
	ldx	[%l1+8], %l3
	cmp	%l3, %l2
	be	%xcc, fail
	 nop

	mov	11, %l7

	! ---- phase C: DTLB-miss software insertion -------------------
	! Patch the boot trap table's fast_dmmu_miss slot (tt 0x68 ->
	! table offset 0xd00) with ba dmmu_miss_hdlr.  The disp22 field
	! is computed at runtime so layout shifts cannot stale it;
	! sllx/srlx masks the sign bits out of the displacement.
	mov	12, %l7
	setx	0xfffffffff0000d00, %l1, %l0	! boot trap table slot 0x68 in
					! CANONICAL form: bit 47 of the RED
					! window is 1, so bits 63:48 must be
					! all-ones or the access is va-out-of
					! range.  The TTE tag compare uses
					! VA[47:13] only, so this still hits
					! the RED identity entry - and the
					! linked-text zero form 0x0000fffff...
					! shares those same low bits with it.
	setx	dmmu_miss_hdlr, %l1, %l2
	setx	0x0000fffff0000d00, %l1, %l3	! zero-form slot base purely for
					! the displacement (offset-invariant);
					! NOT into %l1 - setx uses %l1 as its
					! own scratch, so target==scratch
					! produced garbage and the branch
					! overshot by exactly one slot offset
	sub	%l2, %l3, %l3
	sra	%l3, 2, %l3		! word displacement
	sllx	%l3, 42, %l3
	srlx	%l3, 42, %l3		! low 22 bits, zero-extended
	sethi	%hi(0x30800000), %l4	! ba,a opcode base (annul bit set:
					! the slot's second word is the boot
					! table's own SLOT_BAD body, which
					! must NOT execute as a delay slot)
	or	%l4, %l3, %l4
	st	%l4, [%l0]		! slot word 0: the branch
	membar	#Sync

	! trigger: load from VA 0x04410000, which is deliberately NOT
	! mapped.  fast_dmmu_miss -> patched slot -> handler inserts
	! (VA page)->(PA 0x00f0300000) and retries; the load completes.
	mov	13, %l7
	set	0x4410000, %l5
	ldx	[%l5], %l6

	! verify: the data matches the prefill at PA 0x00f0300000...
	mov	14, %l7
	setx	0x5a5a5a5a12345678, %l1, %l4
	cmp	%l6, %l4
	bne	%xcc, fail
	 nop
	! ...and the walk happened exactly once (counter in .data).
	set	0x00f0020008, %l0	! miss counter lives in the DRAM window:
					! canonical zero-form VAs, no sign
					! extension games.  (.data is in the RED
					! window - non-canonical - and the first
					! handler draft's store to it nested a
					! va-out-of-range data exception at TL1,
					! vectoring to TBA+0x4000+tt*0x20.)
	ldx	[%l0], %l3
	cmp	%l3, 1
	bne	%xcc, fail
	 nop

	! ---- phase D: ITLB-miss software insertion -------------------
	! Copy the trampoline blob into the DRAM target page
	! PA 0x00f0380000, then patch the boot table's fast_immu_miss
	! slot 0x64 (offset 0xc80) with ba,a immu_miss_hdlr.
	mov	15, %l7
	! the trampoline CANNOT return through %o7: the miss trap itself
	! writes the trap pc into %o7 (standard SPARC trap behavior), so
	! by the time the handler's retry lands the trampoline here, the
	! jmpl-as-call's return address is long gone - the retl draft
	! ping-ponged exactly that way.  Instead the blob returns memory
	! -indirect: it loads the absolute continuation VA from a cell the
	! main flow pre-fills - trap-immune by construction.  Blob:
	!   sethi %hi(0x00f0020000), %g5   (0x0b3c0080)
	!   ldx  [%g5+0x18], %g5           (0xca596018 - displacement
	!                                    reaches the return cell at
	!                                    0x00f0020018)
	!   jmpl %g5, %g0                  (0x81c14000)
	!   nop                            (0x01000000)
	set	0x00f0380000, %l0	! inside the backed 4M window:
					! dram_l2mem covers exactly PA[39:22]==0x3c0
					! (0x00f0000000-0x00f03fffff); the first
					! draft put the blob in the unbacked
					! 0x00f0400000 and the fetch read outside
					! the map
	set	0x0b3c0080, %l2	! NOTE: the first draft used
					! "sethi %hi(const)" to materialize these
					! words - but %hi strips bits [9:0]!  The
					! blob's sethi word lost 0x80 (became
					! sethi 0x3c0000 -> %g5=0xf0000000) and
					! the ldx word lost its +0x18 displacement,
					! composing into a read of VA 0x00f0000000 -
					! the pass-1 golden data 0x1122334455667788,
					! which the jmpl then consumed as its
					! target: non-canonical, tt 0x8.  `set`
					! materializes full 32-bit constants.
	st	%l2, [%l0]
	set	0xca596018, %l2	! (hand-copied as cb in the first
					! draft - one bit flip, illegal
					! instruction in the trampoline)
	st	%l2, [%l0+4]
	set	0x81c14000, %l2
	st	%l2, [%l0+8]
	set	0x01000000, %l2
	st	%l2, [%l0+12]
	set	0x00f0020018, %l1	! return-target cell (DRAM window)
	setx	itlb_cont+0xffff000000000000, %l2, %l3	! continuation VA in
					! CANONICAL sign-extended form: exu-side
					! control-transfer targets are checked
					! for va-out-of-range (exu_tlu_va_oor_m)
					! even though sequential/trap-vector
					! fetches never re-check - which is why
					! zero-form text execution survives but
					! the blob's jmpl to the zero form
					! trapped tt 0x8.  Addition == OR here:
					! the zero form's bits 63:48 are all 0.
	stx	%l3, [%l1]
	membar	#Sync
	setx	0xfffffffff0000c80, %l1, %l0	! canonical slot 0x64 VA
	setx	immu_miss_hdlr, %l1, %l2
	setx	0x0000fffff0000c80, %l1, %l3
	sub	%l2, %l3, %l3
	sra	%l3, 2, %l3
	sllx	%l3, 42, %l3
	srlx	%l3, 42, %l3
	sethi	%hi(0x30800000), %l4
	or	%l4, %l3, %l4
	st	%l4, [%l0]
	membar	#Sync

	! trigger: call the trampoline through the unmapped VA
	mov	16, %l7
	set	0x4420000, %l5
	jmpl	%l5, %o7		! register-indirect call (objdump shows
					! this encoding as "call %l5", an alias
					! - not the pc-relative call); the %o7
					! return is a don't-care: the miss trap
					! clobbers %o7 and the blob returns
					! memory-indirect to itlb_cont
	 nop
	! control only reaches here if the handler inserted the fetch
	! translation and the trampoline executed its indirect return.
itlb_cont:
	mov	17, %l7
	set	0x00f0020010, %l0	! immu walk counter
	ldx	[%l0], %l3
	cmp	%l3, 1
	bne	%xcc, fail
	 nop

	! ---- phase E: demap and re-walk ------------------------------
	! Demap the pass-1 remap page (VA 0x04400000): DTLB demap ASI
	! 0x5f with VA[7:6]=00 selects demap-by-page
	! (tlu_mmu_ctl.v:1477).
	mov	18, %l7
	set	0x4400000, %l5
	stxa	%g0, [%l5] 0x5f		! demap page containing VA 0x04400000
	membar	#Sync

	! load the demapped VA: must miss (walk count 1->2); the handler
	! inserts its hardwired TTE VA->PA 0x00f0300000 for the faulting
	! page, so the data is the walk prefill - NOT the remap data.
	mov	19, %l7
	ldx	[%l5], %l6
	setx	0x5a5a5a5a12345678, %l1, %l4
	cmp	%l6, %l4
	bne	%xcc, fail
	 nop
	set	0x00f0020008, %l0
	ldx	[%l0], %l3
	cmp	%l3, 2			! pass-2 walk + this re-walk
	bne	%xcc, fail
	 nop

	! ---- pass -----------------------------------------------------
	ta	0			! T_GOOD_TRAP
	nop

fail:
	! rolling step code to the autopsy slot, then bad trap
	set	0x00f0020020, %l0	! autopsy slot inside the DRAM window
	stx	%l7, [%l0]
	membar	#Sync
	ta	1			! T_BAD_TRAP
	nop

	! ---------------------------------------------------------------
	! fast_dmmu_miss handler.  Entered at TL1/GL1 (fresh globals per
	! the trap model, mirrored by the original handlers' free use of
	! %g1-%g5).  The DMMU tag-access register already holds the
	! faulting VA+context - written by hardware on the miss
	! (tlu_mmu_ctl.v:716-735) - so the indexed data-access write
	! picks the correct tag up implicitly.  TTE data is hardwired:
	! 8K page, PA 0x00f0300000, V|W.  Uses entry 5, clear of the
	! pass-1 entries 0/1/2.  The counter store hits the DRAM-window
	! identity entry - no nested miss possible.
	! ---------------------------------------------------------------
	.global dmmu_miss_hdlr
dmmu_miss_hdlr:
	set	0x00f0020008, %g2	! DRAM-window scratch: canonical VA,
					! covered by the DRAM identity entry -
					! no nested miss, no va-out-of-range
	ldx	[%g2], %g3
	add	%g3, 1, %g3
	stx	%g3, [%g2]
	setx	0x80000000f0300002, %g1, %g4	! V sz=8K PA=0x00f0300000 W
	mov	0x28, %g5			! entry 5 index <<3
	stxa	%g4, [%g5] 0x5d			! DTLB data access write
	retry
	nop

	! ---------------------------------------------------------------
	! fast_immu_miss handler: same shape as the DMMU one.  The IMMU
	! tag-access register is auto-written with the faulting fetch
	! VA on miss; the indexed ITLB data-access write inserts the
	! hardwired 8K TTE (PA 0x00f0380000, V|W - executability is the
	! default, there is no no-execute bit in this TTE format).
	! ---------------------------------------------------------------
	.global immu_miss_hdlr
immu_miss_hdlr:
	set	0x00f0020010, %g2
	ldx	[%g2], %g3
	add	%g3, 1, %g3
	stx	%g3, [%g2]
	setx	0x80000000f0380002, %g1, %g4	! V sz=8K PA=0x00f0380000 W
	mov	0x28, %g5			! entry 5
	stxa	%g4, [%g5] 0x55			! ITLB data access write
	retry
	nop

