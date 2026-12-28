#!/usr/bin/env python3
"""Re-audit the round-29 FRF synthesis report (round 36 PPA item).

The round-29 resource report counted FRF as "3 LUT / 167 FF / 0 RAM"
because the Xilinx aggregate classifier did not recognise the
RAM128X1S distributed-RAM primitive.  This script synthesizes the FRF
FPGA model for Xilinx xc7 and Gowin gw5a, parses the synthesized
netlists, and checks that:

  * the 9,984 bits of register-file storage (256 x 39b) are actually
    retained as memory primitives (not folded away);
  * Xilinx maps them to 78 RAM128X1S = 78 x 128 bits = 9,984 bits,
    with independent D/O data nets, address/clock/write-enable
    connected, and every RAM read output reaching frf_dp_data;
  * Gowin maps them to 3 SPX9 BSRAM blocks (36-bit PORT width each)
    with write/read control and data connected and outputs reaching
    frf_dp_data.

Exit 0 iff both targets pass.
"""
import argparse
import collections
import json
import os
import shutil
import subprocess
import sys

EXPECTED_BITS = 256 * 39  # 9984
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(
    os.path.dirname(os.path.abspath(__file__)))))
SRC = os.path.join(ROOT, "port", "fpga", "mem",
                   "t1mem_frf_core_fpga.v")
INCLUDE = os.path.join(ROOT, "design", "sys", "iop", "include")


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


def reachable_to_port(cells, start_nets, port_nets):
    """Net-graph reachability from start_nets to any port net."""
    consumers = collections.defaultdict(list)
    for name, cell in cells.items():
        dirs = cell.get("port_directions", {})
        for pname, bits in cell["connections"].items():
            if not isinstance(bits, list):
                continue
            if pname in ("Q", "O", "DO") or dirs.get(pname) == "output":
                out_pins = [pname]
            else:
                out_pins = None
            # Record cell consumer for all non-output input bits.
            if out_pins is None:
                for b in bits:
                    consumers[b].append((name, pname))
            else:
                # Cells with explicit output pin names still consume
                # their other input pins (D, DI, AD, A0...).
                for p in dirs:
                    if p in out_pins:
                        continue
                    pb = cell["connections"].get(p, [])
                    if isinstance(pb, list):
                        for b in pb:
                            consumers[b].append((name, p))
    reached = set()
    frontier = set(start_nets)
    seen = set(start_nets)
    reached |= frontier & port_nets
    while frontier:
        nxt = set()
        for b in frontier:
            for cname, pin in consumers[b]:
                cell = cells[cname]
                dirs = cell.get("port_directions", {})
                for p, bits in cell["connections"].items():
                    if p == pin or not isinstance(bits, list):
                        continue
                    if p in ("Q", "O", "DO") or dirs.get(p) == "output":
                        for ob in bits:
                            if ob not in seen:
                                seen.add(ob)
                                if ob in port_nets:
                                    reached.add(ob)
                                nxt.add(ob)
        frontier = nxt
    return reached


def audit_xilinx(jpath):
    m = json.load(open(jpath))["modules"]["t1mem_frf_core"]
    cells = m["cells"]
    mem = {n: c for n, c in cells.items() if c["type"] == "RAM128X1S"}
    fails = []
    if len(mem) != 78:
        fails.append("expected 78 RAM128X1S, got %d" % len(mem))
    bits = len(mem) * 128
    if bits != EXPECTED_BITS:
        fails.append("RAM128X1S bits %d != %d" % (bits, EXPECTED_BITS))
    dnets, onets, we_nets, wclk_nets = set(), set(), set(), set()
    addr_tuples = set()
    for n, c in mem.items():
        con = c["connections"]
        for p in ("A0", "A1", "A2", "A3", "A4", "A5", "A6",
                  "D", "O", "WCLK", "WE"):
            if p not in con or con[p][0] in ("0", "1", "x", "z"):
                fails.append("%s port %s unconnected/constant" % (n, p))
        dnets.add(con["D"][0])
        onets.add(con["O"][0])
        we_nets.add(con["WE"][0])
        wclk_nets.add(con["WCLK"][0])
        addr_tuples.add(tuple(con["A%d" % i][0] for i in range(7)))
    if len(dnets) != 78:
        fails.append("expected 78 distinct write-data nets, got %d" %
                     len(dnets))
    if len(onets) != 78:
        fails.append("expected 78 distinct read-data nets, got %d" %
                     len(onets))
    if len(addr_tuples) != 1:
        fails.append("expected one shared read address bus, got %d" %
                     len(addr_tuples))
    if len(wclk_nets) != 1:
        fails.append("expected one write clock, got %d" % len(wclk_nets))
    port_nets = set(m["ports"]["frf_dp_data"]["bits"])
    reached = reachable_to_port(cells, onets, port_nets)
    if len(reached) != 78:
        fails.append("only %d/78 RAM read outputs reach frf_dp_data" %
                     len(reached))
    return fails, {
        "cells": len(mem), "bits": bits, "unique_d": len(dnets),
        "unique_o": len(onets), "unique_addr": len(addr_tuples),
        "we_nets": len(we_nets), "reached_outputs": len(reached),
    }


def audit_gowin(jpath):
    m = json.load(open(jpath))["modules"]["t1mem_frf_core"]
    cells = m["cells"]
    mem = {n: c for n, c in cells.items() if c["type"] == "SPX9"}
    fails = []
    if len(mem) != 3:
        fails.append("expected 3 SPX9, got %d" % len(mem))
    donets, dinets = set(), set()
    widths = set()
    for n, c in mem.items():
        con = c["connections"]
        widths.add(len(con["DO"]))
        for p in ("CLK", "CE", "WRE", "RESET", "AD", "DI", "DO"):
            if p not in con:
                fails.append("%s missing port %s" % (n, p))
        if all(x in ("0", "1", "x", "z") for x in con["AD"]):
            fails.append("%s address bus constant" % n)
        if all(x in ("0", "1", "x", "z") for x in con["DI"]):
            fails.append("%s data input bus constant" % n)
        if con.get("WRE", ["x"])[0] in ("0", "1", "x", "z"):
            fails.append("%s WRE constant" % n)
        donets.update(con["DO"])
        dinets.update(con["DI"])
    if widths != {36}:
        fails.append("expected 36-bit SPX9 PORT width, got %s" % widths)
    port_nets = set(m["ports"]["frf_dp_data"]["bits"])
    reached = reachable_to_port(cells, donets, port_nets)
    if len(reached) != 78:
        fails.append("only %d/78 BSRAM output bits reach frf_dp_data" %
                     len(reached))
    return fails, {
        "cells": len(mem), "do_bits": len(donets),
        "di_bits": len(dinets), "widths": sorted(widths),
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
    print("FRF audit expected storage bits: %d (256 x 39)" % EXPECTED_BITS)
    print("  xilinx: %s -> %s" % (xs, "PASS" if not xf else "FAIL"))
    for f in xf:
        print("    FAIL: " + f)
    print("  gowin : %s -> %s" % (gs, "PASS" if not gf else "FAIL"))
    for f in gf:
        print("    FAIL: " + f)
    if xf or gf:
        return 1
    print("FRF AUDIT PASS: storage retained as RAM128X1S / SPX9, "
          "all outputs readable")
    return 0


if __name__ == "__main__":
    sys.exit(main())
