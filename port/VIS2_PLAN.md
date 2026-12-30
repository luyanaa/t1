# VIS 2.0 subset development lane (G)

Status: **G0 standalone integer helper + G1a decode classification
implemented and unit-tested** (`port/rtl/t1_vis2_int.v`,
`port/rtl/t1_vis2_decode.v`, `port/tb/tb_vis2_unit.v`,
`make -C port vis2-unit`).  This lane is deliberately isolated from the
open FPU-concurrency anomaly and from the baseline SoC images: it adds
standalone combinational blocks first and does not alter the shared
EXU/FFU/FRF pipeline.

## Scope and independence

VIS 2.0 work is split into two layers:

* **G0 (done here)**: pure combinational integer helpers for the
  mask/permute/address-generation subset.  No FPU arithmetic/flags, no
  FRF read/write, no pipeline or thread-state changes, so it cannot move
  the open FPU concurrency failure.
* **G1+ (next)**: wire the verified helpers into the core decode/execute
  path with explicit register-file and trap semantics.  G1 is only an
  integration PR after G0 reference-vector signoff; it is independent of
  the L2 geometry lane D.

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

## G1b integration plan (not yet wired)

1. Decode classification in EXU/FFU control (`sparc_exu_*` /
   `sparc_ffu_ctl_visctl.v`): add VIS 2.0 OPF table alongside existing
   `add/align/vis_logic/siam/alignaddr`; keep unsupported OPF trapping.
   EDGE/ARRAY/BMASK use integer/control operands (EXU path, matching the
   documented T1 EXU BMASK support); BSHUFFLE uses FP register operands
   and GSR.MASK through the FFU after the FPU anomaly is closed.
2. GSR.MASK write/read sequencing for BMASK/BSHUFFLE must follow the
   existing per-thread GSR state update rules (`sparc_ffu_ctl_visctl.v`);
   do not create a second unsynchronized mask register.
3. Add pipeline/retire tests (thread-id, flush, ECC/rollback, illegal
   VIS2 trap) using both the isolated G0 vectors and full-core
   `tb_diag`/SoC diagnostics.
4. Only after G1 unit-level pass, enable a VIS2 subset build flag; keep
   the default R45/R47 images unchanged.

## Honest limits

* G0 is a standalone helper module, not an architectural VIS 2.0
  implementation yet: no core decode integration, no architectural
  exception/CC writeback validation, and no BSHUFFLE integration into
  FP/FRF pipelines.
* `PDIST`, partitioned multiply/compare/pack/expand and other VIS/VIS2
  operations remain outside G0; they will be scheduled as separate
  sub-vectors after the mask/permute baseline is wired.
