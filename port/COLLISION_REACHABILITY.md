# Collision-reachability analysis per memory type (round 29, TODO 7.3 item B)

Binding review requirement (TODO 7.3.B): the rounds 18-23 conversion
delivered *logical primitive extraction*, not a synthesizable hardware
contract.  Required next step, verbatim:

> Next step: collision-reachability analysis per type - guarantee
> old-data, guarantee new-data, or prove controller-side collision
> impossibility.

This document is that analysis.  For each of the 18 converted memory
types it answers four questions with controller-side file:line evidence:

1. **Reachability**: can a read/lookup and a write to the SAME entry
   coincide in one cycle in real operation (as opposed to the artificial
   golden-bench stimulus, which drives every combination)?
2. **Contract**: if reachable, which outcome does the rest of the
   machine depend on (old data / new data / masked-or-bypassed)?
3. **Resolution**: what the FPGA inference model implements, and why
   that is legal for hardware.
4. **Residual risk**: what is NOT proven.

Evidence was gathered in four parallel controller-side recon passes
(round-29 lanes A1-A4); quotes below cite current-tree RTL.

Verdict classes:

- **UNREACHABLE** — controller structurally excludes same-entry
  coincidence.  Any convenient collision outcome is legal in the FPGA
  model.
- **REACHABLE-OLD** — collisions occur in real operation and the machine
  tolerates/requires old data (typically because a bypass network
  forwards the newer value externally).
- **REACHABLE-NEW** — collisions occur and the architecturally correct
  outcome is the incoming data (write-through).
- **REACHABLE-MASKED** — collisions occur but are architecturally
  unobservable (external valid bits / squash masks / dedicated bypass).
- **UNPROVEN** — neither exclusion nor tolerance proven; conservative
  resolution chosen and risk carried.

---

## Summary matrix

| type | array | verdict | collision outcome implemented | key evidence |
|---|---|---|---|---|
| rf32x108 | L2 VUAD 32x108 | REACHABLE-OLD | uniform OLD (natural sync-write/async-read) | vuad_sel_c2/c4 bypass network (sctag_vuaddp_ctl.v:176-203) |
| rf16x160 | L2 IQ/OQ, FPU inq, scbuf, mra 16x160 | REACHABLE-OLD | uniform OLD | iqctl:406 / oqctl:1178-1204 / fpu_in_ctl:433 bypasses |
| rf16x128d | L2 miss-buf data 16x128 | UNREACHABLE | natural OLD | mbctl.v:2623-2624,2703-2704 "read and write in same cyc not allowed" |
| rf32x80 | STB data / TSA / scpd 32x80 | STB UNREACHABLE; TSA/scpd UNPROVEN | uniform OLD + documented residual | lsu_stb_rwctl.v:470-476,769-785 (bug3610/bug4988) |
| rf32x152b | LSU DFQ 32x152 | REACHABLE-NEW | NEW (write-through bypass) | lsu_qctl2.v:1765-1767 lookahead rptr; core:169-185 |
| rf16x32 | icv/dva valid bits 512b | REACHABLE-MASKED-no-bypass | uniform OLD (architectural resolution of X) | fcl.v:1444-1452; lsu_dctl.v:2718-2794 |
| cm16x40 | L2 miss-buf tag CAM | REACHABLE-MASKED | no X-mask compare (don't-care) | mbctl.v:787-808,1020,1034-1045 |
| cm16x40b | fb/wb/rdma tag CAMs | REACHABLE-MASKED | natural compare (don't-care) | fbctl:756, wbctl:478-496, rdmatctl:267 |
| scm | store-buffer CAM 32x45 | UNREACHABLE | natural | bw_r_scm.v:28-30 contract; negedge-write ordering |
| dcm | L2 directories 4x64x32 x8 | REACHABLE-inherent (inval=lookup) | pre-write compare + sync write | core:400-405,750-758,803-810 |
| tlb | itlb/dtlb 64x(59+43) | UNREACHABLE (controller arbitration) | natural | lsu_dctl.v:1382,1538-1549; ifu_fcl.v:1147,1177-1180 |
| dcd | L1 D$ data 4x128x144 | UNREACHABLE | natural | memref_e exclusion lsu_dctl.v:2701-2745 |
| icd | L1 I$ data 4096x34 | UNREACHABLE | natural | inst_access_bf complementarity fcl.v:1354,1396-1434 |
| idct | ict/dtag/mamem 512x33 | ict/dtag UNREACHABLE; SPU MAMEM UNPROVEN | natural OLD + documented residual | spu_maexp.v:115-121 historical collision |
| l2t | L2 tag 12-way 344Kb | UNREACHABLE | natural | arbctl.v:1569-1571 rd = ~wr; single index pipeline |
| l2d | L2 data 30.7Mb/chip | UNREACHABLE | natural | single access stage + stop_1_cyc; scdata.v:522-539 checker |
| irf | integer RF 768x72 | REACHABLE-DONTCARE (bypassed) | natural FF-array | exu_byp.v:414-476 forwarding muxes |
| frf | FP RF 256x39 | UNREACHABLE (double-excluded) | zero on coincidence (POR-variant outcome) | ffu_ctl.v:1416-1417 wen &= ~ren |

---

## 1. rf32x108 — L2 VUAD array: REACHABLE-OLD

Read port launches from pipeline stage PX2 (`arbctl_vuad_acc_px2`,
`sctag_vuad_ctl.v:247,261`); write port is the *older* instruction's C4
update (`sctag_vuaddp_ctl.v:330-359`).  These are independent pipeline
stages of different instructions in the same cycle — same-index
coincidence is structurally possible and normal.

The machine does not rely on the array returning new data: the L2
maintains a full bypass network `vuad_sel_c2/c4/wr` comparing the read
index against in-flight C2/C3/C4/C5 write indices
(`sctag_vuaddp_ctl.v:176-203`) and muxing forwarded data ahead of the
array output (`sctag_vd_dp.v:119-124,155-170,218-220`;
`sctag_ua_dp.v:123-169`).  The behavioral core's R14 comment documents
the same conclusion: silicon collision outcome is OLD data and the
bypass exists precisely because of that.

Important correction to earlier belief: the behavioral model does NOT
uniformly produce OLD in simulation.  The golden matrix shows NEW for
M07/M31 (write process won the Icarus scheduler race) and OLD for
M29/F01/F02, plus stale-hold artifacts when only wrdata changes
(HOLD cases) — the read process sensitivity list excludes the array.
This mixture is a simulation artifact, exactly the process-order
dependence the review flagged for dcd.  The FPGA inference model
implements uniform OLD, which is both the documented hardware contract
and the natural outcome of a synchronous-write/asynchronous-read array.
Auto-diff status: PASS with exactly 2 documented exceptions (M07, M31).

## 2. rf16x160 — queue arrays: REACHABLE-OLD

Same-entry coincidence is reachable in the FIFO usages and the
controllers know it: each consumer implements an explicit equality
bypass that forwards the new write data — IQ `sel_c1reg_over_iqarray`
(`sctag_iqctl.v:406`), OQ (`sctag_oqctl.v:1178-1204`, comment "the array
read data is not going to be correct.  In this case, the write data
needs to be forwarded"), FPU inq `inq_bp` (`fpu_in_ctl.v:433`).  Array-
level contract is therefore OLD.  scbuf WB/RDMA allocations are
structurally excluded (write target is the first invalid entry, read
targets valid entries only); scbuf FB and TLU mra same-entry cases are
not individually proven but share the array, so the OLD + external-
responsibility resolution covers them.  rd_clk/wr_clk are the same rclk
in every T1 instantiation (traced at all 16+ sites).

## 3. rf16x128d — L2 miss-buffer data: UNREACHABLE

Controller excludes coincidence explicitly: `l2_pick` qualified with
`~mb_rewrite_en_c8` (`sctag_mbctl.v:2623-2624`), `dram_pick_prev` with
`~mb_rewrite_en_c7` annotated "read and write in same cyc not allowed"
(`:2703-2704`); newly inserted entries cannot be read before c10
(`:1834-1836`).  The behavioral X-injection on collision/zero-wordline
is sim-only pessimism.

## 4. rf32x80 — STB data / TSA / scpd: split verdict

STB data: UNREACHABLE — two historical silicon bugs document exactly
this hazard and the guards are present: bug3610 kill-write-valid
(`lsu_stb_rwctl.v:470-476`) and bug4988 read-enable qualification
(`:769-785`).

TSA trap stacks and tlu_scpd: UNPROVEN.  Read (D/M stage) and write
(W2/G stage) of the same thread/entry across different instructions are
not structurally excluded and no bypass exists; behavioral injects X.
Conservative resolution: uniform OLD — for same-thread ordering the
younger reader must not see a partially-written trap state, and OLD is
the outcome consistent with program-order.  **Residual risk carried:
if a same-entry collision is both reachable and requires NEW, the FPGA
model is wrong for TSA/scpd.**  No evidence of such a consumer was
found (consumers read raw without forwarding), which is precisely why
OLD-vs-NEW must be resolved by ordering arguments rather than bypass
existence.  Follow-up item: directed same-address TSA/scpd test.

## 5. rf32x152b — LSU DFQ: REACHABLE-NEW

The DFQ read address is the *lookahead* pointer: in the pop cycle rptr
advances combinationally to rptr+1 (`lsu_qctl2.v:1765-1767`), which can
be exactly the slot being rewritten this cycle.  The architecturally
correct outcome is the incoming entry — write-through NEW — implemented
in both behavioral (`t1mem_rf32x152b_core.v:169-185`) and the FPGA
model.  This is the one type where NEW is the contract.

## 6. rf16x32 — icv/dva valid bits: REACHABLE, X resolved architecturally

Fetch read vs invalidate/ASI-write (icv) and load-E read vs
fill/snoop-write (dva) can coincide at the same set (`sparc_ifu_fcl.v`
1444-1452 even carries a CACHE_CONTENTION sim monitor on the twin icd).
Consumers (`icv_itlb_valid_f` → tag compare; `dva_vld_m` → lsu_tagdp)
have NO bypass.  Behavioral merge table: 00→0, 01→X, 10→0, 11→1.

The X is not a hardware contract.  Resolution (orchestrator decision):
uniform OLD.  Justification: (a) fill/validate direction — OLD means
the colliding load misses and orders behind the completing fill; NEW
would expose a hit on data not yet in the array (coherence violation);
(b) invalidate direction — OLD means the load observes pre-invalidation
state, TSO-defensible since the load orders before the invalidating
store; note the behavioral non-X outcome for 10 is 0 (invalidate
visible immediately), so OLD is the one directionally-different choice
and it is the conservative one for correctness-critical ordering.
Documented as a divergence class in the auto-diff spec.

## 7. cm16x40 — L2 miss-buffer tag CAM: REACHABLE-MASKED

C2 write allocate coincides with PX2 lookup by construction; the write
targets an invalid slot (`mb_write_ptr` from `~mb_valid`,
`sctag_mbctl.v:787-808`), the hit vector ANDs `mb_valid` (`:1020`), and
a C3→C1 bypass supplies the correct hit for the in-flight insertion
(`:1034-1045,1106-1112`).  X-conflict masking in the behavioral compare
is sim-only; the FPGA model implements plain equality (case-equality
`===` in the model source, which is bitwise equality in synthesis and
additionally prevents X-poisoning of never-written entries in unit
simulation).  Round-29 refinement: because arrays are never
initial-initialized, never-written entries do not compare equal to key
0 in the unit model — in the system this is invisible because lookup
hits are ANDed with the external valid bits, which are 0 for
never-written entries (same written-before-valid ordering as all CAMs).

## 8. cm16x40b — fb/wb/rdma tag CAMs: REACHABLE-MASKED

Same structure: writes target invalid entries, hit vectors AND the
external valid bits; wbtag additionally implements an explicit C4-write
vs C1-lookup bypass (`sctag_wbctl.v:478-496`).  Behavioral has no
conflict mask at all.  Natural compare implemented.

## 9. scm — store-buffer CAM: UNREACHABLE

The macro contract itself states "cannot write and cam the same entry"
(`bw_r_scm.v:28-30`).  Writes execute at negedge ordered before the
posedge compare of any younger load; per-thread slices are physically
disjoint (`{tid,ptr}` partitioning).  Valid bits live outside the array
(`stb_state_vld`) and squash invalid-entry noise.

## 10. dcm — L2 directories: REACHABLE-inherent, pre-write compare

Invalidation is not a separate operation — it is a side effect of the
CAM lookup itself (`inv_mask` qualified by cam hit clears valid,
`t1mem_dcm_core.v:400-405,750-758`), so "collision" between invalidation
and lookup is inherent and trivially consistent: lookup reports the
pre-clear state, the clear lands for following cycles.  Directory write
vs CAM overlap is possible across instructions (core logs sim-only
conflicts) with semantics: compare reflects pre-write state, write
lands later in the cycle.  A synchronous-write FPGA model with compare
from pre-write state reproduces exactly this.  Valid bits are inside
this array and carry rst_l/rst_warm clearing — reproduced as control
state.

## 11. tlb — itlb/dtlb: UNREACHABLE by arbitration

Controller enforces one TLB operation class per cycle: DTLB writes/
demaps/reads are gated `~memref_e` while CAM lookup requires memref_e
(`lsu_dctl.v:1382,1538-1549,1594,1617`); ITLB TLU access requires
`no_instacc_bf` while CAM requires `inst_access_bf` (`sparc_ifu_fcl.v:
1147,1177-1180,1319-1358`).  One deliberate overlap IS architectural:
auto-demap coincident with write — and the write dominates
(`t1mem_tlb_core.v:709-727`), reproduced exactly in the FPGA model.
Replacement state (used/locked bits, priority-encoder pipeline) is
logic inside the core, not memory — reimplemented as logic.

## 12. dcd — L1 D$ data: UNREACHABLE

The review's flagged case.  Controller evidence is now conclusive: a
functional load implies `memref_e=1`; both write sources (L2 fill
`dcfill_active_e`, STB drain `stwr_active_e`) require `~memref_e`
(`lsu_qctl2.v:1194-1216,2036`); diagnostic writes are also gated
`~memref_e` (`lsu_dctl.v:3732`); BIST is tied off; IOB access assumes
quiescence.  `dcache_rvld_e & lsu_dcache_wr_vld_e` cannot both assert
for real traffic.  The Icarus process-order alternation between the two
negedge blocks is therefore unreachable in operation, and the FPGA
model's uniform natural outcome (synchronous write, byte-masked per
9-bit lane) is legal.  This closes the review item: the alternation was
never a hardware contract because the collision itself is impossible.

## 13. icd — L1 I$ data: UNREACHABLE

Strict complementarity: fetch read requires `inst_access_bf`; fill
write requires `allow_ifq_access_icd_bf = ~inst_access_bf`
(`sparc_ifu_fcl.v:1354,1396-1398,1432-1434`).  ASI/fwd/MBIST operations
are command-type exclusive and stall the fetch pipe.  The FCL even
carries a sim-only CACHE_CONTENTION monitor (`:1444-1452`).  The all-X
collision output is sim instrumentation.

## 14. idct — ict/dtag UNREACHABLE; SPU MAMEM UNPROVEN

ict/dtag: same complementarity/memref exclusions as icd/dcd.
SPU MAMEM: exclusion is only by microcode state sequencing, and a real
collision once occurred under error/abort overlap — documented and
fixed by narrowing an abort condition (`spu_maexp.v:115-121`).  No
active assertion exists.  Conservative resolution: OLD; **residual
risk carried** and flagged for follow-up directed testing.  Contract
quirk: write data is live at the write edge (not captured), and read
output HOLDS when no read — both reproduced exactly.

## 15. l2t — L2 tag: UNREACHABLE

Tag read and write launch mutually exclusively (`arbctl_tag_rd_px2 =
~arbctl_tag_wr_px2 & ...`, `sctag_arbctl.v:1569-1571`); the 6 subbanks
share one index/way/enable pipeline register set — the array is
effectively single-ported per cycle.  Behavioral core itself drives X
on overlap.  The wayselect compare (lkuptag == tag[27:1]) is part of
the array contract and is reproduced in the FPGA model.

## 16. l2d — L2 data: UNREACHABLE

Single access stage per array per cycle; read/write exclusive by
`wr_en_d1`; back-to-back accesses structurally blocked by `stop_1_cyc`
and policed by a scdata checker (`scdata.v:522-539` "Illegal back to
back accesses").  way_sel is architecturally one-hot (checker at
`scdata.v:542-565`), making the dual-way-write path dead.  The word_en
RMW is internal logic, not a port collision.  Cycle-visible contract
reproduced: X on the read-access cycle output, valid data the following
cycle via decc_out_d1/keep_rd_out with one-cycle hold, daisy-chain OR.

## 17. irf — integer register file: REACHABLE-DONTCARE (bypassed)

Same-thread dependent-instruction collisions happen every cycle by
design (D-stage read vs W/W2-stage write of the same register); the
behavioral model emits X and the EXU bypass muxes forward the correct
data (`sparc_exu_byp.v:414-476`).  The array-level outcome is therefore
architecturally don't-care; natural FF-array behavior implemented.
Different threads never alias (TID in index).  W1/W2 same-dest and
back-to-back same-thread swaps are controller-violation cases with
X-injection — sim-only.  The phase artifact (read X during clock high)
is simulation detail: consumers sample at posedge when the low-phase
value is valid.  r0-forced-zero reproduced exactly.

## 18. frf — FP register file: UNREACHABLE, double-excluded

`ctl_frf_wen` is ANDed with `~ctl_frf_ren` in the controller
(`sparc_ffu_ctl.v:1416-1417`) AND the core suppresses writes when
ren_d1.  Coincidence outcome chosen: zero (the RTL_FF_POR_INIT-variant
behavioral outcome — defined-state resolution matching configuration-
initialized hardware).

---

## Cross-cutting conclusions

1. **Only one type requires NEW data on collision** (rf32x152b DFQ,
   write-through).  Three require/tolerate OLD with external bypass
   (rf32x108, rf16x160, irf — irf don't-care).  Everything else is
   unreachable or masked.
2. **Uniform OLD is implementable for free** in synchronous-write/
   asynchronous-read fabric arrays; NEW requires explicit bypass logic
   (implemented only in rf32x152b).  No type requires per-case X or
   mixed outcomes in hardware.
3. **Every X-injection in the behavioral models is either unreachable
   or masked** — with two UNPROVEN residues carried forward:
   rf32x80 TSA/scpd and idct SPU-MAMEM.  Both are conservatively
   resolved to OLD and need directed same-address testing as follow-up.
4. **Dual-edge access is never architecturally load-bearing**: in every
   type the negedge execute phase is a timing artifact of PH1/PH2 SRAM
   design; all controller inputs are flop-launched at posedge, so
   single-edge synchronous implementations reproduce the cycle-visible
   contract exactly.  The auto-diff harness verifies this per type.
5. The l2d X-on-read-access-cycle output behavior is part of the
   pipeline contract (consumer ignores that cycle) and is reproduced;
   it is a don't-care in hardware but kept for verifiability.
