#!/bin/bash
# fw_build.sh - build the OS platform firmware image (round 63+).
# usage: fw_build.sh <output.mem> [workdir]
set -e
D=$(cd "$(dirname "$0")" && pwd)
OUT=${1:-/tmp/fw.mem}
WORK=${2:-/tmp/opencode/fwbuild}
mkdir -p "$WORK"
AS=sparc64-linux-gnu-as
CC=sparc64-linux-gnu-gcc-14
LD=sparc64-linux-gnu-ld
# flavor: default jumps to the kernel after boot messages;
# FW_SELFTEST=1 selects the selftest+reset image used for firmware validation.
if [ "${FW_SELFTEST:-0}" = "1" ]; then
  EXTRAFLAGS="-DFW_SELFTEST"
else
  EXTRAFLAGS=""
fi
CFLAGS="-ffreestanding -fno-builtin -nostdlib -nostdinc -fno-pic -fno-pie \
        -m64 -mcpu=niagara -mcmodel=medany -O2 -Wall -fno-jump-tables"
# -fno-jump-tables (round 63): gcc compiled fw_hv_dispatch's switch as a
# jump table of ABSOLUTE RED-window addresses; copy-executed code then
# pinballed back into slow uncached RED fetches on every dispatch,
# defeating the copy relocation.  Data references legitimately stay
# absolute (single uniform RED data world - audited: no rd %pc in the
# image), but control flow must stay PC-relative inside the copy.
# if-conversion cascades are longer but correct everywhere.

"$AS" -Av9b -o "$WORK/fw_boot.o" "$D/fw_boot.s"
python3 "$D/fw_platgen.py" "$WORK/fw_mdesc_blob.c" >/dev/null
for f in fw_main fw_of fw_util fw_hv; do
  "$CC" $CFLAGS $EXTRAFLAGS -c "$D/$f.c" -o "$WORK/$f.o"
done
# mdesc blob is generated into the workdir, not a source file
"$CC" $CFLAGS -c "$WORK/fw_mdesc_blob.c" -o "$WORK/fw_mdesc_blob.o"
"$LD" -T "$D/fw.ld" -o "$WORK/fw.elf" \
  "$WORK/fw_boot.o" "$WORK/fw_main.o" "$WORK/fw_of.o" "$WORK/fw_util.o" \
  "$WORK/fw_hv.o" "$WORK/fw_mdesc_blob.o"
python3 "$D/../../scripts/elf2hex.py" "$WORK/fw.elf" -o "$OUT" --va-pa-offset 0xff0000000000
echo "fw_build: $OUT ready ($(grep -c '^[0-9a-f]' "$OUT" 2>/dev/null || echo '?') words)"
