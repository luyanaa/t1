# Post-roadmap-D program (from the R14 closeout review)

Recorded verbatim-in-substance from the review of the R6-R14 campaign.
Items are executed one per round, in house style: one focused commit,
evidence-pinned before/after, frozen lanes revalidated when shared
sources change.  Status column updated as items close.

Legend: [ ] open  [~] in progress  [x] closed (commit referenced)

## 3. Bugs confirmable from source (P0)

### [x] P0-1: protocol responder core1 ST_ACK missing CPUID (closed this commit; validation green both modes, see DIAG_STATUS post-D P0-1)
R14 fixed the legacy responder (q_push2 stamps pkt[120:118]), but
tb_lsu_protocol.v build_resp (STORE_RQ/STQ_RQ, ~lines 150-201) still
leaves the packet CPUID zero.  lsu_qctl2.v:2110 requires
const_cpuid == cpx cpuid for cpx_local_st_ack_type.  CORRECTION of the
original review framing: the mismatched ack is NOT silently dropped and
the store does NOT wedge - DFQ admission is ungated (lsu_qctl2.v:1426)
and STB retirement is cpuid-independent (lsu_stb_ctl.v:446-455); the
cpuid gate only feeds the early-issue ordering optimization
(cpx_st_ack_tid -> stb_state_ack, lsu_stb_ctl.v:947).  Defect is real
but narrow.
- fix (DONE): stamp PCX_CP into the ST_ACK in build_resp; data packets
  overwrite it, correct by construction since CPX[127:0] is the data
  frame and the echo physically survives only on non-data responses.
- unit tests (DONE): tb_proto_unit cpuid matrix RED-before/PASS-after;
  new tb_proto_dual.v 16-entry interleaved cpuid 0/1 matrix PASS.
- system test st_xcore.s (DONE, acceptance): cacheable store bursts +
  membar + load-back compare on BOTH cores, disjoint bit-39-clear DRAM
  lines, caches enabled.
- system test mmio_xcore.s (DONE, first real IOB traffic in port
  history): exposed a PRE-EXISTING sim-only pathology in the io-ack
  IFU forwarding path, decoupled as P0-1b below.  The bw_r_rf32x152b
  collision artifact found en route (read/write same-address collision
  drove 152'hx instead of old data) is fixed per the R7 bw_r_rf32x108
  precedent - correct per se, honestly documented as NOT the flood
  mechanism.
- STB-empty drain check added to cmp_top_env.v (STB RESIDUE in the red
  pattern).
- legacy responder fabricates io-store acks with the same zero payload
  (boot_store_ack), faithful to silicon (c2i_sdp.v:138-152), so P0-1b
  reproduces in both responder modes.

### [x] P0-1b: io-store-ack IFU forwarding flood (pre-existing, sim-only) - CLOSED
Root cause found and fixed (full evidence chain in DIAG_STATUS post-D
P0-1b; probe artifacts in /tmp/opencode/r15/):
- The X carrier is NOT the forwarded store-ack.  Exactly one X-write
  enters the DFQ per run (DFQW writer trap): an io-routed IFILL_RET
  whose payload upper bits are X because the bench memory arrays
  (boot_mem_low/red) are sparse - idle-thread io-ifetch streams walk
  off image-defined regions and an uninitialized verilog array returns
  X where silicon memory is physically defined.  The X-payload entry
  carries inv-carrying decode bit 151 SET; invctl's inv-vector decodes
  read replicated low packet bits, the invalidate chain goes X at the
  capture edge (XCV trap t=9609000, oracle-designed negedge sampler),
  and the self-sustaining ifq cancer loop wedges all PCX traffic -
  the L2_DATA_ERR flood is downstream fallout.
- Fix (sim-only, silicon-exact): zero-fill boot_mem_low/red before
  the sparse image load (cmp_top_env.v boot_image_init) - silicon
  memory is never X.  Post-fix the reproducer runs past the invariant
  death point (t=12.7M vs 9.609M) with zero L2_DATA_ERR, zero XCV
  traps, full io traffic on both cores.
- bw_r_rf32x152b collision bypass corrected per oracle review:
  new-data bypass (lookahead pointer reads exactly the entry being
  written, lsu_qctl2.v:1765-1767); documented as NOT the mechanism.
- RESIDUAL closed inside P0-2 (see below): it was a diag address-map
  bug, not silicon and not the responder - the worker burst area at
  red 0x2000 overlapped the ta 0x00 trap vector itself.

### [x] P0-2: MMIO shadow subword store semantics + io-path residual - CLOSED
Two defects, one investigation (DIAG_STATUS post-D P0-2 has the full
evidence chain):
- RESIDUAL root-caused (oracle escalation, quantitative timing split):
  mmio_xcore's burst areas at red 0x2000/0x2100 collided with the
  software trap vectors - 0x2000 IS the ta 0x00 (tt 0x100) slot.  The
  first worker store (t=9409500) overwrote the vector; threads that
  trapped before it PASSed (tid1/2), after it FAILed (tid3/5/6/7).
  The corrupted vector decodes to ld [%g0],%g0 -> dmmu_miss tt0x68 at
  TL1 -> 0x4d00 -> gap word 0x00000000 is ILLEGAL instruction (NOT a
  nop - corrects the earlier nop-slide assumption) -> tt0x10 loop at
  0x4200 -> TL increments to MAXTL-1 -> trap_to_redmode forces tt5
  through RSTVADDR (not TBA) -> red 0xa0 = SLOT_BAD -> proc_bad_trap.
  tt5 is the synchronous RED-state exception; no interrupt anywhere.
  Fixed by relocating the bursts to red 0x8000/0x9000 (the only band
  free of vectors/boot/.text/.iodata).  mmio_xcore now PASSes 8/8.
- mmio_shadow_write size-aware byte merge implemented: PCX size field,
  semantics copied exactly from the proven scb_record (LSU subword
  lane replication, big-endian byte lanes, boundary-crossing bytes
  dropped).  Acceptance diag mmio_sub.s (stb/sth/st patterns over
  fill, exact expected merged values, both cores) PASSes 8/8 in both
  proto and legacy; permanent regress-mmio-sub lanes added.
- boot_mem_red index widened pa[16:3] -> pa[21:3]: the 14-bit index
  wrapped every 64KB so .tstatus (red 0x20000) aliased trap-vector
  slot tt0 (verified: the image's trailing zero word overwrote the
  tt0 SLOT_BAD at load time).  Mirrored in tb_lsu_protocol.v.  Red
  offsets beyond the 4MB page still wrap - documented in-file.
- boot-image-overwrite tripwire added to mmio_shadow_write: runtime
  stores into red 0x0-0x7fff / 0x10000-0x17fff print a loud ERROR
  (non-fatal - device memory is writable; the print exists so the
  next address-map mistake is caught at the first store).
- t1boot_min.s comment corrected (comment-only): the reset fetch at
  0x20 is reset ttype 1 (tlu_tcl.v:3418-3422), not an IFU slot quirk.
- deferred (documented in DIAG_STATUS): TL>0 vector space
  (red 0x4000-0x7fff) is unpopulated in the shim - a trap taken at
  TL>0 vectors into boot/gap memory.  Robustness candidate, not
  needed by any current diag.

### [x] P0-3: legacy FIFO overflow is a mandatory regression failure - CLOSED
q_push2 printed a bare ERROR line that no regression gate matched.
- detection wired: the overflow line is now in CMP_ERR_RE and
  CMP_ERR_RE_NEG, so any lane that overflows is red even when the
  diag verdict itself reads PASS.  The line now also prints the
  active limit (grep string unchanged).
- +legacy_fifo_limit=N test hook (cmp_top_env.v q_limit, clamped to
  1..32, default 32 = physical ring depth): lets the regression
  prove detection end-to-end without needing genuinely pathological
  traffic.  Documented in-file as test-only; never changes the ring
  or drain mechanics.
- negative meta-lane regress-overflow-negative: forces an overflow
  on ordinary st_xcore legacy traffic with limit=2; the inner
  cmp-diag MUST fail and the log MUST carry the detection line,
  otherwise the lane itself is red.  This is the end-to-end proof
  that overflow can never again pass silently.
- design choice (documented): failure is delivered through the
  bench-error grep like the DRAIN TIMEOUT precedent, NOT by feeding
  fail_code - overflow is a bench-integrity violation, and faking a
  per-thread verdict would corrupt the negative lanes' semantics
  (cmp-diag-neg greps for a DIAG FAIL verdict as the GOOD outcome).
- longer term (user direction): stop maintaining the legacy responder
  as a second transport - both responders already use the real CCX
  arbiter post-R13; share one credit/FIFO engine, keep separate
  memory/device backends only

### [x] P0-4: MMU implicit-net fixed in RTL - CLOSED
lsu.v used lsu_dtlb_cam_real_e at module scope while it was only
driven inside a generate scope and never declared - an elaboration
portability bug (VCS connects the implicit net across scopes, Icarus
leaves the module-scope consumer at z, x-poisoning cam_data[14:13]
and every DTLB compare).
- declared `wire lsu_dtlb_cam_real_e;` at module scope in lsu.v with
  the portability rationale in-file; bench force bridge (sparc0 +
  sparc1 twins) deleted from cmp_top_env.v.
- three-elaborator battery green pre-chain: yosys, verilator smoke
  (genuine rebuild), icarus c2.
- user direction overrides the "frozen silicon RTL" rule for this
  class - original RTL stays the golden reference, the modernized
  branch fixes portability bugs.

### [x] P0-5: drain detector is now a real full-system quiescence detector - CLOSED
Pre-P0-5 coverage was PCX bus/grant, writeback commit event, the
bench responders and partial L2 ST_ACK activity - a transaction
ACKed but wedged inside the L2, the CCX or the core was invisible.
Instrument-first methodology: the +scb_census probe ran BEFORE any
wiring and every candidate signal was verified to genuinely quiesce
in healthy lanes (one false negative caught and corrected by
construction - see DIAG_STATUS).  Now conjuncted into sys_quiet:
- all four sctag partitions (both cores reach every partition
  through the CCX): miss-buffer count+valids, fill-buffer count,
  writeback count + rdmat write buffer, output-queue count + the
  eight CPX xbar source counters, PCX input-queue count.
- the dram_l2mem engines (the real memory controller in this
  RTL_L2MEM_DRAM build): read-queue count, fill engine active,
  writeback busy, all four channels.
- core state both cores: DFQ entry-exists + bypass valid (loads in
  flight), STB empty, IFU MIL valid (I-fills in flight), LMQ slots.
- CCX PCX destination FIFOs (post-grant in-flight state the bus
  never shows).  CPX itself has no occupancy state in the CCX
  (combinational after grant) - covered from the producer side by
  the xbar counters.
- direction from the original item honored without touching frozen
  silicon RTL: the idle/pending state already exists inside the RTL
  modules - the bench now observes it instead of inferring
  completion from bus activity.  AXI outstanding remains future
  scope (no AXI in this design).
- +scb_census retained permanently: prints the full idle vector at
  drain and, on the DRAIN TIMEOUT path, names the deep structure
  that was still occupied.
## 4. Observed but unfixed architectural issues

### [x] 4.1 atomic CAS may deadlock under miss-buffer saturation - REFUTED: CTU warm-reset artifact (closed in post-D arch 4.1)
The wedge was never atomic- or sctag-related.  Exact microstate
captured: the CTU ctrl FSM reaches IDLE for the first time only after
the boot EFC_RD countdown (8000 jbus cycles, ~36.5us of sim time);
the IDLE exit condition samples ctrl's j_rst_l STUCK LOW in steady
state (jbusr pad-input corruption in this bench family) and re-fires
the entire warm-reset sequence, which stalls in DIS_CLK on the
force-clocked bench and kills the chip permanently.  Every long-
running diag wedges at the same fixed sim time; the R8 "16-alias /
membar / 13-alias" evidence was confounded by diag completion time.
Control experiment (identical pressure, no CASXA) wedges identically
pre-fix and passes post-fix; both reproducers now PASS through the
artifact point.  Repair: cmp_top_env.v forces io_j_rst_l to track the
bench pin after boot deassertion.  Open bench-fidelity leftover:
why the pad input cell corrupts io_j_rst_l in steady state is not
leaf-root-caused.  See DIAG_STATUS.md post-D arch 4.1.
- REJECTED work items (evidence says moot): tb_sctag_atomic_pressure
  occupancy sweep, atomic pair reservation, any SCTAG rewrite.

### [x] 4.2 back-to-back L2 CSR ldxa - REFUTED, consumption proven healthy
VERDICT (post-D round, DIAG_STATUS "post-D arch 4.2" section):
no serialization defect exists.  The wedge reproduces in the exact
R14 vehicle (ras_4bank.s) but the LSU-internal probe proves BOTH CSR
returns arrive AND complete architecturally (cmplt strobes, identical
headers).  Single-variable causality test ras_4bank_noop (same reads,
X-laden data never operated on) PASSES in the same vehicle.  The
wedge is sim-only X-poisoning from operating on X-laden ESR data
(sticky-bit latching of transient X in the error-recording datapath);
silicon bits are never X.  R14's "return never consumed" and the
ldbyp-residue theory are refuted with evidence; the inherited
"padding does not help" claim was never experimentally established.
Deliverables: csr_ldxa_seq.s (standalone, green proto+legacy, phases
A same-CSR twice / B bank0->bank1 / C EE write+double readback /
D cacheable-ops padding / E membar padding), the csr_seq_* context
ladder, ras_4bank.s (positive control), ras_4bank_noop.s (causality).
Firmware may rely on back-to-back CSR reads; no RTL change.

### [x] 4.3 RAS acceptance gaps remaining after R14 - closed (DIAG_STATUS arch-4.3)
Root cause of the X-laden ESR content proven end to end: reset-window
detector transients seal into the sticky ESR recurrence (sim analog of
silicon power-up randomness); production firmware practice is W1C-clear
at boot (err_dram_ld_dacc_in.s:115), now implemented in ras_ceue.
Decisive experiment ras_4bank_clr PASSES: wedge dead under the exact
and/or consumption that killed ras_4bank, all four banks' raw ESRs
clean and architecturally meaningful (bank0 MEC|DAC|VEC, bank1
MEU|DAU|VEU matching legacy silicon truth incl. wont-fix bug 5513,
bank2/3 zero).  Closed items: core ESR exact semantics (exactly
0x30000000 - "l2ce's are not logged in sparc"), both ras_ceue internal
validation gaps, multi-bank ESR read with per-bank validation in
ras_ceue, UE dual-delivery (architecturally correct per T1 Supplement
12.8.3.1 fill-first rule + Sun arch diag expectations), poison
propagation (implemented by design - poison IS the ECC/parity
encoding, closed loop DRAM<->L2<->L1, no dedicated marker; isolation
delegated to software), ECC scrub (closed as bench limitation -
dram_l2mem has no scrub engine; L2 scrub untestable at diag
timescales).  Open precision items documented: MEC=1 vs post-ECO-6668
SEC-only expectation; syndrome reads zero (both deliberately excluded
from validation, not blocking).

## 5. Per-module validation gaps

### [x] 5.1 MMU beyond basic translation - CLOSED in six rounds
Round 1 closed (DIAG_STATUS 5.1-r1): write protection (tt 0x6c,
suppression, done-skip resumption, W=1 control), NFO (tt 0x30 both
directions, NF-ASI escape), privilege (P-bit tt 0x30, P=0 control,
ASI 0x5x tt 0x37) - all green proto+legacy, in regress-memif(-legacy).
Round 2 closed (5.1-r2): the fast_dmmu_miss wedge root-caused -
trap-entry alternate-global-bank swap + uninitialized behavioral IRF
banks means ANY global-register read-before-write inside a trap
handler freezes the thread through the IRF ECC path (X-latched
wm_other).  Handler rules of record in DIAG_STATUS.  probej = minimal
green fill-and-retry witness.
Round 3 closed (5.1-r3): 64K span + boundary miss, V=0 never-hits,
heal-by-rewrite (mmu_pagesz green both modes); 3-context same-VA
isolation, context-switch resolution, demap-by-page/-context
selectivity, demap-all (mmu_ctx green both modes) - wired into
regress-memif(-legacy).
Round 4 closed (5.1-r4): cross-core TLB shootdown software
sequence green end to end in BOTH modes (mmu_shoot 8-thread;
regress-shoot / regress-shoot-legacy targets added).
Round 5 closed (5.1-r5): the mmu_smt "contention re-miss"
root-caused as a two-stage DIAG ARTIFACT (scratch-fill data
mismatch cascade through the demapped control plane), never an RTL
effect - mmu_smt green 4-thread with the architecturally faithful
original-translation fill, wired into regress-memif(-legacy);
fill-under-contention proven exact (count==1) at every density
(mmu_smtmiss h/p/q); mmu_pgszill green both modes - illegal sizes
{010,100,110,111} trap tt 0x30 exactly, 256M is NOT broken-by-
omission (hits across the span, exact PA formation); mmu_lock
green both modes - demap-all respects L, page demaps do not.
Corrected scope from RTL recon: 512K is ILLEGAL in this RTL
(lsu_excpctl.v:884-892) and 256M is broken-by-omission - test as
unsupported, not as valid sizes; no hardware TSB walker exists (TSB
ASIs are pointer registers only) so "TSB refill acceleration" is not
a hardware-testable item; all-locked replacement exception is not
implemented - locked-entry item = survives-replacement/demap-all.
Round 6 closed (5.1-r6): sun4v real-address semantics green both
modes (mmu_ra: virtual/bypass/real-translated selection exact,
TTE-driven RA->PA formation, exactly-one real miss tt 0x3f);
partition-id proven ENFORCED (mmu_pid positive proof, round 6
in DIAG_STATUS: same-VA entries at pid 1/2 map to distinct PAs and
hit independently, pid 3 misses exactly once; the earlier tt-0x5
storms were red-mode cascades, not decode failure.  Structural
consequence of record: with IM=1 no code can execute at pid!=0).
NOTE: an earlier draft of this line claimed UNSUPPORTED - wrong,
corrected 2026-12-22 per review.
Overlapping translations forbidden in the behavioral TLB (multi-
hit X-poisons hitting entries, bw_r_tlb.v:1446-1455) - design rule
of record.  5.1 CLOSED.

### [x] 5.2 SMP beyond coherence smoke - CLOSED (rounds 7-8)
R11 P1/P2/P3 enabled L1 caches but real coherence traffic still comes
from two active threads.  Needed: L2-eviction L1 back-invalidation,
two cores writing the same line, 16B-subline false sharing, 8-thread
concurrent CAS/load/store/IPI, I$ invalidate+refill concurrency,
4-bank directory replacement pressure.  Back-invalidation is critical
for future L2 geometry changes.
RTL recon (dec 19, explorer, exact citations in head.md): the
machinery is RICHER than this item assumed - store acks already
multicast ST_ACK invalidations to directory-sharer cores
(sctag_tagctl.v:1621-1625, lsu_qctl2.v:1248-1269 clears DVA;
sparc_ifu_invctl.v:474-478 clears ICV), so two-cores-same-line
traffic exercises real back-invalidation EVERY store.  L2 eviction
-> CPX EVICT_REQ to directory sharers (sctag_oqctl.v:444-525).
Cross-I/D invalidation exists both directions (LOAD_RET CPX_WYVLD
invalidates I$; IFILL CPX_WYVLD invalidates D$).  No MESI: L1 D$ is
write-through, dirty state lives only in L2 VUAD; no software
cache-invalidate PCX type exists; directory is per-core/per-way CAM
32-panel, directed not broadcast.  Rescoped targets: (a) store-ack
directed invalidation correctness (dir vector hits only sharers),
(b) L2-eviction EVICT_REQ sharer invalidation under replacement
pressure, (c) cross-I/D invalidation both directions, (d) false
sharing at 16B subline granularity, (e) 8-thread CAS/atomic storm.
Round-7 progress (dec 19, exact evidence in DIAG_STATUS.md round 7):
(a) CLOSED via smp_stinv (DVA) + smp_invgran (victim-exact in both
modes); (c) CLOSED via smp_crossmod (ST_ACK ICV invalidation, cross-
modifying code visible without any flush); (b) CLOSED via
smp_evictinv (EVICT_REQ rt=3 to sharer, victim refill non-vacuous);
plus write-write serialization proven converged via smp_wrwr.
Round-8 progress (dec 19): (d) CLOSED via smp_fshare, (e) CLOSED
via smp_casx (first cross-core concurrent atomics, exact count);
5.2 CLOSED with two residual breadth items recorded in DIAG_STATUS
round 8 (4-bank simultaneous directory pressure, storm-time IPI).
Regression lanes: regress-smp52/-legacy + regress-smp53/-legacy.

### [x] 5.3 memory ordering needs stronger stimulus - CLOSED (round 8)
R9 honest negative: removing MEMBAR still passes - the TSO store-
buffer bypass window is never actually opened.
- dual-core store buffering litmus: core0 ST X;MEMBAR;LD Y / core1
  ST Y;MEMBAR;LD X - with fence r0=r1=0 forbidden
- vary banks, backend latency, writeback pressure
- prove MEMBAR drain conditions via transaction assertions or
  mutation tests rather than requiring observable relaxed outcomes
RESOLUTION (dec 19, exact evidence in DIAG_STATUS round 8): the
relaxed outcome is architecturally impossible in this design -
latency symmetry (store drain and load traversal share the
interconnect) plus program-order store issue means no first load
can ever beat the peer's store to the L2, at any phase, with or
without writeback pressure.  Proven by the deterministic phase-
swept litmus pair (smp_tso / smp_tso_nomembar): lead-zero direction
flips exactly as designed across iterations yet the twins are
bit-identical everywhere.  MEMBAR #StoreLoad is a no-op for the
ST/LD pattern BY CONSTRUCTION, not by test weakness.  The litmus
pair stays in regression as an ordering sentinel.

### [x] 5.4 FPU on the real CMP path — CLOSED round 9, with one OPEN concurrency anomaly
R4/R5 signoff used the stripped tb_diag.v environment, not
core->PCX->CCX->shared FPU->CPX->FRF.  Port the FP tests to the real
CMP environment: dual-core shared FPU, FP+integer memory traffic
concurrency, long division latency, NaN/Inf/subnormal, rounding
modes, FSR and FP exceptions.  Prerequisite for any T2-style FPU
clustering.

Round 9: fp_cmp (exact arithmetic, rounding modes discriminated on
both pipes, NaN/Inf/divide-by-zero with FSR aexc flags, unordered
fcmpd, 16-deep dependent divide chain) green BOTH modes; fp_smp_solo
(thread-0 battery incl. subnormals and FP+integer memory traffic)
green BOTH modes; regress-fp54/-legacy wired.  The 8-thread shared-
FPU concurrency battery fp_smp fails DETERMINISTICALLY in the FPU
result path (memory-free verification variant fails identically;
proto mode loses forward progress entirely) - recorded as an OPEN
correctness anomaly in DIAG_STATUS round 9 with the full evidence
matrix.  Round 11 root-cause progress: H1 (stale FP_RET acceptance)
and H2 (input beat-pair corruption) REFUTED by census instrumentation
(zero drops/kills/thread-mismatches/pairing violations in failing
runs); the int_smp exact integer mirror of fp_smp_pure PASSES on the
same dual-core 8-thread concurrency while the FP version fails, so FP
pipeline involvement is load-bearing; leading remaining hypothesis is
H3, the port-modified bw_r_rf16x160 FRF collision semantics.  The
anomaly gates T2-style FPU clustering work but not the 5.4 signoff
scope, which is CLOSED.

## 6. Generator issues

### [x] 6.1 parameter legality incomplete — CLOSED round 10
CORES is not range-checked the way SMT/FPU are (CORES=4 silently
generates a single-core system).  Support matrix: CORES 1/2,
SMT 1/2/4, FPU 0/1, L2 banks fixed 4 for now.  Every combination
should emit a configuration manifest and verify actual elaborated
instance counts, not just trust Makefile parameters.  Note SMT=2 is
a thread-disable configuration of the SMT4 datapath, not a real
SMT2 area optimization.

Round 10: CORES range check ($(error) for anything but 1/2, verified
CORES=4 aborts at parse); the vvp rule runs check_elab.py on every
compile - the actual elaborated sparc/fpu/sctag instance counts in
the netlist are verified against the request and written to
build/<id>/config_manifest.txt, so a mis-keyed or stale netlist
fails the build instead of simulating the wrong machine.  The audit
immediately caught a real defect of record: the SMT=1 column of the
support matrix NEVER COMPILED - every bench XMR into the LSU named
the multi-thread generate scopes (g_b2_n/g_b4_n/g_qctl_smtn), which
do not exist under SPARC_SMT==1.  Fixed with config-keyed scope
macros (LSUX_B2/LSUX_B4/LSUX_QCTL) in cmp_top_env.v; all 12 matrix
cells now elaborate green (regress-generator, round 10).

### [x] 6.2 regression entry points don't cover completed work — CLOSED round 10
regress-modern lacks smp/intr/ipi/ras; regress-system exits 1;
regress-axi unimplemented.  Reorganize into layered profiles:
regress-unit (ECC/L2MEM/IOB/FPU/FIFO), regress-core (ISA/LSU/trap/
FPU), regress-memory (IFILL/eviction/atomics/ordering), regress-mmu,
regress-smp, regress-system (MMU+SMP+interrupt+RAS), regress-axi,
regress-generator (config matrix/elaboration/synthesis),
regress-legacy.  Three layers (unit / directed integration / full)
to cut per-change cost.

Round 10: layered profiles wired entirely from existing lanes -
regress-unit (fpu+l2mem+proto+dimm), regress-mmu/-legacy (shoot),
regress-smp/-legacy (xcore lane renamed regress-smp-xcore[/-legacy]
plus the 5.2/5.3 batteries), regress-system/-legacy (mmu+smp+ipi+
intr+ras+fp54, no longer exit-1), regress-generator (12-cell
config matrix via scripts/gen_matrix.sh).
regress-modern/regress-all kept as-is for the pre-6.2 baselines;
the layered profiles are additive, no lane semantics changed.

Round 15: regress-axi wired (was honestly exit-1).  Log paths are
now variable-driven - REGRESS_C1/REGRESS_C2 default to the old
$(BUILD)/regress / $(SMPBUILD)/regress so no existing lane or
consumer changes; regress-axi/-legacy recursively invoke
regress-system/-legacy with AXI_DRAM=1 and REGRESS_C* pointed at
segregated regress-axi/ directories so default-memory regression
logs are never clobbered.  Validated green 32/32 logs both modes
(see DIAG_STATUS.md round 15).  Note: the proto and legacy sweeps
must not run concurrently - two sweeps in flight over-subscribe
the vvp instances and the slower (protocol-monitor) lane starved
past the shell timeout; serial execution passes comfortably.

Round 16: AXI_DRAM default flipped to 1 (7.1 closeout).  Consequence
for the regression layout: regress-system now runs the AXI backend
by default, so regress-axi is the SAME sweep explicitly pinned
(kept as the immune-to-future-default-changes spelling); the old
line-model backend remains available by passing AXI_DRAM=0 to any
lane or sweep.  Bare-default-path verified on smp_xcore (round 16).

## 7. Largest project gap: synthesizable uncore

### [x] 7.1 memory adapter / AXI4 master (CLOSED round 16. round 12: unit-validated; round 13: integrated, SECDED canonical-fixed, fp_smp reproduced bit-exact; round 14: validation sweep green all lanes both modes incl. ras_ceue, tt-0x78 divergence proven a fill-latency race not an adapter defect; round 15: regress-axi wired and green 32/32 both modes; round 16: AXI_DRAM default flipped to 1 - the synthesizable backend is now the default memory, old line model stays selectable via AXI_DRAM=0; streaming-emission variant evaluated and DECLINED with analysis, see DIAG_STATUS round 16)
dram_l2mem.v (fixed RAM window, simulation arrays, backdoor tasks,
write timeout, dummy fills, ECC injection) is a functional reference,
not the final memory controller.  Target architecture: per-bank
adapter -> line transaction fabric (FBID, RAW/WAW, arbitration,
error) -> AXI4 master (synthesizable) -> AXI SRAM / DDR.  v1 scope:
40-bit PA, 128-bit AXI data, 64B line, 4-beat INCR burst, one dirty
write slot per bank.  Hard requirements: no dirty-data loss after
WR_ACK, correct same-address RAW/WAW, write data retained until
BRESP, RRESP/BRESP errors must not masquerade as success, no fixed
32-cycle writeback timeout, exactly-once completion per accepted
FBID, no deadlock under AXI stall for CAS/MMU/coherence paths.

### [-] 7.2 reset & SRAM/CAM generators (SRAM/CAM conversion COMPLETE round 23: all 19 in-scope types converted to t1mem_*_core logical primitives, 367 c2 instances, every pass unit-golden-exact + seven-lane integration-identical vs frozen round-15 references - see DIAG_STATUS rounds 18-23 and tb/t1mem/COLLISION_TRUTH.md; t1_cache_init scrub COMPLETE rounds 24-26 incl. four-combination acceptance matrix; t1_reset_ctl + init_done barrier COMPLETE rounds 27+28 fused - synthesizable controller, no-initial boot, dead-clock hold proven. P1 remainder: scan/BIST guard matrix, class-(a) control-flop conversion, iop_fpga port tie-off)
   [POST-R32 RESET-SCOPE CORRECTION (user review 2026-12-28): only the
   cache-metadata scrub/init_done-barrier subproject is CLOSED.  Whole-
   ASIC reset strategy is NOT complete: t1_soc_top still ties
   ctl_init_done=1; class-(a) original control-register reset conversion
   is incomplete; R32 soc-sim still defines RTL_FF_POR_INIT; scan/BIST
   ownership and the full DFT reset matrix are pending.  Do not cite this
   item as whole-chip ASIC reset signoff.]
The initialization problems found across MMU/SMP/interrupt/RAS are
currently bridged by bench init/force/tie-off/diag-software
workarounds: I$ valid X, D$ valid X, CTU clock/reset forces, cluster
clock enable force, TICK counter X (diag-initialized), UCB undriven
tie-offs, DTLB implicit net (P0-4), L2 error-recording X (masked
fields), SRAM pipeline/output init fixes.  These are bring-up aids,
not an ASIC reset strategy.
- build t1_reset_ctl + t1_cache_init: reset only control state;
  initialize/scrub valid, dirty, directory, TLB state; do NOT reset
  cache data SRAMs wholesale
- abstract Sun SRAM/CAM modules by logical type: L1/L2 data SRAM,
  tag SRAM, valid/dirty arrays, TLB CAM, integer/FP RF, directory -
  with FPGA (BRAM/LUTRAM/FF) and ASIC (SRAM macro/RF/CAM) targets.
  This stage determines the generator's PPA ceiling.

### [-] 7.3 post-review correction program (user review 2026-12-22, integrated verbatim - these items GOVERN the next rounds)

Review verdicts adopted as binding corrections:

A. AXI backend (7.1 addenda - NOT production-ready yet):
   1. BRESP error handling is observability, not disposal: sticky
      wr_err + slot release can lose the only dirty copy after WR_ACK.
      Required architectural choice: bounded retry (recoverable) vs
      machine-check/fatal (unrecoverable); forbidden to leave errors
      in internal sticky bits while the system runs unaware.
   2. SoC export: dram_axi.v embeds axi_sram_model internally - the
      sim model must be separated from the synthesizable boundary.
      Target shape: t1_soc_top { t1_cmp, t1_reset_ctl, t1_iob,
      t1_axi_mem { AXI4 master ports, ECC backend policy } } - note
      ordinary DDR controllers do not carry the ECC RUSER/WUSER
      semantics the current model relies on.
   3. 32/32 regression != memory paths verified: writeback counts are
      ZERO in the system regression (working sets cache-resident).
      Dirty eviction / writeback pressure / AXI stall are separate
      signoff items: mem_evict, multi-bank dirty eviction, random AXI
      backpressure, RAW/WAR/WAW cross pressure, multi-RID interleave,
      BRESP error injection.
   [round 30 CLOSED items 1-3: A.1 bounded retry (RETRY_BOUND=4) then
   fatal wedge - the only honest disposal given T1's dead UCB, absent
   machine-check CSR and 12-cycle post-wr_ack WBB release; A.2 NEW
   t1_axi_mem liftable export boundary (m0_/m1_ AXI4 master ports +
   per-channel error interface, ECC sideband backend policy contract
   written in the header), module dram reduced to sim-adjacent bench
   glue by necessity (its port list is frozen by iop.v); A.3 oracle-
   checked unit stress (RAW/WAR/WAW, interleave, injection, negative
   control live) + system lanes (multi-bank dirty eviction PASS
   proto+legacy all four channels, backpressure PASS, retry recovery
   non-vacuous MEMRETRY count=2, permanent-error fatal wedge no-DIAG-
   PASS).  Read-error injection at system level documented as an
   honest limitation - no trap-enable vehicle exists.]

B. SRAM generator truth-in-labeling: what rounds 18-23 delivered is
   logical primitive extraction, NOT a synthesizable hardware
   contract.  Per-type hard problems of record: L1 D$ dual-edge
   access + collision; L1 I$ array organization + multi-port read;
   L2 data banked arrays + word mask + dual-way write; L2 tag CAM
   compare + collision semantics; TLB CAM+RAM+replacement state;
   directory CAM + precise invalidation; IRF 3R2W + windowing +
   cross-cycle save/restore; FRF dual-half write + port conflict.
   dcd collision outcome depends on Icarus process ordering of the
   two negedge blocks - fine for baseline validation, NOT a hardware
   contract.  Next step: collision-reachability analysis per type -
   guarantee old-data, guarantee new-data, or prove controller-side
   collision impossibility.
   [round 29 CLOSED this item: analysis in port/COLLISION_REACHABILITY.md
   (verdict per type with controller-side evidence; exactly one type
   requires NEW data, three tolerate OLD via external bypass, rest
   unreachable/masked; two UNPROVEN residues carried: rf32x80 TSA/scpd,
   idct SPU-MAMEM), implementation + proof in port/FPGA_MEM_MAP.md -
   the dcd process-order alternation is unreachable in operation
   (memref_e complementarity), closing the flagged non-contract.]

C. Reset infrastructure P0s (govern rounds 27-28):
   1. Scrub FSM itself depends on initial blocks (bootstrapping
      problem - acceptable for FPGA config-init, NOT for generic
      ASIC).  Round 27: unified t1_reset_ctl provides controller reset
      + scrub_start; no standalone initial-dependent scrub start.
   2. No hardware dependency between scrub_done and system reset
      release.  Required boot order: raw POR -> cluster clocks on ->
      control-state init -> parallel scrub L1-valid + L2-VUAD -> all
      init_done synchronized -> release CCX/L2/CPU functional reset ->
      boot ROM.  A dead clock domain must HOLD the system in reset,
      never time-out-and-continue.
   3. Four-combination acceptance matrix (rounds 25-26):
      scrub OFF + compensations ON  = golden baseline PASS;
      scrub ON  + compensations ON  = round 24 PASS (done);
      scrub ON  + compensations OFF = MUST PASS (core acceptance);
      scrub OFF + compensations OFF = negative control, MUST expose
      uninitialized state.  Point-wise removal only (L1 XMR, VUAD
      array init) - RTL_L2_POR_INIT still carries other arrays and
      pipeline init, no global removal.
   4. P1 scan/BIST guard coverage: scan-mode POR, MBIST ownership,
      early POR release, clock-gating/late-start, re-POR during
      scrub, warm-reset must NOT clear dirty metadata (co-design with
      the dirty-writeback error policy - dirty bits are data, not
      mere state), ASIC no-initial startup.

D. Verification corrections:
   1. TSO: the round-8 relaxed-outcome impossibility claim is scoped
      to the CURRENT implementation/testbench - not a proof for
      future 8-bank L2, asymmetric contention, multiple outstanding
      AXI transactions, new NoC, or non-blocking caches.  Litmus
      stays as regression; ADD assertions on MEMBAR retirement and
      STB drain conditions.
   2. MMU partition-ID: FIXED in this file (was wrongly UNSUPPORTED -
      positive proof stands).
   3. FPU concurrency anomaly: stop broad guessing - move to
      per-instruction dataflow divergence verification (FP issue ->
      FRF operand read -> PCX operand -> FPU result -> CPX FP_RET ->
      FRF writeback -> dependent read), logging core/thread/seq/
      opcode/rs/rd/operands/expected/actual per transaction, target
      FIRST divergence.  Primary reproduction target: 4 strands
      single core, then scale to 2x4.  Does not block reset infra or
      integer-only SoC progress.

E. Round sequence of record (supersedes ad-hoc ordering):
   25  remove L1 valid XMR init              -> 7/7 frozen identical
   26  remove VUAD array POR init            -> cold-boot + RAS PASS
   27  synthesizable t1_reset_ctl            -> no scrub-FSM initial
   28  global init_done barrier              -> short-POR/late-clock
                                                negative tests PASS
   29  SRAM golden harness + FPGA mapping    -> auto diff + resource
                                                report   [CLOSED r29:
                                                18/18 auto-diff PASS,
                                                127 doc'd exceptions,
                                                0 unexpected; analysis
                                                COLLISION_REACHABILITY.
                                                md; report+0-error
                                                full-core synth
                                                FPGA_MEM_MAP.md]
   30  real AXI4 master export + error iface -> independent AXI slave
                                                stress validation
                                                [CLOSED r30: retry-
                                                then-fatal disposal,
                                                t1_axi_mem export
                                                boundary, 13/13
                                                contract + oracle
                                                stress + system
                                                backpressure/retry/
                                                fatal lanes PASS,
                                                7/7 frozen identical]
   31  IOB/UCB + clock spine + boot path     -> no critical functional
                                                bench force
                                                [CLOSED r31: TAP clock
                                                config default, POR-init
                                                coverage elimination,
                                                convergence-released
                                                stretch assist, real
                                                SPI-boot 4-thread PASS;
                                                functional force ledger
                                                empty (div/jrst documented
                                                non-functional artifacts);
                                                equivalence-class
                                                validation + refs r31]
   32  minimal pre-FPGA SoC                  -> standalone Boot ROM,
                                                UART, timer, DDR
                                                [CLOSED r32 (user-selected
                                                small CPX-seam SoC +
                                                exported AXI scope): NEW
                                                synthesizable t1_cmp +
                                                t1_iob + t1_soc_top on
                                                t1_reset_ctl + t1_axi_mem;
                                                generated 64 KiB Boot ROM
                                                (615 words); UART loopback,
                                                timer one-shot compare,
                                                DRAM stx/stb RMW through
                                                AXI4 (ar=3 aw=2 w=8) all
                                                verified SOC PASS in sim;
                                                stalls PASS; yosys
                                                hierarchy + proc/opt/check
                                                PASS.  DDR controller/PHY
                                                NOT implemented - only the
                                                m0_/m1_ AXI4 boundary
                                                exported]
   33  PCX/CPX transport fix                 -> no lost requests / unique
                                                completion [CLOSED r33:
                                                per-lane 2-credit window,
                                                exact-once capture strobe
                                                (no payload compare),
                                                16-entry hold + 16-entry
                                                dispatch FIFO credit-grant
                                                path; directed stress 240
                                                reqs max_q=16 max_h=10,
                                                grants/completions exact,
                                                identical-payload pair
                                                passes, AXI-stall pass;
                                                tb_soc_top drain + exact
                                                AXI census assertions]
   34  Small SoC atomics, STQ, error resp   -> ported atomic/memory diags
                                                [CLOSED r34: CAS/CASX,
                                                SWAP/LDSTUB with L2-equivalent
                                                compare/merge + atomic
                                                LOAD_RET(CPX[129]) + atomic
                                                ST_ACK(CPX[129]); PCX 16B STQ
                                                pair P=10/01 merged at
                                                aligned base/+8; store lane
                                                merge fixed to dword byte
                                                offset (k%8); per-txn
                                                mecc/secc propagated to
                                                LOAD/IFILL/atomic CPX error
                                                field, atomic/plain RMW
                                                uncorrectable aborts write
                                                (atomic error response;
                                                plain explicit R_FATAL),
                                                unmapped RED load error /
                                                store fatal, unsupported RQ
                                                fatal, exported soc_fatal;
                                                ported diag harness +
                                                soc_atomic_l2/soc_mem_sub;
                                                7 ported diags + mem_pat PASS,
                                                tb_iob_err PASS, tb_iob_xport
                                                STQ16B PASS, boot/xport/err
                                                in soc-sim, synth PASS]
   35  FPGA memory-model full-system sim     -> matches behavioral
                                                [CLOSED r35: gen_filelist
                                                --mem-impl fpga substitutes
                                                all 18 port/fpga/mem inference
                                                models (missing model fails);
                                                same Boot ROM + tb_soc_top
                                                scoreboard byte-identical for
                                                MEM_IMPL=behavioral/fpga in
                                                soc-sim-memimpl (status cyc
                                                4388, PASS cyc 4409, exact AXI
                                                census, dram_word
                                                112233aa55667788); ported
                                                soc_mem_sub/soc_atomic_l2
                                                cycle-identical on FPGA models;
                                                run_autodiff no silent SKIP +
                                                committed-golden byte compare
                                                (18/18, 127 doc'd exceptions,
                                                0 unexpected); regress-unit now
                                                includes sram-autodiff +
                                                axi-l2mem/axi-stress lanes.
                                                Full-SoC techmap/P&R/bitstream
                                                remains R38]
   36  IRF/TLB PPA optimization round 1     -> LUT/FF/BRAM comparison
                                                [CLOSED r36: IRF active-window
                                                fabric cache + wide 576b
                                                backing memories (prefetch
                                                read + save write + same-slot
                                                bypass), real SMT1/2/4 sizing;
                                                xilinx LUT 118138->32608
                                                (-72.4%), FF 54086->14058
                                                (-74.0%), 384 RAM32M;
                                                gowin LUT 248546->78807
                                                (-68.3%), FF 54166->13722
                                                (-74.7%), 706 RAM16SDP4;
                                                TLB shared single CAM compare
                                                + direct indexed read + one-hot
                                                OR data select + bit-clear
                                                one-hit: xilinx LUT 17159->
                                                9244 (-46.1%), gowin 32992->
                                                19442 (-41.1%), FF 7182->7252;
                                                FRF report re-audit: classifier
                                                omitted RAM128X1S; netlist
                                                retains 78x128=9984 bits
                                                (gowin 3 SPX9), all outputs
                                                readable; autodiff 18/18 PASS
                                                126 exceptions (IRF back-to-back
                                                global swap now exact); full
                                                system behavioral==fpga +
                                                SMT1/2 boot PASS; soc-xport/
                                                err/synth/audit PASS.  Remaining
                                                PPA: TLB BRAM/banked CAM/
                                                prefilter/depth parameter and
                                                IRF active-window read/pair
                                                packing]
   37  IRQ, UART CDC, DDR ECC policy         -> interrupt/serial/mem stress
                                                [CLOSED r37: CPX INT_RET
                                                hardware interrupts (type 00,
                                                thread0) with vectors timer
                                                16 / UART 17 / error 18 into
                                                real-core tt 0x60 handler
                                                (INRR clear via ASI 0x72,
                                                retry); 0xfff0023000 IRQ/ERR
                                                MMIO block (IRQ_STATUS/ENABLE/
                                                SENT, ERR_STATUS/MASK/CLEAR
                                                with DRAM CE/UE, AXI retry/
                                                fatal/addr/proto, IOB fatal,
                                                unmapped RED; W1C); explicit
                                                halt/reset policy in
                                                port/SOC_IRQ_ERR_POLICY.md
                                                (soc_fatal=IOB R_FATAL|AXI
                                                wr fatal/err, no auto-reset);
                                                UART rxd 2FF synchronizer +
                                                center start recheck +
                                                RX_START latency compensation
                                                + irq; ECC_POLICY parameter
                                                ECC_STORED_SIDEBAND(0)/
                                                ECC_CONTROLLER(1)/ECC_NONE(2)
                                                through t1_axi_mem and
                                                t1_soc_top (WUSER/RUSER policy,
                                                local decode gating, RRESP
                                                forced mecc, computed ecc_r2
                                                in non-stored modes); boot
                                                timer+UART IRQ test PASS
                                                status cyc=8715/PASS 8736;
                                                tb_iob_err ERR_STATUS=83 +
                                                vector18 IRQ; new uart-cdc-unit
                                                + axi-ecc-policy-unit in
                                                regress-unit; soc-sim,
                                                regress-unit, soc-synth,
                                                soc-diags, policy1/2 boot,
                                                soc-sim-memimpl PASS]
   38  FPGA full synthesis + P&R             -> bitstream + timing closure
                                                [CLOSED r38: full SMT1 Gowin
                                                SoC synthesis (-nowidelut,
                                                TLB16, ECC_NONE, AXI BSRAM
                                                stub, dcd/IRF/idct BSRAM,
                                                sync-reset adff_sync):
                                                LUT1-4 73,532, DFF 33,206, BSRAM 123;
                                                nextpnr-himbaechel P&R
                                                (disable_gp_clock_routing,
                                                core_clk BUFG, heap beta 0.5
                                                + no-ctrl-set + parallel-refine
                                                + router2; packed LUT4
                                                90,289/138,240
                                                = 65.3%, 0 wide
                                                mux); gowin_pack t1_soc.fs 39,696,565 bytes;
                                                timing core_clk 32.52 MHz (PASS at 25.00), input clk 1044.93 MHz (PASS at 50.00), 0 hold/min violations after FRF SDPX9B remap;
                                                soc-fpga-sim PASS, autodiff
                                                18/18, soc-sim-memimpl PASS;
                                                on-chip 32-line AXI stub +
                                                UART loopback, no DDR/PHY,
                                                SMT1/TLB16/FPU-less and
                                                25 MHz core limits documented;
                                                shared FPU backend remains
                                                open]
   39  SPARC firmware boot env (not Linux)   -> sun4v boot interface, console
                                                [CLOSED r39: polling UART
                                                console in soc_boot.s after
                                                selftest (help/status/version/
                                                boot; register-packed line
                                                input, 838-word ROM); 64B boot
                                                descriptor at PA 0xf0000000
                                                (T1SOC1 magic, version, entry,
                                                base/size, console, flags, XOR
                                                checksum) + %o0/%o1/%o2 handoff
                                                (sun4v-style subset, not full
                                                hypervisor); t1_iob IRQ_TARGET
                                                word6 + THREAD_CTL page
                                                0xfff0024000 reset/wake/nuke
                                                CPX INT_RET commands + pending/
                                                last/sent; tb_soc_fw PASS (bad+
                                                valid descriptor, payload status
                                                2); tb_soc_mt PASS on SMT4
                                                (tids 1/2 reset 101/102, wake
                                                201/202, targeted timer IRQ
                                                tid1 301, tid0 done, cycles
                                                7297); soc-sim-memimpl,
                                                soc-diags and regress-unit
                                                PASS; shared FPU backend
                                                remains open]
   Independent: hardware TLB walker          -> reference MMU diff + formal
                                                properties
                                                [CLOSED independent: standalone
                                                synthesizable t1_tsb_walker.v
                                                (single 16B TSB probe returning
                                                T1 STLB tag/data); 1000 random
                                                reference-MMU diff probes PASS
                                                (tsb-walker-unit); SymbiYosys
                                                BMC depth 8 PASS (tsb-walker-
                                                formal); not wired into core
                                                TLU; hash/index ABI documented
                                                in port/TSB_WALKER.md]
   FPU anomaly tracked continuously in parallel.

F. Post-R32 review corrections (user review 2026-12-28; govern rounds 33-39):

   - Reset scope: see 7.2 correction; cache metadata scrub closed, NOT
     whole-ASIC/DFT reset.
   - Fatal semantics: current wr_fatal is a memory-subsystem fail-stop,
     NOT a software-handleable machine check.  Future R37 must define an
     interrupt / error-register / halt-or-reset policy for system errors.
     [R37 CLOSED: policy in port/SOC_IRQ_ERR_POLICY.md - recoverable
     errors latch ERR_STATUS and can raise error IRQ vector 18 via
     ERR_MASK; architectural DRAM errors continue through CPX error bits;
     unsuppressible IOB R_FATAL/AXI wr fatal assert soc_fatal and halt/
     wedge with no autonomous reset (explicit reset_l/board reset).]
   - AXI ECC backend policy must be parameterized (never simply tie RUSER
     to zero and boot):
       ECC_STORED_SIDEBAND : existing full-RAS contract (backend stores
                             and returns the 28-bit per-beat sideband
                             verbatim; normal DDR controllers cannot
                             satisfy this);
       ECC_CONTROLLER      : use DDR controller native ECC;
       ECC_NONE            : low-cost FPGA bring-up, explicitly disables
                             the corresponding DRAM RAS capability.
     [R37 CLOSED: t1_axi_mem/t1_soc_top ECC_POLICY parameter with 0/1/2
     named policies (macros ECC_STORED_SIDEBAND/ECC_CONTROLLER/ECC_NONE);
     STORED keeps WUSER/RUSER sideband + local decode; CONTROLLER/NONE
     drive WUSER=0, ignore RUSER, disable local CE/UE, emit computed
     ecc28(data) on ecc_r2, keep RRESP error forced mecc; RUSER port is
     never tied off at the boundary.  Validated by tb_axi_ecc_policy
     for all three policies and policy1/2 full boot.]
   - P0-1 (R33): replace the tb_diag-style responder with a real
     credit-controlled PCX/CPX hardware transport; every granted
     supported request must produce a correct unique completion; no
     payload-compare de-duplication; no drops under long AXI stall.
   - P0-2 (R34/R37): keep per-transaction DRAM error state; propagate
     uncorrectable errors to the CPX error path; abort RMW on
     uncorrectable error; explicit fail-stop for unsupported error paths
     (sticky dram_err_r alone is insufficient).
     [R34 CLOSED the small-SoC error-response path: per-txn rd_mecc/secc
     into CPX[138:137] for LOAD/IFILL/atomic LOAD_RET; RMW UE aborts
     writeback (atomic error response, plain R_FATAL + soc_fatal);
     unmapped RED/unsupported RQ explicit fail-stop.  Correctable data is
     flagged but not rewritten (DATA stays raw in IOB); system interrupt/
     error-register policy and DDR controller ECC policy remain R37.
     R37 CLOSED: ERR_STATUS/ERR_MASK/ERR_CLEAR + error IRQ vector 18,
     AXI error signals latched, fatal policy documented; DDR ECC policy
     parameterized (see SOC_IRQ_ERR_POLICY.md).  IOB still returns raw
     data with error flags for correctable reads (no IOB SEC rewrite).]
   - P0-3 (R34): small SoC currently lacks full 16B STQ, CAS/CASX,
     SWAP/LDSTUB, shared FPU backend, multithread reset/wake, timer/UART
     interrupts, and unmapped-address fault semantics.  Do not transfer
     full-CMP atomic/SMP/FPU PASS results to this SoC.  CAS/CASX is the
     priority before general Linux bring-up.
     [R34 CLOSED CAS/CASX + SWAP/LDSTUB + 16B STQ pair + unmapped-address
     error/fail-stop, validated through real-core ported diags.  Still
     open here and owned by later rounds: shared FPU backend/FPU requests,
     timer/UART interrupts and multithread reset/wake (R37/R39).
     R37 CLOSED timer/UART hardware interrupts through CPX INT_RET/tt0x60
     and UART RX CDC.
     R39 CLOSED multithread reset/wake/nuke via THREAD_CTL 0xfff0024000
     and interrupt target selection via IRQ_TARGET word6, validated by
     real-core tb_soc_mt (tids 1/2 reset+wake, timer IRQ targeted at tid1).
     Still open here: shared FPU backend/FPU requests (small SoC has no
     fpu instance; FPU-less board config).]

   - P1 test hardening (R33): tb_soc_top outstanding drain + late-error
     detection + explicit AXI transaction-count assertions.
   - PPA priority order (R36 first round):
       P0 IRF: active-window cache + backing RAM, real SMT-count sizing;
              SPARC window semantics allow a non-FF-FR physical design if
              pipeline stall/trap/window-state commit semantics are
              exact.  Current single-IRF report (~118K LUT + 54K FF) is
              far larger than necessary.
              [R36 DONE for active-window cache + backing wide memories +
              SMT sizing: xilinx 32,608 LUT/14,058 FF/384 RAM32M, gowin
              78,807 LUT/13,722 FF/706 RAM16SDP4; SMT1/2 boot PASS.
              Next: pack active-window pair reads/pair storage.]
       P0 TLB: banked CAM, candidate pre-filter, parameterized depth.
              [R36 first pass DONE: single shared compare, direct indexed
              read, one-hot OR select, bit-clear one-hit; xilinx LUT
              17,159->9,244, gowin 32,992->19,442.  Still open: BRAM/LUTRAM
              data/tag storage, banked CAM, candidate prefilter, depth
              parameterization.]
       P1 I$ data: improve BRAM packing and reduce low-utilization blocks.
       P1 L2 directory: distribute by set/way/core to shrink all-parallel
              compare.
       P2 L2 tag/data: parameterize capacity/ways and BRAM stitching.
       P2 store-buffer CAM: bank per thread.
     FRF synthesis report (3 LUT / 167 FF / 0 RAM for 9,984-bit storage)
     must be re-audited: confirm whether the report omitted storage
     primitives and whether the synthesized netlist retains readable
     register contents.
     [R36 CLOSED: report omitted RAM128X1S (classifier fixed); xilinx FRF
     = 78 LUTRAM cells / 9,984 bits + 3 LUT + 167 FF; gowin = 3 SPX9
     (36b PORT width) + 5 LUT + 89 FF; audit_frf.py proves 78/78 RAM
     outputs reach frf_dp_data and controls/data/address are connected.]
   - FPGA validation hierarchy closure (R35/R38):
       * soc sim with both MEM_IMPL=behavioral and MEM_IMPL=fpga using the
         same Boot ROM and system transaction scoreboard;
         [R35 CLOSED: `make -C port soc-sim-memimpl` runs both builds and
         diffs the complete tb_soc_top logs byte-for-byte; both PASS with
         identical cycles/census/DRAM word.  Real-core soc_mem_sub and
         soc_atomic_l2 ported diags also pass cycle-identically on the
         FPGA memory models.]
       * full-SoC synthesis FPGA_TARGET=gowin; soc-pnr; soc-bitstream;
         [R38 CLOSED: full SMT1 Gowin synthesis + nextpnr-himbaechel P&R
         + timing report + gowin_pack bitstream for t1_soc_fpga_top;
         see port/FPGA_SOC_BUILD.md and ../../DIAG_STATUS.md round 38.
         Board image runs at 25 MHz core_clk (50 MHz input / 2); setup+hold
         closure is clean at 25 MHz after the FRF SDPX9B bank remap on
         the single-corner nextpnr model.]
       * current soc-synth is only hierarchy check + IOB/AXI proc/opt/
         check, NOT full technology mapping;
         [R38 CLOSED: soc-lint remains the fast hierarchy/lint gate;
         soc-synth is now full synth_gowin technology mapping of
         t1_soc_fpga_top; soc-pnr/soc-bitstream/soc-fpga-sim added.
         Board config uses SMT1/TLB16/ECC_NONE and a 25 MHz core clock.]
       * fix run_autodiff.sh skipping missing models instead of enforcing
         committed golden comparison;
         [R35 CLOSED: canonical 18-type list, missing model/tb/golden fails,
         ref log must byte-match committed port/tb/t1mem/golden/<name>.golden
         before the ref-vs-fpga keyed compare; negative controls missing
         model and missing spec exit 1.]
       * add the new SRAM and AXI stress tests to regress-unit.
         [R35 CLOSED: regress-unit = fpu-unit + l2mem-unit + proto-unit +
         dimm-unit + axi-l2mem-unit + axi-stress-unit + axi-stress-configs
         + sram-autodiff; axi-stress-configs now logs and greps every
         config's PASS line.]
   - FPU concurrency anomaly remains open on a separate track:
     single-core 4-strand reproduction, per-transaction operand/result
     reference scoreboard, first-divergence localization, validation on
     both behavioral and FPGA FRF/IRF implementations.  Hold VIS 2.0,
     shared FPU clustering and further FP execution-pipeline changes
     until closed.
   - Three parallel routes:
       A FPGA SoC / Linux bring-up: PCX credit, CAS, full STQ, interrupts,
         UART, DDR backend, real board synthesis.
       B low-area FPGA microarchitecture: IRF window redesign, true
         SMT1/2 parameterization, TLB CAM cost reduction, I$ BRAM packing.
       C full CMP / T2: FPU concurrency attribution, MEMBAR assertions,
         hardware TLB walker, L2 geometry generator.
   - T2 enhancement eligibility: C hardware TLB walker may start; A I$
     4->8 way may be parameterized with BRAM packing; B DTLB 64->128 may
     start but after resolving the CAM bottleneck; D L2 12->16 way
     generator design may start without replacing the golden baseline;
     E L2 4->8 bank waits for full-CMP AXI fabric signoff; G VIS 2.0
     waits for FPU concurrency closure.
   - R32 (f75ad4c) milestone label: "T1 modernization infrastructure
     v0.1" - proof-of-concept SoC infrastructure, NOT a full FPGA SoC
     release.

G. Post-R40 review fixes (user review 2026-12-29):
   - [x] P0-1 FPGA sync-reset divider conflict: `clk_div_r`/`core_clk_r`
     are now free-running on the 50 MHz input (no `reset_l` term), so
     `--sync-reset` SoC reset can assert/release while `core_clk` runs.
     `tb_soc_fpga_top` covers cold/hot/repeated reset; added
     `soc-fpga-gl-reset-sim` mapped-netlist test checking `core_clk`
     and `soc.arst_sync` through reset pulses; wrapper `soc-fpga-sim`
     PASS; final P&R timing 35.62 MHz core_clk / 1018.33 MHz input,
     0 hold/min violations, bitstream 40,631,387 bytes (see
     DIAG_STATUS post-R40 review section).
   - [x] P0-2 ECC CE data-integrity for RMW/CAS: SECDED-corrected beat
     data exported from `t1_l2mem_axi_ch`, captured by `t1_iob` and used
     for store RMW merge and atomic CAS/SWAP compare/writeback while
     ordinary LOAD/IFILL keeps raw data + CE/UE flags; CE RMW/CAS tests
     in `tb_iob_err` PASS.  Board ECC_NONE image folds corrected path
     to raw.
   - [x] P1 FRF audit: `audit_frf.py` generalized for actual RAM
     primitive capacity/modes/control/port connectivity and 78/78
     `frf_dp_data` reachability; xilinx 2 RAMB36E1 and gowin 4 SDPX9B
     PASS; added `frf-audit` Make target.
   - [x] TSB walker page-size indexing follow-up: `req_pgsz` ABI for
     8KiB/64KiB/4MiB/256MiB page shifts, offset-invariance probes and
     page-aware formal expected address; unit + formal PASS.  TLU
     integration remains open (see below).
   - Open roadmap unchanged: external UART console, real DDR/PHY and
     payload loading, physical board programming/on-board capture;
     full CMP regressions; SMT2 PPA; shared FPU backend/concurrency
     anomaly; TSB TLU integration (I/D/thread arbitration, permissions,
     PCX/L2 port, demap/context-change cancel, trap/error fallback, SMT
     outstanding; first integration one outstanding walk with
     software-trap fallback); sun4v HV/Linux beyond boot handoff; and
     cache/L2 expansions.  Prefer using spare FPGA LUT budget for real
     memory/peripherals/debug rather than immediate cache expansion.

H. Post-R41 review acceptance improvements (user review follow-up):

   1. Reset verification strengthening (completion of the R40 P0-1 fix;
      no longer a structural blocker):
      - [x] Wrapper simulation (`tb_soc_fpga_top.v`) now covers cold
        start, three during-boot reset pulses at varied hold/phase, and
        two hot resets AFTER firmware fully boots, checking `arst_sync`
        both stages, `cmp_arst_l`, `init_done_all`, status-LED clear,
        clock continuity, fresh init completion and full re-boot PASS.
      - [x] Mapped-netlist test (`soc-fpga-gl-reset-sim`) now checks
        `arst_sync[0]`, downstream `arst_sync[1]`, `init_done_all`
        assertion/clear/reassert and `core_clk` continuity over cold
        release plus three hot reset phases.
      - [ ] Physical-board acceptance still required: power-on init with
        real supply ramp, external reset input/button K16 at different
        phases relative to P16 CLK, repeated reset at boot and after
        firmware PASS, and UART re-banner/LED release checks.

   2. ECC core-level verification (full stored-sideband RAS gate; does
      not block ECC_NONE FPGA bring-up):
      - [x] Added real-core diag `port/diag/soc_ecc_atomic.s` and
        `make -C port soc-ecc-atomic` (also MEM_IMPL=fpga): preloads a
        victim line, injects a single-bit stored-ECC CE via
        `axi_sram_model.mem_flip`, executes real CASXA with corrected
        compare, routes CPX CE to core tt 0x63 handler (clears ASI 0x4B
        ceen, retries), and checks trap counter=1, CAS rd=raw corrupted
        old value (`0x1122334555667788`), final memory=new value
        (`0x0123456789abcdef`), exactly one AXI write (`AW_WATCH=1`),
        and no duplicate atomic read after recovery (`AR_WATCH=2` =
        atomic read + final ldx).
      - [x] Documented existing raw old-value-with-CE `LOAD_RET`
        contract in SOC_IRQ_ERR_POLICY.md; full RAS sign-off must use
        this diag.  If policy later changes to corrected CAS rd, update
        diag expected value and IOB return path together.
      - [ ] Physical-board / full-CMP RAS regression closure and any
        corrected-vs-raw CAS read policy decision remain open.

   3. FRF verification (no FRF redesign):
      - [x] `make -C port frf-full-unit`: 128-address full pair +
        even/odd half coverage, collision zero/write-suppress, sehold
        read/write freeze, rst_tri_en write gate/read pass, idle output
        zero.
      - [x] `make -C port frf-post-synth-unit`: Gowin mapped FRF netlist
        simulation with reduced `SDPX9B` model (`port/tb/sdpx9b_sim_model.v`)
        passes the same coverage/collision/hold bench; model documented
        as simulation abstraction, not silicon timing signoff.
      - [x] 18-type SRAM autodiff retained in `regress-unit`; FRF golden
        and expected collision spec unchanged.

   4. TSB walker first-integration step:
      - [x] `t1_tsb_walker` now latches a software-programmed TSB
        descriptor (`cfg_we/cfg_ready`, base/mask/page-size) and uses
        the descriptor page size (never inferred from miss VA);
        descriptor writes while busy are ignored; request/descriptor
        handshakes serialize in single-outstanding mode.  Unit
        (1000 probes x 4 page sizes + busy-cfg test) and formal PASS;
        docs updated.
      - [x] First actual TLU hookup (single-outstanding): `t1_tsb_tlu_unit`
        is instantiated in `sparc.v` under `TSB_HW_EN` (default 0) and
        snoops the real TLU MRA write port into a 16-entry
        `{thread,nzctxt,iside}` descriptor shadow.  Real D-side
        `lsu_tlu_dmmu_miss_g` (with pipelined VA/thread, M context,
        PID, real bit) and I-side miss ports feed the bridge/walker;
        ps0 then ps1 are tried sequentially; split/unsupported/missing
        descriptors and TTE misses fall back to the original software
        trap path.  Added real PCX LOAD/CPX RET_LOAD requester and
        L2/sctag target/arbiter (channel 0, FBID 1 while IOB keeps
        FBID 0), real DTLB/ITLB fill muxes, rotating fill slot starting
        at `0x3f`, and read-only status MMIO `0xfff0025000` word 0
        (`busy,last_hit,last_fallback,last_side,last_desc_ok` + 8-bit
        miss/fallback/hit counters).
      - [x] `soc_tsb_hw.s` integration diag on the real core
        (`make -C port soc-tsb-hw`): programs descriptors via ASI
        0x31/0x33, preloads a T1 software TTE, verifies a real DTLB miss
        is hardware-walked/filled (first job retry hits, status
        `0x01000112`, exactly one DMMU trap), then verifies a TTE miss
        falls back to the software handler with indexed fill and retry
        (status `0x02010114`, two DMMU traps, one software fill).
        `make -C port soc-tsb-hw SMT=1` PASS at cycle 7414; default
        target result and regression results are recorded in
        `DIAG_STATUS.md`.
      - [ ] Remaining TSB integration work: trap suppression or hardware
        auto-retry, explicit core-level ITLB-miss diag, ps1-only and
        unsupported-size core fallback tests, demap/context-change
        cancel and locked/used replacement policy, sharing the core's
        PCX queue/CPX response mux, permissions checks, per-thread/SMT
        outstanding state, and board-image (`TSB_HW_EN=1`) validation.

   5. Next-round route priorities (from user review):
      P0 FPGA platform: actual board power-up/GPIO/external UART;
        DDR/real address space/payload loader.
      P1 system correctness: full CMP regressions; core-level ECC
        injection (above diag as RAS gate).

I. Post-R42 next-round progress (user review direction; started):

   - External UART/GPIO board support (RTL/CST + simulation + checklist):
     - [x] `t1_soc_fpga_top` now exposes external UART pins
       `uart_rxd` (P15) / `uart_txd` (N16), onboard buttons
       `gpio_in[2:0]` (G15/F15/G16, active-low) and PMOD0
       `gpio_out[2:0]` (T24/R17/L24, mirrors `gpio_in`); CST updated
       with the Amaranth Tang Mega 138K Pro Dock pin definitions.
     - [x] UART RX uses internal TX->RX loopback through boot self-test
       and switches to external `uart_rxd` after firmware PASS
       (`pass_seen`); TX always drives external pin.  UART bit clock is
       parameterized through `t1_uart`/`t1_iob`/`t1_soc_top`; board
       wrapper uses `UART_BIT_CLKS=217` (115207 baud at 25 MHz, 0.006%
       from 115200).  Existing SoC tests keep default 8.
     - [x] Wrapper simulation covers GPIO input->output mirror, external
       UART banner/prompt after PASS, and an external-RX `status`
       command with `selftest=PASS` response (`make -C port
       soc-fpga-board-io` -> PASS: boot PASS tx_n=12 banner/prompt,
       tx_n=37 `selftest=PASS` + prompt; reset wrapper test re-passed
       with new top ports).  RTL simulation overrides UART bit clocks
       to 8 for speed; board synthesis uses 217 (115207 baud at 25 MHz).
     - [ ] Physical board acceptance (power-up, external UART at 115207
       baud, GPIO button/PMOD probe, reset phase/button/console re-banner)
       is listed in `FPGA_SOC_BUILD.md` and requires hardware.  DDR/PHY,
       real address-space/payload loader remain P0 platform work.

   - TSB descriptor wiring toward TLU (first single-outstanding step):
     - [x] Added `port/rtl/t1_tsb_tlu_bridge.v` consuming existing TLU
       software-configured signals `tlu_ctxt_cfg_w2`,
       `tlu_tsb_rd_ps0_sel`, `tlu_tsb_base_w2_d1`,
       `tlu_dtsb_size_w2`/`tlu_itsb_size_w2` and driving
       `t1_tsb_walker` descriptor writes automatically when idle;
       request is held off until descriptor reloaded; T1 TSB size
       `2^(9+N)` mask derived only when supported by `TSB_IDX_W`
       (default 9 => 512 entries); unsupported descriptors flag
       `fallback` for software trap fallback; one outstanding request.
     - [x] Unit test `make -C port tsb-tlu-bridge-unit` covers context
       config page-size/base switching, exact address, single-outstanding
       handshake and unsupported-size fallback; added to `regress-unit`.
     - [x] Superseded by the post-R43 first TLU integration: the bridge
       is now instantiated in `sparc.v` via `t1_tsb_tlu_unit` under
       `TSB_HW_EN` (default 0), with real DTLB fill, PCX/L2 TTE
       requester/target/arbiter, status MMIO and software-trap fallback;
       see `DIAG_STATUS.md` post-R43 section and section J below.  Still
       open: trap suppression/auto-retry, demap/locked replacement,
       permissions, shared PCX/CPX queue, per-thread/SMT outstanding and
       board-image validation.

   - CMP regression:
     - [x] `make -C port regress-cmp` -> exit 0: full-chip DDR/SJM/POR
       smoke PASS (`CMP-ENV PASS (full chip + DDR + SJM 4/5 + POR)`,
       `REGRESSION PASS (cmp: ...)`).
     - [x] `make -C port regress-core` -> exit 0: smoke Icarus+Verilator,
       multi-thread diag smoke, FPU unit, L2 model unit PASS.
     - [ ] Exhaustive multi-hour directed sweep (`regress-all` / system
       lanes) remains a separate long-running gate.

J. Post-R43 TSB TLU miss-assist integration (first single-outstanding stage):
   - [x] `t1_tsb_tlu_unit` instantiated in `sparc.v` (`TSB_HW_EN`, default
     0), snooping TLU MRA writes into a 16-entry `{thread,nzctxt,iside}`
     descriptor shadow; real D/I miss inputs; ps0 then ps1; unsupported/
     missing/split/TTE-miss fallback; read-only status MMIO at
     PA `0xfff0025000` word 0 (`0x12` hit / `0x14` fallback low bits).
     Unit reset is tied to `spc_grst_l` (functional + POR cluster reset).
   - [x] Real PCX LOAD / CPX RET_LOAD requester (`t1_tsb_pcx_requester`),
     SoC L2 target (`t1_tsb_l2_target`) and channel-0 sctag arbiter
     (`t1_sctag_arb`, IOB FBID 0 / TSB FBID 1).  Bring-up fixes:
     requester holds `mem_gnt` through `S_PQ` for the rclk/gclk 10 ps
     skew; arbiter aligns TSB r0 valid/chunk to the 3-cycle r2 data/ECC
     stage and pipelines source ID; LSU/IFU hold fill tag/data one extra
     cycle for the negedge TLB write; `soc-tsb-hw` defines
     `RTL_ANY_POR_INIT` for translation-on core flops.
   - [x] Verification PASS: `tsb-walker-unit`, `tsb-tlu-bridge-unit`,
     `tsb-tlu-unit-unit`, `tsb-pcx-unit` (exit 0); `tsb-walker-formal`
     `DONE (PASS, rc=0)`; `make -C port soc-tsb-hw` (default SMT4) exit
     0, `SOC DIAG PASS status cyc=7414 word=1`, dumps
     `3000=0x01000112` (hit, one miss), `3008=0x02010114` (fallback,
     one software fill), `3010=2` DMMU traps, `3018=1` fallback;
     `make -C port soc-sim` still PASS (`status cyc=8715`, `SOC PASS`),
     `make -C port soc-sim-memimpl` PASS (identical behavioral/FPGA logs),
     `make -C port soc-fpga-sim` PASS (cold/3 during-boot/2 post-boot
     resets, `core_edges=26438`), `make -C port soc-ecc-atomic` PASS,
     `make -C port regress-core` PASS, `make -C port regress-cmp` PASS
     (`CMP-ENV PASS (full chip + DDR + SJM 4/5 + POR)`),
     `make -C port soc-lint` PASS.  Exact logs/evidence are in
     `DIAG_STATUS.md`.
   - [ ] Remaining: trap suppression/auto-retry, core-level ITLB-miss
     diag, ps1-only/unsupported-size core tests, demap/context-change
     cancel + locked/used replacement, shared core PCX queue/CPX mux,
     permissions and per-thread/SMT outstanding state; board
     synthesis/P&R/bitstream and physical DDR/PHY/Linux validation are
     not claimed from this simulation-only integration.

K. Post-R43 review P0 fixes (R45):
   - [x] P0-1 TSB target ECC transaction isolation: `t1_tsb_l2_target.v`
     now clears `mecc_r`, `secc_r`, `beats` and `line_buf` when a new PCX
     LOAD is accepted (and on the unsupported-PCX error path), so a UE or
     CE from one TTE probe cannot leak into the next transaction.
     `tb_tsb_pcx.v` now runs consecutive UE->clean, CE->clean and
     RRESP-error->clean transactions; `tb_tsb_ps1_ecc.v` exercises the full
     chain where ps0 returns UE and ps1 returns a clean TTE and fills.
   - [x] P0-2 split-descriptor handshake: `t1_tsb_tlu_unit.v` now uses one
     `desc_eligible = ps_valid && cfg_valid && !cur_split &&
     br_desc_supported` predicate for both `br_req_valid` and the U_DESC
     state transition; `tb_tsb_tlu_unit.v` asserts every walker request
     acceptance lands in U_RESP and tests split-ps0 -> ps1 completion.
   - [x] Unsupported descriptor page-size rejection: `t1_tsb_tlu_bridge.v`
     rejects reserved `cfg_pgsz` encodings (512K=010 etc) as
     `desc_supported=0` so TLU falls back instead of indexing as 8 KiB;
     bridge and unit tests cover rejection and recovery.
   - [x] Verification (R45 P0): all five TSB unit targets PASS
     (`/tmp/opencode/r45_tsb_units.log`), including new
     `tsb-ps1-ecc-unit`; `tsb-walker-formal` PASS; `soc-tsb-hw` PASS
     (`/tmp/opencode/r45_soc_tsb_hw.log`, same cycle-7414 status dumps).
     Directed tests were also confirmed to fail against the pre-fix 5d7ba0e
     RTL for all three fixed bugs.
   - [x] TSB_HW_EN=0 resource preservation fix: first latest-HEAD synth
     showed +206 LUT / +530 DFFRE because the unconditional sctag arbiter
     kept `t1_axi_mem`'s `rd_buf[1]` alive via a variable FBID.  Commit
     `ace6747` gates `t1_sctag_arb` under `TSB_HW_EN != 0` and restores
     the direct IOB -> channel-0 wiring with constant FBID 0 when off;
     `soc-sim` and `soc-tsb-hw` re-pass on the bypass build.
   - [x] Latest-HEAD Gowin resynthesis PASS after bypass
     (`/tmp/opencode/r45c_soc_synth.log`): DFF family 33,206 exact,
     RAM16SDP4 223 / SDPX9B 123 exact, LUT1-4 73,609 vs R42 73,576
     (+33 / +0.045% mapping perturbation), ALU 5,807 vs 5,809.
   - [x] Latest-HEAD Gowin P&R PASS (`/tmp/opencode/r45c_soc_pnr.log`):
     90,341 cells vs R42 90,309, LUT4 81,585, ALU 6,192, DFF 34,990
     exact, Router2 32 iters overused=0, 0 warnings/errors; `core_clk`
     34.46 MHz PASS at 25 MHz (R42 35.65), input 1044.93 MHz PASS at
     50 MHz; `soc-bitstream` PASS (`t1_soc.fs` 40,459,957 bytes).
   - [x] R46/P1 demap/context epoch + T1 replacement/fill semantics:
     per-thread/per-side 8-bit MMU epochs cancel walks on context/descriptor
     changes and demap/software-side events; TLB fill moved to an atomic
     sideband with T1 used/locked priority, all-used fallback, separate D/I
     and 16-entry FPGA trim, overlap/duplicate auto-demap, software priority
     and concurrent CAM old-data semantics.  All seven TSB unit targets PASS
     (`/tmp/opencode/r46_tsb_units_all.log`), `sram-autodiff tlb` PASS (7
     expected/0 unexpected), `soc-tsb-hw` PASS (same dumps,
     `/tmp/opencode/r46_soc_tsb_hw.log`), `soc-sim` PASS
     (`/tmp/opencode/r46_soc_sim.log`).  See DIAG_STATUS ROUND 45-46.
   - [x] R47/P1 per-thread completion/ownership status + real-core tests:
     `tsb_status` widened to 224 bits (words 0..6 at 0xfff0025000:
     backward-compatible word0; word1 global owner/busy/cancel/last_ps/
     active/last one-hot masks; word2 per-thread flags bytes; words3..6
     per-thread miss/hit/fallback/cancel counters), preserving the single
     global outstanding walk and software-trap fallback.  `sparc.v`/
     `t1_cmp.v`/`t1_soc_top.v`/`t1_iob.v` ports/mux widened; handlers in
     `t1boot_min.s` (`SOC_DIAG_TSB_R47`) route tt 0x64/0x68/0x6c with
     per-thread scratch/config.
     Real-core diagnostics added: `soc-tsb-core` (DTLB/ITLB, PS1-only,
     nonzero context, W=0 permission trap, 64K/4M large pages, unsupported
     512K fallback+SW fill, status words/counters; PASS status cyc=28647,
     final 28748, dumps zero) and `soc-tsb-smp` (4 threads contexts 1..4,
     THREAD_CTL reset, sequential owner/last-ps checks, concurrent misses
     serialized through the single walker; PASS status cyc=49786, final
     49887).  Real-core status reads exposed an IOB bug: `t1_iob` ignored
     `PCX_VLD`, dispatching/answering core-killed speculative probes
     (`PCX_VLD=0`) and creating duplicate CPX load responses; now
     grant-only drop via existing atom flags (no new hold-buffer flops),
     `tb_iob_xport` extended with two drop-only probes.
     Verification: `/tmp/opencode/r47_verify_fast.log` (all seven TSB
     units + formal + soc-tsb-hw PASS, status cyc=7311/final 7412,
     dumps `3000=0x01000112`, `3008=0x02010114`, `3010=2`, `3018=1`),
     `/tmp/opencode/r47_soc_xport2.log` (`issued=242 grants=242
     completed=240 drop-only=2`), `/tmp/opencode/r47_tlb_autodiff.log`
     (`sram-autodiff tlb` PASS 7 expected/0 unexpected),
     `/tmp/opencode/r47_soc_sim.log` (PASS status cyc=8715),
     `/tmp/opencode/r47_soc_tsb_core.log`, `/tmp/opencode/r47_soc_tsb_smp.log`.
     Latest-HEAD Gowin build (`/tmp/opencode/r47c_soc_synth_pnr_bit.log`,
     `TSB_HW_EN=0`): synth PASS; P&R/bitstream completed but the
     placed-routed timing check warns `core_clk` 15.13 MHz FAIL at
     25 MHz (854 Router2 iters) vs R45 34.46 MHz PASS, with post-synth
     resources DFF 33,210 (+4), LUT1-4 73,751 (+142), ALU 5,800 (-7),
     RAM16SDP4 223/SDPX9B 123 exact.  Small R46/R47 netlist delta caused
     a poor placement/routing outcome in this run; timing/placement
     preservation requires follow-up and is not claimed.
     Remaining limits: still one global outstanding walker (per-thread
     status/ownership, concurrent handlers serialize via trap retry);
     trap suppression/auto-retry, shared core PCX/CPX mux, board image
     with `TSB_HW_EN=1`, physical UART/DDR/PHY/reset and payload-loader
     acceptance remain future/hardware-dependent work.

L. Round 48 P0 timing attribution/signoff separation + P1 follow-ups:
   - [x] P1-1 locked-safe hardware TLB fill: behavioral and FPGA TLB
     fill selectors choose lowest unlocked entry when all effective-used,
     reject all-locked fills and locked overlap/duplicate matches, and
     expose `hw_fill_commit`/`hw_fill_reject`; `t1_tsb_tlu_unit` records
     a hardware hit only on `fill_commit && fill_ready` and records
     `last_reject` fallback on `fill_reject && fill_ready`.  Unit tests
     cover all-used-last-locked, all-locked reject and overlap-locked
     reject in both TLB models, plus TLU accept/reject separation.
   - [x] P1-2 PID writes (`lsu_pid_wr_thrd` from `pid_state_wr_en`) and
     thread-reset/redmode events (`tlu_ifu_rstthr_i2 |
     tlu_lsu_redmode_rst_d1`) bump TSB epochs and cancel same-thread
     outstanding walks (U_DESC/U_RESP/U_FILL); unit tests cover U_DESC
     PID/reset cancel and U_RESP PID cancel with response drain.
   - [x] P1-3 per-thread pending/accepted state added in status word1
     `[19:16]` pending mask + `[20]` last_reject (low 16 bits unchanged).
     Pending is set on a new miss rising edge while the single walker is
     busy and clears on acceptance; held miss level does not create false
     pending.  R47 D/I handlers now use owner/pending masks, wait for
     their own walk/idle before retry, and gate software fill on saved
     word0 fallback && !cancel; SMP final check requires pending=0.
     Evidence: soc-tsb-core PASS 30810/30911, soc-tsb-smp PASS
     52539/52640, soc-tsb-hw PASS 7411/7412, soc-sim PASS 8736.
   - [x] P1-4 `t1_iob` `status_hit` requires `pcx_data_vld`; drop marker
     moved to `h_rq=5'b11111` (`RQ_DROPPED`) preserving atomic pair
     flags; simulation assertions check malformed atom encoding,
     atomic-first/partner pairing and grant-only drop safety.
     `tb_iob_xport` now sends three trailing `PCX_VLD=0` probes
     (including dropped STATUS store) with `drop-only=3`,
     `status_pulses=0`; `soc-err` and `soc-ecc-atomic` (cyc=3333) pass
     with atomic assertions active.
   - [x] `soc-pnr` is explicitly an artifact-generation check
     (`--timing-allow-fail`, message updated); new
     `soc-timing-signoff` target runs
     `port/scripts/soc_timing_signoff.py` on `soc_fpga.report.json`,
     fails on any achieved<constraint clock and reports total/logic/
     routing/clk-q/setup delay plus start/end cells.  Makefile adds
     optional `SOC_FPGA_SEED` for reproducible attribution/sweeps.
   - [x] P0 attribution/sweep: identical tool/constraints with `--seed 2`
     gives R45 34.356 MHz PASS, R46 34.206 MHz PASS, R47 36.067 MHz PASS
     (R45/R46 seed1 reference also PASS at 35.781/35.225 MHz; R47
     explicit seed2-5 sweep all PASS at 36.067/34.585/35.552/33.989
     MHz, routing-dominated paths 18.98-20.69ns routing vs ~8.5ns logic
     on ITLB-ended paths and 12.77ns routing vs 1.03ns logic on the IRF
     negedge half-cycle seed4 path).  The earlier R47 default-seed 15.13
     MHz failure (1.66ns logic + 31.11ns routing) is a placement/routing
     congestion outlier, not a deterministic R46/R47 logic regression.
     Pin `SOC_FPGA_SEED` for reproducible builds (seed2 recommended);
     R45 remains the FPGA board candidate baseline and R47 the functional
     development baseline; no large RTL timing rewrite made; ITLB
     `tte_data_ram` CAM/write-enable and IRF negedge paths are recorded
     follow-up optimization candidates if more margin is needed.
   - [x] P1 verification: all seven TSB unit targets PASS, walker formal
     PASS, sram-autodiff tlb PASS (7 expected/0 unexpected), soc-lint
     PASS, regress-core PASS, xport/err/ecc-atomic/tsb-hw/tsb-core/
     tsb-smp/soc-sim PASS.  Honest limits unchanged: single global walker
     (long-term per-thread pending/retry fairness unverified), trap
     suppression/auto-retry open, CAS raw-old-value limitation remains,
     no physical-board/DDR/UART/payload/Linux/hypervisor/full-RAS claim.

M. Post-P0/P1 enhancement phase (round 49 start):
   - Hardware Walker correctness closeout (C) started:
       * [x] C0 fill/reset handshake fence and verification: `lsu.v`
         `lsu_dtlb_soft_busy` includes `~lsu_dtlb_invalid_all_l_m`
         (matches IFU `~fcl_itlb_invall_f_l`), TLU simulation assertion
         rejects U_FILL ready-without-commit/reject and commit+reject,
         `tb_tsb_tlu_unit.v` adds fill-ready stall and simultaneous
         D+I capture/pending tests, and new SymbiYosys
         `tsb-tlu-bridge-formal` (depth 12) proves descriptor support
         gating, fallback, ready/descriptor handshake, unsupported
         descriptor no-walk, and accepted-descriptor address matching.
       * [x] C1 bounded fairness/starvation closure contract and stress:
         `tb_tsb_tlu_unit.v` adds a 4-thread D-side contention case
         (threads 1..3 miss while thread 0 walks; pending mask 0xE stays
         sticky across unrelated completion and each thread's acceptance
         clears only its own bit; all four complete within <=4 accepted
         walks; per-thread miss/hit counters 0x01010101; output
         `TSB PENDING FAIR PASS`).  Decision: hardware keeps sticky
         per-thread pending bits and software trap retry stays
         authoritative; OS-independent hard fairness is not claimed, and
         trap suppression/hardware auto-retry is explicitly deferred
         (not added here) because it changes trap architecture.
       * [x] C2 shared core PCX/CPX request/response queue mux and
         multi-walker evaluation (single global walker remains for now;
         `port/TSB_WALKER.md` "C2 evaluation" section): TTE probes stay
         on the dedicated real-PCX LOAD / CPX RET_LOAD single-outstanding
         requester+target (FBID 1 via `t1_sctag_arb`; real PCX/CPX packet
         formats and shared sctag channel) rather than merging into the
         core 5-lane credit-sensitive PCX queues or `t1_iob`'s hold/
         dispatch FIFO (avoids grant/CPX decode collisions and board
         timing/area risk).  Multi-walker evaluation: future concurrency
         needs a shared N-entry TSB request FIFO, tagged CPX response
         mux, per-outstanding 512-bit line/ECC buffers, and a TLB fill
         arbiter; option C (dedicated transport with tagged shared queue)
         is the low-risk path, while per-thread trap retry + C1 pending
         contract remains authoritative.  No RTL change in this pass.
       * [x] C1b per-thread AND per-side pending state + explicit
         thread-reset cleanup (round 58, review P1 item):
         `port/rtl/t1_tsb_tlu_unit.v` replaces the single per-thread
         `thr_pending` bit with `thr_pending_d[3:0]` / `thr_pending_i[3:0]`
         so an I-TLB and a D-TLB miss of the same thread are independent;
         a capture clears only the captured side (the old whole-thread
         clear is gone); `mmu_rst_evt[tid]` now explicitly drops that
         thread's pending bits (a thread reset already killed its
         in-flight walk); `tsb_status[60:57]`/`[56:53]` expose the
         per-side pending detail while `[51:48]` keeps the per-thread
         summary.  `port/tb/tb_tsb_tlu_unit.v` adds per-side
         independence, capture-does-not-clear-the-other-side and
         thread-reset-cleanup checks.  STILL OPEN: there is no request
         FIFO and no hardware starvation-free arbitration promise
         (software trap/retry stays authoritative, as in C1); two
         outstanding requests of the SAME side of one thread are still
         not distinguished; the TSB index width vs a real OS MMU usage
         pattern is still unverified.
   - L2 12-way / 3 MiB -> 16-way / 4 MiB structural design (D) started:
       * [x] D0 geometry manifest + audit + design note:
         `port/l2_geometry.json`, `port/scripts/l2_geometry_audit.py`
         (`make -C port l2-geometry-audit` PASS), and
         `port/L2_GEOMETRY_PLAN.md`.  Baseline anchors verified: 4
         banks x 1024 sets x 12 ways x 64 B = 3 MiB, 6x2-way tag
         subbanks, 3x4-way data slices, 12-bit way/LRU vectors, 4 triads,
         MBIST 12-way control; target 4 x 1024 x 16 x 64 B = 4 MiB,
         8x2-way tag subbanks, 4x4-way data slices, 16-bit vectors,
         4x4-way quads.  Golden 12-way RTL untouched.
       * [x] D1a geometry-config generator behind default 12-way preset:
         `port/scripts/gen_l2_geometry.py` emits the committed default
         `design/sys/iop/include/t1_l2_geometry.vh` (relocated from
         `port/rtl` in D1b; `L2_WAYS=12`, 6 tag subbanks, 3
         data slices, 4x3 LRU, 3 MiB), verifies `--check` byte-exactness,
         and emits a target 16-way header (`L2_WAYS=16`, 8 subbanks, 4
         data slices, 4x4 LRU, 4 MiB); `l2-geometry-audit` validates
         header macros + RTL anchors, and `run_autodiff.sh` 12-way
         goldens remain bit-identical (l2t 25 expected/0 unexpected, l2d
         11/0, full 18/18 PASS).  No baseline RTL geometry was replaced
         yet.
       * [x] D1b generated-macro RTL migration under default 12-way:
         header relocated to `design/sys/iop/include/t1_l2_geometry.vh`
         (generator adds `L2_WAY_HI`, `L2_LRU_GROUP_HI`,
         `L2_MBIST_WAY_LO`, `L2_MBIST_CTRL_HI`; audit resolves literal and
         macro bounds).  Migrated `t1mem_l2t_core`/`t1mem_l2d_core`/FPGA
         wrappers, `bw_r_l2t`/`bw_r_l2d`, `scdata*` way vectors and masks,
         `sctag*` way vectors/LRU group widths and rotation, and MBIST
         way/control widths.  Golden-visible explicit subbank/slice
         instance names preserved.  Evidence: `make -C port
         l2-geometry-audit` PASS including 16-way-header elaboration of
         l2t/l2d cores; full `bash port/fpga/mem/run_autodiff.sh` 18/18
         PASS (l2t/l2d unchanged); `make -C port soc-lint` PASS;
         `soc-tsb-core` 30911-cycle and `soc-tsb-hw` 7412-cycle PASS;
         `vis2-unit` 579 and `tsb-tlu-unit-unit` PASS.  Explicit 6→8
         subbank / 3→4 data-slice / 4-way LRU / MBIST-case structural
         expansion remains D2.
       * [x] D2a model-level 16-way l2t/l2d unit gate:
         ``ifdef L2_GEOM_PRESET_TARGET`` adds behavioral+FPGA l2t
         subbankcd/ef, tag_way12..15, rid[5:2] 12..15 fuse select and
         `wr_en_subbank[7:6]`; `bw_r_l2t` exposes target-only tag ports;
         new `tb_t1mem_l2t_16way.v` checks all 16 one-hot ways, both
         wrdata buses, BIST way 15, paired way 14 and fuse IDs 0..15;
         `tb_t1mem_l2d.v` is geometry-header driven and its target 16-bit
         behavioral log is byte-identical to the 12-way golden while the
         target FPGA diff matches the l2d spec (11 expected/0 unexpected).
         `make -C port l2-16way-unit` and `l2-geometry-audit` PASS;
         full 18/18 `run_autodiff.sh` PASS, `soc-lint` PASS,
         `soc-tsb-core` 30911 and `soc-tsb-hw` 7412 cycles PASS.  Audit
         strips target-only blocks for baseline anchors.
       * [x] D2b-data-side 4-slice `scdata_subbank` target chain:
         `L2_FUSE_WREN_BITS` macro (6 baseline/8 target) propagated through
         `bw_r_l2d`, `t1mem_l2d_core`/FPGA, `scdata_subbank`,
         `scdata_efuse_hdr` (target rid/wren bits 6/7) and `scdata.v`;
         target `data_array_3` feeds `data_array_2`/`1`/`0` with nibble
         and fuse shifts; new `tb_scdata_subbank_16way.v` writes/reads all
         16 one-hot ways behavioral+FPGA PASS.  `make l2-16way-unit`,
         full 18/18 autodiff, baseline `scdata`/target `scdata`
         elaboration, `soc-lint`, `soc-tsb-core` 30911 and `soc-tsb-hw`
         7412 cycles PASS.
       * [x] D3 tag-side 16-way structural SoC integration + 17-alias
         eviction diagnostic (functional structural gate):
         ``ifdef L2_GEOM_PRESET_TARGET`` `sctag` adds `tag_way12..15`
         (8-subbank l2t), 4x4 `rr4_pick` LRU quads, 16-way tag/scrub/
         MBIST/arbctl/fill decoders, target 16-bit `zzpar32` tag/VUAD
         parity, target-only `sctag_vuad_hi` high-way used/alloc/valid/
         dirty sidecar with matching C1 read/C4 write timing, and fixed
         `sctag_vd_dp` dirty read reconstruction from the sidecar.
         `iop.v` now includes `t1_l2_geometry.vh` and uses
         ``[`L2_WAY_HI:0]`` for all four sctag<->scdata way_sel wires
         and eight port bindings (found via D3 bring-up: the old
         `[11:0]` seam dropped way12..15 stores/readbacks); audit
         anchors updated.  New `l2-16way-core-build` target compiles
         the target full-core `cmp_top_env_l2t16.vvp` with target header
         first and separate manifest; `l2-16way-diag` runs target
         full-core capacity/round-trip checks.  `mem_evict17.s`
         (first-pass eviction census: target=1, baseline=5) and
         `mem_evict17_rt.s` (7-line round-trip 17/17) added; full-chip
         bench memory model generalized (`axi_sram_model` 8-way sparse
         sets, `dram_be_adapter`/`cmp_top_env` 20-bit PA[25:6] line
         index for PA 0xf0400000).  Evidence: target
         `l2-16way-core-build` PASS (143268 instances), target
         `l2-16way-diag` capacity `write-backs=1` + round-trip
         `write-backs=17 words-checked=17` PASS; baseline
         `mem_evict17` `write-backs=5` + `mem_evict` `write-backs=16`
         PASS; `l2-geometry-audit`/`l2-16way-unit` PASS, full 18/18
         `run_autodiff.sh` PASS, `soc-lint` PASS, `soc-tsb-core` 30911
         and `soc-tsb-hw` 7412 cycles PASS, `soc-sim` 8736 cycles PASS,
         `axi-l2mem-unit`/`axi-stress-unit` PASS.
       * [x] D3 closure synthesis/PnR flow pass (do not switch default
         board geometry yet): repeatable target lanes
         `l2-16way-soc-flist`/`l2-16way-soc-synth`/`l2-16way-soc-pnr`/
         `l2-16way-soc-timing-signoff` use `gen_fpga_ys.py
         --prepend-incdir` (target header first; generated script diff
         vs baseline = include dir + JSON path only).  Scope boundary,
         documented in `port/L2_GEOMETRY_PLAN.md`: the board top does
         not instantiate `iop`/`sctag`/`scdata`/L2 arrays at all, so
         target board PnR is signoff of the same board-top scope as
         R45/R47, not of a 16-way L2; a true L2-inclusive timing lane
         needs a larger-device/reduced-config L2 harness and is not
         claimed.  Target 16-way L2 block synthesis IS proven by
         `make -C port l2-16way-l2-synth` PASS: `scdata_subbank` 144
         DPX9B (baseline 108) in 21.31 s, full `sctag` 256,421 cells /
         32 DPX9B / 1,314 RAM16SDP4 in 698.72 s.  Target seed-pinned
         board PnR evidence is in `port/DIAG_STATUS.md` round 56.
         Closed since then: target high-way VUAD diagnostic readback is
         CLOSED (round 59, high-bank diag space + no-clobber contract)
         and its MBIST coverage is CLOSED (round 61 A: march write +
         parallel 10-bit compare, `mbist-vuad-hi-unit` PASS - known
         documented limitation: fail-capture registers describe the low
         bank only and have no CSR read path).  L2 data/tag path
         consistency across all four banks is CLOSED (round 61 B,
         `l2-bank4` PASS on both geometries).  Still open: L2-inclusive
         timing harness (the round-61 C feasibility analysis says the
         reduced-geometry harness is NOT economically buildable - see
         port/DIAG_STATUS.md round 61 C), and the board candidate
         decision keeping R45 candidate / R47 functional baselines
         unchanged.
   - VIS 2.0 subset independent lane (G) started:
       * [x] G0 standalone integer helper `port/rtl/t1_vis2_int.v`:
         EDGE8/16/32 (+N/L/LN) masks/CC, ARRAY8/16/32, BMASK
         (GSR.MASK write), BSHUFFLE with GSR.MASK nibbles, unsupported
         OPF flag; `port/tb/tb_vis2_unit.v` 67 checks PASS
         (`make -C port vis2-unit`).  Kept independent of the shared
         FPU pipeline/FPU concurrency anomaly; plan in
         `port/VIS2_PLAN.md`.
       * [x] G1a standalone decode classification module
         `port/rtl/t1_vis2_decode.v` for the G0 subset: EDGE/ARRAY/BMASK
         EXU-int register class, BSHUFFLE FP-reg class, GSR mask/CC effect
         flags; `tb_vis2_unit.v` exhaustive 0..511 OPF sweep has 17 legal
         /495 illegal and 579 checks PASS matching `t1_vis2_int.supported`.
       * [x] G1b wire decode/GSR/EXU-FFU execution into core pipeline +
         illegal-VIS2 trap and pipeline/retire tests behind
         `-DT1_VIS2_SUBSET` only (separate `-vis2` build tree; default
         R45/R47 images unchanged):
         * IFU `t1_vis2_decode` classification drives EXU int-class
           (`vis2_int_d/vis2_setcc_d/vis2_opf_d`) result/CC and integer
           rd/vld/setcc controls; unsupported OPFs stay on FFU
           illegal-VIS trap path.
         * EXU `t1_vis2_int` E-stage result override + ECL 64-bit XCC /
           low-32 ICC override; FFU legal table accepts the 17 subset
           OPFs, int-class is no-frf / no-FRF-write, BMASK updates the
           existing per-thread GSR storage via M->W->W2 data, BSHUFFLE
           runs in `sparc_ffu_vis` with per-thread GSR.MASK at its own
           tid.
         * New 4-thread `port/diag/vis2_subset.s` covers per-thread
           BMASK->GSR->BSHUFFLE isolation, EDGE8/8L/8N result+CC
           (XCC/ICC), ARRAY8/16/32, BMASK sum, and annulled delay-slot
           BMASK; `port/diag/vis2_illegal.s` emits OPF 0x00c and must
           trap through tt=0x10 vector `fff0000200`.
         * Evidence: default `make -C port vis2-unit l2-geometry-audit`
           PASS (579 checks); default core1_rtl.f SHA-256 unchanged
           `dd567323...0ce1fe`; default `icarus` PASS and 4-thread
           `mt_boot_smoke` PASS (`/tmp/opencode/G1b_*.log`); target
           `make -C port vis2-diag` PASS (4-thread legal `thread_status=
           000000000000000f` + illegal tt=0x10 trap); target SMT1
           compile + legal diag PASS
           (`/tmp/opencode/G1b_vis2_smt1_*.log`).
       * [x] G2 full-core VIS2 subset diagnostics - CLOSED round 62 A
         with measured findings; the subset build flag `T1_VIS2_SUBSET`
         STAYS deliberately (it is load-bearing and the removal clause
         is withdrawn):
         G2-a real L1/L2 CMP validation PASS (`vis2_g2_smoke.s`,
         4-thread, cmp_top_env); G2-b PEF/FEF legality PASS
         (`vis2_g2_fpu.s` - int-class opcodes are fp-enable-gated as
         designed, both PEF=0 and FEF=0 trap tt 0x20 with unchanged
         dest/GSR; measured architecture note: post-done PSTATE.PEF
         restores the PRE-TRAP value from TSTATE, tlu_tdp.v:727-731);
         G2-d BMASK->BSHUFFLE tight dependency + 2-thread cross-thread
         isolation PASS (`vis2_g2_dep.s`); G2-e joint TSB walker +
         16-way L2 + VIS2 BLOCKED - no harness exists and cannot exist
         without an owner-level iop.v change (TSB_HW_EN never reaches
         the full-chip iop; iop.v has no tsb_* ports); the 16-way+VIS2
         half alone PASSes (`vis2-g2-l2t16-diag`).
         OPEN measured RTL gaps, reported with evidence, NOT fixed
         (owner decisions): G2-c VIS FRF-write CE rollback is imprecise
         AND non-suppressing - tt 0x63 fires exactly once and retry
         yields the correct value, but the trap PC is the next
         instruction and the destination FRF is already committed when
         the handler runs (the FFU internal reissue path completes the
         reissued op before the trap is delivered; red-by-design
         vehicle `vis2_g2_ecc.s`, kept out of regressions).
         Also measured: the pre-existing vis2_subset.s is not
         cmp_top_env-compatible (boot-window operands land in the
         zeroed RAM window through the truncated 32-bit address) - it
         remains a tb_diag-only vehicle, documented round 62.
   - P0 simulation main-memory store fix (round 57, review item 1):
       * [x] `port/env/axi_sram_model.v` rewritten from a 1024-set x
         8-way set-associative hash to a chained hash over the FULL
         40-bit line PA (PA[39:6]): 16384 buckets, 32768 entries, no
         eviction, no recycling.  Two distinct lines can no longer
         alias, so main memory cannot silently lose a line.
       * [x] Pool exhaustion is a FATAL overflow (`$fatal(1)`, rc=1), not
         a silently dropped write; a fresh entry is allocated with
         zeroed data AND zeroed ECC (enforced in `alloc_line`).
       * [x] New bench `port/tb/tb_axi_mem_store.v` + lanes
         `axi-mem-store-unit` / `axi-mem-store-overflow` (in
         `regress-unit`): 64 old-set aliases all retained (the old model
         kept 8 - RED-before proven), same-bucket chain lines
         independent, fresh allocation clean in bytes AND ECC, overflow
         FATAL.
       * [x] `port/scripts/soc_timing_signoff.py` v2.1.0 hardened and
         wired into both board signoff lanes (`soc-timing-signoff`,
         `l2-16way-soc-timing-signoff`): independent expected clock
         frequencies, strict unconstrained-clock/hold handling,
         slack-based critical-path selection (half-cycle paths are not
         hidden behind longer full-cycle ones), and SHA-256 provenance
         for report/netlist/SDC/CST/build-config + tool version.
       * [x] Write-back scoreboard switched to the full 40-bit PA
         (`port/env/dram_be_adapter.v` / `port/env/cmp_top_env.v`):
         `wb_idx` is now 160 bit (40 bit per bank = the full byte PA of
         the committed line); the AXI backend carries the PA directly
         (`{wline_pa[33:0], 6'b0}`, the boot-window case keeps its old
         encoding) and the checker takes it as
         `base = eidx[40*bk +: 40]` instead of guessing a window base
         from a truncated index; the recorded-store lookup stays
         `scb_pa[i] == base + 8*w`.  The legacy `dram_l2mem` model keeps
         its truncated 20-bit line index on purpose (it models a fixed
         boot/RAM window, not the full PA space) and the adapter prints
         a one-time NOTE saying so.  Evidence: before/after on the same
         `mem_evict` bench give the same verdict and the same counters
         ("SCB SUMMARY write-backs=16 words-checked=16 data-mismatch=0
         mem-mismatch=0 overflow=0", 0 SCB FAIL / 0 SCB NOTE), and the
         after run prints the full PA per write-back ("WB ch=0 idx=0
         reg=0 pa=00f0000000"); `make -C port regress-axi-stress` rc=0
         (backpressure, retry recovery and the fatal-wedge case).
    - [x] P0b IRF half-cycle timing margin recovery (review item 4) -
      IMPLEMENTED round 60 as the negedge one-hot pre-decode in
      port/fpga/mem/t1mem_irf_core_fpga.v (commit a23867f), with the
      same-cycle-save coverage that the path never had (tb_t1mem_irf
      cases 1-10).  Behavioural gates green: sram-autodiff in
      regress-unit rc=0, regress-core rc=0.  Multi-seed timing sweep:
      per-seed before/after at seed 2 - BEFORE 13.481 MHz SIGNOFF FAIL
      (negedge->posedge IRF half-cycle critical path, arrival 37.090 ns,
      routing-dominated), AFTER 34.667 MHz SIGNOFF PASS (+9.667 MHz
      margin; the worst path moved to the ALU-bypass->ITLB
      tte_data_ram FULL-cycle path and the IRF half-cycle no longer
      appears in the worst-path report).  The sweep across seeds 3-6 on
      both trees is finishing; the before/after pair on the same seed
      is the only valid comparison, and a single-seed number is
      explicitly not a frequency claim (seed-2 alone swung 13.5 -> 25.9
      MHz across netlist generations).  Full evidence in
      port/DIAG_STATUS.md round 60.  Original facts measured on the
      on-disk reports, kept below for the record:
       * The target 16-way SoC build PASSES the 25 MHz gate:
         `port/build/sparc-smt4-fpu1/l2_16way/soc_fpga/soc_fpga.report.json`
         gives core_clk 25.893 MHz against the 25.000 MHz constraint
         (+3.5% margin) and `clk_IBUF_I_O` 1044.932 MHz against 50 MHz;
         `make -C port l2-16way-soc-timing-signoff` on that report prints
         "SOC TIMING SIGNOFF PASS" with half-cycle slack +0.690 ns.  The
         earlier "the target build fails the 25 MHz gate" wording was
         WRONG and is corrected here: the target build passes, but with
         almost no margin, and it is 28% below the R47 functional
         baseline (36.067 MHz on the same board scope, whose worst path
         is a FULL-cycle path).
       * The worst path is a half-cycle path in the FPGA IRF model:
         negedge core_clk -> posedge core_clk, start
         `soc.u_cmp.sparc0.exu.irf.core.u_wr1_idx_neg.g_ff[3].u_ff`, end
         `soc.u_cmp.sparc0.exu.irf.core.odds_w.0.12` (BRAM data input),
         arrival 19.310 ns / required 20.000 ns, logic 1.848 ns (4 LUT
         levels), ROUTING 17.197 ns (one 9.72 ns hop), setup 0.034 ns.
         The dominant term is routing/fanout, not logic depth, but the
         hop-by-hop decomposition of the netlist corrects the first
         reading of it: the 7-bit index net `thr_rd_w_neg[3]` costs only
         3.315 ns; the 9.72 ns hop is the FANOUT of a SHARED
         PARTIAL-COMPARE result (a LUT3 that compares two index bits and
         whose I0 is the negedge-staged write enable) driving the eight
         per-slice combine LUTs of the 576-bit save-bypass mux
         (`port/fpga/mem/t1mem_irf_core_fpga.v:487-517`).  Yosys folded
         the staged enable into that compare LUT, so the enable and the
         index share the same high-fanout net.  A plain "register the
         index compare" therefore does NOT remove the hop from a
         half-cycle - it only moves it to the posedge->negedge half.
       * Leading candidate (design reviewed in full, NOT yet implemented):
         NEGEDGE ONE-HOT PRE-DECODE of the staged write destination.
         The 32 save slices have unique register offsets (globals gk=0..7,
         odds 8+gk, locals 16+gk, evens 24+gk), so the 5-bit register field
         of the staged write destination can be decoded into 32 one-hot
         bits per write port at the negedge and REGISTERED; the save mux
         then selects on the registered hit bit instead of comparing the
         7-bit index on the half-cycle.  The tid part of the compare
         stays exact by comparing against the ALREADY STAGED tid flops
         (`thr_rd_w_neg[6:5]`), not the live ones, so the reset-replay
         corner is preserved; under the board's `SPARC_1THREAD` build the
         tid mask is 0 and the compare folds away.  `rst_tri_en` must
         stay a LIVE gate at the commit edge (`~rst_tri_en |
         ~rst_tri_en_neg`), and the `wr2 > wr1 > active_window` mux order
         and the active-window commit order must not change.  Cost:
         +64 DFF, ~+/-100-200 LUT4, 0 BSRAM (board budget today: LUT4
         90,374/138,240, DFF 33,210/138,240, BSRAM 123/340, RAM16SDP4
         223/17,280).  Runner-up alternatives, in order: O2 local
         per-slice compare with duplicated index flops (risk: Yosys
         re-shares the partial and erases the gain), O3 posedge
         pre-decode of the hit (bigger gain but fans comparators onto
         the EXU's combinational ECL/RML outputs), O4/O5 fanout and
         commit-decode cleanups, O6 SMT1 compare-width cleanup.
       * Expected effect and its uncertainty: the residual half-cycle
         floor becomes the negedge-staged data/enable distribution to
         32 spread slice muxes plus the active-window commit
         CE/data network, which is the same family that measured
         14.064 ns in the R47 seed-4 report
         (`u_wr1_data_neg.g_ff[31]` -> `globals_w.0.10`).  So the
         expectation is roughly 13-16 ns (about 31-38 MHz) instead of
         19.31 ns (25.9 MHz) - but the report only exposes the single
         worst path per clock and the next slack bin already starts at
         2.636 ns with many endpoints, so a data/commit path could be
         sitting near 18-19 ns in this placement, and fixing one
         slice/port only exposes the next.  Only a P&R sweep can settle
         it: the same target netlist already reported 27.112 MHz on one
         run and 25.893 MHz on another, so a single seed proves nothing
         (>=3 seeds, preferably 5, on the SAME seed set before/after).
       * Coverage gap found in the same pass: `tb_t1mem_irf.v`'s
         `do_gswap`/`do_lswap` clear all write enables before swapping,
         so NO existing test commits a write on the same posedge as a
         window save - i.e. the exact path being changed is untested.
         New cases are required (write staged at the save-edge negedge
         into the same thread/region, both ports on the save edge,
         `rst_tri_en` gating, r0 write dropped, back-to-back same-thread
         swap+write X) before the change is trusted.
       * Decision: implement in a DEDICATED lane (not inside a closure
         round).  The 16-way target already passes the strict signoff
         gate (there is no failing gate to unblock), the change is
         timing-motivated with a real behavioural risk surface (same-edge
         save visibility, live `rst_tri_en` gating, `sehold` semantics,
         reset-replay), and it needs a multi-seed x ~55 min P&R sweep to
         prove anything.  Gates when it is taken up: `make -C port
         sram-autodiff` (the `irf` case compares the FPGA model against
         the behavioural model AND the golden), `make -C port
         soc-sim-memimpl` in both SMT4 and SMT1 (the board image is
         SMT1), `regress-core` with MEM_IMPL=fpga, then
         `l2-16way-soc-timing-signoff` over at least three seeds.
   - [ ] A I$ 4->8 way, B DTLB 64->128 entry, E L2 4->8 bank remain
     queued per roadmap (B prerequisite replacement semantics closed in
     P1-1; A/E still wait on FPGA baseline/AXI backend stability).

   - Full-configuration combination regression (review item 2) -
     IMPLEMENTED round 60 C / round 62:
       * [x] `port/scripts/run_config_matrix.sh` + lane targets: 7 build
         configurations x the full MMU/AXI/atomic/L2/ECC lane set, each
         cell in its own build tree (BUILD_ID=cfgmatrix-<cell>), lane
         parameters are the proven regression ones.  MEM_IMPL=fpga is
         deliberately not a cell (it does not change the full-chip
         netlist).
       * [x] Matrix-found configuration holes, now CLOSED:
         FPU=0 full-chip env did not elaborate (commit 2df3841);
         SMT=1 false RED from the undriven lsu_stb_empty[3:1] Z in the
         SMT1 LSU branch - bench made configuration-correct (commit
         fc68b93), upstream RTL tie-off reported not fixed.  With the
         fix the smt1 lanes pass end-to-end (mmu_xlate rc=0, drained
         census core=1111 deepq=1).
       * [x] Lane-parameter corrections (mmu_shoot is CORES=2/8-thread
         only; ras_4bank_clr needs 100000 cycles on the AXI backend)
         commits b0a2a8d/b1563fa - run-level, not design reds.
       * [x] The final authoritative full-matrix re-run COMPLETE
         (matrix3 rc=0: 52/52 lanes PASS across 7 cells, zero
         red/timeout/infra/not-run; verdict table in DIAG_STATUS.md
         round 60 C).  Regression chain rc=0 end-to-end and P0b seed
         sweep verdicts recorded in round 62 amendment D.
       * [x] round-62 review: matrix script fake-PASS hole CLOSED
         (commit a7ef990) - worker-abnormality detection, exact-one-
         record accounting, PASS/FAIL/TIMEOUT/INFRA_ERROR/NOT_RUN
         verdict classes, mock-validated fail-closed.
   - OS-boot gap item P0-4 synthetic workload half (review item 5) -
     IMPLEMENTED round 62 B (NOT an OS boot; no OS image/loader/kernel
     exists or is claimed):
       * [x] `ospg_oswalk` software TSB walk over 8K/64K/4M pages:
         53 accesses, 6 DMMU-miss traps, 47 TLB hits, hit/fallback
         7.83, every mapped VA returns its own pattern.
       * [x] `ospg_tsb_idxw`: software walk honours the (9+N)-bit
         descriptor; the HARDWARE walker is fixed at TSB_IDX_W=9 and
         falls back for size>0 - an OS using hw-walk assist must keep
         tsb_size=0.  Aliasing caught by TTE tag compare, never wrong
         data.
       * [x] `ospg_pgszill`: 512 KiB/32 MiB through the TSB walk reject
         with tt 0x30 (data_access_exception), not tt 0x10.
       * [x] `ospg_lockall` MEASUREMENT, round-62 RECLASSIFIED as
         spec-conformant (Supplement Table 13-2 p.183): overwriting
         the last entry with all entries locked is the documented
         architectural software-contract behavior; the hardware
         walker's lock-aware rejection is the deliberate safer policy
         of the new extension.  No RTL defect; both paths preserved.
       * [x] lane targets `ospg-diag` / `ospg-unit` / `regress-ospg`;
         soc-tsb-core/hw/smp and the unit benches cross-checked PASS.
       * [ ] The OS-boot gap-map P0 items that require real platform
         work remain open exactly as round 59b states: payload loader,
         DDR/PHY, physical board, Linux/hypervisor - none claimed.

## Round-62 amendment status (user review corrections, commit a7ef990+)

- [x] VIS2 G2-c reclassified: spec-conformant disrupting after-completion
  CE trap (Supplement ch.12 p.118); test expectation fixed, RTL
  untouched; vis2-g2-ecc-diag GREEN and now inside vis2-g2-diag.
- [x] ospg_lockall reclassified: spec-conformant (see above).
- [x] ras_4bank_clr AXI root cause closed: stale dual-delivery
  expectation (fast-memory artifact, round-14/15 evidence) plus a
  0x2000-iteration poll budget that costs ~2.4M cycles at AXI latency;
  now the ras_ceue contract + 0x40 budget.  Validated rc=0 on AXI.
- [x] timing signoff fail-open holes closed (v1+v2): finite-float
  everywhere, missing/empty/contradictory report fields fail closed,
  all-path validation before worst-path selection, cross-clock paths
  unsignable in strict mode, setup/Fmax-only scope classification.
  10 negative fixtures + real report validated.
- [x] AXI write contract enforced: AWLEN/AWSIZE/AWBURST/WSTRB/WLAST/
  64B-alignment violations fatal; negative matrix in regress-unit as
  axi-mem-contract-neg.
- [ ] sparse dynamic page memory (hundreds of MiB) for the OS stage -
  replaces the 2 MiB line pool; prerequisite for the OS simulation
  platform.
- [ ] OS simulation platform (next major phase): sparse memory, ELF
  loader, real firmware entry, platform memory map, sun4v hypervisor
  basic services, UART console; TSB_HW_EN=0 for first Linux boot;
  Linux-compatible TSB mode (tag/ctx/lock/invalid ABI per Linux
  sparc64 tsb.h) is a separate later item - do not widen TSB_IDX_W as
  a substitute.
- [ ] follow-up ECC lanes: UE injection, FP-store-before-completion,
  persistent-ECC repeat injection.
