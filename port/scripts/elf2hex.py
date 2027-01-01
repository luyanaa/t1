#!/usr/bin/env python3
"""elf2hex.py - ELF64 -> diag2hex image converter (OS platform component C1).

Extracts PT_LOAD segments from a 64-bit ELF executable and emits the
port's existing preload image format:

    @<word-index>          (word-index = physical byte address / 8)
    <16 hex digits>        one big-endian 64-bit word per line

so the unmodified bench preload flow (+boot_mem=...) can carry a real
kernel/firmware ELF instead of a diag2hex-assembled image.

Address rules:
  * default: the segment p_paddr is the target physical address;
  * --va-pa-offset N: target PA = p_paddr - N (for images linked at
    virtual addresses with a fixed VA->PA displacement);
  * --reloc-base B: target PA = p_paddr - min_paddr + B (relocates the
    whole image so its lowest segment lands at B).

Segment packing is byte-exact: segments may start/end at any byte
alignment; bytes are packed MSB-first into 64-bit big-endian words and
the first/last partial words are emitted as full words (the bench memory
is word-indexed; unwritten bytes of edge words read as zero - callers
must ensure edge words do not collide with other content, which the
--check-overlap report covers).

Usage:
  elf2hex.py [options] input.elf -o output.mem
  elf2hex.py --info input.elf          (segment map only, no image)
"""
import argparse
import struct
import sys

PT_LOAD = 1
ELFCLASS64 = 2
EM_SPARCV9 = 43
EM_SPARC32PLUS = 18


def parse_elf64(data):
    """Minimal ELF64 parser. Returns (header_info, segments)."""
    if len(data) < 64 or data[:4] != b"\x7fELF":
        raise ValueError("not an ELF file")
    if data[4] != ELFCLASS64:
        raise ValueError("not a 64-bit ELF (ELFCLASS64 required)")
    endian = data[5]
    if endian == 1:
        en = "<"
    elif endian == 2:
        en = ">"
    else:
        raise ValueError("bad EI_DATA %d" % endian)
    (e_type, e_machine, e_version, e_entry, e_phoff, e_shoff, e_flags,
     e_ehsize, e_phentsize, e_phnum) = struct.unpack_from(
        en + "HHIQQQIHHH", data, 16)
    segments = []
    for i in range(e_phnum):
        off = e_phoff + i * e_phentsize
        (p_type, p_flags, p_offset, p_vaddr, p_paddr, p_filesz, p_memsz,
         p_align) = struct.unpack_from(en + "IIQQQQQQ", data, off)
        if p_type != PT_LOAD or p_memsz == 0:
            continue
        if p_offset + p_filesz > len(data):
            raise ValueError("segment %d file range beyond EOF" % i)
        segments.append({
            "index": i,
            "flags": p_flags,
            "offset": p_offset,
            "vaddr": p_vaddr,
            "paddr": p_paddr,
            "filesz": p_filesz,
            "memsz": p_memsz,
            "data": data[p_offset:p_offset + p_filesz],
        })
    info = {
        "type": e_type,
        "machine": e_machine,
        "entry": e_entry,
        "endian": "little" if endian == 1 else "big",
        "nsegments": e_phnum,
    }
    return info, segments


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("elf")
    ap.add_argument("-o", "--output")
    ap.add_argument("--va-pa-offset", type=lambda x: int(x, 0), default=0,
                    help="subtract N from p_paddr for the target PA")
    ap.add_argument("--reloc-base", type=lambda x: int(x, 0), default=None,
                    help="relocate image so lowest segment PA lands at B")
    ap.add_argument("--info", action="store_true",
                    help="print the segment map only")
    ap.add_argument("--bss-fill", action="store_true", default=True,
                    help="zero-fill memsz > filesz (bss) into the image "
                         "(default on; the bench memory reads zero anyway, "
                         "so this only matters for overlap checking)")
    args = ap.parse_args()

    with open(args.elf, "rb") as f:
        data = f.read()
    info, segments = parse_elf64(data)

    if not segments:
        sys.stderr.write("elf2hex FAIL: no PT_LOAD segments in %s\n" % args.elf)
        return 2

    def target_pa(seg, base_shift):
        return seg["paddr"] - args.va_pa_offset + base_shift

    base_shift = 0
    if args.reloc_base is not None:
        min_pa = min(s["paddr"] for s in segments) - args.va_pa_offset
        base_shift = args.reloc_base - min_pa

    # materialize bytes into a sparse PA map
    mem = {}
    total_bytes = 0
    for seg in segments:
        pa = target_pa(seg, base_shift)
        payload = seg["data"]
        if args.bss_fill and seg["memsz"] > seg["filesz"]:
            payload = payload + b"\x00" * (seg["memsz"] - seg["filesz"])
        for i, b in enumerate(payload):
            a = pa + i
            if a in mem:
                sys.stderr.write(
                    "elf2hex FAIL: overlapping segments at PA %#x "
                    "(segment %d)\n" % (a, seg["index"]))
                return 2
            mem[a] = b
        total_bytes += len(payload)

    print("elf2hex: machine=%d endian=%s entry=%#x loads=%d bytes=%d" %
          (info["machine"], info["endian"], info["entry"],
           len(segments), total_bytes))
    for seg in segments:
        pa = target_pa(seg, base_shift)
        print("  seg%d PA %#x..%#x (filesz %#x memsz %#x flags %x)" %
              (seg["index"], pa, pa + seg["memsz"] - 1,
               seg["filesz"], seg["memsz"], seg["flags"]))
    if info["machine"] not in (EM_SPARCV9, EM_SPARC32PLUS):
        print("elf2hex: NOTE machine=%d is not sparcv9/sparc32plus - "
              "continuing (parser is machine-agnostic)" % info["machine"])
    if args.info:
        return 0
    if not args.output:
        sys.stderr.write("elf2hex FAIL: -o required unless --info\n")
        return 2

    # pack into 64-bit big-endian words, coalescing consecutive words
    # into runs under one @ record (diag2hex convention)
    if not mem:
        sys.stderr.write("elf2hex FAIL: empty image\n")
        return 2
    first = min(mem) & ~7
    last = max(mem)
    words = {}
    for a, b in mem.items():
        widx = a >> 3
        shift = 8 * (7 - (a & 7))
        words[widx] = words.get(widx, 0) | (b << shift)

    out = []
    out.append("// $readmemh diag image generated by port/scripts/elf2hex.py")
    out.append("// source: %s" % args.elf)
    out.append("// entry=%#x machine=%d" % (info["entry"], info["machine"]))
    out.append("// @addr units: 64-bit words (physical byte address / 8);")
    out.append("//      responder lookup: mem[pa >> 3]. One 16-hex-digit BE word per line.")
    run_start = None
    prev = None
    for widx in sorted(words):
        if run_start is None:
            out.append("@%x" % widx)
            run_start = widx
        elif widx != prev + 1:
            out.append("@%x" % widx)
            run_start = widx
        out.append("%016x" % words[widx])
        prev = widx

    with open(args.output, "w") as f:
        f.write("\n".join(out) + "\n")
    print("elf2hex: wrote %s (%d words, %d runs, span PA %#x..%#x)" %
          (args.output, len(words),
           sum(1 for l in out if l.startswith("@")),
           first, last))
    return 0


if __name__ == "__main__":
    sys.exit(main())
