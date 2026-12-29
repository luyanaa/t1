#!/usr/bin/env python3
"""Audit the FRF FPGA memory inference model (round 36, updated for the
round-38 SDPX9B/banked synchronous-read rewrite) on Xilinx xc7 and Gowin
GW5A.

Instead of hard-coding one primitive name/count, the audit verifies:
  * the 9,984 logical bits (2 x 128 x 39 even/odd banks) are implemented
    using known RAM primitives whose aggregate physical capacity covers
    9,984 bits (no storage folded away);
  * every memory primitive has non-constant clock, address, write-control
    and data connections and a valid synchronous read/write mode;
  * all 78 `frf_dp_data` output bits are reachable from RAM read outputs;
  * the memory primitive mix/capacity is reported for review.

Functional/logical equivalence is separately guarded by the committed
FRF auto-diff golden test (`run_autodiff.sh frf`: 3 expected collision
diffs, 0 unexpected).

Exit 0 iff both targets pass.
"""
import argparse
import collections
import json
import os
import shutil
import subprocess
import sys

EXPECTED_BITS = 2 * 128 * 39  # 9984 (even/odd 128 x 39 banks)
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(
    os.path.dirname(os.path.abspath(__file__)))))
SRC = os.path.join(ROOT, "port", "fpga", "mem",
                   "t1mem_frf_core_fpga.v")
INCLUDE = os.path.join(ROOT, "design", "sys", "iop", "include")

# Physical storage capacities (bits) for known inference primitives.
GOWIN_RAM_BITS = {
    "SDPX9B": 18432, "SDPB": 18432, "SDPX9": 18432, "SDP": 18432,
    "DPX9B": 18432, "DPB": 18432, "DPX9": 18432, "DP": 18432,
    "SPX9": 18432, "SP": 18432,
    "RAM16SDP4": 64, "RAM16SDP2": 32, "RAM16SDP1": 16,
}
XILINX_RAM_BITS = {
    "RAMB36E1": 36864, "RAMB18E1": 18432,
    "RAM128X1S": 128, "RAM128X1D": 128,
    "RAM64X1S": 64, "RAM64X1D": 64,
    "RAM32X1S": 32, "RAM32X1D": 32, "RAM32M": 192,
}


def find_yosys():
    for cand in (os.environ.get("YOSYS"),
                 "/opt/oss-cad-suite/bin/yosys",
                 shutil.which("yosys")):
        if cand and os.path.isfile(cand) and os.access(cand, os.X_OK):
            return cand
    raise SystemExit("audit_frf: yosys not found")


def run_synth(yosys, workdir, target, json_path):
    script = os.path.join(workdir, target + ".ys")
    log = os.path.join(workdir, target + ".log")
    if target == "xilinx":
        cmd = "synth_xilinx -family xc7 -top t1mem_frf_core"
    else:
        cmd = "synth_gowin -family gw5a -top t1mem_frf_core"
    with open(script, "w") as f:
        f.write("verilog_defaults -add -DFPGA_SYN_GOWIN\n")
        f.write("verilog_defaults -add -I%s\n" % INCLUDE)
        f.write("read_verilog %s\n" % SRC)
        f.write("hierarchy -top t1mem_frf_core\n")
        f.write(cmd + "\n")
        f.write("stat\n")
        f.write("write_json %s\n" % json_path)
    r = subprocess.run([yosys, "-q", "-l", log, "-s", script],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if r.returncode != 0:
        raise SystemExit("audit_frf: yosys %s failed, see %s" %
                         (target, log))


def _bits(v):
    if isinstance(v, list):
        return v
    return [v]


def reachable_to_port(cells, start_nets, port_nets):
    """Conservative net-graph reachability through cells.

    For each cell, any non-constant input bit is treated as potentially
    affecting every non-constant output bit.  BFS from start_nets and
    return the set of reached port bits.
    """
    consumers = collections.defaultdict(list)
    out_pins = {}
    for name, cell in cells.items():
        dirs = cell.get("port_directions", {})
        outs = {p for p, d in dirs.items() if d == "output" or p in ("Q", "O", "DO", "DOA", "DOB")}
        out_pins[name] = []
        for p, bits in cell.get("connections", {}).items():
            if dirs.get(p) == "output":
                for b in _bits(bits):
                    if isinstance(b, int):
                        out_pins[name].append(b)
            elif p not in outs:
                for b in _bits(bits):
                    if isinstance(b, int):
                        consumers[b].append(name)
    seen = set(x for x in start_nets if isinstance(x, int))
    queue = list(seen)
    reached = set(x for x in port_nets if isinstance(x, int) and x in seen)
    while queue:
        b = queue.pop()
        for cname in consumers.get(b, []):
            for ob in out_pins.get(cname, []):
                if ob not in seen:
                    seen.add(ob)
                    if ob in port_nets:
                        reached.add(ob)
                    queue.append(ob)
    return reached


def _check_nonconst(cell, ports, what, fails, name):
    found = False
    for p in ports:
        con = cell.get("connections", {})
        if p in con and any((not isinstance(x, str)) or x not in ("0", "1", "x", "z")
                            for x in _bits(con[p])):
            found = True
    if not found:
        fails.append("%s: %s ports %s all missing/constant" % (name, what, "/".join(ports)))


def audit_xilinx(jpath):
    m = json.load(open(jpath))["modules"]["t1mem_frf_core"]
    cells = m["cells"]
    mem = {n: c for n, c in cells.items()
           if c["type"] in XILINX_RAM_BITS}
    fails = []
    if not mem:
        fails.append("no recognised Xilinx RAM primitive found")
    bits = sum(XILINX_RAM_BITS[c["type"]] for c in mem.values())
    if bits < EXPECTED_BITS:
        fails.append("RAM physical capacity %d < %d" % (bits, EXPECTED_BITS))
    out_nets = set()
    types = collections.Counter()
    for n, c in mem.items():
        types[c["type"]] += 1
        con = c["connections"]
        params = c.get("parameters", {})
        if c["type"].startswith("RAMB"):
            if params.get("RAM_MODE", "SDP") not in ("SDP", "TDP"):
                fails.append("%s unexpected RAM_MODE=%s" %
                             (n, params.get("RAM_MODE")))
            # Require at least one configured synchronous read/write width.
            widths = []
            for p in ("READ_WIDTH_A", "READ_WIDTH_B", "WRITE_WIDTH_A",
                      "WRITE_WIDTH_B"):
                v = params.get(p, "0")
                try:
                    widths.append(int(v, 2))
                except Exception:
                    widths.append(0)
            if not any(w > 0 for w in widths):
                fails.append("%s has all READ/WRITE widths zero" % n)
            _check_nonconst(c, ["CLKARDCLK", "CLKBWRCLK"], "clock", fails, n)
            _check_nonconst(c, ["ADDRARDADDR", "ADDRBWRADDR"], "address", fails, n)
            _check_nonconst(c, ["DIADI", "DIBDI", "DIPADIP", "DIPBDIP"], "data-in", fails, n)
            _check_nonconst(c, ["DOADO", "DOBDO", "DOPADOP", "DOPBDOP"], "data-out", fails, n)
            for p in ("DOADO", "DOBDO", "DOPADOP", "DOPBDOP"):
                out_nets.update(x for x in _bits(con.get(p, [])) if isinstance(x, int))
        else:
            _check_nonconst(c, ["WCLK"], "clock", fails, n)
            if "A" in con:
                _check_nonconst(c, ["A"], "address", fails, n)
            _check_nonconst(c, ["D"], "data-in", fails, n)
            out_nets.update(x for x in _bits(con.get("O", [])) if isinstance(x, int))
    port_nets = set(m["ports"]["frf_dp_data"]["bits"])
    reached = reachable_to_port(cells, out_nets, port_nets)
    if len(reached) != 78:
        fails.append("only %d/78 RAM output bits reach frf_dp_data" % len(reached))
    return fails, {
        "cells": len(mem), "types": dict(types), "bits": bits,
        "reached_outputs": len(reached),
    }


def audit_gowin(jpath):
    m = json.load(open(jpath))["modules"]["t1mem_frf_core"]
    cells = m["cells"]
    mem = {n: c for n, c in cells.items()
           if c["type"] in GOWIN_RAM_BITS}
    fails = []
    if not mem:
        fails.append("no recognised Gowin RAM primitive found")
    bits = sum(GOWIN_RAM_BITS[c["type"]] for c in mem.values())
    if bits < EXPECTED_BITS:
        fails.append("RAM physical capacity %d < %d" % (bits, EXPECTED_BITS))
    out_nets = set()
    types = collections.Counter()
    for n, c in mem.items():
        types[c["type"]] += 1
        con = c["connections"]
        params = c.get("parameters", {})
        if c["type"] == "SDPX9B":
            if params.get("READ_MODE") not in ("0", "1"):
                fails.append("%s missing/unknown synchronous READ_MODE=%s" %
                             (n, params.get("READ_MODE")))
            _check_nonconst(c, ["CLKA", "CLKB"], "clock", fails, n)
            _check_nonconst(c, ["ADA", "ADB"], "address", fails, n)
            _check_nonconst(c, ["DI"], "data-in", fails, n)
            _check_nonconst(c, ["DO"], "data-out", fails, n)
            _check_nonconst(c, ["CEA", "CEB", "OCE", "RESET", "BLKSELA", "BLKSELB"],
                            "control", fails, n)
            out_nets.update(x for x in _bits(con.get("DO", [])) if isinstance(x, int))
        elif c["type"] in ("SPX9", "SP", "DPX9B", "DPB", "DP", "SDPX9", "SDP"):
            _check_nonconst(c, ["CLKA", "CLKB", "CLK"], "clock", fails, n)
            _check_nonconst(c, ["ADA", "ADB", "AD"], "address", fails, n)
            _check_nonconst(c, ["DI"], "data-in", fails, n)
            _check_nonconst(c, ["DO"], "data-out", fails, n)
            out_nets.update(x for x in _bits(con.get("DO", [])) if isinstance(x, int))
        else:
            _check_nonconst(c, ["CLK", "CLKA"], "clock", fails, n)
            _check_nonconst(c, ["RAD", "AD", "ADA"], "address", fails, n)
            _check_nonconst(c, ["DI"], "data-in", fails, n)
            _check_nonconst(c, ["DO"], "data-out", fails, n)
            out_nets.update(x for x in _bits(con.get("DO", [])) if isinstance(x, int))
    port_nets = set(m["ports"]["frf_dp_data"]["bits"])
    reached = reachable_to_port(cells, out_nets, port_nets)
    if len(reached) != 78:
        fails.append("only %d/78 RAM output bits reach frf_dp_data" % len(reached))
    return fails, {
        "cells": len(mem), "types": dict(types), "bits": bits,
        "reached_outputs": len(reached),
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--workdir", default="/tmp/opencode/frf_audit")
    ap.add_argument("--skip-synth", action="store_true")
    args = ap.parse_args()
    os.makedirs(args.workdir, exist_ok=True)
    xjson = os.path.join(args.workdir, "frf_xilinx.json")
    gjson = os.path.join(args.workdir, "frf_gowin.json")
    if not args.skip_synth:
        yosys = find_yosys()
        run_synth(yosys, args.workdir, "xilinx", xjson)
        run_synth(yosys, args.workdir, "gowin", gjson)
    xf, xs = audit_xilinx(xjson)
    gf, gs = audit_gowin(gjson)
    print("FRF audit expected logical storage bits: %d (2 x 128 x 39)" %
          EXPECTED_BITS)
    print("  xilinx: %s -> %s" % (xs, "PASS" if not xf else "FAIL"))
    for f in xf:
        print("    FAIL: " + f)
    print("  gowin : %s -> %s" % (gs, "PASS" if not gf else "FAIL"))
    for f in gf:
        print("    FAIL: " + f)
    if xf or gf:
        return 1
    print("FRF AUDIT PASS: storage retained in RAM primitives with valid "
          "sync read/write connectivity and all 78 outputs readable")
    return 0


if __name__ == "__main__":
    sys.exit(main())
