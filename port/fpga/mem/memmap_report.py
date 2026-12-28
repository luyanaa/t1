#!/usr/bin/env python3
"""Round 29: aggregate yosys stat logs into the FPGA memory resource report.

Reads /tmp/opencode/t1mem_synth/<target>/<type>.<variant>.log files written
by synth_mem.sh and emits a markdown table:

  per type x variant x target:
    - memory-primitive cells (BRAM/LUTRAM/DistributedRAM per vendor)
    - total primitive-memory bits those primitives represent (approx)
    - LUT count (sum LUT1..LUT6 / vendor equivalent)
    - FF count (FDRE/DFFRE/etc)
    - latch count (LDCE etc - the "unmappable as-is" smoking gun)

Then applies instance_counts.py to produce CORE1 / CHIP_C2 totals for the
FPGA-model column.

Usage: python3 memmap_report.py [--synth-dir /tmp/opencode/t1mem_synth]
"""
import argparse
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import instance_counts as ic

# cell-name -> (class, bits-per-cell or None)
# class in {BRAM, LUTRAM, LUT, FF, LATCH, IO, OTHER}
XILINX = {
    "RAMB36E1": ("BRAM", 36864), "RAMB18E1": ("BRAM", 18432),
    "RAM32M": ("LUTRAM", None), "RAM32M16": ("LUTRAM", None),
    "RAM64M": ("LUTRAM", None),
    "RAM16X1S": ("LUTRAM", 16), "RAM16X1S_1": ("LUTRAM", 16),
    "RAM32X1S": ("LUTRAM", 32), "RAM32X1S_1": ("LUTRAM", 32),
    "RAM64X1S": ("LUTRAM", 64), "RAM64X1S_1": ("LUTRAM", 64),
    "RAM128X1S": ("LUTRAM", 128), "RAM128X1S_1": ("LUTRAM", 128),
    "RAM256X1S": ("LUTRAM", 256), "RAM512X1S": ("LUTRAM", 512),
    "RAM16X1D": ("LUTRAM", 16), "RAM32X1D": ("LUTRAM", 32),
    "RAM64X1D": ("LUTRAM", 64), "RAM128X1D": ("LUTRAM", 128),
    "FDRE": ("FF", None), "FDRE_1": ("FF", None),
    "FDSE": ("FF", None), "FDSE_1": ("FF", None),
    "FDCE": ("FF", None), "FDPE": ("FF", None),
    "LDCE": ("LATCH", None),
    "IBUF": ("IO", None), "OBUF": ("IO", None), "BUFG": ("OTHER", None),
}
GOWIN = {
    "DPX9B": ("BRAM", 18432), "SPX9": ("BRAM", 18432),
    "SDPX9B": ("BRAM", 18432), "RAM16SDP4": ("LUTRAM", None),
    "RAM16SDP2": ("LUTRAM", None), "RAM16SDP1": ("LUTRAM", None),
    "RAM16S1": ("LUTRAM", None), "RAM16S2": ("LUTRAM", None),
    "RAM16S4": ("LUTRAM", None), "ROM16": ("LUTRAM", None),
    "DFFRE": ("FF", None), "DFFSE": ("FF", None), "DFFCE": ("FF", None),
    "DFFPE": ("FF", None), "DFFR": ("FF", None), "DFFS": ("FF", None),
    "DFF": ("FF", None), "DLN": ("LATCH", None), "DLP": ("LATCH", None),
    "IBUF": ("IO", None), "OBUF": ("IO", None),
}
ECP5 = {
    "DP16KD": ("BRAM", 18432), "PDP16KD": ("BRAM", 18432),
    "DPR16X4C": ("LUTRAM", None), "SPR16X4C": ("LUTRAM", None),
    "TRELLIS_FF": ("FF", None), "TRELLIS_DPR16X4": ("LUTRAM", None),
    "FD1S3AX": ("FF", None), "FD1S3BX": ("FF", None),
    "FD1S3DX": ("FF", None), "FD1S3IX": ("FF", None),
    "FD1S3JX": ("FF", None), "IB": ("IO", None), "OB": ("IO", None),
}
LUT_RE = re.compile(r"^(LUT\d|MUX2_LUT\d|LUT[1-6]_2?)$")
ECP5_LUT_RE = re.compile(r"^(LUT4|CCU2C?)$")


def classify(cell, target):
    table = {"xilinx": XILINX, "gowin": GOWIN, "ecp5": ECP5}[target]
    if cell in table:
        return table[cell][0]
    if LUT_RE.match(cell):
        return "LUT"
    if target == "ecp5" and ECP5_LUT_RE.match(cell):
        return "LUT"
    if cell.startswith("$"):
        return "SYNTH-INTERNAL"
    return "OTHER"


def parse_stat(log):
    """extract cell counts from the LAST stat section of a yosys log"""
    cells = {}
    in_stat = False
    for line in open(log):
        if "Printing statistics" in line:
            in_stat = False
        if re.match(r"^=== ", line):
            in_stat = True
            cells = {}
            continue
        m = re.match(r"\s+(\d+)\s+([A-Za-z0-9_$]+)\s*$", line)
        if in_stat and m:
            cells[m.group(2)] = cells.get(m.group(2), 0) + int(m.group(1))
    return cells


def summarize(cells, target):
    agg = {"BRAM": 0, "LUTRAM": 0, "LUT": 0, "FF": 0, "LATCH": 0,
           "IO": 0, "OTHER": 0, "BRAM_bits": 0, "LUTRAM_bits": 0}
    table = {"xilinx": XILINX, "gowin": GOWIN, "ecp5": ECP5}[target]
    for cell, n in cells.items():
        cls = classify(cell, target)
        if cls in agg:
            agg[cls] += n
        bits = table.get(cell, (None, None))[1]
        if bits:
            if cls == "BRAM":
                agg["BRAM_bits"] += bits * n
            elif cls == "LUTRAM":
                agg["LUTRAM_bits"] += bits * n
    return agg


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--synth-dir", default="/tmp/opencode/t1mem_synth")
    ap.add_argument("--targets", default="xilinx,gowin")
    args = ap.parse_args()

    rows = {}  # (type, variant, target) -> summary
    types = set()
    for target in args.targets.split(","):
        tdir = os.path.join(args.synth_dir, target)
        if not os.path.isdir(tdir):
            continue
        for fn in sorted(os.listdir(tdir)):
            m = re.match(r"(.+)\.(ref|fpga)\.log$", fn)
            if not m:
                continue
            t, v = m.group(1), m.group(2)
            cells = parse_stat(os.path.join(tdir, fn))
            if not cells:
                continue
            rows[(t, v, target)] = summarize(cells, target)
            types.add(t)

    types = sorted(types)
    for target in args.targets.split(","):
        print(f"\n## target: {target}\n")
        print("| type | variant | BRAM | BRAM bits | LUTRAM | LUTRAM bits | LUT | FF | LATCH |")
        print("|---|---|---|---|---|---|---|---|---|")
        for t in types:
            for v in ("ref", "fpga"):
                s = rows.get((t, v, target))
                if not s:
                    continue
                print(f"| {t} | {v} | {s['BRAM']} | {s['BRAM_bits']} | "
                      f"{s['LUTRAM']} | {s['LUTRAM_bits']} | {s['LUT']} | "
                      f"{s['FF']} | {s['LATCH']} |")

    # config totals for the fpga variant (xilinx target is canonical)
    print("\n## config totals (fpga variant, xilinx target)\n")
    print("| type | inst CORE1 | inst CHIP_C2 | array bits/inst | LUT/inst | FF/inst | LUTRAM/inst | BRAM/inst |")
    print("|---|---|---|---|---|---|---|---|")
    tot = {"CORE1": {"LUT": 0, "FF": 0}, "CHIP_C2": {"LUT": 0, "FF": 0}}
    for t in types:
        s = rows.get((t, "fpga", "xilinx"))
        if not s:
            continue
        c1 = ic.count(t, "CORE1")
        c2 = ic.count(t, "CHIP_C2")
        bits = ic.BITS_PER_INSTANCE[t]
        print(f"| {t} | {c1} | {c2} | {bits} | {s['LUT']} | {s['FF']} | "
              f"{s['LUTRAM']} | {s['BRAM']} |")
        for cfg, n in (("CORE1", c1), ("CHIP_C2", c2)):
            tot[cfg]["LUT"] += s["LUT"] * n
            tot[cfg]["FF"] += s["FF"] * n
    print(f"\nmemory-macro LUT totals (fpga variant): "
          f"CORE1={tot['CORE1']['LUT']} LUT, CHIP_C2={tot['CHIP_C2']['LUT']} LUT")


if __name__ == "__main__":
    main()
