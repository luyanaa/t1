#!/usr/bin/env bash
# Round 29 (TODO 7.3): auto-diff harness.
# For every memory type that has an FPGA inference model in
# port/fpga/mem/t1mem_<name>_core_fpga.v, compile the golden unit
# testbench twice - once against the behavioral core
# (design/sys/iop/srams/rtl/t1mem_<name>_core.v) and once against the
# FPGA inference model - run both, and compare keyed outputs with
# autodiff_cmp.py under the per-type exception spec
# (port/fpga/mem/spec_<name>.txt, optional).
#
# Usage: bash port/fpga/mem/run_autodiff.sh [name ...]
#   no args: all types that have an FPGA model file.
#
# Logs land in /tmp/opencode/t1mem_autodiff/<name>.{ref,fpga}.log
# Exit 0 iff every compared type passes.

set -u

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
TB="$ROOT/port/tb/t1mem"
RTL="$ROOT/design/sys/iop/srams/rtl"
COMMON="$ROOT/design/sys/iop/common/rtl"
INCLUDE="$ROOT/design/sys/iop/include"
FPGAMEM="$ROOT/port/fpga/mem"
BUILD="/tmp/opencode/t1mem_autodiff"
mkdir -p "$BUILD"

# per-type compile extras, mirroring port/tb/t1mem/run_golden.sh.
# (wrapper file list, core-independent extra sources, include flags)
spec_for() {
  case "$1" in
    rf32x108|rf16x160|rf16x128d|rf16x32|idct|scm|dcm|l2t|l2d)
      echo "$RTL/bw_r_${1}.v" ;;
    rf32x80|rf32x152b|irf|frf)
      echo "$RTL/bw_r_${1}.v $COMMON/swrvr_clib.v $COMMON/swrvr_dlib.v" ;;
    cm16x40|cm16x40b)
      echo "$RTL/bw_r_${1}.v" ;;
    icd)
      echo "$RTL/bw_r_icd.v $COMMON/swrvr_clib.v $COMMON/swrvr_dlib.v" ;;
    dcd)
      echo "$RTL/bw_r_dcd.v $ROOT/design/sys/iop/sparc/lsu/rtl/lsu_dc_parity_gen.v" ;;
    tlb)
      echo "$RTL/bw_r_tlb.v" ;;
    *) echo "" ;;
  esac
}
inc_for() {
  case "$1" in
    icd|tlb) echo "-I $INCLUDE" ;;
    *) echo "" ;;
  esac
}

if [ "$#" -gt 0 ]; then
  types="$*"
else
  types=""
  for f in "$FPGAMEM"/t1mem_*_core_fpga.v; do
    [ -e "$f" ] || continue
    b="$(basename "$f")"
    types="$types ${b#t1mem_}"
  done
  types="$(echo "$types" | sed 's/_core_fpga\.v//g')"
fi

status=0
ran=0
for name in $types; do
  fpgacore="$FPGAMEM/t1mem_${name}_core_fpga.v"
  behavcore="$RTL/t1mem_${name}_core.v"
  tb="$TB/tb_t1mem_${name}.v"
  spec="$FPGAMEM/spec_${name}.txt"
  [ -e "$spec" ] || spec=/dev/null
  if [ ! -e "$fpgacore" ] || [ ! -e "$behavcore" ] || [ ! -e "$tb" ]; then
    echo "== $name: SKIP (missing fpga core / behavioral core / tb) =="
    continue
  fi
  ran=$((ran+1))
  extra="$(spec_for "$name")"
  inc="$(inc_for "$name")"

  for variant in ref fpga; do
    if [ "$variant" = ref ]; then core="$behavcore"; else core="$fpgacore"; fi
    out="$BUILD/tb_${name}_${variant}.vvp"
    # shellcheck disable=SC2086
    if ! iverilog -g2005 -DRTL_L2_POR_INIT -DRTL_ANY_POR_INIT \
        -o "$out" "$tb" $extra "$core" -I "$RTL" $inc \
        > "$BUILD/${name}_${variant}.compile.log" 2>&1; then
      echo "== $name: FAIL ($variant compile rc!=0, see $BUILD/${name}_${variant}.compile.log) =="
      status=1
      continue 2 2>/dev/null || true
    fi
    vvp "$out" > "$BUILD/${name}.${variant}.log" 2>&1
    rc=$?
    if [ "$rc" -ne 0 ]; then
      echo "== $name: FAIL ($variant run rc=$rc) =="
      status=1
      continue 2 2>/dev/null || true
    fi
  done

  python3 "$FPGAMEM/autodiff_cmp.py" \
    "$BUILD/${name}.ref.log" "$BUILD/${name}.fpga.log" "$spec" "$name" \
    > "$BUILD/${name}.diff.log" 2>&1
  rc=$?
  cat "$BUILD/${name}.diff.log"
  [ "$rc" -ne 0 ] && status=1
done

echo "== autodiff overall: $([ "$status" -eq 0 ] && echo PASS || echo FAIL) ($ran types compared) =="
exit "$status"
