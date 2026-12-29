#!/usr/bin/env python3
"""Build the round-39 firmware boot-handoff payload preload image.

Assembles port/tb/soc_fw_payload.s, links it at PA 0xf0000400, and writes
an axi_sram_model preload file (`<pa-hex> <word64-hex>` per line) that
tb_soc_fw loads before reset.  The firmware itself writes/validates the
boot descriptor at PA 0xf0000000.
"""
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
AS = "sparc64-linux-gnu-as"
LD = "sparc64-linux-gnu-ld"
READELF = "sparc64-linux-gnu-readelf"


def read_sections(elf):
    out = subprocess.run([READELF, "-SW", elf], check=True,
                         capture_output=True, text=True).stdout
    secs = {}
    for m in re.finditer(
            r"^\s*\[\s*\d+\]\s+(\S+)\s+(\S+)\s+([0-9a-f]{8,16})\s+"
            r"([0-9a-f]+)\s+([0-9a-f]+)\s+(\S+)", out, re.M):
        name, _typ, addr, off, size, _fl = m.groups()
        secs[name] = (int(addr, 16), int(off, 16), int(size, 16))
    return secs


def main():
    if len(sys.argv) != 3:
        sys.stderr.write(__doc__)
        return 2
    src = sys.argv[1]
    if not os.path.exists(src):
        alt = os.path.join(ROOT, src)
        if os.path.exists(alt):
            src = alt
        else:
            raise SystemExit("payload not found: %s" % src)
    outdir = os.path.abspath(sys.argv[2])
    os.makedirs(outdir, exist_ok=True)
    obj = os.path.join(outdir, "payload.o")
    elf = os.path.join(outdir, "payload.elf")
    subprocess.run([AS, "-Av9b", "-o", obj, src], check=True)
    subprocess.run([LD, "-T", os.path.join(HERE, "soc_fw_payload.ld"),
                    "-o", elf, obj], check=True)
    secs = read_sections(elf)
    if ".text" not in secs:
        raise SystemExit("payload has no .text section")
    addr, off, size = secs[".text"]
    data = open(elf, "rb").read()[off:off + size]
    if len(data) < size:
        data += b"\0" * (size - len(data))
    preload = os.path.join(outdir, "preload.txt")
    with open(preload, "w") as f:
        for i in range(0, size, 8):
            word = data[i:i + 8].ljust(8, b"\0")
            f.write("%010x %s\n" % ((addr & ((1 << 40) - 1)) + i,
                                    word.hex()))
    print("soc_fw_build: %s -> %s (PA 0x%x, %d bytes, %d words)" %
          (src, preload, addr, size, (size + 7) // 8))
    return 0


if __name__ == "__main__":
    sys.exit(main())
