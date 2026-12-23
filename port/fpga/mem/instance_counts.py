# Round 29: per-type instance counts for resource aggregation.
# Provenance: port/RESET_SRAM_72_CENSUS.md section 2.2/2.3 (instantiation
# sites enumerated per sparc/sctag/fpu/scbuf module) plus
# design/sys/iop/rtl/iop.v config for a 2-core/4-sctag chip.
#
# Two configurations are reported:
#   CORE1    - the FPGA wrapper iop_fpga content: 1 sparc + 1 fpu
#              (no L2/sctag/scbuf: core-only FPGA target)
#   CHIP_C2  - full 2-core chip: 2 sparc + 1 fpu + 4 sctag + 4 scbuf
#              + 4 scdata (per RESET_SRAM_72_CENSUS.md 2.3 arithmetic)
#
# counts are instances of the bw_r_<name> wrapper.
#
# NOTE: rf16x160 per-census line counts 2 per sctag (iqarray/oqarray),
# 1 per fpu, 12 per scbuf; census total line said 69/chip including
# TLU/JBI users outside the converted scope - those out-of-scope
# instances are NOT in these maps (they are not t1mem conversions).

PER_TYPE = {
    #            per-sparc  per-sctag  per-fpu  per-scbuf
    "irf":       {"sparc": 1},
    "frf":       {"sparc": 1},
    "icd":       {"sparc": 1},
    "dcd":       {"sparc": 1},
    "idct":      {"sparc": 3},
    "tlb":       {"sparc": 2},
    "scm":       {"sparc": 1},
    "rf32x80":   {"sparc": 4},
    "rf32x152b": {"sparc": 1},
    "rf16x32":   {"sparc": 2},
    "l2t":       {"sctag": 1},
    "l2d":       {"sctag": 12},   # 3 per scdata_subbank x 4 subbanks, paired 1:1 with sctag banks
    "rf32x108":  {"sctag": 16},
    "rf16x128d": {"sctag": 1},
    "cm16x40":   {"sctag": 1},
    "cm16x40b":  {"sctag": 3},
    "dcm":       {"sctag": 8},
    "rf16x160":  {"sctag": 2, "fpu": 1, "scbuf": 12},
}

# array bits per single wrapper instance (from the round-29 geometry
# census, verified against the t1mem core files)
BITS_PER_INSTANCE = {
    "irf": 768 * 72,        # active_window+locals+evens+odds+globals
    "frf": 256 * 39,
    "icd": 4096 * 34,
    "dcd": 4 * 128 * 144,
    "idct": 512 * 33,
    "tlb": 64 * 59 + 64 * 43,   # tag + data arrays (state vectors extra, small)
    "scm": 32 * 45,
    "rf32x80": 32 * 80,
    "rf32x152b": 32 * 152,
    "rf16x32": 512,             # packed valid bits
    "l2t": 6 * 2 * 1024 * 28,
    "l2d": 2 * 2 * 1024 * 156,  # per bw_r_l2d: 2 x 32k blocks x 2 ways
    "rf32x108": 32 * 108,
    "rf16x128d": 16 * 128,
    "cm16x40": 16 * 40,
    "cm16x40b": 16 * 40,
    "dcm": 4 * 64 * 32,
    "rf16x160": 16 * 160,
}


def count(type_name, config):
    per = PER_TYPE[type_name]
    if config == "CORE1":
        # iop_fpga has no FPU instance (port/FPU.md) - sparc-side only
        return per.get("sparc", 0)
    if config == "CHIP_C2":
        return (2 * per.get("sparc", 0) + 4 * per.get("sctag", 0)
                + per.get("fpu", 0) + 4 * per.get("scbuf", 0))
    raise ValueError(config)
