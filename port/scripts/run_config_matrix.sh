#!/usr/bin/env bash
# run_config_matrix.sh - review item 2: FULL-CONFIGURATION COMBINATION
# REGRESSION.
#
# The per-profile regressions (regress-unit / -core / -modern / -system /
# -axi / vis2-*) all run in ONE configuration (the default
# CORES=1 SMT=4 FPU=1 VIS2=0 MEM_IMPL=behavioral AXI_DRAM=1 tree), so a
# change that only breaks one other configuration (SMT1, FPU off, two
# cores, the FPGA memory model, the VIS2 subset, the legacy memory
# backend) cannot hide behind a green default run.
#
# This script runs a representative lane set across the configuration
# matrix.  Each cell gets its OWN build tree (BUILD_ID=cfgmatrix-<cell>),
# so the cells never share a compiled environment and can run in
# parallel.  Every cell records a PASS/FAIL verdict per lane; the script
# fails if ANY lane is red.
#
# Lane kinds:
#   make:<target>                  -> run that make target in the cell
#   diag:<name>:<maxcyc>:<thr>:<pa> -> build the diag image, run it through
#                                     the cell's full-chip env
#                                     (maxcyc = bench max_cycle,
#                                      thr = bench +threads, pa = extra
#                                      plusargs, may be empty)
#
# The lane set covers the concerns the review named:
#   MMU    -> mmu_xlate (translate + TLB); mmu_shoot (cross-core TLB
#               shootdown) runs in the core2 cell only (it needs CORES=2)
#   AXI    -> mem_evict (dirty-line write-back through the AXI memory)
#   Atomic -> atomic_l2 (atomics through the L2)
#   L2     -> ifill_l2 (I-fetch fill through the L2)
#   ECC    -> ras_ceue with +ras_inject (CE/UE injection -> ESR/CPX/trap)
#   banks  -> ras_4bank_clr with +ras_inject (all four L2 ESR banks read
#             back: per-bank error recording, the all-banks consistency
#             vehicle; the wedge-free variant)
#   SMP    -> smp_xcore        (two-core cell only)
#   VIS2   -> vis2-diag-target (VIS2 cell only)
#
# NOT a matrix cell: MEM_IMPL=fpga.  MEM_IMPL only selects the small-SoC
# memory model compared by the `soc-sim-memimpl` lane; it does not change
# the full-chip cmp_top_env netlist, so a "fpga" cell would only duplicate
# `base` under a different build-tree name.  The fpga memory model is
# covered by `soc-sim-memimpl` (both models, identical boot scoreboard).
#
# usage: run_config_matrix.sh [cell ...]
# env:   CONFIG_MATRIX_JOBS (default 3)   parallelism
#        CONFIG_MATRIX_OUT  (default /tmp/opencode/config_matrix)
set -u

PORT="$(cd "$(dirname "$0")/.." && pwd)"        # .../port
TOP="$(cd "$PORT/.." && pwd)"
OUT="${CONFIG_MATRIX_OUT:-/tmp/opencode/config_matrix}"
JOBS="${CONFIG_MATRIX_JOBS:-3}"
mkdir -p "$OUT"

# Lane parameters are the PROVEN ones from port/Makefile (regress-memif /
# regress-ras), not guesses:
#   mmu_xlate   regress-memif  : 28000 cycles, 1 thread
#   atomic_l2   regress-memif  : 40000 cycles, 1 thread
#   ifill_l2    regress-memif  : 20000 cycles, 1 thread
#   mem_evict   regress-memif  : 20000 cycles, 1 thread
#   ras_ceue    regress-ras     : 52000 cycles, 1 thread, +ras_inject
#   ras_4bank_clr               : 100000 cycles - the first matrix run showed
#               the AXI backend run hits the 52000 cap mid-diag (memlegacy
#               finishes at ~32500000 ps), so this budget is 2x the cap the
#               diag actually needs on the slower backend.
#   mmu_shoot   regress-shoot   : 60000 cycles, 8 threads, CORES=2  ->
#               the cross-core shootdown vehicle needs TWO cores and its
#               8 threads, so it belongs to the core2 cell ONLY.  Running it
#               in a 1-core cell with 1 thread is a configuration error of
#               the matrix, not a design failure.
COMMON="make:diag-smoke diag:mmu_xlate:28000:1: diag:atomic_l2:40000:1: \
diag:ifill_l2:20000:1: diag:mem_evict:20000:1: \
diag:ras_ceue:52000:1:+ras_inject diag:ras_4bank_clr:100000:1:+ras_inject"

# name|cores|smt|fpu|vis2|memimpl|axidram|extra lanes
ALL_CELLS=(
"base|1|4|1|0|behavioral|1|"
"smt1|1|1|1|0|behavioral|1|"
"smt2|1|2|1|0|behavioral|1|"
"nofpu|1|4|0|0|behavioral|1|"
"core2|2|4|1|0|behavioral|1|diag:smp_xcore:60000:8: diag:mmu_shoot:60000:8:"
"vis2|1|4|1|1|behavioral|1|make:vis2-diag-target"
"memlegacy|1|4|1|0|behavioral|0|"
)

SEL="$*"
CELLS=()
for c in "${ALL_CELLS[@]}"; do
  if [ -z "$SEL" ]; then CELLS+=("$c"); continue; fi
  for s in $SEL; do
    case "$c" in "$s|"*) CELLS+=("$c"); break;; esac
  done
done
[ ${#CELLS[@]} -gt 0 ] || { echo "no cell matches '$SEL'"; exit 2; }

run_cell() {
  local spec="$1"
  IFS='|' read -r name cores smt fpu vis2 memimpl axidram extra <<< "$spec"
  local bid="cfgmatrix-$name"
  local cellout="$OUT/$name"
  mkdir -p "$cellout"
  local mkargs="BUILD_ID=$bid CORES=$cores SMT=$smt FPU=$fpu VIS2_SUBSET=$vis2 MEM_IMPL=$memimpl AXI_DRAM=$axidram"

  echo "### CELL $name  cores=$cores smt=$smt fpu=$fpu vis2=$vis2 mem=$memimpl axi=$axidram"
  local rc_all=0
  for lane in $COMMON $extra; do
    [ -n "$lane" ] || continue
    local kind="${lane%%:*}"
    local rest="${lane#*:}"
    local lrc=0
    case "$kind" in
      make)
        echo "--- $name : make $rest"
        ( cd "$TOP" && make -C port $mkargs $rest ) > "$cellout/$rest.log" 2>&1 || lrc=$?
        ;;
      diag)
        local dname cyc thr pa
        IFS=':' read -r dname cyc thr pa <<< "$rest"
        echo "--- $name : diag $dname (max_cycle=$cyc threads=$thr pa=$pa)"
        ( cd "$TOP" && make -C port $mkargs "$TOP/port/build/$bid/diag/$dname/$dname.mem" ) \
            > "$cellout/$dname.build.log" 2>&1 || lrc=$?
        if [ $lrc -eq 0 ]; then
          ( cd "$TOP" && make -C port $mkargs cmp-diag \
              CMP_MEM="$TOP/port/build/$bid/diag/$dname/$dname.mem" \
              CMP_LOG="$cellout/$dname.log" \
              CMP_THREADS="$thr" \
              CMP_MAXCYCLE="$cyc" \
              CMP_TIMEOUT=$(( cyc >= 100000 ? 7200 : cyc >= 52000 ? 5400 : 2700 )) \
              EXTRA_PLUSARGS="$pa" ) \
              >> "$cellout/$dname.build.log" 2>&1 || lrc=$?
        fi
        ;;
      *)
        echo "--- $name : UNKNOWN lane kind '$kind'"; lrc=2
        ;;
    esac
    if [ $lrc -eq 0 ]; then
      echo "$name|$lane|PASS" >> "$OUT/results.txt"
    else
      echo "$name|$lane|FAIL(rc=$lrc)" >> "$OUT/results.txt"
      rc_all=1
    fi
  done
  echo "### CELL $name verdict=$([ $rc_all -eq 0 ] && echo PASS || echo FAIL)"
  return $rc_all
}
export -f run_cell
export TOP OUT COMMON

: > "$OUT/results.txt"
printf '%s\n' "${CELLS[@]}" | xargs -P "$JOBS" -I{} bash -c 'run_cell "$@"' _ {}

echo
echo "================ CONFIG MATRIX SUMMARY ================"
sort "$OUT/results.txt" | awk -F'|' '{printf "  %-12s %-38s %s\n", $1, $2, $3}'
fails=$(grep -c '|FAIL' "$OUT/results.txt" || true)
cells=$(printf '%s\n' "${CELLS[@]}" | wc -l)
echo "config matrix: $cells cells, $fails failing lanes (logs in $OUT)"
[ "$fails" -eq 0 ]
