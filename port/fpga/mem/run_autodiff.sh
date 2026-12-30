#!/usr/bin/env bash
# Round 29 (TODO 7.3): auto-diff harness.
# Round 35: no silent SKIP for missing models; the behavioral ref run is
# also required to reproduce the committed golden log byte-for-byte.
#
# For every memory type that has an FPGA inference model in
# port/fpga/mem/t1mem_<name>_core_fpga.v, compile the golden unit
# testbench twice - once against the behavioral core
# (design/sys/iop/srams/rtl/t1mem_<name>_core.v) and once against the
# FPGA inference model - run both, compare the ref log against the
# committed golden in port/tb/t1mem/golden/<name>.golden, and compare
# keyed outputs with autodiff_cmp.py under the per-type exception spec
# (port/fpga/mem/spec_<name>.txt, optional).
#
# Usage: bash port/fpga/mem/run_autodiff.sh [name ...]
#   no args: all 18 converted memory types (a missing model is a FAIL).
#
# Logs land in /tmp/opencode/t1mem_autodiff/<name>.{ref,fpga}.log
# Exit 0 iff every requested type passed all checks.

set -u

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
TB="$ROOT/port/tb/t1mem"
RTL="$ROOT/design/sys/iop/srams/rtl"
COMMON="$ROOT/design/sys/iop/common/rtl"
INCLUDE="$ROOT/design/sys/iop/include"
FPGAMEM="$ROOT/port/fpga/mem"
GOLD="$TB/golden"
BUILD="/tmp/opencode/t1mem_autodiff"
mkdir -p "$BUILD"

ALL_TYPES="rf32x108 rf16x160 rf16x128d rf32x80 rf32x152b cm16x40 cm16x40b rf16x32 idct icd dcd scm dcm l2t l2d tlb irf frf"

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
  # All L2/memory cores consume design/sys/iop/include/t1_l2_geometry.vh.
  echo "-I $INCLUDE"
}

if [ "$#" -gt 0 ]; then
  types="$*"
else
  types="$ALL_TYPES"
fi

status=0
ran=0
expected=0
for name in $types; do
  expected=$((expected+1))
  case " $ALL_TYPES " in
    *" $name "*) ;;
    *)
      echo "== $name: FAIL (unknown memory type; known: $ALL_TYPES) =="
      status=1
      continue
      ;;
  esac

  fpgacore="$FPGAMEM/t1mem_${name}_core_fpga.v"
  behavcore="$RTL/t1mem_${name}_core.v"
  tb="$TB/tb_t1mem_${name}.v"
  golden="$GOLD/${name}.golden"
  spec="$FPGAMEM/spec_${name}.txt"
  [ -e "$spec" ] || spec=/dev/null

  missing=""
  [ -e "$fpgacore" ] || missing="$missing $fpgacore"
  [ -e "$behavcore" ] || missing="$missing $behavcore"
  [ -e "$tb" ] || missing="$missing $tb"
  [ -e "$golden" ] || missing="$missing $golden"
  if [ -n "$missing" ]; then
    echo "== $name: FAIL (missing:$missing) =="
    status=1
    continue
  fi

  extra="$(spec_for "$name")"
  inc="$(inc_for "$name")"
  ok=1
  for variant in ref fpga; do
    if [ "$variant" = ref ]; then core="$behavcore"; else core="$fpgacore"; fi
    out="$BUILD/tb_${name}_${variant}.vvp"
    # shellcheck disable=SC2086
    if ! iverilog -g2005 -DRTL_L2_POR_INIT -DRTL_ANY_POR_INIT \
        -o "$out" "$tb" $extra "$core" -I "$RTL" $inc \
        > "$BUILD/${name}_${variant}.compile.log" 2>&1; then
      echo "== $name: FAIL ($variant compile rc!=0, see $BUILD/${name}_${variant}.compile.log) =="
      status=1
      ok=0
      break
    fi
    if ! vvp "$out" > "$BUILD/${name}.${variant}.log" 2>&1; then
      echo "== $name: FAIL ($variant run rc!=0, see $BUILD/${name}.${variant}.log) =="
      status=1
      ok=0
      break
    fi
  done
  if [ "$ok" -ne 1 ]; then
    continue
  fi

  # Soundness: the behavioral reference must reproduce the committed golden.
  if ! cmp -s "$BUILD/${name}.ref.log" "$golden"; then
    echo "== $name: FAIL (ref log does not match committed golden $golden) =="
    diff -u "$golden" "$BUILD/${name}.ref.log" | head -40
    status=1
  fi

  ran=$((ran+1))
  python3 "$FPGAMEM/autodiff_cmp.py" \
    "$BUILD/${name}.ref.log" "$BUILD/${name}.fpga.log" "$spec" "$name" \
    > "$BUILD/${name}.diff.log" 2>&1
  rc=$?
  cat "$BUILD/${name}.diff.log"
  [ "$rc" -ne 0 ] && status=1
done

if [ "$ran" -ne "$expected" ]; then
  echo "== autodiff FAIL: only $ran/$expected requested types were compared =="
  status=1
fi
if [ "$expected" -eq 0 ]; then
  echo "== autodiff FAIL: no types requested =="
  status=1
fi
echo "== autodiff overall: $([ "$status" -eq 0 ] && echo PASS || echo FAIL) ($ran/$expected types compared) =="
exit "$status"
