#!/usr/bin/env bash
# Compile and run the three golden memory-wrapper testbenches.
# Outputs: port/tb/t1mem/golden/<name>.golden
set -u

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
TB="$ROOT/port/tb/t1mem"
RTL="$ROOT/design/sys/iop/srams/rtl"
GOLD="$TB/golden"
BUILD="/tmp/opencode/t1mem_golden_build"

mkdir -p "$GOLD" "$BUILD"

status=0
for name in rf32x108 rf16x160 rf16x128d; do
  echo "== $name: compile =="
  echo "iverilog -g2005 -DRTL_L2_POR_INIT -o $BUILD/tb_t1mem_${name}.vvp $TB/tb_t1mem_${name}.v $RTL/bw_r_${name}.v -I $RTL"
  iverilog -g2005 -DRTL_L2_POR_INIT \
    -o "$BUILD/tb_t1mem_${name}.vvp" \
    "$TB/tb_t1mem_${name}.v" "$RTL/bw_r_${name}.v" -I "$RTL"
  rc=$?
  echo "compile_rc=$rc"
  if [ "$rc" -ne 0 ]; then
    status=1
    continue
  fi

  echo "== $name: run =="
  vvp "$BUILD/tb_t1mem_${name}.vvp" > "$GOLD/${name}.golden"
  rc=$?
  echo "run_rc=$rc"
  if [ "$rc" -ne 0 ]; then
    status=1
  fi
done

exit "$status"
