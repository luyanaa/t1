# VIS 2.0 subset development lane (G)

Status: **G0 helper + G1a decode + G1b guarded core integration
implemented and validated** (`port/rtl/t1_vis2_int.v`,
`port/rtl/t1_vis2_decode.v`, `port/tb/tb_vis2_unit.v`,
`make -C port vis2-unit`, target-only `make -C port vis2-diag`).
G1b is compiled only with `-DT1_VIS2_SUBSET` in its own `-vis2` build
tree; the default R45/R47 images remain unchanged.  G2 (full-core subset
SoC diagnostics and flag removal) is still open.

## Scope and independence

VIS 2.0 work is split into two layers:

* **G0 (done here)**: pure combinational integer helpers for the
  mask/permute/address-generation subset.  No FPU arithmetic/flags, no
  FRF read/write, no pipeline or thread-state changes, so it cannot move
  the open FPU concurrency failure.
* **G1b (done, guarded)**: wire the verified helpers into the core
  decode/execute path with explicit register-file, GSR, CC and trap
  semantics behind `T1_VIS2_SUBSET`.  It is independent of the L2
  geometry lane D and does not affect the default build.

## G0 implemented subset (OPF encoding matches VIS 2.0)

`port/rtl/t1_vis2_int.v` accepts `opf[8:0]`, `rs1`, `rs2`, current
`gsr_mask[31:0]` (GSR[63:32]) and returns `result[63:0]`,
`gsr_mask_we/gsr_mask_next`, `cc_update/cc_n/cc_z/cc_v/cc_c`, and a
`supported` flag.

| Group | OPF values | Operation |
|---|---|---|
| EDGE8/8N/8L/8LN | `0x000..0x003` | 8-byte edge masks; same-8B-block `left & right`, else `left`; `N` forms do not update CC |
| EDGE16/16N/16L/16LN | `0x004..0x007` | 16-bit edge masks |
| EDGE32/32N/32L/32LN | `0x008..0x00b` | 32-bit edge masks |
| ARRAY8/16/32 | `0x010/0x012/0x014` | 3-D address field packing with 5-bit clamp (`bits = min(rs2,5)`) |
| BMASK | `0x019` | `rd = rs1 + rs2`; `GSR.MASK = rd[31:0]` |
| BSHUFFLE | `0x04c` | byte permute from 8 x 4-bit `GSR.MASK` nibbles (0–7 from rs1, 8–15 from rs2) |

Unsupported OPF values leave `result=0`, assert no GSR write/CC update,
and report `supported=0` for future illegal-instruction handling.
EDGE non-N variants compute `subcc(rs1, rs2)` CC: N/Z/V and SPARC borrow
C (`rs1 < rs2`).

## G0 validation evidence

`make -C port vis2-unit` -> `VIS2-UNIT PASS: 67 checks
(edge8/16/32 all variants, array8/16/32, bmask, bshuffle)`.
Vectors cover all 12 EDGE variants in same/different 8-byte blocks,
ARRAY8/16/32 with rs2 clamp (0,1,3,5,6,63), BMASK sum + GSR mask write,
BSHUFFLE ascending/descending lane selection, CC update on non-N vs N
EDGE, and unsupported-OPF flags (`/tmp/opencode/DG_checks.log`).

## G1a decode module (done)

`port/rtl/t1_vis2_decode.v` is the standalone G1a decode table for the G0
subset.  It classifies every OPF into the EDGE/ARRAY/BMASK/BSHUFFLE
classes and emits register-file/GSR/CC side-effect flags:
EDGE/ARRAY/BMASK use integer registers (EXU path), BSHUFFLE uses FP
registers; BMASK writes `GSR.MASK`, BSHUFFLE reads `GSR.MASK`, non-N EDGE
forms update CC.  `make -C port vis2-unit` now runs both the G0 helper
vectors and an exhaustive 0..511 OPF decode sweep: 17 legal OPF values
(12 EDGE + 3 ARRAY + BMASK + BSHUFFLE), 495 illegal, decode legality
matches `t1_vis2_int.supported` and every effect/class flag
(`VIS2-UNIT PASS: 579 checks ...`, `/tmp/opencode/G1_vis2_decode.log`).

## G1b guarded core integration (done)

All G1b RTL is inside `` `ifdef T1_VIS2_SUBSET`` (or its unchanged
`else` default branch); the target build adds a separate `-vis2`
BUILD_ID and includes `port/rtl/t1_vis2_decode.v` /
`port/rtl/t1_vis2_int.v` through `gen_filelist.py --extra-src`.

1. **IFU decode** (`sparc_ifu_dec.v` / `sparc_ifu.v`): instantiates
   `t1_vis2_decode`; EDGE/ARRAY/BMASK decode as the int-register EXU
   class (`ifu_exu_vis2_int_d`, `ifu_exu_vis2_setcc_d`,
   `ifu_exu_vis2_opf_d[8:0]`).  The int class qualifies `wen_d`,
   `rs1_vld_d`, `rs2_vld_d`, `setcc_d` (only non-N EDGE forms) and is
   excluded from FRF dirty marking; unsupported VIS2 OPFs remain plain
   VIS ops routed to the FFU illegal-VIS trap.
2. **EXU execute** (`sparc_exu_alu.v` / `sparc_exu_ecl.v` /
   `sparc_exu.v` / `sparc.v`): `t1_vis2_int` runs in E stage and
   overrides the ALU result mux for EDGE/ARRAY/BMASK.  ECL overrides
   both XCC (64-bit subtract) and ICC (low-32 subtract) when
   `vis2_setcc_e` is active, matching V9 dual-CC semantics; regression
   checks both the non-overflow case and a 64-bit/32-bit divergent case.
3. **FFU/GSR sequencing** (`sparc_ffu_ctl_visctl.v`, `sparc_ffu_vis.v`,
   `sparc_ffu_dp.v`, `sparc_ffu_ctl.v`, `sparc_ffu.v`): the VIS legal
   list accepts the 17 G1 OPFs; int-class VIS ops are `vis_nofrf` and
   excluded from FRF writeback, while BSHUFFLE remains an FP-register
   read/write op.  BMASK result data follows the existing alignaddr
   M->W->W2 alignment and updates the existing per-thread `gsr[36:5]`
   storage (no duplicate mask register); BSHUFFLE reads `GSR.MASK` for
   the instruction's own tid through a FFU-DP per-thread mux.
4. **Pipeline/retire/illegal test** (`port/diag/vis2_subset.s`,
   `port/diag/vis2_illegal.s`, `port/Makefile` `vis2-diag`):
   * 4-thread legal diag exercises per-thread BMASK -> GSR.MASK ->
     BSHUFFLE result isolation (4 distinct masks/results), EDGE8/
     EDGE8L/EDGE8N result + CCR (including XCC vs ICC divergence),
     ARRAY8/16/32, BMASK sum + GSR.MASK, and an annulled delay-slot
     BMASK (no rd/GSR update).
   * unsupported-OPF vehicle emits OPF `0x00c`; it must trap through
     vector `tt=0x10` (line `fff0000200`) and produce DIAG FAIL, never
     execute as a no-op/legal op.

## G1b validation evidence

* Default: `make -C port vis2-unit l2-geometry-audit` PASS
  (`vis2-unit` 579 checks; L2 baseline geometry audit PASS,
  `/tmp/opencode/G1b_unit_gate.log`); default `core1_rtl.f` SHA-256
  remained `dd567323...0ce1fe` before/after; default `make -C port
  icarus` PASS (`/tmp/opencode/G1b_default_icarus.log`); default
  `make -C port diag-run DIAG=port/diag/mt_boot_smoke.s THREADS=4`
  PASS (`/tmp/opencode/G1b_default_smoke.log`).
* Target: `make -C port vis2-diag` PASS
  (`/tmp/opencode/G1b_vis2_diag.log`): legal 4-thread log
  `port/build/sparc-smt4-fpu1-vis2/vis2/vis2_subset.log` shows the four
  thread-specific scratch results and `DIAG PASS: good trap,
  thread_status=000000000000000f`; illegal log
  `.../vis2/vis2_illegal.log` shows `line=fff0000200` (tt 0x10) and
  `DIAG FAIL: bad trap, thread_status=0000000f00000001`.
* Target SMT1: `make -C port VIS2_SUBSET=1 SMT=1 icarus` PASS and
  single-thread legal diag PASS
  (`/tmp/opencode/G1b_vis2_smt1_compile.log`,
  `/tmp/opencode/G1b_vis2_smt1_diag.log`).

## Honest limits

* G1b covers the G0 subset only (`EDGE`/`ARRAY`/`BMASK`/`BSHUFFLE`);
  `PDIST`, partitioned multiply/compare/pack/expand and other VIS/VIS2
  operations remain outside this subset and follow as separate vectors.
  Unsupported VIS OPFs still trap.
* Full-core G1b evidence is the `tb_diag` harness (uncached I-fetch),
  not a target full-SoC `cmp_top_env`/`soc-sim` VIS2 run yet; ECC
  rollback injection specifically for the new VIS2 path is not added in
  this pass (the shared FFU kill/flush path is exercised via the
  annulled-delay-slot BMASK case).
* G2 (full-core subset diagnostics across SoC harnesses and removal of
  the subset build flag) remains open; default R45/R47 images are
  intentionally not switched to VIS2.
