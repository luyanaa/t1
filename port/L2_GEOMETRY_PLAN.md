# L2 12-way / 3 MiB → 16-way / 4 MiB structural design (start)

Status: **D0/D1b/D2a/D2b-data/D3 functional structural integration complete (tag-side 16-way sctag + 4-slice scdata + iop seam width + target full-core build + 17-alias capacity/round-trip diagnostic); golden 12-way baseline preserved. Target timing/PnR and board candidate decision remain open.**
This document is the lane-D structural design note and the source-anchor
manifest behind `port/scripts/l2_geometry_audit.py` / `gen_l2_geometry.py`.
The committed default header lives at `design/sys/iop/include/t1_l2_geometry.vh`
and the 12-way RTL consumes its `L2_*` macros; the 16-way target l2t/l2d
tag stack, l2d way-slice interface, `scdata_subbank` four-slice data
chain, and `sctag` 16-way tag/VUAD-sidecar integration pass model-level
unit and target full-core eviction diagnostics.  Remaining for closure is
target timing/PnR signoff and the board candidate decision (the R45
board baseline and default 12-way geometry stay unchanged until then).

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

`python3 port/scripts/l2_geometry_audit.py` reports (literal widths or
`L2_*` macro bounds both resolve to the same baseline anchors):

* Tag (per `sctag` instance / bank):
  * `design/sys/iop/srams/rtl/t1mem_l2t_core.v`:
    `6 × bw_r_l2t_subbank` (2 ways each = 12), `tag_way0..11` (28b),
    `way`/`bist_way`/`way_sel` ``[`L2_WAY_HI:0]`` (12 bits baseline),
    fuse/repair `red_reg_q_01..ab` (6 pairs), `fuse_l2t_rid[5:0]`
    (`rid[5:2]` currently decoded to `gbl_red_bank_id[`L2_WAY_HI:0]`).
  * `port/fpga/mem/t1mem_l2t_core_fpga.v`: same 6-subbank,
    12-way interface; `bw_r_l2t_subbank` owns the 2-way tag arrays.
  * `design/sys/iop/srams/rtl/bw_r_l2t.v`: wrapper width
    ``[`L2_WAY_HI:0]`` `way`/`way_sel`, `tag_way0..11`.
  * `design/sys/iop/sctag/rtl/sctag.v`: `bw_r_l2t` instance,
    `tag_way0..11`, `tag_way_sel_c2[11:0]`, `lru_way_sel_c3[11:0]`.
  * `sctag_tagdp.v`, `sctag_tagdp_ctl.v`, `sctag_tagctl.v`,
    `sctag_tagctlrep.v`, `sctag_vuaddp_ctl.v`, `sctag_ua_dp.v`,
    `sctag_vd_dp.v`: one-hot way vectors use ``[`L2_WAY_HI:0]``.
  * `sctag_tagdp_ctl.v`: round-robin eviction is 4 groups of
    ``L2_LRU_GROUP_WAYS`` ways (3-way triads baseline;
    `lru_state_triad0..3[`L2_LRU_GROUP_HI:0]`).
  * `sctag_mbist.v`: way/control widths use `L2_MBIST_CTRL_HI`,
    `L2_MBIST_WAY_LO`, and `L2_WAY_HI` (`new_control_in[28:17]` baseline).
* Data (per `scdata` subbank / bank):
  * `design/sys/iop/scdata/rtl/scdata_subbank.v`: 3 ×
    `bw_r_l2d data_array_0..2`, each 4 ways = 12; the
    ``[`L2_WAY_HI:0]`` `way_sel` vector is nibble-shifted through the three instances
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
     `port/l2_geometry.json` and emits `design/sys/iop/include/t1_l2_geometry.vh`
     (default `baseline` 12-way presets: `L2_WAYS=12`, `L2_TAG_SUBBANKS=6`,
     `L2_DATA_SLICES=3`, `L2_LRU_GROUPS=4`, `L2_LRU_GROUP_WAYS=3`,
     `L2_SIZE_BYTES=3145728`) and an on-demand target 16-way header
     (`L2_WAYS=16`, 8 tag subbanks, 4 data slices, 4x4 LRU groups).
     `--check` proves the committed baseline header is byte-identical to
     generator output; `l2_geometry_audit.py` checks header macros against
     the manifest; `l2-geometry-audit` runs both passes.  The existing
     12-way behavioral/FPGA L2T/L2D goldens remain bit-identical:
     `bash port/fpga/mem/run_autodiff.sh l2t l2d` PASS (2/2 types).
   * D1a header path note (D1b): the committed baseline header was moved
     from `port/rtl/t1_l2_geometry.vh` to
     `design/sys/iop/include/t1_l2_geometry.vh` so all core and memory
     builds find it through the existing include directory; generator
     `--check`, audit, autodiff/golden harnesses, and build scripts point
     at the new path.
   * D1b (done): migrated L2 way vectors, per-bank way masks, tag/data
     ports, `sctag`/`scdata` interfaces, LRU triad state widths/rotation/
     group slices, and MBIST control/way widths to generated `L2_*`
     macros under the default 12-way header.  Added `L2_WAY_HI`,
     `L2_LRU_GROUP_HI`, `L2_MBIST_WAY_LO`, and `L2_MBIST_CTRL_HI`
     generator macros.  `l2_geometry_audit.py` accepts both literal and
     generated-macro vector bounds.  Gate evidence: `make -C port
     l2-geometry-audit` PASS including 16-way-header elaboration of
     `t1mem_l2t_core`/`t1mem_l2d_core`; `bash port/fpga/mem/
     run_autodiff.sh` 18/18 PASS with l2t/l2d goldens bit-identical;
     `make -C port soc-lint` PASS; `soc-tsb-core` (30911 cycles) and
     `soc-tsb-hw` (7412 cycles) PASS.  Explicit 12-way subbank/slice
     instance names remain golden-compatible; the 6→8 subbank and 3→4
     slice structural expansion is Stage D2.
3. **Stage D2a (model-level 16-way simulation, done)**: under
   ``ifdef L2_GEOM_PRESET_TARGET`` the behavioral and FPGA
   `t1mem_l2t_core` now add `subbankcd`/`subbankef`, `tag_way12..15`,
   rid[5:2] 12..15 fuse select and 8-subbank write enables; the
   `bw_r_l2t` wrapper exposes the four extra tag ports only for the target
   header.  `tb_t1mem_l2t_16way.v` self-checks all 16 one-hot ways,
   both write-data buses, BIST on way 15, paired way 14, and fuse IDs
   0..15 for behavioral+FPGA (`make -C port l2-16way-unit` PASS).
   `tb_t1mem_l2d.v` is now geometry-header driven (`L2_WAY_HI` high-nibble
   way selects) and its 16-way target behavioral log is byte-identical to
   the committed 12-way golden; target FPGA log passes the l2d autodiff
   spec (11 expected/0 unexpected diffs).  `l2_geometry_audit.py` strips
   target-only blocks when counting baseline anchors.
4. **Stage D2b-data (4-slice data chain, done)**: added
   `L2_FUSE_WREN_BITS = 2 * L2_DATA_SLICES` (6 baseline / 8 target);
   `bw_r_l2d`/`t1mem_l2d_core`/FPGA models select their two mem-block
   fuse write-enables from the top two bus bits, and
   `scdata_subbank` adds a target `data_array_3` stage feeding
   `data_array_2` with chained nibble/fuse shifts.  `scdata_efuse_hdr`
   and `scdata.v` use `L2_FUSE_WREN_BITS`, with target rid/wren decode
   bits 6/7 enabled.  `scdata.v` one-hot diagnostic is geometry-width
   generic.  `tb_scdata_subbank_16way.v` writes/reads all 16 one-hot
   ways across 4 data slices for behavioral and FPGA models
   (`make -C port l2-16way-unit` PASS).  Full target `scdata` elaborates
   with `L2_WAYS=16` and baseline `scdata` elaboration is unchanged.
5. **Stage D3 (tag-side SoC integration + eviction diagnostic, functional structural pass done)**:
   * `sctag` target (`ifdef L2_GEOM_PRESET_TARGET`) now adds
     `tag_way12..15` from the 8-subbank `t1mem_l2t`, target 4x4 LRU
     quads (`rr4_pick`, 4-way round-robin state), 16-entry tag-way /
     scrub / MBIST / arbctl / fill-way decoders, target 8-bit tag parity,
     and target-only VUAD high-way side storage (`sctag_vuad_hi`) for
     `used/alloc/valid/dirty` ways 12..15 with the same C1 read/C4 write
     timing; target parity spans all 16 ways via `zzpar32` and the
     `sctag_vd_dp` dirty read path consumes the sidecar value.
   * Fixed the SoC `iop.v` sctag<->scdata seam: the four
     `sctagN_scdataN_way_sel_c2` wires were still hard-wired `[11:0]` and
     truncated target ways 12..15 at the chip boundary (this was the D3
     bring-up failure: way12 stores were dropped and way12 readbacks/WBs
     returned zero).  `iop.v` now includes `t1_l2_geometry.vh` and uses
     ``[`L2_WAY_HI:0]`` on all four wires and eight port bindings; audit
     anchors cover `iop.v` and `sctag_tagctlrep`.
   * Target full-core flow added: `make -C port l2-16way-core-build`
     compiles `cmp_top_env_l2t16.vvp` with the target header first on the
     include path (separate manifest under `$(BUILD)/l2_16way`), default
     `cmp_top_env.vvp` unchanged.  `l2-16way-diag` runs the target
     full-core diagnostics.
   * Split 17-alias diagnostics: `mem_evict17.s` stops after the 17
     dirty fills so the first-pass write-back census is exact (target
     16-way: 1 dirty eviction; 12-way baseline: 5); `mem_evict17_rt.s`
     then re-reads all 17 aliases to verify write-back/fill round-trip
     (target 17/17 words checked).  Full-chip bench memory model support
     updated for these tests: `axi_sram_model` 8-way sparse sets (so
     >4 dirty aliases in one set are not lost by the sim backing store),
     `dram_be_adapter`/`cmp_top_env` 20-bit line index (PA[25:6]) so the
     17th alias at PA 0xf0400000 is representable beyond the 4 MiB window.
   * Evidence: `make -C port l2-16way-core-build` PASS (target header
     elaboration, 143268 instances, check_elab PASS); `make -C port
     l2-16way-diag` target capacity `write-backs=1` and round-trip
     `write-backs=17 words-checked=17 data-mismatch=0 mem-mismatch=0`.
     Baseline 12-way gates: `l2-geometry-audit` / `l2-16way-unit` PASS,
     full `run_autodiff.sh` 18/18 PASS, `soc-lint` PASS,
     `soc-tsb-core` 30911 cycles, `soc-tsb-hw` 7412 cycles, `soc-sim`
     8736 cycles PASS; baseline full-chip `mem_evict17` capacity
     `write-backs=5` and `mem_evict` `write-backs=16` PASS.
6. **Stage D3 closure (synthesis/PnR flow pass done; L2-inclusive board
   timing remains an explicit scope boundary)**: target timing/PnR signoff
   (`soc-pnr`/timing methodology), target `soc-synth`, and board candidate
   decision.  Do not change the default board geometry until the 12-way
   R45 baseline remains reproducible.  Honest gap: target high-way VUAD
   diagnostic readback (`diag_rd_*`) still exposes the legacy 12 columns;
   MBIST full-chip 16-way data-readback is not exercised yet.

   D3 closure evidence and scope boundary (this pass):
   * `make -C port l2-16way-soc-flist` / `l2-16way-soc-synth` /
     `l2-16way-soc-pnr` / `l2-16way-soc-timing-signoff` are repeatable
     Makefile lanes.  `gen_fpga_ys.py --prepend-incdir` puts the target
     16-way header first on the include path; the generated target
     `soc_fpga.ys` diff vs baseline is exactly the prepended include dir
     and the output JSON path (no source or constraint change).
   * **Board-top scope boundary**: `t1_soc_fpga_top`/`t1_soc_top`
     instantiate `t1_cmp` (`sparc` core) + `t1_iob` + `t1_axi_mem`; they
     do **not** instantiate `iop`, `sctag`, `scdata`, or the L2 SRAM
     arrays (the board's 340 BSRAMs cannot hold a 4 MiB L2: one 16-way
     `scdata_subbank` alone needs 144 DPX9B and there are 4 banks plus
     tags).  Therefore the target-header board netlist contains **no L2
     geometry at all**, and `l2-16way-soc-*` signoff is signoff of the
     same board-top scope as R45/R47, not of a 16-way L2.  Any netlist
     hash difference vs the baseline JSON reflects core RTL evolution
     since the baseline image was built, not the L2 header.  True
     L2-inclusive 16-way timing requires a future larger-device or
     reduced-configuration L2 harness; it is not claimed here.
   * Target 16-way L2 block-level Gowin synthesis IS proven by
     `make -C port l2-16way-l2-synth` (PASS): with the target header
     first on the include path, `scdata_subbank` synthesizes in 21.31 s
     to 12,912 cells including **144 DPX9B** (vs 108 for the 12-way
     baseline, the expected 4-vs-3 data-slice growth) and full `sctag`
     synthesizes in 698.72 s (3.9 GB peak) to 256,421 cells including
     32 DPX9B + 1,314 RAM16SDP4 + 116,096 LUT4.  This proves target
     elaboration, target 4-slice/8-subbank structure, and Gowin cell
     mapping of the 16-way L2 RTL; it is not placed/routed timing.
   * Target seed-pinned board PnR + true timing signoff: `make -C port
     l2-16way-soc-pnr L2T16_SOC_SEED=2` PASS (nextpnr `Program finished
     normally`, placer 360.29 s) and `python3 port/scripts/
     soc_timing_signoff.py .../soc_fpga.report.json` exit 0 =
     `SOC TIMING SIGNOFF PASS`: `core_clk` 25.000 MHz constraint vs
     27.112 MHz achieved (+2.112 MHz), `clk_IBUF_I_O` 1044.932 MHz vs
     50 MHz.  `soc-pnr` artifact generation stays separate from true
     signoff per the P0 methodology.  Full evidence (commands, hashes,
     utilization, critical path) in `port/DIAG_STATUS.md` round 56.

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
