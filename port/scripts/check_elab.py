#!/usr/bin/env python3
"""check_elab.py - post-elaboration configuration verification (TODO 6.1).

Parses the compiled vvp netlist's `.scope module` records and verifies
that the ACTUAL elaborated instance counts match the configuration the
Makefile asked for.  This is the guard against the class of bug where
Makefile parameters and elaborated hardware silently disagree (the
original 6.1 observation: CORES=4 silently generated a single-core
system because RTL_SPARC1 was the only knob and no one counted).

Usage:
    check_elab.py <netlist.vvp> --cores N --smt N --fpu N [--manifest OUT]

Exit 0 with a manifest written when everything matches; exit 1 with a
per-item FAIL list otherwise.
"""
import argparse
import collections
import re
import sys

SCOPE_RE = re.compile(r'S_0x[0-9a-f]+ \.scope module, "([^"]+)" "([^"]+)"')


def count_instances(path):
    insts = collections.Counter()
    with open(path, errors='replace') as f:
        for ln in f:
            m = SCOPE_RE.match(ln)
            if m:
                insts[m.group(2)] += 1
    return insts


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('vvp')
    ap.add_argument('--cores', type=int, required=True)
    ap.add_argument('--smt', type=int, required=True)
    ap.add_argument('--fpu', type=int, required=True)
    ap.add_argument('--manifest')
    args = ap.parse_args()

    insts = count_instances(args.vvp)

    # expected instance counts for the legal support matrix:
    #   CORES 1/2 x SMT 1/2/4 x FPU 0/1, L2 banks fixed 4.
    # sparc is one instance per core; fpu is the shared unit, absent
    # under FPU=0; sctag is one per L2 bank, always 4.
    expect = {
        'sparc': args.cores,
        'fpu': args.fpu,
        'sctag': 4,
    }

    rows = []
    fails = []
    rows.append(f"config: CORES={args.cores} SMT={args.smt} FPU={args.fpu} banks=4")
    rows.append(f"netlist: {args.vvp}")
    for mod in sorted(expect):
        want = expect[mod]
        got = insts.get(mod, 0)
        ok = got == want
        rows.append(f"{'PASS' if ok else 'FAIL'}: {mod} instances elaborated={got} expected={want}")
        if not ok:
            fails.append(mod)

    # the zero case is ambiguous with a missing scope record, so also
    # refuse a netlist with NO recognizable scopes at all (parse guard).
    total_scopes = sum(insts.values())
    rows.append(f"total module instances recorded: {total_scopes}")
    if total_scopes < 100:
        rows.append("FAIL: suspiciously few module scopes - vvp parse is blind")
        fails.append('parse')

    text = "\n".join(rows) + "\n"
    if args.manifest:
        with open(args.manifest, 'w') as f:
            f.write(text)
    sys.stdout.write(text)
    if fails:
        print(f"check_elab: FAIL ({','.join(fails)})", file=sys.stderr)
        return 1
    print("check_elab: PASS")
    return 0


if __name__ == '__main__':
    sys.exit(main())
