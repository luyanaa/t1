#!/usr/bin/env python3
"""Audit L2 geometry manifest against the current 12-way baseline RTL.

The L2 12->16 way / 3->4 MiB work is a structural design lane: the golden
12-way baseline must stay untouched while the target geometry is prepared.
This audit records and checks the source-level geometry anchors that a
parameterized 16-way implementation must generalize:

  * per-bank address mapping: PA[5:0] line, PA[7:6] partition/bank,
    PA[17:8] 1024-set index;
  * tag array: 6 x 2-way subbanks = 12 ways per bank (behavioral + FPGA);
  * data array: 3 x 4-way core slices = 12 ways per scdata subbank;
  * way-select / LRU vectors: 12 bits, 4 eviction groups of 3 ways;
  * target: 8 x 2-way tag subbanks, 4 x 4-way data slices, 16-bit way
    vectors, 4 groups of 4 ways, 4 MiB total capacity.

Usage: l2_geometry_audit.py [--manifest PATH]
"""
import argparse
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))


def strip_comments(text):
    text = re.sub(r"/\*.*?\*/", " ", text, flags=re.S)
    return re.sub(r"//[^\n]*", "", text)


def strip_target_blocks(text):
    """Remove target-only RTL guarded by `ifdef L2_GEOM_PRESET_TARGET so
    baseline geometry anchors count only the default 12-way branch."""
    out = []
    skip = 0
    for line in text.splitlines(True):
        if re.match(r"\s*`ifdef\s+L2_GEOM_PRESET_TARGET\b", line):
            skip += 1
            continue
        if skip:
            if re.match(r"\s*`(ifdef|ifndef)\b", line):
                skip += 1
            elif re.match(r"\s*`endif\b", line):
                skip -= 1
            continue
        out.append(line)
    return "".join(out)


def read_src(rel):
    with open(os.path.join(ROOT, rel)) as f:
        return strip_target_blocks(strip_comments(f.read()))


def require(name, got, exp, errors):
    ok = got == exp
    print("  %-46s got=%-4s expected=%-4s %s" %
          (name, got, exp, "PASS" if ok else "FAIL"))
    if not ok:
        errors.append("%s: got %r expected %r" % (name, got, exp))


def max_way_width(text, signal, macros=None):
    """Largest declared width of signal, accepting literal or generated-macro
    vector bounds (e.g. ``[11:0]`` or ``[`L2_WAY_HI:0]``)."""
    widths = re.findall(r"\[(\d+):0\]\s*" + re.escape(signal) + r"\b", text)
    vals = [int(w) + 1 for w in widths]
    macro_names = re.findall(
        r"\[`(\w+):0\]\s*" + re.escape(signal) + r"\b", text)
    values = macros or {}
    vals += [values[m] for m in macro_names if m in values]
    return max(vals, default=0)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--manifest", default=os.path.join(ROOT, "port/l2_geometry.json"))
    args = ap.parse_args()
    with open(args.manifest) as f:
        geom = json.load(f)

    b = geom["baseline"]
    t = geom["target"]
    errors = []

    b_size = (b["banks"] * b["sets"] * b["ways_per_bank"] *
              b["line_bytes"]) // (1024 * 1024)
    t_size = (t["banks"] * t["sets"] * t["ways_per_bank"] *
              t["line_bytes"]) // (1024 * 1024)
    require("baseline capacity (MiB)", b_size, b["size_mib"], errors)
    require("target capacity (MiB)", t_size, t["size_mib"], errors)
    require("target ways", t["ways_per_bank"], 16, errors)

    print("L2 geometry generated default header:")
    hdr = os.path.join(ROOT, "design/sys/iop/include/t1_l2_geometry.vh")
    try:
        with open(hdr) as f:
            htxt = f.read()
    except OSError:
        htxt = ""
    def hv(name):
        m = re.search(r"`define\s+" + re.escape(name) + r"\s+(\S+)", htxt)
        if not m:
            return None
        v = m.group(1)
        return int(v) if re.match(r"^[0-9]+$", v) else v
    require("header L2_BANKS", hv("L2_BANKS"), b["banks"], errors)
    require("header L2_SETS", hv("L2_SETS"), b["sets"], errors)
    require("header L2_WAYS (default 12)", hv("L2_WAYS"),
            b["ways_per_bank"], errors)
    require("header L2_TAG_SUBBANKS",
            hv("L2_TAG_SUBBANKS"),
            b["ways_per_bank"] // b["l2t_ways_per_subbank"], errors)
    require("header L2_DATA_SLICES",
            hv("L2_DATA_SLICES"),
            b["ways_per_bank"] // b["l2d_ways_per_core"], errors)
    require("header L2_FUSE_WREN_BITS", hv("L2_FUSE_WREN_BITS"),
            2 * (b["ways_per_bank"] // b["l2d_ways_per_core"]), errors)
    require("header L2_LRU_GROUP_WAYS", hv("L2_LRU_GROUP_WAYS"),
            b["ways_per_evict_group"], errors)
    require("header L2_WAY_HI", hv("L2_WAY_HI"),
            b["ways_per_bank"] - 1, errors)
    require("header L2_LRU_GROUP_HI", hv("L2_LRU_GROUP_HI"),
            b["ways_per_evict_group"] - 1, errors)
    require("header L2_MBIST_WAY_LO", hv("L2_MBIST_WAY_LO"), 17, errors)
    require("header L2_MBIST_CTRL_HI", hv("L2_MBIST_CTRL_HI"),
            17 + b["ways_per_bank"] - 1, errors)
    require("header L2_SIZE_BYTES", hv("L2_SIZE_BYTES"),
            b["banks"] * b["sets"] * b["ways_per_bank"] * b["line_bytes"],
            errors)

    print("L2 geometry baseline anchors:")
    l2t_beh = read_src("design/sys/iop/srams/rtl/t1mem_l2t_core.v")
    l2t_fpga = read_src("port/fpga/mem/t1mem_l2t_core_fpga.v")
    bw_l2t = read_src("design/sys/iop/srams/rtl/bw_r_l2t.v")
    l2d_beh = read_src("design/sys/iop/srams/rtl/t1mem_l2d_core.v")
    l2d_fpga = read_src("port/fpga/mem/t1mem_l2d_core_fpga.v")
    scsub = read_src("design/sys/iop/scdata/rtl/scdata_subbank.v")
    sctag = read_src("design/sys/iop/sctag/rtl/sctag.v")
    tagctl = read_src("design/sys/iop/sctag/rtl/sctag_tagctl.v")
    tagctlrep = read_src("design/sys/iop/sctag/rtl/sctag_tagctlrep.v")
    tagdp_ctl = read_src("design/sys/iop/sctag/rtl/sctag_tagdp_ctl.v")
    mbist = read_src("design/sys/iop/sctag/rtl/sctag_mbist.v")
    iop = read_src("design/sys/iop/rtl/iop.v")

    exp_subbanks = b["ways_per_bank"] // b["l2t_ways_per_subbank"]
    exp_data_slices = b["ways_per_bank"] // b["l2d_ways_per_core"]
    exp_tag_ways = b["ways_per_bank"]
    exp_data_cores = b["ways_per_bank"] // b["l2d_ways_per_core"]
    way_macros = {"L2_WAY_HI": b["ways_per_bank"]}

    l2t_sb_beh = len(re.findall(r"\bbw_r_l2t_subbank\s+\w+\s*\(",
                                l2t_beh))
    l2t_sb_fpga = len(re.findall(r"\bbw_r_l2t_subbank\s+\w+\s*\(",
                                 l2t_fpga))
    require("behavioral l2t subbanks (6x2 ways)",
            l2t_sb_beh, exp_subbanks, errors)
    require("FPGA l2t subbanks (6x2 ways)",
            l2t_sb_fpga, exp_subbanks, errors)

    tag_ports = set(re.findall(r"\btag_way(\d+)\b", bw_l2t))
    require("bw_r_l2t tag_way ports", len(tag_ports), exp_tag_ways, errors)
    require("bw_r_l2t way input width",
            max_way_width(bw_l2t, "way", way_macros), b["ways_per_bank"], errors)
    require("bw_r_l2t way_sel width",
            max_way_width(bw_l2t, "way_sel", way_macros), b["ways_per_bank"], errors)

    data_slices = len(re.findall(r"\bbw_r_l2d\s+data_array_\d+\s*\(",
                                 scsub))
    require("scdata_subbank l2d data slices (3x4 ways)",
            data_slices, exp_data_slices, errors)
    require("scdata_subbank way_sel width",
            max_way_width(scsub, "way_sel", way_macros), b["ways_per_bank"], errors)

    l2d_mem_beh = len(re.findall(r"\bbw_r_l2d_32k\s+mem_\d+\s*\(",
                                 l2d_beh))
    l2d_mem_fpga = len(re.findall(r"\bbw_r_l2d_32k\s+mem_\d+\s*\(",
                                  l2d_fpga))
    exp_l2d_blocks = b["l2d_ways_per_core"] // 2
    require("behavioral l2d 2-way blocks/core",
            l2d_mem_beh, exp_l2d_blocks, errors)
    require("FPGA l2d 2-way blocks/core",
            l2d_mem_fpga, exp_l2d_blocks, errors)

    tag_way_wires = set(re.findall(r"\btag_way(\d+)_tag_c2\b", sctag))
    require("sctag tag_way wires", len(tag_way_wires), exp_tag_ways, errors)
    require("sctag scdata way_sel width",
            max_way_width(sctag, "sctag_scdata_way_sel_c2", way_macros),
            b["ways_per_bank"], errors)
    require("tagctl way_sel width",
            max_way_width(tagctl, "scdata_way_sel_c2", way_macros),
            b["ways_per_bank"], errors)
    require("tagctlrep way_sel width",
            max_way_width(tagctlrep, "scdata_way_sel_c2", way_macros),
            b["ways_per_bank"], errors)
    for idx in range(b["banks"]):
        sig = "sctag%d_scdata%d_way_sel_c2" % (idx, idx)
        require("iop.v %s seam width" % sig,
                max_way_width(iop, sig, way_macros),
                b["ways_per_bank"], errors)
    require("tagdp lru_way_sel width",
            max_way_width(tagdp_ctl, "lru_way_sel_c3", way_macros),
            b["ways_per_bank"], errors)

    lru_groups = len(set(re.findall(r"\blru_state_triad(\d+)\b", tagdp_ctl)))
    require("tagdp eviction groups (4 triads baseline)",
            lru_groups, b["evict_groups"], errors)
    mbist_macro_ok = int(
        "new_control_in[`L2_MBIST_CTRL_HI:`L2_MBIST_WAY_LO]" in mbist and
        "`L2_WAY_HI" in mbist and
        "`L2_MBIST_CTRL_HI+1" in mbist)
    require("mbist way/control widths parameterized",
            mbist_macro_ok, 1, errors)

    print("Target 16-way structural delta:")
    print("  banks/sets/line unchanged: %d banks x %d sets x %d B" %
          (t["banks"], t["sets"], t["line_bytes"]))
    print("  data capacity: %.0f MiB -> %.0f MiB (+%.0f MiB)" %
          (b_size, t_size, t_size - b_size))
    print("  l2t subbanks/bank: %d -> %d (8 x 2 ways)" %
          (exp_subbanks, t["ways_per_bank"] // t["l2t_ways_per_subbank"]))
    print("  l2d 4-way slices/subbank: %d -> %d" %
          (exp_data_slices, t["ways_per_bank"] // t["l2d_ways_per_core"]))
    print("  way_sel / LRU / MBIST vectors: %d -> %d bits" %
          (b["ways_per_bank"], t["ways_per_bank"]))
    print("  eviction groups: 4 x 3-way triads -> %d x %d-way quads" %
          (t["evict_groups"], t["ways_per_evict_group"]))
    tag_delta_bits = ((t["banks"] * t["sets"] *
                       (t["ways_per_bank"] - b["ways_per_bank"]) *
                       t["tag_bits_per_way"]))
    data_delta_bytes = (t["banks"] * t["sets"] *
                        (t["ways_per_bank"] - b["ways_per_bank"]) *
                        t["line_bytes"])
    print("  tag storage delta: +%d bits (+%d Kibit) across 4 banks" %
          (tag_delta_bits, tag_delta_bits // 1024))
    print("  data storage delta: +%d bytes (+%d KiB)" %
          (data_delta_bytes, data_delta_bytes // 1024))

    if errors:
        print("L2 GEOMETRY AUDIT FAIL: %d mismatch(es)" % len(errors))
        for e in errors:
            print("  - " + e)
        return 1
    print("L2 GEOMETRY AUDIT PASS (baseline 12-way anchors match; 16-way target manifest consistent)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
