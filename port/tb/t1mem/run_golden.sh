#!/usr/bin/env bash
# Compile and run the sixteen golden memory-wrapper testbenches.
# Outputs: port/tb/t1mem/golden/<name>.golden
set -u

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
TB="$ROOT/port/tb/t1mem"
RTL="$ROOT/design/sys/iop/srams/rtl"
COMMON="$ROOT/design/sys/iop/common/rtl"
INCLUDE="$ROOT/design/sys/iop/include"
GOLD="$TB/golden"
BUILD="/tmp/opencode/t1mem_golden_build"

mkdir -p "$GOLD" "$BUILD"

status=0
for name in rf32x108 rf16x160 rf16x128d rf32x80 rf32x152b cm16x40 cm16x40b \
            rf16x32 idct icd dcd scm dcm l2t l2d tlb irf frf scrub; do
  extra=""
  inc=""
  wrap="$RTL/bw_r_${name}.v"
  case "$name" in
    scrub)
      wrap="$RTL/bw_r_rf16x32.v $RTL/bw_r_rf32x108.v"
      extra="$RTL/t1mem_rf16x32_core.v $RTL/t1mem_rf32x108_core.v"
      ;;
    rf32x108|rf16x160|rf16x128d)
      extra="$RTL/t1mem_${name}_core.v"
      ;;
    rf32x80|rf32x152b)
      extra="$RTL/t1mem_${name}_core.v $COMMON/swrvr_clib.v $COMMON/swrvr_dlib.v"
      ;;
    cm16x40|cm16x40b)
      extra="$RTL/t1mem_${name}_core.v"
      ;;
    rf16x32|idct)
      extra="$RTL/t1mem_${name}_core.v"
      ;;
    icd)
      extra="$RTL/t1mem_icd_core.v $COMMON/swrvr_clib.v $COMMON/swrvr_dlib.v"
      inc="-I $INCLUDE"
      ;;
    dcd)
      extra="$RTL/t1mem_dcd_core.v $ROOT/design/sys/iop/sparc/lsu/rtl/lsu_dc_parity_gen.v"
      ;;
    scm)
      extra="$RTL/t1mem_scm_core.v"
      ;;
    dcm)
      extra="$RTL/t1mem_dcm_core.v"
      ;;
    l2t)
      extra="$RTL/t1mem_l2t_core.v"
      ;;
    l2d)
      extra="$RTL/t1mem_l2d_core.v"
      ;;
    tlb)
      extra="$RTL/t1mem_tlb_core.v"
      inc="-I $INCLUDE"
      ;;
    irf|frf)
      extra="$RTL/t1mem_${name}_core.v $COMMON/swrvr_clib.v $COMMON/swrvr_dlib.v"
      ;;
  esac
  echo "== $name: compile =="
  echo "iverilog -g2005 -DRTL_L2_POR_INIT -DRTL_ANY_POR_INIT -o $BUILD/tb_t1mem_${name}.vvp $TB/tb_t1mem_${name}.v $wrap $extra -I $RTL $inc"
  # shellcheck disable=SC2086
  iverilog -g2005 -DRTL_L2_POR_INIT -DRTL_ANY_POR_INIT \
    -o "$BUILD/tb_t1mem_${name}.vvp" \
    "$TB/tb_t1mem_${name}.v" $wrap $extra -I "$RTL" $inc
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
