# Hardware TSB TLB walker and first TLU miss-path integration

`port/rtl/t1_tsb_walker.v` is a synthesizable single-probe TSB walker.
The first integration step adds `port/rtl/t1_tsb_tlu_bridge.v`,
`port/rtl/t1_tsb_tlu_unit.v`, a real PCX/L2 TTE requester
(`port/rtl/t1_tsb_pcx_requester.v`), an SoC L2 target/arbiter
(`port/rtl/t1_tsb_l2_target.v`, `port/rtl/t1_sctag_arb.v`), and the
core-level DTLB/ITLB fill and T1 software-TTE parsing.

## TSB/RAM ABI (T1 software TTE format)

The walker now reads T1 sun4r software TTE entries from the TSB, matching
the format used by the original fast TLB miss handlers, and converts a
hit to the STLB hardware tag/data pair written into the hardware TLB.

* Software-programmed TSB descriptor (`cfg_we/cfg_ready`): base
  `PA[39:4]` (16-byte units), a `TSB_IDX_W`-bit entry mask (`entries-1`, a
  power of two minus one), and `cfg_pgsz[2:0]`.  The descriptor is latched
  only while idle and no request is offered (`cfg_ready = idle &&
  !req_valid`); writes during a walk are ignored.  `cfg_pgsz` uses the
  T1 page-size subset encoding: `000` = 8 KiB (shift 13), `001` = 64 KiB
  (shift 16), `011` = 4 MiB (shift 22), `101` = 256 MiB (shift 28).
  Reserved encodings (`010`, `100`, `110`, `111`) are rejected by
  `t1_tsb_tlu_bridge` as unsupported (`desc_supported=0`), causing the TLU
  unit to try ps1 and then fall back to the software trap path rather than
  silently indexing as 8 KiB.
* Index (T1 TSB pointer formula): low `TSB_IDX_W` bits of
  `va[page_shift + TSB_IDX_W - 1 : page_shift]`, masked by the descriptor
  mask.  The descriptor page size fixes the shift and is never inferred
  from the miss VA.  The context is matched in the TTE tag, not XORed
  into the index.  The 16-byte TTE address is `cfg_base16 + index`.
* Miss request (`req_valid/req_ready`): VA[47:0], context[12:0],
  PID[2:0], and real bit.  `req_ready` is deasserted while `cfg_we` is
  asserted so descriptor updates and requests never race.
* Memory entry (16-byte TTE, big-endian 8-byte words):
  * `mem_tag[63:0]` = software TTE tag: `[63:48]` canonical sign extension
    of VA[47], `[47:13]` VA[47:13], `[12:0]` context.
  * `mem_data[63:0]` = sun4r software TTE data: `[63]` V, `[62:61]`
    size[1:0], `[48]` size[2], `[60]` NFO, `[59]` IE, `[39:13]` PA,
    `[6]` L, `[5]` CP, `[4]` CV, `[3]` E, `[2]` P, `[1]` W.
* Hit rules follow the T1 fast-miss handler: TTE data V=1, supported page
  size (8K/64K/4M/256M), context match, canonical tag upper bits, and
  page-size-aware VA tag comparison (8K `[47:13]`, 64K `[47:16]`, 4M
  `[47:22]`, 256M `[47:28]`).
* Result (`rsp_valid/rsp_ready`): `rsp_hit`, plus `rsp_tte_tag[58:0]`
  and `rsp_tte_data[42:0]` in the hardware STLB layout (including tag/data
  parity bits) ready for an indexed TLB write.  PID/R come from the miss
  request state exactly as `tlu_mmu_dp` builds the STLB tag from the
  current PID/R state; TSB tag matching follows the software TTE format.

## TLU integration (first single-outstanding stage)

`port/rtl/t1_tsb_tlu_unit.v` is instantiated inside `sparc.v` (enabled by
the `TSB_HW_EN` parameter, default 0) and wired to the real core paths:

* Software TSB/context registers: the TLU MRA write port
  (`mra_wr_vld/mra_wr_ptr/mra_byte_wen/mra_wdata`) is snooped into a
  shadow table of 16 entries indexed by `{thread, zero/nonzero context,
  I/D}` storing ps0 TSB, ps1 TSB, and the 6-bit context-config page-size
  pair.  This reads exactly the software-programmed values without
  disturbing the shared MRA read port.  The unit feeds the shadowed
  descriptor to `t1_tsb_tlu_bridge.v`; ps0 is tried first and ps1 second,
  sequentially in single-outstanding mode.  Split TSB descriptors, missing
  descriptors, and TSB sizes larger than `TSB_IDX_W=9` complete as
  fallback.
* Miss capture: D-side `lsu_tlu_dmmu_miss_g` with full miss VA (E-stage
  VA pipelined to G), delayed M-context, per-thread PID, real bit and
  thread id; I-side `ifu_tlu_immu_miss_m` with `ifu_tlu_pc_m` VA, selected
  primary context, PID, real bit and thread id.  One miss is outstanding at
  a time; if D and I miss together D has priority and the other falls back
  to the software trap path.
* TTE fetch/requester: the bridge memory interface drives
  `t1_tsb_pcx_requester.v` (one real PCX LOAD packet in PQ/PA cycles)
  -> `t1_tsb_l2_target.v` (CPX RET_LOAD response) -> the SoC channel-0 L2
  sctag path through `t1_sctag_arb.v` using FBID 1 while IOB keeps FBID 0.
  The target returns the requested 16-byte chunk from the four-beat
  64-byte line read and zeroes on uncorrectable error so the walker misses
  and falls back.
* TLB fill (R46): a walker hit writes the STLB tag/data pair into the
  real DTLB (`lsu.v` `bw_r_tlb dtlb`) or ITLB (`sparc_ifu.v` `bw_r_tlb
  itlb`) through a dedicated `hw_fill_vld/va/tte_tag/tte_data` sideband
  on the TLB core.  Victim selection is performed inside each TLB core
  using T1 replacement semantics: effective `used = (used | locked) &
  valid`, lowest unused-entry priority, locked entries preserved, all-used
  fallback to the T1 encoder's last entry, and independent D/I state.
  The FPGA TLB model applies the same rules at its `FPGA_SYN_16TLB` trim.
  Fill writes also perform page-size/context/real/PID-aware overlap
  auto-demap; an overlapping valid entry is updated in place so duplicate
  or overlapping probes cannot create a multi-hit entry.  Software TLB
  writes/demaps have priority and `fill_ready` is gated by software TLB
  busy, scan hold, tri-state disable and core reset.  Concurrent CAM
  lookups keep pre-fill hit/data (old-data collision rule); the fill is
  visible to the next lookup.  The old rotating indexed fill slot and
  tag/data hold muxes are removed.
* Demap/context-change cancellation (R46): `t1_tsb_tlu_unit` maintains
  per-thread, per-side 8-bit MMU epochs (`epoch_d/epoch_i`) bumped by
  per-thread primary/secondary context writes, descriptor MRA writes for
  that thread/side, and core-side demap/invalidate/software-TLB events.
  A walk captures its owner epoch at miss capture; any epoch mismatch or
  same-cycle event cancels the attempt.  U_DESC aborts before issuing a
  memory request; U_RESP drains the accepted response before returning
  idle without filling; U_FILL combinationally suppresses `fill_vld` and
  reports fallback when canceled.  Cancellation counts as fallback
  (`last_fallback`/fallback count) and sets status bit 5 `last_cancel`.
* Clocking / pipeline details required by the real core:
  * The core clusters run on `rclk`, which the cluster header models as
    `gclk` delayed by 10 ps.  `t1_tsb_pcx_requester` therefore keeps its
    `mem_gnt` asserted through the `S_PQ` cycle (not only the accepting
    `gclk` edge); otherwise the walker's `rclk` edge samples after
    `mem_gnt` deasserts and the walker loses the grant.
  * `t1_sctag_arb` aligns the TSB target's valid/chunk stream with the
    `t1_l2mem_axi_ch` fill architecture: `data_vld_r0`/`chunk_id_r0` are
    emitted at stage r0 while data/ECC arrive at r2 three cycles later.
    The arbiter delays the TSB valid/chunk by the same three cycles and
    also pipelines the source FBID so r2 ECC flags are attributed to the
    correct client (IOB already pipelines its own copy internally).
    The arbiter is instantiated only under `TSB_HW_EN != 0`; with
    `TSB_HW_EN=0` `t1_soc_top.v` keeps the original direct IOB ->
    channel-0 sctag wiring with constant FBID 0 so the board image does
    not pay for the variable-FBID L2 read slot.
  * `bw_r_tlb` captures `wr_vld`/index at the rising edge but writes the
    tag/data RAMs at the following falling edge using the live tag/data
    inputs.  The LSU/IFU fill muxes hold the fill tag/data selection one
    extra cycle after `fill_eff` so the negedge write sees the walker
    result rather than the stale TLU software tag/data.
  * The SoC simulation defines `RTL_ANY_POR_INIT` for the translation-on
    core test (`soc-tsb-hw`): `dff_s_por0` flops (`true_hpstate`,
    trap/PC state, etc.) otherwise start at X in Icarus, poisoning the
    first translated accesses.  This models the FPGA/POR value 0; it does
    not change synthesizable RTL.
  * `t1_tsb_tlu_unit` is reset by the core-wide `spc_grst_l` (POR and
    functional cluster reset) so its MRA descriptor shadow clears with
    the software TSB/context registers on a functional/hot reset.
  * Round-47 real-core bring-up exposed a `t1_iob` PCX-valid bug: the
    core LSU sends a killed speculative L2-bank probe with `PCX_VLD=0`
    in addition to the real I/O-lane request for non-cacheable/RED
    loads.  `t1_iob` originally ignored `PCX_VLD`, so it dispatched and
    answered the speculative probe too, producing an extra CPX LOAD
    response that could shift into the next back-to-back load response.
    `t1_iob` now captures `PCX_VLD`, retains invalid entries in order
    for grant/credit return, and drops them without dispatch or CPX
    response (encoded in the existing hold-buffer atom flags, so no new
    hold-buffer state flops are added).
* TTE target transaction isolation: `t1_tsb_l2_target.v` clears its
  per-transaction ECC state (`mecc_r`, `secc_r`, `beats`, line buffer) when
  a new PCX LOAD is accepted.  A UE on one probe therefore cannot poison a
  later clean probe; CE flags similarly do not carry over.  The requester
  zeroes the TTE words only on the UE bit of the current response.
* Descriptor eligibility and split handshake: `t1_tsb_tlu_unit.v` computes
  `desc_eligible = ps_valid && cfg_valid && !cur_split &&
  br_desc_supported` and uses it both for `br_req_valid` and the U_DESC
  transition.  A split/missing/unsupported descriptor cannot be accepted by
  the walker while the unit skips it; the testbench asserts every walker
  request acceptance lands in U_RESP.
* Per-thread completion/ownership status (R47): the read-only status
  MMIO at `0xfff0025000` is widened to seven 32-bit words (word index
  `rd_addr[5:3]`, still compatible with the original word 0):
  * word 0: original low bits (`busy,last_hit,last_fallback,last_side,
    last_desc_ok`, plus bit 5 `last_cancel`), bits [7:6]=0, and global
    8-bit `hit_count/fallback_count/miss_count` at [15:8]/[23:16]/[31:24].
  * word 1: global ownership/current attempt: `[0]` busy, `[2:1]`
    owner_tid, `[3]` owner_side, `[4]` cancel pending, `[7:5]` last_ps
    (`0=none,1=ps0,2=ps1`), `[11:8]` active-owner one-hot, `[15:12]`
    last-owner one-hot.
  * word 2: per-thread flags, one byte per tid (t0=[7:0], t1=[15:8],
    t2=[23:16], t3=[31:24]): `[0]` last_hit, `[1]` last_fallback,
    `[2]` last_cancel, `[3]` last_desc_ok, `[4]` last side (0 D /1 I),
    `[5]` currently busy owner, `[6]` completion toggle (flips on each
    walk completion for that thread), `[7]` thread has captured a miss.
  * words 3..6: per-thread 8-bit counters (8 bits per tid) for misses,
    hardware hits, fallbacks (including cancel), and cancellations.
  Only one global walk is outstanding; ownership word 1 and each thread's
  busy/toggle flags let handlers identify whether completion belongs to
  their thread while preserving the software-trap fallback path.
* Software trap compatibility / fallback: this stage does not suppress
  or replace the T1 trap entry.  The hardware walker runs on the real
  miss and fills the TLB on a hit; the normal software trap handler runs
  and can poll the read-only status MMIO register (`0xfff0025000` word 0,
  bits: busy, last_hit, last_fallback, last_side, last_desc_ok, plus
  miss/hit/fallback counters) and `retry`.  If the hardware unit flags
  fallback (miss, unsupported size, split, unprogrammed descriptor), the
  software handler performs the original T1 TSB/software walk and indexed
  TLB fill, unchanged.  Trap suppression/hardware auto-retry is explicitly
  left for a later integration stage.

## Verification

* `tb_tsb_walker.v` (`make -C port tsb-walker-unit`): 1000 random
  T1 software-TTE probes across 8K/64K/4M/256M descriptor page sizes,
  hit/miss mutations, stable response under stalls, exact STLB tag/data
  reference comparison, large-page offset probes, and descriptor-write
  deferral while busy.
* `tb_tsb_tlu_bridge.v` (`make -C port tsb-tlu-bridge-unit`): TLU
  context-config/TSB base-size descriptor muxing, single-outstanding walk,
  descriptor switching while busy, exact generated TSB address and STLB
  response, unsupported-size fallback gating, and unsupported descriptor
  page-size (512K=010) rejection/recovery.
* `tb_tsb_pcx.v` (`make -C port tsb-pcx-unit`): PCX/L2/CPX TTE flow plus
  consecutive-transaction ECC isolation: UE followed by clean returns
  normal data, CE does not leak a CE flag, and an RRESP-error beat does not
  poison the next request.
* `tb_tsb_tlu_unit.v` (`make -C port tsb-tlu-unit-unit`): MRA write snoop
  shadowing, D and I miss capture, descriptor-to-bridge wiring, TTE memory
  handshake, fill/status handshake, split-ps0 -> ps1 selection, unsupported
  page-size fallback with no memory request, a walker-request/U_RESP
  assertion, per-thread status words 1..6 (owner/flags/counters after
  hit, ps1, I-side, and cancel), and R46 per-thread epoch cancellation:
  U_DESC demap cancel, other-thread/I-side event isolation, same-thread
  U_RESP context cancel with response drain, descriptor MRA rewrite cancel
  plus recovery, and same-cycle U_FILL context cancel with `fill_ready`
  high.
* `tb_tsb_tlb_fill.v` (`make -C port tsb-tlb-fill-unit` and
  `tsb-tlb-fill-fpga-unit`): direct `bw_r_tlb` test in both behavioral
  64-entry and FPGA `FPGA_SYN_16TLB` 16-entry trim builds covering T1
  replacement order, all-used fallback, locked-entry survival, unused-bit
  sweep, separate D/I instances, duplicate/overlap in-place update,
  software-write priority, and concurrent CAM lookup old-data/fill-visible
  semantics.
* `tb_iob_xport.v` (`make -C port soc-xport`): directed PCX/CPX transport
  test with two trailing `PCX_VLD=0` killed-probe requests; both must be
  granted/credit-returned in order with no dispatch, drop counter or CPX
  completion (`drop-only=2`), while all 240 normal requests complete.
* `port/diag/soc_tsb_core.s` + `make -C port soc-tsb-core`: real-core
  single-thread R47 diag (`SOC_DIAG_TSB_R47` generic handlers) covering
  DTLB 8K hardware fill/retry, ITLB 8K fill (VA `0x04450000` aliasing
  the Boot ROM text page via PA `0xfff0008000`), PS1-only split
  descriptor, nonzero context (`ctx=1`), W=0 permission trap (`tt 0x6c`),
  64K and 4M large pages across intra-page offsets, unsupported 512K TTE
  fallback followed by software fill, and final per-thread status words
  (`word0=0x08010714`, word1=`0x00001040`, word2=`0x0000008a`, per-thread
  counters miss=8/hit=7/fallback=1/cancel=0; D traps=7, I trap=1,
  permission trap=1).  The diag enables the I-cache (`LSU CR=0xd`, D$
  off) for tractable simulation runtime; `soc-tsb-core` prints
  `TB: status cyc=28647 tid=0 word=1` and
  `SOC DIAG PASS status cyc=28748 word=1`.
* `port/diag/soc_tsb_smp.s` + `make -C port soc-tsb-smp`: real-core
  4-thread SMP R47 diag with per-thread primary contexts 1..4,
  per-thread identity TLBs and D nzctxt TSB descriptors, `THREAD_CTL`
  reset of threads 1..3, a sequential miss/hit phase with status word1
  owner/last-ps checks (`0x1020/0x2022/0x4024/0x8026`), and a concurrent
  4-thread miss phase serialized through the single global hardware
  walker with per-thread trap handlers retrying until their fill
  completes.  Final status checks require word0=`0x08000812`,
  word1 owner invariant, word2=`0x89898989`, per-thread counters
  miss=hit=`0x02020202`, no fallback/cancel, and >=2 D traps per thread;
  `TB: status cyc=49786 tid=0 word=1` and
  `SOC DIAG PASS status cyc=49887 word=1`.
* `tb_tsb_ps1_ecc.v` (`make -C port tsb-ps1-ecc-unit`): full chain
  `t1_tsb_tlu_unit -> t1_tsb_tlu_bridge/walker -> t1_tsb_pcx_requester ->
  t1_tsb_l2_target`; ps0 returns UE, requester zeroes it, walker misses,
  ps1 returns a clean TTE and fills the DTLB with the expected STLB
  tag/data and status counts.
* `port/formal/t1_tsb_walker_formal.v` + `t1_tsb_walker.sby`
  (`make -C port tsb-walker-formal`): SymbiYosys BMC depth 8 proves
  descriptor gating, T1 index/address generation, protocol transitions,
  request/response backpressure, and STLB tag/data conversion.
* `port/diag/soc_tsb_hw.s` + `make -C port soc-tsb-hw`: real `sparc` core
  SoC integration diag with `TSB_HW_EN=1`: programs TSB descriptors via
  ASI 0x31/0x33, preloads a T1 TTE in DRAM, triggers a real DTLB miss,
  hardware walks/fills the DTLB, handler polls status and retries, checks
  data and no second trap; then exercises a TTE miss with software-trap
  fallback and indexed software fill.  The diag verifies the exact status
  words `0x01000112` (phase 1: one miss, hardware hit, descriptor ok) and
  `0x02010114` (phase 2: second miss, software fallback, one hardware
  hit) and the two DMMU trap counts.  `make -C port soc-tsb-hw` passes in
  7414 cycles (`SOC DIAG PASS`) with dumps `3000=0x01000112`,
  `3008=0x02010114`, `3010=2`, `3018=1` (status monitor at cycle 7311,
  final PASS at 7412 after the R47 PCX_VLD fix); the same result was
  verified with `SMT=1` and with `SMT=1 MEM_IMPL=fpga` in R46 (see
  `DIAG_STATUS.md`).

## Honest limits / next steps

* First integration is single-outstanding and preserves the software trap
  handler as the authoritative trap path; it does not yet suppress traps
  or auto-retry.  The status MMIO register gives handlers an explicit
  hardware-done/fallback handshake for this stage.
* TSB size is limited to `TSB_IDX_W=9` (512 entries, `tsb_size=0`);
  larger TSB sizes, split TSBs, or a `cfg_pgsz` outside the T1 subset fall
  back to software.  ps0/ps1 selection is sequential rather than based on
  the unknown page size; TTE data page size still governs tag comparison.
* Hardware fill now uses the TLB core's T1 used/locked replacement
  semantics with atomic overlap auto-demap and per-thread epoch
  cancellation.  The all-locked case inherits the existing T1 core
  last-entry fallback (no separate all-locked hardware exception).  The
  TSB unit remains single-outstanding; software trap suppression/auto-
  retry is still left for a later stage.
* The PCX requester uses real PCX LOAD / CPX RET_LOAD packet formats and
  the real L2/sctag path (FBID 1) but currently uses bank 0 and a dedicated
  SoC target/arbiter rather than sharing the core's PCX queue/CPX response
  mux.  Per-thread completion/ownership status and a 4-thread concurrent
  SMP diagnostic are implemented (R47), but there is still only one global
  outstanding hardware walk; other threads' traps poll/retry until they
  win the walker, and multiple simultaneous hardware walks remain open.
* Board FPGA configuration defaults `TSB_HW_EN=0`; the latest Gowin
  synthesis/P&R/bitstream built with `TSB_HW_EN=0`, but that run's
  placed-routed `core_clk` timing warning degraded to 15.13 MHz at the
  25 MHz constraint (vs R45 34.46 MHz PASS) after the small R46/R47
  netlist delta; board timing/placement preservation needs follow-up and
  is not claimed.  The board bitstream was not revalidated with TSB
  enabled in this round.  Physical-board, DDR/L2 PHY and payload-loader
  validation remain hardware-dependent P0 work.
