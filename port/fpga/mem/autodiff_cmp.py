#!/usr/bin/env python3
"""Keyed comparator for the FPGA-inference vs behavioral golden auto-diff.

Round 29 (TODO 7.3).  Compares two harness logs line by line:

  - keyed lines:    @<cycle> <TAG> <fields...>
  - non-keyed lines: anything else (X-instrumentation $display noise etc.)

Rules:
  * the sequence of (cycle, TAG) keys must be IDENTICAL in both logs;
    a missing/extra key is a structural failure;
  * keyed lines must be byte-identical unless the key's TAG matches a
    spec exception rule;
  * non-keyed lines must be byte-identical unless they match a spec
    IGN rule (behavioral-only instrumentation the FPGA model omits by
    design).

Spec file format (one rule per line, # comments allowed):
  IGN <regex>            non-keyed line pattern ignored in BOTH logs
  XKEY <tag-regex> <ref-rest-regex> <fpga-rest-regex> <reason-text>
                         keyed line may differ when TAG matches tag-regex,
                         the REF line remainder matches ref-rest-regex and
                         the FPGA line remainder matches fpga-rest-regex
                         (directional: the exception asserts the shape of
                         both sides, not just that they differ).

Exit 0 = PASS (no unaccounted differences), 1 = FAIL.
"""
import re
import sys

KEY_RE = re.compile(r"^@(\d+)\s+(\S+)\s*(.*)$")


def load_spec(path):
    ign, xkey = [], []
    if not path:
        return ign, xkey
    with open(path) as f:
        for raw in f:
            line = raw.rstrip("\n")
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            if line.startswith("IGN "):
                ign.append(re.compile(line[4:].strip()))
            elif line.startswith("XKEY "):
                parts = line[5:].split(None, 3)
                if len(parts) < 4:
                    raise SystemExit(f"bad XKEY rule: {line!r}")
                xkey.append((re.compile(parts[0]), re.compile(parts[1]),
                             re.compile(parts[2]), parts[3]))
            else:
                raise SystemExit(f"bad spec line: {line!r}")
    return ign, xkey


def load_log(path):
    keyed, nonkeyed = [], []
    with open(path) as f:
        for raw in f:
            line = raw.rstrip("\n")
            m = KEY_RE.match(line)
            if m:
                keyed.append((int(m.group(1)), m.group(2), m.group(3), line))
            else:
                nonkeyed.append(line)
    return keyed, nonkeyed


def main():
    ref_path, fpga_path, spec_path, type_name = sys.argv[1:5]
    ign, xkey = load_spec(spec_path)

    ref_k, ref_n = load_log(ref_path)
    fp_k, fp_n = load_log(fpga_path)

    fails = []
    accounted = []

    # ---- structural key-sequence comparison
    ref_keys = [(c, t) for c, t, _, _ in ref_k]
    fp_keys = [(c, t) for c, t, _, _ in fp_k]
    if ref_keys != fp_keys:
        # find first divergence
        n = min(len(ref_keys), len(fp_keys))
        for i in range(n):
            if ref_keys[i] != fp_keys[i]:
                fails.append(f"KEY-SEQ divergence at position {i}: "
                             f"ref={ref_keys[i]} fpga={fp_keys[i]}")
                break
        else:
            fails.append(f"KEY-SEQ length mismatch: ref={len(ref_keys)} "
                         f"fpga={len(fp_keys)}")
        # structural failure: content comparison is meaningless
        report(type_name, fails, accounted)
        return 1

    # ---- keyed content comparison
    for (c, t, rest_r, line_r), (_, _, rest_f, line_f) in zip(ref_k, fp_k):
        if line_r == line_f:
            continue
        hit = None
        for tag_re, ref_re, fpga_re, reason in xkey:
            if tag_re.fullmatch(t) and ref_re.search(rest_r) \
                    and fpga_re.search(rest_f):
                hit = reason
                break
        # directional match: ref regex on ref line, fpga regex on fpga
        # line, so a rule asserts the shape of both sides
        if hit:
            accounted.append(f"@{c} {t}: EXPECTED-DIFF ({hit})")
        else:
            fails.append(f"@{c} {t}:\n  ref : {line_r}\n  fpga: {line_f}")

    # ---- non-keyed comparison
    def filt(lines):
        return [l for l in lines if not any(p.search(l) for p in ign)]

    rn, fn = filt(ref_n), filt(fp_n)
    if rn != fn:
        n = min(len(rn), len(fn))
        shown = 0
        for i in range(n):
            if rn[i] != fn[i] and shown < 10:
                fails.append(f"non-keyed line {i}:\n  ref : {rn[i]}\n"
                             f"  fpga: {fn[i]}")
                shown += 1
        if len(rn) != len(fn):
            fails.append(f"non-keyed line count: ref={len(rn)} fpga={len(fn)}")

    report(type_name, fails, accounted)
    return 1 if fails else 0


def report(type_name, fails, accounted):
    print(f"== {type_name} auto-diff: "
          f"{'FAIL' if fails else 'PASS'} "
          f"({len(accounted)} expected diffs, {len(fails)} unexpected) ==")
    for a in accounted[:200]:
        print(f"  accounted: {a}")
    for f in fails[:40]:
        print(f"  FAIL: {f}")


if __name__ == "__main__":
    sys.exit(main())
