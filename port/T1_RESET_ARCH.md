# t1_reset_ctl + t1_cache_init Architecture Specification

Design decision record for TODO 7.2 reset/init infrastructure (`port/TODO.md:427-447`),
following the SRAM/CAM conversion program complete at round 23
(`port/DIAG_STATUS.md:5342-5410`). Inputs: `port/RESET_SRAM_72_CENSUS.md`
(census), `port/SRAM_CONVERSION_ARCH.md`, `port/env/cmp_top_env.v`.
All citations are file:line at time of writing. Status: architecture fixed by
oracle design review; RTL is not yet written.

## 1. Scope and non-goals

**In scope.**

- `t1_reset_ctl`: make control state honestly resettable in RTL — replace the
  simulation-only power-up model (`RTL_ANY_POR_INIT` / `*_por0` `initial`
  blocks) with real power-on-reset flops for the control flops that are
  resettable in the design (Section 4a).
- `t1_cache_init`: scrub cache-state arrays (valid/used/alloc) in the POR
  window through the SRAM wrappers, so power-up state is architecturally zero
  before any cache access (Section 2).

**Explicit non-goals.**

- Clock-spine / iobdg reconstruction. The CTU clock-control X-poison and the
  iobdg/UCB/JTAG boot-programming path are MISSING STRUCTURE in this build,
  not missing reset state. The bench forces at `port/env/cmp_top_env.v:860-924`
  (PLL bypass, source selects, `init_div_l` pulse, clock-stretch kill,
  `update_clkctrl_reg_cl`/`rd_clkctrl_reg_cl = 0`, `cluster_cken = 1` on every
  cluster) and at `port/env/cmp_top_env.v:1502-1505` (UCB `iob_clsp_*` tie-offs)
  are accepted bench modeling of that missing structure. Root-cause notes:
  `port/env/cmp_top_env.v:878-890` (clock-control X propagates to `rclk = X`)
  and `:1477-1498` (no `RTL_IOBDG`: UCB port zero-driver -> `cmp_gdbginit` X ->
  `ccx_reset_l_d1` X -> `pcx_io_data_rdy_px2` X). Structural integration is
  tracked as a separate build gap under WB-7.1 (iobdg/UCB/JTAG); no attempt is
  made to remove those forces in this architecture.
- Real silicon-level SRAM macro initialization. Scrubbing is a state-clearing
  protocol over the existing write interfaces, not a macro power-up guarantee.

**Loud-failure requirement.** X monitors on `cluster_cken` and `rclk` (and their
cluster-header fanout, `design/sys/iop/common/rtl/cluster_header.v:79-101`) are
part of the design. They turn the accepted bench modeling into a hard invariant:
a future forceless build that re-introduces the X/stopped-clock condition fails
loudly instead of silently freezing synchronous resets.

## 2. t1_cache_init scrub architecture

### 2.1 Scrub-in-wrapper shape

After the round-18/20 conversion, each SRAM wrapper is a thin shell over a
`t1mem_*_core` protocol primitive: `bw_r_rf16x32` (`design/sys/iop/srams/rtl/bw_r_rf16x32.v:25-33,68-82`,
core `t1mem_rf16x32_core`, array `idcv_ary` at `t1mem_rf16x32_core.v:73`) and
`bw_r_rf32x108` (`design/sys/iop/srams/rtl/bw_r_rf32x108.v:26-29,59-73`, core
`t1mem_rf32x108_core`, array `inq_ary` at `t1mem_rf32x108_core.v:74`).

The scrub FSM lives in the **wrapper**, parameter-gated (default OFF). The
cores stay pure protocol models — no scrub state inside `t1mem_*_core`, so the
unit-golden boundary (`port/tb/t1mem/`) is untouched when the parameter is off.

### 2.2 Trigger and override

Scrub trigger is **raw POR only**: assertion of the wrapper's `reset_l` input.
`bw_r_rf16x32` `reset_l` is the raw `arst_l` in both integration points
(`design/sys/iop/sparc/ifu/rtl/sparc_ifu.v:1789-1807`,
`design/sys/iop/sparc/lsu/rtl/lsu.v:1994-2004`); `bw_r_rf32x108` `reset_l` is
per-sctag `areset_l_*_buf_m` (`design/sys/iop/sctag/rtl/sctag.v:4405-4415`),
which traces to raw `cmp_arst_l`. Never cluster/warm reset: warm paths are
separate (`rst_warm_*`, `rst_soft_l`; Section 5) and do not touch `reset_l`.

During scrub, the wrapper overrides the core inputs:

- `reset_l` -> 1'b1 (core sees an out-of-reset access path);
- `rst_tri_en` -> 1'b0;
- `sehold` -> 1'b0;
- read enables (`rd_en` for rf16x32, `read_en` for rf32x108) -> 1'b0;
- write port muxed to the FSM: `wr_adr` from scrub counter, `wr_en` active,
  `bit_wen`/`word_wen` all-ones, `din=0`;
- `dout` masked to 0.

Overrides are held through the final negedge plus exactly one drain cycle; the
last write lands on the core's negedge write process
(`t1mem_rf16x32_core.v:182-229`; `t1mem_rf32x108_core.v:195-235`). After the
drain cycle the wrapper releases muxes to normal operation; `reset_l` is still
low, so core behavior is the normal reset gating (`t1mem_rf16x32_core.v:92,171`;
`t1mem_rf32x108_core.v:123,186,198`).

### 2.3 FSM depth and array coverage

- `bw_r_rf16x32` (512 valid bits): `wr_adr[6:2]` is a 5-bit address
  (`bw_r_rf16x32.v:58`), so **32 addresses** x 16 bits written per address
  (`t1mem_rf16x32_core.v:187-223`) covers all 512 bits. Four instances per
  chip: `icv` (I$) and `dva` (D$) on sparc0 and sparc1
  (`sparc_ifu.v:1789`, `lsu.v:1994`; census `RESET_SRAM_72_CENSUS.md:102`).
- `bw_r_rf32x108` (32 entries x 108b): `wr_adr[4:0]`
  (`bw_r_rf32x108.v:43`), **32 addresses** with `word_wen=4'b1111` and
  `din=0`. Each sctag has **all 16 subarrays** (`sctag.v:4405-4917`,
  `subarray_0..15`); **all 16 must scrub** — VD bits in 8..15 and UA
  used/alloc in 0..7. `RTL_L2_POR_INIT` cleared all 16 at round 18
  (`t1mem_rf32x108_core.v:75-82` clears all 32 entries of every instance), and
  used/alloc feed the read/way-allocation and parity paths
  (`sctag_tagdp_ctl.v:895-927`; VUAD vd/ua buses `sctag_vuad_dpm.v:24,42`).
- Four sctags scrub all 16 arrays in parallel: 32 cycles + drain, independent
  of the number of arrays.

### 2.4 Scan/BIST guard

Scrub runs only when `se == 0` and macrotest/BIST is inactive
(`se`/`rst_tri_en`/`sehold` wrapper ports: `bw_r_rf16x32.v:44-48`,
`bw_r_rf32x108.v:49-53`; diag/BIST paths enter at `sctag_vuad_dpm.v:24-27`).
During scrub the FSM owns the write port, so MBIST/diag write paths are
dominated by the scrub mux. When `se` is asserted the scrub FSM is held idle
and the wrapper remains transparent to the core; this matches the existing
inert-scan-shell behavior noted in `bw_r_rf16x32.v:29-30`.

### 2.5 Timing margin

The bench holds raw reset for ~400 ns before releasing `PWRON_RST_L`
(`port/env/cmp_top_env.v:798-832`), hundreds of `rclk` cycles, versus 32 scrub
cycles + 1 drain cycle needed. Completion is guaranteed by construction: all
functional writes are blocked during reset (`t1mem_rf32x108_core.v:123,198`), so
no competing writer exists and scrub is done long before release. The design
asserts reset-window sufficiency at simulation time; a shorter window would be
safe (resets block accesses) but incomplete.

## 3. Validation invariant

The scrub produces **zeros** in the reset window, architecturally identical to
today's bench XMR clears and to `RTL_L2_POR_INIT` zeros:

- L1 valid bench XMRs: `cmp_top.iop.sparc{0,1}.ifu.icv.core.idcv_ary = 512'b0`
  and `lsu.dva.core.idcv_ary = 512'b0`
  (`port/env/cmp_top_env.v:1051-1062`, `:1075-1082`).
- L2 VUAD RTL clear: `RTL_L2_POR_INIT` zeros `inq_ary` and the read pipeline
  (`t1mem_rf32x108_core.v:75-97`). `RTL_L2_POR_INIT` and the bench XMR clears are
  **retained during transition**; the bench XMR clears become
  redundant-but-harmless (they write the same zeros at t0).

The frozen seven-lane byte-comparison protocol is preserved without
re-layering (`port/SRAM_CONVERSION_ARCH.md:12-20`; rounds 18-23,
`port/DIAG_STATUS.md:5090-5410`; frozen references
`port/build/reference_logs_r15/`). The three invariants:

1. Simulation-initial X is overwritten by scrub before any access: scrub is
   complete by reset release, and functional access requires `reset_l` high.
2. No functional access is possible during reset: cores gate read/write on
   `reset_l` and the scrub overrides force `rd_en`/`read_en = 0`.
3. Scrub-off unit goldens are unchanged because the parameter defaults OFF:
   with scrub off the wrapper is the current thin shell, so
   `port/tb/t1mem/` goldens reproduce bit-exactly.

## 4. Control-state reset inventory and t1_reset_ctl strategy

Three classes cover every resetless control-state item in the census table
(`RESET_SRAM_72_CENSUS.md:14-31`):

**(a) POR-parametrized `*_por0` flops — honest conversion target.** 268 `.v`
files instantiate `dff_*_por0` variants (`RESET_SRAM_72_CENSUS.md:30`;
`swrvr_clib.v:92,186,397,447` are the four `_por0` macros initialized only
under `RTL_ANY_POR_INIT`; `swrvr_clib.v:74-79` states `_por0` exists as a
selective power-up model). Honest conversion means **POR-domain reset flops**
(async/sync reset driven by raw POR), **not** blanket `grst`: warm-reset
semantics must not change. Representative sites/specs:
`sparc_ifu_ifqdp.v:390-407` (MIL entries), `sparc_ifu_ifqctl.v:1325`
(`pcxthr_ff`), `sparc_ifu_fcl.v:2895-2904` (`thrf_reg`, POR 4'b0001),
`lsu_qctl2.v:665-715` (`fwdpkt_ff` at `:700`), `lsu_pcx_qmon.v:115-160`, and
the SPU packet/TLU select notes in `port/env/cmp_top_env.v:929-1000`. Bench XMR
forces already removed where the flop carries a POR value
(`cmp_top_env.v:934-937,950-951,987-988`).

**(b) CTU clock control — structural gap, non-goal.** The clock-control
enable flops are `dffsl_async_ns` with async set from `io_pwron_rst_l` whose
D-select depends on `update_clkctrl_reg_cl`
(`design/sys/iop/ctu/rtl/ctu_clsp_clkctrl.v:1237-1265`, mux at `:1239-1240`);
that select is X-poisoned at t=0 (`cmp_top_env.v:881-895` cites
`ctu_clsp_synch_jlcl.v:958`). This is clock-spine structure, covered by the
Section 1 non-goal; the bench force stays and the cluster X monitors enforce
loud failure if it is removed prematurely.

**(c) Firmware-owned, intentionally excluded.** Hardware clear is insufficient
because the recurrence re-injects transient X:

- TICK counter: `dff_s_por0 #(61) tick0123` (`design/sys/iop/sparc/tlu/rtl/tlu_tdp.v:1798-1805`);
  diagnostic software writes `%tick` to zero before arming
  (`port/diag/intr_timer_sftint.s:143-156`). Firmware contract: clear TICK
  before using the tick compare handshake.
- L2 ESR sticky bits: sticky recurrence
  `(~wr & reg) | err_state_in` (`design/sys/iop/sctag/rtl/sctag_csr.v:479-513`);
  transient X on `err_state_in` during reset can latch into sticky state.
  Firmware contract: W1C-clear all four ESR banks after EE writes
  (`port/diag/ras_ceue.s:184-202`, `port/diag/ras_4bank_clr.s:191-213`).
  Excluded from `t1_reset_ctl`; documented as firmware responsibility.

Non-goal note: the L2 `control_reg[0]` POR polarity deviation
(`sctag_csr.v:244-259`, bench experiment `cmp_top_env.v:3070-3075`) is a
POR-default question, not reset infrastructure, and is not changed here.

## 5. Warm-reset semantics (named carefully)

Warm reset does **not** clear directory, TLB, VUAD, or L1 valid state:
arrays are resetless by design and directory valid clear is commented out
(`RESET_SRAM_72_CENSUS.md:131-133`; `design/sys/iop/srams/rtl/bw_r_dcm.v:803`).

The `bw_r_dcm` `rst_warm_0/1` inputs (`bw_r_dcm.v:76-77,115-116`) are the
**software CSR directory-clear one-shot**, not a system warm reset:
`csr_l2_control_reg[21]` + `dir_clr_d1/d2` generate `oneshot_dir_clear_c3`
(`sctag_csr.v:304-325`), which `sctag_dir_ctl.v:77-81` turns into
`warm_rst_c4 = dir_clear_c4_buf`, wired to `ic_warm_rst_*`/`dc_warm_rst_*`
(`sctag.v:5080-5081` and twins). Similarly TLB `rst_soft_l` is the ASI
invalidate-all, explicitly commented "software reset - asi"
(`bw_r_tlb.v:74-75`), driven by I-TLB `fcl_itlb_invall_f_l`
(`sparc_ifu.v:1635`; `sparc_ifu_fcl.v:1188-1200`) and D-TLB
`lsu_dtlb_invalid_all_l_m` (`lsu.v:3576`; `lsu_dctl.v:1617`).

As-designed contract: software that requires a warm clear must use the CSR
directory-clear bit or an ASI invalidate-all; there is no implied hardware
warm-reset scrub, and `t1_cache_init` never triggers on these paths.

## 6. Reset topology reference

Compact as-built tree (`RESET_SRAM_72_CENSUS.md` Part 3, `:110-133`):

- `arst`: raw `io_pwron_rst_l`, copied to `cmp_arst_l`/`cmp_adbginit_l`
  (`ctu_clsp_cmpgif.v:136-137`); distributed unchanged to every cluster.
- `grst`: clocked/synchronized, `cmp_grst_out_l` from `cmp_gclk` with async
  `io_pwron_rst_l` and data `cmp_grst_cl_l & start_clk_cg`
  (`ctu_clsp_cmpgif.v:140-150`), replicated per cluster by `flop_rptrs`
  (`iop.v:2915-3045`). Each cluster's `cluster_header` synchronizes `grst_l`
  to `rclk` via `synchronizer_asr rst_repeater`
  (`cluster_header.v:94-103`).
- `rclk`: `cluster_cken` gated, `assign #10 rclk = gclk & sync_enable`
  (`cluster_header.v:79-101`). `cluster_cken` must be defined before the first
  `gclk` edge or `sync_enable`/`rclk` is X.
- Synchronous-reset suppression hazard: `dffre_s`-family resets fire only on
  `posedge clk` (`swrvr_clib.v:455-506`), so a stopped/gated/X `rclk`
  suppresses reset application. This is the mechanism behind the bench
  workarounds in `cmp_top_env.v:878-890` and the reason for the X monitors.

## 7. Implementation sequence

Pointer: `port/DIAG_STATUS.md` 7.2 rounds 17-23 (`:5042`, `:5090`, `:5151`,
`:5204`, `:5247`, `:5293`, `:5342`) record the conversion that exposed uniform
write interfaces; `TODO.md:427-447` holds the remaining task. Suggested order:

1. Add `T1_SCRUB` parameter (default 0) to `bw_r_rf16x32` and `bw_r_rf32x108`; verify unit goldens diff-empty with parameter off; scrub-on unit tests cover all-32-address zero coverage, scan/BIST guard, drain hold.
2. Integration: enable on `sparc_ifu.icv` (`sparc_ifu.v:1789`), `lsu.dva` (`lsu.v:1994`), and `sctag.subarray_0..15` (`sctag.v:4405-4917`); run the frozen seven-lane comparison with bench icv/dva XMR clears removed and retained, both byte-identical; retain `RTL_L2_POR_INIT` during transition.
3. Convert class-(a) `*_por0` flops to POR-domain reset flops, per-file unit or equivalence check, keeping warm-reset behavior unchanged; do not touch bench clock/UCB forces or class-(b)/(c) items.
4. Keep the `cluster_cken`/`rclk` X monitors active; any forceless build failing them is the structural build-gap signal (out of this lane's scope).

*End of architecture specification.*


## 8. Amendment: review P0/P1 items (2026-12-22, binding)

Post-review corrections that AMEND the architecture above:

1. **P0 - scrub FSM bootstrapping.** The current wrapper scrub FSMs
   initialize their state with `initial` blocks - acceptable for FPGA
   configuration-init, NOT for a generic ASIC flow.  Round 27 replaces
   standalone scrub start: a unified synthesizable `t1_reset_ctl` provides
   the controller reset and `scrub_start`/`init_done` handshake.  The
   wrapper FSM becomes a slave engine; its `initial` dependence is
   removed when the controller lands.

2. **P0 - init_done barrier.** Scrub completion currently has no hardware
   coupling to system reset release: if reset releases early or a clock
   domain never starts, functional units could begin against uninitialized
   state (today mitigated only by the frozen bench's long POR window).
   Required boot order: raw POR -> cluster clocks on -> control-state
   init -> parallel scrub (L1 valid + L2 VUAD) -> all init_done
   synchronized -> release CCX/L2/CPU functional reset -> boot ROM.  A
   dead clock domain must HOLD the system in reset - no timeout-and-
   continue.  Round 28 implements the barrier plus negative tests
   (short POR, late/missing clock).

3. **Four-combination acceptance matrix** governing rounds 25-26:
   scrub/compensations OFF+ON = golden baseline; ON+ON = round 24;
   ON+OFF = core acceptance (must pass); OFF+OFF = negative control
   (must expose uninitialized state - proving the tests are sensitive).

4. **P1 - scan/BIST guard coverage matrix:** scan-mode POR, MBIST
   ownership, early POR release, clock-gated/late clock start, re-POR
   during scrub, warm-reset MUST NOT clear dirty metadata (dirty bits
   are DATA - co-designed with the dirty-writeback error policy, not
   merely scrubbed away), ASIC no-initial startup.

5. **Point-wise removal discipline:** `RTL_L2_POR_INIT` still carries
   initialization for other arrays and for pipeline registers; it is
   removed POINT-WISE (VUAD array init only) never globally, until the
   remaining consumers have their own honest reset paths.
