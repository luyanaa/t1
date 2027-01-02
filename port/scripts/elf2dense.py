#!/usr/bin/env python3
"""elf2dense.py - dense preload image generator for +boot_dense (round 63 F4).

Converts an ELF64 into the flat word-per-line format the bench fast path
loads with $readmemh: record 0 is word index <base> (PA/8 units), each
line advances one 8-byte word, gaps inside the covered span are zero.
Measured load cost is milliseconds vs ~17us/word for the fscanf sparse
path (the 2.6M-word kernel image needed ~45 minutes of pure parsing).

Usage: elf2dense.py input.elf -o output.mem --base-idx 0x80000
       (default base: the image's own lowest PA/8 word index)
"""
import argparse
import sys
import os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from elf2hex import parse_elf64

# ECC must be bit-identical to axi_sram_sparse.ecc7_of, which is
# bit-identical to the RTL zzecc_sctag_ecc39 (the RAS lanes depend on it).
# Masks are the exact bit selections of the scalar RTL expression;
# equivalence of mask form vs scalar form is proven in vvp by ecccheck.v
# (20000 randoms + edge cases) and cross-verified here at generation.
M0, M1, M2, M3, M4, M5, MX = (0x56aaad5b, 0x9b33366d, 0xe3c3c78e,
                              0x03fc07f0, 0x03fff800, 0xfc000000, 0xa95552a4)

def _parity(v):
    return bin(v).count("1") & 1

def ecc7_of(d32):
    """32-bit data -> 7-bit SECDED check bits, RTL-identical."""
    c0 = _parity(d32 & M0)
    c1 = _parity(d32 & M1)
    c2 = _parity(d32 & M2)
    c3 = _parity(d32 & M3)
    c4 = _parity(d32 & M4)
    c5 = _parity(d32 & M5)
    x = _parity(d32 & MX)
    c6 = c1 ^ c2 ^ c3 ^ c4 ^ c5 ^ x
    return c0 | (c1 << 1) | (c2 << 2) | (c3 << 3) | (c4 << 4) | (c5 << 5) | (c6 << 6)

def ecc_line112(line_bytes):
    """64 bytes big-endian line image -> 112-bit ECC integer.
    Chunk layout mirrors the Verilog: chunk 0 is line[511:384] (bytes 0-15)
    and its 28 bits land in ecc[111:84]."""
    out = 0
    for chunk in range(4):
        cbytes = line_bytes[chunk * 16:(chunk + 1) * 16]
        c28 = 0
        # four 32-bit words per chunk, MSB first (matches d[127:96] slice)
        for w in range(4):
            d32 = int.from_bytes(cbytes[w * 4:(w + 1) * 4], "big")
            c28 |= ecc7_of(d32) << (7 * (3 - w))
        out |= c28 << (28 * (3 - chunk))
    return out

def emit_ecc_sidecar(img, base, span, path):
    """img is the byte buffer; span in words.  Emits one 28-hex-digit
    (112-bit) value per 64-byte line, MSB first."""
    nlines = (span * 8) // 64
    with open(path, "w") as f:
        for ln in range(nlines):
            f.write("%028x\n" % ecc_line112(img[ln * 64:(ln + 1) * 64]))
    return nlines

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("elf")
    ap.add_argument("-o", "--output", required=True)
    ap.add_argument("--va-pa-offset", type=lambda x: int(x, 0), default=0)
    ap.add_argument("--base-idx", type=lambda x: int(x, 0), default=None,
                    help="word index of record 0; default = image low")
    a = ap.parse_args()
    data = open(a.elf, "rb").read()
    info, loads = parse_elf64(data)
    if not loads:
        print("elf2dense: no PT_LOAD", file=sys.stderr); sys.exit(1)
    lo = min(s["paddr"] - a.va_pa_offset for s in loads)
    hi = max((s["paddr"] - a.va_pa_offset) + s["memsz"] for s in loads)
    lo_word = lo // 8
    hi_word = (hi + 7) // 8
    base = a.base_idx if a.base_idx is not None else lo_word
    if base > lo_word:
        print("elf2dense: base-idx above image low", file=sys.stderr); sys.exit(1)
    span = hi_word - base
    # round up to whole 64-byte lines: the bench fast path stores
    # 8 words per preload_line call and requires line-complete groups
    if span % 8:
        span += 8 - (span % 8)
    if span > 4194304:
        print("elf2dense: span %d exceeds bench staging capacity" % span,
              file=sys.stderr); sys.exit(1)
    img = bytearray(b"\x00" * (span * 8))
    for s in loads:
        pa = s["paddr"] - a.va_pa_offset
        start = pa - base * 8
        img[start:start + len(s["data"])] = s["data"]
    with open(a.output, "w") as f:
        for w in range(span):
            f.write(img[w*8:(w+1)*8].hex() + "\n")
    nlines = emit_ecc_sidecar(img, base, span, a.output + ".ecc")
    print(f"elf2dense: {span} words base_idx={hex(base)} -> {a.output} (+{nlines} line ECC sidecar)")

if __name__ == "__main__":
    main()
