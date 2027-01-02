#!/usr/bin/env python3
"""mdesc_gen.py - author a sun4v machine description blob (round 63+, original).

Implements the tagged-DAG format the Linux kernel parses in
arch/sparc/kernel/mdesc.c (struct mdesc_hdr / mdesc_elem):

  header (16 bytes, big-endian):
    u32 version, u32 node_sz, u32 name_sz, u32 data_sz

  node block: 16-byte elements, indexed by element number:
    u8 tag, u8 name_len, u16 resv, u32 name_offset, then a u64 union:
      MD_NODE (0x4e)     d.val = element index of the NEXT MD_NODE
                         (last node's val = total element count)
      MD_PROP_VAL (0x76) d.val = u64 value
      MD_PROP_STR (0x73) d = {u32 len, u32 offset into data block}
      MD_PROP_DATA (0x64)d = {u32 len, u32 offset into data block}
      MD_PROP_ARC (0x61) d.val = element index of the target node;
                         name is "fwd" or "back" (the relationship is
                         stored in both directions explicitly)
      MD_NODE_END (0x45) terminates a node's property/arc list
      MD_LIST_END (0x00) terminates the element stream
  elements of one node are contiguous: NODE, props/arcs..., NODE_END.

  name block: null-terminated strings; data block: raw bytes.
  Everything big-endian (the kernel reads the blob native-endian on
  big-endian sparc64 and performs no conversion).

The blob content itself is authored per-platform: this tool is the
format writer, the platform description lives in the caller.

usage as a module:
    from mdesc_gen import MDBuilder
    md = MDBuilder()
    md.node("platform")
    md.prop_val("max-cpus", 1)
    md.end_node()
    blob = md.finish()   # bytes

usage as a tool: python3 mdesc_gen.py --selftest
"""

import struct
import sys

MD_LIST_END  = 0x00
MD_NODE      = 0x4E
MD_NODE_END  = 0x45
MD_NOOP      = 0x20
MD_PROP_ARC  = 0x61
MD_PROP_VAL  = 0x76
MD_PROP_STR  = 0x73
MD_PROP_DATA = 0x64

MDESC_VERSION = 1   # transport version; kernel performs no version check


class MDBuilder:
    def __init__(self):
        self.elems = []        # list of (tag, name, val) or (tag, name, (len, dataoff))
        self.names = bytearray()
        self.name_off = {}
        self.data = bytearray()
        self.node_elem_indices = []   # element index of each MD_NODE
        self._open_node = None

    def _name(self, s):
        if s not in self.name_off:
            self.name_off[s] = len(self.names)
            self.names += s.encode() + b"\x00"
        return self.name_off[s]

    def node(self, name):
        assert self._open_node is None, "node still open: %s" % self._open_node
        self._open_node = name
        self.node_elem_indices.append(len(self.elems))
        # val fixed up in finish() to chain to the next node
        self.elems.append((MD_NODE, name, 0))

    def end_node(self):
        assert self._open_node is not None
        self.elems.append((MD_NODE_END, "", 0))
        self._open_node = None

    def prop_val(self, name, val):
        assert self._open_node is not None
        self.elems.append((MD_PROP_VAL, name, val))

    def prop_str(self, name, s):
        assert self._open_node is not None
        off = len(self.data)
        b = s.encode()
        self.data += b
        self.elems.append((MD_PROP_STR, name, (len(b), off)))

    def prop_data(self, name, b):
        assert self._open_node is not None
        off = len(self.data)
        self.data += bytes(b)
        self.elems.append((MD_PROP_DATA, name, (len(b), off)))

    def arc(self, direction, target_node_index):
        """direction: 'fwd' or 'back'; target is the node ordinal
        (0-based order of md.node() calls), fixed up in finish()."""
        assert self._open_node is not None
        assert direction in ("fwd", "back")
        self.elems.append((MD_PROP_ARC, direction, ("node", target_node_index)))

    def finish(self):
        assert self._open_node is None
        elems = list(self.elems)

        # fix up NODE chains: val = element index of next MD_NODE,
        # last one = total element count (the list terminator is NOT
        # part of the node block, it is appended after)
        nnodes = len(self.node_elem_indices)
        for i, eidx in enumerate(self.node_elem_indices):
            if i + 1 < nnodes:
                nxt = self.node_elem_indices[i + 1]
            else:
                nxt = len(elems)          # one past the last element
            tag, name, _ = elems[eidx]
            elems[eidx] = (tag, name, nxt)

        # fix up arc targets: node ordinal -> element index
        for i, (tag, name, val) in enumerate(elems):
            if tag == MD_PROP_ARC and isinstance(val, tuple):
                elems[i] = (tag, name, self.node_elem_indices[val[1]])

        # serialize node block
        nodeblk = bytearray()
        for tag, name, val in elems:
            noff = self._name(name) if name else 0
            nlen = len(name) & 0xFF
            if tag in (MD_PROP_STR, MD_PROP_DATA):
                dlen, doff = val
                nodeblk += struct.pack(">BBHI II", tag, nlen, 0, noff, dlen, doff)
            else:
                nodeblk += struct.pack(">BBHI Q", tag, nlen, 0, noff, val & 0xFFFFFFFFFFFFFFFF)
        # list terminator element
        nodeblk += struct.pack(">BBHI Q", MD_LIST_END, 0, 0, 0, 0)

        # pad blocks to 16 bytes for cleanliness (not required by parser)
        while len(self.names) % 16:
            self.names += b"\x00"
        while len(self.data) % 16:
            self.data += b"\x00"

        hdr = struct.pack(">IIII", MDESC_VERSION, len(nodeblk), len(self.names), len(self.data))
        return bytes(hdr + nodeblk + self.names + self.data)


def selftest():
    """structural selftest: re-parse with the kernel's rules and verify
    the invariants the kernel walker depends on."""
    md = MDBuilder()
    md.node("platform")
    md.prop_str("name", "t1-osplat")
    md.prop_val("max-cpus", 1)
    md.end_node()
    md.node("cpus")
    md.end_node()
    md.node("cpu")
    md.prop_val("id", 0)
    md.end_node()
    blob = md.finish()

    # re-parse: header
    version, node_sz, name_sz, data_sz = struct.unpack(">IIII", blob[:16])
    assert version == MDESC_VERSION
    assert len(blob) == 16 + node_sz + name_sz + data_sz

    # node block walk: element 0 must be MD_NODE (kernel starts at 0)
    ep = blob[16:16 + node_sz]
    nelem = node_sz // 16
    def elem(i):
        tag, nlen, resv, noff = struct.unpack(">BBHI", ep[i*16:i*16+8])
        val = struct.unpack(">Q", ep[i*16+8:i*16+16])[0]
        return tag, nlen, noff, val
    names = blob[16 + node_sz:16 + node_sz + name_sz]
    def name_at(off):
        return names[off:names.index(b"\x00", off)].decode()

    tag0, _, _, v0 = elem(0)
    assert tag0 == MD_NODE, "first element must be a node"
    assert name_at(elem(0)[2]) == "platform"
    # chain: node's val points at the next MD_NODE element
    idx = 0
    seen = []
    while idx < nelem - 1:   # minus list terminator
        tag, nlen, noff, val = elem(idx)
        assert tag == MD_NODE
        seen.append((name_at(noff), idx, val))
        idx = val
        if val >= nelem:
            break
    assert len(seen) == 3, seen
    assert seen[-1][2] == nelem - 1, "last node val must be one-past-end (before terminator)"
    # props parse inside nodes
    print("mdesc_gen selftest PASS: %d nodes, blob %d bytes" % (len(seen), len(blob)))
    return True


if __name__ == "__main__":
    if "--selftest" in sys.argv:
        sys.exit(0 if selftest() else 1)
    print("usage: mdesc_gen.py --selftest  (module for the platform description generator)", file=sys.stderr)
    sys.exit(2)
