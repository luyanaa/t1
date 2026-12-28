#!/bin/bash
# Build and run legacy port/diag sources on the small SoC (round 34).
# Usage: soc_diags.sh <build_dir> [diag_name ...]
set -e
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
BUILD="${1:-$ROOT/port/build/sparc-smt4-fpu1}"
shift || true
if [ "$#" -eq 0 ]; then
  set -- mem_rw mem_2st mem_img mem_line mem_dump soc_mem_sub soc_atomic_l2
fi
for name in "$@"; do
  src="$ROOT/port/diag/${name}.s"
  dir="$BUILD/soc_diag/${name}"
  mkdir -p "$dir"
  python3 "$ROOT/port/scripts/soc_diag_build.py" "$src" "$dir" > "$dir/build.log" 2>&1
  iverilog -g2005 -I "$ROOT/design/sys/iop/include" -s tb_soc_top \
    -DRTL_FF_POR_INIT -f "$BUILD/core1_rtl.f" \
    "$dir/t1_boot_rom.v" \
    "$ROOT/port/rtl/t1_uart.v" "$ROOT/port/rtl/t1_timer.v" \
    "$ROOT/port/rtl/t1_iob.v" "$ROOT/port/rtl/t1_cmp.v" \
    "$ROOT/port/rtl/t1_soc_top.v" "$ROOT/port/rtl/t1_axi_mem.v" \
    "$ROOT/port/rtl/t1_l2mem_axi_ch.v" "$ROOT/port/rtl/t1_axi_line_master.v" \
    "$ROOT/port/env/axi_sram_model.v" \
    "$ROOT/port/tb/tb_soc_top.v" -o "$dir/tb.vvp"
  timeout 300 vvp "$dir/tb.vvp" +diag_mode +preload="$dir/preload.txt" \
    > "$dir/run.log" 2>&1 || true
  if ! grep -q "SOC DIAG PASS" "$dir/run.log"; then
    echo "SOC DIAG FAIL [$name]:"
    tail -20 "$dir/run.log"
    exit 1
  fi
  echo "SOC DIAG PASS [$name]: $(grep 'SOC DIAG PASS' "$dir/run.log" | tail -1)"
done
