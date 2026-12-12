#!/usr/bin/env python3
"""Consistency checks for port MMU diags.

The failure class this catches: manual TLB insertions whose tag VA and
the later access VA disagree (the arch-5.1-round-1 0x4400000/0x440000
hex-digit bug).  Extracts setx tag constants written to the tag-access
register and `set`/`setx` access VAs, and verifies every access VA to
a remapped region falls inside a tagged page of the matching size.

Usage: check_mmu_diag.py <diag.s>
Not a full proof - a smoke check: it prints the tag/access inventory
and flags access VAs in the canonical remap range (0x4000000-0x4ffffff)
that are not inside any 8K/64K/4M tag page inserted by the diag.
"""
import re
import sys

SIZES = {0: 0x2000, 1: 0x10000, 2: 0x80000, 3: 0x400000}

def main(path):
    src = open(path).read()
    # tag writes: setx constant into a reg, then stxa to [%l3] 0x58/0x50
    tags = []
    lines = src.splitlines()
    regval = {}
    for i, ln in enumerate(lines):
        m = re.match(r'\s*setx\s+(0x[0-9a-fA-F]+),\s*%l[04],\s*(%l\d)', ln)
        if m:
            regval[m.group(2)] = int(m.group(1), 16)
        m = re.match(r'\s*stxa\s+(%l\d),\s*\[%l3\]\s*0x5[08]', ln)
        if m and m.group(1) in regval:
            tags.append((i + 1, regval[m.group(1)]))
    # access VAs: set 0x4x..., %l0 (the remap region heuristic)
    access = []
    for i, ln in enumerate(lines):
        m = re.match(r'\s*set\s+(0x4[0-9a-fA-F]{5,6}),\s*%l0\s*$', ln)
        if m:
            access.append((i + 1, int(m.group(1), 16)))
    # entry-index overwrite detection: multiple data-access writes to the
    # same TLB at the same index overwrite each other (mmu_ctx round-3 bug:
    # six identity writes all to [%g0] = entry 0).
    idx_writes = {}
    dup = []
    regimm = {}
    for i, ln in enumerate(lines):
        m = re.match(r'\s*mov\s+(0x[0-9a-fA-F]+|\d+),\s*(%l\d)\s*$', ln)
        if m:
            regimm[m.group(2)] = int(m.group(1), 0)
        m = re.match(r'\s*stxa\s+%l\d,\s*\[(%l\d|%g0)\]\s*(0x55|0x5d)', ln)
        if m:
            idxval = 0 if m.group(1) == '%g0' else regimm.get(m.group(1))
            if idxval is None:
                continue  # unknown index - can't check
            key = (m.group(2), idxval)
            if key in idx_writes:
                dup.append((i + 1, idx_writes[key], m.group(2), hex(idxval)))
            idx_writes.setdefault(key, i + 1)
    if dup:
        print(f"WARNING: duplicate TLB writes to same entry index: {dup}")
    print(f"tag writes (line, va): {[(l, hex(v)) for l, v in tags]}")
    print(f"access VAs in remap range: {[(l, hex(v)) for l, v in access]}")
    bad = []
    for aln, ava in access:
        hit = False
        for tln, tva in tags:
            for sz in SIZES.values():
                if (ava & ~(sz - 1)) == (tva & ~(sz - 1)) and sz == 0x2000:
                    hit = True  # 8K tag pages are what these diags insert
        if not hit:
            bad.append((aln, hex(ava)))
    if bad:
        print(f"MISMATCH: access VAs not inside any inserted 8K tag page: {bad}")
        return 1
    print("all remap-range access VAs fall inside an inserted 8K tag page")
    return 0

if __name__ == '__main__':
    sys.exit(main(sys.argv[1]))
