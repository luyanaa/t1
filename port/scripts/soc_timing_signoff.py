#!/usr/bin/env python3
"""Check placed-routed Gowin Fmax timing against the SDC constraints.

`make soc-pnr` is an artifact/file-generation check: nextpnr runs with
`--timing-allow-fail`, so a placed-routed JSON/bitstream can be produced even
when a clock fails timing.  This script is the separate timing-signoff gate:
it reads nextpnr's `soc_fpga.report.json` and exits nonzero if any clock's
achieved frequency is below its constraint.

For each clock it also reports the critical path split into logic, routing,
clock-to-Q and setup delay so placement/routing regressions are attributable.

Usage:
  soc_timing_signoff.py [--json-out PATH] <soc_fpga.report.json>
"""
import argparse
import json
import sys


def path_clock(endpoint):
    """Extract the clock name from nextpnr's 'posedge/negedge <clk>' string."""
    parts = str(endpoint).split()
    return parts[-1] if parts else str(endpoint)


def summarize_path(path):
    by_type = {}
    total = 0.0
    for item in path:
        delay = float(item.get("delay", 0.0))
        total += delay
        kind = item.get("type", "other")
        by_type[kind] = by_type.get(kind, 0.0) + delay
    return total, by_type


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("report")
    ap.add_argument("--json-out", help="write machine-readable summary JSON")
    ap.add_argument("--label", help="label for this run in output/summary")
    args = ap.parse_args()

    try:
        with open(args.report) as f:
            report = json.load(f)
    except (OSError, ValueError) as exc:
        sys.stderr.write("SOC TIMING SIGNOFF FAIL: cannot read %s: %s\n" %
                         (args.report, exc))
        return 2

    fmax = report.get("fmax")
    if not isinstance(fmax, dict) or not fmax:
        sys.stderr.write(
            "SOC TIMING SIGNOFF FAIL: %s has no fmax section\n" % args.report)
        return 2

    critical = report.get("critical_paths", [])
    paths_by_clock = {}
    for cp in critical:
        clk = path_clock(cp.get("from", ""))
        # If several paths are reported for one clock, keep the longest.
        total, by_type = summarize_path(cp.get("path", []))
        prev = paths_by_clock.get(clk)
        if prev is None or total > prev["total_ns"]:
            p = cp.get("path", [])
            paths_by_clock[clk] = {
                "total_ns": total,
                "by_type_ns": by_type,
                "from": cp.get("from", ""),
                "to": cp.get("to", ""),
                "start_cell": p[0].get("from", {}).get("cell", "") if p else "",
                "end_cell": p[-1].get("to", {}).get("cell", "") if p else "",
                "hops": len(p),
            }

    label = (args.label + " ") if args.label else ""
    print("SOC TIMING SIGNOFF %sreport=%s" % (label, args.report))
    print("%-20s %14s %14s %12s  %s" %
          ("clock", "constraint_MHz", "achieved_MHz", "margin_MHz", "status"))
    failed = []
    clocks = {}
    for clk in sorted(fmax):
        info = fmax[clk]
        constraint = float(info.get("constraint", 0.0))
        achieved = float(info.get("achieved", 0.0))
        margin = achieved - constraint
        ok = constraint > 0.0 and achieved >= constraint - 1e-6
        if not ok:
            failed.append(clk)
        print("%-20s %14.3f %14.3f %12.3f  %s" %
              (clk, constraint, achieved, margin, "PASS" if ok else "FAIL"))
        cp = paths_by_clock.get(clk)
        clocks[clk] = {
            "constraint_mhz": constraint,
            "achieved_mhz": achieved,
            "margin_mhz": margin,
            "pass": ok,
            "critical_path": cp,
        }
        if cp:
            by = cp["by_type_ns"]
            print("  critical path: %s -> %s (%d hops)" %
                  (cp["from"], cp["to"], cp["hops"]))
            print("  total=%.3f ns  logic=%.3f ns  routing=%.3f ns  "
                  "clk-to-q=%.3f ns  setup=%.3f ns" %
                  (cp["total_ns"], by.get("logic", 0.0),
                   by.get("routing", 0.0), by.get("clk-to-q", 0.0),
                   by.get("setup", 0.0)))
            print("  start=%s" % cp["start_cell"])
            print("  end=%s" % cp["end_cell"])

    if args.json_out:
        summary = {
            "report": args.report,
            "label": args.label,
            "pass": not failed,
            "failed_clocks": failed,
            "clocks": clocks,
        }
        with open(args.json_out, "w") as f:
            json.dump(summary, f, indent=2, sort_keys=True)
            f.write("\n")

    if failed:
        print("SOC TIMING SIGNOFF FAIL: %s" %
              ", ".join("%s %.3f < %.3f MHz" %
                        (c, float(fmax[c].get("achieved", 0.0)),
                         float(fmax[c].get("constraint", 0.0)))
                        for c in failed))
        return 1
    print("SOC TIMING SIGNOFF PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
