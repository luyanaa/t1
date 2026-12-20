#!/bin/bash
# gen_matrix.sh - regress-generator lane (TODO 6.1/6.2).
# Compiles the cmp environment for every legal (CORES, SMT, FPU)
# combination in the support matrix and lets the vvp rule's
# check_elab.py step verify the ACTUAL elaborated instance counts.
# Any cell that fails to compile, or whose elaborated counts disagree
# with the request, fails the whole lane.  Parallelism is bounded
# because each iverilog env compile peaks at multiple GB.
set -u
cd "$(dirname "$0")/.."
JOBS="${GEN_MATRIX_JOBS:-3}"
OUT=/tmp/gen_matrix_$$
mkdir -p "$OUT"

cell() {
  cores=$1 smt=$2 fpu=$3
  tag="c${cores}s${smt}f${fpu}"
  suffix=""
  [ "$cores" = 2 ] && suffix="-c2"
  mf="build/sparc-smt${smt}-fpu${fpu}${suffix}/config_manifest.txt"
  if make cmp-env-build CORES=$cores SMT=$smt FPU=$fpu > "$OUT/$tag.log" 2>&1 \
     && [ -f "$mf" ] && ! grep -q FAIL "$mf"; then
    echo "$tag: PASS" >> "$OUT/results.txt"
  else
    echo "$tag: FAIL (log $OUT/$tag.log)" >> "$OUT/results.txt"
  fi
}
export -f cell
export OUT

for cores in 1 2; do
 for smt in 1 2 4; do
  for fpu in 0 1; do
   echo "$cores $smt $fpu"
  done
 done
done | xargs -P "$JOBS" -n3 bash -c 'cell "$@"' _

sort "$OUT/results.txt" | tee "$OUT/summary.txt"
fails=$(grep -c FAIL "$OUT/summary.txt" || true)
echo "gen_matrix: $((12 - fails))/12 cells pass; logs in $OUT"
[ "$fails" = 0 ]
