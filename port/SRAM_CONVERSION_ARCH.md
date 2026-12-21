# SRAM/CAM Logical-Type Conversion Architecture

Design for TODO 7.2 SRAM/CAM abstraction (user-directed full conversion,
round 17). Inputs: `SRAM_SEMANTICS_MAP.md` (per-wrapper truth),
`RESET_SRAM_72_CENSUS.md` (inventory), oracle pass-1 review (round 17,
six corrections all incorporated), `port/tb/t1mem/COLLISION_TRUTH.md`
(measured Icarus behavior of the F1 family on unmodified RTL).

## 1. Equivalence bar

Strict bit-exactness is impossible in principle for members whose
collision outcome is a Verilog scheduler race (rf32x108/rf16x160/dcd).
The working bar, in descending order of strength:

1. **Unit-level**: post-conversion wrapper compiles into the same tb
   harness (`port/tb/t1mem/`) and reproduces the pre-conversion golden
   BIT-EXACTLY for every pattern. This is the primary gate: it tests
   collision, stale-hold, mask, reset and idle behavior directly.
2. **Lane-level**: canonical regression lanes rerun post-conversion
   must produce bit-identical logs (modulo log-file paths) against the
   frozen round-15 references (`port/build/reference_logs_r15/` +
   SHA256SUMS.txt). Lane coverage of collision microbehavior is not
   guaranteed — the unit harness is the collision authority; lanes
   prove integration invisibility.
3. Where measurement shows the original behavior is itself
   input-pattern-dependent (rf32x108/rf16x160: OLD in some patterns,
   NEW in others — see COLLISION_TRUTH.md), the conversion must
   reproduce the SAME pattern-dependence, which falls out naturally
   from preserving the process structure (§2). No deterministic
   policy substitution is permitted: oracle review established that
   both deterministic-OLD and deterministic-NEW are sim-visible
   changes on Icarus.

## 2. Conversion shape: family protocol core + port glue

Per oracle review correction (A): the primitive is NOT a storage-only
timing-agnostic core. The cut is:

- **Primitive** (`t1mem_*`, in `design/sys/iop/srams/rtl/`, listed in
  `Flist.srams` — files outside `design/` are silently dropped by
  gen_filelist.py): the family protocol core containing the input
  capture flops, the storage array, the read/write always-blocks with
  their ORIGINAL sensitivity lists, ordering, blocking/nonblocking
  discipline and X-injection rules, and the RTL_L2_POR_INIT initial
  blocks. Icarus process wake-order is load-bearing for collision
  outcomes; keeping capture+array+read+write in ONE module preserves
  the intra-module ordering exactly.
- **Wrapper** (`bw_r_*` name and port list UNCHANGED — hierarchy and
  XMR paths preserved): pure combinational glue: sehold muxing where
  it lives outside capture, reset/rst_tri_en qualification, one-hot
  wordline decode (rf16x128d), dout zero/X gating, scan/BIST/fuse
  stubs, undriven `so`. Where the original capture flops already
  implement sehold internally (F1), the wrapper is a thin shell.

Parameterization: WIDTH/DEPTH/clock-count/mask-mode/collision-rule as
parameters ONLY where the family genuinely shares structure. F1's
three members differ enough (mask mode, wordline decode, collision
rule, clock count) that pass 1 implements one primitive per wrapper
type — the unification across types is a later-pass consolidation,
explicitly not a pass-1 goal. The "logical type" abstraction of TODO
7.2 is delivered by the conversion shape + parameterization points,
not by forcing unlike members into one parameterized module.

## 3. F1 family specifics (pass 2 scope)

| wrapper | instances in c2 netlist | notes |
|---|---|---|
| bw_r_rf32x108 | 64 (sctag VUAD x16 per sctag) | single clock, mod-4 interleaved word_wen, dual read addr mux INSIDE capture |
| bw_r_rf16x160 | 69 (sctag iq/oq, scbuf x48, fpu inq, TLU mra x2, JBI x10) | SEPARATE rd_clk/wr_clk — both ports kept (JBI sctrdq_fifo uses cclk/clk genuinely); word+byte mask |
| bw_r_rf16x128d | 4 (sctag mbdata) | decoded one-hot wordlines, collision/zero-wl X, rst_tri_en_d1 all-ones |

Measured collision truth (golden, unmodified RTL): rf32x108 fresh-
address collision OLD, same-address changed-data NEW, wrdata-only
stale-hold OLD; rf16x160 fresh-address OLD, rdptr-only-retrigger NEW,
wrdata-only stale-hold; rf16x128d all collisions X. Conversion
reproduces all of it by process-order preservation.

Instance-count correction vs census (oracle): 19 wrapper types / 367
instances in the c2 netlist (census undercounted TLU mra and JBI).

## 4. Non-negotiable integration rules

1. Wrapper module names, port lists, port widths unchanged. Exception
   requiring explicit handling: bench XMR `cmp_top_env.v` assigns
   `icv.idcv_ary`/`dva.idcv_ary` (bw_r_rf16x32 internals) — that type
   is F8, not pass-2 scope; when reached, either keep the array reg
   name inside the primitive and update the bench path, or provide a
   compatibility object. Decision deferred to that round.
2. Primitive sources live in `design/sys/iop/srams/rtl/t1mem_*.v` and
   are added to `Flist.srams` (`-v` library entries).
3. `rd_clk`/`wr_clk` never merged even when same-net (wake ordering).
4. FPGA/ASIC target branches (`T1MEM_FPGA`/`T1MEM_ASIC`) are per-
   primitive follow-on work AFTER sim-equivalence is proven for the
   whole type set; they must also supersede the dead `FPGA_SYN*`
   branches inside the same conversion or they will never elaborate.
   Synth targets implement documented collision policies; divergence
   from sim on collisions is documented as a target difference.
5. Scan/sehold/rst_tri_en behavior is constant in every lane (scan
   never exercised in cmp) — preserved structurally, verified only at
   unit level where drivable.

## 5. Verification protocol per pass

1. Unit: post-conversion wrapper + same tb harness → diff vs golden,
   must be empty. (Harness compiles the WRAPPER, so it tests the
   converted composition exactly.)
2. Baseline noise control: no-op rerun of the lane set on the
   unmodified tree must reproduce the frozen references (round 17
   measurement, in progress). Any nondeterminism discovered there
   disqualifies the log-diff instrument for the affected lanes.
3. Lanes (canonical configs, serialized per build dir, never two
   sweeps concurrently): fp_cmp proto (c1), ras_ceue proto (c1),
   ras_ceue legacy (c2), smp_xcore proto+legacy (c2), fp_smp_solo
   proto (c2), mmu_shoot proto (c2). Bit-diff vs frozen references.
4. Negative results are documented, not patched over: any lane diff
   is root-caused to a conversion defect or a proven pre-existing
   nondeterminism before proceeding.

## 6. Family sequence (tentative, re-planned per pass)

- Pass 2: F1 (rf32x108, rf16x160, rf16x128d) — no negedge/latch
  hazards, blast radius 137 instances incl. JBI/TLU.
- Later passes: F5 CAMs (cm16x40/b), F3/F2 small RFs (rf32x80,
  rf32x152b), F8 valid array (rf16x32, XMR coupling), then the
  negedge/latch families (F7 idct/icd, F4 dcd, F6 dcm, F9 l2t,
  F10 l2d, F13 tlb) and the register files (F11 irf, F12 frf) last.
