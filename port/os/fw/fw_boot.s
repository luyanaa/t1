! =====================================================================
! fw_boot.s - OS platform firmware skeleton (round 63+, F0).
!
! F0 scope: correct RED-entry shape (trap table + boot body), banner
! emission to the platform console MMIO page (0xfff0021000 window per
! OS_MEMMAP.md), then a controlled spin.  This file is the seed of the
! boot firmware; the mini-OF client interface, hypercall table and
! kernel handoff grow into it per OS_FIRMWARE_ARCH.md.
!
! Assembled with sparc64-linux-gnu-as -Av9b, linked with fw.ld, imaged
! with elf2hex/diag2hex conventions.  NOTHING here is copied firmware:
! original implementation against the documented T1 reset architecture
! (see t1boot_min.s header for the RED-mode entry contract).
! =====================================================================

	.section .vectors, "ax"
	.global Power_On_Reset

! Hardware trap slots: tt*0x20 apart.  Everything except POR goes to a
! fatal handler in the skeleton (the real table grows with F2/F3).
	.macro FW_SLOT_BAD
	ba	fw_bad_trap
	 nop
	 nop
	 nop
	 nop
	 nop
	 nop
	 nop
	.endm

	! tt witness (round 63): kboot27-29 all died through fw_bad_trap
	! with NO way to know which trap type or at which PC.  The probe
	! infrastructure exists only in the hyperprivileged table and
	! never fired - the observed deaths ARE privileged-table traps.
	! fw_bad_trap now parks tt[8:0]<<32 | tpc[31:0] into the mdesc
	! scratch cell (PA 0x1000 - inside seeded granule 0, uncached
	! physical store, safe pre/post MMU-enable) before the fatal
	! write; the bench reads it at PLATFORM RESET.

	.org 0x0			! tt 0x00 - reserved
	FW_SLOT_BAD

! Reset entries: tt 0x01 power-on-reset, 0x02 watchdog, 0x03 externally
! initiated, 0x04 software initiated.  Hardware evidence (round 63 F1):
! the T1 thread starts fetching at TBA+0x20 for POR - tt 0x01, not the
! tt 0x02 the legacy harness comment suggested.  All four reset slots
! enter the same reset flow, which is also the only correct treatment:
! a reset must reinitialize regardless of which reset type fired.
	.macro FW_SLOT_RESET
	ba	fw_start
	 nop
	 nop
	 nop
	 nop
	 nop
	 nop
	 nop
	.endm

	.org 0x20			! tt 0x01 - power-on reset (the real entry)
Power_On_Reset:
	FW_SLOT_RESET

	.org 0x40			! tt 0x02 - watchdog reset
	FW_SLOT_RESET

	! fill remaining hw slots + the ta slots lazily: any other trap
	! lands at its vector, which aliases into fw_bad_trap through the
	! default slots below.  Use .org sparingly: the ta slots start at
	! TBA+0x2000.
	.org 0x60			! tt 0x03 - externally initiated reset
	FW_SLOT_RESET
	.org 0x80			! tt 0x04 - software initiated reset
	FW_SLOT_RESET
	.org 0xa0
	FW_SLOT_BAD
	.org 0xc0
	FW_SLOT_BAD
	.org 0xe0
	FW_SLOT_BAD
	.org 0x100
	FW_SLOT_BAD
	.org 0x120
	FW_SLOT_BAD
	.org 0x140
	FW_SLOT_BAD
	.org 0x160
	FW_SLOT_BAD
	.org 0x180
	FW_SLOT_BAD
	.org 0x1a0
	FW_SLOT_BAD
	.org 0x1c0
	FW_SLOT_BAD
	.org 0x1e0
	FW_SLOT_BAD

	! ta 0..7 slots at TBA + 0x2000 + n*0x20 (tt 0x100+n)
	! --- window traps: uniform-wstate platform fact -------------------
	! %wstate is written once to 0 at reset and all windows are normal,
	! so every spill vectors to tt 0x80 (offset 0x1000) and every fill
	! to tt 0xc0 (offset 0x1800); the other spill/fill slots can never
	! be selected and stay bad-trap probes.
	.org 0x1000
	ba	fw_spill_normal
	 nop
	 nop
	 nop
	 nop
	 nop
	 nop
	 nop
	.org 0x1800
	ba	fw_fill_normal
	 nop
	 nop
	 nop
	 nop
	 nop
	 nop
	 nop
	.org 0x2000
	FW_SLOT_BAD
	.org 0x2020
	FW_SLOT_BAD
	.org 0x2040
	FW_SLOT_BAD
	.org 0x2060
	FW_SLOT_BAD

	.section .boot, "ax"

fw_start:
	! drop TL to 0 and clear RED so later traps use %tba
	wrpr	%g0, 0, %tl
	rdhpr	%hpstate, %l0
	andn	%l0, 0x20, %l0		! clear HPSTATE.RED (bit 5)
	wrhpr	%l0, %g0, %hpstate

	! register window state is architecturally UNDEFINED after POR
	! (round-63 F2 evidence: the first C save trapped window-fill).
	! Establish the canonical empty-octet state at cwp=0 before any
	! save/restore: NWINDOWS=8 on T1, so cansave=6 canrestore=0
	! otherwin=0 cleanwin=7, wstate normal+other zeroed, fprs off.
	wrpr	%g0, 0, %cwp
	wrpr	%g0, 6, %cansave
	wrpr	%g0, 0, %canrestore
	wrpr	%g0, 0, %otherwin
	wrpr	%g0, 7, %cleanwin
	wrpr	%g0, 0, %wstate
	wr	%g0, 0, %fprs

	! hypervisor scratchpad CPUID (ASI 0x20 va 0x08, scratchpad.h):
	! the kernel's __GET_CPUID reads it once sun4v_patch installs the
	! sun4v variant.  Thread 0 boots as cpu 0.  Written explicitly -
	! the RTL reset value of the scratchpad array is not assumed.
	mov	0x08, %l0
	stxa	%g0, [%l0] 0x20
	membar	#Sync

	! RED-window identity mappings, LOCKED (L=1, bit 6 of the TTE).
	! While the firmware runs, the MMU is off and these are inert; the
	! moment the kernel enables its own MMU every hypercall/CIF entry
	! into this code needs translation.  The lock bit is the sun4v
	! permanence mechanism proven in mmu_lock.s: hardware demap-all
	! spares L=1 entries, so kernel demap sequences cannot strip the
	! firmware's own window (one 4MB page covers firmware text AND the
	! console/platform MMIO page 0xfff0021000).  TTE shape copied from
	! the proven RED data TTE of mmu_ctx.s with the lock bit added.
	! Entries: ITLB 0 / DTLB 0 (the hypervisor's permanent entries
	! descend from 63, no collision).
	mov	0x30, %l3
	setx	0x0000fffff0000000, %l4, %l5
	stxa	%l5, [%l3] 0x50		! ITLB tag: VA=RED window, ctx 0
	setx	0xe00000fff0000042, %l4, %l6	! RED data TTE + L
	stxa	%l6, [%g0] 0x55		! ITLB entry 0
	setx	0x0000fffff0000000, %l4, %l5
	stxa	%l5, [%l3] 0x58		! DTLB tag
	stxa	%l6, [%g0] 0x5d		! DTLB entry 0
	membar	#Sync

	! %tba = our vector table base (PA == VA here, sign-extended)
	setx	0xfffff0000000, %l1, %l0
	wrpr	%l0, %g0, %tba

	! %htba = the hyperprivileged fast-trap table inside the image
	! (.hvectors section, 32KB-aligned).  VA == PA in this window.
	setx	fw_htable, %l1, %l0
	wrhpr	%l0, %g0, %htba

	! round-63 iteration-cost fix: jump into the cacheable DRAM copy
	! of this same image before any heavy C work.  kboot21 evidence:
	! the 32-granule full-memblock seeding runs UNCACHED in the RED
	! window at ~1.5M sim-ticks per granule (membar+TLB-write cost
	! amplified by uncached fetch), stretching every boot iteration
	! by tens of minutes of wall time.  The bench preloads an exact
	! byte copy of the service image at PA 0x8004000 (+hv_copy), so
	! %l0 = copy_addr(fw_start) - and everything after the jump
	! executes cacheable.  Cache enables (LSU CR bits 0/1 = IC/DC,
	! lsu_dctl.v:1791) are turned on first; with the MMU off cache
	! indexing is physical and the copy is the only content at its
	! PA, so no coherence question exists.  Data references stay
	! absolute-RED by design (fw_mm, fw_cif_cached, fw_stack all
	! live in the original copy - single owners, zero divergence).
	! A/B experiment round 63: the early IC/DC enable (bits 0/1) is
	! REMOVED in this iteration to isolate the kboot22 zero-time wedge
	! (froze mid third cached-copy fill).  If the wedge disappears,
	! the icache-enable path itself is implicated and gets its own
	! focused diag; if it persists, the L2 fill path for the copy
	! memory region is the suspect.  Execution from the copy is then
	! uncached - same cost class as RED execution, but the committed
	! seeding restructure (bookkeeping-only + one commit pass) is the
	! real wall-cost fix and is independent of fetch caching.
	! cacheable-copy jump, round-63 corrected: the kboot22/23 freezes
	! were NEVER a memory-system wedge - the first draft jumped to
	! copy_addr(fw_start), the very BEGINNING of this init sequence,
	! so execution re-ran init in the copy, reached the copy of this
	! same jmp, and looped forever.  The repeated identical fetches
	! in the log were the self-loop, not a stall; cache_jump body A
	! independently proved cached DRAM execution works.  The target
	! must be the copy's image of the instruction AFTER this jump.
	! Copy base restored to 0x8004000 (outside the 128MB memblock,
	! exactly at its end +32KB): the inside-granule placement was
	! both collision-prone (image end 0x17caf00) and unprotected
	! (memblock allocates the free tail of the final granule).
	mov	3, %l3
	stxa	%l3, [%g0] 0x45		! icache+dcache on (MMU still off)
	membar	#Sync
	setx	0x8004000 - 0xfffff0004000 + fw_copy_entry, %l3, %l0
	jmp	%l0
	 nop
fw_copy_entry:
	! execution continues here - in the copy, at memory speed
	! stack for the C firmware: the bss-resident fw_stack region,
	! SPARCv9 stack bias 2047 applied (a 64-bit %sp must be biased).
	! Keep 16-byte alignment through the bias.
	setx	fw_stack_top, %l1, %l2
	sub	%l2, 2047, %sp

	! hand off to the C main flow; it never returns
	call	fwmain
	 nop
fw_spin:
	ba	fw_spin
	 nop

fw_bad_trap:
	! witness first: tt + tpc into PA 0x1000 (uncached physical).
	! tt extraction shape copied from t1boot_min.s proc_bad_trap.
	rdpr	%tstate, %l5
	srlx	%l5, 20, %l5
	and	%l5, 0x1ff, %l5		! tt[8:0]
	rdpr	%tpc, %l6
	sllx	%l5, 32, %l5
	or	%l5, %l6, %l5
	setx	0x1000, %l1, %l6
	stxa	%l5, [%l6] 0x14		! ASI_PHYS_USE_EC physical store
	membar	#Sync
	! fatal: write '!' to console then spin
	setx	0xfff0021000, %l1, %l2
	mov	0x21, %l4
	stb	%l4, [%l2]
	mov	2, %l4
	stx	%l4, [%l2 + 0x20]	! PLATFORM_RESET = exit(2)
fw_bad_spin:
	ba	fw_bad_spin
	 nop

	.section .bss
	.align 16
fw_stack:
	.skip	16384
fw_stack_top:

! =====================================================================
! Hyperprivileged fast-trap table (F3).
!
! Trap-type model, bench-verified intent: ta N computes tt = 0x100+N;
! N >= 0x80 is a hyperprivileged software trap vectoring through %htba
! at HTBA + tt*0x20, so `ta 0x80` lands at HTBA + 0x180*0x20 =
! HTBA + 0x3000.  Register contract proven in the T1 RTL
! (tlu_hyperv.v:1035): trap entry INCREMENTS %gl, so the handler sees
! a fresh global-register set - %g1-%g7 are free scratch on entry and
! the guest's globals return automatically with `done`.  The %o/%l/%i
! registers are NOT switched and must be saved/restored by hand.
! =====================================================================

	! NOTE: every slot in this table must be exactly 8 instructions
	! (0x20 bytes) - the hardware vector is HTBA + tt*0x20.  The
	! original probe slot was SEVEN instructions; each slot drifted
	! 4 bytes further off the vector grid, so hypervisor trap entries
	! landed in mid-slot garbage.  Live evidence kboot30: tt=0x08
	! (instruction_access_exception) at a nop-slide pc deep inside
	! the table.  One nop fixes the alignment of the entire table.
	.macro HV_PROBE_SLOT
	rd	%pc, %l0
	ba	fw_hv_probe
	 nop
	 nop
	 nop
	 nop
	 nop
	 nop
	 nop
	.endm

	.macro HV_JUMP_SLOT target
	ba	\target
	 nop
	 nop
	 nop
	 nop
	 nop
	 nop
	 nop
	.endm

	.section .hvectors, "ax"
	.balign 32768
	.global fw_htable
fw_htable:
	! tt 0x00 .. 0x7f: probe slots (any hit is loud and fatal)
	.rept 0x80
	HV_PROBE_SLOT
	.endr
	! tt 0x80: hyperprivileged window spill, normal.  The kernel runs
	! hyperprivileged on this platform (sun4v contract), so EVERY
	! kernel window spill/fill vectors here, not into the kernel's
	! own %tba table - servicing them is a core hypervisor duty.
	! Uniform-wstate platform fact applies in the hyper table too:
	! %wstate stays 0, so only the tt 0x80/0xc0 slots are reachable.
	HV_JUMP_SLOT fw_spill_normal
	! tt 0x81 .. 0xbf: probes (unreachable with uniform wstate)
	.rept 0x3f
	HV_PROBE_SLOT
	.endr
	! tt 0xc0: hyperprivileged window fill, normal
	HV_JUMP_SLOT fw_fill_normal
	! tt 0xc1 .. 0x17f: probes
	.rept 0xbf
	HV_PROBE_SLOT
	.endr
	! tt 0x180: `ta 0x80` fast hypercall entry
	HV_JUMP_SLOT fw_hv_fast_body
	! tt 0x181 .. 0x1fe: probes
	.rept 0x7e
	HV_PROBE_SLOT
	.endr
	! tt 0x1ff: `ta 0xff` CORE hypercall group entry - same register ABI
	! as the fast group (sun4v_get_version/set_version use it) except
	! overlapping function numbers, disambiguated by the %g1 marker the
	! fast body folds into fn bit 8.
	ba	fw_hv_core_entry
	 nop
	 nop
	 nop
	 nop
	 nop
	 nop
	 nop

	.text
fw_hv_core_entry:
	mov	1, %g1
	ba	fw_hv_fast_body
	 nop

	.text
	! ------------------------------------------------ hv probe ----------
	! loud witness for unexpected hyperprivileged traps: prints "Hv"
	! plus the two hex digits of the trap type (pc/0x20 relative to the
	! table base), then requests platform reset with exit code 0x51.
fw_hv_probe:
	setx	0xfff0021000, %l1, %l2
	mov	0x48, %l3			! 'H'
	stx	%l3, [%l2]
	mov	0x76, %l3			! 'v'
	stx	%l3, [%l2]
	! tt = (pc - HTBA) >> 5: %l0 is the vector pc inside the table.
	! MUST read the live %htba, not the fw_htable symbol: after
	! fw_relocate_hv the table runs from the cacheable copy at
	! 0x8008000, and subtracting the RED-window symbol would print
	! garbage trap types exactly when the probe is needed most.
	! (%htba is 32KB-aligned by construction so its low bits are zero;
	! no masking is needed or even encodable - sparc simm13 is +-4096.)
	rdhpr	%htba, %l4
	sub	%l0, %l4, %l0
	srl	%l0, 5, %l0
	and	%l0, 0xff, %l0
	srl	%l0, 4, %l4
	setx	fw_hexdigits, %l1, %l5
	ldub	[%l5 + %l4], %l3
	stx	%l3, [%l2]
	and	%l0, 0xf, %l4
	ldub	[%l5 + %l4], %l3
	stx	%l3, [%l2]
	mov	0x51, %l3
	stx	%l3, [%l2 + 0x20]
fw_hv_probe_spin:
	ba	fw_hv_probe_spin
	 nop

	! ------------------------------------------------ hv fast body ----
	! Contract: entry globals are fresh (GL increment).  Save the shared
	! o/l/i registers the dispatch path needs, switch to the firmware
	! stack, call fw_hv_dispatch(fn=%o5, a0..a4 = guest o0..o4) which
	! returns status in %o0 and writes the secondary result to the
	! fw_hv_ret1 global.  Restore everything, place status in %o0 and
	! ret1 in %o1, return with done (resumes at tnpc = ta+4).
fw_hv_fast_body:
	! group tag: core entry set %g1=1; fold into fn bit 8 then clear
	sllx	%g1, 8, %g2
	or	%o5, %g2, %o5
	mov	0, %g1
	setx	fw_hv_save, %g1, %g2
	stx	%o2, [%g2 + 0x10]
	stx	%o3, [%g2 + 0x18]
	stx	%o4, [%g2 + 0x20]
	stx	%o5, [%g2 + 0x28]
	stx	%l0, [%g2 + 0x58]
	stx	%l1, [%g2 + 0x60]
	stx	%l2, [%g2 + 0x68]
	stx	%l3, [%g2 + 0x70]
	stx	%l4, [%g2 + 0x78]
	stx	%l5, [%g2 + 0x80]
	stx	%l6, [%g2 + 0x88]
	stx	%l7, [%g2 + 0x90]
	stx	%sp, [%g2 + 0x98]
	! the dispatch arguments: fn + a0..a4 are still live in o5,o0..o4;
	! marshal BEFORE they get clobbered by the call sequence.  NOTE:
	! hypercall inputs a0..a4 sit in o0..o4 - EVERY register must
	! rotate forward one position to the C convention (o0=fn, o1=a0,
	! o2=a1, o3=a2, o4=a3, o5=a4).  The first draft assumed o3/o4/o5
	! 'already held a2/a3/a4' and passed a1/dup-a2/garbage for
	! demap_page(4 args) and map_perm(3 args) - live evidence audit
	! before kboot24 seeding completion, caught in review.
	mov	%o2, %l2			! input a2 (reg-swap order matters)
	mov	%o3, %l3			! input a3
	mov	%o4, %l4			! input a4
	mov	%o1, %l1			! input a1
	mov	%o0, %l0			! input a0
	mov	%o5, %o0			! fn -> arg0
	mov	%l0, %o1			! a0 -> arg1
	mov	%l1, %o2			! a1 -> arg2
	mov	%l2, %o3			! a2 -> arg3
	mov	%l3, %o4			! a3 -> arg4
	mov	%l4, %o5			! a4 -> arg5
	setx	fw_stack_top, %g1, %l0
	sub	%l0, 2047, %sp
	call	fw_hv_dispatch
	 nop
	! returns: %o0 = status.  fetch ret1 before restoring registers.
	setx	fw_hv_ret1, %g1, %l0
	ldx	[%l0], %l1			! ret1 value
	mov	%o0, %l0			! status
	! restore shared state
	setx	fw_hv_save, %g1, %g2
	ldx	[%g2 + 0x98], %sp
	ldx	[%g2 + 0x68], %l2
	ldx	[%g2 + 0x70], %l3
	ldx	[%g2 + 0x78], %l4
	ldx	[%g2 + 0x80], %l5
	ldx	[%g2 + 0x88], %l6
	ldx	[%g2 + 0x90], %l7
	setx	fw_hv_ret2, %g1, %l2
	ldx	[%l2], %o2			! ret2 (C-written; default 0)
	ldx	[%g2 + 0x18], %o3
	ldx	[%g2 + 0x20], %o4
	ldx	[%g2 + 0x28], %o5
	mov	%l0, %o0			! status -> ret0
	mov	%l1, %o5			! park ret1 in o5 briefly
	ldx	[%g2 + 0x58], %l0
	ldx	[%g2 + 0x60], %l1
	mov	%o5, %o1			! ret1 -> ret1 register
	done
	 nop

	.text
	! ------------------------------------------------ window spill ----
	! Entered with %cwp already rotated into the window the faulting
	! save tried to enter - that window still holds the previous frame,
	! which is what must be spilled.  %sp here is that old frame's
	! stack pointer, and the v9 ABI reserves 16 doublewords at
	! [%sp+2047+0..0x78] exactly for this.  Shape copied from the
	! kernel's proven spill handler (winfixup.S): spill, saved, retry.
fw_spill_normal:
	stx	%l0, [%sp + 2047 + 0x00]
	stx	%l1, [%sp + 2047 + 0x08]
	stx	%l2, [%sp + 2047 + 0x10]
	stx	%l3, [%sp + 2047 + 0x18]
	stx	%l4, [%sp + 2047 + 0x20]
	stx	%l5, [%sp + 2047 + 0x28]
	stx	%l6, [%sp + 2047 + 0x30]
	stx	%l7, [%sp + 2047 + 0x38]
	stx	%i0, [%sp + 2047 + 0x40]
	stx	%i1, [%sp + 2047 + 0x48]
	stx	%i2, [%sp + 2047 + 0x50]
	stx	%i3, [%sp + 2047 + 0x58]
	stx	%i4, [%sp + 2047 + 0x60]
	stx	%i5, [%sp + 2047 + 0x68]
	stx	%i6, [%sp + 2047 + 0x70]
	stx	%i7, [%sp + 2047 + 0x78]
	saved
	 nop
	retry
	 nop

	! ------------------------------------------------ window fill ----
	! Entered with %cwp already rotated into the window being restored;
	! its content lives in the ABI spill area of the frame below, whose
	! stack pointer is the value in the FRAME's own %fp slot... the v9
	! fill protocol: the restore target frame is the new current one
	! and the spill area is at its own %sp+2047, which the ABI kept
	! intact.  Shape mirrors the kernel's fill handlers.
fw_fill_normal:
	ldx	[%sp + 2047 + 0x00], %l0
	ldx	[%sp + 2047 + 0x08], %l1
	ldx	[%sp + 2047 + 0x10], %l2
	ldx	[%sp + 2047 + 0x18], %l3
	ldx	[%sp + 2047 + 0x20], %l4
	ldx	[%sp + 2047 + 0x28], %l5
	ldx	[%sp + 2047 + 0x30], %l6
	ldx	[%sp + 2047 + 0x38], %l7
	ldx	[%sp + 2047 + 0x40], %i0
	ldx	[%sp + 2047 + 0x48], %i1
	ldx	[%sp + 2047 + 0x50], %i2
	ldx	[%sp + 2047 + 0x58], %i3
	ldx	[%sp + 2047 + 0x60], %i4
	ldx	[%sp + 2047 + 0x68], %i5
	ldx	[%sp + 2047 + 0x70], %i6
	ldx	[%sp + 2047 + 0x78], %i7
	restored
	 nop
	retry
	 nop

	.text
	! fw_boot_kernel(): hand the machine to the kernel, never to return.
	! The kernel entry contract: %o4 = cif handler, everything else its
	! own setup.  The firmware stack is left valid because the kernel
	! uses the incoming %sp for its early prom calls.
	.global fw_boot_kernel
	! fw_relocate_hv(copy_htba): after fwmain memcpy'd the service image
	! to cacheable DRAM.  Repoints %htba at the copy, patches the CIF
	! handler cell to the copy-based address, and installs LOCKED
	! 4MB identity translations covering the copy page (kernel demap-all
	! spares L=1; without them the first hypercall after MMU-enable
	! would imiss in the hypervisor's own service code).
	.global fw_relocate_hv
fw_relocate_hv:
	! %htba = copy base + 0x4000 (argument), must be 32KB-aligned
	wrhpr	%o0, %g0, %htba
	! CIF handler: fw_cif_dispatch lives at image offset
	! (fw_cif_dispatch - 0xfffff0004000); copy base = 0x8004000.
	! pa_copy_of(sym) = sym - 0xfffff0004000 + 0x8004000
	setx	fw_cif_dispatch, %g1, %l0
	setx	0xfffff0004000, %g1, %l1
	sub	%l0, %l1, %l0
	setx	0x8004000, %g1, %l1
	add	%l0, %l1, %l0
	setx	fw_cif_cached, %g1, %l2
	stx	%l0, [%l2]
	! locked identity TLB entries for the copy 4MB granule 0x8000000
	! (covers the copy body at 0x8004000..0x800c000):
	! TTE shape mirrors the RED lock (valid, 4MB, cp/cv, priv+exec+w,
	! lock bit) - cacheable bits set, which is the point of the copy.
	mov	0x30, %l3
	setx	0x0000000001800000, %l4, %l5
	stxa	%l5, [%l3] 0x50		! ITLB tag
	setx	0xe000000008000042, %l4, %l6	! TTE: valid+4M+cpcv+pew+L
	mov	8, %l0				! entry 1: indexed write VA = idx<<3
	stxa	%l6, [%l0] 0x55		! ITLB entry 1 (entry 0 = RED lock)
	setx	0x0000000001800000, %l4, %l5
	stxa	%l5, [%l3] 0x58		! DTLB tag
	mov	8, %l0
	stxa	%l6, [%l0] 0x5d		! DTLB entry 1
	membar	#Sync
	retl
	 nop

	.section .data
	.global fw_cif_cached
	! statically initialized to the RED-resident dispatcher: with copy
	! relocation deferred this IS the correct handler address, and when
	! relocation is re-enabled fw_relocate_hv overwrites the cell with
	! the copy-based address.  A zero here once meant the kernel would
	! prom-call into address 0 - caught before it cost an iteration.
fw_cif_cached:
	.xword fw_cif_dispatch
	.text

fw_boot_kernel:
	! the kernel's prom vector is the COPY-based dispatcher address
	! (fw_relocate_hv patched the cell); falling back to the RED copy
	! only matters pre-relocation, which the boot flow never does.
	setx	fw_cif_cached, %g1, %l0
	ldx	[%l0], %o4
	! sun4v handoff contract correction (round-63 head_64.S audit):
	! the kernel NEVER enables the MMU or caches itself on the sun4v
	! path - BRANCH_IF_SUN4V jumps straight from the chip-detect to
	! context setup.  Translation must be ACTIVE at kernel entry
	! with identity mappings, which is exactly what the OF seeded
	! granules + locked firmware/copy entries provide.  Without this
	! enable the kernel would execute uncached at memory speed for
	! every fetch, costing days of sim wall time, and the TSB walk
	! machinery would never engage.  LSU CR bits (lsu_dctl.v:1791):
	! b0=icache b1=dcache b2=immu b3=dmmu - enable everything.
	! Coverage at this point: kernel granule 0x400000 (entry PC +
	! all head code), RED window 4MB lock (firmware body), hv copy
	! granule lock.  The kernel maps its remaining extent through
	! the OF map path before executing beyond granule 0.
	! Context zeroing before enable: TLB tags written by the firmware
	! carry context 0, so the active primary context must BE 0 from
	! the first translated access.  Reset values are not guaranteed;
	! the kernel only writes the context registers several hundred
	! instructions into its own boot.  ASI 0x21 VA 8 = primary,
	! VA 0x10 = secondary (proven shape from mmu_ctx.s:85-88).
	mov	8, %l1
	stxa	%g0, [%l1] 0x21
	mov	0x10, %l1
	stxa	%g0, [%l1] 0x21
	membar	#Sync
	mov	0xf, %l1
	stxa	%l1, [%g0] 0x45
	membar	#Sync
	! sun4v execution-state handoff, round-63 final form: trap-state
	! composition + done.  The direct wrhpr-then-jmp sequence was
	! IMPOSSIBLE by construction (hvhandoff/hpsxor diags, live
	! evidence): dropping hpstate.PRIV kills the very next RED
	! fetch even with translation entries in place - firmware
	! memory cannot execute in guest state at all, so there is no
	! sequence of plain instructions that reaches the kernel jump.
	! The architected mechanism is what real hypervisors use:
	! compose %tstate/%htstate/%tpc/%tnpc at TL=1 and let `done`
	! atomically enter guest state AT the kernel entry PC - no
	! intermediate guest-state fetch exists to fault.
	!
	! tstate bits are WSR positions (tlu.h): bit9=IE bit10=PRIV
	! bit12=PEF, asi at [31:24], gl/ccr/cwp zero.  0x1600 + ASI_P.
	! htstate carries {IBE,RED,PRIV,TLZ} only - ENB is preserved
	! from the live hpstate across done, which is exactly the
	! design: live hpstate is 0x804 (ENB+PRIV), done restores the
	! htstate fields leaving ENB set -> guest runs ENB=1 PRIV=0.
	! PCONTRACT: t1boot_min.s T_CHANGE_HPRIV uses this exact
	! wrhpr-htstate/done shape.
	wrpr	%g0, 1, %tl
	setx	0x404000, %g1, %l0
	wrpr	%l0, 0x0, %tpc
	add	%l0, 4, %l1
	wrpr	%l1, 0x0, %tnpc
	setx	0x0000000080001600, %g1, %l2	! asi=0x80<<24 | pef|priv|ie
	wrpr	%l2, 0x0, %tstate
	wrhpr	%g0, 0x0, %htstate	! guest: no priv, no red, no tlz
	mov	0x16, %l1
	wrpr	%l1, 0x0, %pstate	! irrelevant after done, harmless now
	membar	#Sync
	done
	 nop
	! never reached: done resumes at the kernel entry as guest
	.text
	! fw_hvcall(fn, a0..a4): C-callable hypercall trampoline.
	! Incoming C ABI: o0=fn o1=a0 o2=a1 o3=a2 o4=a3 o5=a4.
	! Hypercall ABI: o5=fn, o0..o4=args.  Marshal then ta 0x80.
	.global fw_hvcall
fw_hvcall:
	mov	%o0, %g1			! fn (entry globals are the guest's - this is
	mov	%o1, %o0			! a0	  a NORMAL call, not a trap; g1 is a
	mov	%o5, %g2			! save a4	  scratch risk documented in F3)
	mov	%o2, %o1			! a1
	mov	%o3, %o2			! a2
	mov	%o4, %o3			! a3
	mov	%g2, %o4			! a4
	mov	%g1, %o5			! fn
	ta	0x80
	setx	fw_last_hvret1, %g1, %g2
	stx	%o1, [%g2]
	retl
	 nop

	! ------------------------------------------------ phys access -----
	! ASI 0x14 (ASI_PHYS_USE_EC) primitives: translation-bypassing
	! physical memory access, proven on T1 in mmu_ctx.s:330-331 and
	! mmu_ra.s:15.  These are the ONLY correct way for the firmware to
	! touch guest memory: hypercall/CIF arguments carry REAL addresses,
	! and by the time they are used the kernel's own MMU context is
	! active, so virtual access through the firmware's context either
	! misses or aliases.  Widths follow the SPARCv9 alternate-space
	! load/store forms; access is big-endian, matching guest memory.
	.text
	.global fw_phys_ld1
fw_phys_ld1:
	retl
	 lduba	[%o0] 0x14, %o0
	.global fw_phys_ld4
fw_phys_ld4:
	retl
	 lduwa	[%o0] 0x14, %o0
	.global fw_phys_ld8
fw_phys_ld8:
	retl
	 ldxa	[%o0] 0x14, %o0
	.global fw_phys_st1
fw_phys_st1:
	stba	%o1, [%o0] 0x14
	retl
	 nop
	.global fw_phys_st4
fw_phys_st4:
	sta	%o1, [%o0] 0x14
	retl
	 nop
	.global fw_phys_st8
fw_phys_st8:
	stxa	%o1, [%o0] 0x14
	retl
	 nop

	.section .data
fw_hexdigits:
	.ascii	"0123456789abcdef"
	.align 8
	.global fw_hv_ret1
fw_hv_ret1:
	.xword 0
	.global fw_last_hvret1
fw_last_hvret1:
	.xword 0

	.section .bss
	.balign 16
fw_hv_save:
	.skip	176
