# L2 12-way / 3 MiB → 16-way / 4 MiB structural design (start)

Status: **D0/D1a complete (12-way geometry generator + default header), golden 12-way baseline preserved**.
This document is the lane-D structural design note and the source-anchor
manifest behind `port/scripts/l2_geometry_audit.py` / `gen_l2_geometry.py`.
No baseline RTL geometry is replaced yet; D1a generates and validates the
12-way default header while D1b RTL way-width macro migration is next.

## 1. Baseline and target geometry

| Property | Baseline (golden) | Target | Derivation |
|---|---:|---:|---|
| Banks / partitions | 4 | 4 | PA[7:6] partition select unchanged |
| Sets per bank | 1024 (PA[17:8]) | 1024 (PA[17:8]) | unchanged |
| Ways per bank | 12 | 16 | +4 ways |
| Line size | 64 B | 64 B | PA[5:0] offset unchanged |
| Capacity | 4 × 1024 × 12 × 64 B = 3 MiB | 4 × 1024 × 16 × 64 B = 4 MiB | +1 MiB |
| One-hot way vectors | `[11:0]` | `[15:0]` | `way`, `bist_way`, `way_sel`, `tag_way_sel` |
| Eviction/threshold groups | 4 triads × 3 ways | 4 quads × 4 ways | `sctag_tagdp_ctl.v` round-robin |
| Tag storage per bank | 12 × 1024 × 28 b = 43 KiB | 16 × 1024 × 28 b = 57 KiB | +14 KiB/bank, +56 KiB total |
| Data storage per bank | 12 × 1024 × 64 B = 768 KiB | 16 × 1024 × 64 B = 1 MiB | +256 KiB/bank, +1 MiB total |

The address mapping (`PA[5:0]` line offset, `PA[7:6]` bank/partition,
`PA[17:8]` set index) is unchanged.  This is a pure way-count expansion;
the DRAM/L2 window size and TTE page-size encodings do not change.

## 2. Current source anchors (verified by audit script)

`python3 port/scripts/l2_geometry_audit.py` currently reports:

* Tag (per `sctag` instance / bank):
  * `design/sys/iop/srams/rtl/t1mem_l2t_core.v`:
    `6 × bw_r_l2t_subbank` (2 ways each = 12), `tag_way0..11` (28b),
    `way`/`bist_way`/`way_sel` `[11:0]`, fuse/repair
    `red_reg_q_01..ab` (6 pairs), `fuse_l2t_rid[5:0]`
    (`rid[5:2]` currently decoded to `gbl_red_bank_id[11:0]`).
  * `port/fpga/mem/t1mem_l2t_core_fpga.v`: same 6-subbank,
    12-way interface; `bw_r_l2t_subbank` owns the 2-way tag arrays.
  * `design/sys/iop/srams/rtl/bw_r_l2t.v`: wrapper width `[11:0]`
    `way`/`way_sel`, `tag_way0..11`.
  * `design/sys/iop/sctag/rtl/sctag.v`: `bw_r_l2t` instance,
    `tag_way0..11`, `tag_way_sel_c2[11:0]`, `lru_way_sel_c3[11:0]`.
  * `sctag_tagdp.v`, `sctag_tagdp_ctl.v`, `sctag_tagctl.v`,
    `sctag_tagctlrep.v`, `sctag_vuaddp_ctl.v`, `sctag_ua_dp.v`:
    12-bit one-hot way vectors everywhere.
  * `sctag_tagdp_ctl.v`: round-robin eviction is 4 triads of 3 ways
    (`lru_state[3:0]` group state + `lru_state_triad0..3[2:0]`).
  * `sctag_mbist.v`: 12-way FSM/control field (`new_control_in[28:17]`).
* Data (per `scdata` subbank / bank):
  * `design/sys/iop/scdata/rtl/scdata_subbank.v`: 3 ×
    `bw_r_l2d data_array_0..2`, each 4 ways = 12; the 12-bit
    `way_sel` vector is nibble-shifted through the three instances
    (`data_array_2` consumes ways 8–11, `data_array_1` ways 4–7,
    `data_array_0` ways 0–3).
  * `design/sys/iop/srams/rtl/t1mem_l2d_core.v` and
    `port/fpga/mem/t1mem_l2d_core_fpga.v`: each `bw_r_l2d` core has two
    `bw_r_l2d_32k` 2-way arrays = 4 ways; `t1mem_l2d_core` currently
    slices its `way_sel` at `[9:8]` / `[11:10]` after the nibble shift.
  * `design/sys/iop/scdata/rtl/scdata.v`: 4 subbanks with 12-way
    `scdata_subbank` protocol; 156-bit data words per way/entry.

The audit is intentionally read-only and checks these anchors before any
parameterization work, so the 12-way golden baseline cannot drift silently.

## 3. Target structural changes

### 3.1 Tag side (per bank)

1. `t1mem_l2t_core.v` / FPGA model:
   * 6 → 8 `bw_r_l2t_subbank` instances (`subbank01..ef`), each still
     2 ways, giving 16 tag outputs `tag_way0..15`.
   * `way`, `bist_way`, `way_sel`, `way_sel_1` → `[15:0]`.
   * `l2t_fuse_repair`: extend `gbl_red_bank_id[15:0]` and redundancy
     register pairs 6 → 8 (`red_reg_q_cd`, `red_reg_q_ef`); `fuse_l2t_rid`
     stays `[5:0]` (4-bit subbank/entry field covers 0–15) but the decode
     table and all 16 entries must be updated together.
   * Keep `tag_way0..15` 28-bit width and inverted tag storage unchanged.
2. `bw_r_l2t.v`, `sctag.v`, `sctag_tagdp.v`, `sctag_tagdp_ctl.v`,
   `sctag_tagctl.v`, `sctag_tagctlrep.v`:
   * widen every one-hot way/way_sel port and internal vector to
     `L2_WAYS` (16);
   * widen `sctag_tagdp_ctl` LRU from 4 triads × 3 to 4 quads × 4:
     group state stays 4 bits; per-group state becomes 4 bits; `way_sel`
     composition becomes `lru_way_sel_c2[3:0]`, `[7:4]`, `[11:8]`,
     `[15:12]`, with `lru_quad_sel_c2[3:0]` unchanged;
   * update `sctag_arbctl`/`sctag_arbdecdp`/`sctag_penc`-style decoders
     and `sctag_scdata_way_sel_c2` output width;
   * update `sctag_mbist.v` way FSM/control field from 12 to 16 bits.
3. L2T FRF/SRAM golden models and autodiff specs must be regenerated for
   the 16-way variant while keeping the 12-way goldens byte-identical.

### 3.2 Data side (per bank)

1. `scdata_subbank.v`: 3 → 4 `bw_r_l2d` slices (`data_array_0..3`) and
   `way_sel` width 16.  The chain becomes four nibble stages:
   `data_array_3` consumes ways 12–15, `data_array_2` ways 8–11,
   `data_array_1` ways 4–7, `data_array_0` ways 0–3.
2. `bw_r_l2d.v` / `t1mem_l2d_core.v` / FPGA model:
   * preferred refactor: pass an explicit local 4-bit way nibble to each
     4-way core (removes the implicit high-nibble shift encoding and
     makes 16-way generation obvious);
   * if preserving the current chain, widen `way_sel` to `[15:0]` and move
     the `bw_r_l2d_32k` slices to `[15:14]`/`[13:12]` after the shift;
   * redundancy/fuse `fuse_l2d_wren[5:0]` and `fuse_l2d_rid[2:0]` are
     per-slice and stay unchanged if each core remains 4 ways.
3. `scdata.v`: keep 4 subbanks and 156-bit per-way data path; only way
   vector widths/instance slices change.  The data array must continue
   to use the same one-cycle BRAM/RMW semantics documented in
   `port/FPGA_MEM_MAP.md` and `port/SRAM_SEMANTICS_MAP.md`.

### 3.3 Shared controls / diagnostics

* `sctag_arbctl`, `sctag_tagctl`, `sctag_dirvec_dp`, `sctag_vuad_*`
  way-vector widths and any hard-coded 12-entry cases.
* `sctag.h`/`iop.h` macros if `TAG_WAYS`/`WAY_W` are exposed; add
  `L2_WAYS`/`L2_SETS`/`L2_BANKS`/`L2_DATA_BITS` parameter definitions and
  generate all way loops from them.
* Diagnostics: `port/diag/mem_evict.s`, `mem_sub.s`, `atomic_l2.s`,
  `smp_evictinv.s`, `cas_pressure.s` and `port/tb/t1mem/*` assume 12
  ways; add a 16-way profile rather than editing the 12-way golden
  expectations.  `mem_evict` has 13 aliases (>12) — add a 17-alias
  variant to prove the new victim selection.
* MBIST/fuse scrub, redundancy repair, and `sram-autodiff` specs must
  cover 8 tag subbanks and 4 data slices per bank.

## 4. Implementation stages

1. **Stage D0 (this pass)**: manifest + audit script + this design note;
   no RTL change.  Gate: `python3 port/scripts/l2_geometry_audit.py` PASS.
2. **Stage D1 (parameterized generator / default 12-way config)**:
   * D1a (done this pass): `port/scripts/gen_l2_geometry.py` reads
     `port/l2_geometry.json` and emits `port/rtl/t1_l2_geometry.vh`
     (default `baseline` 12-way presets: `L2_WAYS=12`, `L2_TAG_SUBBANKS=6`,
     `L2_DATA_SLICES=3`, `L2_LRU_GROUPS=4`, `L2_LRU_GROUP_WAYS=3`,
     `L2_SIZE_BYTES=3145728`) and an on-demand target 16-way header
     (`L2_WAYS=16`, 8 tag subbanks, 4 data slices, 4x4 LRU groups).
     `--check` proves the committed baseline header is byte-identical to
     generator output; `l2_geometry_audit.py` checks header macros against
     the manifest; `l2-geometry-audit` runs both passes.  The existing
     12-way behavioral/FPGA L2T/L2D goldens remain bit-identical:
     `bash port/fpga/mem/run_autodiff.sh l2t l2d` PASS (2/2 types).
   * D1b (next): migrate the way-width/subbank/slice instantiation loops in
     `t1mem_l2t_core`, `scdata_subbank`, `sctag*` and MBIST to consume the
     generated `L2_*` macros under default 12, keeping all goldens
     bit-identical before enabling the 16-way header in D2.  Gate:
     `sram-autodiff` 18/18 unchanged, `l2-geometry-audit` PASS, and a
     `L2_WAYS=16` elaboration check.
3. **Stage D2 (16-way simulation)**: build `L2_WAYS=16` behavioral + FPGA
   models; extend `tb_t1mem_l2t`/`tb_t1mem_l2d` to 16 ways; run
   unit/autodiff tests and a 17-alias eviction diagnostic.  Gate:
   tag/data array compare bit-exact and `sram-autodiff` 16-way PASS.
4. **Stage D3 (SoC closure)**: integrate per-bank 16-way into `sctag` /
   `scdata`, run `soc-sim` (12-way baseline) and 16-way build, then
   `soc-lint`/`soc-synth` and timing signoff.  Do not change the default
   board geometry until the 12-way R45 baseline remains reproducible.

## 5. Risks / open questions

* Tag way fanout/compare routing is already a recurring critical-path
  endpoint on the TSB-enabled R47 build; 16-way compare/fanout must be
  checked against the 25 MHz constraint (P0 seed-pinned methodology).
* L2 MBIST/fuse repair mapping (`fuse_l2t_rid`, `new_control_in[28:17]`)
  needs a complete 16-entry audit; do not leave 12-way constants hidden
  in diagnostic-only RTL.
* `l2d` nibble-shift chaining is non-obvious; Stage D1 should replace it
  with explicit local way slices unless golden compatibility demands
  otherwise.
* Golden 12-way baseline, R45 board candidate image, and R47 functional
  baseline must remain unchanged until the 16-way variant passes its own
  unit/SRAM/autodiff gates.
