# Standalone hardware TSB TLB walker (independent T2 track)

`port/rtl/t1_tsb_walker.v` is a new independent, synthesizable block that
performs one direct-mapped TSB probe for a missing TLB translation and
returns the exact T1 STLB tag/data pair for an indexed TLB write.  It is
deliberately **not** connected to the core TLU in this milestone: the
software trap handlers and architectural MMU behavior in
`design/sys/iop/sparc/tlu/` remain unchanged.  The block is verified
against an independent reference MMU model and formal protocol
properties.

## Interface and TSB ABI

* Request (`req_valid/req_ready`): VA[47:0], context[12:0], PID[2:0],
  real bit, TSB base PA[39:4] (16-byte units), and a
  `TSB_IDX_W`-bit entry mask (`entries-1`, power of two).
* Hash/index for this standalone ABI: low `TSB_IDX_W` bits of
  `req_va[12+TSB_IDX_W:13] ^ req_ctxt[TSB_IDX_W-1:0]`, masked by
  `req_tsb_mask`.  The memory address is `req_tsb_base16 + index` in
  16-byte units.
* Memory read interface: level `mem_req` with stable `mem_addr16` until
  `mem_gnt`, then a one-cycle `mem_rvalid` returning 64-bit `mem_tag`
  and `mem_data`.  The TTE is `mem_tag[58:0]` in T1 STLB_TAG layout and
  `mem_data[42:0]` in T1 STLB_DATA layout (upper bits ignored).
* Result (`rsp_valid/rsp_ready`): `rsp_hit`, `rsp_tte_tag[58:0]`,
  `rsp_tte_data[42:0]`, held stable until `rsp_ready`.  A hit requires
  STLB_TAG_V (tag bit 26) and the exact T1 per-field tag match:
  PID, R/real, VA[47:28], optional VA[27:22]/[21:16]/[15:13] via their
  V bits, and context when not real.

## Verification

* `tb_tsb_walker.v` (reference-MMU diff): 1000 random requests across
  hit and deliberately mismatched TTE cases (invalid tag, PID, real,
  context, each VA field) with random memory latency and response
  backpressure.  The reference lookup is an independent field-by-field
  decoder of the `lsu.h` STLB tag layout.  It checks the memory address
  range, tag/data echo, hit result, and output stability under stalls.
* `port/formal/t1_tsb_walker_formal.v` + `t1_tsb_walker.sby`: SymbiYosys
  BMC (depth 8) proves from the external ports that request acceptance
  produces the exact expected memory address, the address is held until
  grant, memory wait/responses transition only as specified, the result
  tag/data/hit are captured from the response and reference match
  function, and response/request outputs obey valid/ready backpressure.
* Commands: `make -C port tsb-walker-unit` and
  `make -C port tsb-walker-formal` (the latter invokes `/opt/oss-cad-suite/bin/sby`).

## Honest limits / follow-ups

* One direct-mapped 16-byte probe per request; no multi-level page walk,
  multi-TSB select, split-mode retry, or TSB cache.  Software still owns
  TTE replacement and TLB fill.
* The block is not integrated into the `tlu`/`lsu` miss path; a future
  integration needs a real memory requester (AXI/PCX), permission/trap
  arbitration with the TLU, and TSB pointer/size register wiring.
* The hash/index formula is a documented local ABI for this standalone
  test harness, not a claim about Sun's hardware TSB hash.
* Formal covers protocol/safety and match equivalence at the module
  boundary; end-to-end architectural translation equivalence remains
  with the existing MMU diag suite and future integration tests.
