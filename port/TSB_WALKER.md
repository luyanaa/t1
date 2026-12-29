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

* Software-programmed TSB descriptor (`cfg_we/cfg_ready`): base
  PA[39:4] (16-byte units), a `TSB_IDX_W`-bit entry mask (`entries-1`,
  power of two), and page-size code `cfg_pgsz[2:0]`.  The descriptor is
  latched only when the walker is idle and no miss request is offered
  (`cfg_ready = idle && !req_valid`); writes while a walk is outstanding
  are ignored.  `cfg_pgsz` uses the T1 page-size subset encoding:
  `000` = 8 KiB (shift 13), `001` = 64 KiB (shift 16), `011` = 4 MiB
  (shift 22), `101` = 256 MiB (shift 28); other encodings default to
  8 KiB index selection.
* Miss request (`req_valid/req_ready`): VA[47:0], context[12:0],
  PID[2:0] and real bit.  `req_ready` is deasserted while `cfg_we` is
  asserted so descriptor updates and requests never race
  (single-outstanding mode).
* Page-size-aware hash/index from the descriptor: low `TSB_IDX_W` bits
  of `va[page_shift+TSB_IDX_W-1:page_shift] ^ req_ctxt[TSB_IDX_W-1:0]`,
  masked by the descriptor mask, where `page_shift` comes from the
  descriptor's `cfg_pgsz` (never inferred from the miss VA).  The memory
  address is `cfg_base16 + index` in 16-byte units.  Starting the index
  at the page shift keeps every VA within one large page on the same
  TSB slot; tag matching still uses the TTE V27/V21/V15 fields so a
  64 KiB/4 MiB/256 MiB TTE ignores the corresponding in-page VA fields.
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
  all supported descriptor page sizes (configured via `cfg_we/cfg_ready`,
  250 per page size) and hit/mismatched TTE cases (invalid tag, PID,
  real, context, each enabled VA field) with random memory latency and
  response backpressure.  Explicit same-64KiB-page, same-4MiB-page and
  same-256MiB-page probes with different in-page VA offsets verify that
  all VAs of one large page select the same TSB slot and hit the same
  TTE under the configured descriptor.  The reference lookup is an
  independent field-by-field decoder of the `lsu.h` STLB tag layout.  It
  checks the exact memory address, tag/data echo, hit result, and output
  stability under stalls.
* `port/formal/t1_tsb_walker_formal.v` + `t1_tsb_walker.sby`: SymbiYosys
  BMC (depth 8) proves from the external ports and shadow descriptor
  registers that accepted `cfg_we/cfg_ready` updates program the TSB
  descriptor only while idle, request acceptance produces the exact
  expected descriptor-page-size-aware memory address (including base and
  mask), the address is held until grant, memory wait/responses
  transition only as specified, the result tag/data/hit are captured
  from the response and reference match function, and response/request
  outputs obey valid/ready backpressure.
* Commands: `make -C port tsb-walker-unit` and
  `make -C port tsb-walker-formal` (the latter invokes `/opt/oss-cad-suite/bin/sby`).

## Honest limits / follow-ups

* One direct-mapped 16-byte probe per request; no multi-level page walk,
  multi-TSB select, split-mode retry, or TSB cache.  Software still owns
  TTE replacement and TLB fill.
* The block is not integrated into the `tlu`/`lsu` miss path; a future
  integration still needs: I-TLB/D-TLB/thread miss arbitration; PCX/L2
  memory request port for TTE coherency; permission/trap fallback;
  demap/context-change invalidation of in-flight refills; memory-error
  and trap fallback; per-thread outstanding state if SMT concurrency is
  enabled; and TSB base/size/page-size wiring from the existing software
  TSB/context-config CSRs (`tlu_ctxt_cfg_w2`, TSB base/size registers).
  The first integration target remains a single outstanding walk driven
  by a software-configured TSB descriptor, with unsupported or missed
  cases falling back to the existing software trap path.
* The hash/index formula is a documented local ABI for this standalone
  test harness (now page-size aware), not a claim about Sun's hardware
  TSB hash.  Unsupported `cfg_pgsz` values default to 8 KiB selection;
  software must program a valid T1 page-size code in the TSB descriptor
  and align the TSB base per the selected page size.
* Formal covers protocol/safety and match equivalence at the module
  boundary; end-to-end architectural translation equivalence remains
  with the existing MMU diag suite and future integration tests.
