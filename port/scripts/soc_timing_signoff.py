#!/usr/bin/env python3
"""STA-style timing signoff gate for placed-routed Gowin builds.

`make soc-pnr` is an artifact/file-generation check: nextpnr runs with
`--timing-allow-fail`, so a placed-routed JSON/bitstream can be produced even
when a clock fails timing.  This script is the separate timing-signoff gate:

  * every clock present in nextpnr's `soc_fpga.report.json` must meet its
    constraint (achieved >= constraint);
  * optional required clocks (`--require-clk NAME=MHz`) independently pin the
    expected frequency and must be present in the report;
  * critical paths are selected by SLACK (arrival vs required time), not raw
    delay, so half-cycle (negedge -> posedge) paths are not hidden behind
    longer full-cycle paths;
  * optional hold / min-delay analysis (`--hold-report FILE`) since nextpnr's
    gowin report carries no min-delay data;
  * optional provenance records (SHA-256 + size) for report/netlist/SDC/CST
    and for the build configuration files that produced the netlist
    (--build-config, repeatable: generated yosys script, geometry header,
    ...), so a timing result can be tied to the exact build inputs.

`--strict` turns unconstrained-clock and missing-hold findings into failures.
The legacy P0 lane runs non-strict.

Usage:
  soc_timing_signoff.py [options] <soc_fpga.report.json>
"""
import argparse
import hashlib
import json
import math
import os
import sys

SCRIPT_VERSION = "2.3.0"


def finite_float(value):
    """float() that returns None for non-finite or unparseable values.

    Round-62 review hardening: nextpnr (or a synthetic/corrupt report) can
    emit Infinity/NaN or drop fields entirely.  Every number this gate
    consumes must be finite; anything else is a named failure, never a
    silent pass.
    """
    try:
        v = float(value)
    except (TypeError, ValueError):
        return None
    if not math.isfinite(v):
        return None
    return v


def parse_endpoint(endpoint):
    """Split nextpnr's 'posedge/negedge <clk>' endpoint into (polarity, clock)."""
    parts = str(endpoint).split()
    if len(parts) >= 2 and parts[0] in ("posedge", "negedge"):
        return parts[0], parts[-1]
    return None, (parts[-1] if parts else str(endpoint))


def path_clock(endpoint):
    """Extract the clock name from nextpnr's 'posedge/negedge <clk>' string."""
    return parse_endpoint(endpoint)[1]


def summarize_path(path):
    by_type = {}
    total = 0.0
    nonfinite = False
    for item in path:
        delay = finite_float(item.get("delay", 0.0))
        if delay is None:
            nonfinite = True
            delay = 0.0
        total += delay
        kind = item.get("type", "other")
        by_type[kind] = by_type.get(kind, 0.0) + delay
    return total, by_type, nonfinite


def file_provenance(path):
    """Return (sha256, size_bytes) for a file; raises OSError on failure."""
    h = hashlib.sha256()
    size = 0
    with open(path, "rb") as f:
        while True:
            chunk = f.read(1 << 20)
            if not chunk:
                break
            h.update(chunk)
            size += len(chunk)
    return h.hexdigest(), size


def parse_required(specs):
    """Parse repeatable NAME=MHz arguments into an ordered dict."""
    required = {}
    for spec in specs or []:
        if "=" not in spec:
            raise ValueError("expected NAME=MHz, got %r" % spec)
        name, value = spec.rsplit("=", 1)
        name = name.strip()
        if not name:
            raise ValueError("empty clock name in %r" % spec)
        try:
            mhz = float(value)
        except ValueError:
            raise ValueError("bad frequency %r in %r" % (value, spec))
        if not math.isfinite(mhz):
            raise ValueError("frequency must be finite in %r" % spec)
        if mhz <= 0.0:
            raise ValueError("frequency must be > 0 in %r" % spec)
        required[name] = mhz
    return required


def analyze_path(cp, fmax, launch_clk):
    """Compute arrival, required time, slack and edge relationship for a path."""
    p = cp.get("path", [])
    arrival, by_type, nonfinite = summarize_path(p)
    launch_pol, launch_clk_e = parse_endpoint(cp.get("from", ""))
    capture_pol, capture_clk_e = parse_endpoint(cp.get("to", ""))
    if not launch_clk_e:
        launch_clk_e = launch_clk
    same_clock = launch_clk_e == capture_clk_e
    opposite_edges = (same_clock and launch_pol and capture_pol and
                      launch_pol != capture_pol)
    path_type = "half-cycle" if opposite_edges else "full-cycle"

    def _period_ns(clk):
        info = fmax.get(clk)
        if not isinstance(info, dict):
            return None
        constraint = finite_float(info.get("constraint", 0.0))
        if constraint is None or constraint <= 0.0:
            return None
        return 1000.0 / constraint

    period_ns = _period_ns(launch_clk_e)
    if not same_clock:
        # Cross-clock path: NO slack is computed at all.  nextpnr's gowin
        # report carries no clock-relationship data (synchronous integer-
        # related, generated, or asynchronous domains are indistinguishable),
        # so a numeric slack would be invented evidence in every case:
        #   - async domains: no static check applies, synchronization is a
        #     design property, not a timing number;
        #   - generated/integer-related domains: the true launch/capture
        #     edge alignment needs the waveforms the report does not carry;
        #     min(periods) is NOT a valid substitute (it is neither the
        #     capture window nor a sound bound for non-integer ratios).
        # The caller treats the presence of any cross-clock critical path
        # as un-signable-off evidence (strict: failure; standard: named
        # warning), which is the only honest classification available.
        period_ns = None
        opposite_edges = False
        path_type = "cross-clock"
    required_ns = None
    slack_ns = None
    if period_ns is not None:
        required_ns = period_ns / 2.0 if opposite_edges else period_ns
        slack_ns = required_ns - arrival

    return {
        "total_ns": arrival,
        "arrival_ns": arrival,
        "required_ns": required_ns,
        "slack_ns": slack_ns,
        "nonfinite": nonfinite,
        "path_type": path_type,
        "launch_edge": cp.get("from", ""),
        "capture_edge": cp.get("to", ""),
        "launch_clock": launch_clk_e,
        "capture_clock": capture_clk_e,
        "launch_polarity": launch_pol,
        "capture_polarity": capture_pol,
        "same_clock": same_clock,
        "by_type_ns": by_type,
        "from": cp.get("from", ""),
        "to": cp.get("to", ""),
        "start_cell": p[0].get("from", {}).get("cell", "") if p else "",
        "end_cell": p[-1].get("to", {}).get("cell", "") if p else "",
        "hops": len(p),
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("report")
    ap.add_argument("--json-out", help="write machine-readable summary JSON")
    ap.add_argument("--label", help="label for this run in output/summary")
    ap.add_argument("--require-clk", action="append", default=[],
                    metavar="NAME=MHz",
                    help="required clock and its expected frequency (repeatable)")
    ap.add_argument("--strict", action="store_true",
                    help="fail on unconstrained clocks and missing hold data")
    ap.add_argument("--allow-missing-hold", action="store_true",
                    help="in --strict mode, tolerate absent hold analysis")
    ap.add_argument("--hold-report", metavar="FILE",
                    help='JSON with a "hold" section: '
                         '{clock: {worst_slack_ns|slack_ns}}')
    ap.add_argument("--netlist", metavar="PATH", help="netlist artifact provenance")
    ap.add_argument("--sdc", metavar="PATH", help="SDC constraint provenance")
    ap.add_argument("--cst", metavar="PATH", help="CST pin constraint provenance")
    ap.add_argument("--build-config", action="append", default=[],
                    metavar="PATH",
                    help="build configuration artifact provenance "
                         "(repeatable): generated yosys script, geometry "
                         "header, ...")
    ap.add_argument("--tool", metavar="TEXT", help="tool version string")
    args = ap.parse_args()

    try:
        required = parse_required(args.require_clk)
    except ValueError as exc:
        sys.stderr.write("SOC TIMING SIGNOFF FAIL: bad --require-clk: %s\n" % exc)
        return 2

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

    failures = []
    failed_clocks = set()

    critical = report.get("critical_paths")
    if not isinstance(critical, list) or not critical:
        sys.stderr.write(
            "SOC TIMING SIGNOFF FAIL: %s has no critical_paths evidence - "
            "a timing report without path data cannot be signed off "
            "(missing section is not a clean report)\n" % args.report)
        return 2

    # Round-62 hardening v2: validate EVERY path entry BEFORE any
    # worst-path selection.  A corrupt or partial path that never becomes
    # the slack-selected worst still invalidates the evidence it sits in;
    # selecting first and checking only the winner let non-finite or
    # missing delay fields hide in the tail.
    validation_errors = []
    for idx, cp in enumerate(critical):
        p = cp.get("path")
        if not isinstance(p, list) or not p:
            validation_errors.append(
                "critical_paths[%d] has no path entries" % idx)
            continue
        for hop, item in enumerate(p):
            if "delay" not in item:
                validation_errors.append(
                    "critical_paths[%d] hop %d misses the delay field" %
                    (idx, hop))
            elif finite_float(item.get("delay")) is None:
                validation_errors.append(
                    "critical_paths[%d] hop %d delay is missing/non-finite "
                    "(%r)" % (idx, hop, item.get("delay")))
    if validation_errors:
        sys.stderr.write("SOC TIMING SIGNOFF FAIL: invalid critical-path "
                         "evidence: %s\n" % "; ".join(validation_errors[:6]))
        return 2

    paths_by_clock = {}
    cross_clock_paths = []
    for cp in critical:
        launch_clk = path_clock(cp.get("from", ""))
        cand = analyze_path(cp, fmax, launch_clk)
        if cand["path_type"] == "cross-clock":
            cross_clock_paths.append(cand)
        prev = paths_by_clock.get(launch_clk)
        # Select the path with the SMALLEST slack (not the longest delay).
        if prev is None:
            paths_by_clock[launch_clk] = cand
        elif cand["slack_ns"] is not None and prev["slack_ns"] is not None:
            if cand["slack_ns"] < prev["slack_ns"]:
                paths_by_clock[launch_clk] = cand
        elif cand["slack_ns"] is not None:
            paths_by_clock[launch_clk] = cand
        elif prev["slack_ns"] is None and cand["total_ns"] > prev["total_ns"]:
            paths_by_clock[launch_clk] = cand

    label = (args.label + " ") if args.label else ""
    print("SOC TIMING SIGNOFF %sreport=%s" % (label, args.report))
    if args.strict:
        print("mode: strict (unconstrained clocks and missing hold are failures)")
    else:
        print("mode: standard (legacy P0 lane; warnings do not fail)")

    # Required-clock presence/value checks against the report's own constraints.
    for clk in sorted(required):
        expected = required[clk]
        if clk not in fmax:
            msg = ("required clock %s (expected %.3f MHz) missing from report "
                   "fmax" % (clk, expected))
            failures.append(msg)
            print("REQUIRED CLOCK MISSING: %s expected=%.3f MHz" %
                  (clk, expected))
        else:
            actual = float(fmax[clk].get("constraint", 0.0))
            if abs(actual - expected) > 1e-6:
                msg = ("required clock %s expected %.3f MHz but report "
                       "constraint is %.3f MHz" % (clk, expected, actual))
                failures.append(msg)
                failed_clocks.add(clk)
                print("REQUIRED CLOCK CONSTRAINT MISMATCH: %s expected=%.3f "
                      "report=%.3f MHz" % (clk, expected, actual))

    unconstrained = [c for c in sorted(fmax) if c not in required]
    for clk in unconstrained:
        print("UNCONSTRAINED CLOCK: %s (not covered by --require-clk)" % clk)
        if args.strict:
            failures.append("unconstrained clock %s (not in --require-clk)" % clk)
            failed_clocks.add(clk)

    # Cross-clock critical paths are unsignable evidence regardless of
    # whether they win the per-clock slack selection (the gowin report
    # carries no clock-relationship data: synchronous integer-related,
    # generated and asynchronous domains are indistinguishable, and
    # min(period) is not a valid capture window).
    for cand in cross_clock_paths:
        msg = ("cross-clock critical path %s -> %s (%s -> %s): no clock-"
               "relationship data in the report, no valid static slack "
               "exists - cannot sign off" %
               (cand["launch_edge"], cand["capture_edge"],
                cand["launch_clock"], cand["capture_clock"]))
        if args.strict:
            failures.append(msg)
            failed_clocks.add(cand["launch_clock"])
        else:
            print("CROSS-CLOCK PATH UNSIGNABLE: %s" % msg)

    print("%-20s %14s %14s %12s  %s" %
          ("clock", "constraint_MHz", "achieved_MHz", "margin_MHz", "status"))
    clocks = {}
    for clk in sorted(fmax):
        info = fmax[clk]
        raw_constraint = info.get("constraint") if isinstance(info, dict) else None
        raw_achieved = info.get("achieved") if isinstance(info, dict) else None
        constraint = finite_float(raw_constraint)
        achieved = finite_float(raw_achieved)
        field_bad = False
        if constraint is None:
            failures.append(
                "clock %s constraint missing/non-finite (%r) - cannot sign off" %
                (clk, raw_constraint))
            failed_clocks.add(clk)
            field_bad = True
            constraint = 0.0
        if achieved is None:
            failures.append(
                "clock %s achieved missing/non-finite (%r) - cannot sign off" %
                (clk, raw_achieved))
            failed_clocks.add(clk)
            field_bad = True
            achieved = 0.0
        margin = achieved - constraint
        ok = (not field_bad and constraint > 0.0 and
              achieved >= constraint - 1e-6)
        if not field_bad and constraint <= 0.0:
            msg = "clock %s has non-positive constraint %.3f MHz (unconstrained)" % (
                clk, constraint)
            failures.append(msg)
            failed_clocks.add(clk)
        cp = paths_by_clock.get(clk)
        if cp is not None:
            if cp.get("nonfinite"):
                failures.append(
                    "clock %s critical path carries non-finite delay entries" % clk)
                failed_clocks.add(clk)
                ok = False
            elif cp["path_type"] == "cross-clock":
                msg = ("clock %s critical path is cross-clock (%s -> %s): "
                       "the gowin report carries no clock-relationship data, "
                       "so no valid static slack exists - cannot sign off" %
                       (clk, cp["launch_clock"], cp["capture_clock"]))
                if args.strict:
                    failures.append(msg)
                    failed_clocks.add(clk)
                    ok = False
                else:
                    print("  CROSS-CLOCK PATH UNSIGNABLE: %s" % msg)
            elif (cp["slack_ns"] is not None and cp["slack_ns"] < -1e-9):
                # A negative-slack critical path is a setup violation by
                # construction.  If the fmax fields above simultaneously
                # claim a pass, the report is internally contradictory -
                # either way this clock cannot be signed off.
                contradicts = " (contradicts passing fmax fields - inconsistent report)" if ok else ""
                failures.append(
                    "clock %s critical path slack %.3f ns < 0%s" %
                    (clk, cp["slack_ns"], contradicts))
                failed_clocks.add(clk)
                ok = False
        if not ok:
            failed_clocks.add(clk)
        print("%-20s %14.3f %14.3f %12.3f  %s" %
              (clk, constraint, achieved, margin, "PASS" if ok else "FAIL"))
        clocks[clk] = {
            "constraint_mhz": constraint,
            "achieved_mhz": achieved,
            "margin_mhz": margin,
            "pass": ok,
            "critical_path": cp,
        }
        if cp:
            by = cp["by_type_ns"]
            rel = "%s -> %s" % (cp["launch_edge"], cp["capture_edge"])
            if cp["path_type"] == "half-cycle":
                rel += " [half-cycle, opposite edges same clock]"
            elif cp["same_clock"]:
                rel += " [full-cycle, same clock]"
            else:
                rel += " [full-cycle, cross-clock %s -> %s]" % (
                    cp["launch_clock"], cp["capture_clock"])
            print("  critical path (slack-selected): %s -> %s (%d hops)" %
                  (cp["from"], cp["to"], cp["hops"]))
            if cp["slack_ns"] is not None:
                print("  arrival=%.3f ns  required=%.3f ns  slack=%.3f ns" %
                      (cp["arrival_ns"], cp["required_ns"], cp["slack_ns"]))
            else:
                print("  arrival=%.3f ns  required=n/a ns  slack=n/a ns" %
                      cp["arrival_ns"])
            print("  edges: %s" % rel)
            print("  total=%.3f ns  logic=%.3f ns  routing=%.3f ns  "
                  "clk-to-q=%.3f ns  setup=%.3f ns" %
                  (cp["total_ns"], by.get("logic", 0.0),
                   by.get("routing", 0.0), by.get("clk-to-q", 0.0),
                   by.get("setup", 0.0)))
            print("  start=%s" % cp["start_cell"])
            print("  end=%s" % cp["end_cell"])

    # Hold / min-delay analysis (optional external report).
    hold_summary = {
        "analyzed": False,
        "report": None,
        "clocks": {},
        "fail_clocks": [],
    }
    if args.hold_report:
        try:
            with open(args.hold_report) as f:
                hold_doc = json.load(f)
        except (OSError, ValueError) as exc:
            sys.stderr.write(
                "SOC TIMING SIGNOFF FAIL: cannot read hold report %s: %s\n" %
                (args.hold_report, exc))
            return 2
        hold = hold_doc.get("hold") if isinstance(hold_doc, dict) else None
        if not isinstance(hold, dict):
            sys.stderr.write(
                "SOC TIMING SIGNOFF FAIL: hold report %s has no "
                '"hold" section\n' % args.hold_report)
            return 2
        # Round-62 review hardening: a hold report that is EMPTY or that
        # omits clocks the signoff requires is contradictory input (a
        # partial analysis presented as complete) - fail closed instead
        # of silently passing zero clocks.
        if not hold:
            sys.stderr.write(
                "SOC TIMING SIGNOFF FAIL: hold report %s hold section is "
                "empty - no clock is covered\n" % args.hold_report)
            return 2
        hold_missing = [c for c in sorted(required) if c not in hold]
        if hold_missing:
            sys.stderr.write(
                "SOC TIMING SIGNOFF FAIL: hold report %s misses required "
                "clock(s) %s\n" % (args.hold_report, ", ".join(hold_missing)))
            return 2
        hold_summary["analyzed"] = True
        hold_summary["report"] = args.hold_report
        print("hold: analyzed from %s" % args.hold_report)
        for clk in sorted(hold):
            entry = hold[clk]
            slack = None
            if isinstance(entry, dict):
                if "worst_slack_ns" in entry:
                    slack = finite_float(entry["worst_slack_ns"])
                elif "slack_ns" in entry:
                    slack = finite_float(entry["slack_ns"])
            if slack is None:
                sys.stderr.write(
                    "SOC TIMING SIGNOFF FAIL: hold report %s clock %s has no "
                    "finite worst_slack_ns/slack_ns\n" % (args.hold_report, clk))
                return 2
            ok = slack >= -1e-9
            hold_summary["clocks"][clk] = {
                "slack_ns": slack,
                "pass": ok,
            }
            if not ok:
                hold_summary["fail_clocks"].append(clk)
                failed_clocks.add(clk)
                failures.append("hold violation on %s: slack %.3f ns" %
                                (clk, slack))
            print("  hold %-20s slack=%10.3f ns  %s" %
                  (clk, slack, "PASS" if ok else "FAIL"))
    else:
        print("hold: NOT ANALYZED (nextpnr gowin report carries no min-delay "
              "data)")
        print("signoff scope: setup/Fmax only - this is NOT a complete STA "
              "signoff (no hold/min-delay evidence)")
        if args.strict and not args.allow_missing_hold:
            failures.append("hold not analyzed (strict mode without "
                            "--allow-missing-hold)")

    # Provenance records: SHA-256 + size for the report and provided artifacts.
    provenance = {
        "script_version": SCRIPT_VERSION,
        "tool": args.tool,
        "report": None,
        "netlist": None,
        "sdc": None,
        "cst": None,
        "build_configs": [],
    }
    artifact_args = [
        ("report", args.report),
        ("netlist", args.netlist),
        ("sdc", args.sdc),
        ("cst", args.cst),
    ]
    for key, path in artifact_args:
        if not path:
            continue
        try:
            sha256, size = file_provenance(path)
        except OSError as exc:
            sys.stderr.write(
                "SOC TIMING SIGNOFF FAIL: cannot hash %s %s: %s\n" %
                (key, path, exc))
            return 2
        provenance[key] = {
            "path": path,
            "sha256": sha256,
            "size_bytes": size,
        }
        print("provenance[%s] path=%s sha256=%s size=%d" %
              (key, path, sha256, size))
    for path in args.build_config or []:
        try:
            sha256, size = file_provenance(path)
        except OSError as exc:
            sys.stderr.write("SOC TIMING SIGNOFF FAIL: cannot hash build "
                             "config %s: %s\n" % (path, exc))
            return 2
        provenance["build_configs"].append({
            "path": path,
            "sha256": sha256,
            "size_bytes": size,
        })
        print("provenance[build_config] path=%s sha256=%s size=%d" %
              (path, sha256, size))
    if args.tool:
        print("provenance[tool] %s" % args.tool)
    print("provenance[script] version=%s" % SCRIPT_VERSION)

    if args.json_out:
        summary = {
            "report": args.report,
            "label": args.label,
            "signoff_scope": ("setup/fmax" if not hold_summary["analyzed"]
                              else "setup/fmax+hold"),
            "pass": not failures and not failed_clocks,
            "failed_clocks": sorted(failed_clocks),
            "clocks": clocks,
            "strict": bool(args.strict),
            "required_clocks": required,
            "unconstrained_clocks": unconstrained,
            "hold": hold_summary,
            "failures": failures,
            "provenance": provenance,
        }
        with open(args.json_out, "w") as f:
            json.dump(summary, f, indent=2, sort_keys=True)
            f.write("\n")

    if failures or failed_clocks:
        reasons = list(failures)
        timing_bad = [c for c in sorted(failed_clocks)
                      if c in fmax and
                      (float(fmax[c].get("achieved", 0.0)) <
                       float(fmax[c].get("constraint", 0.0)) - 1e-6 or
                       float(fmax[c].get("constraint", 0.0)) <= 0.0)]
        if timing_bad:
            reasons.insert(0, ", ".join(
                "%s %.3f < %.3f MHz" %
                (c, float(fmax[c].get("achieved", 0.0)),
                 float(fmax[c].get("constraint", 0.0)))
                for c in timing_bad))
        print("SOC TIMING SIGNOFF FAIL: %s" % "; ".join(reasons))
        return 1
    print("SOC TIMING SIGNOFF PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
