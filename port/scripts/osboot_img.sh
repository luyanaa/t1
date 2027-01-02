#!/bin/bash
# osboot_img.sh - build the merged firmware+kernel boot image (round 63 F4).
# Output: single .mem preloadable by +boot_mem= containing
#   - firmware in the RED window (PA 0xfffff0000000+)
#   - vmlinux at PA 0x400000 (VA==PA, no offset)
set -e
D=$(dirname "$0")
VMLINUX=${1:-/tmp/opencode/osplat/kbuild/vmlinux}
OUT=${2:-/tmp/opencode/osboot.mem}
FWSELFTEST=${FW_SELFTEST:-0}

bash "$D/../os/fw/fw_build.sh" /tmp/opencode/fw.mem >/dev/null
python3 "$D/elf2hex.py" "$VMLINUX" -o /tmp/opencode/vmlinux.mem
# firmware words occupy high RED indices, kernel words low DRAM indices;
# concatenation order is irrelevant because the bench loader keys on
# the @word-index lines.  Duplicate-index collision is impossible by
# construction (disjoint PA ranges) and checked by elf2hex's report.
cat /tmp/opencode/fw.mem /tmp/opencode/vmlinux.mem > "$OUT"
echo "osboot_img: $OUT ready ($(wc -l < "$OUT") lines)"
