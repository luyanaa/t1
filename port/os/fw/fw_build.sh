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
CFLAGS="-ffreestanding -fno-builtin -nostdlib -nostdinc -fno-pic -fno-pie \
        -m64 -mcpu=niagara -mcmodel=medany -O2 -Wall"

"$AS" -Av9b -o "$WORK/fw_boot.o" "$D/fw_boot.s"
for f in fw_main fw_of fw_util; do
  "$CC" $CFLAGS -c "$D/$f.c" -o "$WORK/$f.o"
done
"$LD" -T "$D/fw.ld" -o "$WORK/fw.elf" \
  "$WORK/fw_boot.o" "$WORK/fw_main.o" "$WORK/fw_of.o" "$WORK/fw_util.o"
python3 "$D/../../scripts/elf2hex.py" "$WORK/fw.elf" -o "$OUT" --va-pa-offset 0xff0000000000
echo "fw_build: $OUT ready ($(grep -c '^[0-9a-f]' "$OUT" 2>/dev/null || echo '?') words)"
