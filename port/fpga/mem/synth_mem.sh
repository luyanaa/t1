#!/usr/bin/env bash
# Round 29 (TODO 7.3): batch synthesis of memory models for the FPGA
# resource report.  For each type, synthesizes BOTH implementations:
#   ref  - behavioral core design/sys/iop/srams/rtl/t1mem_<n>_core.v
#   fpga - inference model port/fpga/mem/t1mem_<n>_core_fpga.v (if present)
# for each requested vendor target.  Writes raw yosys logs to
# /tmp/opencode/t1mem_synth/<target>/<type>.<variant>.log; the aggregator
# memmap_report.py parses them.
#
# Usage: bash port/fpga/mem/synth_mem.sh [-t xilinx,gowin,ecp5] [-j N] [type ...]
#   default targets: xilinx,gowin   default types: all 18 converted types
#
# Note: only synthesis (yosys stat), not P&R.  Types without an FPGA
# model are still synthesized ref-only - their behavioral numbers are
# the "unmappable as-is" evidence (latch/FF blowup).
set -u

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
RTL="$ROOT/design/sys/iop/srams/rtl"
FPGAMEM="$ROOT/port/fpga/mem"
OUT="/tmp/opencode/t1mem_synth"
YOSYS="${FPGA_YOSYS:-/opt/oss-cad-suite/bin/yosys}"
[ -x "$YOSYS" ] || YOSYS=yosys

ALL_TYPES="rf32x108 rf16x160 rf16x128d rf32x80 rf32x152b cm16x40 cm16x40b rf16x32 idct icd dcd scm dcm l2t l2d tlb irf frf"
TARGETS="xilinx,gowin"
JOBS=8
types=""

while [ $# -gt 0 ]; do
  case "$1" in
    -t) TARGETS="$2"; shift 2 ;;
    -j) JOBS="$2"; shift 2 ;;
    *) types="$types $1"; shift ;;
  esac
done
[ -n "$types" ] || types=" $ALL_TYPES"

mkdir -p "$OUT"

synth_one() {
  type="$1"; variant="$2"; target="$3"
  if [ "$variant" = ref ]; then
    src="$RTL/t1mem_${type}_core.v"
    # behavioral cores for these types instantiate swrvr scan-flop macros
    case "$type" in
      rf32x80|rf32x152b|icd|irf|frf)
        src="$src $ROOT/design/sys/iop/common/rtl/swrvr_clib.v $ROOT/design/sys/iop/common/rtl/swrvr_dlib.v" ;;
    esac
    # dcd instantiates the LSU parity generator
    [ "$type" = dcd ] && src="$src $ROOT/design/sys/iop/sparc/lsu/rtl/lsu_dc_parity_gen.v"
  else
    src="$FPGAMEM/t1mem_${type}_core_fpga.v"
  fi
  # existence-check only the FIRST file (the core itself; the macro
  # libs are repo-permanent)
  [ -e "${src%% *}" ] || return 0
  dir="$OUT/$target"
  mkdir -p "$dir"
  log="$dir/${type}.${variant}.log"
  case "$target" in
    xilinx) synthcmd="synth_xilinx -family xc7 -top t1mem_${type}_core" ;;
    gowin)  synthcmd="synth_gowin -family gw5a -top t1mem_${type}_core" ;;
    ecp5)   synthcmd="synth_ecp5 -top t1mem_${type}_core" ;;
    *) echo "unknown target $target" >&2; return 1 ;;
  esac
  {
    # behavioral cores reference project include files (ifu.h/sys.h)
    echo "verilog_defaults -add -I$ROOT/design/sys/iop/include"
    echo "read_verilog $src"
    echo "hierarchy -top t1mem_${type}_core"
    echo "$synthcmd"
    echo "stat"
  } > "$dir/${type}.${variant}.ys"
  "$YOSYS" -q -l "$log" -s "$dir/${type}.${variant}.ys" >/dev/null 2>&1
  echo "$type.$variant.$target rc=$?"
}
export -f synth_one
export RTL FPGAMEM OUT YOSYS ROOT

IFS=',' read -ra tlist <<< "$TARGETS"
jobspec=""
for type in $types; do
  for target in "${tlist[@]}"; do
    for variant in ref fpga; do
      echo "$type $variant $target"
    done
  done
done | xargs -P "$JOBS" -n 3 bash -c 'synth_one "$@"' _ 2>/dev/null | sort

echo "synth logs in $OUT"
