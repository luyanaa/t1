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

# Verdict classes (round-62 review hardening - the matrix used to count
# only '|FAIL' lines, so a killed worker or a lane that never started was
# invisible):
#   PASS         lane completed green (make rc=0 - the cmp-diag Makefile
#                target itself greps the sim log for the DIAG PASS verdict,
#                so make rc=0 cannot be a silent pass-through)
#   FAIL         real functional red: the bench/simulation reached a
#                verdict-bearing or error state (error line, missing DIAG
#                PASS after $finish, compile/elab error of the config)
#   TIMEOUT      wall-clock timeout kill: the sim log ends mid-progress
#                with no error lines and no $finish - NOT a design red
#   INFRA_ERROR  the lane never really ran: missing/empty logs, image
#                build or elab infrastructure failure, unknown lane kind
#   NOT_RUN      no terminal record exists at all (synthesized by the
#                summary accounting, never written by a worker)
classify_diag_log() {
  # $1 = sim log (CMP_LOG), $2 = make log (image build + cmp-diag recipe)
  local simlog="$1" makelog="$2"
  if [ ! -s "$simlog" ]; then echo INFRA_ERROR; return; fi
  # The cmp-diag recipe distinguishes its own failure causes - trust its
  # strings, they are authoritative for what make observed.  ANCHORED at
  # line start: make echoes the recipe text itself into the log, and the
  # recipe literally contains these strings inside echo statements.
  if grep -q "^CMP-DIAG FAIL (error line above" "$makelog" 2>/dev/null; then echo FAIL; return; fi
  if grep -q "^CMP-DIAG FAIL (no DIAG PASS verdict" "$makelog" 2>/dev/null; then echo FAIL; return; fi
  if grep -q "^CMP-DIAG FAIL (exit or timeout" "$makelog" 2>/dev/null; then
    # vvp/timeout nonzero exit.  If the sim reached $finish it ENDED and
    # the nonzero exit means a real red (or a verdict the error regex
    # missed); an abrupt log end means the wall-clock killed a healthy,
    # still-progressing simulation - the classic false red.
    if grep -q '\$finish called' "$simlog"; then echo FAIL; else echo TIMEOUT; fi
    return
  fi
  # make failed before/outside the cmp-diag recipe: image build, elab or
  # environment - the lane never produced simulation evidence.
  echo INFRA_ERROR
}
classify_make_log() {
  # $1 = the make target's own log (make: lanes)
  local log="$1"
  if [ ! -s "$log" ]; then echo INFRA_ERROR; return; fi
  if grep -q '\$finish called' "$log"; then echo FAIL; return; fi
  # a compile/elab error of this configuration is a REAL red (the config
  # does not build), not bench infrastructure:
  if grep -qiE 'error|FAIL' "$log"; then echo FAIL; return; fi
  # non-empty, errorless, unfinished: killed mid-flight.
  echo TIMEOUT
}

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
    local verdict=""
    case "$kind" in
      make)
        echo "--- $name : make $rest"
        ( cd "$TOP" && make -C port $mkargs $rest ) > "$cellout/$rest.log" 2>&1 || lrc=$?
        if [ $lrc -ne 0 ]; then
          verdict=$(classify_make_log "$cellout/$rest.log")
        fi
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
        if [ $lrc -ne 0 ]; then
          verdict=$(classify_diag_log "$cellout/$dname.log" "$cellout/$dname.build.log")
        fi
        ;;
      *)
        echo "--- $name : UNKNOWN lane kind '$kind'"; lrc=2
        ;;
    esac
    if [ $lrc -eq 0 ]; then
      echo "$name|$lane|PASS" >> "$OUT/results.txt"
    else
      echo "$name|$lane|${verdict:-INFRA_ERROR}(rc=$lrc)" >> "$OUT/results.txt"
      rc_all=1
    fi
  done
  echo "### CELL $name verdict=$([ $rc_all -eq 0 ] && echo PASS || echo RED)"
  # Deliberately ALWAYS return 0 when this worker completed its lane loop:
  # lane verdicts are data in results.txt, and the xargs exit status must
  # stay meaningful for the ONE thing only the parent can judge - whether
  # every worker terminated normally.  A nonzero worker return would
  # poison that signal (xargs rc 123 on any red lane).
  return 0
}
export -f run_cell classify_diag_log classify_make_log
export TOP OUT COMMON

: > "$OUT/results.txt"
printf '%s\n' "${CELLS[@]}" | xargs -P "$JOBS" -I{} bash -c 'run_cell "$@"' _ {}
xrc=$?

# ---------- summary + strict accounting -------------------------------
# Round-62 review hardening: the matrix is green only if ALL THREE hold -
#   1. every worker terminated normally (xargs rc == 0);
#   2. every SCHEDULED lane produced EXACTLY ONE terminal record;
#   3. every recorded verdict is PASS (no FAIL/TIMEOUT/INFRA/NOT_RUN).
missing=0
dups=0
while IFS='|' read -r cname ccores csmt cfpu cvis2 cmemimpl caxidram cextra; do
  for lane in $COMMON $cextra; do
    [ -n "$lane" ] || continue
    n=$(grep -cF "$cname|$lane|" "$OUT/results.txt" || true)
    if [ "$n" -eq 0 ]; then
      echo "$cname|$lane|NOT_RUN" >> "$OUT/results.txt"
      missing=$((missing+1))
    elif [ "$n" -gt 1 ]; then
      echo "  DUPLICATE   $cname|$lane  ($n terminal records - accounting broken)"
      dups=$((dups+1))
    fi
  done
done < <(printf '%s\n' "${CELLS[@]}")
echo
echo "================ CONFIG MATRIX SUMMARY ================"
sort "$OUT/results.txt" | awk -F'|' '{printf "  %-12s %-44s %s\n", $1, $2, $3}'
bad=$(grep -cE '\|(FAIL|TIMEOUT|INFRA_ERROR|NOT_RUN)' "$OUT/results.txt" || true)
passn=$(grep -c '|PASS' "$OUT/results.txt" || true)
cells=$(printf '%s\n' "${CELLS[@]}" | wc -l)
echo "config matrix: $cells cells, $passn passing lanes, $bad red/timeout/infra/not-run, $dups duplicate records, xargs rc=$xrc (logs in $OUT)"
[ "$xrc" -eq 0 ] && [ "$bad" -eq 0 ] && [ "$dups" -eq 0 ]
