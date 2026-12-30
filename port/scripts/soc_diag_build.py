#!/usr/bin/env python3
"""Build a legacy T1 diag/test source into a small-SoC Boot ROM + DRAM preload.

Uses the unmodified t1boot_min.s trap/boot harness, but links with
port/scripts/soc_diag.ld so .text lives in the 64 KiB Boot ROM window
(PA 0xfff0008000) and .drambuf/.dramtext are preloaded into the external
axi_sram_model by the bench (see tb_soc_top +preload=<file> +diag_mode).

Usage: soc_diag_build.py <diag.s> <outdir>
Outputs in <outdir>:
  diag.elf          linked ELF
  diag.lst          objdump of .text
  t1_boot_rom.v     generated ROM RTL (drop-in replacement for port/rtl/t1_boot_rom.v)
  preload.txt       "<hex_pa> <hex_data64>" lines for mem_write64
"""
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
import build_diag  # reuse its preprocess / th_fork / MIDAS checks


def readelf_sections(elf):
    out = subprocess.run(["sparc64-linux-gnu-readelf", "-SW", elf],
                         check=True, capture_output=True, text=True).stdout
    secs = {}
    for m in re.finditer(
            r"^\s*\[\s*\d+\]\s+(\S+)\s+(\S+)\s+([0-9a-f]{8,16})\s+"
            r"([0-9a-f]+)\s+([0-9a-f]+)\s+(\S+)", out, re.M):
        name, _typ, addr, off, size, _fl = m.groups()
        secs[name] = (int(addr, 16), int(off, 16), int(size, 16))
    return secs


def main():
    if len(sys.argv) != 3:
        sys.stderr.write(__doc__)
        return 2
    diag = sys.argv[1]
    if not os.path.exists(diag):
        alt = os.path.join(ROOT, diag)
        if os.path.exists(alt):
            diag = alt
        else:
            raise SystemExit("diag not found: %s" % diag)
    outdir = os.path.abspath(sys.argv[2])
    os.makedirs(outdir, exist_ok=True)

    defines = build_diag.collect_defines(diag)
    with open(diag) as f:
        src_text = f.read()
    m = re.search(r"^\s*#\s*define\s+THREAD_MASK\s+([0-9a-fA-Fx]+)",
                  src_text, re.M)
    mask = int(m.group(1), 0) if m else None
    pp = build_diag.preprocess(diag, defines)
    pp = build_diag.expand_th_fork(pp, mask)
    build_diag.check_midas(pp, diag)

    pp_file = os.path.join(outdir, "diag_pp.s")
    with open(pp_file, "w") as f:
        f.write("\t.section .text\n" + pp)

    obj = os.path.join(outdir, "diag.o")
    elf = os.path.join(outdir, "diag.elf")
    asm_flags = [build_diag.ASSEMBLER, build_diag.AS_ARCH]
    if "SOC_DIAG_ECC_TRAPS" in defines:
        asm_flags += ["--defsym", "SOC_DIAG_ECC_TRAPS=1"]
    if "SOC_DIAG_TSB_TRAPS" in defines:
        asm_flags += ["--defsym", "SOC_DIAG_TSB_TRAPS=1"]
    if "SOC_DIAG_TSB_R47" in defines:
        asm_flags += ["--defsym", "SOC_DIAG_TSB_R47=1"]
    subprocess.run(asm_flags + [os.path.join(HERE, "t1boot_min.s"),
                                pp_file, "-o", obj], check=True)
    subprocess.run(["sparc64-linux-gnu-ld", "-T",
                    os.path.join(HERE, "soc_diag.ld"), obj, "-o", elf],
                   check=True)

    mem = os.path.join(outdir, "diag.mem")
    subprocess.run([sys.executable, os.path.join(HERE, "diag2hex.py"),
                    elf, mem], check=True, stdout=subprocess.DEVNULL)
    rom = os.path.join(outdir, "t1_boot_rom.v")
    subprocess.run([sys.executable, os.path.join(HERE, "soc_romgen.py"),
                    mem, rom], check=True)
    lst = os.path.join(outdir, "diag.lst")
    subprocess.run(["sparc64-linux-gnu-objdump", "-d", "-j", ".text", elf],
                   check=True, stdout=open(lst, "w"))

    # DRAM preload words from .drambuf / .dramtext (big-endian 64-bit words)
    secs = readelf_sections(elf)
    blob = open(elf, "rb").read()
    lines = []
    for name in (".drambuf", ".dramtext"):
        if name not in secs:
            continue
        addr, off, size = secs[name]
        if size == 0:
            continue
        pa = addr & ((1 << 40) - 1)
        data = blob[off:off + size]
        if len(data) < size:
            data += b"\0" * (size - len(data))
        for i in range(0, size, 8):
            word = data[i:i + 8].ljust(8, b"\0")
            lines.append("%010x %s" % (pa + i, word.hex()))
    preload = os.path.join(outdir, "preload.txt")
    with open(preload, "w") as f:
        f.write("\n".join(lines) + ("\n" if lines else ""))
    print("soc_diag_build: %s -> %s (preload %d words)" %
          (diag, outdir, len(lines)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
