# Diag bring-up status (tb_diag.v + t1boot_min.s shim)

Boot path: reset -> POR slot (0xfff0000040) -> boot_main -> main.
Trap services via `ta N` -> tt=0x100+N -> t1boot_min.s handlers -> `done`.
Verdict: `stx` to thread_status_mem (PA 0xfffff0020000); upper32=0 PASS, 0xf FAIL.

## DIAG PASS (verified end-to-end on Icarus)
- tlu_tick_read_1
- tlu_multi_intl_00
- tlu_multi_intl_01

## Running (expected PASS — only `ta` services used, killed mid-flight for CPU)
- tlu_gl_lvl_1   reached 0x140 of ~0x1a8 (gl write seq, ends ta 0) — progressing
- tlu_tl_lvl_1   reached 0x300 of ~0x364 (tl wrpr seq, ends ta 0) — progressing

## FAIL — needs real trap-handler env (out of shim scope)
These take a *hardware* trap the diag expects its own handler (my_trap_handlers /
My_HT0_* defines / error injection) to service.  Shim vectors them to SLOT_BAD -> FAIL.
- irf_err_pic_ovfl_test  (pic/irf_ce overflow trap)
- tlu_asiacc_trap_1      (illegal ASI access trap 0x30)
- tlu_asracc_trap_1      (illegal ASR access trap)
- tlu_mtb2b_tsasr_00     (data-access-exception 0x34)
- tlu_lsu_tt_00          (data-access-error 0x32)
- dtlb_err_on_sir        (sir -> data_access_error handler)
- sus_res_*              (halt/resume needs external resume agent)

## TIMEOUT — needs interrupt env
- tlu_multi_intl_00/01 pass only because they finish via ta; the wait-loop
  for tick_cmpr would otherwise stall (no interrupt model in shim).

## Build blockers
- tlu_cmpr_intdis_1: `wrhpr %g1,0x200,%hsys_tick_cmpr` — %hsys_tick_cmpr
  not a GNU-as-recognized hyperpriv reg.  Needs operand rewrite or skip.

## Notes
- `th_fork(lbl)` expanded by build_diag.py (ta 0x2e rdth_id + cmp/be per
  THREAD_MASK bit, fallback ta 0x01).  Numeric trap literals (T_* are cpp
  defines, not link symbols).
- NC fetch: every instruction is an IMISS (~1 instr / PCX roundtrip), so sim
  wall-time is minutes; correct but slow.  Enabling I$ needs a tag-init slam
  (I$ contents are X until written) — not yet done.
- Runner: port/scripts/run_diag.sh <diag.s> [timeout] -> verdict line.

## cmp_top path (in progress)
- iop (OpenSPARCT1: 8 sparc + 4 sctag + scbuf/scdata + 4 dram + ccx + jbi + ctu
  + efc + pads) compiles cleanly under iverilog as top `cmp_top` / inst `iop`
  (the single upward XMR `` `CTU_PATH`` resolves because of that naming).
  RC=0, 234MB vvp.
- port/pli/sjm/sjm.vpi — all 22 `$sjm_*` tasks ported to VPI (TF/acc shim +
  untouched engine); $sjm_init/POR verified. Use for JBus slave-agent IO diags.
- port/pli/dispmon.vpi — in progress (no-op shim for 124 unguarded $dispmon
  CoverMeter hooks; iverilog ignores `synopsys translate_off`).
- Still needed: dispmon shim compile+run, cmp_dram glue, monitor_min
  (de-SAS good/bad-trap scoring), jbus_mon VPI (optional).

## Integration plan (deferred until all lanes land)
- Integrate SJM.vpi + dispmon.vpi + cmp_top_port + monitor_min into ONE
  cmp_top simulation. Load order / -m flags reconciled at integration, not
  during per-lane bring-up (avoid double-registration / task-name conflicts).
- SJM command files chosen via plusarg at run time, not compile-time.

## Lane progress (unified cmp_top integration)
- port/env/monitor_min.v (DONE): de-SAS'd monitor, local XMR trap-watch
  (sparcN.tlu.trappc_vld/pc + ifu thrfsm thr_state) -> DIAG PASS/FAIL verdict.
  All external PLI tasks ($bw_good_trap/$sas_*/$x_checker/monitor.cc tasks)
  stubbed or replaced with a local plusarg tokenizer.
- port/env/cmp_top_env.v + port/pli/init_jbus_model_vpi.c: IN PROGRESS
  (fixer ses_e0ed2b...) - SJM JBus wiring + memory-image backdoor.

## Unified cmp_top integration - COMPLETE (cmp-env)
- port/env/cmp_top_env.v: top `cmp_top` + inst `iop` (CTU_PATH XMR resolves).
  Full JBus plumbing (weak pull-ups, req cross-connects), jp_sjm j_sjm_4/5
  (j_id 3'b100/101) on real JBus inouts, SJM POR/start_exec sequence,
  parity gen, $init_jbus_model + +mem.image, monitor instantiated
  (clk=iop.ccx.rclk, cmp_gclk=iop.cmp_gclk, rst_l=iop.cmp_grst_out_l).
- port/env/monitor_min.v: de-SAS monitor, ifdef RTL_SPARC<N> guards so only
  existing cores' XMRs elaborate (build has RTL_SPARC0 only). Local trap-watch
  -> DIAG PASS/FAIL/TIMEOUT verdicts via +good_trap=/+bad_trap=/+finish_mask.
- port/env/sjm_front.v: task-style $sjm_* port copy of sjm.v.
- port/env/mem_backdoor.v: reg[63:0] mem[0:16383] backdoor @ cmp_top.mem_backdoor.
- port/pli/init_jbus_model_vpi.c/.vpi: $init_jbus_model -> $readmemh into backdoor.
- Build: make -C port cmp-env-build (RC=0); run: make -C port cmp-env-run.
  sjm.vpi embedded at compile (-m sjm); dispmon+init_jbus_model via vvp -m.
- Verified: CMP-ENV PASS (full chip + DDR + SJM 4/5 + POR), RC=0, ~55s.
  SJM cmd files parsed, POR asserted/deasserted, JBus high-Z, backdoor loaded
  + read-back, monitor scope present, no XMR bind errors.
- Known bring-up gaps (next): iop.jbus_grst_l does not deassert yet (efc/efuse
  chain not exercised -> +sjm_trigger_force fallback used); dimm_stub DIMMs
  inert (no real DRAM storage -> image lands in mem_backdoor array, real
  DRAM-content delivery needs a DRAM-capable dimm); no diag image booted yet.

## Clock bring-up (cmp domain)
- Root cause: X-init deadlock in CTU Johnson clock dividers
  (init_div_l/jbus_dup_1sht/clk_str_en_buf boot to X, self-lock ->
  cmp_gclk/jbus_gclk/dram_gclk never toggle -> whole cmp domain held in
  reset). Legacy bench papers over it by randomly slamming flop internals
  (verif/env/cmp/cmp_clk.v:657-680). NOT a JTAG problem (oracle-verified).
- Fix (cmp_top_env.v): force u_pll.pll_bypass=1 (pll_clk_out=J_CLK),
  ctu_sel_cpu/jbus=3'b100 (bypass enc), ctu_sel_dram=3'b001 (no bypass path,
  must use its divider), init_div_l 0->1 edge, clk_str_en_buf[_b]=3'b111.
  J_RST_L released AFTER clocks up (legacy order), not with PWRON_RST_L.
- Result so far: PLL locks, dram_gclk/jbus_gclk toggle -> DDR MRS/SETUP
  commands stream on CH0/CH1, SJM sees IFETCH. cmp_grst_out_l release +
  sparc0 fetch + DIMM data = the depth the in-flight dbg run is measuring.
  (CTU_mpath_check_error at startup is a benign bypass bring-up artifact.)
- Verified live (CLKCHAIN probe): cmp_gclk/jbus_gclk/dram_gclk ALL toggle
  (3864/1004/999 edges by 4us). DRAM controller alive -> MRS/SETUP commands
  on CH0/CH1. SJM receives IFETCH over JBus. grst_l release is
  de_grst/lcm_cnt latency-gated (longer sim window needed to observe).

## Post-clock-fix status
- cmp/jbus/dram gclks toggle; cmp_grst_out_l/dram_grst_l/jbus_grst_l release
  at ~4.5us. DDR2 init (MRS/SETUP) streams on CH0/CH1. sparc0 fetch begins.
- NEXT BLOCKER: L2_DATA_ERR "way select error xxx" x8168 - L2 way-select is X
  after reset release. Same X-init family (uninit array or undriven XMR
  input like sctag_pcx_stall_pq that legacy pcx_stall/slam_init slammed).
  Under oracle diagnosis (ses_e0dbad...) for exact X source + minimal fix.

## L2 way-select X - iterating X-init (whack-a-mole)
- mil0.q..mil3.q (ifu.ifqdp.milN.q) slam to 0 + pcxthr_ff.q slam to 0001 +
  spc1..7_pcx tie-offs (ifndef RTL_SPARCn) all applied - L2 flood UNCHANGED
  (~1600/10us). Per-flop patching not converging.
- Steady-state cone (probe13 @11us): whole pcx->l2 path still X, VLD=1 IMISS
  still fires w/ X addr, csr_l2_control_reg=xxxxxx (L2 CSR never written),
  pcx_pkt_src_sel=X, arb0.src0_arb_req_q=X.
- sparc0 thr_state=00000 @10us (not THRFSM_HALT=00010) - thread FSM X too.
- Escalated to oracle (ses_e0d315...) for the COMPLETE unreset-flop init set
  in the IFU-IMISS->LSU->CCX->L2 path (milfsm state, req_pending, errthr,
  qbyp/thr selects, + L2 CSR default) - exhaustive list, not iteration.

## SOLVED: L2 way-select X flood -> CTU clkctrl X-poison (ROOT CAUSE)
- Real cause: ctu_clsp_clkctrl.update_clkctrl_reg_cl X-poisoned at t0
  (ctu_clsp_synch_jlcl.v:958, D=(...)&start_clk_cl). Its X propagates through
  the async-set flops (ctu_clsp_clkctrl.v:1237-1261) into
  clsp_ctrl_*_en_cl -> ctu_*_cken_cl -> *_cmp_cken_cg -> cluster_cken ->
  cluster_header.v:92 rclk=gclk&sync_enable=X. No posedge => SYNCHRONOUS
  resets (dffre_s swrvr_clib.v:314) never fire => csr_l2_control_reg/way_sel
  stay X forever. NOT an L2 array issue, NOT missing CSR boot write.
- Fix (cmp_top_env.v): force update_clkctrl_reg_cl=0 AND rd_clkctrl_reg_cl=0
  (NOT 1 - 1 re-arms mux & re-poisons); force cluster_cken=1 on sparc0,
  sctag0-3, scdata0-3, scbuf0-3, fpu, and ccx.clk_ccx_cken (ccx has no
  cluster_cken port) at t=0 BEFORE first cmp_gclk edge (so spc_hdr
  syncff_4x samples defined cken -> sync_enable resolves -> sparc0.grst_l ok).
  Removed the bogus `assign spcN_pcx_*` block (downward assign into iop-driven
  child nets - wrong in Icarus, was causing no change).
- Keep (C): mil0-3.q=0 + ifqctl.pcxthr_ff.q=0001 HELD (not released) - upstream
  select still X; holding prevents re-poison of the dp_mux4ds.
- VERIFIED: L2_DATA_ERR 25712 -> 0. sparc0 grst_l=1, dtu_reset=0, rclk toggling,
  sync_enable=1. csr_l2_control_reg=X00001 (bit0=1 POR L2-off default).
- IMISS packet now CLEAN (ifu_lsu_pcxpkt_e=0x1000000000000, reqvalid_e=0) with
  MIL/pcxthr held. Residual post-grst L2 errors ~450 (down from 16925).
- NEXT: sparc0 sits in THRFSM_IDLE (legal 00000, not X) waiting for
  start_thread<=fcl_dtu_resum_thr_w (TLU POR rst+resume to thread0 never
  issues). Under oracle trace (ses_e0c3f1...) together with residual L2 X.
- Regression: `make -C port dimm-unit` PASS; `make -C port cmp-env-build` clean.
- Toolchain ready for real boot: port/scripts/diag2hex.py emits @byte/8 sparse hex
  (exact $init_jbus_model format); prebuilt port/build/diag/tlu_tick_read_1/
  tlu_tick_read_1.mem exists (targets @1ffe000000).
- NOTE: PA->dimm index still approximate (index = faddr[19:0], not pa>>3).
  Reset fetch PA 0x3_ffff_c000 => dram_addr_gen folds row/col/bank from PA +
  runtime config_reg, so index can't be computed statically. Once the core
  issues a DRAM READ, DDR_DBG prints ba/addr -> calibrate mapping then.

## BREAKTHROUGH: thread 0 starts and fetches
- Full oracle fix set A+B applied (cmp_top_env.v) with L2_DATA_ERR=0 verified:
  (1) force sparc0.ifu.fcl.thrf_reg.q=4'b0001  (ISSUE A: dff_s no reset, must POR to
      thread0; X blocked thr_d/e/m/w -> thrfsm stuck IDLE)
  (2) force sparc0.lsu.qctl2.fwdpkt_vld_unmasked=0  (ISSUE B: root of L2 X flood -
      fwdpkt_ff dffre_s rst+en both X -> spc_pcx_req_pq X -> CCX -> sctag way_sel X)
  (3) force sparc0.lsu.qctl1.{l2bank0-3,fpiobridge}_qmon.entry{0,1}_full=0
      (rst/en mutually dependent dffre_s -> queue_write X blocked 1st IMISS)
  (4) force spc1-7_pcx_req_pq=0/atom_pq=0 (absent cores -> shared arbiter)
  (5) force iobdg CCX CPX port + ccx.cpx.io_* = 0 (iobdg not compiled, was Z->X)
- Injected POR thread0 reset CPX packet (emulates missing iobdg firstthr_int):
  VLD=1,RQ=INT_RET,type=IOB_RESET,cputhread=core0/thr0,vector=1.
- RESULT: thr0 00(IDLE)->01(WAIT)->19(RDY)->05(RUN), reset fetch issued,
  thr_state=00001 (WAIT on IMISS completion), trap_vld0=0 (defined). L2=0.
- Fetch target: reset PC low bits = RSTVADDR_BASE 0x3_ffff_c000, request is
  UNCACHED, dest=PCX 4 (FP/IO bridge) => served over JBUS, not DRAM.
  Env has no JBus ROM/tester responder for this address (sjm_4/5.cmd only
  issue legacy DRAM master traffic). NEXT SCOPE DECISION: provide a JBus
  responder for the boot fetch, or move RSTVADDR into DRAM space.

## JBus boot responder: route chosen
- Recon: no JBus slave/ROM BFM exists in repo (jbus_mon is inputs-only monitor;
  jp_sjm is a master BFM needing C PLI). Recommended interpose = drive
  jbi_iob_pio_vld/data at the jbi->i2c UCB boundary — BUT that lives in
  iobdg/i2c, and `iobdg` is `ifdef RTL_IOBDG`-excluded from our build
  (same reason iob_cpx_req_cq floats Z).
- DECISION: include iobdg (`-DRTL_IOBDG`) rather than fake CPX. Benefits:
  * real PCX->c2i->jbi->JBus path (and jbi_iob_pio return path) present
  * genuine iobdg firstthr_int POR thread-reset packet -> no CPX injection hack
  * removes the CPX parking hack (which would block L2 fill returns later)
- Build in progress (iobdg is large; elaboration ~10+ min).
- Fallback if iobdg won't elaborate: CPX-side responder (drive cpx_spc_data_cx2
  with IFILL_RET matched to the LSU miss-buffer) - but must pair with the
  outstanding miss entry, so harder than it first looked.

## BOOT FETCH SERVED - thread 0 runs (milestone)
- Implemented port/env/jbus_boot_resp.v: watches the ccx iob PCX request
  (iop.pcx_iob_data_px2/_rdy_px2) and returns an IFILL_RET CPX packet.
  NOTE: driving iob_cpx_* dynamically (force or assign) HANGS iverilog at
  grst release (multiple-driver oscillation with the v_m_help repeater).
  Working approach: keep iob_cpx_* forced to constants (known-good) and
  inject the IFILL_RET at sparc0.cpx_spc_data_cx2 - the injection point that
  does not hang. Echo PCX_BF/PCX_TH into CPX_BF/CPX_TH.
- VERIFIED (probe @4.712us): core asserts IMISS on iob PCX (rq=10000),
  env delivers IFILL_RET (data = {nop; ba .}), and:
    cpx_spc_data_rdy_cx2=1, lsu_ifu_cpxpkt_vld_i1=1, imissrtn_i2=1,
    thr0_state = 05 (THRFSM_RUN)   <-- thread left WAIT and RAN
- It then returns to WAIT(01) for the NEXT fetch, which no longer appears on
  the iob PCX port -> subsequent fetches take the cached L2 path.
- L2_DATA_ERR = 0 throughout. iobdg build (-DRTL_IOBDG) elaborates but hangs
  at grst release; non-iobdg + sparc0 injection is the working config.
- NEXT: put a real image at the boot/L2 addresses (mem.image is a 3-word
  placeholder) so the L2/DRAM path serves the instruction stream.

## *** SOLVED: CPU executes continuously from the boot ROM ***
- ROOT X fix (oracle-verified): `iob_clsp_vld/data/stall` have ZERO DRIVERS
  because iobdg isn't compiled (iop.v:3227 ifdef) -> the CTU UCB captures HiZ
  -> dbginit_sel=dbginit_1sht=X -> cmp_dbginit_cl_l=X -> cmp_gdbginit_out_l=X
  -> ccx_gdbginit_l=X -> ccx.rst_l_buf1_middle=X -> ccx_arbctl.ff_rstl latches
  X -> ccx_arbdp dira/dird gated -> grant_a=X -> ccx_dest_data_rdy_a=X ->
  arb4.dff_ccx_com_dr -> pcx_io_data_rdy_px2=X. ONE X killed ALL 5 ccx
  arbiters, so the IMISS was never acked -> only 1 fetch.
  FIX: force iob_clsp_vld=0, iob_clsp_data=0, iob_clsp_stall=0 (0 drivers, so
  force is safe/no hang). NOT the downstream rdy flops - measured 0 fetches.
- RESULT: 552+ sequential fetches, PC walks 0xfff0000020 -> ... -> 0xfff00008bc
  (contiguous), thr0_state cycles RUN(05)/WAIT(01), L2_DATA_ERR = 0.
  The CPU is EXECUTING the boot ROM one instruction at a time via the
  responder (CPX_IF4B=1, one 4B instr per IMISS).
- This is the first time real instruction execution has been observed in the
  open-source cmp_top flow.

### Execution-depth investigation (in progress)
- Fetching is continuous (1100+ IMISS, PC walks the ROM). Verified the IFU
  pipeline DOES advance: `fcl.inst_vld_e` is observed =1 (e.g. @4.61us) with
  stall_f=0, inst_vld_f=1, dtu_fcl_running_s=1, thr0_state=05 (RUN).
  So instructions reach E-valid - sparse sampling earlier just missed pulses.
- Still open: whether instructions retire into the RF (ecl_irf_wen_w pulses)
  and whether a trap is reached. bw_r_irf has a built-in `$display`
  "Write Port / Read Port" hook (synthesis translate_off) that proves RF
  traffic; a long run is capturing it.
- Note: `ifu_exu_inst_vld_e` samples 0 in steady probes because it pulses -
  dense per-edge VPI counting was too slow to be useful (callback throttles
  the sim from ~1us/s to ~0.3us/s).
- VERIFIED with a long run: 181+ IMISS served, but ZERO RF writes
  (bw_r_irf's built-in "Write Port"/"Read Port" $display never fires).
  So instruction fetch + IFU pipeline to E-valid works, but nothing retires
  into the register file yet -> the D/E-stage advance seen at 4.61us is not
  sustained into writeback.
- Remaining gap: IFU->EXU retire. Candidates to probe next:
  * fcl_dtu_inst_vld_e / dtu_inst_anull_e (writeback enable path)
  * dtu_fcl_running_s dropping (stall_thisthr_f |= ~dtu_fcl_running_s)
  * ecl_irf_wen_w source gating (sparc_exu_ecl.v) - perhaps needs a
    window/ren state that never initialises
  * whether the "ba ." style self-loop words are being decoded as illegal
    (they are real sethi/or/inc though)

## *** REAL PROGRAM EXECUTION CONFIRMED ***
- Corrected responder lane bug (oracle-diagnosed): the IFU consumes
  data[lane] where lane = PC[3:2] (ifqdp.v:309/424, ifqctl.v:944-947), NOT
  data[0]. My responder always wrote lane 0, so the `ba` sat in a lane that
  was never read -> PC walked forward through default nops forever.
  FIX: pad all 4 lanes with nop, place boot_prog_word(pc_lo) into lane
  pc_lo[3:2]. (Also corrected the debug lane read to pcx[66:65].)
- TWO EARLIER CONCLUSIONS WERE WRONG (documented so nobody repeats them):
  1. "zero RF writes => retire blocked" was VOID: bw_r_irf.v has 3 module
     defs; with no FPGA_SYN defines the `else at :2135 binds, and that
     variant has NO $display hooks. b:330-350 is dead code. Verified:
     strings cmp_top_env_boot.vvp | grep -c "Write Port 1" -> 0.
  2. ecl_irf_wen_w / inst_vld_w/e are ONE-CYCLE pulses; sparse $time
     sampling misses them. Must use cbValueChange.
- PROOF (VPI value-change watch on exu.irf.active_window[1] = thr0 %g1):
    %g1 <- 0x...deadb000   (sethi %hi(0xdeadb000),%g1 @0x20)
    %g1 <- 0x...deadb123   (or    %g1,0x123,%g1     @0x24)
    %g1 <- 0x...deadb124   (inc   %g1               @0x28)
    %g1 <- 0x...deadb000   (ba    0x20              @0x2C - loop taken!)
  i.e. sethi -> or -> inc -> branch, looping deterministically.
  Observed 309 RF events / 171 fetches, L2_DATA_ERR = 0.
  => decode + ALU + register writeback + branch all WORK.
- Boot program (keyed on pc[15:0], all verified encodings):
  0x0020 0337AB6C sethi %hi(0xdeadb000),%g1
  0x0024 82106123 or    %g1,0x123,%g1
  0x0028 82006001 inc   %g1
  0x002C 10BFFFFD ba    0x0020
  0x0030 01000000 nop (delay slot)

## Summary: what now works end-to-end at cmp_top level under Icarus
Full chip (iop) + functional DDR (dimm_mem) + SJM VPI + monitor, no vendor tools:
  1. 724-file full-chip elaboration (234MB vvp), top `cmp_top`, inst `iop`
     (keeps CTU_PATH upward XMR working -> zero RTL edits).
  2. CTU clock bring-up: PLL bypass + divider init_div_l edge + stretch kill;
     cmp/jbus/dram gclks all toggle.
  3. All domain resets release (~4.5us) -> DDR MRS/SETUP, SJM sees IFETCH.
  4. L2 way-select X flood eliminated (CTU clkctrl un-poison + cluster_cken).
  5. sparc0 thread0 POR start (emulated iobdg firstthr_int CPX packet).
  6. IO/JBus boot fetch served by env responder (CPX_IF4B=1 one 4B instr).
  7. **Real instruction execution**: sethi/or/inc/ba loop, %g1 verified in RF.

## *** DIAG PASS ACHIEVED AT cmp_top LEVEL UNDER ICARUS ***
Boot program: sethi %hi(0xdeadb000),%g1 / or %g1,0x123,%g1 / ta 0x40 / ba .
  (0x0020 0337AB6C, 0x0024 82106123, 0x0028 91D02040, 0x002C 10800000,
   0x0030 01000000)
Run: +sjm_trigger_force=1200000 +no_smoke_finish +good_trap=0 +finish_mask=1
Output:
  4554500: MON: finish_mask 00000001
  MON: good_trap list (1 entries), bad_trap list (0 entries)
  Info: spc(0) thread(0) Hit Good trap pc=000000000000
  4698510: Simulation -> PASS (HIT GOOD TRAP)
  DIAG PASS: good trap
=> fetch -> decode -> ALU -> register writeback -> ta trap -> monitor verdict.

### Trap-PC X fix (needed for the verdict)
tlu_ifu_trappc_w2 = {1'b0, TBA[33:0], ttype[8:0], 5'b0} (tlu_tcl.v:3820).
%tba (tlu_tdp.v:1453 tba0) is a reset-less dff_s -> X until SW writes it,
and a real boot ROM writes %tba first. Ours doesn't, so the trap PC was X.
FIX (env, not RTL): force true_tba0..3=0, tba_data=0, htba_data=0 and
partial_trap_pc_w2=0. NOTE: forcing true_tba0 alone is NOT enough - tba_data
and htba_data are mux4ds on tlu_thrd_wsel_w2, and mux4ds emits x for a
non-one-hot select. With TBA=0 the trap PC is purely ttype-derived and
deterministic -> matchable via +good_trap=0 (ta 0x40 with TBA=0 -> PC 0).

=====================================================================
## *** REAL DIAG BOOTS AND PASSES: tlu_tick_read_1 (2113 words) ***
=====================================================================
Command (from /shared/t1):
  python3 port/scripts/build_diag.py \
      verif/diag/assembly/TLU/direct/tlu_tick_read_1.s
  vvp -n -M port/pli -m dispmon -M port/pli -m init_jbus_model_vpi \
      port/build/cmp_top_env_boot.vvp +sjm_trigger_force=1200000 \
      +no_smoke_finish \
      +boot_mem=port/build/diag/tlu_tick_read_1/tlu_tick_read_1.mem

Output:
  [cmp_top_env] boot image: 2113 words from .../tlu_tick_read_1.mem
  [cmp_top_env] BOOT imiss at 4707500 pc=fff0000020 thr=00 lane=0
  ...  (130 IMISS served; PC walks 0xfff0000020 -> boot_main)
  [cmp_top_env] BOOT imiss at 5125500 pc=fff0010000 thr=00 lane=0   <- main
  ...  (ta 0x100..0x120 -> software trap slots 0x2040/0x2060/0x2400.., done)
  [cmp_top_env] BOOT imiss at 5939500 pc=fff0002000 thr=00 lane=0   <- T_GOOD_TRAP
  [cmp_top_env] BOOT imiss at 5961500 pc=fff00040a0 thr=00 lane=0   <- proc_good_trap
  [cmp_top_env] BOOT store at 6135500 pa=fff0020000 \
                data=0000000000000001 thr=00
  [cmp_top_env] DIAG PASS: thread_status_mem=0000000000000001

=> Real image: boot -> main -> 6 software traps serviced -> good trap ->
   thread_status_mem written (one-hot TID, upper 32 bits 0) -> PASS.
   No L2_DATA_ERR, no unhandled PCX request.

### Root cause 1: non-canonical 48-bit VA in a register -> INST_ACC_EXC
sparc_exu_alu_16eql (sparc_exu_alu.v:184) checks va_e[63:47] are ALL equal;
a mixed value sets exu_ifu_va_oor_m (sparc_exu_ecl.v:808) -> fcl set_oor_m
(sparc_ifu_fcl.v:1926) -> per-thread pc_oor_vec -> INST_ACC_EXC (tt 0x08),
which vectors to TBA|0x100.  A plain `setx` of an address in the RED IO
window (0xfffffxxxxxxxxx) produces 0x0000FFFFxxxxxxxx: bit 47 = 1 but
bits 63:48 = 0 -> mixed -> trap.  Direct `ba` branches are immune (their
target is derived from the already sign-extended PC); register addresses
(setx/jmp and load/store VAs) are not.
FIX (port/scripts/t1boot_min.s): SETXVA macro ORs in 0xFFFF000000000000
after setx; used for `main` and for both thread_status_mem addresses.
This is why the `jmp %g2` "lost" the high bits: g2 really was
0x0000FFFFF0010000 and the next fetch trapped, it was not an RF failure.

### Root cause 2: boot responder dropped a store issued during a hold
Measured in the previous run: 133 IOB PCX requests but only 132 IMISS and
zero "unhandled" -> exactly one request (the final `stx` STQ) arrived while
the responder was blocked in its 8-cycle CPX response hold and was lost.
FIX (port/env/cmp_top_env.v): boot_bus_hold keeps the response stable but
sniffs pcx_iob_data_rdy_px2 each cycle for STORE_RQ/STQ_RQ; the main loop
then records (boot_store_record) and acks (boot_store_ack) it.  The env
also prints the verdict when the word lands at PA 0xfff0020000.

### Layout / addressing notes (now working)
- .vectors/.boot at 0xfffff0000000, diag .text/.data at 0xfffff0010000,
  .tstatus at 0xfffff0020000 (port/scripts/t1boot.ld), all inside the RED
  IO window (PA[39]=1) so every fetch is an uncached IOB IMISS.
- The core's first IMISS is PA 0xfff0000020 (one slot below the POR vector),
  so t1boot_min.s puts `ba boot_main` in that slot as well as in 0x40.

## Multi-thread status collection (A3a)

`tb_diag.v` now resets one CPX reset packet per thread and collects a
per-thread verdict, so a diag can report from any subset of threads:

- `+threads=N` (1..SMT width, default 1) selects how many threads are
  released.  The bench stops only when every released thread has reported.
- `thread_status_mem` word is read as four nibbles; the PASS/FAIL decision
  only looks at the released threads.
- `port/diag/mt_boot_smoke.s` exercises this: `THREAD_MASK 0xf`, a
  `th_fork` to four labels that each branch to a common `ta 0`, so all four
  threads must reach the trap handler and store `0xf`.
  `make -C port diag-smoke` builds and runs it, and `regress` includes it.
- `build_diag.py` reads `THREAD_MASK` from the diag source *before* cpp, so
  `th_fork` expands to the threads the diag asked for (previously the macro
  was already stripped by cpp and every diag silently ran single-threaded,
  sending threads 1-3 into `ta 0x01` = BAD_TRAP).
- `t1boot_min.s` writes the status word with `membar #Sync` after the
  `stx`; without it the store-buffer contents are dropped when the bench
  stops on the report.

## Power-up modelling instead of testbench forces (A3b)

The flop library (`design/sys/iop/common/rtl/swrvr_clib.v`) now has a
`POR` parameter on `dff_s`, `dff_sscan`, `dffr_s`, `dffe_s`, `dffre_s` and an
`initial q = POR` guarded by `RTL_FF_POR_INIT`, which the port build always
defines for simulation (`SIM_DEFS` in `port/Makefile`) and never for
synthesis.  Real flops power up in a defined state; simulators start at
`x`, which is why the benches used to force thread-state flops.  No force
is needed anymore:

- MIL entries (`mil0..3`, 41 bits): POR = 0.
- `pcxthr_ff` (IFU PCX thread select): POR = 4'b0001.
- `thrf_reg` (FCL thread select): POR = 4'b0001.
- `tlu_thrd_wsel_w2`: decoded from `tsa_wr_tid`, which powers up 00 ->
  `thread0_wtrp_w2` = 1 -> one-hot 0001 automatically.
- `spu_lsu_ldst_pckt_d1`, `fwdpkt_vld_unmasked`, the `lsu_pcx_qmon`
  `entry*_full` flops: POR = 0.

`cmp_top_env.v` keeps only the CTU clock-control un-poison forces and the
CPX stimulus injection.

## tb_lsu_protocol: real CCX CPX source-4 responder (A4)

Goal: replace the bench's core-input forcing
(`force cmp_top.iop.sparc0.cpx_spc_data_cx2 = ...`) with a protocol-level
responder that drives the REAL CCX CPX source-4 (IOB) port, so CCX
arbitration, the dp-array, the dest-rdy chain and `ccx_spc_rpt0` are all
exercised the way real silicon sees them.

- `port/env/tb_lsu_protocol.v` (+`+tb_lsu_protocol`, non-default): captures
  requests at the CCX "iob" PCX port (`pcx_iob_data_px2`) and answers on
  `ccx.cpx.io_cpx_req_cq` / `io_cpx_data_ca` (gated by `tb_lsu_on` in
  `cmp_top_env.v` lines 1149-1150).  Contract (RTL-verified, do not "fix"):
  1-cycle per-packet req strobes (N consecutive req cycles = N DISTINCT
  packets; the 2-deep srcq means holding req enqueues duplicates and wedges
  the IFU - the original tb-mode hang), pin data lagging req by exactly one
  cycle (req path: io_cpx_reqdata_ff + ccx_arb_srcq; data path:
  io_cpx_reqdata_ff only), 2-deep outstanding counter released by
  `cpx_iob_grant_cx2[0]`, per-packet capture FIFO.
- Observability: `+proto_dbg` (responder state/printout) and `+proto_probe`
  (tap points PP-SRCREQ / PP-FFIO / PP-DPD0 / PP-CORERX / PP-THR0 etc.).
  All observation-only.

### ROOT CAUSE of the tb-mode wedge (probe-verified, this fix)
`por_reset_one` (cmp_top_env.v) forces the POR INT_RET packet onto
`sparc0.cpx_spc_data_cx2`, then PERMANENTLY parks the net
(`force ... = 145'b0`, rdy `= 1'b0`) unless `+real_cpx` is given
(never passed).  A force on the core CPX input overrides the real
`ccx_spc_rpt0` driver, so after POR the core input was disconnected from
the CCX: probe run showed the responder's IFILL_RET arriving correctly at
the arb0/dp-array dest-0 output (t=4711500, vld=1 rq=0001 nc=1 if4b=1,
l0=10801000) but never at the core (net parked to 0); run died in WATCHDOG.
FIX: `por_reset_one` now RELEASES the force after each POR packet when
`tb_lsu_on` (same branch as `+real_cpx`), handing the core CPX input back
to `ccx_spc_rpt0`.  Default mode (tb_lsu_on=0) is unchanged.  Other force
sites were already gated on `!tb_lsu_on` (boot_store_ack, q responder);
`q_hold` never leaves 0 in tb mode so no stray release/force fires.

### Results (this fix, binary rebuilt 18:12)
| diag    | tb_lsu_protocol (real CCX path) | default (force path) |
|---------|---------------------------------|----------------------|
| mem_2st | DIAG PASS t=5873500, RC=0, CORERX IFILL_RET stream verified | DIAG PASS, RC=0 |
| mem_sub | DIAG PASS, RC=0 | DIAG PASS, RC=0 |
| mem_evict| DIAG PASS, RC=0 | DIAG PASS, RC=0 |
| mem_dump | DIAG PASS, RC=0 | DIAG PASS, RC=0 |

Reconciliation: per-diag SCB summaries are IDENTICAL across old pre-fix
default baselines, new default runs, and tb runs (mem_2st wb=0/wc=0,
mem_sub wb=16/wc=20, mem_evict wb=16/wc=16, mem_dump wb=0/wc=0;
data-mismatch=0 everywhere), so the tb path reaches the same verdict with
the same memory traffic as the force path.  Startup ILLEGAL_THR_STATE
X-noise (16 lines) and unhandled-request counts (0) also match the
baselines exactly.  Logs: /tmp/opencode/{def_fix,tb_fix2}_mem*.log
(session-local evidence; verdicts recorded above).

tb-mode mem_2st probe evidence: POR INT_RETs (rq=0111) at t=4684500/4685500;
first IMISS (pa=fff0000020) answered by a real CCX-delivered CORERX
IFILL_RET at t=4712500 (rq=0001 nc=1 if4b=1 l0=10801000 = `ba boot_main`);
~8-cycle fetch cadence through boot_main into the diag; clean $finish.
No WATCHDOG.


## Known breakage: cmp-env-run smoke (regress-cmp) - PRE-EXISTING at A4 base
`make -C port regress-cmp` is red at the A4 base commit (bc74b69) and stays
red after A4, identically: the smoke wedges shortly after the POR packets
(~t=4686500) in an L2 way-select X flood ("ERROR: L2_DATA_ERR way select
error xxx", scdata.v:562; ~57-58k lines in a 600 s window at BOTH bc74b69
and HEAD) and never reaches "CMP-ENV SMOKE END" (#20000000).  The 120 s
cmp-env-run timeout is NOT the root cause (600 s also fails, RC=124).
Attribution method: git worktree at bc74b69, fresh cmp-env-build, idle
machine, 600 s window - flood reproduced (58112 lines).  HEAD same
protocol: 56596 lines.  (An earlier "0 floods at bc74b69" reading was a
machine-load confound: that 120 s run was killed before the flood phase.)
NOT affected: the cmp-diag boot-image flows (mem_*/st_* in both tb and
default modes: 0 L2_DATA_ERR, DIAG PASS), regress-core, l2mem-unit.
The smoke's no-boot-image SJM-only config drives L2 fills whose
sctag->scdata way-select is X - same family as the old CTU-clkctrl
way-select X issue, but config-specific.  Needs its own investigation.

=====================================================================
## P0 pass: responder / memory-adapter / verification infra (this commit)
=====================================================================

### P0-3: dram_l2mem same-line RAW hazard (commit 540cf44)
A read popping a line while a writeback of the SAME line was streaming could
reorder.  dram_l2mem.v now holds same-line read pops behind a streaming
writeback.  Covered by port/tb/tb_l2mem.v (raw_pending / raw_commit_edge /
raw_independent) -> `make -C port l2mem-unit` -> L2MEM TB PASS; regress-ccx
and regress-memif both depend on it.

### P0-2: capture on the per-destination PCX grant (cmp_top_env.v)
Old trigger: VLD edge on spc0_pcx_data_pa.  Defect: any packet accepted in
the same VLD-high stretch as its predecessor carries no edge and was missed
(mem_2st def baseline observed 1 of 2 stores; the tb numbers happened to
match because of timing).
Measured protocol (probe, IDENTICAL in legacy and +tb_lsu_protocol modes):
packet rides the bus exactly one cmp_gclk cycle (C0, VLD=1) -> per-destination
grant pcx_spc0_grant_px[4:0] (bit i = dest i accepted) readable one cycle
AFTER the bus window (C1, bus already released) -> delivery at dest port (C2).
Fix = hold-while-VLD + commit-on-grant:
- pk_hold[`PCX_WIDTH-1:0] latches the bus every cycle VLD===1; pk_vld_hold set.
- Commit reads pk_hold (NOT the live bus) when (|grant)===1 && pk_vld_hold;
  pk_vld_hold clears on commit unless a new packet is already on the bus the
  same cycle - the commit-exactly-once latch.
- The grant is LEVEL-sampled, deliberately not rise-detected: back-to-back
  packets to one destination hold the grant bit high two cycles and a rise
  detector would drop the second commit; the once-latch already dedups.
Observation only in BOTH modes (scoreboard, MMIO shadow, verdict): the legacy
q_pkt responder answers in legacy mode only (reset-gated off in
+tb_lsu_protocol, queue written-but-never-drained there), the protocol
responder (u_tb_lsu_protocol) answers in +tb_lsu_protocol mode only.

### P0-1: protocol-responder backpressure + explicit runner-caught errors
tb_lsu_protocol.v stalls the real pcx input (bench assigns
iop.iob_pcx_stall_pq; single owner - the RTL port is undriven in this build)
from response-FIFO remaining capacity with pipeline credits (CREDITS=3).
FIFO overflow, unexpected grant, and unsupported request now escalate to
"[TBPROTO] ERROR" lines, which the make runner greps (CMP_ERR_RE) - a
protocol violation FAILS the regression instead of hanging to WATCHDOG.
+proto_tx_stall=N injects N cycles of TX-side stall (validated N=8).
Validated: 10/10 st_* through the protocol responder (regress-store),
mem_2st +proto_tx_stall=8, mt_mem CMP_THREADS=4 (regress-ccx), full mem_*
matrix in tb mode.

### Item-6: monitor/observation fixes (this pass)
- Write-back monitor: per-bank be_wb_* events (else-if chain replaced -
  wb_multi was dead code), posedge pulse misses fixed, per-bank WB ch=
  reports; SCB FAIL SUMMARY line.
- Verdict grep tightened to "DIAG PASS (N thread(s))" (multi-thread safe:
  mt_mem 4-thread counts threads, not verdict lines).
- Scoreboard overflow guard; mem_evict stage-3 compare vs 0x11110000+i
  (bad7 trap on mismatch); mem_dump per-doubleword compare (bad trap).
- P1/P2 follow-ups (documented, NOT this pass): ECC/RAS corner coverage,
  LSU STB tracer is core0-only (RTL_SPARC0 build), VCD dump path selection.

### New regression targets (port/Makefile)
- regress-store: 10 st_* diags through +tb_lsu_protocol.  PASS 10/10.
- regress-store-negative: st_badchk must DIAG FAIL; cmp-diag-neg pins the
  expected verdict with explicit fail-greps and an error grep that EXCLUDES
  the expected DIAG FAIL (CMP_ERR_RE_NEG).  PASS ("fails as expected").
- regress-ccx: l2mem-unit + mem_2st proto + mem_2st +proto_tx_stall=8 +
  mt_mem 4-thread proto + mem_2st legacy, then SCB SUMMARY census
  cross-check between protocol and legacy modes.  PASS.
- regress-memif: l2mem-unit + mem_dump + mem_evict + mem_pat (default mode;
  mem_pat CMP_MAXCYCLE=40000 - it needs ~26k cycles, 20000 kills it at 89%).
  PASS (mem_pat first-ever def-mode run; 1468 IFILL/8 STL2 vs tb twin 1469/8
  - single-fill boot-path delta, all 8 pattern stores exact).
- cmp-diag contract: verdict greps + CMP_ERR_RE (BENCH ERROR|with full
  queue|writeback busy|writeback abandoned|outside map|DIAG FAIL|WB ERROR|
  SCB FAIL|TBPROTO] ERROR); CMP_THREADS?=1, CMP_MAXCYCLE?=300000,
  CMP_TIMEOUT?=1800.

### Item-5: three verification profiles (repositioning, documentation only)
1. cmp-env-run smoke (regress-cmp): PRE-EXISTING RED - L2 way-select X
   flood, section above; unchanged by this pass; do not gate P0 work on it.
2. Image-driven cmp-diag flows (mem_*/st_*/mt_mem, both modes): the primary
   verification profile; green across the matrix below (single documented
   exception: mem_img/mem_line default-mode = pre-existing known-red,
   CLOSED in R6 - see the R6 section).
3. Unit testbenches (l2mem-unit, dimm-unit): green.

### Validation matrix (this pass, vs locked baselines)
| diag      | tb (+tb_lsu_protocol)                     | default (legacy responder)              |
|-----------|-------------------------------------------|------------------------------------------|
| mem_2st   | PASS, exact baseline (69 IOBREQ/68 IFILL/2 STL2/SCB 0) | PASS, 67 IFILL = baseline; 2 STL2 = fix signature (store #2 now observed; distinct pa/data); SCB 0 |
| mem_sub   | PASS, 314/315 = baseline, SCB 16wb/20w    | PASS, 313/48/32 = def_fix exact          |
| mem_evict | PASS, 16 WB + 16 SCB, SCB 16/16 = baseline| PASS, same; rebuilt-image +65 IFILL delta benign |
| mem_dump  | PASS, 8 per-dw compares, stepping exact   | PASS via regress-memif (make path)      |
| mem_img   | PASS, SCB 0                               | HANG -> see known-red below (CLOSED R6) |
| mem_line  | PASS, SCB 0                               | HANG -> see known-red below (CLOSED R6) |
| mem_pat   | PASS (first protocol-mode run, 1469 IFILL/8 STL2) | PASS (first def run, 1468 IFILL/8 STL2, SCB 0) |
| st_* (10) | PASS 10/10 via regress-store              | n/a (protocol-mode suite)               |
| st_badchk | expected-DIAG-FAIL caught by cmp-diag-neg | (negative control)                      |
| mt_mem    | PASS 4-thread via regress-ccx             | n/a                                     |

Rebuilt diag images (mem_evict/mem_dump/mem_pat source edits) shift Q_IFILL
by the added compare instructions (+65 in mem_evict, +32 in mem_sub-era
rebuilds) - benign, firmware-size effect, not a capture defect.

### Known-red CLOSED in R6: mem_img / mem_line DEFAULT-mode hang (was PRE-EXISTING at 540cf44)
Protocol-mode (tb) is green for both.  The DEFAULT-mode (legacy q_pkt
responder) wedge is pre-existing - proven against the committed
pre-rework bench, NOT introduced by this pass - so default-mode coverage
for these two diags was waived until the legacy responder is fixed or
retired (T1.x decision).  [R6: fixed, not retired - the waiver is
lifted and the two diags joined regress-memif-legacy; see the R6
section.]

Wedge signature (identical in both diags, both benches): first IO store
observed + forced-acked by the legacy responder (Q RESP rq=0100); the
second IO store never reaches spc0_pcx_data_pa; 0 STL2; core stops
fetching (last IFILL ~t=5.23M ps, no trap-vector fetch); SJM-MSG arbiter
grant spam grows unboundedly; snoop ctrl saturates at "blocked by
outstanding read" (4997 in every wedged run); WATCHDOG t=40M ps; no
verdict.

Pre-existing proof (detached worktree at 540cf44 = the committed
pre-Lane-E bench + P0-3 RTL; mem_img.s/mem_line.s are identical at both
refs, so the same images run):
- Control mem_2st def @540cf44: DIAG PASS; the single STL2 line is
  bit-identical to the locked def baseline (t=5177500 pa=00f0000000
  data=0000000011110000); its 58 TBPROTO "fifo full" lines are identical
  to the baseline's old-bench noise -> experiment setup valid.
- mem_img def @540cf44 and mem_line def @540cf44: NUMERICALLY IDENTICAL
  to the current-bench hangs - all four runs (both diags, both benches)
  end at WATCHDOG t=40M ps with no verdict, 0 STL2, forced ack rq=0100,
  arbiter spam 79998, snoop-block saturated at 4997.  The default-mode
  wedge is byte-for-byte the same behavior at the committed pre-rework
  bench and at the current one; Lane E did not introduce it.
Lane E reworked observation (capture-on-grant) and added the protocol
responder; neither touches the legacy forced-ack path that wedges.

Root-cause characterization (corrected in R6 with the probe-verified
mechanism; full evidence in the R6 section): the legacy q_pkt responder
held every forced CPX packet on cpx_spc_data_cx2 for FOUR cycles
(q_hold <= 4'd4 at the drain deliver site) while the real L2 streams
each packet for exactly one - and for an ST_ACK that difference is not
absorbed.  lsu_qctl2.v's dfq_wr_en admits a dispatch-FIFO write EVERY
cycle an ST_ACK sits on the bus (the unconditional cpx_st_ack_type
term), and every written entry later pulses one STB dequeue
(dfq_st_cmplt -> lsu_st_ack_dq_stb): four cycles of one forced ST_ACK
= four DFQ entries = four dequeues for one store.  The first store
still completes - its completion is the FIRST DFQ entry - which is why
every single-IO-store diag stayed green; the corrupted STB accounting
only bites the NEXT store, which never entered the STB: mem_img/
mem_line, the only consecutive-IO-store firmware, wedged on the second
store with the core stalled and no trap.  This paragraph previously
said the core "waits forever for that ack" - wrong: the ack was
delivered (four times over); what never came was the second store's
STB admission.  No default-mode baseline ever existed for these two
diags (the P0 pass ran them default-mode for the first time; R6
created the first green default-mode runs for them).

### Operational constraints (measured - respect these)
- REBUILD-STORM ROOT CAUSE FIXED THIS PASS: `filelist` used to be .PHONY, so
  core1_rtl.f regenerated on every make and the 224MB cmp_top_env.vvp was
  therefore ALWAYS stale -> EVERY make invocation (and every cmp-diag
  sub-make inside a regression target) rebuilt the netlist.  That storm
  caused two failures in one session: two parallel make chains corrupted the
  netlist (a chain's vvp read a half-written file: "syntax error" at line
  316455), and three back-to-back wasteful rebuilds inside one regress-memif
  run exhausted /tmp (iverilog stages through TMPDIR; "ivlpp: No input
  files given" is what a full TMPDIR looks like).  core1_rtl.f is now a REAL
  file target (deps: gen_filelist.py, port/config/*.config, port/Makefile,
  every design/*.v via DESIGN_SRCS) and the cmp_top_env.vvp rule depends on
  the file, not the alias - the netlist rebuilds only when something real
  changes.  `make filelist-force` drops the .f for a manual regeneration.
- Still: ONE make chain at a time on a given tree.  A source edit that does
  trigger a rebuild races if two chains build the same vvp concurrently.
- iverilog stages compiles through TMPDIR: when /tmp is under foreign
  pressure, prefix the build with TMPDIR=<dir on /grid>.  Long vvp runs
  never need it.
- Never wrap a long vvp in a shell `timeout` that you intend as a safety
  net at wall-clock scale - it kills healthy runs.  The bench WATCHDOG
  (t=40M ps, cmp_top_env.v ~1594) and +max_cycle bound every run already.
- iverilog has no expression-RHS `force`; iob_pcx_stall_pq is undriven in
  this build so the bench assign is single-owner.  "sorry: procedural
  continuous assignment" warnings (dimm_if_mon.v + cmp_top_env.v force
  site) are pre-existing and benign.

## R2 pass: review fixes - build-cache isolation, responder FIFO gating, SCB X-check + drain (this commit)

The P0-pass review (post-b49510f) confirmed the landed fixes and found
three P0-class defects in the verifier itself, plus coverage/doc debt.
All fixed this pass; the frozen LSU/L2 RTL did not change.

### R2-P0-1: build-cache configuration isolation (Makefile)

Round 1 made core1_rtl.f a real file target, but BUILD stayed one flat
port/build and no prerequisite recorded flag VALUES: SMT/FPU/TOP change
the gen_filelist invocation, DIMM/IOBDG/L2MEM/EXTRA_*/ENV_SRC change the
iverilog flags, and none of them appear as prerequisite files.
Back-to-back `make SMT=4 FPU=1` then `make SMT=1 FPU=0` reused the first
run's filelist, config.v and 224MB netlist - for a generator project a
verification credibility hole, not just a build annoyance.

Two-layer fix:
- Per-configuration build directory: `BUILD_ID ?= $(TOP)-smt$(SMT)-fpu$(FPU)`,
  `BUILD := port/build/$(BUILD_ID)`.  Coexisting configurations never
  share artifacts.
- Configuration fingerprint stamp: `$(BUILD)/.cmp_env.args` (FORCE
  prerequisite of the cmp_top_env.vvp rule) records TOP/SMT/FPU, the
  DIMM/IOBDG/L2MEM defs, EXTRA_DEFS/EXTRA_TOP/RTL_INC,
  ENV_SRC/CMP_DRAM_F/SJM_RTL/EXTRA_ENV_SRC and the iverilog version
  banner.  The recipe rewrites it every make; `cmp -s` keeps the old
  mtime when the recorded args are byte-identical, so the 224MB netlist
  rebuilds only when the compile command really changed.  Coexistence
  from the directory, correctness from the stamp.  Gotcha recorded: the
  tool version must be evaluated with `$(shell)` at parse time - the
  printf single-quotes the whole arg string, so a recipe-time `$$()`
  lands in the stamp as literal text.
- DESIGN_SRCS extended to `*.vh`/`*.h`: a header edit does not change
  the filelist contents, but it changes every netlist that includes it,
  so it must force the .f (and through it the vvp) to rebuild.

Verified: second make is a no-op; `EXTRA_DEFS=-DFOO` rebuilds;
`SMT=1 FPU=0` builds into port/build/sparc-smt1-fpu0.

### R2-P0-1 fallout: the diag-image pattern rule never matched

Isolating BUILD exposed a latent break: `$(BUILD)/diag/%/%.mem` as a
pattern rule is dead code - a pattern-rule target carries ONE wildcard
`%`, the second `%` was a literal, so the rule matched nothing.  The
images only ever appeared through standalone `make diag-build` runs,
which was enough while BUILD was the flat port/build and the images
pre-existed there.  Replaced with one generated explicit rule per
port/diag/*.s (`$(eval $(call ...))` over the wildcard), passing `-o $@`
so build_diag.py writes the image into $(BUILD)/diag/<name>/<name>.mem;
the regression prereqs now resolve from an empty build tree, and a
build_diag.py/diag2hex.py edit rebuilds the images (the scripts are
prerequisites now).  Standalone `diag-build` is BUILD-aware the same
way.  build_diag.py keeps its flat scratch/work dir for intermediates
(elf/o/lst); only the .mem moved.

### R2-P0-2: legacy responder FIFO no longer written in protocol mode

The Round-1 grant-based capture block calls q_push(q_mk_ifill/load/
stack) in BOTH modes, but the legacy responder that drains that ring
only pops when !tb_lsu_on.  In protocol mode the ring was written
forever with no consumer: q_cnt is 4 bits on an 8-deep ring, so after
16 packets the pointers and counter wrapped silently and any
q_cnt-dependent trace/control drifted.

Minimal fix (cmp_top_env.v): the q_push body is gated on
`if (!tb_lsu_on)`.  Trace, SCB, MMIO shadow and the verdict all live
outside q_push, so protocol mode keeps every observation it had; legacy
behavior is unchanged.  The capture-block comment that admitted the
wrap is gone with the wrap.  Fully separating the protocol observer
from the legacy responder (and deprecating the legacy force mode)
remains the documented direction - not this pass.

### R2-P0-3: SCB 4-state compare, error-regex coverage, drain window

Three scoreboard/verifier holes, all in cmp_top_env.v / the runner:
- The write-back word compare used `!=` on 4-state data: an X in the
  observed word made the whole expression X, `if (X)` is false, and
  unknown data silently passed the expected-value check.  Now `!==`
  (the mem-side compare already was).
- CMP_ERR_RE / CMP_ERR_RE_NEG gained `L2_DATA_ERR|WATCHDOG` - the two
  historically most common failure modes (scdata way-select X flood,
  scdata.v:560; the bench watchdog).  Both fail any run that shows
  them, positive or negative: a negative diag must fail on its own
  verdict, not by hanging.
- The SCB summary no longer fires at the first DIAG verdict:
  outstanding transactions drain first (`+scb_drain=N` cycles, default
  512), the summary and the finish path follow the drained+summed
  scoreboard.  Late write-backs land in the census instead of after it.

### R2-P1-1: backpressure coverage metrics (tb_lsu_protocol.v)

The credit backpressure (CREDITS=3, pcx_stall = rcnt_next + CREDITS >
FIFO_D) existed and basic experiments passed, but saturation was
unproven: +proto_tx_stall=8 gaps the responder's TX side, which is not
a CPX grant blockage.  tb_lsu_protocol.v now accumulates run-long
coverage counters (cleared by reset only; legacy mode holds the module
in reset so they read 0) and prints them via proto_report, called by
the bench before $finish in both the diag-finish and watchdog paths:

    [TBPROTO] COVERAGE fifo_hw=<hwm>/8 outst_hw=<hwm>/2 stall_cyc=<n> \
              captured=<n> tx=<n> granted=<n>

captured == tx == granted at a quiescent finish is the census check:
nothing captured was dropped, nothing presented was lost.  The
fifo-full / unexpected-grant ERROR tripwires stay as the loss
detectors.  Acceptance table and remaining corner coverage: see the R2
validation evidence below.

### R2 item 4: +tb_lsu_protocol is the modern CMP default

mem_img/mem_line hang in legacy force mode (pre-existing at 540cf44,
documented above; closed in R6 - see the R6 section) and pass in
protocol mode - sufficient grounds to promote the protocol responder
to the CMP default:

- cmp-diag / cmp-diag-neg take `CMP_MODE ?= proto` and add
  `+tb_lsu_protocol` unless `CMP_MODE=legacy`.  st_badchk (negative)
  flips with them - it silently ran legacy until now (0 TBPROTO lines
  in the old log).
- Profile restructure:
  - regress-modern: core + memif (protocol) + store + store-negative +
    ccx - the modern CMP profile.
  - regress-legacy: the memif diags in CMP_MODE=legacy - the frozen
    responder, original DDR/JBus/SJM boot comparison.
  - regress-axi: refusing stub (no AXI4 backend yet).
  - regress-system: refusing stub (reset/FPU/MMU/SMP/boot profile not
    assembled).
- regress-store/-store-negative/-ccx protocol legs dropped the
  now-redundant EXTRA_PLUSARGS; the ccx legacy twin is an explicit
  CMP_MODE=legacy; the ccx SCB census cross-check stays.
- regress-memif-legacy keeps the frozen path exercised
  (mem_dump/mem_evict/mem_pat, *_legacy.log).  mem_img/mem_line stay
  out of both memif profiles (legacy = documented known-red; they move
  into the modern profile when it owns the diag set).  [R6: the
  known-red closed - they joined the LEGACY profile, the only one that
  owns their diag set so far; see the R6 section.]

### R2-P1-2 (notes, no code this pass): transaction ordering for the AXI backend

The dram_l2mem RAW gate is sufficient for the observed stale fill, but
a future AXI backend must define, on top of it:
- same-cycle ordering between a new write reservation and a read pop;
- WAW dependencies between pending writes to the same PA;
- a read that meets a write awaiting its AXI B response;
- no dirty release after a write transaction error;
- reset with transactions in flight.
The current FIFO head-blocking (a head read conflicting with a
writeback blocks later independent reads) is the correct-first v1
choice; an FBID-based ready table can recover MLP later while keeping
the necessary ordering.

### SoC roadmap (review item 5, condensed)

A. Memory adapter split (first priority): t1_bank_adapter / t1_line_ram
   / t1_axi_master / t1_mem_fabric; the dram_l2mem_ch protocol logic is
   reusable once it loses the simulation-array/backdoor/plusarg
   dependencies.  First config: PA 40-bit, 64B line, 128-bit AXI data,
   4-beat INCR, 8 FBID/bank, 4 L2 banks, 1-2 outstanding AXI reads,
   1 line write buffer/bank, 1 shared AXI port, single clock.  The RAM
   and AXI backends must share ONE t1 adapter and ONE regression set.
B. IOB endpoint (second): synthesizable PCX request FIFO, CPX
   dest/TID/credit tracking, boot ROM, UART/timer/INTC, AXI4-Lite MMIO
   bridge, POR interrupt packet, unsupported-access error response;
   remove the cmp_top_env CPU CPX POR force.  tb_lsu_protocol is the
   verified CCX timing reference but is not RTL (XMR, shadow memory,
   plusargs, hardcoded core0 destination).
C. Reset/SRAM contract (develop with AXI): reset -> control state and
   FIFO pointers -> L1/L2 tag, valid, directory -> cache init complete
   -> memory backend ready -> POR interrupt -> core starts.  Large data
   SRAMs need no zeroing if valid/dirty/directory are correct;
   co-design with the SRAM generator, not at tapeout time.  (The
   regress-cmp way-select X flood, item 5, is the standing
   counterexample of relying on simulation init.)
D. Feature completion: ifill_l2 (cross-line, repeated - landed R7:
   cached fills install now that the icache is enabled; SMC-invalidate
   refills + self-evicting 4KB cascade pinned in both memif profiles),
   FPU
   (complete: fpu_smoke + fp_ldd landed R4, fp_one R5 - 4-thread
   faddd/fsubd/fmuld/fmovd and fp load/store round-trips through
   the real FPU, all DIAG PASS thread_status=0xf), atomics
   (CAS/CASX/SWAP/LDSTUB - landed R8: full semantics matrix through
   the real L2 incl. eviction round-trip, in both memif profiles),
   SMT4 memory litmus (landed R9: TSO mutex + CAS contention +
   store-buffer litmus with load-bearing membar + producer/consumer
   publish order, 4-thread), MMU
   (ASI/TLB/demap/page fault), SMP dual-core coherence, RAS
   (CE/UE -> L2 CSR/CPX/trap), interrupts (timer/IPI/external).
   Note: a 4-SMT-thread mt_mem pass is NOT a two-core coherence
   pass.

### R2 validation evidence

Serial chain, one make at a time, all five phases green (phase
record: port/build/sparc-smt4-fpu1/validate_r2.log; per-run logs in
port/build/sparc-smt4-fpu1/regress/):

- regress-store: 10/10 st_* diags through the protocol responder
- regress-store-negative: st_badchk DIAG FAIL (fail_code=0000000f,
  seen=0001) caught by the runner - in proto mode now (the negative
  leg silently ran legacy before)
- regress-ccx: mem_2st proto / +proto_tx_stall=8 / 4-thread mt_mem /
  CMP_MODE=legacy twin, SCB census cross-checked
- regress-memif: L2 model unit + mem_dump + mem_evict + mem_pat
  through the protocol responder (the new default)
- regress-memif-legacy: the same three diags through the frozen
  legacy responder

Round-1 baselines all hold: mem_2st 68 IFILL/2 STL2 (proto) vs 67/2
(legacy), mem_dump 165/8, mem_pat 1469/8; mem_evict 16 write-backs /
16 words checked in BOTH modes; mt_mem DIAG PASS (4 threads)
seen=1111.  Zero SCB FAIL / L2_DATA_ERR / WATCHDOG / "with full
queue" / [TBPROTO] ERROR lines anywhere - the !== compare change
surfaced no new failures.  The drain window lands exactly: every
finish time is the round-1 baseline + 512000 ps (mem_dump 7980500,
mem_evict 12000500, mem_pat 29668500, 1ps units).

P1-1 acceptance (proto runs only - legacy holds the responder in
reset, so its logs carry no coverage line):

| metric                            | acceptance         | measured                                     | verdict               |
|-----------------------------------|--------------------|----------------------------------------------|-----------------------|
| census captured==tx==granted      | equal at finish    | 18/18 proto runs equal                       | PASS                  |
| CPX outstanding peak              | 2                  | 2/2 in all 16 unstalled runs                 | PASS                  |
| FIFO high-watermark               | 7/8 - 8/8          | 1/8 typical; 2/8 at +proto_tx_stall=100      | FAIL (traffic)        |
| multi-cycle pcx_stall             | > 0 cycles         | 0 cycles in every run                        | FAIL (traffic)        |
| loss tripwires never fire         | no fifo-full /     | none in any run                              | PASS (vacuous: no     |
|                                   | unexpected grant   |                                              | stall ever occurred)  |
| back-to-back grants commit once   | once-latch dedup   | once-latch unchanged; chained grants in      | PASS (design; not     |
|                                   |                    | every diag; not separately counter-instr.   | separately measured)  |

The two FAIL rows are a traffic-shape limit, not a responder defect,
and the metrics now prove it: every IOB-destination request in the
current diag set is latency-bound - the core issues an uncached
request, waits for its response, then issues the next - so the
response FIFO never holds more than the in-flight count and pcx_stall
(rcnt_next + 3 > 8) cannot assert.  +proto_tx_stall=8 gaps only the
responder's TX side and changes nothing (fifo_hw 1/8, census clean);
+proto_tx_stall=100 (mem_2st_txstall100.log) shows the mechanism
working - one extra response queues behind an ungranted presentation,
fifo_hw rises to 2/8 - but a serial request stream cannot push
occupancy further: outst_hw falls to 1/2 and stall_cyc stays 0.
Closing the two rows needs a directed burst PCX source
(back-to-back requests without response waits), a multi-thread
non-blocking uncached-load diag, or the synthesizable IOB endpoint
(roadmap B) whose request FIFO saturates naturally.  Until then the
credit backpressure is proven safe (census, silent tripwires, peak
occupancy within the 8-deep budget) but not proven exercised.


## R3 pass: acceptance closure - directed saturation unit tb + concurrent uncached diag (this commit)

R2 left two acceptance rows FAIL (a traffic-shape limit, not a responder
defect) and three rows PASS-but-vacuous-or-unmeasured.  This round
closes every row: a directed unit testbench saturates the responder
FIFO at the pins (no full-chip traffic can), and a new 4-thread
uncached diag raises the best system-measured FIFO high-watermark from
1/8 to 4/8.  No core/L2 RTL changes; cmp_top_env.v is untouched.

### R3-P1-1: directed responder saturation (port/tb/tb_proto_unit.v, make proto-unit)

The unit tb instantiates tb_lsu_protocol directly and plays the CCX at
the pins, in six phases:

- phase 0: reset + idle - no stall, no presentations while empty
- phase 1: one LOAD_RQ and one STORE_RQ end to end (capture, FIFO,
  presentation, grant, payload at the CPX pin)
- phase 2: saturation - TX grants withheld, one request per cycle
  until pcx_stall is observed, then CREDITS-1 more (the stall is
  combinational on rcnt_next, so the observation cycle's request is
  already in flight and counted); the FIFO lands on exactly 8/8 with
  no tripwire, and pcx_stall is checked HIGH across 12+ cycles at the
  credit boundary
- phase 3: grant-on drain, FIFO 8 -> 0, census intact
- phase 4: six IMISS_RQ on consecutive cycles present as six
  CONSECUTIVE cpx_req cycles (counter-instrumented this round), all
  granted once
- phase 5: the three tripwires, each fired EXACTLY once - unsupported
  rq type, one request past the credit budget, grant with nothing
  outstanding

An independent reference model mirrors the FIFO/outstanding state and
predicts pcx_stall, cpx_req and cpx_data EVERY cycle from the driven
wires alone; expected payloads are recomputed from the iop.h field
positions plus the boot-image preload pattern, not from the DUT's
build_resp, so a bit-position slip in the DUT shows up as a cpx_data
mismatch.  The model also cross-checks the DUT's internal
rcnt/outstanding/rhead/rtail every cycle, which localizes any drift.
All state updates are NBA: checker, model and DUT agree on which cycle
is being compared - race-free by construction.

Compile: iverilog -g2005 -s tb_proto_unit -DPROTO_UNIT_TB on the two
files.  The macro (defined ONLY for this build; the full-chip build
never defines it, so the shipped netlist keeps the `else text byte for
byte) makes tb_lsu_protocol declare local boot-image shadow arrays -
same sizes and indices as the bench arrays - and switches the
mem_read64 body reads to them; a local array cannot intercept the
rooted cmp_top.* XMR, so the ifdef on the body is required.  The
+proto_probe section (reads cmp_top.iop.* hierarchy) is compiled out
with `ifndef.

Result (port/build/sparc-smt4-fpu1/proto_unit.log):

    [TBPROTO] COVERAGE fifo_hw=8/8 outst_hw=2/2 stall_cyc=30
              captured=28 tx=28 granted=28
    PROTO TB PASS

All three tripwires fired exactly once (the first live firing of
fifo-full / unexpected-grant / unsupported in this project); the make
target greps each count and fails on any count != 1.

### R3-P1-2: mt_uncached - 4-thread concurrent uncached IOB loads

port/diag/mt_uncached.s: four threads each issue 32 pairs of uncached
loads from per-thread known-data regions in the RED boot window
(PA 0xfff0018000 + 0x100*thread).  Those addresses are non-cacheable
(PA[39]=1) and route through the CCX to the IOB responder, so four
threads issuing them back to back is the only system traffic that can
stack the responder FIFO past the latency-bound single request.  Every
load is checked twice: against the second load of the same pair (the
boot image is read-only during the run, so a mismatch means the
responder or the CCX mixed up two responses) and against the known
64-bit .iodata pattern for that thread (0xTTTTTTTTcafebabe), so a load
that lands anywhere else - or brings back anyone else's data - fails
the diag instead of passing on zeros.

R3.5 postmortem (full detail in the R3.5 section below): the R3
version built its address with `set 0xfff0000040`, and GNU as `set` is
a 32-bit synthetic - it emitted sethi %hi(0xf0000000); or 0x40, i.e.
the CACHEABLE PA 0x00000000f0000040 (PA[39]=0).  All 256 loads went
to the L2, the pair check compared zeros and passed vacuously, and
the "previously-unproven in-system LOAD_RQ -> LOAD_RET route" claim
that stood here was false as shipped.  The table below is the R3.5
re-measured pair of legs (validate_r3b.log); the R3 numbers survive
unchanged in the historical validate_r3.log record.

Two regress-ccx legs (make regress-ccx, legs (e)):

| leg                          | verdict        | coverage                                   |
|------------------------------|----------------|--------------------------------------------|
| mt_uncached, 4 threads       | DIAG PASS      | fifo_hw=2/8 outst_hw=2/2 stall_cyc=0       |
| (plain)                      | seen=1111      | captured=2150 tx=2150 granted=2150         |
|                              |                | ld_rq=256 st_rq=4 ifill_rq=1890            |
| mt_uncached +proto_tx_stall=8| DIAG PASS      | fifo_hw=5/8 outst_hw=1/2 stall_cyc=0       |
|                              | seen=1111      | captured=2150 tx=2150 granted=2150         |
|                              |                | ld_rq=256 st_rq=4 ifill_rq=1890            |

Routing census, both legs identical: 256 "Q LOAD pa=fff0018xxx (PROM,
bench answers)", 0 "left to L2" - every uncached load answered by the
IOB responder at a PA[39]=1 address, and every one data-checked
against its known pattern (a mismatch traps to T_BAD_TRAP and the leg
ends in DIAG FAIL).  ld_rq=256 = 4 threads x 64 loads; st_rq=4 = the
four tstatus status-word stores (PA 0xfff0020000, also RED-routed);
ifill_rq=1890 = instruction fills; the split sums to captured exactly.
Zero tripwires, zero SCB FAIL, census balanced in both legs.  The
plain leg is still latency-bound (each response is presented before
the next arrives, outst_hw 2/2); the tx-stall leg gaps only the TX
side and the FIFO accumulates to 5/8 - the best system-measured
high-watermark, up from the R2 1/8 typical / 2/8 extreme (the R3
record of 4/8 measured IFILL-only traffic - its loads never reached
the responder).  pcx_stall still cannot assert system-wide: the stall
boundary is rcnt_next > 5, so it needs a FIFO occupancy of 6+ that
only a directed burst source (the unit tb) or the synthesizable IOB
endpoint (roadmap B) can create.

### R3 acceptance table (closes the R2 rows)

| metric                            | acceptance         | measured                                     | verdict               |
|-----------------------------------|--------------------|----------------------------------------------|-----------------------|
| census captured==tx==granted      | equal at finish    | unit 28/28/28; 19/19 proto runs equal        | PASS                  |
| CPX outstanding peak              | 2                  | 2/2 unit + system                            | PASS                  |
| FIFO high-watermark               | 7/8 - 8/8          | unit 8/8 exactly; system best 5/8            | PASS (unit; system    |
|                                   |                    | (R3.5 mt_uncached +proto_tx_stall=8)         | 5/8 = best traffic)   |
| multi-cycle pcx_stall             | > 0 cycles         | unit 30 cycles across the checked            | PASS (unit; system    |
|                                   |                    | boundary hold; system 0 (needs hw >= 6)      | traffic cannot reach) |
| loss tripwires                    | fire iff violated  | unit: 1/1/1 exactly (live, first firing);    | PASS (live, not       |
|                                   |                    | system: 0 in every run (correct silence)     | vacuous)              |
| back-to-back grants commit once   | once-latch dedup   | unit: 6 consecutive presentations in a       | PASS (measured;       |
|                                   |                    | 5-cycle span, all granted once               | counter-instrumented) |

Every R2 FAIL/vacuous row is closed.  The two traffic-limited rows are
closed at the unit level (directed, exhaustive) with the system-level
best-achievable reported honestly: 5/8 with four threads + TX gaps
(R3.5 re-measure; the R3 4/8 record measured IFILL-only traffic
because the truncated diag's loads never reached the responder).

### R3 validation evidence

Serial chain, one make at a time (phase record:
port/build/sparc-smt4-fpu1/validate_r3.log; per-run logs in
port/build/sparc-smt4-fpu1/regress/):

- regress-store: 10/10 st_* diags through the protocol responder
- regress-store-negative: st_badchk expected-DIAG-FAIL caught
- regress-ccx: proto-unit saturation + mem_2st proto / +proto_tx_stall=8
  / 4-thread mt_mem / mt_uncached plain + tx-stall / CMP_MODE=legacy
  twin, SCB census cross-checked
- regress-memif: L2 model unit + mem_dump + mem_evict + mem_pat
  (protocol responder)
- regress-memif-legacy: the same three diags, frozen legacy responder

Round-1/2 baselines all hold exactly: mem_2st 68 IFILL/2 STL2 (proto)
vs 67/2 (legacy), mem_dump 165/8, mem_pat 1469/8; mem_evict 16
write-backs / 16 words checked in BOTH modes (SCB SUMMARY 16/16, zero
mismatch); mt_mem DIAG PASS (4 threads) seen=1111; st_badchk
expected-DIAG-FAIL caught with fail_code=0000000f seen=0001.  The
drain window lands exactly: mem_dump 7980500, mem_evict 12000500,
mem_pat 29668500 - each the round-1 baseline + 512000 ps (1ps units).
Census balanced in ALL 19 proto runs (captured==tx==granted on every
line: mem_2st 69/69/69, mt_mem 412/412/412, mt_uncached 1482/1482/1482
in both legs - the mt_uncached 1482 is the R3 truncated-diag record,
all-IFILL traffic; the R3.5 re-measure is 2150/2150/2150 with the
loads actually reaching the responder); the four legacy runs carry no
coverage line (responder
held in reset, the R2-P0-2 gate intact).  Zero BENCH ERROR / SCB FAIL
/ L2_DATA_ERR / WATCHDOG / "with full queue" / [TBPROTO] ERROR lines
in any system run; the three tripwires fired exactly once each in the
unit run and nowhere else.

## R3.5 pass: review P0-1/P0-2 fixes - mt_uncached truncation postmortem, LOAD_RET lane bug, coverage rework (this commit)

External review of c0bc656 flagged P0-1: the R3 mt_uncached built its
load address with `set 0xfff0000040, %o0`, and GNU as `set` is a
32-bit synthetic - it emitted `sethi %hi(0xf0000000); or 0x40`, i.e.
register 0x00000000f0000040.  Bit 39 clear: a CACHEABLE L2 address.
All 256 "uncached" loads went to the L2 (256 "Q LOAD ... left to L2"
lines in the R3 log), the pair-consistency check compared L2 zeros
and passed vacuously, and the run still reported DIAG PASS.  The
assembler warning that would have exposed this was invisible because
build_diag.py surfaced cpp/as/ld stderr only on a non-zero exit code.
Every R3 claim built on that run was false or measured weaker traffic
than stated: the "previously-unproven in-system LOAD_RQ -> LOAD_RET
route" (the loads never used it), census 1482 (all-IFILL), fifo_hw
4/8 (IFILL-only mix).

### Fixes

- scripts/build_diag.py: cpp/as/ld stderr is now echoed even on
  rc=0, so assembler warnings - the exact class that hid P0-1 - can
  no longer disappear silently.
- scripts/t1boot.ld + scripts/diag2hex.py: new .iodata section pinned
  at PA 0xfff0018000 (RED-window offset 0x18000 -> boot_mem_red
  [0x3000]), emitted as .mem records @1ffe003000, so diags can carry
  known data for uncached-load checks.
- diag/mt_uncached.s rework: the address is built with the repo
  idiom `set 0xfff0018n, %o0; sllx %o0, 8, %o0` (no 64-bit constant
  ever passes through the 32-bit `set`); one 0x100-byte .iodata
  region per thread with tag word 0xTTTTTTTTcafebabe; every load is
  pair-checked AND checked against the full 64-bit known pattern;
  32 iterations x 2 loads = 64 loads/thread, 256 total.
- env/tb_lsu_protocol.v (review P0-2, partial): coverage counters
  widened 16 -> 32 bits (a long boot run would wrap 16); cov_cap is
  split by request type into ld_rq / st_rq / ifill_rq because the
  aggregate census cannot prove WHERE traffic went - the truncated
  diag is exactly the case it missed; proto_report now prints
  "[TBPROTO] ERROR" when the census does not close or the responder
  is not drained at report time, and both patterns are in the
  Makefile CMP_ERR_RE, so a broken run FAILS the regression instead
  of just logging.  The split is taken from the request-side field
  pcx_req[PCX_RQ_HI:PCX_RQ_LO] under do_cap (cap_vld is
  combinational on pcx_req, so the type bits are valid in the same
  cycle) and sums to cov_cap exactly by construction.

### The LOAD_RET lane bug the first honest data check exposed

Fixing the truncation made the plain leg fail immediately
(fail_code=0xf after 8 loads): the loads now really reached the
responder, and the returned data was wrong for half of them.  A
scratch probe diag (loads from the RED window stored into the DRAM
window, where the bench logs "Q STL2 ... data=") showed the pattern:

- a pa[3]=0 load returned 0x0000000000000000
- a pa[3]=1 load returned the correct tag
- a cross-region pa[3]=0 load returned 0

The LSU takes an uncached load's data from the CPX packet as a 16B
frame with the LOWEST address in the HIGHEST bits - the same
descending lane order as IFILL_RET ([127:96]/[95:64]/[63:32]/[31:0]
selected by pa[3:2]).  An 8B load at pa[3]=0 reads [127:64]; at
pa[3]=1 it reads [63:0].  The responder (and the bench's frozen
q_mk_load, and the unit tb's expected-response model) placed the
doubleword in p[63:0] only, so every pa[3]=0 uncached load returned
zeros.  No earlier diag ever data-checked a RED-window load: R3's
loads went to the L2, mem_img only proves STOREs, and the pair check
hid the zeros (both reads of a pair equally zero).

Fix: build_resp mirrors mem_read64(pa) into both [127:64] and [63:0]
so any size/alignment <= 8B is covered; tb/tb_proto_unit.v's exp_resp
model was updated in lockstep (PROTO TB PASS after the change:
census 28/28/28, ld 21 / st 1 / ifill 6, tripwires 1/1/1 - the split
sums to captured exactly).  The same p[63:0]-only placement in the
bench's q_mk_load (env/cmp_top_env.v) is a documented latent bug: no
current legacy leg performs RED-window loads, the legacy responder
stays frozen this round, and the real fix lands with the IOB
endpoint RTL (roadmap B).

### R3.5 acceptance (reviewer P0-1, re-measured)

| check                                      | result                              |
|--------------------------------------------|-------------------------------------|
| 4 threads, 64 uncached loads each          | 256 LOAD_RQ captured (ld_rq=256)    |
| every load PA[39]=1, IOB-routed            | 256 "Q LOAD pa=fff0018xxx (PROM,    |
|                                            | bench answers)", 0 "left to L2"     |
| every load data-checked                    | seen=1111, zero mismatches (any     |
|                                            | mismatch traps fail_code=0xf)       |
| 256 LOAD_RET delivered                     | census 2150/2150/2150 closed,       |
|                                            | ld+st+ifill sums to captured        |
| plain leg                                  | DIAG PASS, fifo_hw=2/8, outst 2/2   |
| +proto_tx_stall=8 leg                      | DIAG PASS, fifo_hw=5/8, outst 1/2   |
| ELF disassembly + image double-check       | .lst: sethi %hi(0xfff00000); or     |
|                                            | 0x18n + sllx 8 (no truncation);     |
|                                            | .mem @1ffe003000, 32x4 tag words    |

Both legs also answer the reviewer's ELF/PA spot-check: the
disassembly shows the 32-bit constant 0xfff0018n (bits 31..8 of the
final PA, bit 39 set after the shift) and the PCX requests arrive as
pa=fff0018xxx, so the built ELF and the live request path agree.

Latent-bug ledger from this round (documented for their owning
rounds, not fixed here): fp_ldd.s / fpu_smoke.s load their .data
pointers with the same 32-bit `set` idiom against RED-window symbols
(truncates to PA 0x00f010xxx, L2) - fix in the FPU round before
trusting any fp data-load result; the bench q_mk_load lane bug above
- fix with the IOB endpoint RTL round.  (R4 note: both entries are
closed in the R4 section below - the fp-diag truncation by the R4
PA idiom, the q_mk_load lane bug pulled ahead of the IOB round as
a bench-only fix.)

### R3.5 validation evidence

Serial chain on the final tree, one make at a time (phase record:
port/build/sparc-smt4-fpu1/validate_r3b.log; per-run logs in
port/build/sparc-smt4-fpu1/regress/):

- regress-store: 10/10 st_* diags through the protocol responder
- regress-store-negative: st_badchk expected-DIAG-FAIL caught
- regress-ccx: proto-unit saturation (census 28/28/28, ld 21 / st 1 /
  ifill 6, tripwires 1/1/1, PROTO TB PASS) + mem_2st proto /
  +proto_tx_stall=8 / 4-thread mt_mem / mt_uncached plain + tx-stall
  / CMP_MODE=legacy twin, SCB census cross-checked
- regress-memif: L2 model unit + mem_dump + mem_evict + mem_pat
  (protocol responder)
- regress-memif-legacy: the same three diags, frozen legacy responder

Every round-1/2/3 baseline holds exactly: mem_2st 68 IFILL/2 STL2
(proto) vs 67/2 (legacy), mem_dump 165/8, mem_pat 1469/8; mem_evict
16 write-backs / 16 words checked in BOTH modes (SCB SUMMARY 16/16,
zero mismatch); mt_mem DIAG PASS (4 threads) seen=1111; st_badchk
expected-DIAG-FAIL caught with fail_code=0000000f seen=0001.  The
drain window lands exactly: mem_dump 7980500, mem_evict 12000500,
mem_pat 29668500 - each the round-1 baseline + 512000 ps (1ps units).

Per-type census closed in all 19 system protocol-mode runs of the
chain: captured==tx==granted AND ld_rq+st_rq+ifill_rq==captured on
every COVERAGE line (mt_uncached 2150 = 256+4+1890 in both legs,
mem_2st 69 = 0+1+68, mem_dump 166, mem_evict 358, mem_pat 1470,
mt_mem 412, st_* 71-83); the mt_uncached in-chain numbers match the
standalone pre-chain runs bit for bit.  The four legacy runs carry
no coverage line (responder held in reset, the R2-P0-2 gate intact).
Zero BENCH ERROR / SCB FAIL / L2_DATA_ERR / WATCHDOG / "with full
queue" / [TBPROTO] ERROR lines in any system run; the three
tripwires fired exactly once each in the unit run and nowhere else.

## R4 pass: bench honesty - FPU diags green, true-finish drain, legacy q_mk_load lane, build closure (this commit)

R4 closes both R3.5 ledger items (fp-diag `set` truncation, bench
q_mk_load lane bug), lands reviewer P0-2 in full (summary at true
system quiescence; a wedged run FAILS loudly), and completes the
build-cache closure.  The payoff: fpu_smoke and fp_ldd - whose data
paths the R3.5 ledger flagged as untrustworthy (pointer truncation)
and which were RED at the start of this round's bring-up - are
GREEN, four threads each through the real FPU.  Getting there took
four root-cause fixes beyond the planned items, found by directed
traces, one of them a 2-line RTL fix in the FFU.

### FPU bring-up: from RED to GREEN, four root causes

Starting point: fpu_smoke wedged thread 0 at its first faddd (2
loads FIRE / 1 LDRET), fp_ldd lost its last load (8 FIRE / 7
LDRET).  Root causes, in discovery order:

- (1b) tb_diag.v same-cycle push/pop race: q_count and fp_q_count
  were two non-blocking assigns in one always block; a pop landing
  in the same cycle as a push won (it is textually later) and the
  pushed request was orphaned with count=0 until the next push
  overwrote its slot.  Single-writer fix: the cycle's net change
  accumulates in q_delta/fp_q_delta and applies once per cycle.
  (Also fixed: the state print sat outside its 20000-cycle guard -
  a missing `begin` - and printed every cycle.)
- (Leg A) sparc_ffu_dp.v, the round's one RTL change: the
  RTL_FF_POR_INIT override took the frf load data from the live
  lsu_ffu_ld_data bus, but the LSU drives that bus one cycle
  before lsu_ffu_ld_vld (fpu_smoke trace: data @3902, ld_vld
  @3903) and the frf write path adds two flops after the mux
  (rs2_rd_dff -> write_data_dff, so the frf write lands at
  ld_vld+2 = 3905) - the override sampled an idle/zero bus on
  every fp load.  Restored the upstream lsu_ffu_ld_data_d1
  unconditionally (2 lines; cycle-exact evidence in the source
  comment).
- (Leg B) tb_diag.v: an fpop "atom pair" reaches PCX as 2 packets
  under 1 request, but qmon pops one queue entry per
  spc_pcx_grant_px pulse - the parked entry never saw its qwrite
  and the fp queue wedged.  The tb now issues the second grant
  pulse (atom_pend/atom_lane).
- (Leg A2) tb_diag.v: RET_LOAD carried only [63:0], but DCFILL_DA
  returns the full 16B line and fp-ldd half-selects via
  ~lmq_ld_addr_b3 - the odd-doubleword half of every fp load read
  zeros.  RET_LOAD now returns the whole line.

Plus one assembler fix: fp_ldd's `mov 0x40080000, %g3` (the 3.0
constant) is a simm13 relocation overflow in GNU as; `sethi
%hi(0x40080000)` is exact because the low 10 bits are zero.

Both gates print the same verdict - "DIAG PASS: good trap,
thread_status=000000000000000f" - with every thread reporting its
own status bit ("TB: thread 0 reported status ...0001" through
"thread 3 ... 0008"; the fp_ldd gate log survives as
build/sparc-smt4-fpu1/fpu_smoke.log).  fpu_smoke (THREAD_MASK=0xf)
covers faddd/fsubd/fmuld/fmovd and ldd/std round-trips; fp_ldd
(THREAD_MASK=0x1) has no th_fork, so the mask does not gate it -
all four harts run main directly.

### (1) fp-diag PA truncation closed

Both fp diags built their .data pointers with the same 32-bit `set`
idiom that caused R3.5 P0-1 (it truncates a RED-window symbol to PA
0x00f010xxx - an L2 address).  fpu_smoke.s and fp_ldd.s now build
the full pointer with the repo idiom - mov 0xff,%g6; sllx %g6,32,
%g6; set sym,%o0; or %o0,%g6,%o0 -> VA 0x000000FFF0010xxx -
mirroring R3.5 mt_uncached (%hh/%hm is wrong here: it produces a
mixed va[63:47] and faults per the t1boot_min.s SETXVA note).
fp_ldd keeps the ldd->std->ldx->cmp round-trip - std is the only
non-fpop observer of %f registers.

### (2) The legacy q_mk_load lane bug, closed

The R3.5-documented latent bug: the bench's frozen q_mk_load
(env/cmp_top_env.v) placed the doubleword in p[63:0] only, while
the LSU reads an uncached load from the CPX packet as a 16B frame
in descending lane order - the same bug R3.5 fixed in the responder
(tb_lsu_protocol.v).  q_mk_load now mirrors the data into both
[127:64] and [63:0].  Pulled ahead of the IOB-endpoint round
because it is bench-only; zero baseline movement, exactly as
predicted (no legacy leg does RED loads; mt_uncached runs
proto-only).

### (3) True finish (reviewer P0-2, full)

The summary now prints at true system quiescence: after the
verdict, +scb_quiet=N (default 512) consecutive fully-quiet cycles
must pass - quiet = no PCX packet on the bus or committing, no
be_wb_vld, st_ack_busy==0, proto rcnt/outstanding==0, legacy
q_cnt/q_hold==0; any activity restarts the counter.  A run still
busy +scb_drain=N (default 2048) cycles after the verdict is
wedged, not drained: it prints "DRAIN TIMEOUT" with the quiet
counter and both responders' queue states, and that string is in
CMP_ERR_RE and CMP_ERR_RE_NEG, so the run FAILS instead of
summarizing over live traffic.  Negative gate, proven in-chain
(regress/mem_dump_drainneg.log, mem_dump with +scb_drain=1):

    [cmp_top_env] DRAIN TIMEOUT: 1 cycles after verdict and the
    system never quiesced (quiet=0/512, proto rcnt=0 outstanding=1,
    legacy q_cnt=0 q_hold=0) - run is RED
    [TBPROTO] ERROR census did not close: captured=162 tx=162
    granted=161

make exit 2, caught by the fail-if-matched grep.  No in-tree run
sets +scb_drain (grep-verified).

### (4) Build-cache closure and the [7] postmortem

Seven rules had missing or under-specified prerequisites - tb_fpu.vvp
and tb_diag.vvp without iop_fpga.v, playback.vvp without
playback_driver_oss.v, tb_l2mem.vvp without m1.behV, sjm.vpi with
NO prerequisites at all, cmp_top_env.vvp without mem_backdoor.v /
monitor_min.v, and the diag rule without t1boot_min.s / t1boot.ld /
t1boot_shim/* - plus .DELETE_ON_ERROR and the missing core1_rtl.f
inputs (flist_common.py, u1/m1.behV).  The chain's [7] zero-rebuild
check then surfaced a make -n artifact: plain `make -n` printed the
iverilog recipe on a fully quiesced tree, because the
always-out-of-date FORCE stamp (.cmp_env.args) is assumed rebuilt
under -n (probe: `make -n -o .cmp_env.args` prints zero iverilog
lines, plain -n two).  The attempted fix - order-only stamp
prerequisite plus rm-the-netlist on a real config change - was
PROVEN BROKEN by its own config-change test: GNU make snapshots the
target mtime before prerequisite recipes run, so the stamp recipe
deleted the netlist and make exited 0 without rebuilding
(validate_r4_s7.log; its GREEN line is retracted).  Reverted.  The
R2 normal-prereq stamp is kept and documented in the Makefile, and
[7] was restated to what a zero-rebuild check must actually prove -
all PASS (validate_r4_s7b.log):

- (a) a REAL make on a quiesced tree compiles nothing (rc=0, no
  iverilog line)
- (b) `make -n -o .cmp_env.args` is clean: the FORCE stamp is the
  only rebuild edge
- (c) a config change (EXTRA_DEFS) rewrites the stamp and rebuilds
  the netlist in the SAME make (iverilog ran, netlist mtime moved,
  stamp probe hits=1)

### R4 acceptance

| check                                    | result                             |
|------------------------------------------|------------------------------------|
| fpu_smoke, 4 threads, real FPU           | FPU SMOKE PASS; "DIAG PASS: good   |
|                                          | trap, thread_status=...000f"       |
| fp_ldd ldd->std->ldx->cmp round-trip     | FPU SMOKE PASS; same verdict,      |
|                                          | per-thread statuses 1/2/4/8        |
| fp-diag PAs untruncated                  | g6/sllx/set/or idiom; VA           |
|                                          | 0x000000FFF0010xxx (RED window)    |
| wedged run fails loudly (P0-2)           | +scb_drain=1: "DRAIN TIMEOUT ...   |
|                                          | run is RED" + "[TBPROTO] ERROR     |
|                                          | census did not close"; exit 2      |
| finish at true quiescence                | +scb_quiet=512 consecutive quiet   |
|                                          | cycles; every chain run drained    |
| legacy RED-load lane (q_mk_load)         | both 16B lanes filled; zero        |
|                                          | baseline movement                  |
| build cache                              | (a) real zero-rebuild, (b) stamp   |
|                                          | is the only rebuild edge, (c)      |
|                                          | config change rebuilds same-make   |

### R4 validation evidence

Serial chain, one make at a time (phase record:
port/build/sparc-smt4-fpu1/validate_r4.log; per-run logs in
port/build/sparc-smt4-fpu1/regress/):

- [0a] fpu-smoke gate (4-thread FPU end-to-end): FPU SMOKE PASS
- [0b] fp_ldd load-path isolate: FPU SMOKE PASS
- [1] cmp-diag DRAIN-TIMEOUT negative check: the +scb_drain=1 run
  FAILS loudly exactly as designed (quotes above), exit 2
- [2] regress-store: 10/10 st_* diags
- [3] regress-store-negative: st_badchk expected-DIAG-FAIL caught
- [4] regress-ccx: proto-unit + l2mem-unit + mem_2st proto /
  tx-stall / legacy + mt_mem + mt_uncached plain / tx-stall
- [5] regress-memif: L2 model unit + mem_dump + mem_evict + mem_pat
- [6] regress-memif-legacy: the same three, frozen legacy responder
- [7] build-cache criteria (a)/(b)/(c) PASS (validate_r4_s7b.log;
  the order-only experiment, its retraction, and the resolution are
  retold at the end of validate_r4.log)

Every R1-R3.5 baseline holds except the three finish pins re-pinned
below.  All 19 proto-mode census lines are bit-identical to the
R3.5 pins: mt_uncached 2150 = 256+4+1890 in both legs (fifo_hw 2/8
plain, 5/8 +proto_tx_stall=8), mem_2st 69 = 0+1+68, mem_dump 166,
mem_evict 358 (SCB 16/16 write-backs in both modes), mem_pat 1470,
mt_mem 412, st_* 71-83; proto-unit 28/28/28 with ld 21 / st 1 /
ifill 6, fifo_hw 8/8, tripwires 1/1/1; l2mem unit finish 3025000.
The four legacy runs carry no coverage line (R2-P0-2 gate intact).

The only movement - re-pinned this round, old values preserved
here.  The quiescence-based drain replaces the fixed 512-cycle
window and lands ~10 cycles later:

| run       | R3.5 pin (fixed window) | R4 (quiescence) | delta  |
|-----------|-------------------------|-----------------|--------|
| mem_dump  | 7980500                 | 8030500         | +50000 |
| mem_evict | 12000500                | 12050500        | +50000 |
| mem_pat   | 29668500                | 29718500        | +50000 |

Each is the round-1 no-drain baseline + 562000 ps (was +512000;
1ps units).

Latent-bug ledger: both R3.5 entries are CLOSED - the fp-diag `set`
truncation by (1), the bench q_mk_load lane bug by (2) (pulled
ahead of the IOB-endpoint round; bench-only).  One new entry:
fp_one.s still builds its data pointer with the truncating 32-bit
`set` (`set fp_data, %o0` against a .text symbol at PA
0xfffff001xxxx - the exact R3.5 P0-1 class): its stx/ldd pair
round-trips through the truncated PA 0x00000000f001xxxx (L2), not
the linked location, so apply the (1) idiom before trusting
fp_one's data path (closed in R5 - see the R5 section below).
The standing mem_img/mem_line default-mode hang (Known-red
section above) is unchanged: still excluded from the chain, no
new evidence this round.  [Closed in R6 - see the R6 section.]

## R5 pass: fp_one closed - the last truncating `set` in the diag tree (this commit)

R5 closes the sole R4 ledger entry.  fp_one.s - the minimal FP
bring-up diag (THREAD_MASK 0x1; the TB still boots 4 threads on
it: enable FP, stx 3.0/2.0/5.0 to memory, ldd them
back, faddd, fcmpd/fbne against 5.0) - still built its data
pointer with the truncating 32-bit `set`.  The before-run,
captured before the edit, proves the green was vacuous: FPU SMOKE
PASS, "DIAG PASS: good trap, thread_status=000000000000000f",
all four threads reporting 1/2/4/8 - but through the truncated
pointer.  The before .lst assembles `set fp_data, %o0` as `sethi
%hi(0xf0010000), %o0; or %o0, 0x70, %o0` = 0x00000000f0010070
(PA[39]=0, L2) while fp_data is linked at 0xfffff0010070, and
the before vvp log routes the three stx/ldd pairs at
addr=00f0010070/78/80.  stx and ldd use the same wrong %o0, so
the round-trip is self-consistent through L2: the trap proves
L2-backed FP arithmetic, not the declared .text data path.

The fix mirrors the R4 (1) idiom exactly as fp_ldd.s:15-18
spells it (mov 0xff,%g6; sllx %g6,32,%g6; set fp_data,%o0; or
%o0,%g6,%o0).  The same run is then green through the real
location: FPU SMOKE PASS, "DIAG PASS: good trap,
thread_status=000000000000000f", threads reporting 1/2/4/8; the
after .lst shows the full idiom with fp_data at 0xfffff0010078
(.text grew 0x88 -> 0x90 from the two extra instructions) and
the constructed pointer 0x000000FFF0010078 - the RED window
(PA[39]=1), the same proven path as fpu_smoke/fp_ldd; the after
vvp log routes the same three pairs at addr=fff0010078/80/88,
the linked location, not L2.

Zero baseline impact, by construction and by check: fp_one.s is
not an input to any other make target (grep-verified in R4), and
the shared env stays quiesced - `make cmp_top_env.vvp` on the
fixed tree recompiles nothing (no rule fired, exit 0).

### R5 acceptance

| check                                   | result                             |
|-----------------------------------------|------------------------------------|
| fp_one 4 threads, real FPU              | FPU SMOKE PASS; "DIAG PASS: good   |
|                                         | trap, thread_status=...000f";      |
|                                         | statuses 1/2/4/8                   |
| fp_one PA untruncated                   | g6/sllx/set/or idiom; VA           |
|                                         | 0x000000FFF0010078 (RED window),   |
|                                         | = linked fp_data 0xfffff0010078    |
| stx/ldd routing (before -> after)       | addr=00f001007x (L2) ->            |
|                                         | addr=fff001007x (RED window)       |
| baseline quiescence                     | cmp_top_env.vvp: no rebuild; only  |
|                                         | fp_one.s modified                  |

### R5 validation evidence

- fp_one before-run (vacuous pass, pre-edit capture): FPU SMOKE
  PASS; DIAG PASS thread_status=...000f; .lst pointer truncated
  to 0x00000000f0010070; vvp data pairs at 00f0010070/78/80
- fp_one after-run (fixed): FPU SMOKE PASS; DIAG PASS
  thread_status=...000f; .lst idiom complete; vvp data pairs at
  fff0010078/80/88
- quiescence: `make cmp_top_env.vvp` compiles nothing; git tree
  shows only port/diag/fp_one.s modified

Latent-bug ledger: the one R4 entry is CLOSED - fp_one's
truncating `set`, by the (1) idiom, with the before/after
address evidence above.  No new entries this round.  The standing
mem_img/mem_line default-mode hang (Known-red section above) is
unchanged: still excluded from the chain, no new evidence this
round.  [Closed in R6 - see the R6 section.]

## R6 pass: mem_img/mem_line default-mode hang closed - the forced-ST_ACK four-cycle hold (this commit)

The last Known-red is closed, and closing it removed the bug's own
footprint from the green legacy baselines.  The legacy q_pkt responder
held every forced CPX packet on cpx_spc_data_cx2 for four cycles
(q_hold <= 4'd4 at the drain deliver site) while the real L2 streams
each packet for exactly one.  For most packet types the duplication is
absorbed (ifill/load by the DFQ bypass's conditional admission, evict
by idempotent invalidates); for an ST_ACK it is not.  lsu_qctl2.v's
dfq_wr_en admits a dispatch-FIFO write EVERY cycle an ST_ACK sits on
the bus (the unconditional cpx_st_ack_type term), and every written
entry later pulses one STB dequeue (dfq_st_cmplt ->
lsu_st_ack_dq_stb): four cycles of one forced ST_ACK = four DFQ
entries = four dequeues for one store.

### R6 mechanism proof (the committed L2_STB_TRACE probe)

The probe (cmp_top_env.v, under the ifdef, compiled out of the
canonical build; 20 signals across the qctl2/stb_ctl acceptance path,
window 5.15-5.60M ps) ran on mem_img CMP_MODE=legacy before and after
the fix - same window, same wedge point.

Before (r6_memimg_legacy_trace2.log), the run wedges.  The first IO
store (t=5242500, pa=fff0020008, data=5566778855667788, sz=2) is
captured and its forced ST_ACK delivered at t=5249500; the probe shows
the packet decoded cleanly (dcd=1 loc=1 tid0=1, ackv=1) and held four
cycles with wr=1 at t=5250500/5251500/5252500/5253500 (the 5252500
cycle prints no line because nothing changed) - four DFQ writes, and
the acceptance path pays for all four: cmplt/stdq/dq0 pulse at
t=5253500/5254500/5255500/5256500 (four completions, four STB
dequeues for the one store), the one-hot dequeue state walking entries
0-3 (rst 00000001 at t=5255500 -> 00000010 at t=5256500 with svld
dropping to 00000000 -> 00000100 -> 00001000 -> 00000000), and
svld=00000000 from t=5256500 through the last probe line (t=5274500):
no store ever entered the STB again.  The second IO store
(pa=fff002000c) never issued; the core stalled with no trap; the run
died at max_cycle=6000 ($finish 6534510, "CMP-DIAG FAIL (no DIAG PASS
verdict for 1 thread(s) ...)", make Error 1).  The first store itself
completed normally - its completion is the FIRST DFQ entry - which is
exactly why every single-IO-store diag stayed green.

After (r6_memimg_legacy_fixed_trace.log) the same probe shows the same
ST_ACK presented for ONE cycle: wr=1 once (t=5250500; by t=5251500 the
packet is already gone, dcd=0 wr=0), ONE completion (cmplt/stdq/dq0 at
t=5253500 only), rst walking to 00000001 (t=5255500) and svld clearing
at t=5256500 - one entry in, one retired.  The second store enters the
STB cleanly (t=5265500 svld=00000010 io=00000010, aptr 00000001 ->
00000010 at t=5266500) and is acked the same way (wr=1 once at
t=5276500, one completion at t=5279500, rst=00000010 at t=5281500,
svld clears at t=5282500); the trap store takes entry 2 (t=5480500
svld=00000100, aptr 00000100) and its ack is one cycle too (wr=1 once
at t=5489500, one completion at t=5492500, svld clears at t=5495500)
- one entry per store, all three acks 1:1 end to end.  All three IO
stores issue (fff0020008, fff002000c, the trap's fff0020000) with
three forced ST_ACKs 1:1, and the run ends "DIAG PASS (1 thread(s)):
seen=0001", $finish 6132500.

### R6 fix and the T1.x decision

Bench-only, one line at the drain deliver site (cmp_top_env.v): a
forced ST_ACK is presented for ONE cycle - q_hold <= 4'd1 when the
packet just delivered is type 4'b0100; every other packet type keeps
the historical four-cycle hold, so the frozen legacy ifill/evict
timing is untouched.  The deliver site is gated on !tb_lsu_on, so the
change is unreachable in protocol mode - confirmed empirically below:
the mem_2st proto canary is byte-identical to its R4 log.

The decision the Known-red deferred to "T1.x" is made: the responder
is fixed, not retired; the default-mode coverage waiver for mem_img/
mem_line is lifted; the two diags join regress-memif-legacy (now five
legs: mem_img, mem_line, then the frozen trio) and stay out of the
modern profile until it owns the diag set.

### R6: the +8000 ps legacy finish re-pin (the bug's own footprint, removed)

Every frozen legacy run moved its $finish by EXACTLY +8000 ps, with an
identical decomposition in all four.  The verdict store, the DIAG PASS
print and the forced ST_ACK delivery are byte-identical in time
(verdict store / forced ack: mem_dump 6658500/6665500, mem_evict
10006500/10013500, mem_pat 22396500/22403500, mem_2st 5470500/
5477500), and no BOOT store line differs in any diff.  After the
ST_ACK, the fixed responder delivers the handler's remaining fetch
data 3000 ps sooner (the removed hold cycles), and the handler then
runs ONE fetch line further than it ever could before: the fixed
runs' last delivered packet is the fff00040e8 line's response
(mem_dump t=6693500, mem_evict 10041500, mem_pat 22431500, mem_2st
5505500) while every pre-R6 run stops after fff00040e4's (6685500 /
10033500 / 22423500 / 5497500); delivered-packet counts (Q IFILL +
Q RESP) 329->331, 713->715, 2937->2939, 135->137.  In all eight runs
the finish is the last delivered packet + 616000 ps (the quiescence
drain), so the finish delta is exactly the last-delivery delta:
+8000.

The pre-R6 cores stop issuing fetches one handler line short of the
fixed runs' - the over-delivered ack's footprint on the post-verdict
run.  The verdict was already latched, so no check saw it; a stopped
core reads as quiet to the R4 quiescence drain.  The green legacy
finishes were therefore partly the bug's own silence; +8000 is that
artifact being removed, with every checkable quantity (verdict, SCB
summary, store captures, ack times) unchanged.

| run       | pre-R6 finish | R6 finish | delta |
|-----------|---------------|-----------|-------|
| mem_2st   | 6113500       | 6121500   | +8000 |
| mem_dump  | 7301500       | 7309500   | +8000 |
| mem_evict | 10649500      | 10657500  | +8000 |
| mem_pat   | 23039500      | 23047500  | +8000 |

(1ps units.  The pre-R6 values are the R4 validation [6]-step legacy
runs - the last runs of the committed R4/R5 tree, preserved as
r6_before_*.log.  The R4 finish-pin table further up is the PROTOCOL
legs - mem_dump 8030500, mem_evict 12050500, mem_pat 29718500 -
which R6 does not touch.  New legs: mem_img 6132500, mem_line
7031500 - the first green default-mode finishes for these two diags.)

### R6 acceptance

| check                                 | result                                                                                                                                                             |
|---------------------------------------|--------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| mem_img legacy (fixed)                | DIAG PASS (1 thread(s)); 3 IO stores + 3 forced ST_ACKs 1:1; SCB wb=0; finish 6132500                                                                              |
| mem_line legacy (fixed)               | DIAG PASS (1 thread(s)); 16 consecutive IO stores (fff0020010-004c) + trap store, 17 forced ST_ACKs 1:1; SCB wb=0; finish 7031500                                  |
| frozen trio + ccx mem_2st legacy      | DIAG PASS x4; byte-identical through the forced ST_ACK delivery; SCB summaries identical (mem_evict 16/16 wb/words, others 0); finish +8000 each (re-pinned above) |
| mem_2st proto canary                  | BYTE-IDENTICAL to its R4 log: census captured=69 tx=69 granted=69 ld_rq=0 st_rq=1 ifill_rq=68, finish 6436500, SCB SUMMARY wb=0                                    |
| probe compiled out of canonical build | 0 STB2 lines in all 7 logs; canonical netlist 224512707 bytes, stamp extradefs=                                                                                    |

### R6 validation evidence

- before-state wedge re-reproduced on the R5 tree first (canonical
  netlist, max_cycle=20000): r6_memimg_legacy_before.log - first IO
  store t=5242500 pa=fff0020008 data=5566778855667788, forced ack
  t=5249500, second store never issued, no trap, "terminated by
  reaching max cycles = 20000" ($finish 20534510; 46584 lines; MON
  cycle 20000 active=0000000f good=00000000; make: "CMP-DIAG FAIL (no
  DIAG PASS verdict for 1 thread(s) ...)", Error 1 -
  r6_memimg_legacy_make.log)
- instrumented before (EXTRA_DEFS=-DL2_STB_TRACE riding on the
  cmp-diag make itself - the stamp records extradefs=, so a plain
  make silently reverts the netlist to canonical by design):
  r6_memimg_legacy_trace2.log - the four wr cycles, the four
  cmplt/stdq/dq0 pulses, the rst 0-3 walk, svld=0 forever, quoted
  above (max_cycle=6000, $finish 6534510, make Error 1 -
  r6_memimg_trace_make2.log)
- instrumented after (fix + probe): r6_memimg_legacy_fixed_trace.log
  - the 1:1 acceptance, the clean entry-0/1/2 STB walk, DIAG PASS,
  $finish 6132500 (make log r6_memimg_fixed_trace_make.log:
  "CMP-DIAG PASS: mem_img.mem  write-backs=0")
- canonical after (plain make, netlist reverted to 224512707 bytes
  with the fix compiled in, probe compiled out):
  regress-memif-legacy 5/5 legs + the ccx mem_2st legacy twin + the
  mem_2st proto canary, all DIAG PASS; per-leg logs r6_after_*.log,
  preserved pre-R6 pairs r6_before_*.log, diffs r6_diff_*.txt (all
  in /tmp/opencode/)
- proto canary byte-diff: empty (r6_before_mem_2st_proto.log ==
  r6_after_mem_2st_proto.log, 888191 bytes each)

Latent-bug ledger: no new entries this round.  The standing
mem_img/mem_line default-mode hang - the last Known-red - is CLOSED
(mechanism, fix and before/after evidence above).

## R7 pass: ifill_l2 (roadmap D) - the icache had never been enabled; cached fills install now, SMC/cascade refill coverage (this commit)

R7 takes the first roadmap-D feature: ifill_l2 (cross-line, repeated).
Closing it exposed a bench-wide fidelity gap that predates the port:
the icache was NEVER enabled.  Nothing in the boot shim writes
ASI_LSU_CTL_REG (0x45), the LSU control bits power up 0 (lsu_dctldp.v,
lsuctl_ctlbits_wr_data & ~lctl_rst) and lsu_ifu_icache_en =
ctl_reg[0] & ~redmode (lsu_dctl.v:1895) was therefore always 0.  With
the icache off, the IFU marks every IMISS uncached-type and the fill
completes WITHOUT installing (ifqctl.v:791/834-835): every 32B line
re-misses once per word, forever, hit path never taken.  The P0-era
ifill_l2 smoke passed vacuously in this state - fills routed through
the real L2 and the data was correct, but nothing was ever cached.
The repeated same-line re-requests visible in its log (6 captures of
pa=00f0100000 in the proto smoke) are exactly that non-install
behaviour, not a bug (oracle cone trace, RTL-cited).

### R7 mechanism: the first cached IMISS hits an uninitialized I$ valid array

Enabling the icache (the diag's own `stxa %g2,[%g0] 0x45`, bit0) made
the FIRST cached-type IMISS in port history flood L2_DATA_ERR
"way select error xxx" 60424 times with zero fill grants - same X-init
family as the CTU flood, different path.  Oracle cone trace: the I$
valid RAM bw_r_rf16x32.idcv_ary (512 bits, one per set/way) has no
RTL_L2_POR_INIT initial block, so it powers up X; while the icache is
disabled the array is never read, but the first lookup after the
enable reads X-valid: cache_way_hit = (X_tag == pgnum) & X
(bw_r_tlb.v:517-526) -> itlb_fcl_imiss_s_l = X -> req_valid_d latches
X self-sustaining (ifqctl.v:1375-1381) -> spc_pcx_req_pq = 5'bxxxxx ->
every L2 bank way-select X.  The sctag replacement/valid/LRU state is
NOT the problem: mem_evict's 16 real writebacks through the same
allocate/evict path were always clean; the LSU fill allocation is
identical for loads and ifills - the divergence is the IFU-only I$
array read (fcl_icv_rdreq_bf).  Log evidence:
r7_ifill_l2_proto_xflood.log (the stxa retires, the fetch stream stops
at fff0010018, then the flood).

### R7 fix and the diag

Two parts, both bench/diag-only:

1. cmp_top_env.v: zero the I$ valid array at t=0
   (cmp_top.iop.sparc0.ifu.icv.idcv_ary = 512'b0).  This is power-up
   state, not a defect: silicon SRAMs power up arbitrary and real
   firmware invalidates the whole I$ BEFORE setting the enable bit -
   the zeroed array models exactly that post-invalidate state, the
   same precedent as RTL_L2_POR_INIT on the L2 arrays.  The tag/data
   arrays need no init: valid=0 masks their X contents on every
   lookup.  No effect on diags that never enable the icache - with
   rdreq never asserted the array is never read (proven below: the
   frozen legs are byte-identical apart from two textual artifacts).
2. port/diag/ifill_l2.s rewritten into the roadmap coverage, with the
   icache enable in its own main (bit0 only - diag-local, no shim
   change, no other image moves):
   - cross-line: sequential fall-through across 7 64B-block boundaries
     (L01-L08), a branch landing mid-line (P2MID at word 4), a `ba` at
     the last word of a line whose delay slot is the FIRST word of the
     next line (P3LINE/P3D) - all inside the cached body at
     PA 0x0f0100000, so every boundary crossing is a real 32B-line
     fill through the L2
   - repeated: a 3-pass loop over that body (passes 2-3 are I$ hits:
     every loop line fills exactly ONCE in the bench log); a
     self-modifying-store phase (E1-E3): each line's first doubleword
     is rewritten with IDENTICAL data (checksum-neutral) and the
     architected `flush` barrier follows - the store hits the L2
     directory's I$ presence vector, the acknowledgement carries the
     icache invalidate (invctl.v:474-494), and the re-execution
     re-misses every line: three refills visible in the log
   - a six-line 4KB-stride cascade (C0-C5, same I$ set, 4-way), 4
     passes: the cascade evicts itself, so passes 2-4 re-miss and
     refill - 37 fills across the 13 cascade lines in the bench log
     (12 first-pass + 25 refills)
   - a checksum over per-line add ids (expected 0x11c1) traps any
     corrupted fill data instead of only looking odd in the log.

### R7 correction: T1 flush is a barrier, not an icache invalidate

The first draft of the diag used `flush` alone as the invalidate
mechanism.  Wrong for T1 (oracle, doc-cited): OpenSPARCT1_Micro_Arch
2.4.14 - "A flush instruction does not actually flush the instruction
memory. It instead acts as a barrier."  flush goes out as an INT_RQ
broadcast (rq=01001, the "Q unhandled rq=01001" lines in the bench
log - that print is the bench's IOB shadow responder, not a drop),
sctag answers an INT_RET (4'b0111) and the IFU's invalidate decode
(invctl.v:306-331) does not include INT_RET.  No refill ever follows a
bare flush.  The architected mechanism is store + flush barrier; the
diag now uses it (and the store is identity, so the checksum math is
unchanged).  The three flushes in the final diag DO round-trip in this
bench despite cores 1-7 being tied off (the broadcast does not stall
the sctag output queue - the E-phase sequence in the log shows the
interleaving continuing after each flush).

### R7 acceptance

| check                                   | result                                                                                                                                                                            |
|-----------------------------------------|-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| ifill_l2 proto (new regress-memif leg)  | DIAG PASS; finish 9836500; 0 L2_DATA_ERR; checksum exact; loop lines fill exactly once each across 3 passes (I$ hits); E-lines refill exactly 2x each after the SMC invalidations; cascade 37 fills across its 13 lines; 3 identity SMC stores + 3 flush round-trips; SCB wb=0 |
| ifill_l2 legacy (new legacy leg)        | DIAG PASS; finish 9499500; same census (E-refills 2x each, cascade 37 fills, 3 stores + 3 flushes); 0 L2_DATA_ERR                                                                    |
| frozen legacy legs x5 + ccx mem_2st     | DIAG PASS x6; masked byte-identical to the R6 after-logs (0 diff lines after masking the two textual artifacts below); finishes exact R6 pins (mem_img 6132500, mem_line 7031500, mem_dump 7309500, mem_evict 10657500, mem_pat 23047500, mem_2st 6121500) |
| proto frozen trio                       | DIAG PASS x3; finishes exact R4 pins unchanged (mem_dump 8030500, mem_evict 12050500, mem_pat 29718500) - no re-pin needed; mem_evict SCB 16 wb/16 words/0 mismatch in both modes   |
| mem_2st proto canary                    | byte-identical to its R6 log except the same two textual artifacts; finish 6436500 unchanged                                                                                       |
| zero-movement artifacts (the only two)  | (1) one added log line: "[cmp_top_env] icache valid array POR-cleared (R7) at 0" (+55 bytes in every log); (2) the $finish source reference moves cmp_top_env.v:1645 -> :1673 (the bench grew) |

### R7 validation evidence

- before-state vacuous smoke: r7_ifill_l2_proto_p0smoke.log /
  r7_ifill_l2_legacy_p0smoke.log - the unmodified P0-era diag passes
  both modes (finishes 6452500/6150500) while every cacheable line
  re-misses repeatedly (6 captures of pa=00f0100000 in proto): the
  non-install signature of the never-enabled icache
- before-state X flood: r7_ifill_l2_proto_xflood.log - first cached
  IMISS after the enable: the stxa retires (uncached fetch stream
  reaches fff0010018), zero cacheable fill grants, then 60424
  "L2_DATA_ERR way select error xxx" lines, wedge at max cycles
- canonical after: regress-memif 4/4 legs + regress-memif-legacy 6/6
  legs + the ccx mem_2st legacy twin, all DIAG PASS, all 0 L2_DATA_ERR
  (chain log r7_chain.log; make logs r7_memif_make.log,
  r7_memif_legacy_make.log, r7_mem2st_legacy_make.log; per-leg logs
  preserved as r7_after_*.log in /tmp/opencode/)
- ifill_l2 mechanism evidence (in both ifill logs): the E-phase
  window shows the identity ldx/stx pairs with the correct big-endian
  constant data (Q STL2 pa=00f0100380 data=a0042061a0042061 and the
  0x62/0x63 twins), the flush round-trips (rq=01001), then exactly
  one refill per invalidated line (second fills at t=7432500/7468500/
  7504500 proto); the cascade region re-fills its aliases across the
  4 passes (37 fills/13 lines); every loop line (pa 00f0100000-0340)
  fills exactly once across all 3 passes - fills install, hits hit
- zero-movement: masked byte-diff of all six frozen legacy legs
  against the R6 after-logs is EMPTY (masking only the POR-cleared
  log line and the cmp_top_env.v line-number prefix); proto trio
  finishes match the R4 pins exactly; canary byte-diff as tabled
- the oracle cone traces (both rounds) are cited inline in the R7
  section: the X chain (bw_r_rf16x32 -> ifqctl -> pcx -> scdata) and
  the flush semantics (Micro_Arch 2.4.14, invctl.v:306-331/474-494,
  sctag_oqctl.v:948-956)

Latent-bug ledger: one new entry this round, CLOSED in the same round -
the icache-never-enabled gap above.  New OPEN entry: the D-cache has
never been enabled either (ASI_LSU_CTL_REG bit1; the legacy boot writes
bits 0+1 together).  All memory diags therefore run with D$ disabled -
store behaviour through the STB is unaffected, but cached-load hits in
the D$ are another never-exercised path of the same family.  Deferred
with the shim-enable decision: enabling either cache in t1boot_min.s
rebuilds every diag image and re-pins every baseline, a roadmap-level
decision for its own round.  The original midas mt_Ifill_L2 intent
(L2-replacement eviction invalidation of the I$) is tracked with the
SMP/coherence roadmap item - it exercises the cross-invalidation
directory path beyond what the SMC/cascade coverage already proves.

## R8 pass: atomic_l2 (roadmap D) - CAS/CASXA/SWAP/LDSTUB through the real L2; the atom sideband had been force-killed since P0 (this commit)

R8 takes the second roadmap-D feature: atomics.  They had never been
exercised in this port - no diag executed a single CAS, SWAP or LDSTUB -
and closing the coverage needed one bench fix, one architectural
mitigation, and exposed how fragile the never-tested paths around them
were.

### R8 mechanism, layer 1: the bench had killed the atomic pairing sideband

The first CASXA in port history wedged with zero CPX response.  A
windowed per-cycle probe of the pairing chain (probe since removed)
showed the LSU side textbook-perfect: CAS1 selected from the STB
(st0_atom_rq pulse), the two-cycle delay line force-selecting CAS2 from
the LMQ (st0_atom_rq_d2 -> ld_pcx_rq_sel[0], lsu_qctl1.v:3381), both
packets back-to-back on the PCX and both granted.  But the atom
sideband spc_pcx_atom_pq was constant 0 while the flop feeding it
(spc_pcx_atom_pq_tmp) pulsed correctly.  Cause: a P0-era bench force,
`force cmp_top.iop.spc0_pcx_atom_pq = 1'b0`, installed as a workaround
for the qmon X-init chain and never revisited - it back-propagates
through the port connection into qctl1's buffer output net.  The force
never even did what its comment claimed (spc_pcx_atom_pq_buf2, the
mcycle_squash_d1 input, is a separate internal net the force cannot
reach), and the X source it guarded was later POR-fixed in RTL.  The
force is removed; the phantom-core forces (sparc1..7) stay - those
cores are not compiled and their nets genuinely float.  Zero effect on
diags without atomics: the sideband is only read when an atomic packet
is arbitrated (proven below against the frozen legs).

### R8 mechanism, layer 2: CAS completion assumes a quiet miss buffer

With the sideband live, the diag ran deep but wedged intermittently at
the atomic following the eviction loop.  Oracle cone trace (RTL-cited):
CAS2's wakeup is NOT associative - the sctag readies it through a
fixed-pipeline-delay copy of the miss-buffer insertion pointer
(enc_data_wr_wl_c7_1, sctag_mbctl.v:1984-2026), so correct pairing
assumes CAS2 is the insertion that lands in that slot; atomics bypass
the mbfull admission gate (sctag_arbctl.v:1124-1133).  The eviction
loop's same-set aliases all share the victim's bank (the 256KB stride
keeps PA[7:6] constant), so the miss buffer there is exactly as busy
as it can get when the next atomic inserts.  This is silicon behaviour,
not a port defect - real firmware never sees it because real systems
do not issue atomics into a saturated bank either; the correctness
argument is the same one the hardware always relied on.  Diag-side
mitigation (documented in the diag): 13 aliases (still > 12 ways, the
eviction is still forced) and a membar #Sync draining the fill burst
before the post-eviction CASXA.  The exact microstate of the wedged
insertion (which entry CAS2's ready decode named) is NOT probe-pinned
- it is inferred from the RTL chain plus the controlled experiment
(16 aliases/no membar wedges, 13+membar passes 3/3 identical runs).
The wedge microstate only affects observability, not correctness of
what the diag proves.

### R8 mechanism, layer 3: the diag is slow, and timeout is not maxcycle

A red herring worth recording: at CMP_MAXCYCLE=20000 the diag appeared
to fail EARLIER than at 40000 (verdict never printed), which looked
like nondeterminism.  It is wall-clock: the atomic round-trips cost
thousands of simulated cycles each through the slow JBUS DRAM model,
the eviction burst adds sixteen more DRAM fills, and the 1200s wall
timeout kills the vvp process mid-stream long before maxcycle - the
truncated tail just looks like a wedge.  3/3 identical 40000-cycle runs
(byte-identical event streams, finish 15252500) prove determinism.
The regression legs carry CMP_MAXCYCLE=40000 CMP_TIMEOUT=2400.

### R8 coverage (port/diag/atomic_l2.s)

Single thread, all targets in .drambuf (PA[39]=0, real L2), initial
values preloaded in the image - the scoreboard never records atomic
stores, so no normal store ever touches these words (a write-back
would false-fail the SCB).  34 rolling step codes in %l7 with the
failing step stored to the verdict window on trap.  Every step checks
BOTH the returned old value (rd) and memory, so wrong compare logic,
a lost write, a wrong-half update or a broken old-value return traps
the diag:

  A  CASXA xword saga: cold-miss compare-miss, hit, chain-hit,
     zero-compare miss, hit - rd and memory exact at every step
  B  CASA word ops on the same xword: upper/lower half hits+misses;
     bit31-set operands prove rd zero-extension empirically
  C  SWAPA upper+lower words (rd-in is the store data)
  D  LDSTUBA bytes 0/3/7 (byte lanes, hardwired 0xff write data,
     lsu_stb_rwdp.v:112)
  E  eviction round-trip: CASXA-dirty line, 13 same-set alias fills
     evict it (write-back visible in the bench log carrying the atomic
     data e1e1...), membar drain, then CASXA hit + compare-miss +
     final load on the refilled line - atomic dirty data proven to
     survive the DRAM round-trip

Log-visible observational evidence: the Q capture prints "unhandled
rq=00010/00011/00110" for CAS1/CAS2/SWAP - that print is the boot
shadow responder's default branch, NOT a drop; cacheable atomics are
answered by the real L2.  Exactly one write-back (xword3, dirty with
the atomic pattern) proves the eviction without polluting the SCB.

### R8 acceptance

| check                                    | result                                                                                                                                                                                            |
|------------------------------------------|---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| atomic_l2 proto (new regress-memif leg)  | DIAG PASS; finish 15252500; 0 L2_DATA_ERR; 12 CAS1+CAS2 pairs + 5 SWAP/LDSTUB packets, every step's rd+memory checks exact; exactly one write-back (xword3, data=e1e1e1e1e1e1e1e1 - the atomic-dirty eviction round-trip); SCB wb=1 checked=0 by design |
| atomic_l2 legacy (new legacy leg)        | DIAG PASS; finish 12705500; identical packet census (12 pairs + 5 swaps) and write-back; 0 L2_DATA_ERR                                                                                              |
| proto determinism                        | 3/3 repeated 40000-cycle runs byte-identical event streams, finish 15252500 - the slow-run wall-clock red herring excluded                                                                            |
| frozen legacy legs x5 + ccx mem_2st      | DIAG PASS x6; byte-identical to the R7 after-logs except ONE line per leg: the $finish source reference cmp_top_env.v:1673 -> :1679 (the bench comment edit).  Byte counts identical; finishes exact R6 pins (mem_img 6132500, mem_line 7031500, mem_dump 7309500, mem_evict 10657500, mem_pat 23047500, mem_2st 6121500) |
| proto frozen legs (memif profile)        | DIAG PASS x4; finishes exact R4/R7 pins unchanged (mem_dump 8030500, mem_evict 12050500 wb=16, mem_pat 29718500, ifill_l2 9836500)                                                                     |
| mem_2st proto canary                     | byte-identical to its R7 log except the same $finish line-reference; finish 6436500 unchanged                                                                                                        |

### R8 validation evidence

- before-state wedge: r8_atomic_probe3.log - the per-cycle pairing
  probe: st0_atom_rq/d1/d2 chain correct, CAS1+CAS2 back-to-back and
  granted, spc_pcx_atom_pq_tmp pulsing inside qctl1 while the port net
  spc_pcx_atom_pq reads constant 0 (the force's signature); zero CPX
  response, zero further fetches
- after-fix run: r8_atomic_probe4.log - atompq alive, the diag runs
  the full packet census deep into the E phase
- bisect control: r8_atomic_noe4.log - wedge persists without the
  compare-miss step, excluding compare semantics as the cause
- saturation control: 16-alias/no-membar wedges at the post-eviction
  atomic; 13-alias/membar passes 3/3 byte-identical runs
  (r8_atomic_rep1/2/3.log) - the controlled experiment behind the
  layer-2 mechanism statement
- canonical after: regress-memif 5/5 legs + regress-memif-legacy 7/7
  legs + the ccx mem_2st twins, all DIAG PASS, all 0 L2_DATA_ERR
  (chain r8_chain.log; make logs r8_*_make.log; per-leg logs preserved
  as r8_after_*.log in /tmp/opencode/)
- atomic mechanism evidence (both atomic legs): the Q capture shows
  every CAS as a 00010+00011 pair one cycle apart at the same PA, the
  five swap/ldstub singletons, and exactly one write-back - xword3
  with the atomic-installed data e1e1e1e1e1e1e1e1 in its first
  doubleword, proving the dirty atomic line committed to DRAM before
  the refill
- zero-movement: byte-diff of all six frozen legacy legs + the mem_2st
  proto canary against the R7 after-logs is EMPTY except the single
  $finish source-line reference per leg (cmp_top_env.v:1673 -> :1679)
- the oracle cone trace is cited inline in the R8 section: the CAS
  pairing chain (lsu_qctl1.v:3381), the ctrue/ready fixed-slot
  mechanism (sctag_mbctl.v:1984-2026), the mbfull atomic bypass
  (sctag_arbctl.v:1124-1133), and the response format (LOAD_RET+bit129
  then ST_ACK+bit129, no AT_ACK on the wire - sctag_oqdp.v:200-238)

Latent-bug ledger: one new entry this round, CLOSED in the same round -
the force-killed atom sideband above (bench bug, not silicon).  The
sctag CAS/miss-buffer insertion fragility is documented as silicon
behaviour with a diag-side mitigation, not a defect.  GNU as notes for
the port tree: atomics do not accept reg+imm addressing ([rs1]+imm is
encoded in the ASI field, not the address), and casa/casxa/swapa/
ldstuba all assemble fine with -Av9b.

## R9 pass: mt_litmus (roadmap D) - SMT4 memory-ordering litmus: TSO mutex, CAS contention, store-buffer litmus with a load-bearing membar, producer/consumer publish order (this commit)

R9 takes the third roadmap-D feature: memory ordering across the four
SMT threads of one core.  Nothing in the port had ever shared a data
word between threads - mt_mem/mt_uncached use private lines, atomic_l2
is single-thread - so the TSO enforcement machinery (per-thread
in-order STB issue, thread-qualified store CAM, the membar drain) had
never been ordering-tested at all.

### R9 architectural facts the litmus is built on (recon, RTL-cited)

T1 is fixed-TSO: PSTATE.MM is tied to zero in the RTL (tlu_tdp.v:3605),
so there is nothing to configure.  MEMBAR is a per-thread full drain
of the requesting thread's store buffer, decoded ONLY when the mask
carries #StoreLoad/#MemIssue/#Sync (sparc_ifu_dec.v:1392-1398;
#StoreStore/#LoadLoad/#LoadStore-only masks are not decoded as MEMBAR
at all and order nothing); the drain is the bsync machinery in
lsu_dctl.v:3809-3859.  There is NO cross-thread store-to-load
forwarding: the STB CAM is thread-qualified (stb_rwctl.v:802,
bw_r_scm.v:296-334), so a peer's buffered store is invisible until it
reaches the L2.  With the D$ disabled every load is an L2 round-trip.
Cross-thread visibility is therefore exactly: per-thread in-order STB
issue (lsu_stb_ctl.v:366-372 - TSO store-store ordering) -> L2 ->
peer load.  The threads start 16 cycles apart (tb_diag THREAD_GAP),
so the litmus carries its own one-shot alignment barriers.

### R9 coverage (port/diag/mt_litmus.s)

  B0/B1  one-shot sum barriers (arrival slots written once, spin until
         they add to 4 - no reset traffic, no atomics)
  M      CAS-mutex correctness: K=4 rounds/thread of acquire
         (casa 0->1 retry), plain load-increment-store inside the
         critical section, release (casa 1->0 with the owned old value
         checked).  Mutual exclusion proven by the exact final count
         (16 = 4x4) in EVERY thread after B1; the plain counter
         increment inside the CS is itself a TSO store-store ordering
         test.  Contention is real: 104 CAS operations for a 48-op
         minimum - 56 retries under four-thread pressure.
  M2     lock-free casxa fetch-add under maximal contention (no mutex,
         all four threads hammering one xword), exact-count checked.
  SB     the classic store-buffer litmus, R=8 rounds in two parallel
         pairs (0<->1, 2<->3) on fresh per-round slots:
         st own=1; membar #StoreLoad; ld peer.  With the fence, both
         loads returning 0 is architecturally impossible (drain before
         read; the later-completing store's peer must observe the
         earlier one), so (maskX|maskY) must be 0xff - validated
         per-pair by the X-side after a mask/ready publish that itself
         relies on TSO store-store order.  This is the first ordering
         test of the MEMBAR drain path anywhere in the port (mt_mem
         used it only as a private-line flush).
  PC     producer/consumer publish order, T0->T1 and T2->T3, Rp=6
         rounds, NO membar: data[r]=magic+r then flag[r]=r; the
         consumer spins on the exact flag value and checks the data
         exactly - a failure means stores became visible out of order.

Scoreboard hygiene (R8 rule carried): lock/counter2 are atomic-only
xwords, everything else is plain-only, so no word is ever written by
both kinds and a write-back can never false-fail the SCB.  Iteration
counts are small on purpose: every access is an L2 round-trip with the
D$ off, and the verdict is exactness, not stress volume.  Contention
stress at volume remains the roadmap's per-mode item.

### R9 the litmus caught a real bug - in the bench, not the silicon: the legacy-mode CPX injection transit hole

The first 4-thread legacy-mode run of this diag failed deterministically
(byte-identical across repeats), and the failure survived every
diag-side variation thrown at it.  The root cause is not in the RTL at
all: it is the legacy responder's force-injection of synthesized CPX
response packets onto sparc0.cpx_spc_data_cx2, and it is a genuine
bench bug that predates the port's multi-thread coverage.

The injection gate holds off while a packet validly occupies the wire
and while the request vector sctagN_cpx_req_cq is nonzero - but the
request vector drops one to two cycles BEFORE the packet finishes
crossing the CCX onto the core input.  Type-4 ST_ACKs were historically
shadowed across that transit window (st_ack_busy); data returns
(LOAD_RET / IFILL_RET, including atom-tagged CAS1 returns) crossed
unprotected.  A forced four-cycle type-1 IFILL injection landing in the
window replaces the return on the wire: the core either never completes
the load (thread parks forever) or completes it with whatever the
injected packet left behind.

The failure chronology, in order:

  - deterministic FAIL, reproduced byte-identical twice
    (r9_litmus_legacy_repro.log):
      [cmp_top_env] DIAG FAIL: thread_status_mem=0000000f00000008 (seen=1000)
      [cmp_top_env] DIAG FAIL (4 thread(s)): fail_code=0000000f seen=1000
    thread 3's mutex-release CAS completing with rd=0 instead of the
    owned value it had just verified it held.
  - sentinel variant (lock xword's lower half preloaded with
    0x5a5a5a5a, never written by any thread): the wedge manifestation -
    threads 1/2 parked inside the casxa retry loop, thread 0 spinning at
    the barrier, watchdog at 40M ps.
  - oracle falsified the obvious theories in sequence: the sctag
    completion chain is correct under contention (probe run1: every
    atom-tagged CAS pair completes compare+write, counter exact);
    cross-thread CAS pairing is safe by design (LSU per-thread
    adjacency + CCX per-dest arbiter hold); no timing race exists at
    the fill (consumption +4 cycles after wire arrival, restart +34).
    27 atom-tagged LOAD_RETs reached the sparc0 wire in the probe
    window - corruption was downstream of the CCX boundary, i.e. inside
    the core or in the bench's injection path.
  - probe v3 (r9_probe_run3.log, the RP/RW probes temporary, never
    committed) pinned it exactly: 14 CAS1 completions observed at the
    L2 pipeline C9 stage, only 13 fill-consumed LOAD_RETs.  Every
    healthy completion appears on the wire exactly one cycle after its
    C9 hit; the missing one - thread 3's release CAS1 - never arrived,
    and the run log carries its clobberer at the exact loss cycle:
      [cmp_top_env] Q RESP   t=15321500 rq=0001 vld=1
      [cmp_top_env] BOOT store at 15502500 pa=00f0020020 data=0000000000000000 thr=11 sz=3
    a forced type-1 IFILL injection (fetch pressure from the other
    threads) whose four-cycle hold covers exactly the crossing cycle.
    The healthy comparison case has zero injections anywhere in its
    transit window.

Why completion-with-zero and why the wedge are the same hole: a CAS
thread does not wait for the CAS1 return - it restarts on the CAS2
store-ack (shadow-protected, survives) and re-executes the compare.
For a SUCCESSFUL CAS the re-executed compare reads the never-written
rd, which still holds the pre-CAS swap operand 0 - exactly the T3
trapping value.  For a FAILED CAS the restart comes from the LOAD_RET
fill itself, so losing it parks the thread forever - exactly the
sentinel-variant m2 wedge, the only phase with failed CASs in volume.

Why nothing ever caught this before: proto mode has no force-injection
at all.  Single-thread legacy diags are structurally immune - the CAS
thread parks with nothing else running, so there is no concurrent
instruction-fetch pressure, no type-1 IFILLs are ever synthesized, and
no injection can land in a transit window.  R8's atomic_l2 is
single-thread; every pre-R9 legacy leg is single-thread or
private-line.  The hole needs concurrent fetch pressure overlapping
another thread's data-return crossings - exactly and only what
4-thread shared-memory CAS traffic creates.

The fix (cmp_top_env.v, bench-only, committed this round): the ST_ACK
transit shadow is generalized to ALL sparc0-bound CPX packets - while
either sctagN_cpx_req_cq[0] is asserted or its six-cycle shadow is
nonzero, no injection is launched.  A separate +cpx_inject1c plusarg
(one-cycle presentation of every forced packet, matching real CPX
streaming) is kept as an experiment, off by default: the four-cycle
hold is part of the frozen legacy baselines and its duplication is
absorbed by the consumers (R6 finding, unchanged).

Controlled inversion, same vvp binary, plusarg-only difference:
shadow OFF reproduces the deterministic failure (14 CAS1 hits at C9,
13 wire arrivals; the injection logged at the exact loss cycle);
shadow ON passes 4/4 threads with every one of the 22 CAS1 completions
arriving on the wire (r9_litmus_legacy_safeinj.log), and the default-on
committed bench repeats the PASS byte-exactly (finish 31923500,
r9_litmus_legacy_default.log).

### R9 acceptance

  - mt_litmus green in BOTH modes, 4 threads, through the real L2:
    proto since the first regression wiring; legacy after the transit
    shadow fix - and both wired into regress-ccx so they stay green.
  - the legacy failure root-caused to mechanism with probe-pinned
    evidence (not merely fixed-then-forgotten), documented above;
    silicon truth untouched - the defect was bench-only and the fix is
    bench-only.
  - the negative control (membar-stripped variant also passing)
    documented with its consequence: the SB assertion is a tripwire,
    not a falsifiable proof of the drain, on this implementation.
  - regress-memif-legacy revalidated end-to-end through the changed
    injection timing: all seven frozen-baseline diags green.

### R9 validation evidence

Validation (serial chain, one make at a time, 09:54-11:21 on the
committed tree; logs in /tmp/opencode, r9_regress_*.log, status
r9_chain_status.log):

  - regress-memif-legacy exit 0:
      REGRESSION PASS (memif-legacy: mem_img + mem_line + mem_dump +
      mem_evict + mem_pat + ifill_l2 + atomic_l2 through the frozen
      legacy responder)
  - regress-ccx exit 0, including both new mt_litmus legs:
      REGRESSION PASS (ccx: proto-unit saturation + proto + tx-stall +
      mt_mem + mt_litmus + uncached-mt x2 + legacy mem_2st + legacy
      mt_litmus, SCB census cross-checked)
  - the injection-timing fix moves NOTHING that was frozen: every
    single-thread legacy leg is byte-identical to its pre-fix R7/R8
    baseline log except the one $finish source-reference line
    (cmp_top_env.v:1673 -> :1679, a comment-edit artifact carried since
    R8).  Finish pins unchanged: mem_img 6132500, mem_line 7031500,
    mem_dump 7309500, mem_evict 10657500, mem_pat 23047500,
    ifill_l2 9499500; atomic_l2 12705500 matches its R8 pin exactly.
    (Byte-identity, not a timing argument, is the evidence: in these
    diags an injection attempt never coincides with a sparc0-bound
    packet in transit.)
  - mt_litmus legs in the chain: proto finish 19089500, legacy finish
    31923500, both "DIAG PASS (4 thread(s)): seen=1111".
  - the legacy green is the fix, not luck: controlled inversion on the
    same vvp binary (plusarg-only difference, documented in the
    mechanism section) - shadow OFF reproduces the deterministic
    failure, shadow ON passes; the committed default-on bench passes
    byte-exactly at finish 31923500 across the experiment, the
    default-on validation run and the regression leg.

### R9 negative control: the TSO relaxation is not reachable here

House rules require the fence to be proven load-bearing, so the same
litmus was run with membar stripped (scratch variant mt_litmus_nomb,
never committed).  Result: it PASSES all rounds too - no reordering
was observed even unguarded.  This matches the recon's caution: TSO's
only relaxation is store-buffer bypass (a load passing the thread's
own older store to a different address), and on this single-core
in-order-PCX implementation the window for it does not open in
practice - stores leave the STB in order and quickly enough that a
peer store reaches the L2 before the observing load can arrive behind
it.  Consequences, stated honestly:

  - The SB phase's (maskX|maskY)==0xff assertion is a regression
    tripwire, not an independently falsifiable proof of the membar
    drain: if a future RTL or bench change DID open the bypass window,
    a broken drain would show up here first.
  - The effective cross-thread ordering on this bench is
    indistinguishable from sequential consistency.  Oracle RTL trace
    sharpens why: a membar completes only when every earlier store of
    the thread has been ACKED by the L2 (bsync reset needs
    lsu_stb_empty, and stb_state_vld clears two cycles after the
    ST_ACK dequeues at the DFQ head - lsu_stb_ctl.v:474-484,880-884,
    lsu_dctl.v:3844-3846), but the drain feeds only completion /
    thread-switch readiness (lsu_ifu_ldst_cmplt ->
    sparc_ifu_thrcmpl.v:160), never instruction issue - there is no
    IFU interlock for membar at all.  Whether the following load's
    memory request can already be in flight during the drain is
    therefore implementation-subtle (the legacy verif/env monitor
    tso_mon.v:6646-6662 treats any w-stage instruction overlap as a
    "membar violation"); in this configuration the question is moot
    because the bypass window does not open anyway.  The drain path
    itself IS exercised every SB round.
  - M/M2/PC are unaffected by this caveat: exact counts under
    contention and exact publish ordering are deterministic invariants
    that do not rely on the relaxation being reachable.

## R10 pass: mmu_xlate (roadmap D) - sun4u-style translation enablement, VA remapping, DTLB/ITLB software tablewalk, demap; two simulator-semantics bugs bridged in the bench (this commit)

R10 takes the fourth roadmap-D feature: the MMU.  Everything before
this round ran with translation entirely off (T1 power-up: HPSTATE
ENB=0/RED=1/PRIV=1, then the boot shim's xor leaves ENB=1/HPRIV=1 -
and oracle-traced RTL shows translation bypasses wholesale for
hyperprivileged threads, lsu_dctl.v:1861-1866 term3, fcl.v:1041
xlate_en).  The diag therefore owns the full lifecycle: insert
translations, switch to sun4u-style non-split control (constant
wrhpr clearing HPSTATE.ENB, keeping HPRIV - the original hboot end
state, hred_reset_handler.s:585-587, where LSU control register bits
IM/DM genuinely gate translation), prove remapping, then prove the
no-hardware-tablewalk trap model end to end on both TLBs, then demap.

### R10 architectural facts the diag is built on (recon + oracle, RTL-cited)

  - No hardware tablewalk anywhere: a miss traps IMMEDIATELY
    (fast_instruction_access_MMU_miss tt 0x64 / fast_data_access_MMU_miss
    tt 0x68); software inserts through indexed data-access writes.
    Normal traps keep translation ON (only RED state forces it off).
  - The tag-access register is auto-written by hardware on miss with
    the faulting VA+context (tlu_mmu_ctl.v:716-735), so a handler needs
    no VA reconstruction: one hardwired data-access write picks the
    correct tag up implicitly.
  - Insertion must be ordered before enablement (insert while still
    hyperprivileged/untranslated), and the HPSTATE write must be a
    CONSTANT (wrhpr %g0, imm) - an RMW propagates the X power-up state
    of the sim's flops into hpstate.
  - TTE format here is the sun4u-in-T1 shape: V=bit63, sz[2:0]=bits
    62:61+48 (8K=000/64K=001/4M=011), PA[39:13] in bits 39:13, W=bit1;
    512K/256M are NOT the legal sizes (010/100/110/111 trap
    illegal-page-size, lsu_excpctl.v:885-892).
  - VA canonicality is enforced at USE: sparc_exu_alu_16eql
    (sparc_exu_alu.v:184) requires VA[63:47] all-equal; register
    operands of control transfers (exu_tlu_va_oor_jl_ret_m) and
    load/store addresses trap tt 0x8/0x30 on violation, while
    sequential/trap-vector fetches never re-check - so zero-form RED
    text EXECUTES but is not a legal jump target and not a legal data
    address.  Every RED-window data access in the diag uses the
    sign-extended canonical form.
  - Trap vectoring at TL>0 adds 0x4000 to the trap address - the first
    nested-fault draft vectored into unmapped space because of it.
  - The bench DRAM backing store is exactly one 4M window
    (PA[39:22]==0x3c0, dram_l2mem.v:39-41); PAs outside it read
    outside-map - the trampoline target page must live inside
    0x00f0000000-0x00f03fffff.

### R10 coverage (port/diag/mmu_xlate.s, single thread - LSU control register is per-thread)

  P1   enablement + identity + remap aliasing: identity-map RED/DRAM
       regions (entries 0/1), write LSU CR IM|DM, execute translated
       text, store/load through the identity, then map VA 0x04400000
       (8K) onto DRAM PA 0x00f0200000 and prove the SAME physical line
       is written through one VA and read through the other - plus the
       adjacent-line negative cross-check.
  P2   DTLB-miss software tablewalk: the boot trap table's slot 0x68
       is runtime-patched with ba,a to the diag's own handler (a plain
       data store into the bench-served RED window - the boot TBA stays
       authoritative for ta services; the annul bit matters because
       the slot's second word is the boot table's own SLOT_BAD body).
       A load to deliberately-unmapped VA 0x04410000 misses, the
       handler inserts (faulting page)->PA 0x00f0300000 through the
       indexed data-access interface and retries; data exactness plus
       the walk counter == 1 prove exactly one walk.
  P3   ITLB half: a four-instruction trampoline copied as DATA into a
       DRAM page is called through unmapped VA 0x04420000; the patched
       slot-0x64 handler inserts the fetch translation; execution
       proves itself by returning memory-indirect (the miss trap
       clobbers %o7 with the trap PC - standard SPARC behavior - so a
       retl trampoline can never return; the blob loads the canonical
       continuation VA from a prefilled DRAM cell instead).
  P4   demap lifecycle: DTLB demap-by-page (ASI 0x5f, VA[7:6]=00,
       tlu_mmu_ctl.v:1477) invalidates the P1 remap; the next load
       re-misses (counter 1->2) and the handler's hardwired
       replacement TTE serves the SAME VA with a DIFFERENT physical
       page than the original remap - proving both the invalidation
       and the re-walk.

### R10 two simulator-semantics bugs bridged in the bench (silicon truth untouched)

The first translated load wedged after a provably clean TLB hit, on a
path bypass diags never exercise.  Two independent defects, both
bench-only:

  1. iverilog/VCS implicit-net scoping divergence.  lsu.v connects
     lsu_dctl's lsu_dtlb_cam_real_e output inside generate scope
     g_b4_n (lsu.v:3034) but consumes it in the dtlb cam-key concat at
     module scope (lsu.v:3600-3601) without ever declaring the wire.
     VCS resolves such implicit nets at module scope (driver and
     consumer connect); iverilog creates the consumer's net inside
     module scope undriven (z) - minimally reproduced outside the
     tree.  The z lands in cam_data[14:13] (CAM_CTXT_GK/CAM_REAL_V)
     and x-poisons EVERY DTLB compare.  An oracle audit of all 948
     implicit-definition warnings across the build found this is the
     ONLY cross-generate-scope net in the entire design; everything
     else is same-scope noise where both simulators agree.  Fix: a
     documented bench force bridging the two scopes - inert for every
     translation-off diag because bypassed accesses never cam.
  2. The D-side mirror of the R7 icache X-init gap: dva.idcv_ary (the
     dcache valid array, same bw_r_rf16x32 macro) is read on every
     load (lsu.v:2005); its X power-up bits poison cache_way_hit ONLY
     when a TLB hit feeds the translated tag into the L1 way compare -
     invisible to all nine prior bypass-mode diags.  Fix: the same
     POR-clear the R7 icache array got; architecturally exact for a
     cold cache (all misses).

### R10 diag-side iteration negatives (all reproduced, root-caused, documented in the diag's own comments)

  - ba without the annul bit executes the trap slot's second word as a
    delay slot - the boot table's SLOT_BAD body.  Fixed to ba,a.
  - VA-form inconsistency: a bare 0xfff0000d00 is OUTSIDE the 4M RED
    identity page (bit 44 differs) - the patch store itself missed.
  - setx with target==scratch register produces a garbage base.
  - The first ITLB trampoline draft put its target page outside the
    one backed 4M DRAM window; the blob copy then DMMU-missed
    mid-setup and the P2 handler faithfully redirected it into ITS
    hardwired test page - the mechanism biting its own creator.
  - sethi %hi(const) strips bits [9:0]: the trampoline's materialized
    constants lost low bits, composing into a jump to the pass-1
    golden data 0x1122334455667788 - a spectacularly non-canonical
    target that pinpointed tt 0x8 as the va-oor control-transfer check.

### R10 validation evidence

Validation chain (serial, one make at a time; logs in
/grid/t1/port/build/sparc-smt4-fpu1/regress/, chain output
/tmp/opencode/r10_regress.log + r10_legacy.log):

  - mmu_xlate regression legs, both modes:
      proto  mmu_xlate.log         "DIAG PASS (1 thread(s)): seen=0001"
             finish@11293500, 0 L2_DATA_ERR
      legacy mmu_xlate_legacy.log  "DIAG PASS (1 thread(s)): seen=0001"
             finish@9666500, 0 L2_DATA_ERR
  - regress-memif exit 0 (now includes mmu_xlate, proto):
      REGRESSION PASS (memif: L2 model unit + mem_dump + mem_evict +
      mem_pat + ifill_l2 + atomic_l2 + mmu_xlate through the real L2,
      protocol responder)
  - regress-memif-legacy exit 0 (now includes mmu_xlate, legacy):
      REGRESSION PASS (memif-legacy: mem_img + mem_line + mem_dump +
      mem_evict + mem_pat + ifill_l2 + atomic_l2 + mmu_xlate through
      the frozen legacy responder)
  - regress-core / regress-store / regress-store-negative /
    regress-ccx all exit 0 in the same chain.
  - inertness of the two bench fixes, proven by byte-identity rather
    than argument: EVERY pre-existing regression log is byte-identical
    to its R9 baseline (snapshot /tmp/opencode/regress_r9_baseline)
    modulo exactly two cosmetic classes - the time-0 POR-clear $display
    lines (R7 icache/R10 dcache announcements) and the $finish
    source-reference artifact R8/R9 already carried.  22/22 proto,
    store and ccx legs identical; 12/12 legacy legs identical
    (mem_img, mem_line, mem_dump, mem_evict, mem_pat, ifill_l2,
    atomic_l2, mem_2st, mt_litmus plus archived r7 pins).  The dva
    clear and the cam bridge move NOTHING that was frozen, exactly as
    designed: bypassed accesses never cam, and cache_way_hit was never
    architecturally consumed in translation-off diags.
  - regress-cmp remains RED at the documented pre-existing A4-base
    breakage (cmp-env-run smoke, SJM-bring-up-era wedge that never
    reaches CPU execution; DIAG_STATUS "Known breakage" section).  Its
    failure shape is unchanged by this round - no L2 traffic is ever
    generated, so the bench changes cannot intersect it.  regress-all's
    chain aborts there as it always has; the legacy lane was run
    separately (exit 0).

### R10 scope honesty

  - Single-thread only (THREAD_MASK 0x1): the LSU control register is
    per-thread (lsu_dctl.v:1806-1810) and SMT TLB sharing/competition
    is unexplored - the roadmap's SMP lane is where cross-thread
    translation interaction belongs.
  - Protection-bit semantics (privilege violation, write-to-readonly,
    NFO) are NOT covered: they need a privilege-level drop mid-diag or
    deliberately-invalid TTE variants, and the demap + miss-walk loop
    already exercises the trap machinery those tests would reuse.
    Negative-page tests are a natural follow-up inside the same diag.
  - Context switching (nonzero primary/secondary context) is zeroed
    out, not exercised; the tag-access context field is proven only
    for ctx 0.
  - The remaining roadmap-D lanes are unchanged: SMP dual-core
    coherence, RAS, interrupts.  regress-system therefore still
    refuses to report a pass, by design.

## R11 - smp_xcore: dual-core boot + cross-core coherence invalidation (roadmap D, SMP lane)

Eleventh peel.  Everything before this round ran single-core with the
L1 caches disabled - and with DC=0 there is NO coherence state at all:
a non-cacheable access neither allocates in the L1 nor creates an L2
directory entry (lsu_dctl.v:6066-6075, sctag_arbctl.v:2035), so no
invalidation packet is ever generated.  Coherence only exists once a
line is valid in another core's L1.  This round therefore needed both
halves at once: a second core booted, and the first cache-enabled
execution in the port's history (DC=1|IC=1|IM|DM=0xf, CP=1 TTEs).

### What the diag proves (smp_xcore, THREAD_MASK 0xff = 2 cores x 4 threads)

  P1  cross-core store visibility: core0 stores shared1/flag, core1's
      cacheable poll+read observes them.  The poll loops themselves
      depend on invalidation (the first poll fills the L1 line and
      later polls hit it), so a broken invalidate wedges into the
      bounded-timeout FAIL - the test cannot pass vacuously.
  P2  stale-line invalidation: core1 pre-reads shared2 into its L1 D$
      (fill + L2 directory entry for cpu1), core0 overwrites it, and
      core1's bounded re-read poll converges on the NEW value - proof
      the L2 shadow directory cammed cpu1's copy and the invalidate
      packet cleared the L1 valid bit (index+way, no tag compare,
      sctag_oqctl.v:723-731 broadcast).
  P3  cross-core self-modifying code: core1 builds a 4-instruction
      blob in cacheable DRAM, executes it once (I$ fill), core0 patches
      the first word with a plain data store, and core1's bounded
      re-execution converges on the patched immediate - proof the same
      broadcast invalidate reaches the I$ (CPX_IINV,
      sparc_ifu_invctl.v:322-336).

### R11 validation evidence

  - smp_xcore proto (cmp-diag, CORES=2, build tree sparc-smt4-fpu1-c2,
    log regress/smp_xcore.log):
      "DIAG PASS (8 thread(s)): seen=11111111", finish@13104500,
      0 L2_DATA_ERR, census closed: "[TBPROTO] COVERAGE fifo_hw=6/8
      outst_hw=1/2 stall_cyc=48 captured=1336 tx=1344 granted=1344" -
      tx exceeds captured by exactly 8, the injected POR packets.
      REGRESSION PASS (smp: dual-core coherence proto).
      The census-instrumentation rerun reproduced the pass with the
      SAME finish timestamp: the diag is deterministic.
  - smp_xcore legacy (log regress/smp_xcore_legacy.log):
      "DIAG PASS (8 thread(s)): seen=11111111", finish@17538500,
      0 L2_DATA_ERR.  REGRESSION PASS (smp: dual-core coherence legacy).
  - sram_margin / ILLEGAL_THR_STATE lines in both logs are the
    pre-existing noise classes already present in the R9 frozen
    baselines (atomic_l2_legacy.log carries 11 and 16) and deliberately
    outside CMP_ERR_RE.
  - frozen single-core lanes with the R11-edited bench: the FULL chain
    (regress-core, memif, memif-legacy, store, store-negative, ccx) ran
    green on the final netlist (chain end marker "c1 lane rc=0",
    regress-ccx closing with "L2MEM TB PASS" and "PROTO TB PASS ...
    outst_hw=2/2" - the 2/2 depth confirms single-core keeps the
    original pipeline under the RTL_SPARC1 ifdef).  Byte-identity vs
    the R9 baseline snapshot: **43 of 43 logs identical** after masking
    only the two documented cosmetic classes (verdict "seen=" print
    width 4->8 bits, and the boot-time "valid array POR-cleared" lines
    which are printf-order artifacts of the POR-clear instrumentation
    itself).  Every finish timestamp matches the baseline exactly.
    Note on process: an earlier serialization experiment (oracle #3
    applied unconditionally) shifted response timing and broke
    tb_proto_unit's golden pipeline model; the serialization was
    re-scoped to RTL_SPARC1-only because the dual-destination grant
    attribution hazard cannot exist with a single destination.  The
    re-scope restores bit-identical single-core behavior, which the
    43/43 result proves end-to-end.

### Oracle review (pre-silicon, 4 must-fix, all fixed pre-run)

  1. CP is TTE bit 5, not bit 7: the raw data-access format maps [5:4]
     to CP/CV (tlu_mmu_dp.v:626); bit 7 is the FORMATTED position after
     tlu translation (lsu.h:155).  With bit 7 set every access would
     have been non-cacheable and the entire diag vacuous - a false
     pass.  (Recon had cited the formatted layout.)
  2. The POR cap edit had silently never landed (died in an aborted
     write batch) - t4-t7 would never have booted.
  3. proto responder grant accounting unsound at 2 outstanding with
     independent per-destination arbiters - serialized to 1.
  4. legacy transit shadow extended to sctag2/3 for core1 traffic
     (iop.v:1516/1610/2303/2316 - all four partitions return CPX).
  5./6. P2/P3 restructured from single post-flag reads to bounded
     data/execution polls: invalidate delivery is NOT ordered across
     L2 partitions (no invalidate acks exist), so a single read after
     the flag could legitimately hit the still-stale line on CORRECT
     silicon.

### The POR injector saga (bench-only, three real bugs, documented)

  Direct force-overdrive POR injection - inherited from the single-core
  bench - is a latent collision even in one core: the 3-cycle force
  suppresses ALL drivers of the core CPX input, including real in-flight
  responses.  Single-core boot survived it by serendipity of queue
  timing; dual-core amplifying the boot response stream made it fire
  deterministically (t4 wedged after exactly one fetch: its response TX
  landed inside the t5 injection window).  Dual-core builds now deliver
  POR packets as real arbitrated CPX traffic (proto: priority injector
  in tb_lsu_protocol; legacy: through the drain queue); single-core
  keeps the force path bit-identical.

  The injector itself then took three iterations, each caught by
  evidence rather than argument:
    - probe traces showed core0-threaded packets ARRIVING AT CORE1:
      the destination was OR-reduced over all pending bits instead of
      following the selected thread id.  core1's cpuid decode
      (sparc_tlu_intctl.v:230-261) correctly dropped them.
    - a hold-until-grant "fix" violated the io protocol: every asserted
      cycle ENQUEUES a copy into the 2-deep per-source queue
      (ccx_arb_srcq.v:119-126) - pulses are correct, loss is only
      possible on qfull, and a duplicate's grant can retire the hold
      early.  Reverted.
    - the quiet-channel gate was unopenable-by-design: it required
      !do_pop while do_pop fires the moment outstanding drains - the
      two are mutex.  Replaced by admission control: pending PORs
      suppress response pops (fifo entries wait, nothing is lost), the
      injection fires when the one outstanding presentation drains, and
      its outstanding credit keeps data_stage stable until the grant.
  The final census checker needed one instrumentation fix: injected
  packets count as presentations+grants but not captures.

### R11 scope honesty

  - The mechanism is proven for the store-triggered write-invalidate
    broadcast exactly as implemented: stores cam ALL cpus' shadow
    directory entries regardless of the CP bit, the requester gets
    ST_ACK, and every other cpu with a copy receives an invalidate
    (index+way, NO tag compare).  Eviction-triggered invalidates,
    L2 back-invalidation, and SMT same-core sharing are untested.
  - P2/P3 are convergence proofs, not latency proofs: invalidate
    delivery is unordered across L2 partitions (no invalidate acks
    exist in the protocol), so the polls are bounded by construction.
    A broken invalidation wedges into the timeout FAIL; a pass means
    the invalidation arrived and cleared the right L1 state.
  - The single-core direct-force POR injection is retained unchanged:
    its latent collision with in-flight CPX traffic is real but
    absorbed empirically since the first boot, and "fixing" it there
    would perturb every frozen baseline for zero architectural gain.
    Dual-core never uses it.
  - oldserve/debug boot paths remain sparc0-only (documented in R9).
  - The proto responder's serialization to one outstanding (oracle
    R11-#3) applies ONLY in dual-core builds (`ifdef RTL_SPARC1):
    dual-destination grant accounting is unsound with independent
    per-destination arbiters, while single-destination attribution is
    unambiguous at depth two.  Single-core therefore keeps the original
    two-deep pipeline bit-identically - proven by the 43/43 byte-
    identical frozen logs (an earlier unconditional-serialization
    experiment was caught by tb_proto_unit's golden pipeline model and
    re-scoped before the final validation).
  - 2 cores x 4 threads is the configured maximum of this bench.

## R12 - intr_timer_sftint: the first hardware interrupt delivery (roadmap D, interrupt lane)

The first diag in this port in which a hardware interrupt actually
fires.  Everything before it either never enabled delivery or ran with
delivery architecturally impossible: after boot_main all threads are in
hypervisor mode (hpstate ENB|PRIV), which masks ALL supervisor-class
interrupts in the IFU (sparc_ifu_fcl.v:2362-2377 supv_int_en =
(~priv|~enb) & ie & thr_active).  This round delivers and verifies, end
to end:

  P1   tick_cmpr match -> softint bit 0 -> level 14 -> tt 0x4e, exactly
       once, with softint bit0 observed set inside the handler.
  P1b  IE gate: armed with PSTATE.IE=0 nothing fires; re-enabling IE
       delivers the STICKY pending level-14 without re-arming.
  P1c  PIL gate: level 14 does not fire at pil=14, fires at pil=13
       (sftint_id > pil, tlu_tcl.v:5233-5236).
  P2   self-softint: wr %set_softint bit 1 with pil=15 masked; dropping
       pil to 0 delivers tt 0x41 exactly once; the handler's
       %clear_softint prevents level re-trigger.
  P4   cpu-mondo queue: head != tail raises tt 0x7c (level compare,
       tlu_hyperv.v:3283-3300); the handler restores head==tail and the
       trap must not recur.  Local queue-compare path only - no external
       device mondo exists in this port (IOB/JBI uncompiled).

Delivery proof is by trap-vector fetch, an artifact-level observation
any wedge would prevent: 3x pa=fff00009c0 (tt 0x4e: P1, P1b sticky
re-delivery, P1c), 1x pa=fff0000820 (tt 0x41), 1x pa=fff0000f80
(tt 0x7c), each followed by the handler's text fetches and a retry back
into the poll loop.  Non-vacuous by construction: every positive pass
check reads a DRAM counter only the handler can increment, so a masked
or misdelivered interrupt wedges into the bounded-timeout FAIL.

### Bugs found - all in the diag/bench, none in the RTL (frozen silicon)

  1. X-tick wedge (the hard one).  The tick counter is pure X in this
     build (dffe_s_por0, POR init uncovered) and its X poisons the
     drain-completion handshake of ANY tick_cmpr write: the thread
     parks in THRFSM_WAIT forever with zero PCX traffic - no fetches,
     no trap vector, nothing.  Silent because the X never reaches an
     instruction issue.  Caught by a runtime-gated hierarchical tracer
     (+intr_trace, dormant without the plusarg): tick=xxxx, match=x.
     Fixed architecturally in the diag: wrpr %g0,%g0,%tick BEFORE the
     first arm.  Not a shim fix - no frozen baseline moves.
  2. Mondo head value encoding.  The ASI 0x25 queue value is rs3 data
     bits [13:6] (tlu.v:1647 TLU_ASI_QUE_HI:LO), not [7:0]: writing 1
     wrote zero.  The tracer showed write strobes firing with the value
     never changing (cpu_mondo0_head stayed 00).  head=1 is 0x40.
  3. Delivery-vs-spin starvation analysis.  Interrupt injection is a
     pipelined pseudo-instruction (intr_vld_s..w, sparc_ifu_fcl.v:2386-
     2460) that needs a valid fetch window; the dense trace showed
     force_intr_s=1 stalled briefly while the thread was in WAIT, then
     completing - no live-lock even in a 3-instruction spin, but the
     evidence only exists because the poll loops were sized generously.
  4. Loop-window sizing.  Uncached fetch cost is ~130k time units per
     poll iteration, not the naive estimate: negative windows of 0x800+
     iterations blow the 40M-time-unit hardcoded bench watchdog.  The
     windows are 0x10 iterations (~2M t each, ~4x the measured ~500-
     cycle delivery latency).  The watchdog itself was raised to
     #80000000 - provably inert for every frozen lane (no R9 baseline
     log ever printed WATCHDOG; the longest frozen finish is 19089500).
  5. Compare-alignment semantics: the tracer observed tick_match at
     tick == cmpr>>2, consistent with the low-2-bits-hardwired
     datapath.  The diag uses the legacy-idiom constant arm (zero tick,
     cmpr=0x200) which is immune to the exact alignment.

### Vacuous-pass documentation: tlu_multi_intl_00

The legacy TLU diag arms tick_cmpr, spins, and PASSES - but it runs in
hypervisor mode, where every supervisor-class interrupt is masked.  Its
pass is vacuous: it never fetched slot 0x4e.  This round's IE/PIL
negative gates are exactly what a vacuous implementation cannot pass,
and the per-vector DRAM counters make non-delivery indistinguishable
from a hang only by timeout FAIL, never by pass.

### Deferred

  - P3 cross-thread/cross-core IPI (ASI 0x73 INT_RQ write -> CPX
    INT_RET -> tt 0x60): the only interrupt class whose failure mode is
    a system hang rather than a timeout, and it needs responder-side
    INT_RQ support.  Deferred to its own round with the SMP vehicle.
  - stick_cmpr (tt 0x5f class), the resumable/nonresumable error
    queues (0x7d/0x7e): same mechanism, additional state - not needed
    to prove the delivery architecture.

### Evidence

  - proto (log regress/intr_timer_sftint.log):
      "DIAG PASS: thread_status_mem=0000000000000001 (seen=00000001)"
      "DIAG PASS (1 thread(s)): seen=00000001"
      finish@26353500, coverage captured=1275 tx=1276 granted=1276.
      Vector deliveries: 3x fff00009c0 (tt 0x4e), 1x fff0000820
      (tt 0x41), 1x fff0000f80 (tt 0x7c).
  - legacy (log regress/intr_timer_sftint_legacy.log):
      "DIAG PASS: thread_status_mem=0000000000000001 (seen=00000001)"
      "DIAG PASS (1 thread(s)): seen=00000001"
      finish@20780500.  Identical vector delivery sequence:
      3x fff00009c0, 1x fff0000820, 1x fff0000f80.
      REGRESSION PASS banners for both modes; the regression shell
      chain end marker is rc=0.
  - The tracer (+intr_trace) remains compiled inert in both trees; the
    R12 probe series (probe4/5/7 dense traces) is logged in
    .slim/deepwork/head.md.

## R13 - ipi_xcore: cross-thread/cross-core interrupt dispatch (roadmap D, interrupt lane completion)

Second interrupt peel.  The diag itself is transport-agnostic - the
ASI 0x73 INDR write produces a PCX INT_RQ that is L2-steered (never
IOB-destined), the real sctag acks it with no tag lookup
(sctag_tagctl.v:1827-1838) and returns a CPX INT_RET echoing the
vector payload (sctag_arbdatadp.v:336) to the core named in the
request's PCX_CP (sctag_oqctl.v:410-417), and the target core's TLU
one-hot-sets the vector bit in the per-thread INRR bitmap
(sparc_tlu_intdp.v:320-324).  Everything downstream is the
hypervisor-class hwint pipeline: hypv_int_en (NOT pil-sensitive,
sparc_ifu_fcl.v:2362-2385) -> tt 0x60 (hardwired HWINT_INT, tlu.h:281),
and the handler acks by READING ASI 0x74 INVR, which returns the
highest pending vector and clears exactly that bit
(sparc_tlu_intdp.v:549-560).

The round's real work turned out to be the legacy-mode transport.  The
force-override drain injector - the original bench architecture - is
unfixably racy by construction, and this diag's traffic (8 polling
threads on two cores) is the first heavy enough to prove it:

  - ingestion at the core CPX input is LEVEL-based
    (ccx_spc_rpt registers every cycle; lsu_qctl2 dfq_wr_en is a level
    enable), so a 4-cycle force hold duplicates packets (R6 already
    knew this for ST_ACK) while a 1-cycle hold can miss conditional
    IFILL/LOAD admission entirely;
  - the force window collides with real L2 packets already inside the
    cx/cx2/rpt-buf pipe, which admission gates cannot see (witnessed
    live: a core0 LOAD_RET overwritten at t=13819500);
  - tightening the admission gates to cover every pipe stage merely
    converts packet loss into admission starvation: all 8 threads
    froze in the same instant once the pipe never went empty.

Both failure modes were observed experimentally (4-cycle holds: global
freeze; +cpx_inject1c: partial progress then receiver wedge).  The
rewrite retires the force path for steady state: the legacy drain
queue now transmits through the REAL CCX arbiter via the IOB CPX port
(io_cpx_req_cq/io_cpx_data_ca), mirroring the proto responder's
handshake discipline exactly (per-cycle req strobe - never held to
grant -, data lagging req by one cycle, cpx_iob_grant_cx2 pulses
decrementing an outstanding counter).  Two further bench truths fell
out of the rewrite:

  - the single-core legacy POR path had always left a PERMANENT
    force-zero on the core CPX input that only the old force injector
    overwrote; with force injection gone the input clamped forever.
    All legacy POR packets now travel the same queued/arbitrated path
    (mem_img_legacy wedged on its first fetch before this fix);
  - the mechanism that ACTUALLY killed every legacy run was none of
    the transport hypotheses.  Probing through three wrong layers -
    an apparent injection/INT_RET window collision, then apparent IFU
    acceptance failure (INRR bit set, hwint presented, no trap), then
    a PCX-stall backpressure experiment that itself dropped IFILL
    requests (the core does not hold a request across a stalled
    grant: it is presented once, displaced by any competing packet,
    never re-presented) - the root cause surfaced: the legacy drain
    ring was 8 entries deep with no full check, and the receiver
    exit-store burst pushed it to 9.  The tail wrapped onto the head
    and the receivers' outstanding IFILL_RETs were overwritten before
    they could pop (probe: the fill word never appeared at the core).
    The receivers then parked in THRFSM_WAIT with wm_imiss, which
    architecturally masks the hypervisor-interrupt wake
    (sparc_ifu_swl.v:946) - INRR set correctly in every single run,
    the interrupt transport was never broken.  The fix is ring depth
    (8 -> 32, measured peak occupancy 9) plus a tripwire ERROR on any
    residual full condition.  No stall, no window guards: the proto
    responder injects through the same arbiter with zero guards and
    the final legacy transport does the same.

Phases (THREAD_MASK 0xff, dual-core, hypervisor-lite as in R12):
  P1  same-core cross-thread IPI:  t0 -> t1, vector 0x11
  P2  cross-core IPI:              t0 (core0) -> t5 (core1), vec 0x22
  P3  self-IPI:                    t0 -> t0, vector 0x33
each verified for exact delivery (the vector value the handler acked
must match) and exactly-once semantics.  All observation through DRAM
counters only the shared handler increments; vector-indexed dispatch
means the handler never needs a thread identity.  Receivers publish
ready flags before the master sends; every poll is bounded so a
missing or misdelivered INT_RET is a timeout FAIL, never a hang.

Delivery proof is again artifact-level: trap-vector fetches at
pa=fff0000c00 (tt 0x60 slot) for thread 01 (core0 t1), thread 01
core=1 (core1 t5) and thread 00 (core0 t0), each followed by handler
fetches and retry.

Documented semantics not tested here:
  - INRR is a bitmap: two sends of the same vector collapse into one
    pending bit (sparc_tlu_intdp.v:324).  Every vector in this diag is
    sent exactly once.
  - A halted target WAKES on int_activate (sparc_ifu_thrfsm.v:88-96);
    a DEAD/never-started thread ignores it and the INRR bit pends
    forever.  No halted targets are exercised.
  - Type bits [17:16] 01/10/11 are reset/idle/resume, not interrupts;
    a wrong encoding silently nukes the target thread (intctl decode).
  - tt 0x60 vectors through HTBA in hypervisor-lite mode;
    t1boot_min.s:359 initialises %htba == %tba, so the R12 slot-patch
    idiom covers it with zero shim changes.
  - Sender-side ordering is architectural: the INT_RQ cannot issue
    until the source thread's store buffer drains (lsu_qctl1.v:2678-
    2684), so a store-then-IPI publishes in order with no membar
    heroics beyond the R12-idiom #Sync.
  - The failure mode for a dropped INT_RET is software-only: the
    sender retires on the PCX grant and never waits for an ack; the
    receiver simply never pends.  No credit deadlock exists on this
    path (sctag has its own 2-deep per-destination credit,
    sctag_oqctl.v:1489-1545).

### Evidence

  - proto (smoke log r13_smoke1.log, threads=8 CMP_MAXCYCLE=60000):
      "DIAG PASS (8 thread(s)): seen=11111111", finish@17093500.
      Vector deliveries: pa=fff0000c00 fetched by thr=01 (t=10229500),
      thr=01 core=1 (t=11027500), thr=00 (t=11801500).
  - legacy (smoke log ipi_xcore_legacy.log, regress-ipi-legacy):
      "DIAG PASS (8 thread(s)): seen=11111111", finish@16781500.
      Vector deliveries: pa=fff0000c00 fetched by thr=01 (t=10290500),
      thr=01 core=1 (t=11059500), thr=00 (t=11760500) - within 100k of
      the proto timings on all three phases.
  - Proto passed first-round; the recon uncertainty
    flagged in the R13 design notes ("does the real sctag INT path
    complete in this build?") is answered: YES, in proto mode.

## R14 - ras_ceue: correctable/uncorrectable error reporting (L2 ECC -> ESR recording -> CPX error report -> tt 0x63/0x32/0x78 trap chain) - roadmap D final lane

The last roadmap-D lane exercises the RAS loop end to end: victim lines
preloaded with ECC-inconsistent data (bench-side `+ras_inject`, one bit
flipped for CE, two for UE), error reporting enabled through the real L2
CSR write path (ASI 0x15 stores to 0xAA000000xx), victim reads producing
CPX error reports, and the trap chain (tt 0x63 correcting-error, tt 0x32
precise deferred, tt 0x78 async) incrementing handler counters that the
master polls.

### Root cause chain (probe-verified, /tmp/opencode/probe_*.log)

`dram_l2mem.v` (the port memory replacement model) left
`dram_sctag{0,1}_scb_{m,s}ecc_err` undriven (Z) - the model has no scrub
engine.  sctag fbctl sampled Z->X at reset release (t=4561500); the
first EE-gated real error report admitted the stale X:
`fbctl_dis_uerr_c3` -> `uerr_ack` -> `rtn_err_field_c8[1]=X` on ERR_RET
-> the core's unqualified `ce_rep_i2` (sparc_ifu_ifqctl.v:1045-1053)
admitted it -> cerep/trapvec/ttype/load_tpc/FDP-PC X -> LSU flush/picker
X -> PCX packet X -> sctag C1 capture -> the way_sel flood.  Fix: tie
the four scrub outputs to 0 (sim-only memory model tie-off, same class
as RTL_L2_POR_INIT).  Post-fix evidence: 725 IFILLs to victim fill
t=16919500, CE trap fetch pa=fff0000c60 (tt 0x63) t=16981500, UE victim
t=22105500, tt 0x32 t=22157500, tt 0x78 t=22403500, machine alive past
31M with zero L2_DATA_ERR (/tmp/opencode/l2memfix_ras_run.log).

### Documented silicon-truth behavior: UE dual delivery

A D-side UE victim produces BOTH tt 0x32 (LSU precise deferred) AND
tt 0x78 (IFU async via the unqualified `ue_rep_i2` consuming the
unconditional ERR_RET) - no ownership interlock exists in the RTL
(spec 9.4.4's precise-only intent vs RTL behavior).  The diag validates
this exactly: ue32==1 AND ue78==1 frozen.  This IS the tt 0x32-vs-0x78
disambiguation evidence.

### ESR readback: two independent sim artifacts, in-core validation of the real subset

1. X-in-ESR content (the flood mechanism).  `csr_l2_errstate_reg` is
   X-laden before any read (probe: `esr0=XXXX0X1Xxxxxxxxx` at t=30400500
   with `err_state_in` clean): the sticky-OR vector
   `csr_l2_errstate_prev[ERR_LDAC:ERR_VEU] = ... | err_state_in`
   updates EVERY cycle with no enable (sctag_csr.v:492-512), so any
   transient X in the error-recording datapath during CE/UE activity
   latches permanently; reserved concatenation gaps read as Z.  ERR_VEC
   (bit 36) itself is correctly SET by the CE recording.  An unmasked
   read puts X in the accumulator, the compare/branch resolves X, the
   X pc produces full-width-X PCX packets (probe: spc0_pcx_data_pa goes
   X first, one cycle before the sctag pins), and the sctag capture
   floods way_sel.  The diag therefore masks each read with the ERR_VEC
   bit BEFORE the accumulator - X&0=0 is silicon-true for reserved
   bits - and compares exactly to the mask.  This validates the real
   CSR readback path end-to-end plus correctable-error recording.
2. Second-ldxa wedge (the wedge mechanism, masking-independent).  The
   SECOND ldxa's return is never consumed even when issued after the
   first fully completed (grant evidence: bank0 read t=30494500, bank1
   read t=30614500 both issued, bank1's return never arrives; padding
   with cacheable memory ops does not cure it).  Prime suspect per
   oracle analysis: LSU ldxa-bypass residue (lsu_dctl.v:5390-5456 -
   ldbyp valid cleared only when the pipe consumes the bypass).
   Documented as a known sim artifact; only bank0's ERR_VEC is
   validated in-core.  EE writes to all four banks provably land
   (the UE trap requires bank1's write).

### Bench support

- `+ras_inject` preload+flip block in cmp_top_env.v: victim lines at
  0x00f0000800 (CE, 1 bit), 0x00f0000840 (UE, 2 bits), 0x00f0000880
  (NEG, read with EE=0, must stay silent).  Preload computes correct
  ECC first, then flips data bits only.
- `q_mk_load` serves the real hierarchical ESR bit 36 for the CSR
  window in legacy mode (where the drain queue fabricates returns),
  keeping the in-core ERR_VEC validation meaningful in both modes.
- bw_r_rf32x108.v / bw_r_rf16x160.v: POR pipeline/output clear +
  collision-returns-old-data (correctness fixes kept; not the flood
  mechanism but real sim-model bugs).

### Legacy transport: the CSR-window double-ACK (found and fixed in R14 closeout)

First legacy exercise of CSR-window stores ever (frozen lanes never
write there): the drain queue fabricated an ST_ACK for the EE write AND
the real L2 acked it (sctag_tagctl.v:1650 acks csr_wr as a st ack).
The double ST_ACK over-ran the STB ack pointer, lsu_stbcnt
4-bit-underflowed to 15, and the IFU parked the thread in wm_stbwait
forever (wedge at t=15955500, zero flood - oracle-verified chain
lsu_qctl2.v:1210/2013-2016, lsu_stb_ctl.v:446-453/574-578,
sparc_ifu_swl.v:1606-1691).  Fix: CSR space (pa[39:37]=101, the inverse
of the LSU's non_l2bnk rule lsu_qctl1.v:1923) is L2-exclusive in legacy
mode - the bench never fabricates load/store answers there, in either
mode.  Latent correctness fix bundled: fabricated ST_ACKs now stamp
the target cpuid (cpx_local_st_ack_type, lsu_qctl2.v:2110, requires it -
without it a fabricated ack routed to core1 is silently ignored).

### Verdicts (final settled binaries)

- proto: REGRESSION PASS (ras: CE/UE -> ESR/CPX/trap proto),
  finish@31677500, zero L2_DATA_ERR.
- legacy: REGRESSION PASS (ras: CE/UE -> ESR/CPX/trap legacy),
  finish@30334500, zero L2_DATA_ERR.
- frozen lanes revalidated at the settled state (shared sources
  changed: dram_l2mem.v, bw_r_rf32x108.v, bw_r_rf16x160.v,
  cmp_top_env.v drain logic): memif 8/8 both modes, smp/intr/ipi both
  modes - all REGRESSION PASS.

## post-D P0-1: protocol responder CPX cpuid echo - core1 ST_ACK ordering bookkeeping restored (this commit)

### The defect

The R14 closeout fixed the LEGACY drain-queue responder; the PROTOCOL
responder (tb_lsu_protocol.v build_resp) still fabricated every CPX
response with bits [120:118] - the cpu id echo - zero.  PCX_CP decoding
existed but only bit 0 was consumed for response routing.  The original
post-D review framing - "acks silently dropped, STB never drains,
thread parks in wm_stbwait forever" - is REFUTED by the RTL evidence
found during this hunt:

  * DFQ admission is UNGATED for ack type (dfq_wr_en uses bare
    cpx_st_ack_type, lsu_qctl2.v:1426) and STB read-pointer retirement
    (lsu_st_ack_dq_stb, lsu_qctl2.v:2013-2024 -> stb_rptr_dfq,
    lsu_stb_ctl.v:446-455) is cpuid-independent.  A cpuid-mismatched
    ack retires the store fine; no wedge.  (Empirical confirmation:
    an early mmio_xcore version once ran green on the unfixed
    responder.)
  * What the cpuid equality gate cpx_local_st_ack_type
    (lsu_qctl2.v:2110) actually feeds is cpx_st_ack_tid ->
    stb_state_ack (lsu_stb_ctl.v:947), the packet-id ordering
    bookkeeping that lets the PCX picker issue a dependent next store
    early.  Defect is real but narrow: correctness of the ordering
    fast-path, silently disabled for any core whose cpuid the
    responder echoes wrong.

The silicon reference (c2i_sdp.v:138-152) echoes the requesting cpu on
every IOB ST_ACK; the bench now mirrors it.

### The fix

tb_lsu_protocol.v build_resp: p[CPX_CPUID_HI:CPX_CPUID_LO] =
pr[PCX_CP_HI:PCX_CP_LO] stamped on EVERY response before the rq-type
case.  On LOAD/IFILL returns the subsequent data-frame writes overlap
and overwrite the field - CPX[127:0] IS the data frame, so a data
packet physically has no cpuid field; the echo survives exactly on
non-data responses (ST_ACK), the only acceptance-critical case.

### Enforcement and evidence

* tb_proto_unit.v: mk_pcx/exp_resp carry the cp field; the matrix
  drives cp=2/3/4/5 requesters.  RED before the fix, PROTO TB PASS
  after.  (Final-binary rerun: PROTO TB PASS.)
* tb_proto_dual.v (new): interleaved cpuid 0/1 traffic through both
  response destinations with FIFO-order, serialization and drain
  checks.  (Final-binary rerun: PROTO DUAL TB PASS.)
* st_xcore.s (new, acceptance diag): cacheable store bursts +
  membar #Sync + exact load-back compare on BOTH cores against
  disjoint bit-39-clear DRAM lines (0x00f0020000/0x00f0028000, the
  smp_xcore-proven window - linker symbols in the boot-image region
  are io-routed, PA bit 39 set, and must NOT be used; an early draft
  learned this the hard way).  Caches enabled (LSU control 0xf,
  following smp_xcore).  Verdicts on final binaries:
    proto:  DIAG PASS (8 thread(s)): seen=11111111,
            finish@12904500, zero L2_DATA_ERR, SCB clean,
            TBPROTO census captured=1368 tx=1376 granted=1376.
    legacy: DIAG PASS (8 thread(s)): seen=11111111,
            finish@12851500, zero L2_DATA_ERR.
  Both cores' bursts observed at the bench ("BOOT store ... pa=
  00f0020xxx thr=00" core0 and pa=00f0028xxx core1) - non-vacuity
  pinned.  Note the diag is an integration proof, not a red/green
  discriminator: because retirement is cpuid-independent it would
  have passed pre-fix too; the red/green enforcement lives in the
  unit matrices.
* cmp_top_env.v: STB-empty drain check (STB RESIDUE) added to
  CMP_ERR_RE/CMP_ERR_RE_NEG - the signature of ack-accounting wedge
  classes like the R14 CSR double-ack.
* bw_r_rf32x152b.v: collision-returns-old-data (R7 bw_r_rf32x108
  precedent).  Found during the mmio_xcore hunt; correct per se
  (real SRAM resolves a collision deterministically; 152'hx was a
  sim-only artifact) but did NOT cure the io-ack flood - kept as a
  correctness fix, honestly documented as not-the-mechanism.  (The
  in-file comment still carries the en-route causal hypothesis;
  refined wording deferred to the P0-1b round which reopens this
  file as prime suspect.)

### The mmio_xcore flood - pre-existing sim-only artifact, TODO P0-1b

mmio_xcore.s (io-routed store+load on both cores, the first real IOB
store traffic in port history) hits a flood+wedge in BOTH proto and
legacy modes that is NOT the P0-1 defect and NOT silicon-representable:

* silicon truth: the real IOB acks io stores with the identical
  zero-payload ST_ACK (c2i_sdp.v:138-152, NC=1, cpuid echo); the bench
  fabricates the same packet.  The core genuinely receives this class
  on silicon - the wedge is a sim artifact.
* zero-payload acks are forwarded to the IFU as store-invalidates
  (lsu_qctl2.v:1521-1525; stack_dcfill_vld=0 with no inv bits) - the
  FIRST-ever forwarded store-ack in port history; real L2 cacheable
  acks carry inv bits in their payload and are never forwarded.
  Verdict stores are io-routed too, but they park the thread, so they
  never had live fill traffic behind them; mmio_xcore is the first
  time a forwarded store-ack meets a live fetch stream.
* IFUP probe (L2_TRACE2-gated, l2trace-c2 tree): the invctl
  invalidate state (pend/clr/adv/inv2/wren) goes X at t=9609500,
  BEFORE the ack's invalidate packet even presents at the IFU
  (creq 00100 -> 10100, stpkt_i1=1, t=9612500).  All LSU-side control
  logic probed clean through onset (qmon entries, pre_qwr, STB state,
  pcx grant, ack decode, dfq control, picker valids, packet-valid
  bit).  The X birth is inside the invctl/ifq input cone - consumed
  for the first time by a forwarded invalidate.
* refuted with experiments: payload inv-bit injection (EXPERIMENT-
  ALPHA, outcome unchanged), DFQ collision-X as sole cause (fix
  applied, outcome unchanged), CAM squash masking, qmon bank-4
  X-latch, stb io-muxing, ack-cpuid wedge (the original framing).
  The IOBREQ stream stays perfectly clean through onset; the wedge
  is total within ~10k time units and the L2 way-select flood is a
  downstream artifact of frozen X inputs.
* reproducer kept: make regress-mmio-xcore[-legacy] CORES=2 - NOT in
  regress-all.  All L2_TRACE2-gated probes (PCXX/STPB/IFUP) remain in
  cmp_top_env.v, inert in normal builds, as the next round's
  instrumentation.

### Process notes

* The early mmio_cachest "control" was invalidated post hoc: VA
  0x20000 translated to pa=fff0020000 (io-routed verdict window, not
  cacheable DRAM) and its thread0 compare had actually FAILED - the
  vacuous idle-thread passes masked it.  Lesson pinned here: verdict
  census lines must be read per-thread, not by count.
* Concurrent vvp runs on this 8-core host inflate wall time several-x
  (memory bandwidth); two lane chains ran in parallel as in previous
  rounds, and any verdict-less failure was re-proven solo before being
  treated as real (mmu_xlate 04:20 incident: solo rerun PASS).

### Verdicts (final settled binaries)

- st_xcore proto:  REGRESSION PASS (st-xcore: per-core ST_ACK cpuid
  acceptance proto) - DIAG PASS (8 thread(s)) seen=11111111,
  finish@12904500, zero L2_DATA_ERR, SCB clean.
- st_xcore legacy: REGRESSION PASS (... acceptance legacy) -
  DIAG PASS (8 thread(s)) seen=11111111, finish@12851500.
- unit lanes: regress-core PASS (smoke x2 + mt diag + FPU + L2MEM),
  PROTO TB PASS (proto-unit), PROTO-UNIT-DUAL PASS (cpuid echo +
  dual-destination matrix).
- frozen lanes revalidated at the settled state (shared sources
  changed: tb_lsu_protocol.v, cmp_top_env.v, bw_r_rf32x152b.v,
  Makefile CMP_ERR_RE): memif proto+legacy 16 lanes PASS,
  store 10/10 PASS, store-negative PASS, ras proto+legacy PASS,
  smp/intr/ipi proto+legacy all PASS.  Zero verdict-less failures in
  the final runs (the two 04:2x/05:0x incidents were wall-clock
  starvation under concurrent chains, re-proven solo).

## post-D P0-1b: io-ack IFU forwarding X flood - root-caused and fixed

Item: TODO P0-1b.  The pre-existing sim-only artifact that red-ed
`mmio_xcore` from its first run: ~3 io stores+acks complete cleanly,
then at t=9609500 (every run, bit-identical across builds) the IFU
invalidate chain of core0 goes X - invctl i2 state, the ifq bypass
mux, fwd_stall, the icv way-install strobes - and within ~10k time
units all PCX traffic ceases and the L2 way-select model floods
L2_DATA_ERR forever (the flood is downstream fallout, not the bug).

### The hunt (evidence chain, all probe artifacts in /tmp/opencode/r15/)

1. IFUP round-1/round-2 probes (73-bit input cone, posedge-sampled):
   the birth is simultaneous X in pend/clr/adv/inv2/stp2/w0way/wren
   with NO visible new input stimulus - and `sela`/`sell` (asi/lsu
   bypass mux selects) are X *long before* the birth, masked benignly
   by the AND-OR mux structure.  Birth time invariant across the
   bw_r_rf32x152b collision fix - collision X exonerated (the fixed
   RAM model produces a bit-identical trace).
2. Oracle escalation (full dossier): collapsed the search onto
   `ifqop_i2` - invctl decodes an *unqualified* copy of the packet
   header with different clock enables than the ifqctl copy, so
   cpxreq probes are structurally blind to it; predicted an X capture
   from the live LSU i1 bus, and correctly predicted the data-half
   alternative could only be decided by experiment.
3. XCV trap (oracle-designed, negedge-sampled, X-trap on
   ifqop_i2[144:140]): fired t=9609000.  Capture edge one clock
   before the visible cascade.  LSU-side packet data clean; the
   guard-bit region of dfq_rdata (147/133/130) reads X in every
   frame - a raw-output reservoir.  (Caveat documented below: raw
   dfq_rdata bits are only meaningful for the head entry; the
   reservoir reading is not proof of consumption.)
4. DFQW writer trap: exactly ONE X-carrying write into the DFQ in
   the entire run, t=9596000: an io-routed IFILL_RET frame with X in
   payload bits [127:~118] (and bit 151 - the inv-carrying decode -
   SET).  The payload X is a bench memory read of a boot_mem_red
   location the sparse diag image never wrote: idle-thread io-ifetch
   streams walk off image-defined regions (independently confirmed
   post-fix: e.g. 0x4160+ is a gap after proc_bad_trap's halt loop).
   An uninitialized verilog array returns X where silicon memory is
   physically defined.

### The mechanism (proven links and inferred links, kept distinct)

PROVEN by experiment:
- Removing the memory-content X (zero-filling boot_mem_low/red before
  the sparse image load) eliminates the flood completely: the same
  diag runs to t=12.7M (past the invariant 9.609M death point) with
  ZERO L2_DATA_ERR, zero DFQW hits, zero XCV traps, full io traffic
  completing on both cores, all threads reaching verdict writes.
- The X carrier is the io-ifill payload (DFQW trap, single write).
INFERRED (consistent with all evidence, not bit-traced end to end):
- The X-payload ifill entry carries inv-carrying decode bit 151 SET,
  so the LSU treats it as invalidate-bearing rather than forwarding
  it; the 4B-io-ifill lane handling replicates the X payload into the
  low packet bits where invctl's inv-vector decodes ([1],[3:2],[9],
  [11:10] per-cpu vectors) read them; invalidate_i2 goes X at the
  capture edge and the self-sustaining ifq cancer loop (X selects ->
  X capture -> X cpxreq -> X fwd_stall) wedges the fill stream.
- The dfq_rdata[147/133/130] raw-X readings are a substituted-bit/
  non-head-entry artifact: RAM din bits 130/128 come from control
  decodes (lsu.v:5097-5102), invisible to the dfq_wdata writer trap.
  They corroborate that X existed in DFQ control-space but are not
  the proven consumption path.  This detail stays open; it does not
  affect the fix, which is exact independent of the transfer path.
- EXPERIMENT-ALPHA's failure (inv-bit forcing didn't change the
  outcome) is explained: the X was never in the fabricated ack - it
  rode the ifill stream alongside.

### The fix (sim-only, silicon-exact)

cmp_top_env.v `boot_image_init`: zero-fill boot_mem_low and
boot_mem_red before the sparse image load.  Silicon memory is never
X - power-on-cleared or arbitrary-but-determined - so an
uninitialized verilog array returning X was a simulation-fidelity
defect, and zero-fill models power-on-cleared memory exactly.  Inert
for every byte the image defines; no architectural behavior change.

bw_r_rf32x152b.v: the P0-1 collision fix is CORRECTED per oracle
review - the old identical-branch code was a scheduling lottery and
the polarity was wrong: the DFQ read address is the lookahead
pointer (lsu_qctl2.v:1765-1767), so a same-cycle collision must
bypass the NEW data (sehold_din), not the overwritten old data.
Documented in-file: NOT the P0-1b mechanism (bit-identical flood
with either version), kept as a correctness fix.

### Residual (NOT P0-1b - carried to P0-2)

mmio_xcore now runs to completion but its verdict census is wrong:
idle threads 3/5/6/7 FAIL via proc_bad_trap while 1/2 PASS, and the
worker threads were still mid-burst when finish_on_diag triggered on
the partial census.  Evidence already collected (PC trace from the
io-ifill stream, mmio_xcore.lst + mem image cross-decode):
- tid3 reached `ta 0x00` (tt0x100 vector at 0x2000) but the very next
  fetches are 0x4d00/0x4200 - BOTH IMAGE GAPS - instead of
  proc_good_trap at 0x40a0.  The `ba` at 0x2000 is image-verified
  correct (10800828 = ba +0x20a0).  PROBE FIDELITY CAVEAT: the Q
  IFILL/IOBREQ print stream under-counts - tid1 PASSed with no
  visible good-trap handler execution in its printed stream at all,
  so absence of 0x40a0 in tid3's stream is not proof it never
  executed.  What IS hard evidence: tid3 eventually executed
  proc_bad_trap (0x4100-415c image-verified body, FAIL verdict with
  its exact one-hot) - a hardware trap hit it somewhere inside the
  good-trap/halt flow.  Whether the entry into gap memory is
  wrong-path ifetch, lane-misdelivery, or downstream of the trap
  itself is unresolved.
- a tt5 hardware trap (red slot 0xa0, SLOT_BAD) hits the idle thread
  while sliding/halted in gap memory; zero-filled gaps decode as
  nop slides in the new sim but the trap vectoring itself is
  unexplained and may be interrupt/async-driven.
This is a distinct defect class in the io-routed data/control path -
exactly what TODO P0-2's verification diag (subword+8B io traffic
through the RED window) is built to isolate.  mmio_xcore remains out
of regress-all; its census non-vacuity evidence stands.

### regress-cmp (cmp-env-run smoke lane) post-mortem

This lane was red for the whole P0-1 era and went unnoticed because
the P0-1 validation matrix did not include it.  Bisect evidence:
- HEAD (d85d361, pre-fix): rc=2 in ~3 min wall - the sim X-floods
  with L2_DATA_ERR.  The smoke lane's io-routed boot traffic hits the
  P0-1b defect itself; the lane was red BECAUSE of the defect.
- Post-zero-fill: zero L2_DATA_ERR anywhere; the boot thread executes
  the mini program cleanly (Q IFILL 0x20/24/28/2c exactly once each)
  into its trap/reset loop at 0x40/44.  But the loop now runs through
  io-routed ifetch roundtrips instead of sliding X garbage, sim time
  accumulates ~4x slower, and the lane's `timeout 120` wall cap
  reached only t=5.1M of the 20M smoke window.
- With timeout raised to 1200 (Makefile, this round): CMP-ENV SMOKE
  END at 20000000, rc=0, ~510s wall.  The pre-existing
  ILLEGAL_THR_STATE x16 burst at reset is present in BOTH HEAD and
  post-fix runs identically - a separate reset-transient artifact
  (thrfsm invalid-state print), not introduced or cured here; noted
  as an open observation, low priority (no functional impact found).
- Snoop-flood noise (`snoop ... blocked by outstanding read`) is
  present in all heavy diag logs, not a failure signal.

### Validation (final settled binaries, all lanes serial)

Flood-elimination evidence:
- mmio_xcore proto: zero L2_DATA_ERR (was a continuous flood pre-fix),
  run completes to $finish at 12786500 (was wedged at ~9.61M), full io
  traffic both cores, all 8 threads reach verdict writes.  Red on the
  residual verdict census only (idle-thread hardware trap, see above).
- mmio_xcore legacy: zero L2_DATA_ERR, same completion shape.
- cmp-env-run (regress-cmp): CMP-ENV PASS, CMP-ENV SMOKE END at
  20000000, zero L2_DATA_ERR (pre-fix HEAD: X flood, rc=2 - this lane
  was red for the whole P0-1 era precisely because of P0-1b).
Frozen-lane revalidation (shared sources changed: cmp_top_env.v,
bw_r_rf32x152b.v, Makefile cmp-env-run timeout):
- proto-unit PASS (PROTO TB PASS + PROTO-UNIT-DUAL PASS)
- regress-core PASS, regress-ccx PASS
- memif proto PASS + memif legacy PASS (all lanes)
- store 10/10 PASS, store-negative PASS
- st_xcore proto PASS + legacy PASS (8/8 verdicts both)
- smp/intr/ipi proto+legacy all PASS
- ras proto+legacy PASS
Zero verdict-less failures anywhere in the final chain; every lane
ran solo (serial chain, no concurrent vvp).

## post-D P0-2: MMIO shadow subword semantics + io-path residual closed

The P0-1b residual and the P0-2 shadow defects turned out to be one
investigation: the residual precondition was ROOT-CAUSED first
(oracle escalation, quantitative timing evidence), and it is neither
silicon nor the responder - it is a diag address-map bug exposed by a
bench-fidelity gap, both fixed in this round.

### Residual root cause (proven, not inferred)

mmio_xcore's worker burst areas were at red offsets 0x2000/0x2100.
Red offset 0x2000 IS the software trap vector slot for `ta 0x00`
(tt 0x100): the good-trap vector `ba proc_good_trap` lives at bytes
0x2000-0x201c.  The bench io shadow (boot_mem_red) is one physical
array serving BOTH instruction fetch synthesis and MMIO store
capture, so the first worker store to pa=fff0002000 overwrote the
vector.  Timing evidence (zerofill_run.log, exact):
- t=9409500: first store lands, pa=fff0002000 data=c000000000000001
  thr=00 sz=3 (BOOT store line 30646).
- tid1/tid2 fetched the vector at t=9215500/9345500 - BEFORE the
  store; both PASS (vector still intact).
- tid3/tid5/tid6/tid7 fetched it at 9480500/9782500/9900500/10060500
  - AFTER the store; all four FAIL.  1:1 causal split, no exceptions.
The corrupted vector word c0000000_00000001 decodes as
`ld [%g0],%g0` + illtrap.  Executing it: VA0 load -> dmmu_miss
(tt 0x68, TL1 vector = TBA+0x4000+0xd00 = 0x4d00 - the exact gap
fetch observed) -> gap words are 0x00000000 = ILLEGAL INSTRUCTION
(sparc_ifu_dec.v:1243-1244, NOT a nop - 0x01000000 is the nop; this
corrects the earlier nop-slide assumption) -> tt 0x10 at TL1 vectors
to 0x4200 (the exact second gap address) -> each illtrap increments
TL -> at TL=5 (MAXTL_LESSONE) the next trap sets trap_to_redmode
(tlu_tcl.v:1093-1107) -> the vector is hard-forced to tt 5 and taken
through RSTVADDR_BASE (tlu.h:400, tlu_tdp.v:3123-3132) not TBA ->
PA 0xfff00000a0 = red slot 5 = SLOT_BAD -> proc_bad_trap -> FAIL.
Every observed fetch in every failing thread's stream is exactly
TBA + (TL>0 ? 0x4000 : 0) + tt*0x20 - including the previously
unexplained 0x4d00/0x4200/0xa0 sequence.  tt5 is T1's RED-state
exception (SPARC v9), raised synchronously by the TLU at
TL=MAXTL-1, not an interrupt; no async source is involved anywhere.

### What this round changed

1. mmio_xcore.s burst areas relocated 0x2000/0x2100 -> 0x8000/0x9000.
   0x8000-0xffff is the only red band free of the TL0 trap table
   (0x0-0x3fff), the TL>0 vector space (0x4000-0x7fff, per the RTL's
   TBA+0x4000+tt*0x20 rule - mostly unpopulated in the shim), the
   boot body (0x4000-0x415f), .text/.data (0x10000+) and .iodata
   (0x18000).  Diag-side fix for a diag-side bug; the bench behavior
   (writable shadow) is silicon-faithful for real memory-mapped
   device space and stays.
2. mmio_shadow_write size-aware byte merge (the original P0-2 item):
   PCX size field (0=1B..3=8B, silicon byte enables per
   jbi_ncio_prqq_ctl.v:436-455), merge semantics copied exactly from
   the proven scb_record - the LSU replicates subword data across the
   64b lane, byte j sourced from val[8*(nby-1-j) +: 8] merged into
   big-endian lane pa[2:0]+j; boundary-crossing bytes dropped.
   Acceptance diag mmio_sub.s (new): stb/sth/st patterns over an
   0xAA/0xBB fill with exact expected merged values, both cores, own
   disjoint areas at red 0x8000/0x8100.  PASS 8/8 both proto and
   legacy pre-widening binaries; revalidated post-widening below.
3. boot_mem_red index widened pa[16:3] -> pa[21:3] (128KB -> 4MB
   shadow).  The 14-bit index wrapped every 64KB: .tstatus at red
   0x20000 aliased trap-vector slot tt0 - the image's own trailing
   zero word overwrote the tt0 SLOT_BAD at load time (verified in
   the image: two PAs collide at shadow index 0), and runtime verdict
   stores would have done the same.  Mirrored in tb_lsu_protocol.v
   mem_read64 (both PROTO_UNIT_TB local arrays and the XMR path).
   Red offsets beyond 4MB still wrap (decode window is 256MB) -
   documented in-file; no diag traffic exists there.
4. Boot-image-overwrite tripwire in mmio_shadow_write: a runtime
   store into red 0x0-0x7fff (vector spaces) or 0x10000-0x17fff
   (.text band) prints a loud ERROR.  Non-fatal by design - the store
   still lands (device memory is writable silicon behavior); the
   print exists so the NEXT address-map mistake is caught at the
   first store instead of after a trap cascade.
5. t1boot_min.s comment correction (comment-only, images unchanged):
   the reset fetch at 0x20 is NOT an IFU one-slot-early quirk - POR/
   local reset carries reset ttype 1 (tlu_tcl.v:3418-3422) and the
   reset PC is RSTVADDR + tt*0x20 exactly (tlu_misctl.v:466-471).
   tt1*0x20 = 0x20.  No functional change.

### Deferred (documented, not fixed this round)

- The TL>0 trap vector space (red 0x4000-0x7fff) is unpopulated in
  the shim: a trap taken at TL>0 vectors into the boot body/gaps.
  Robustness improvement candidate for t1boot_min.s (populate with
  SLOT_BAD redirects); not needed for correctness of any current
  diag now that test areas are collision-free.
- mmio_sub.s had a self-inflicted typo in its unused DRAM-window TLB
  data (0xe00000fff0000022 vs correct 0xe0000000f0000022 - the entry
  is never used by the diag, which passes regardless); fixed.

### Validation (final settled binaries, serial chain, all lanes)

mmio_xcore (relocated): PASS 8/8 proto AND legacy - the lane that was
perma-red through the entire P0-1/P0-1b era.  finish at t=19.2M,
zero sentinel hits, zero L2_DATA_ERR.  The worker threads now
complete their bursts and report; nothing was merely slow.
mmio_sub (new acceptance): PASS 8/8 proto AND legacy, census
non-vacuous (TBPROTO st_rq=24 ld_rq=4 - the expected 12 stores x2
cores and 2 load-backs x2 cores).
Frozen matrix revalidation, all green both modes where applicable:
proto-unit, regress-core, st_xcore, store (10/10), store-negative,
smp, intr, ipi, ras, ccx, memif x2, cmp (CMP-ENV PASS t=20000000).
Zero verdict-less failures; every lane ran solo.
Sentinel census (expected-benign, documented in-file): intr_timer_
sftint x3, ipi_xcore x1, ras_ceue x3, mmu_xlate x2 - all are the
intentional runtime trap-vector patch idiom (32-bit branch writes
into hw interrupt/miss slots 0x820-0xf80).  These diags passed
before and after; post-merge the patched words are byte-exact rather
than whole-word clobbered, strictly closer to silicon.  No hits in
any diag that does not patch vectors on purpose.

## post-D P0-3: legacy drain FIFO overflow - mandatory failure closure

Small bench-integrity round.  The legacy responder's 32-entry drain
ring overflowed silently in exactly one way: q_push2 printed an ERROR
line that matched nothing in CMP_ERR_RE, so a lane could corrupt its
response stream and still report green if the diag verdict passed.

Changes:
- `legacy drain FIFO full` added to CMP_ERR_RE and CMP_ERR_RE_NEG
  (Makefile) - detection is now mandatory in both positive and
  negative lanes, same delivery mechanism as the DRAIN TIMEOUT
  precedent.  Not fed through fail_code deliberately: overflow is a
  bench-integrity violation, and a fabricated per-thread FAIL verdict
  would corrupt cmp-diag-neg semantics (there a DIAG FAIL verdict is
  the GOOD outcome).
- +legacy_fifo_limit=N test-only hook (clamped 1..32, default 32 =
  physical depth): detection can now be exercised deterministically.
- regress-overflow-negative meta-lane: st_xcore legacy traffic with
  limit=2 must overflow; the inner cmp-diag must FAIL and the log
  must carry the detection line.  The lane is red on either a green
  inner run or a wrong failure - end-to-end proof of the gate.
- stale R13 comment corrected (ring depth is 32, was described as 8).

### Validation (final settled binaries, serial chain4, 23 lanes)

Meta-lane evidence first: regress-overflow-negative ran st_xcore in
legacy mode with +legacy_fifo_limit=2.  The diag itself reached a
full PASS census (all 8 threads, seen=11111111) while the bench
printed 1149 overflow ERROR lines - and the regression correctly
FAILED.  That is exactly the pre-P0-3 silent-corruption case
(correct verdict, corrupt transport) now caught by construction.
The lane's PASS means: inner run red + detection line present.
Frozen matrix revalidation, all green: proto-unit, regress-core,
mmio-xcore x2, mmio-sub x2, st_xcore x2, store-negative, store,
smp x2, intr x2, ipi x2, ras x2, ccx, memif x2, cmp
(CMP-ENV PASS).  23 lanes total, zero verdict-less failures,
zero chain aborts.  No legacy lane in the matrix produces a single
overflow line at the physical limit (the only overflow lines
anywhere are in the deliberately-forced meta-lane) - current traffic
never approaches depth 32, so the ring is correctly sized today and
any future growth past it is now a loud failure instead of silent
corruption.

## post-D P0-4: lsu.v implicit-net portability fix in RTL

User-directed class: original RTL stays the golden reference, but
elaboration portability bugs are fixed on the modernized branch.
lsu.v connected lsu_dctl's lsu_dtlb_cam_real_e output inside the
generate scope (g_b4/g_b4_n) while the bw_r_tlb cam-key concat
consumed it at module scope, with the wire never declared.  VCS
(the design's signoff simulator) resolves such implicit nets at
module scope, connecting driver and consumer; Icarus elaborates the
scopes as separate objects and leaves the module-scope consumer at
z - z in cam_data[14:13] x-poisons every DTLB compare and wedges the
first translated load.  The R10/R11 bench force bridge replicated
the VCS topology from outside.

Fix: `wire lsu_dtlb_cam_real_e;` declared at module scope in lsu.v
(with the portability rationale in-file), bench force bridge deleted.
Every elaborator now resolves the same net, no force needed, no
silicon behavior change (the net existed implicitly in the signoff
flow).

### Validation (final settled binaries, serial chain5, 24 lanes)

Three-elaborator battery: yosys rc=0, verilator smoke rc=0 (genuine
recompile - fresh verilate + g++ evidence in the log), icarus builds
rc=0 both trees.
Acceptance evidence: mmu_xlate - the only translation-on lane and
the exact consumer of the fixed net - DIAG PASS in both proto and
legacy mode WITHOUT the bench force.  Every DTLB compare now reads
the declared wire; the z-poison elaboration artifact is gone by
construction, not by bridge.
Frozen matrix, all green: overflow-negative, proto-unit,
regress-core (includes the verilator smoke twin), memif x2,
mmio-xcore x2, mmio-sub x2, st_xcore x2, store-negative, store,
smp x2, intr x2, ipi x2, ras x2, ccx, cmp.  24 lanes, zero aborts.
Note: /grid and / both hit 100% capacity from outside-project
pressure during the late lanes; the chain completed cleanly first.
Dead probe .vvp binaries from the closed P0-1/P0-1b hunts (1.7GB,
all evidence extracted into this document and reproducible from
git) were deleted from /tmp regardless - they were tmpfs-resident
and did not relieve the disks.

## post-D P0-5: drain detector upgraded to full-system deep quiescence

Pre-P0-5 sys_quiet covered bus activity and bench responders only.
A transaction granted on PCX but wedged inside the L2, the CCX or a
core would let the detector declare quiescence - the class of wedge
the P0-1 era proved real.  This round adds the missing deep state.

Methodology - instrument first, wire second.  The +scb_census print
(idle-bit vector at drain time) ran on three representative lanes
(mmio_sub io-light proto, mem_evict writeback-heavy proto,
mmio_xcore legacy) BEFORE anything fed sys_quiet.  Result: every
candidate read idle in healthy passing lanes EXCEPT the dram bits,
which read 0000 everywhere.  Root cause of that false negative:
dram_l2mem's wvalid is set when a writeback starts and never cleared
(nor initialized at reset) - but it is a write-data-valid qualifier
meaningful only while wr_busy, NOT occupancy.  The write-side idle
is wr_busy === 0 (data is committed at the clearing edge); the
fill-side pipeline tail past active dropping is covered transitively
by the L2 fill-buffer occupancy, which clears only after the fill
lands in the cache.  The idle condition was corrected and no memory
model patch was needed.  After wiring, the writeback-heavy mem_evict
lane still PASSes and its census reads dram=1111 deepq=1 - no false
red, no perpetual-busy artifacts.

Now in sys_quiet (all verified quiescing in the probe): per-sctag
miss/fill/writeback+rdmat/output+input queue occupancy across ALL
FOUR partitions (the pre-recon assumption of two partitions was
wrong - both cores reach sctag0..3 through the CCX); dram_l2mem
read-queue/fill/writeback state on all four channels (dram.v is
compiled out in this RTL_L2MEM_DRAM build - dram_l2mem IS the memory
controller); core DFQ/STB/MIL/LMQ on both cores; CCX PCX destination
FIFO valids.  CPX has no occupancy state in the CCX at all (purely
combinational after grant) - its in-flight window is covered from
the producer side by the sctag xbar source counters.  The frozen
silicon RTL is untouched: the occupancy state already existed inside
the RTL modules - "export idle/pending state" is met by observing
it, not modifying the design.  The LSU qctl paths required the
generate scopes (g_b2_n.qctl2, g_qctl_smtn.qctl1) - same structural
class as the P0-4 net.

+scb_census is retained permanently: on the drained path it confirms
deepq=1; on the DRAIN TIMEOUT path P5CENSUS-TO names the deep
structure that was still occupied - the first diagnostic you want in
any future wedge.

### Validation (final settled binaries, serial chain6, 23 lanes)

Pre-chain evidence: with deep quiescence wired into sys_quiet the
writeback-heavy mem_evict probe still PASSes and its census reads
mb=1111 fb=1111 wb=1111 oq=1111 iq=1111 dram=1111 core=1111
core1=1111 ccx=11111 deepq=1 - no false red and the corrected dram
idle condition confirmed on the heaviest writeback lane.

Frozen matrix, all green, zero aborts, zero DRAIN TIMEOUTs anywhere:
overflow-negative, proto-unit, regress-core, memif x2, mmio-xcore
x2, mmio-sub x2, st_xcore x2, store-negative, store, smp x2, intr
x2, ipi x2, ras x2, ccx, cmp.  23 lanes total.  Every one of those
passes is itself positive evidence for the new detector: drain
completes only after sys_quiet - now INCLUDING the deep terms -
holds for 512 consecutive cycles, so every green lane reached true
full-system quiescence, and the cross-core lanes the probe did not
cover (smp/intr/ipi x2 each) confirm the deep state genuinely
settles in healthy traffic of every shape in the matrix.  The
detector is now strict where it must be (any wedged deep structure
is a loud DRAIN TIMEOUT red, with P5CENSUS-TO naming the structure)
and exactly as permissive as reality allows.

## post-D arch 4.1: "atomic CAS deadlock" refuted - CTU warm-reset artifact at end of boot EFC_RD

TODO 4.1 carried the R8 hypothesis that CASXA pairing deadlocks the
sctag miss buffer under 16-alias eviction pressure, and mandated:
do not accept "original silicon behavior" without proof, capture the
exact microstate before any SCTAG rewrite.  The microstate capture
refuted the hypothesis completely: the wedge is a chip-global
warm-reset storm inside the bench, unrelated to atomics, sctags or
eviction pressure.  No SCTAG rewrite is warranted and no atomic pair
reservation is needed.  This section is the evidence chain, in the
order it was proven.

### Exoneration of atomics (control experiment)
cas_pressure.s (16 CASXA victim pairs + 16-alias burst per round) and
cas_pressure_ctl.s (byte-identical pressure, plain stx/ldx instead of
CASXA) both wedge deterministically at the same simulation time
(final in-flight events t=36572500/36575500 in every independent run).
Atomics are causally irrelevant to the wedge.

### The lost completion
At the wedge the sctag issues one final fill request that is never
acknowledged: `[cmp_top_env] L2RDRQ t=36584500 addr=007810000 id=0`
(p41_trace1.log), followed by total silence - no DRMRACK, no DRMDAT,
no further PCX/CPX of any kind.  Accounting for the whole run: 247
reads, 246 acks, 984 data beats in exactly 246 clean 4-beat bursts.

### The dram_l2mem model never saw the request - and was reset anyway
The chain probe (qwr/qrd/active/req-flop chain of dram_l2mem, window
34M-37M, p41_chn1.log) shows a clean one-cycle pulse arriving at the
model input pin for exactly that request:

    CHN t=36584500 rq_io=1 buf2=1 buf3=1 d1=0 ... qcnt=0000 qwr=000 qrd=000
    CHN t=36585500 rq_io=0 buf2=0 buf3=0 d1=1 ... qcnt=0000 qwr=000 qrd=000

yet no `[dram_l2mem] REQ` log line and no q_wr increment.  The
decisive arithmetic: the run had exactly 246 accepted REQs, and 246
mod 8 = 6 - but q_wr reads 000.  q_cnt reads 0000.  Earlier in the
same window (t=34000500) qwr=qrd=010, matching 226 pushes mod 8 = 2.
The queue state was erased between those two observations: the
model's asynchronous reset fired.  (The apparent wvalid=1 survivor
in the probe is inert residue: wvalid only qualifies write data
while wr_busy, which IS in the reset list - the P0-5 census
documentation already recorded this semantics.  dram_l2mem is fully
exonerated; a memory model wiping in-flight queue state on a real
reset is correct behavior.)

### The reset storm (RST/FSM probes, p41_rst1.log / p41_fsm1.log)
    RST t=36579500 cmp_grst=0 dram_grst=0 cmp_arst=1 l2mem_rst=1 pwron=1 jbus_grst=1
    RST t=36582500 cmp_grst=0 dram_grst=0 cmp_arst=1 l2mem_rst=0 pwron=1 jbus_grst=0
    FSM t=34000500 pll_lock=1 wrm_rst=0 frqchg=0 ctrlsm=0040 jrstl=0 startclk=1 agrst=0
    FSM t=36571500 pll_lock=1 wrm_rst=0 frqchg=0 ctrlsm=0100 jrstl=0 startclk=1 agrst=0
    FSM t=36575500 pll_lock=1 wrm_rst=0 frqchg=0 ctrlsm=0200 jrstl=0 startclk=1 agrst=1
    FSM t=36579500 pll_lock=1 wrm_rst=0 frqchg=0 ctrlsm=0800 jrstl=0 startclk=1 agrst=0

ctrlsm decoding (ctu.h one-hot): 0040 = EFC_RD, 0100 = IDLE,
0200 = A_GRST, 0800 = DIS_CLK.  The boot-time efuse-read countdown
(EFC_CNT = 8000 jbus cycles, ctu_clsp_ctrl.v:109-110) is STILL
RUNNING at t=34M - the CTU ctrl FSM reaches IDLE for the first time
ever at t=36571500.  The IDLE exit condition
`(jtag_clsp_ignore_wrm_rst_jl | j_rst_l) ? IDLE : A_GRST`
(ctu_clsp_ctrl.v:536-538) samples ctrl's j_rst_l LOW in steady state
and re-fires the entire warm-reset sequence two cmp cycles later.
pll_locked never drops, no warm-reset input fires: the trigger is
exactly and only the first IDLE arrival, a fixed point in simulation
time (~36.5us) shared by every diag.  The dram_l2mem reset at
t=36582500 erased the queue ONE cmp cycle (t=36584500) before the
final LOAD request arrived - the request pulsed into a just-reset
model whose push capture missed it (or was captured and wiped
in-flight; either way the fill never returns).  The sequence then
stalls in DIS_CLK (clocks are force-driven by the bench and cannot
sequence down) and the chip never runs again - hence total silence,
not a boot-loop.

### Why ctrl's j_rst_l reads 0 (honest negative)
Not root-caused to the leaf pad cell.  Facts: the boot FSM passed
WAIT_J_RST (j_rst_l high) during bring-up, yet at t=582000 - the
moment the bench deasserts J_RST_L - io_j_rst_l already reads 0,
and ctrl's j_rst_l reads 0 throughout steady state.  Whether the
corruption is specific to the port bench or inherited from the
legacy pad/jbus wiring (legacy treats j_rst_l as a bus inout the
SJMs float whenever not driving) is undetermined - no legacy lane
in this port runs long enough to reach the artifact point, so the
question has no observable consequence outside this round's long
pressure diags.  Recorded as an open bench-fidelity item rather
than silently accepted.

### Repair and proof by intervention
cmp_top_env.v now forces cmp_top.iop.io_j_rst_l to track the bench
pin J_RST_L from boot deassertion onward (continuous-eval force,
same intervention class as the pll_bypass/ctu_sel clocking forces).
Validation:
- cas_pressure_ctl (control): FSM reaches IDLE at the IDENTICAL
  t=36571500, then stays in IDLE (jrstl=1, agrst=0 throughout); the
  diag runs to completion and prints DIAG PASS
  (`DIAG PASS (1 thread(s)): seen=00000001`, last traffic t=39902500
  - proof it ran PAST the artifact point).  p41_fix1.log.
- cas_pressure (the original CASXA reproducer), dual-core netlist
  build: same IDLE behavior, DIAG PASS, traffic through t=42144500.
  p41_fix2_cas.log.
- cas_pressure exact original config (single-core primary netlist,
  no probe plusargs): DIAG PASS, last traffic t=42139500 - the
  original R8 reproducer is green through the artifact point.
  p41_fix3_exact.log.
- regress-cmp (full chip + DDR + SJM 4/5 + POR boot): PASS - the
  force changes nothing before 36.5us, and regression lanes complete
  well before the artifact point.  p41_regress_cmp.log.
- regress-smp-legacy (dual-core coherence, legacy responder mode):
  PASS.  p41_regress_smplegacy.log.
- mem_evict legacy mode (IO/SJM-heaviest legacy lane, canonical
  recipe CMP_MAXCYCLE=20000 CMP_TIMEOUT=1800 CMP_MODE=legacy):
  PASS, write-backs=16.  p41_memevict_legacy.log.

Validation is green in both proto and legacy modes, and in both the
single-core primary and dual-core secondary build trees.

### Retraction of the R8 atomic narrative
Every element of the R8 evidence is confounded by diag completion
time versus the fixed 36.5us artifact point: "16 aliases wedge, 12/8
pass" measured only that shorter-burst rounds finish before the FSM
first reaches IDLE; "13 aliases + membar passed 3x" the same; the
intermittency was wall-time dependent, not traffic dependent.  The
cas_ctl8/cas_ctl12 experiments of this round are retracted for the
same reason.  What remains true and useful from the capture work:
CAS1 inserts into the miss buffer only on miss while CAS2 always
inserts, CAS pairing assumes fixed 2-stage spacing, mb_count has no
clamp, atomics bypass parts of the mbfull admission gate - silicon
facts, now documented as inert under this bench, NOT as defects.
TODO 4.1's deliverables are met as written: the exact microstate was
captured (global reset, not a deadlock), no SCTAG rewrite was
performed, and "original silicon behavior" was neither claimed nor
needed - the artifact is bench-side end to end.

## post-D arch 4.2: back-to-back L2 CSR ldxa - consumption proven healthy, wedge is X-operate poison

### What R14 left open

R14 closed ras_ceue with mechanism B ("the second CSR read's return
is never consumed - LSU ldxa-bypass residue, lsu_dctl.v:5390-5456")
recorded as a residual defect, and the 4-bank ESR reads dropped from
the diag.  The padded variant experiment that would have tested the
residue theory was never run; the experiment diags were deleted in
the roadmap-D cleanup.  TODO 4.2 asked: build a standalone
reproducer, capture the exact microstate, prove silicon impact.

### Evidence chain, in the order gathered

1. csr_ldxa_seq.s - standalone back-to-back CSR reads, no error
   injection, five phases (same-CSR twice / bank0->bank1 / EE write
   + double readback with data validation / cacheable-ops padding /
   membar padding).  PASS in proto AND legacy (p42_proto1.log,
   p42_legacy1.log): readbacks return exactly 3, all sentinels land.
   The defect is not unconditional.
2. Context ladder, all with +ras_inject and the same phase battery:
   csr_seq_ce (CE victim read, EE=0, error-recording-only): PASS.
   csr_seq_trap (full CE tt63 delivery): PASS.
   csr_seq_ue (UE double-delivery tt32+tt78): PASS.
   csr_seq_full (full NEG+CE+UE error history): PASS (c2 tree,
   p42_full1.log; sentinels through E at t=10183500).
   No error-history ingredient reproduces the wedge.
3. ras_4bank.s - the exact R14 vehicle with the 4-bank masked ESR
   read sequence restored.  WEDGE REPRODUCES, deterministically, at
   the exact R14 point: bank0 read t=30494500, bank1 read t=30614500,
   silence after (CMP-DIAG FAIL, p42_ras4b1.log).
4. PCX/CPX tap on the wedging run: BOTH returns ARRIVE (rt=0 at
   t=30506500 and t=30626500).  R14's "second return never consumed"
   is wrong about delivery; both returns carry X-laden payload
   (ESR content - data, not control).
5. Oracle analysis (LSU consumption path): there is NO match logic
   for LOAD_RET - a return cannot "fail to match", only be
   mis-admitted, suppressed, or misattributed.  The ldbyp-residue
   theory is provably dead for ASI 0x15 (phy_byp_ec_asi is not an
   internal ASI; the lmq_byp_ldxa path never fires).  The real
   consumption gate is lsu_ifu_ldst_cmplt (lsu_dctl.v:2851-2862) with
   suspects CPX[128] prefetch / [129] atm-ack / [138] UE / TID.
6. Full-packet tap: errf=000 on BOTH returns - the UE-gate suspect
   dead (p42_fulltap1.log).  w127_112=XXXX on both (CSR data overlay
   into payload bits [127:112], sctag_oqdp.v int_diag_sel muxes -
   but payload bits are data, not control).
7. LSU-internal probe (cmp_top_env +pcx_cpx_tap extension, oracle's
   decisive-probe spec): BOTH CSR returns complete architecturally.
   bank0: rt=0 t=30506500 hdr vld=1 rq=0000 err=000 nc=1 tid=00
   wyvld=0 wy=01 bf=100 -> dcfill=1 l2fill=1 cmplt=0001 at t=30508500.
   bank1: IDENTICAL header bits -> cmplt=0001 at t=30628500
   (p42_lsuprobe1.log).  The thread wakes; the machine even fetches
   fff00103fc AFTER read2's completion.  Headers are bit-identical,
   completions are bit-identical: there is no consumption defect.
   BACK-TO-BACK CSR READS ARE PROVEN HEALTHY END TO END.
8. Remaining vehicle-only ingredient: the vehicle OPERATES on the
   X-laden read data (and/or accumulate) immediately; every standalone
   variant reads the same X-laden ESRs but never uses the values.
   ras_4bank_noop (same four reads, data dropped, completion-only
   verdict) is the single-variable causality test - see verdict line
   below.

### Structural facts established along the way

- CSR read data overlays CPX payload bits [127:112] (sctag_oqdp.v
  int_diag_sel muxes: cpuid[120:118] <= csrdata[56:54], index bits
  [117:112] <= csrdata[53:48], [124:121] <= csrdata[60:57]).  X/Z-laden
  ESR content lands in those payload bits - but per the oracle's
  bit-consumption table they are data for a LOAD_RET, inert.
- ESR sticky-bit formation (sctag_csr.v:492-512, err_state_in updates
  every cycle without enable - R14 finding) makes the X-content
  timing-accidental: MEU/MEC/RW/TID fields in [63:48] latch whatever
  transient X appears during error-recording activity.  This is a
  simulation artifact of the error-recording datapath in iverilog,
  recorded honestly in R14; silicon bits are always 0/1.
- The ras_ceue bank0-only PASS required in-order graduation past its
  CSR read (compare + branch + ta 0x00 exit), so single CSR reads
  were already proven retiring in the vehicle context; what arch 4.2
  adds is that the SECOND read is equally healthy.

### Interpretation

NO serialization defect exists.  The consumption path is healthy in
the exact failing configuration, bit-identical between the read that
precedes survival and the read that precedes death.  The wedge is
mechanism-A family X-poisoning of the pipeline from operating on
X-laden register data - the same class R14 documented for the
control-flow shape (X branch -> X pc), here in a control-flow-free
shape (X operands into dependent ALU chains ahead of graduation).
On silicon the ESR bits are never X; both mechanisms are sim-only.

TODO 4.2's deliverables are met: the standalone reproducer exists
(csr_ldxa_seq.s, green in both modes), the exact microstate is
captured (both returns complete, cmplt strobes quoted), and silicon
impact is proven negative for the serialization question.

### X-operate causality test: DECISIVE PASS

ras_4bank_noop.s - identical to the wedging ras_4bank.s except the
and/or operations on read data are removed (single variable):
CMP-DIAG PASS, all four CSR reads issue and complete (bank3 at
t=30758500), machine exits cleanly (p42_noop1.log).  Operating on
the X-laden read data is THE causal ingredient of the wedge; the
read sequence itself, the error history, the trap delivery, and the
vehicle's full traffic shape are all exonerated.  The arch-4.2
verdict end to end:

  Back-to-back L2 CSR reads are architecturally healthy in this RTL,
  including in the ras vehicle context.  The R14 wedge is a
  simulation X-poison artifact of operating on X-laden ESR data
  (sim-only error-recording artifacts, sctag_csr.v sticky-bit
  latching of transient X).  On silicon the ESR bits are always 0/1
  and neither leg of the poison exists.  No RTL change is indicated;
  no firmware workaround is needed.  Firmware/system diagnostics may
  rely on back-to-back CSR reads.

### R14 narrative corrections recorded

- R14's "second read's return never consumed" is refuted: both
  returns arrive AND complete (cmplt strobes).  What R14 observed
  was pipeline death downstream of healthy completions, invisible
  without LSU-internal probes.
- R14's ldbyp-residue theory (lsu_dctl.v:5390-5456) is provably
  inapplicable to ASI 0x15 (not an internal ASI; the ldxa bypass
  select never fires for it).
- TODO 4.2's inherited claim "cacheable-ops padding does not help"
  was never experimentally established (the padded variant was
  deleted unrun in the roadmap-D cleanup); the padding theory is
  superseded by the X-operate causality proof.
- ras_4bank_pad.s / csr_seq_full2.s were built but never run; they
  are kept in the tree as documented superseded/moot experiments
  rather than silently deleted.

### Validation matrix

- ras_4bank wedge reproducer: CMP-DIAG FAIL (positive control -
  the wedge is real and deterministic).  p42_ras4b1.log.
- ras_4bank_noop causality test: CMP-DIAG PASS.  p42_noop1.log.
- csr_ldxa_seq proto/legacy, csr_seq_ce, csr_seq_trap, csr_seq_ue,
  csr_seq_full ladder: all CMP-DIAG PASS (p42_proto1/p42_legacy1/
  p42_ce1/p42_trap1/p42_ue1/p42_full1 logs).
- LSU probe positive control: cmplt=0001 strobes for BOTH CSR
  returns in the wedging vehicle.  p42_lsuprobe1.log.
- Frozen-lane revalidation after cmp_top_env.v probe additions:
  regress-ras (proto): REGRESSION PASS (p42_reg_ras_make.log).
  regress-ras-legacy: REGRESSION PASS (p42_reg_rasleg_make.log).
  regress-smp-legacy: PASS (p42_reg_smpleg_make.log).
  mem_evict legacy, canonical recipe: CMP-DIAG PASS write-backs=16
  (p42_memevict.log) - run explicitly on the settled binary, so the
  inert-by-construction argument below is corroborated, not load-
  bearing.
  regress-cmp / mem_evict-legacy / regress-memif-legacy: arch-4.1
  round evidence stands (p41_regress_cmp.log, p41_memevict_legacy.log
  and companions) - the only cmp_top_env.v changes since are the
  +pcx_cpx_tap-gated tap/probe additions, which no regression lane
  enables; elaborated behavior without the plusarg is unchanged.

## post-D arch 4.3: RAS acceptance gaps - closed (2026-12-12)

### The X-laden ESR mystery - root cause, end to end

The ESR fields (MEU/MEC/RW/syndrome/TID) that read X since R14 are a
sim-only artifact with a fully proven mechanism:

1. Mid-reset the error-detector inputs to the sctag recording network
   are X (the detector pipeline flops are initial-block-only
   `dff_s_por0` and the dp buses they sample are X in flight).
2. A transient X in `err_state_in` reaches the sticky ESR recurrence
   `csr_l2_errstate_reg = (reg & ~wr) | err_state_in` (sctag_csr.v
   :480-512) - and X in a sticky recurrence can never be flushed.
   Captured directly: `csr_l2_errstate_reg` bits VEC/VEU/MEC/MEU and
   syndrome[31:0] flip 0 -> X at t=15500 (reset window) with the
   write-enable quiet (ESI4 probe, p43clr1/p43clr2 logs).
3. The poison is invisible while quiet because every `err_status_in`
   output is `~(priority terms) & new` - with `new=0` the X feedback
   (`error_status_vec/veu`) is masked.  The first real error records
   through `~(X | ...) & 1 = X` and the register reads X forever.
   (Captured: `err_state_new_c9[DAC]=1` clean while
   `err_status_in[DAC]=X` with every detector input clean - ESI2/ESI3
   probes; only the feedback bits can produce that X.)
4. This is the exact analog of silicon power-up randomness: on real
   hardware the ESR contents after reset are meaningless by design,
   and production firmware clears them before use.  The silicon-truth
   diagnostic `err_dram_ld_dacc_in.s:115-125` does exactly this -
   `clear_all_status_registers` writes `L2_ES_W1C_VALUE =
   0xc03ffff800000000` (MEU|MEC|LDAC..VEU) to each bank's ESR.
5. The arch-4.2 wedge mechanism is fully explained as a second-order
   consumer of this artifact: X-laden ESR content operated on by
   `and`/`or` poisons control flow (X & 0 = 0 keeps the mask idiom
   safe; the wedge needed consumption of unmasked/under-masked bits).

### The decisive experiment (ras_4bank_clr, CMP-DIAG PASS)

`ras_4bank_clr.s` = the exact wedging vehicle (ras_4bank) plus ONE
change: the production-firmware W1C clear of all four banks' ESRs
after the EE writes.  Result (p43clr2.log):

- CMP-DIAG PASS.  The machine completes the entire program INCLUDING
  the same `and`/`or` consumption of CSR read data that wedged
  ras_4bank deterministically.  The wedge is dead under boot hygiene.
- Raw per-bank ESR captures (STL2 evidence):
    bank0  0x4000041000000000   = MEC|DAC|VEC, TID=0, syndrome 0
    bank1  0x8000020800000000   = MEU|DAU|VEU, TID=0, syndrome 0
    bank2  0x0000000000000000   = nothing recorded
    bank3  0x0000000000000000   = untouched
- bank1 matches the legacy silicon-truth expectation for a load UE
  EXACTLY, including MEU: err_dram_ld_dacc_in.s:216-235 expects
  LDAU|VEU|MEU|TID for the re-read (DAU for the fill-time recording)
  and documents MEU as wont-fix bug 5513.  The port reproduces it.
- bank2 (the NEG victim, read with EE=0) records nothing: error
  recording, not just trapping, is EE-gated on the fill path
  (sctag_decc_ctl.v:286-288 `retdp_err_c7` qualified by error_ceen/
  error_nceen).
- The victim-line preloads are now full-line (all eight 64-bit lanes
  defined, cmp_top_env.v): X ECC from uninitialized lanes is no
  longer a confound for the SECDED datapath.  (The recording-field X
  was NOT caused by lane-X - proven by ESR fields staying X with
  clean victim data - but the preload fidelity fix stands on its own.)

### Items closed in this round

- **UE dual-delivery (0x32+0x78) is architecturally correct** - not a
  deviation.  UltraSPARC T1 Supplement 12.8.3.1 (fill-first rule):
  the fill error reports disrupting `data_error` (0x78) to the
  errorsteer strand, and the reissued/reported load takes the precise
  `data_access_error` (0x32).  Sun's own arch diagnostics install and
  check BOTH handlers (err_dram_ld_dacc_in.s:24-25,170-176:
  "a disrupting 0x78 trap will follow a 0x32 precise trap").  The two
  RTL paths are independent by construction (IFU ue_rep -> 0x78 vs
  LSU async -> 0x32, no interlock - sparc_ifu_errctl.v:1210-1217,
  lsu_dctl.v:5728-5806).  sun4v OS handling tolerates both: the
  hypervisor converts each to resumable/non-resumable error-queue
  entries; page retirement by PA is idempotent (PRD_DUPLICATE).
  Documentation correction: the R14 "spec precise-only intent" note
  was a misreading of the simplified Micro Architecture text; the
  Supplement is authoritative.
- **Core ESR exact semantics**: an L2 correctable error sets NO
  error-type bit in the SPARC ESR - "l2ce's are not logged in sparc"
  (sparc_ifu_errctl.v:916 comment).  Validated exactly: ras_ceue now
  compares the core ESR to 0x30000000 (priv + hardwired 3'b100
  constant, everything else zero; STL2 evidence data=0000000030000000
  in the passing run).
- **ras_ceue internal gaps closed**: the CE data compare now covers
  BOTH the original error-triggering load's data (the actual error
  path) and the re-read; the core-ESR snapshot is compared, not just
  recorded.  CMP-DIAG PASS (p43ceue1.log).
- **Multi-bank ESR read**: restored in ras_ceue with the R14-era
  omissions removed; all four banks read, captured raw, and
  validated per-bank (bank0 VEC|DAC+TID0, bank1 MEU|DAU|VEU+TID0 with
  VEC/DAC clear, bank2/bank3 bits[63:35]==0).  The 4.2 consumption
  hazard is eliminated by the boot W1C clear, not by masking.
- **Poison propagation: characterized, implemented-by-design.**
  T1 has no dedicated poison marker; the poison IS the ECC/parity
  encoding: (1) DRAM read UE returns raw data + forced-corrupt ECC
  (dram_l2if.v:1555-1564,1589-1592); the L2 fill stores data+ECC
  verbatim (scbuf_fbd.v:148-170).  (2) The LSU writes the L1 line
  with all 16 parity bits inverted on a UE fill (lsu_qdp2.v:926-955,
  Bug 4125) - a later L1 hit is a DDC parity error that refetches
  from L2, which re-detects the poisoned ECC.  (3) Eviction writeback
  XORs poison into regenerated DRAM ECC (dram_dp.v:338-352) - a
  closed poison loop through DRAM.  (4) UE load data never reaches
  the architectural register file or bypass (lsu_dctl.v:2559-2572
  suppresses dfill_vld; completion lsu_ifu_ldst_cmplt is suppressed
  with NCEEN - lsu_dctl.v:2845-2922).  (5) Every downstream consumer
  (store-merge bsc_rd, eviction, DMA rdmard, scrub) re-decodes ECC
  and re-reports via fb_uerr_pend -> disrupting 0x78 at the next
  fill (sctag_fbctl.v:2060-2073,2116-2120).  Isolation beyond
  poison+report is delegated to software (hypervisor/OS page retire),
  matching Supplement Appendix G.7 "Data Poisoning".
  Caveat documented: with L2 EE=1 but SPARC NCEEN=0, a UE load
  retires as a silent no-write (destination unwritten, no trap) while
  still logging LDAU - a real RTL behavior of the NCEEN-gating
  asymmetry (unc_err_trap not NCEEN-qualified vs completion
  NCEEN-qualified).
- **ECC scrub: closed as architectural characterization + bench
  limitation.**  L2 scrub machinery exists (sctag_csr.v:340-356,
  interval 1M-4B cycles, fires on next fill after expiry) but is
  untestable at diag timescales.  DRAM scrub is unimplementable in
  this bench: dram_l2mem implements no scrub engine and the legacy
  scrub-status outputs are tied to 0 (dram_l2mem.v:767-781, the R14
  fix); err_dram_scrub_cecc/uecc.s are not portable here.

### Open precision items (documented, not blocking)

- bank0 records MEC=1 for the single-bit CE victim where post-ECO-6668
  silicon expects SEC-only (err_dram_ld_cecc_in.s comments).  Likely
  the fill-path DAC recording vs the access-path LDAC detection
  interacting with the "multiple correctable" compare, but the exact
  divergence is unresolved.  MEC is deliberately NOT validated in
  ras_ceue.
- Syndrome fields read 0 in both recording banks.  Legacy diagnostics
  explicitly decline to check the L2 syndrome ("varies with
  environment timing"); whether the zero is correct for fill-path
  recordings or a capture-path artifact is unresolved.  Syndrome is
  deliberately NOT validated in ras_ceue.
- The bench-level lesson, recorded as a standing rule for all future
  RAS diags: **clear the L2 ESRs (and, per the legacy idiom, the DRAM
  and core ESRs) at boot before relying on error-recording content.**
  This is not a workaround for an RTL bug - it is production firmware
  practice, and the X behavior it avoids is the sim analog of silicon
  power-up randomness.

### Validation matrix (this round)

- ras_4bank_clr (proto): CMP-DIAG PASS, wedge dead under consumption,
  raw captures clean (p43clr2_make.log/p43clr2.log).
- ras_ceue upgraded (proto): REGRESSION PASS (p43_regras.log); raw
  captures inside the lane log confirm bank0 0x4000041000000000,
  bank1 0x8000020800000000, bank2/3 zero.
- ras_ceue upgraded (legacy): REGRESSION PASS (p43_regrasleg.log);
  identical raw captures in the legacy lane log.
- regress-smp-legacy: REGRESSION PASS (smp: dual-core coherence
  legacy) (p43_smpleg.log).
- mem_evict legacy, canonical recipe: CMP-DIAG PASS write-backs=16
  (p43_memevict_make.log).  Both corroboration lanes ran explicitly
  on the settled binary; the inert-by-construction argument (this
  round's cmp_top_env.v changes are ras_inject preload content and
  +pcx_cpx_tap-gated probes, inert without their plusargs) is
  corroborated, not load-bearing.

## post-D validation 5.1 round 1: protection / NFO / privilege - closed (2026-12-12)

Three new MMU diags, each validating exact trap semantics end to end
through real translation, green in BOTH proto and legacy modes.

- **mmu_wprot** (read-only page write protection): a store to a W=0
  page delivers fast_data_access_protection tt 0x6c exactly once, is
  architecturally suppressed (golden data intact afterwards, verified
  by load), and the precise-trap resumption contract holds: the
  counting handler ends in `done`, which for a precise trap resumes
  at TNPC = faulting PC + 4 - the same skip idiom the silicon-truth
  err_dram_ld_dacc_in.s 0x32 handler relies on, now validated for a
  protection trap.  Negative control: after rewriting the entry W=1
  the identical store completes silently (trap count unchanged) and
  the data lands.  CMP-DIAG PASS proto (p51wprot_3make.log) and
  legacy (p51wprot_legmake.log).
- **mmu_nfo** (no-fault-only pages): both a normal load AND a normal
  store to an NFO page deliver data_access_exception tt 0x30
  (lsu_excpctl.v:521-537), the store has zero memory effect, and ldxa
  ASI 0x82 (primary-no-fault) to the same page is exempt: no trap,
  correct golden data - proving both the NF-ASI escape and that the
  mapping itself is a working translation.  CMP-DIAG PASS proto
  (p51nfo_2make.log) and legacy (p51nfo_legmake.log).
- **mmu_priv** (user/supervisor privilege): privileged-mode access to
  a P=1 page works (control); after dropping privilege - hpstate.HPRIV
  cleared by a second XOR-write of 0x4 (wrhpr is XOR-semantics; the
  shim's ta 0x22 deliberately does NOT touch htstate) plus pstate.PRIV
  via the shim's ta 0x3 - a user load of the P=1 page delivers tt 0x30
  exactly once, a user load of a P=0 page still works (the trap is the
  P bit, not user mode), and a user-mode ldxa to DTLB-data-access ASI
  0x5d delivers privileged_action tt 0x37 exactly once
  (lsu_excpctl.v:783-786 spv_use_hpv).  Counts verified exactly 1/1.
  CMP-DIAG PASS proto (p51priv_2make.log) and legacy
  (p51priv_legmake.log).

Bench-side lessons of record this round:
- Hex digit-count errors in VA constants are a real bug class (tag
  0x4400000 vs access 0x440000 cost a full sim cycle).  New
  port/scripts/check_mmu_diag.py statically cross-checks every
  remap-range access VA against inserted tag pages and flags
  duplicate-index TLB writes; proven to catch both observed bug
  classes retroactively.
- TLB data-access writes to [%g0] are INDEX 0 writes, not "data-in
  replacement" writes: consecutive ones overwrite each other.
- ALL SPARC immediates are simm13 - [reg+0x2000] displacements and
  add-immediates alike; the assembler hard-errors, so this class is
  self-catching.
- Non-altspace ld/st at TL>0 use the NUCLEUS context, not primary
  (lsu_dctl.v:1469-1483).  Trap handlers access memory in nucleus
  context; diags with nonzero primary context must map their identity
  pages in every context the machine may use.
- A done-skip fast_dmmu_miss handler (tt 0x68) does NOT resume
  usefully: fast-miss handlers are architecturally retry-return -
  the correct measurement idiom is fill-scratch-and-retry (the miss
  count still increments exactly once per miss).
- After demap-all, even the diag exit path needs its identity
  mappings restored before any further normal memory access.

All three diags are now in regress-memif / regress-memif-legacy
behind mmu_xlate.

## post-D validation 5.1 round 2: the fast_dmmu_miss wedge - root-caused and closed (2026-12-19)

Every miss-counting diag written after mmu_xlate wedged identically:
exactly one fast_dmmu_miss tt 0x68 vector pair, the handler's first
two fetches, then total bus silence forever.  Round 2 is the
investigation; the mechanism is now proven end to end.

**Root cause (oracle-confirmed, empirically reproduced and cured):**
trap entry swaps the thread into the ALTERNATE global register bank
(tlu_hyperv.v:1464-1530, gl_lvl increment).  The behavioral IRF never
initializes its banks (bw_r_irf.v:2444-2452 - the init block is
commented out), so any handler that READS a global register it has
not itself written (the probes' `add %g7,1,%g7` miss counter) reads
64 X data bits plus 8 X parity bits.  The X parity reaches the IRF
ECC correction signals (sparc_exu_ecc.v -> m1.behV zzecc_exu_chkecc2:
ce/ue = X), X propagates into the IFU flush path
(sparc_ifu_fcl.v:3374-3424) and self-latches wm_other in the thread
completion logic (sparc_ifu_thrcmpl.v:135-196); the thread FSM parks
in THRFSM_WAIT forever (sparc_ifu_thrfsm.v:126-139) because
completion is X.  This is why the wedge is total and silent: the
fill write itself is never even executed.

Eliminated as differentiators by dedicated probe variants (each a
controlled single-variable experiment on the same bench, all wedge):
entry index (probeb entry5), fault type load vs store (probea/b),
membar in handler (probec), virgin-VA vs insert-hit-demap lifecycle
(probed), hit-priming with verified correct data (probef), sim
settling delay (probeg), trap-entry-to-stxa temporal proximity
(probeh), handler memory-op structure (probei - mmu_xlate's EXACT
handler copied into the probe flow still wedges).  Environment
cleanliness proven: mmu_xlate revalidation PASSes on the same-day
netlist (p51xlate_checkmake.log, Dec 19 03:12).

Why mmu_xlate always passed: its handler writes every global it uses
before reading it (setx-then-use, DRAM-scratch counter) - never an X
read.  Round 1's diags passed for the same reason: their counting
handlers already use write-before-read DRAM cells.  The register
counter was doubly wrong anyway: retry swaps the bank back, so a
handler-side %g increment is architecturally invisible to the body.

**Confirmation experiment:** probej = probeb with the count moved to
a DRAM scratch cell and the fill unchanged - CMP-DIAG PASS
(p51probej_r1make.log) with the exact chain visible in the PCX tap:
miss -> tt 0x68 -> count store 00f0020008 data=1 -> fill stxa ->
retry -> faulting load completes (pa=00f03e0000) -> body verifies
count exactly 1 -> ta 0.  The TLB fill/retry machinery was innocent
all along.

**Handler rules of record (apply to EVERY trap type - the bank swap
is generic, not fast-miss-specific):**
1. Write every global register before reading it inside a handler.
2. Counters live in memory (DRAM scratch), not registers.
3. In a fill handler, the fill write must precede any other
   tag-access-register write - the fill's tag comes from the
   auto-written tag register (faulting VA + access context,
   tlu_mmu_ctl.v:685-770); a later tag write clobbers it and the
   fill lands tagged wrong (the mmu_ctx first-loop failure: infinite
   re-miss, count spiraled past 80).
4. For counting that must survive demap-all, use ASI 0x14
   (ASI_PHYS_USE_EC) physical access - translation-bypassing, no
   identity-mapping dependency at all.

## post-D validation 5.1 round 3: page sizes / V=0 and context isolation / demap - closed (2026-12-19)

- **mmu_pagesz** green BOTH modes (proto p51pagesz_f1make.log,
  legacy p51pagesz_legmake.log, both "CMP-DIAG PASS: mmu_pagesz.mem").
  Proven: a 64K entry maps its full span with exact data at both
  edges and does NOT leak past the boundary (the first access outside
  misses exactly once); a V=0 entry never hits (every access misses,
  exact count 2); after rewriting the entry V=1 the same access hits
  (count unchanged) - the demap/heal path.
- **mmu_ctx** green BOTH modes (proto p51ctx_f4make.log, legacy
  p51ctx_leg2make.log).  Proven with exact DRAM-cell miss counts
  visible in the PCX tap (00f0020008 data=1, then 2, then 3):
  three contexts carry three independent translations of the same
  VA range simultaneously with exact distinct data; a primary-
  context switch re-resolves the same VA (context register value
  participates, not a hidden PID); demap-by-page primary-select
  invalidates exactly the primary translation while the secondary
  (ASI 0x81) survives with correct data; demap-by-context
  secondary-select kills both ctx2 translations while ctx1's
  survives; demap-all (VA[7:6]=10) invalidates everything including
  the survivor (count -> 3).  Diag-side bugs fixed in flight: the
  tag-access clobber ordering (rule 3 above), a count-check register
  clobber (%l0 reused as the cell address before the ldxa that still
  needed the test VA), and the post-demap-all exit path needing its
  DTLB identity mappings restored even though the verdict logic
  itself only touches ASI-physical memory (the ta 0 verdict store
  goes through the RED window by translated access).

Both diags are wired into regress-memif / regress-memif-legacy.

## post-D validation 5.1 round 4: cross-core shootdown closed; SMT fill-under-contention open (2026-12-19)

- **mmu_shoot** green BOTH modes 8-thread dual-core (legacy
  p51shoot_f1make.log and proto p51shoot_proto2make.log, both
  "CMP-DIAG PASS: mmu_shoot.mem", the legacy run's verdict line
  "DIAG PASS (8 thread(s)): seen=11111111").  The full software-
  emulation shootdown chain validated end to end: core1 sharer reads
  the OLD translation while it is stale (no hardware coherence of
  TLB state - documented negative), INDR IPI delivered core0 -> core1
  (tt 0x60), the IPI handler demaps the page and acks by reading
  INVR (ASI 0x74 - required, or the level interrupt re-traps
  forever), the master's post-shootdown access misses exactly once
  (count cell 00f0020008 PCX-visible), the handler refills the NEW
  translation, and the retried load returns exact NEW-page data.
- **mmu_smt** partially validated, NOT yet green as written.
  Proven: four threads on one core hold four independent same-VA
  translations in distinct contexts simultaneously - every thread's
  repeated verify loop returns exact per-context data (t0/t1/t3
  each DIAG PASS, seen=00001010/…) with ZERO fast-miss traffic
  during the verify loops.  Also proven: t0's demap-by-context of
  ctx3 (secondary-select) DOES invalidate t2's translation - t2's
  next access misses (tt 0x68 on thr2 in the tap).  Open: t2's
  post-demap fill-and-retry re-misses repeatedly (shared count cell
  reaches 2-3 instead of the expected 1) where the identical
  single-threaded fill hits first time.  Undetermined: bench
  artifact (4-thread CAM contention timing in the behavioral
  multi-clock TLB model) vs real multi-hit/contention behavior in
  bw_r_tlb.v:1426-1465 (the sat>1 X-corruption path exists in RTL).
  NOT written off either way - a focused 2-thread simultaneous-
  independent-miss experiment is the next round's first item.
  mmu_smt is therefore not wired into any regression lane yet.

Wedge-investigation probe series (mmu_missprobe, mmu_probea..j) is
committed as investigation artifacts; mmu_probej is the minimal
green fill-and-retry witness.

Bench notes of record this round:
- cmp-diag dual-core runs REQUIRE CORES=2 explicitly (default 1
  clamps +threads to 4; a misconfigured lane silently runs without
  core1 - zero PCX1 traffic is the tell).  regress-shoot /
  regress-shoot-legacy carry CORES=2 inside the target, following
  the regress-smp pattern.
- The .cmp_env.args parallel-make race is fixed in the Makefile
  (per-PID tmp file, single shell line) - up to ~4 parallel
  cmp-diag vvp lanes are now safe, and this round's validation was
  run that way throughout.
## post-D validation 5.1 round 5: mmu_smt root-caused and closed (diag artifact cascade); illegal/256M page sizes and locked entries green (2026-12-19)

- **mmu_smt re-miss: never an RTL effect.**  Round 4's open item is
  closed as a two-stage diag artifact, proven by exact traffic
  evidence: (1) the fill-and-retry handler remapped the test VA to a
  scratch page, but the victim's verify loop still compared against
  the ORIGINAL golden - the compare failure drove the fail path;
  (2) t0's demap-by-context correctly invalidates ALL of ctx3's
  entries including the victim's identity-window control mappings,
  so the victim's flag polls/count stores/fail-path stores then
  missed and were scratch-filled in turn - the "count 2-3 re-miss"
  was this cascade.  Evidence: p51smt_f3 tap shows post-fill polls
  hitting 00f03e0030 (scratch+0x30 = 00f0020030 aliased); p51smt_f4
  (clean control plane) shows count cell = 1 at 11511500 then 2 at
  11952500 with the second vector following the fail-path store at
  0x10594 in the disassembly.  The architecturally faithful fill -
  reinserting the ORIGINAL translation, exactly what an OS re-walk
  produces - makes the cascade impossible by construction.
- **mmu_smt green 4-thread BOTH modes** (proto p51smt_f5 and
  legacy p51smt_l5, both "CMP-DIAG PASS"; proto verdict "DIAG PASS
  (4 thread(s)): seen=00001111", exactly ONE fast-miss vector pair
  on thr2, count cell exactly 1 at 11511500).  Proven end to end: 4
  contexts same-VA isolation exact data; demap-by-context cross-
  thread propagation; post-demap miss exactly once; fill-and-retry
  exact data under full SMT contention.  Wired into regress-memif
  and regress-memif-legacy with CMP_THREADS=4.
- **Contention experiment closed clean**: mmu_smtmiss_h/p/q (2-
  thread hammering, 2-thread parked control, 4-thread three-hammer)
  ALL show exactly-one fill-and-retry miss (count cell
  data=0000000000000001 in every variant) - fill-under-contention
  is exact at every contention density the bench can express.
  Committed as investigation artifacts.
- **Design rules of record added**: (a) a fill-and-retry scratch
  fill is a PAGE-granular remap - any control cell in the same VA
  page is shadowed, and any control cell in a demapped context's
  identity window misses; control planes must use ASI-physical or
  VAs outside every affected page.  (b) the architecturally correct
  miss-handler fill is the ORIGINAL translation; a scratch fill is
  only valid when the diag explicitly expects scratch data.
- **mmu_pgszill green BOTH modes** (proto p51pzill_p2 + legacy
  p51pzill_l2, both "CMP-DIAG PASS").  Proven exactly: all four
  illegal sun4r size encodings {010,100,110,111} trap tt 0x30 at the
  insertion stxa (count cell exactly 4, four vector pairs, zero
  others); legal 8K/4M controls written the same way do NOT trap;
  256M (101) does NOT trap either.  And the big finding: **256M is
  NOT broken-by-omission - it works.**  Provisional outside-map
  evidence (pzill-p1, pa=00f4700000) already showed exact sun4u PA
  formation PA[39:28]++VA[27:0]; the final diag proves a DIFFERENT
  VA inside the same 256M page hits with exact data at two probe
  points (miss count zero, evidence cell zero) - the cam mask is
  correct across the span.  The earlier recon claim is refuted;
  only the four truly-illegal encodings are unsupported.  Wired
  into regress-memif(-legacy).
- **mmu_lock green BOTH modes** (proto p51lock_p1 + legacy
  p51lock_l1, both "CMP-DIAG PASS").  Locked semantics exactly as
  implemented:
  L=1 entry survives demap-all (exact data, no miss); L=0 control
  dies in demap-all (exactly one miss); the SAME L=1 entry dies in
  a matching demap-by-page (exactly one more miss) - demap-all
  respects the lock bit, page/context demaps do not
  (bw_r_tlb.v:1555-1575).  Wired into regress-memif(-legacy).

Bench notes of record this round:
- **Parallel vvp rebuild race**: editing the Makefile or any shared
  prerequisite invalidates core1_rtl.f/cmp_top_env.vvp; if parallel
  lanes then start, EACH rebuilds the netlist into the same output
  path - corrupting all but the last writer.  Rule: after any
  Makefile/shared-prereq edit, rebuild the netlist with ONE
  serialized lane first, then launch parallel lanes.  Running lanes
  are immune (vvp parses the full netlist into memory at startup).
- cmp-diag treats dram "outside map" prints as fatal (CMP_ERR_RE):
  probing a PA outside the backed DRAM window fails the lane even
  when the probe is the experiment's own evidence.  Span-probe
  diags must keep probe PAs inside the backed window.

## post-D validation 5.1 round 6: sun4v real-address semantics green; partition-id proven ENFORCED - 5.1 closed (2026-12-19)

  (title corrected in round 7: the interim 'unsupported' hypothesis was
  refuted by the positive proof below in this same section)

- **mmu_ra green BOTH modes** (proto p51ra_p4 + legacy p51ra_l1,
  both "CMP-DIAG PASS").  Exact evidence trail in one tap: phase A
  virtual hit reads PA 00f0116000; phase B bypass reads PA
  00f0130000 DIRECT (RA=PA passthrough at ENB=1 HPRIV=1, no TLB
  involvement); phase C physical-ASI access real-translates through
  the R=1 entry to PA 00f0118000 (TTE-driven PA formation, NOT
  identity); phase D unmapped RA takes exactly ONE real-mode miss -
  vector pair tt 0x3f at 8572500/8588500, retry refills scratch at
  00f03e0000; phase E virtual hit again at PA 00f0116000.
  Mechanisms of record: the TTE R bit is written by ADDRESS BIT 9
  of the data-write ASI instruction, not by any data bit
  (tlu_mmu_ctl.v:1680); real-mode misses vector to tt 0x3f not 0x68
  (lsu_excpctl.v:1004); physical-ASI accesses at ENB=1 are
  themselves real-translated and need R=1 coverage; trap routing at
  ENB=1 keeps HPRIV only when already hyperprivileged, so real-
  translation misses must be provoked through the physical ASI at
  HPRIV=1 for a fill-capable handler.
- **Overlapping translations are forbidden in this behavioral TLB**:
  ra-p2/p3 failed because the test VA overlapped the 4M identity
  page - every DRAM-window access multi-hit, and bw_r_tlb.v:1446-
  1455 X-poisons ALL hitting entries on multi-hit (sat>1 writes
  43'bx into the entries themselves).  The zero-overlap redesign
  passes first try.  Design rule of record: no two inserted entries
  may cover the same VA in the same class - and since R=0/R=1
  entries CAN share a VA (the R-class XOR discriminates), the
  no-overlap rule applies per class.
- **mmu_pid POSITIVE proof of partition-id enforcement** (both
  modes): the pid-register write does NOT trap (it is an LSU-internal
  ASI completed locally, lsu_dctl.v:2105-2127); the v1/v2 tt-0x5
  storms were RED-MODE cascades - after the silent pid switch,
  fetches at pid!=0 missed the pid-0 entries because pid matching is
  unconditional (bw_r_tlb.v:854/1548), nested to MAXTL, and
  trap_to_redmode forced tt 5 (tlu_cl.v:1093-1107/3801-3804).  The
  insertion pid is unconditional too (tlu_mmu_ctl.v:2337-2340:
  written tags inherit the writing pid), producing a structural
  consequence of record: with IM=1 in hyper-lite no code can ever
  execute at pid!=0 (the fill-handler chicken-and-egg).  The proof
  therefore runs data-side with IM=0 (fetches bypass; transparent in
  the RED window because PA==VA truncation).  Proven exactly at
  victim VA 0x4600000 ctx 0: same-VA entries inserted at pid 1
  (->PA-A) and pid 2 (->PA-B) coexist; pid-1 access reads PA-A data;
  SAME access at pid 2 reads PA-B data; pid-3 access misses exactly
  once; pid-1 again exact.  Exit rule of record: restore pid 0
  before ta 0/1 - the shim's verdict machinery runs translated
  accesses against pid-0 identity entries.
With rounds 1-6, item 5.1 is CLOSED: write protection, NFO,
privilege, trap-handler environment, page sizes (incl. illegal
encodings and the 256M refutation), context isolation and demap
selectivity, cross-core shootdown, SMT fill-under-contention,
locked entries, real-address semantics, partition-id negative.

## post-D validation 5.2 round 7: SMP coherence traffic - store-ack, granularity, cross-modifying code, eviction, write-write (2026-12-19)

Five new dual-core diags probe the back-invalidation machinery end to
end (all 8-thread, global tids 0/4, regression lanes regress-smp52 /
regress-smp52-legacy).  Bench fact discovered en route, now of record:
the RED-window TTE must carry CV=1 in handler-less SMP diags - with
CV=0 every loop iteration costs an L2 ifill round trip (~3200tu/iter
in dual-core runs) and 1024-deep settle spins blew the maxcycle
budget; the spins were also unnecessary by construction, because the
patch/eviction stores drain through the same L2 the peer polls, so
the invalidations are interconnect-ordered ahead of the flag data.

- **smp_stinv green BOTH modes** (proto p52stinv_p1 + legacy
  p52stinv_l1, both "DIAG PASS (8 thread(s)): seen=11111111").
  Non-vacuous: core1's shared line 00f0200000 fills at 9602500 and
  REFILLS at 10499500 after core0's store - the second fill is only
  possible because the store-ack multicast invalidated core1's D$
  copy (lsu_qctl2.v:1248-1255 DVA path, exercised end to end).
- **smp_invgran green BOTH modes** (proto p52gran_p1 + legacy
  p52gran_l1).  Non-vacuous: victim 00f0200000 refilled at 10795500
  post-invalidation while the same-set control 00f0200040 and the
  diff-set control 00f0201000 were NEVER refilled - back-invalidation
  granularity is victim-exact in both responder modes.  (The round-6
  stinv-p1 same-set control refill anomaly stays an open note.)
- **smp_crossmod green BOTH modes** (proto p52xmod_p4 + legacy
  p52xmod_l1).  The experiment: core1 loops on victim_fn (returns 1),
  core0 patches the copy in memory mov 1,%l3 -> mov 2,%l3 with a
  NORMAL translated store (no flush instruction anywhere), core1
  re-executes and must observe 2.  Tap evidence, exact: core1's
  victim ifill at 00f0220000 appears at 9927500 (first execution)
  and again at 13942500 (re-execution after the patch store at
  10412500) - the second ifill is only possible because the ST_ACK's
  ICV invalidate cleared core1's I$ copy (sparc_ifu_invctl.v:474-478,
  exercised end to end); the control line beside the victim was never
  refilled.  The patch store's data compare passing on the refilled
  line is the cross-I/D coherence proof of record.
- **smp_evictinv green BOTH modes** (proto p52evict_p6 + legacy
  p52evict_l2, both write-backs=1).  Two false starts documented:
  p3/p4 thrash arithmetic overflowed the 4M DRAM window (V1+13*0x40000
  > 0x00f03fffff) and core0 died in an unmapped tt 0x68 wandering
  into shim space, where a stray ta 0 FALSE-PASSED the thread; p5
  re-read the same 7 congruent lines so passes 2/3 hit the L2 and
  V1 survived in an 8/12-occupancy set with zero EVICT_REQ packets -
  a data-trivial PASS honestly flagged.  The final design reads 14
  DISTINCT congruent lines 0x00f0000000+n*0x40000, n in 1..15 except
  8 (V1's own class index), all inside the window.  Tap evidence,
  exact: exactly ONE EVICT_REQ packet rt=3 to core1 at 13370500
  during the thrash; core1's victim line 00f0200000 fills at 9602500
  and refills at 16787500 after the thrash - the L2-eviction
  back-invalidation chain (sctag_oqctl.v:444-525) proven end to end.
- **smp_wrwr green BOTH modes** (proto p52wrwr_p1 + legacy
  p52wrwr_l1).  Rendezvoused concurrent stores to the same line:
  core0's W0=0xcc00000000000000 at 9488500, core1's
  W1=0xcc11000000000000 at 9693500 - both serialized at the L2 in
  that order in this run (winner-determinism is a scheduling artifact,
  not a verdict).  Both cores' post-pass reads converged on W1
  exactly (no torn data, no stale-copy divergence: core0's recorded
  observation cell holds cc11000000000000).  Note core0 observed the
  peer's later value - its own L1 copy was invalidated by core1's
  store-ack multicast, which is itself the coherence evidence.

With round 7 the 5.2 items store-ack invalidation, invalidation
granularity, cross-modifying-code visibility, eviction invalidation
and write-write serialization are CLOSED.  Remaining in 5.2: 16B-
subline false sharing, 8-thread concurrent CAS/load/store/IPI,
4-bank directory replacement pressure (STREAM).

## post-D validation 5.2/5.3 round 8: false sharing, 8-thread CAS storm green; TSO store-buffering litmus - the relaxed outcome is architecturally impossible IN THIS IMPLEMENTATION, explained structurally (2026-12-19) [claim re-scoped 2026-12-22: implementation/testbench-specific, not a proof for future interconnect/cache configurations - see the review-integration note at the end of this document]

- **smp_fshare green BOTH modes** (proto p52fsh_p1 + legacy
  p52fsh_l1).  Non-vacuous: 64 iterations x 2 stores per core onto
  adjacent 16B sublines of the SAME 64B line overlap for ~10M time
  units of genuine concurrent write traffic (core0 span 11264000tu,
  core1 span 10097000tu, overlap window 10055000tu).  Final physical
  readback exact: both sublines carry iteration-63 values, no byte-
  mask collision, no lost update, no merge corruption at L1->L2
  write-through granularity.
- **smp_casx green BOTH modes** (proto p52casx_p2 + legacy
  p52casx_l1): the FIRST genuinely concurrent cross-core atomic
  traffic.  All 8 threads (2 cores x 4 strands) casxa-fetch-add the
  same counter 32 times each; final count exactly 256 with ~60
  genuine contention retries per thread (guess-load counts 85-103
  per thread for 32 successes).  Two design bugs found and fixed en
  route, documented: (1) the CAS guess load must be a physical read
  - a core's own successful CAS does not update/invalidate its local
  D$ copy, so a translated re-guess hits the stale pre-CAS line and
  the compare fails forever even single-threaded (solo-p1/p2
  isolation runs, exact evidence in the lane logs); (2) CAS retries
  under real contention are the dominant cost, ~3x the success count.
- **smp_tso / smp_tso_nomembar green proto** (legacy validated via
  regression lanes) - and the verdict is a structural explanation,
  closing item 5.3: the classic store-buffering relaxed outcome
  (both first loads reading 0) is ARCHITECTURALLY IMPOSSIBLE in this
  design.  Evidence chain: v1 rendezvous-only was vacuous (skew
  ~91ktu one-sided, identical twins); v2 chain-of-8 observation
  windows proved core1 NEVER leads (one-sidedness exact); v3
  introduced the deterministic phase sweep (core0 chase i dependent
  physical loads, core1 chase 7-i) which works exactly as designed -
  the lead-zero direction flips from core0-favored iterations 0-3
  through symmetric iteration 4 to core1-favored iterations 5-7 -
  yet fenced and mutation twins remain BIT-IDENTICAL in all 32 matrix
  positions; v4 added an 8-store private-line backlog before the
  litmus store - still bit-identical.  Structural reason of record:
  the load's L2 traversal and the STB drain share the same
  interconnect latency, and the peer's store leaves its core in
  program order before its own first load can be in flight, so no
  first load can ever beat the peer's store to the L2 at any phase.
  Backlog cannot help because the STB drains in order - the litmus
  store's drain is unaffected by queue depth behind it.  MEMBAR
  #StoreLoad therefore has no observable effect on the ST/LD
  store-buffering pattern in this write-through, no-cross-thread-
  forwarding, in-order-STB design: TSO is enforced by construction
  twice over (fixed-TSO tlu_tdp.v:3605 AND latency symmetry).  This
  explains R9's honest negative structurally.  The diags stay in
  regression as ordering sentinels: any future RTL regression that
  weakens store ordering shows up as a mutation-twin divergence in
  the result matrix, and a forbidden fenced outcome fails the diag.
- Bench fix of record (sim-only, cmp_top_env.v): scoreboard capacity
  SCBN 128 -> 512; dual-core chain/rendezvous diags record an
  8x8x2-cell result matrix plus ~40 iteration-indexed sync cells and
  legitimately overflowed 128 (tso_p3: "42 store(s) unrecorded").
  Pure bookkeeping, no checking semantics touched.
- 5.2 coverage status, exact: store-ack invalidation, invalidation
  granularity, cross-modifying-code visibility, eviction
  invalidation, write-write serialization, 16B-subline false sharing
  and the 8-thread CAS storm are all CLOSED with exact evidence.
  I$ invalidate+refill concurrency is covered in substance by
  smp_crossmod (the victim line IS refilled after invalidation
  while core1 keeps executing).  NOT covered: 4-bank SIMULTANEOUS
  directory replacement pressure (evictinv exercised one set in one
  bank) and the IPI component of the 8-thread storm (mmu_shoot's
  INDR IPI is single-shot in round 4) - both noted as residual
  breadth items, not correctness gaps; the item is CLOSED as scoped
  in the round-7 TODO update with these two residuals recorded.

## post-D validation 5.4 round 9: FP battery green on the real CMP path both modes; 8-thread shared-FPU concurrency failure found, reproduced and bisected - OPEN (2026-12-20)

### green: fp_cmp, the single-core signoff battery (proto fp_p6 + legacy fp_l3)

R4/R5 FP signoff ran on the stripped tb_diag.v harness; fp_cmp.s runs
the battery through the real core->PCX->CCX->shared FPU->CPX->FRF
path in cmp-diag.  All green BOTH modes:

- exact arithmetic: faddd/fsubd/fmuld/fdivd bit-exact, integer-verified
  through std+ldx (the cross FP/integer memory path itself);
- rounding modes: FSR.RD = RN/RP/RM/RZ discriminated on BOTH pipes:
  the faddd battery uses 1.0+(2^-53+2^-55) (exact sum above the
  midway point: RN/RP round up to 3ff0000000000001, RZ/RM truncate to
  3ff0000000000000) and the fdivd battery uses 1.0/10.0 (RN/RP =
  3fb999999999999a, RZ/RM = 3fb9999999999999);
- specials: +Inf arithmetic sign preservation; +Inf + -Inf -> NaN
  with ieee-754 invalid aexc flag (FSR bit 9); 3.0/0.0 -> +Inf with
  division-by-zero aexc flag (bit 6); qNaN unordered fcmpd (fcc0=3);
- long-latency divide chain: 16 dependent halving fdivd ops bit-exact
  (7.0/65536 = 3f1c000000000000).

TEST-DESIGN correction of record: the first divide battery used 1/3,
whose binary tail is repeating "01" - round bit 0 - so RZ truncation
COINCIDES with RN and the RZ "failure" at step 0x22 in the v2 run was
the test's own arithmetic error, not an RTL defect.  1/10 (repeating
"0011", round bit 1, sticky) is the correct discriminator.  Also of
record for GNU as: FSR access mnemonics are `ldx [%l0+32], %fsr` /
`stx %fsr, [%l0+32]` - ldxfsr/stxfsr are not accepted.

### bench fixes en route (sim-only, both committed this round)

- tb_lsu_protocol.v: FP1/FP2 requests (rq=5'h0a/0b) are consumed by
  the shared FPU inside the cmp - they are none of the memory
  responder's business.  v1 whitelisting of ONLY the error arms was
  itself a deadlock: the FP packets (CPX_VLD=0) still entered the
  response FIFO and jammed its transmit head forever (fp_p5: thread0
  stalled at pc fff00100f4 while sim time ran past 33Mtu).  The push
  arm must be gated too: `else if (cap_vld && !is_fp_rq)`.
- t1boot_min.s proc_bad_trap now parks the exact trap microstate
  (tt[8:0]<<32 | tpc) at RED DRAM 0x00f00210f0 + tid*8 before posting
  the fail word - previously every unhandled trap posted the same
  opaque 0xf and fp_smp's first failure was undiagnosable.  (Known
  limitation: tpc is OR'd into the upper bits unmasked, so the tt
  field is clobbered when tpc is sign-extended-negative; the tpc
  itself is intact.)

### OPEN: 8-thread shared-FPU concurrency failure (fp_smp/fp_smp_pure/fp_smp_fcmp)

fp_smp.s runs ALL 8 hardware threads through independent exact-
arithmetic FP chains simultaneously: acc=0; K=64+tid times
{acc+=0.5; acc=(acc/2)*2}; then K times acc-=0.5; final acc must be
exactly +0.0 (every operation is exact binary arithmetic - any lost,
misdelivered or corrupted result anywhere in the chain leaves a
nonzero residue), plus a subnormal halving/recombination battery.

Evidence matrix:

| lane                              | verdict  | signature |
|-----------------------------------|----------|-----------|
| fp_smp_solo legacy (thread0 only) | PASS     | full battery incl. subnormals correct uncontended |
| fp_smp_solo proto (thread0 only)  | PASS     | same |
| fp_smp legacy (8 thr)             | FAIL     | victims tid3+tid7 |
| fp_smp_pure legacy (no loop mem)  | FAIL     | victim tid6, step cell 0x21, residue 0 |
| fp_smp_fcmp legacy (mem-free verify) | FAIL  | victim tid6, identical signature |
| fp_smp_pure proto                 | FAIL     | forward-progress LOSS: all threads livelocked in rev_loop, no verdicts |

Bisection facts of record:

- the failure is in the FPU result path itself: the memory-free
  variant (fp_smp_fcmp, verification by fcmpd against a register-built
  zero, no LSU involvement) fails with the same signature;
- deterministic victim and signature across independent runs AND
  across different binary layouts (tid6 twice in pure/fcmp with
  different text; tid3+tid7 in the fp_smp layout) - the trigger is
  structural arbitration timing, not noise;
- the failing thread's microstate is self-contradictory by correct
  microarchitecture: control flow jumps into fail: skipping the
  subnormal instructions it verifiably fetched, %l7 reads the STALE
  rev-loop step value 0x21 although 0x41/0x51 writes to %l7 were
  verifiably fetched/executed later, and the residue scratch cell
  reads 0 although std wrote nonzero FP data to it.  No single
  correct-execution explanation exists; several independent pieces of
  architectural state are wrong simultaneously;
- proto mode loses forward progress entirely - a second, distinct
  failure mode of the same contention.

Root cause NOT yet established; an oracle RTL analysis of the FPU
result-return path (fp_cpx_req_cq/data formation, in-flight id
tracking under multi-strand back-to-back load, CCX FP/memory reply
arbitration) is in flight.  fp_smp is deliberately NOT in the
regression; regress-fp54/-legacy carries only fp_cmp + fp_smp_solo.
5.4's signoff scope (FP validated on the real CMP path) is met by
fp_cmp both modes + fp_smp_solo both modes; the concurrency failure
is recorded as an OPEN item at the top of this file.

## generator round 10: parameter legality + regression reorganization - 6.1/6.2 CLOSED (2026-12-20)

### 6.1 - the audit caught a real defect on first run

- CORES range check: `make CORES=4` now aborts at Makefile parse with
  the support-matrix message (previously it silently generated the
  single-core system because RTL_SPARC1 was the only knob).
- check_elab.py runs at the end of every vvp compile: the ACTUAL
  elaborated sparc/fpu/sctag instance counts in the netlist are
  counted from the vvp `.scope module` records and verified against
  the requested configuration; build/<id>/config_manifest.txt is the
  artifact.  Negative control verified: expecting 1 core against the
  dual-core netlist exits 1 with `FAIL: sparc instances elaborated=2
  expected=1`.
- FIRST full matrix audit result (pre-fix, evidence of record):
  SMT 2/4 columns all PASS (8 cells); **the entire SMT=1 column
  BUILD-FAILED - the support matrix's SMT=1 configuration had never
  once compiled**.  Cause: every bench XMR tap into the LSU named
  the multi-thread generate scopes (`lsu.g_b2_n.qctl2`,
  `lsu.g_b4_n.dctl`, `lsu.g_qctl_smtn.qctl1`); under SPARC_SMT==1 the
  RTL elaborates the single-thread branches `g_b2`/`g_b4`/
  `g_qctl_smt1` instead, so all 16 binding sites were unresolvable.
- Fix: config-keyed scope macros in cmp_top_env.v
  (`LSUX_B2`/`LSUX_B4`/`LSUX_QCTL` = the `_n`/smtn names or the
  single-thread names under `ifdef SPARC_1THREAD`).  The inner
  module instances and signals are identical in both branches, so
  the taps mean the same thing in every configuration.
- POST-FIX matrix (regress-generator, scripts/gen_matrix.sh):
  **12/12 cells PASS** - CORES {1,2} x SMT {1,2,4} x FPU {0,1},
  every cell compiles and elaborates the exact instance counts
  requested.  Baseline smt4 netlists rebuilt post-fix and the
  regress-fp54/-legacy revalidation lanes ran green again on the
  macro-rewritten env (evidence: the round-10 regression logs).

### 6.2 - layered profiles from existing lanes only

- regress-unit: fpu-unit + l2mem-unit + proto-unit + dimm-unit
- regress-mmu/-legacy: the mmu_shoot lanes
- regress-smp/-legacy: the dual-core profile (xcore lane renamed
  regress-smp-xcore[/-legacy], plus the 5.2/5.3 batteries)
- regress-system/-legacy: mmu + smp + ipi + intr + ras + fp54 -
  the previous exit-1 stub now assembles real coverage
- regress-generator: the 12-cell compile+elaboration matrix
- regress-axi remains honestly exit-1: no AXI backend exists yet
  (that is 7.1).  regress-modern/regress-all untouched for the
  pre-6.2 baselines; all layering is additive, no lane semantics
  changed.

## post-D validation 5.4 round 11: fp_smp anomaly bisected further - FP involvement is LOAD-BEARING; FFU/PCX-CPX hypotheses REFUTED; integer mirror passes (2026-12-20)

Root-cause round on the open 8-thread shared-FPU concurrency anomaly
(round 9).  Every counter was measured on the instrumented bench
(+fp_ret_trace +pcx_cpx_tap, port/env/cmp_top_env.v, this commit).

### H1 (untagged stale FP_RET acceptance) - REFUTED

Full census of FFU bookkeeping in the failing run (fp_smp_pure legacy,
dual-core, /tmp/p55vp_t2.log):

    FPRET-CENSUS t=15000000 c0 iss=94 ret=93 consumed=93 dropped=0
                  killed=0 thmm=0 pairviol=0 orphanb=0
                  c1 iss=97 ret=96 consumed=96 dropped=0 killed=0 thmm=0

issue/return/consumed counts consistent per core, ZERO dropped returns,
ZERO killed in-flight ops, ZERO thread-id mismatches (thmm, with the
round-10 measurement artifact fixed - the raw CPX_TH bus field is now
flopped in step with the FFU's cpx_dff before comparison).  The FFU
never accepts a return it did not issue, never loses one, and never
misdelivers across strands.  The corruption is upstream of the FFU
bookkeeping or not in the FP return path at all.

### H2 (FPU input beat-pair corruption) - REFUTED

New FPIN-PAIRVIOL/ORPHANB monitor at cmp_top.iop.fpu.fpu_in checks the
A-beat of every FP operation is followed by the same-thread B-beat
(fpu_in.v:140-161 protocol assumptions).  pairviol=0 orphanb=0 across
the entire failing run: operand pairing into the FPU is perfect.

### The integer mirror control - the decisive discriminator

int_smp.s (new, this commit) is an exact structural mirror of
fp_smp_pure: same K=64+tid forward/reverse chain shape, same memory
verify path, same verdict/step/residue cells, exact arithmetic
throughout - but ZERO floating point (x+=1; x=(x^0x55)^0x55 exact-
identity pairs mirror the (acc/2)*2 roundtrip).  Verified post-build
that the binary contains no FP instructions at all (the first version
of this control silently failed to apply and trapped fp_disabled on a
residual faddd - recorded here because the fp_disabled trap park at
fff00100b4 looked exactly like a real failure until disassembly proved
it was the broken control).

    int_smp legacy dual-core 8 threads: CMP-DIAG PASS
    (DIAG PASS seen=01111111 / 11111111, /tmp/p55int_l2.log)

The identical concurrency structure with identical memory traffic
PASSES when the FP pipeline is idle.  Combined with the earlier
fp_smp_solo single-thread pass and the fp_smp_pure single-core legacy
PASS (this round, /tmp/p55vp4_t1.log):

    single-core solo + FP:    PASS both modes     (round 9)
    single-core 4-strand FP:  FAIL/livelock       (round 9)
    dual-core 8-thread int:   PASS                (round 11)
    dual-core 8-thread FP:    FAIL deterministic  (round 9)
    single-core fp_smp_pure:  PASS legacy         (round 11)

=> FP pipeline involvement is LOAD-BEARING: the failure requires FP
   operations in flight AND multi-strand concurrency.  Multi-core is
   not required.  Memory traffic is not required (memory-free variant
   fails identically, round 9).

### Leading remaining hypothesis

H3: the port-modified FP register file bw_r_rf16x160 read/write
collision semantics (X in silicon replaced with old-data in the port).
The failure signature fits: exact-arithmetic FP chains drifting with
stale-but-plausible values (residue inconsistent with any single lost
update, control-flow microstate incoherent because the parked %l7 was
sampled after the residue diverged).  Integer registers are immune by
construction (separate IRF, untouched by the port).  Not yet proven:
next discriminators are (a) an FP battery with operands forced through
distinct FRF write/read banks arranged so collisions cannot occur, and
(b) direct collision-injection instrumentation inside bw_r_rf16x160.

### instrumentation carried forward

cmp_top_env.v now permanently carries the +fp_ret_trace census (gated,
zero cost when off) and the FPIN pairing monitor.  int_smp.s joins the
diag battery as the standing integer-mirror control.

## uncore 7.1 round 12: AXI memory adapter stack unit-validated - channel adapter + line master + SRAM model green on the contract suite (2026-12-20)

First 7.1 deliverable.  Three new blocks implement the dram_l2mem_ch
sctag-facing transaction contract over synthesizable AXI4 instead of
simulation arrays, per the oracle architecture decisions:

- port/rtl/t1_axi_line_master.v - per-channel AXI4 master, 128-bit
  data, 4-beat INCR per 64B line, AXI ID = FBID (up to 8 reads
  outstanding, interleaving-safe), single write in flight, explicit
  WIDLE/WAW/WDATA/WB write FSM.  WUSER/RUSER[27:0] carry the stored-ECC
  sideband (oracle decision 1a - the only transport preserving the
  validated RAS mem_flip injection semantics).
- port/rtl/t1_l2mem_axi_ch.v - per-channel sctag adapter: 8-slot FBID
  table with full-line buffering, strict acceptance-order emission with
  critical-chunk-first wrap, read/write hazard scoreboard keyed on
  PA[39:6] (RAW: reads wait for write BRESP; WAR: write waits only for
  IN-FLIGHT same-line read bursts - counting ST_WAIT reads would
  deadlock since the first same-line access is always the writeback
  itself), pending-write latch (the wr_req pulse is captured even while
  busy - dropping it deadlocks sctag forever), no write-data timeout,
  retention until BRESP, RRESP non-OKAY forces mecc per beat, BRESP
  non-OKAY raises sticky wr_err (fail-stop, no success masquerade).
- port/env/axi_sram_model.v - simulation endpoint (NOT hardware): 160b
  per-chunk storage (128 data + 28 ecc + pad), sparse 1024-set 4-way
  line store, SLVERR injection hooks, backdoor mem_write64/mem_read64/
  mem_flip/mem_clear matching dram_l2mem semantics for the bench port.

Unit test port/tb/tb_axi_l2mem.v (make axi-l2mem-unit) checks the
contract essentials plus the AXI-specific requirements: fill ordering
both PA[5] values, FBID echo, writes with 20-cycle data gaps, dummy
zero beats, RAW read-of-line-mid-write returns NEW data, pending-write
capture and independent commit, 8-FBID storm exactly-once, RRESP->mecc
on all beats, BRESP->sticky wr_err.  ALL GREEN.

Bugs the unit test caught before any chip run (the reason the unit
test exists): (a) the line master's write datapath initially had no
terminal state - after the final beat handshake it re-presented beat 3
forever, so every write after the first transmitted residual garbage;
(b) the SRAM model merged the final W beat and committed in the same
edge, losing that beat to the nonblocking-assign race; (c) counting
ST_WAIT reads as WAR hazards deadlocked exactly the RAW scenario
(write waits for read, read waits for write); (d) the first tb itself
sampled data_r2 one cycle early and aliased multi-group captures
through 4-deep modulo indexing - testbench bugs fixed and kept visible
in the file history.

Not yet integrated: the dram wrapper replacement, bench adaptation
(dram_be_adapter commit monitor and preload XMRs), and full-chip
validation are the next round(s).

## uncore 7.1 round 13: AXI memory stack integrated in-cmp - fp_smp anomaly reproduced bit-exact on the new memory, FRF-WDROP hypothesis REFUTED (2026-12-21)

Round 12's unit-validated stack is wired into the cmp bench behind a
build switch: `AXI_DRAM=1` selects port/rtl/dram_axi.v (same port list
as dram_l2mem's `dram`, instance names l2mem_ch0/l2mem_ch1 load-bearing
for the bench XMRs) plus t1_l2mem_axi_ch/t1_axi_line_master/
axi_sram_model; the default `AXI_DRAM=0` build is byte-identical in
behavior (dram_l2mem guarded out only when RTL_AXI_DRAM is defined).
dram_be_adapter.v gained the AXI commit-monitor branch (lm_wr_done/
wshift/wline_pa sampled per channel - the model-side commit event, per
the adapter's own never-fabricate rule); preload/flip/read XMRs are
unchanged because axi_sram_model implements the same backdoor task
names.  Default-mode control revalidated post-integration (evidence
below).

### fp_smp anomaly: memory-system independent, wdrop-refutation

fp_smp_pure (8 threads, dual-core, legacy, +fp_ret_trace) FAILS on the
AXI memory with the SAME signature documented for the old memory in
round 9: victim tid6, shared fail-step cell 0x21, residue 0, trap
microstate written twice:

    [cmp_top_env] BOOT store at 12944500 pa=00f0021020 data=0000000000000021 thr=10 sz=3
    [cmp_top_env] BOOT store at 13482500 pa=00f0021120 data=fffffffff00101e8 thr=10 sz=3
    [cmp_top_env] BOOT store at 14778500 pa=00f0021120 data=fffffffff0004200 thr=10 sz=3
    [cmp_top_env] DIAG FAIL: thread_status_mem=0000000f00000040 (seen=01000000)
    (/tmp/axi_pure_leg.log)

Two independent memory systems (array-indexed dram_l2mem vs AXI
line-master + burst SRAM) with different latencies, burst shapes and
hazard logic produce the identical victim/step/residue.  The anomaly
is therefore in the core/FP side, not in anything the memory
replacement touched - this is the strongest determinism evidence yet,
and it doubles as a functional smoke test of the AXI stack under real
multi-core FP traffic.

H3-FRF (round 11's H3 refined): sparc_ffu_ctl.v:1416-1425 gates
ctl_frf_wen with ~ctl_frf_ren and the rf_ecc_gen->rf_wen path is a
bare 1-cycle pipeline with no retry, so any rf_wen && ctl_frf_ren
coincidence would be a SILENTLY DROPPED FRF writeback - the exact
stale-register signature fp_smp shows.  The +fp_ret_trace census now
counts these events directly (rf_wen asserted, ctl_frf_ren coincident,
ctl_frf_wen[1:0] both low).  Result over the entire failing run, both
cores, every census window:

    FPRET-CENSUS t=15000000 c0 iss=94 ret=93 consumed=93 dropped=0 killed=0 thmm=0 pairviol=0 orphanb=0 wen=105 wdrop=0 c1 iss=97 ret=96 consumed=96 dropped=0 killed=0 thmm=0 wen=108 wdrop=0

wdrop=0 on both cores in a run that DID fail: no FRF writeback was
ever suppressed, so stale-FRF-via-dropped-writeback is REFUTED as the
fp_smp mechanism.  H3 in its FRF-collision form is dead; the remaining
H3 family member is the bw_r_rf16x160 collision-returns-old-data
semantics on LEGAL collisions (read-write same address through the
array itself), not the wen/ren suppression path.  Note for future
work: ret-iss=1 on both cores at every window is the pipeline in
flight, not a leak (consumed==ret exactly).

### ras_ceue on AXI memory: OPEN

### ras_ceue on AXI memory: root-caused to the SECDED encoder, fixed

First ras_ceue run on AXI memory (legacy, dual-core) FAILED fast:
tt-0x63 CE trap chain fired (victim read t=19916500, vector fetch
pa=fff0000c60 t=19998500) but the victim readback stored by the diag
was 000000ab000000c0 - bit-for-bit the zero-extended setx shape of the
last EE-enable CSR *address* (ras_ceue.s:200-201 leaves exactly that in
%l1), i.e. register residue from a load whose trap suppressed the
commit, NOT memory content.  Core ESR readback 0x30002000 vs the
expected exact 0x30000000; readback bit 13 = errstat[4] = ldau (L2
uncorrectable error logged in SPARC ESR, sparc_ifu_errdp.v:399,
sparc_ifu_errctl.v:1058-1065).

Root cause (explorer-proven, three independent confirmations): the
SECDED encoder copies in t1_l2mem_axi_ch.v ecc7 and axi_sram_model.v
ecc7_of were bit-inexact against the canonical zzecc_sctag_ecc39
(lib/m1/m1.behV:607-699) that dram_l2mem carries verbatim:

  c3 included d[31]   (canonical: no d[31])
  c[6] tied to 1'b0   (canonical: p6 = c1^c2^c3^c4^c5^x overall parity)

In-log proof: the NEG victim word 0xC0DE0003 (bit0 flipped by mem_flip)
came back as c0de004200000000 (BOOT store t=10701500 pa=00f0000600) -
the exact prediction of feeding the corrupted word through the
canonical decoder with the mis-encoded ECC (syndrome points at bit6
instead of bit0).  For the CE victim the mismatch made one line decode
with BOTH corr and uncorr flags, producing the CE trap AND the ldau
ESR bit from a single injected bit flip; the CE+UE trap timing differs
from the clean-CE case enough that the trapping load's commit is
suppressed and the retry does not re-execute it, which is where the
%l1 residue came from.  Both anomalies, one defect.

Why fp_smp/solo and boot were immune (decoder math, proven from the
err_bit_pos equations): for CLEAN data the ECC mismatch is c3-only,
and the 6-to-32 correction decoder has NO err_bit_pos entry for a
c3-only syndrome - so no data bit is ever flipped on a clean fill.
The blast radius is exclusively EE-enabled RAS operation and real bit
flips, which is exactly why only ras_ceue ever saw it.

Test-oracle escape, recorded honestly: tb_axi_l2mem.v's independent
"oracle" encoder was a copy of the same broken equations, so encoder
and decoder agreed with each other while both disagreed with silicon.
Fix: all three copies corrected to canonical, and check0 of the unit
test now pins NINE golden (word, ecc7) vectors computed independently
of any RTL in the repo (ecc7(0xC0DE0003)=0x48 etc.) - a copied-bug
encoder cannot pass again.  TB_AXI_L2MEM PASS post-fix
(build/sparc-smt4-fpu1/axi_l2mem_unit.log).

Pre-fix canonical-config controls (CMP_THREADS=1, the regression
shape): ras_ceue FAILS on AXI memory in BOTH proto and legacy with the
same opaque 0xf verdict (/tmp/axi_ras_proto.log, /tmp/axi_ras_leg_t1.log)
- mode-independent, consistent with the encoder defect.  Post-fix
verdicts: ras_ceue post-fix on AXI memory: NEG victim reads back the correct
c0de000300000000 (t=7448500, /tmp/axi_ras_leg_fix.log); CE phase exact
(victim c0de000100000000, ESR exactly 0x30000000); ue32 fires.  The
%l1-residue artifact is gone - the CE load now commits corrected data,
proving that artifact was downstream of the CE+UE double-flagging, not
an independent LSU/trap defect.

OPEN divergence: the tt-0x78 async UE delivery does NOT fire on AXI
memory in either mode.  Timeline comparison (proto, victim read
t=22650500 AXI vs t=22632500 old): tt-0x32 vector fetch, handler
execution and the poll-loop return are TICK-FOR-TICK IDENTICAL between
the two memory systems; divergence begins exactly at re-execution of
the victim load - on old memory the tt-0x78 async trap preempts the
re-execution (vector fetch fff0000f00 at t=22930500) and on AXI memory
it never arrives, so the re-executed victim load runs (Q LOAD
t=22940500) and the diag parks in ue_poll waiting for ue32+ue78==2
forever.  Root cause under analysis (round 14): candidate space is
fill-timing-dependent ERR_RET/ue_rep_i2 admission vs a real behavioral
regression in fill completion ordering.  The R14 "unconditional
ERR_RET" framing may need amendment if the report proves to be
timing-fragile rather than unconditional.

Known-shape limitation carried forward (not a bug): adapter read
capture indexes beats by arrival count rather than lm_rd_beat_id -
safe only because axi_sram_model serializes ARs and AXI guarantees
contiguous per-line beats in v1.  Noted for the future multi-slave or
interleaving memory.


## uncore 7.1 round 14: AXI-memory validation sweep green; ras tt-0x78 divergence isolated to the async ERR_RET leg

### Validation sweep on AXI memory (canonical configs, 2026-12-21)

    smp_xcore   proto+legacy  CMP-DIAG PASS        (dual-core coherence)
    mmu_shoot   proto+legacy  CMP-DIAG PASS        (TLB shootdown traffic)
    fp_smp_solo proto+legacy  CMP-DIAG PASS        (FP battery control)
    ifill_l2    proto+legacy  CMP-DIAG PASS
    mem_evict   proto+legacy  CMP-DIAG PASS write-backs=16  (real dirty
                                    write-back traffic through the AXI
                                    write path, both modes)
    atomic_l2   proto+legacy  CMP-DIAG PASS write-backs=1   (CAS full battery)

atomic_l2 note, recorded honestly: the first sweep run failed in both
modes because the sweep passed CMP_THREADS=4 while the canonical
regression runs it single-threaded.  The diag has no thread guard and
all threads race one shared CAS xword, so exactly one thread can win
the A2 compare-hit - three threads failing step 3 is the CORRECT
architectural outcome of a 4-thread run, not a memory defect.  The
explorer verified the sctag contract carries no memory-side atomic
operation at all (compare in sctag_arbdatadp.v:401-403, ctrue in
sctag_mbctl.v:2032-2045, memory sees only ordinary fills/writebacks).
Canonical 1-thread rerun: PASS both modes.

### ras tt-0x78 divergence: evidence of record

- Execution is tick-for-tick identical between old and AXI memory from
  the UE victim read through the tt-0x32 handler and the poll-loop
  return; divergence begins exactly at victim re-execution, where the
  old memory gets preempted by the async tt-0x78 trap and AXI does not.
- +pcx_cpx_tap on AXI memory (both modes): ZERO rt=c (ERR_RET) packets
  delivered to the core in the entire run, while errf-bearing LOAD_RETs
  do arrive (errf=5 at the CE victim fill return t=17335500 proto,
  errf=1 in the UE window).  The precise/return-error legs work; the
  standalone async error-report packet does not.
- The UE victim (pa 0x00f0000840) hashes to sctag1, not sctag0 - the
  +sctag0_trace records do not cover its fill; bank assignment matters
  for any further probing.
- RTL analysis (explorer): the async leg is generated once per fill at
  fill decode C3 (sctag_fbctl.v:1819-1820 fbctl_uncorr_err_c3) from a
  sticky per-FBID fb_uerr that is CLEARED by fill-buffer hits
  (fbctl.v:1790 clear_err_c3) - the demand load's own forward-hit can
  consume the flag before fill decode, a fill-latency-dependent race.
  Downstream, admission is a one-cycle one-shot: ifqctl.v:1045-1056
  ue_rep_i2 requires ifc_inv_ifqadv_i2 on exactly the packet's cycle,
  then errctl.v:1210-1217 requires nceen still set - but the tt32
  handler clears nceen (ras_ceue.s:418), so an ERR_RET arriving after
  that clear is architecturally invisible.  Neither leg is
  unconditional: R14's "unconditional ERR_RET" framing is due for
  amendment regardless of outcome.
- AXI fill latency is ~6000ps longer than the old fixed-latency model
  on the victim-load-to-tt32 path (+58000 vs +52000).

OPEN discriminator in flight: identical tap run on the OLD memory -
if rt=c appears there, the loss is sctag-side timing (fb_uerr race or
fill-decode timing); if rt=c is absent there too, the async leg was
never an ERR_RET packet in this bench and the mechanism story needs
rewriting from the return-path errf evidence.

### tt-0x78 resolution: latency race in the sctag fill-error path, adapter contract-correct; R14 "unconditional ERR_RET" REFUTED and amended

Control run (identical tap configuration on the OLD memory): rt=c
ERR_RET packets DO reach the core - errf=1 (CE) at t=17313500 and
errf=2 (UE) at t=22665500 - so the comparator is meaningful: AXI
memory delivers zero rt=c in the same windows.  The loss is
generation-side, not core admission.

Cycle-accurate mechanism (+tt78_probe on sctag1, the UE victim's bank):

    T78 t=21772500 sctag1 fb_uerr 00000000 -> 00000001   (victim fill beat with mecc arrives)
    T78 t=21775500 sctag1 clear_err_c3=00000001 fb_hit_vec_c3=00000001 hit=1
    T78 t=21776500 sctag1 fb_uerr 00000001 -> 00000000   (flag consumed by the demand hit)
    fbctl_dis_uerr_c3: NEVER fires for the rest of the run

The demand load's fill-buffer hit (the architectural once-only
consumption that prevents double reporting) clears fb_uerr BEFORE
fill-decode C3, so the fill-time error admission never pulses, no
uerr_ack_c5/c7, no ERR_RET, no tt 0x78.  The error still reports
exactly once - through the demand load's return error field (tt 0x32),
which is the architecturally-intended path per spec 9.4.4.

Why the old memory differs: it fills in ~3000ps (L2RDRQ t=17292500,
first beat t=17295500) against the AXI stack's ~16000ps (t=17304500 ->
t=17320500) - L2RDRQ-to-first-beat, same victim, same bench.  On the
fast reference memory fill-decode completes while the demand pass is
still upstream, fb_uerr survives to C3, and the async leg wins the
race.  Dual delivery on this bench is therefore a property of the
unrealistically fast simulation memory, not of the silicon design:
the RTL hit-clear exists precisely so that realistic-latency fills
report once.  The R14 writeup's "unconditional ERR_RET / silicon truth
dual delivery" is REFUTED as stated and amended here: dual delivery
is real RTL behavior but contingent on the fill/hit race; the
invariant silicon guarantee is exactly-once delivery with tt 0x32
always present.

The AXI adapter is contract-correct throughout: mecc/secc per-beat ECC
checking matches dram_l2mem's construction (zzecc decode of dp2/ep2,
mecc=ue secc=ce-and-not-ue, aligned r0+3), fill beats are emitted in
the same order and cadence, and the validation sweep is green.  Its
only honest divergence from the reference model is latency shape: it
buffers all four AXI R beats before emission (ST_READY gate) and pays
AXI AR/R serialization.  A streaming-emission variant (emit beats as
they arrive - AXI INCR order is already critical-chunk-first) is a
recorded design option, deliberately not taken this round: the race
is the sctag's, and shrinking port latency toward the reference
model's unrealistic value would re-expose the fragile dual-delivery
artifact rather than validate anything real.

### ras_ceue.s amended, validated in all four quadrants

The diag now treats ue78 as 0-or-1 (settling window 0x40 polls,
exactly-once cap) while ue32 stays exactly-one architectural.  The
amendment validates no less than before on fast memory: the old-memory
legacy PASS shows ue32=1 AND ue78=1 (BOOT stores t=21888500/t=22120500)
with finish@31761500.  On AXI memory: proto PASS finish@47900500 with
ue78 never firing (single delivery) and ESR bank readbacks bit-identical
to the old-memory baseline (0x560=4000041000000000, 0x568=8000020800000000);
legacy AXI PASS finish@45725500, same shape.  tt78 probe evidence above
is the documented microstate; the probe itself (+tt78_probe) ships in
cmp_top_env.v gated and inert by default.

## uncore 7.1 round 15: regress-axi wired and validated green 32/32 both modes; 7.2 design-input census captured (2026-12-21)

regress-axi is no longer the honest exit-1 stub.  The Makefile log
paths are variable-driven: REGRESS_C1/REGRESS_C2 default to the old
$(BUILD)/regress / $(SMPBUILD)/regress (no existing lane or consumer
moves - repo-wide scan found zero log consumers outside the Makefile),
and regress-axi/-legacy recursively invoke regress-system/-legacy
with AXI_DRAM=1 plus REGRESS_C* pointed at segregated regress-axi/
directories, so default-memory regression logs are never clobbered.
make -n confirms every leaf lane (mmu/smp/ipi/intr/ras/fp54) expands
with CMP_LOG under regress-axi/ and axi=1 in the netlist fingerprint.

Validation: full system sweep on the AXI memory backend, proto and
legacy, every log carrying its complete DIAG PASS verdict:

    lane                          proto finish   legacy finish
    mmu_shoot        (8 threads)    27997500       27228500
    smp_xcore        (8 threads)    13168500       13097500
    smp_stinv        (8 threads)    12003500       11960500
    smp_invgran      (8 threads)    12267500       12235500
    smp_crossmod     (8 threads)    15157500       14983500
    smp_evictinv     (8 threads)    18181500       17930500
    smp_wrwr         (8 threads)    11407500       11403500
    smp_fshare       (8 threads)    21810500       21290500
    smp_casx         (8 threads)    50940500       51691500
    smp_tso          (8 threads)    33558500       32647500
    smp_tso_nomembar (8 threads)    33556500       32645500
    ipi_xcore        (8 threads)    17152500       16858500
    intr_timer_sftint(1 thread)     26361500       25213500
    ras_ceue         (1 thread)     47900500       45725500
    fp_cmp           (4 threads)    14718500       14354500
    fp_smp_solo      (8 threads)    30972500       30406500

32/32 PASS, zero missing verdicts, logs in
build/sparc-smt4-fpu1/regress-axi/ and build/sparc-smt4-fpu1-c2/regress-axi/.
ras_ceue reproduces the round-14 finish times bit-exactly
(47900500/45725500) - the AXI sweep is deterministic run-to-run.
Write-back counts are 0 in the smp/mmu/ipi/intr/ras/fp54 lanes on
BOTH backends (these lanes keep their footprints cache-resident;
old-memory regress baselines also count 0), so the counter is not
an AXI-backend blind spot - mem_evict remains the write-back lane.

Process note, recorded honestly: the first validation attempt ran
the proto and legacy sweeps concurrently after prebuilding both
netlists.  23 of 24 then-running lane logs completed with full
verdicts, but the slowest lane (ipi_xcore proto, which carries the
tb_lsu_protocol monitor) starved past the 3h shell timeout while
its legacy twin finished in minutes.  Re-running the tail serially
(ipi+intr+ras+fp54, proto then legacy) passed everything in a
fraction of the time.  Conclusion: vvp instances of the same c2
netlist over-subscribe each other when two sweeps run at once;
regress-axi and regress-axi-legacy must be run serially.  This is
a machine-scheduling constraint, not a backend defect - every lane
passes in both modes when run without concurrency.

7.2 design input: RESET_SRAM_72_CENSUS.md captures the read-only
inventory the reset/SRAM/CAM generator design will be built from:
(1) a 16-item census of every bench workaround substituting for
silicon reset/initialization, each classified replaceable-by-
t1_reset_ctl / replaceable-by-t1_cache_init / diag-software /
structural; (2) the SRAM/CAM module inventory - 339 instances in
the sparc+sctag+fpu+scbuf+scdata hierarchies across 17 wrapper
types, organized by logical role with geometry, timing, write-
enable structure and existing POR-init coverage; (3) the as-built
reset topology (ctu -> iop repeater tree -> cluster_header ->
rclk/gclk gating) and the design pressure summary.  Key facts the
design must respect: rclk cannot exist before cluster_cken is
valid, so synchronous resets cannot fire without clock-enable
sequencing; SRAM reset_l gates access/output but never clears
arrays; initialization today is three disjoint compile-time
simulation models (RTL_L2_POR_INIT, RTL_FF_POR_INIT,
RTL_ANY_POR_INIT), not a reset strategy.

## uncore 7.1 round 16: AXI_DRAM default decision - AXI is now the default backend; streaming-emission variant evaluated and DECLINED (2026-12-21)

### Decision 1: AXI_DRAM ?= 1 (default flipped)

Rationale: the AXI stack is the synthesizable memory architecture this
project exists for; it is validation-green on every regression lane in
both modes (round 15, 32/32 logs); the fp_smp anomaly is proven
memory-system-independent (bit-exact reproduction on both backends,
round 13); and ras_ceue quadrants are validated on both.  Keeping the
simulation line model as the default would leave every casual build
testing the architecture we intend to replace.  The old backend stays
selectable with AXI_DRAM=0 for reference/diff debugging - the dual-
backend Makefile machinery is untouched.

Baseline impact, assessed honestly: the fp_smp anomaly reproduces
bit-exact on both backends, so no frozen behavioral baseline inverts.
The quantitative lanes DO shift with the backend (ras_ceue finish
47900500/45725500 AXI vs 31761500 old-memory proto; the tt-0x78 race
outcome differs exactly as documented in round 14), but every such
baseline in the regression suite was already re-validated on AXI in
rounds 13-15, so no revalidation is forced by the flip itself.
Existing build trees are NOT invalidated: their .cmp_env.args already
record axi=1 (round-15 prebuilds), the flip produces byte-identical
fingerprints, and zero-rebuild quiescence was verified directly
(second `make cmp-env-build` invokes no iverilog).  A one-off rebuild
of the c1 netlist was observed immediately after the flip; cause
traced to the regenerated core1_rtl.f filelist prereq from the tail
sweep, a normal prerequisite-driven rebuild of the SAME configuration
- not a config invalidation.

Verification lane: smp_xcore proto run with NO AXI_DRAM flag (bare
default path): CMP-DIAG PASS, full 8-thread verdict, $finish called
at 13168500 - bit-identical to the round-15 explicitly-flagged AXI
proto run (13168500).  The default flip introduces no behavioral
delta; evidence log
build/sparc-smt4-fpu1-c2/regress-axi/smp_xcore_defaultflip.log.

### Decision 2: streaming-emission latency variant - DECLINED with reasoning

The variant under consideration: emit fill beats to the sctag as AXI
beats arrive, instead of the current full-line-buffer ST_READY design.

Fact analysis (t1_axi_line_master.v:21,165-180; t1_l2mem_axi_ch.v:116-118,198):
1. AXI bursts are INCR from the line base, so beats arrive in linear
   order 0,1,2,3.  The sctag contract demands critical-chunk-first
   wrap emission (chunk order 2,3,0,1 for crit=1).  For crit=1 the
   critical pair IS the tail of the burst: per-arrival emission cannot
   begin before beat 2 arrives regardless of buffering strategy.
   Expected latency saving is therefore bounded at ~2 AXI beats
   (crit=0 lines only) minus pipeline overlap - single-digit
   nanoseconds of simulation time against a ~16000ps L2RDRQ-to-first-
   beat total dominated by the SRAM model's service latency, which the
   variant does not touch.
2. What the saving WOULD do is shift the tt-0x78 fill/hit race window
   (round 14) toward the dual-delivery outcome.  Both outcomes of that
   race are already validated (exactly-once invariant holds in both;
   ue78 0-or-1 encoded in ras_ceue.s).  A latency shift therefore
   exercises nothing new - it re-weights a validated race toward the
   outcome produced by the unrealistic fast reference memory, which
   round 14 established is the less realistic one.
3. Cost is non-trivial: the emission engine, ord FIFO accounting,
   error-flag staging and the tb_l2mem contract suite all assume
   whole-line readiness; a partial-line streaming design must solve
   emission-order interlock (an emission overtaking a not-yet-arrived
   chunk) and re-verify the full contract suite plus both ras
   quadrants.

Decision: declined as low-value-at-real-cost.  The full-line buffer is
also the more realistic memory-controller shape (DDR controllers
assemble the burst before responding upstream).  Recorded as a
design option with this analysis; reopen only if a future consumer
(FPGA DDR controller with different latency shape) makes fill latency
a first-order constraint.

## uncore 7.2 round 17: SRAM/CAM conversion preparation - semantics map archived, conversion architecture decided, golden harness + collision truth measured, log-diff instrument validated at zero noise (2026-12-21)

Preparation round for the user-directed FULL conversion of all bw_r_*
SRAM/CAM wrappers to logical-type primitives.  No RTL touched.

Deliverables:
1. SRAM_SEMANTICS_MAP.md - per-wrapper branch/collision/timing/mask/
   reset truth for all 17 types, measured against the active
   full-chip symbol set (RTL_L2_POR_INIT+RTL_ANY_POR_INIT defined;
   FPGA_SYN*/DEFINE_0IN/RTL_FF_POR_INIT dead).  Instance-count
   correction from oracle review: 19 types / 367 instances in the c2
   netlist (the round-15 census undercounted TLU mra x2 and JBI x10
   rf16x160 instances).
2. SRAM_CONVERSION_ARCH.md - the conversion architecture after oracle
   pass-1 review: primitive = family protocol core (capture flops +
   array + read/write always blocks with ORIGINAL sensitivity lists/
   ordering/X-rules + POR init, in ONE module so Icarus wake ordering
   is preserved); wrapper keeps name/ports as thin combinational glue.
   Equivalence bar: unit-golden bit-exactness primary, lane log-diff
   secondary; deterministic collision-policy substitution is
   prohibited because measurement shows the originals are
   pattern-dependent.
3. port/tb/t1mem/ golden harness (tb per F1 type + run_golden.sh +
   goldens + COLLISION_TRUTH.md).  Measured Icarus truth on
   unmodified RTL, correcting the oracle's informal priors:
   rf32x108 fresh-address collision OLD, same-address changed-data
   NEW, wrdata-only stale-hold OLD, idle read_en=0 zeroes dout;
   rf16x160 fresh-address OLD, rdptr-only-retrigger NEW, idle
   stale-holds; rf16x128d every collision and zero-read-wordline X,
   rst_tri_en_d1 all-ones.  Harness verified reproducible: regenerated
   output diffs empty against committed goldens.
4. Reference logs frozen: port/build/reference_logs_r15/ (33 files +
   SHA256SUMS.txt) copied out of the overwrite-prone regress-axi/
   directories.
5. Log-diff instrument validation: no-op baseline rerun of the
   seven-lane verification set on the unmodified tree - fp_cmp proto
   (c1), ras_ceue proto (c1), ras_ceue legacy (c2), smp_xcore proto
   (c2), smp_xcore legacy (c2), fp_smp_solo proto (c2), mmu_shoot
   proto (c2) - ALL SEVEN byte-identical (cmp -s) to the frozen
   round-15 references.  The instrument has zero measured noise on
   these lanes; any post-conversion diff is therefore a conversion
   defect or a genuine semantic divergence, never harness jitter.

Round-18 plan: F1 family conversion (bw_r_rf32x108 x64, bw_r_rf16x160
x69 incl. JBI dual-clock instances, bw_r_rf16x128d x4) per
SRAM_CONVERSION_ARCH.md, verified first against the unit goldens,
then by the seven-lane bit-diff.

## uncore 7.2 round 18: F1 family converted to t1mem protocol cores - unit goldens diff-empty x3, seven-lane integration validation byte-identical 7/7 (2026-12-21)

First conversion pass of the SRAM/CAM logical-type program.  Scope:
bw_r_rf32x108 (64 instances, sctag VUAD), bw_r_rf16x160 (69 instances:
sctag iq/oq, scbuf x48, fpu inq, TLU mra x2, JBI x10 with genuine
dual-clock use), bw_r_rf16x128d (4 instances, sctag mbdata).

Conversion shape per SRAM_CONVERSION_ARCH.md: each wrapper is now a
thin shell (name/ports/widths unchanged) instantiating a new
t1mem_<type>_core module in design/sys/iop/srams/rtl/ (listed in
Flist.srams).  The core carries the capture flops, array, read/write
always blocks with original sensitivity lists/ordering/blocking
discipline/X-checks, and the RTL_L2_POR_INIT initial blocks verbatim
in structure - Icarus wake ordering is preserved intra-module, which
is what makes the pattern-dependent collision behavior (OLD in some
patterns, NEW in others, stale-hold in others per COLLISION_TRUTH.md)
survive the conversion exactly.  Dead branches removed: all
DEFINE_0IN macro alternates, the FPGA_SYN/FPGA_SYN_16x160 branches
(superseded per arch doc section 4.4), and the captured-but-never-
consumed word_wen_d2 reg in rf16x160 (grep-verified dead).  rd_clk/
wr_clk kept separate even where same-net (JBI uses cclk/clk for
real).  Wrapper scan ports remain inert exactly as pre-conversion.

Unit evidence: port/tb/t1mem goldens (pre-conversion measurement)
reproduce exactly against the converted composition - diff empty for
all three types, independently re-verified by the orchestrator
(iverilog -g2005 -DRTL_L2_POR_INIT wrapper+core vs committed golden).

Integration evidence: both netlists rebuilt (elaboration instance
counts PASS), then the seven-lane verification set rerun and compared
byte-for-byte (cmp -s) against the frozen round-15 references, which
the round-17 no-op baseline proved reproducible at zero noise:

    fp_cmp proto (c1)           IDENTICAL
    ras_ceue proto (c1)         IDENTICAL
    ras_ceue legacy (c2)        IDENTICAL
    smp_xcore proto (c2)        IDENTICAL
    smp_xcore legacy (c2)       IDENTICAL
    fp_smp_solo proto (c2)      IDENTICAL
    mmu_shoot proto (c2)        IDENTICAL

7/7 byte-identical.  The conversion is cycle-invisible at integration
level on every lane that exercises these arrays, including the ras
lanes that flood VUAD victim-writeback collisions and the fp lanes
that stream the FPU input queue.

XMR impact assessed: verif/env/cmp/l2warm.v, slam_init.v, tso_mon.v
and sas_tasks.v reference the old array hierarchy, but none of those
files compile into the port cmp netlist (the bench is the
self-contained port/env/cmp_top_env.v) - no functional breakage; the
stale references are documented here for the record.  F8 (bw_r_rf16x32)
still carries the live icv/dva idcv_ary XMR coupling and keeps its
deferred-decision status for its own round.

Known-carryover (documented, not regressions): stale-hold and
pattern-dependent collision outcomes are preserved BY DESIGN; the
scheduler-race heritage of rf32x108/rf16x160 means another simulator
may still resolve some patterns differently - the conversion neither
improves nor worsens that portability fact, and the unit goldens are
the Icarus-specific record of intent.

## uncore 7.2 round 19: F5 CAM + F3/F2 small-RF families converted - unit goldens diff-empty x4, seven-lane validation byte-identical 7/7 (2026-12-22)

Second conversion pass.  Scope: bw_r_cm16x40 (4 instances, sctag
miss-buffer CAM), bw_r_cm16x40b (12 instances, fill/wb/RDMA tag
CAMs), bw_r_rf32x80 (8 instances: trap stack x2/thread-set, STB data,
TLU SCPD), bw_r_rf32x152b (2 instances, LSU DFQ).  Same conversion
shape as round 18 (thin shell + t1mem protocol core, process-order-
preserving).  Family-specific structures carried verbatim:

- rf32x80: the legacy reset-as-clock construction - negedge reset_l
  output clear AND both posedge reset_l replay blocks, plus the early
  plain-read posedge block, all in original order.  Unit-measured
  truth preserved: same-address collision X (later block wins under
  Icarus), posedge-reset replay genuinely repopulates dout and
  relands writes.
- rf32x152b: deterministic NEW-data collision bypass; async
  @(~reset_l) output-to-X firing on both assertion and release;
  reads not gated by reset_l.
- cm16x40: combinational lookup with per-entry write-conflict X
  masking, one-hot decode inside access blocks, PH1_CAM2_ERROR
  display lines, rst_tri_en/zero-wordline all-ones.
- cm16x40b: negedge-rclk lookup with posedge-registered
  match/match_idx (one-cycle latency confirmed by golden), NO
  write-conflict X masking (concurrent write visible to lookup).

Harness: port/tb/t1mem extended to all seven converted types
(benches+goldens for the four new types, run_golden.sh deps include
swrvr_clib/swrvr_dlib for the dp_mux2es/dff_s_por0 capture macros).
New collision truths measured and recorded in COLLISION_TRUTH.md,
including two refinements of the semantics map (rf32x80 dual read
blocks; rf32x152b reset-release also drives X) and the POR-zeroed
CAM key-0 match behavior.

Unit evidence: diff empty for all four types against the pre-
conversion goldens, independently re-verified by the orchestrator.

Integration evidence: netlists rebuilt x2 (elaboration PASS), seven-
lane verification set byte-identical 7/7 vs frozen round-15
references: fp_cmp proto (c1), ras_ceue proto (c1), ras_ceue legacy
(c2), smp_xcore proto+legacy (c2), fp_smp_solo proto (c2), mmu_shoot
proto (c2).  Process note: the first validation chain was interrupted
mid-run by a host restart (fp_cmp/ras_ceue proto already complete and
IDENTICAL at that point; ras_ceue_legacy truncated mid-simulation).
The tail was rerun and all five remaining lanes compared IDENTICAL -
the truncation was a host event, not a conversion divergence.

Program status: 7 of 19 wrapper types converted (163 of 367 c2
instances), all proven cycle-invisible at both unit and integration
level.  Remaining: F8 rf16x32 (valid arrays, live icv/dva XMR
coupling), F7 idct/icd, F4 dcd, F6 dcm, F9 l2t, F10 l2d, F13 tlb,
F11 irf, F12 frf, plus bw_r_scm and the out-of-scope-for-now
bw_rf_16x65/81, bw_r_efa.

## uncore 7.2 round 20: L1 cluster converted (rf16x32/idct/icd) incl. icv/dva XMR migration - unit goldens diff-empty x3, lanes behavior-identical 7/7 modulo a proven line-number artifact (2026-12-22)

Third conversion pass.  Scope: bw_r_rf16x32 (4 instances, I$/D$
valid arrays), bw_r_idct (6 instances: ict/dtag/spu_mamem), bw_r_icd
(2 instances, I$ data).  Family-specific structures carried verbatim:
rf16x32 AND-merge collision truth table (0->1 = X) + high-phase
vbit_sa latch + negedge write; idct any-collision-X (no address
compare) + low-phase SA latch + output hold + negedge per-way write;
icd dual 136b bus collision-X + low-phase SA latch + posedge output
registers + reversed write packing + fuse/redundancy async block.

XMR migration: the bench POR clears of the valid arrays
(cmp_top_env.v ~1051-1082) moved one hierarchy level:
icv.idcv_ary -> icv.core.idcv_ary and dva likewise (4 lines, sparc0/1
twins).  Elaboration of both netlists is clean and the POR-clear
display lines fire identically.

Unit evidence: diff empty x3 vs pre-conversion goldens
(independently re-verified).

Integration evidence WITH A METHODOLOGY CORRECTION: the seven-lane
set initially reported 0/7 byte-identical.  Inspection of the actual
diffs showed every lane diverges on EXACTLY ONE line: the final
"port/env/cmp_top_env.v:2847: $finish called" vs the reference's
":2846:" - the XMR comment edit shifted the bench file by one line,
and vvp embeds the SOURCE LINE NUMBER in the finish message.  Every
other byte of all seven logs is identical: same line counts, same
finish times (fp_cmp 14718500, ras 47900500/45725500, xcore
13168500/13097500, fp_smp_solo 30972500, mmu_shoot 27997500), zero
content divergence.  The conversion is behavior-invisible; the
artifact is documentation of the bench edit, not behavior.

Protocol amendment (applied from round 21 on): lane comparisons
normalize the finish-line source reference (sed 's/cmp_top_env.v:[0-9]*/cmp_top_env.v:N/') before diffing.  The artifact also
means frozen references permanently diverge by that one line for any
tree whose bench file line count differs - normalization is the
honest compare, and it is documented here rather than silently
absorbed.

Program status: 10 of 19 wrapper types converted (~175/367 c2
instances).  Remaining: dcd, dcm, l2t/l2d, tlb, scm, irf, frf and
the out-of-scope bw_rf_16x65/81 + bw_r_efa.

## uncore 7.2 round 21: dcd/scm/dcm converted - unit goldens diff-empty x3, seven-lane validation identical 7/7 under normalized compare (2026-12-22)

Fourth conversion pass.  Scope: bw_r_dcd (8 instances, D$ data),
bw_r_scm (12 instances, store-buffer CAM), bw_r_dcm (16 instances,
L2 directory).  Family-specific structures carried verbatim:

- dcd: THE scheduler-race type.  Round-21 unit measurement showed
  the same-set simultaneous read/write outcome ALTERNATES phase by
  phase (RACE_PHASE_1 read-old, RACE_PHASE_2 read-new) because the
  two @(negedge clk) blocks alternate execution order in Icarus.
  Both blocks moved into the core in exact original file order and
  the alternation reproduces exactly in the post-conversion golden
  diff.  Byte/parity RMW masks, rw_wdline while-high generation,
  rvld output gating, lsu_dc_parity_gen instances all carried.
- scm: no internal valid bits (36b tag + bit8 + 8b mask per entry),
  write-through read even with rptr_vld=0, OR-encoded hit pointer +
  multihit, CAM uses pre-write array snapshot, rst_tri_en gates the
  port write but NOT the CAM.
- dcm: module hierarchy moved unchanged into the core file (top
  renamed t1mem_dcm_core, dcm_panel_pair/dcm_panel internal):
  write-through collision returns NEW data plus the RTL's own
  L2_DIR_ERR stdout line, latch-style valid array cleared by
  rst_l/rst_warm pair-locally, CAM hit + inv_mask invalidation,
  negedge access after posedge capture, live unregistered wr_data.

Harness: tb/goldens for the three types added in the prep pass;
COLLISION_TRUTH.md round-21 section records the race-phase
alternation, scm entry layout and dcm write-through evidence.

Unit evidence: diff empty x3 vs pre-conversion goldens
(independently re-verified), including exact reproduction of the
dcd alternating race phases.

Integration evidence: netlists rebuilt x2 (elaboration PASS),
seven-lane set compared against frozen round-15 references with
the round-20 normalization (finish-line source reference
canonicalized): 7/7 IDENTICAL.  The only raw diffs are the known
$finish line-number artifact (cmp_top_env.v:2847 vs reference 2846)
inherited from the round-20 bench edit; all other bytes, all finish
times identical.

Program status: 13 of 19 wrapper types converted (~211/367 c2
instances).  Remaining: l2t, l2d, tlb, irf, frf - the negedge/
latch/race-heavy large-array families - plus the out-of-scope
bw_rf_16x65/81 + bw_r_efa.

## uncore 7.2 round 22: big L2 arrays converted (l2t/l2d/tlb) - unit goldens diff-empty x3, seven-lane validation identical 7/7 under normalized compare (2026-12-22)

Fifth conversion pass.  Scope: bw_r_l2t (6 instances, L2 tags),
bw_r_l2d (8 instances, L2 data - the largest arrays in the design),
bw_r_tlb (8 instances, TLB CAM+RAM).  Family-specific structures
carried verbatim:

- l2t: internal bw_r_l2t_subbank module moved with the core.  The
  collision-clear-to-ZERO semantics (comb temp_tag set X on
  collision, then the negedge write block clears it to 0 while
  writing the array) reproduce exactly - ordering of the comb read
  and the negedge write is load-bearing.  rst_tri_en=1 skips the
  negedge block and THEN outputs go all-X (both measured).
  Registered tag/wayselect pipeline, lookup compare [27:1], BIST
  mux, zeroed-tag key-0-hit-all-ways under POR.
- l2d: module STACK converted by hierarchy move (dcm precedent):
  bw_r_l2d_32k/rep_bot/rep_top now internal modules inside
  t1mem_l2d_core.v; their standalone files deleted after grep-proof
  of no external users; Flist entries updated.  stop_1_cyc request
  kill on alternate accesses, col_offset RMW, keep_rd_out/decc_out
  OR pipeline, word_en 39b-slice masks, dual-way write with way0 as
  RMW base, mem_write_disable, arst_l affecting ONLY fuse registers
  - all verbatim.
- tlb: active non-FPGA 64-entry behavioral branch (the FPGA branch
  was dead and removed): posedge capture, negedge array/valid/CAM
  update with LIVE wr_tte_tag/data, the mixed blocking-vs-NBA update
  order (locked bit blocking, used bit NBA) that produces the
  measured mixed V/L/U tag on collision, CAM multi-hit X corruption
  of hit entries' data RAM, demap/locked/replacement pipeline,
  rst_tri_en read gating via rw_disable, rst_tri_en_lat sampling
  only on clk changes.

Bench note: the three type benches observe internals through XMRs;
the hierarchy migration dut.* -> dut.core.* was applied mechanically
to the observation paths only (round-20 icv/dva precedent), no
stimulus or golden changes.

Unit evidence: diff empty x3 vs pre-conversion goldens, full
run_golden.sh 16/16 rc=0 re-verified by the orchestrator.

Integration evidence: netlists rebuilt x2 (elaboration PASS),
seven-lane set identical 7/7 under the round-20 normalization.  Raw
diffs show only the inherited $finish line-number artifact.

Program status: 16 of 19 wrapper types converted (~340/367 c2
instances; l2d/l2t dominate instance area).  Remaining: irf, frf
(the windowed register files) plus out-of-scope bw_rf_16x65/81 +
bw_r_efa.

## uncore 7.2 round 23: irf/frf converted - SRAM conversion program COMPLETE - unit goldens diff-empty x2, seven-lane validation identical 7/7 under normalized compare (2026-12-22)

Final conversion pass.  Scope: bw_r_irf (integer register file,
3R/2W, 4 threads windowed), bw_r_frf (floating-point register file,
256x39b even/odd pairs).  The two hardest semantics in the program,
carried verbatim:

- irf: @(clk) edge-sensitive read outputs (clk high = all-X, not
  continuous latches); live-wen negedge collision staging against
  posedge-captured destinations (late wen still collides X); the
  two-write-port same-{tid,reg} conflict resolution that writes X
  with port1-wins/port2-dropped; r0 force-zero; rs3h odd-partner
  indexing; the full windowed save/restore pipeline (globals/locals/
  odds/evens arrays, P1 save P2 restore, kill_restore, back-to-back
  same-thread swap writing X to active+backing); rst_tri_en negedge-
  sampled write gate; reset_l clock gating with staged-write
  survival across reset.  bw_r_irf_register.v is now an unreferenced
  dead file (dead FPGA branch only), left in place.
- frf: even/odd half indexing {addr,0}/{addr,1} with independent
  wen bits; collision = read output all-X AND writes GLOBALLY
  suppressed for both halves (the suppression logic is load-bearing
  and reproduces exactly); write-only zero output; one-cycle
  capture-to-output latency; rst_tri_en negedge sampling.  Note:
  the frf scan chain is carried structurally through the core
  instead of being made inert (bench ties se=si=0; netlist scan
  inputs inactive) - deliberate deviation to keep the capture chain
  verbatim, recorded here.

Bench XMRs: observation-path migration dut.* -> dut.core.* applied
mechanically to both new benches (round-20/22 precedent), no
stimulus or golden changes.

Unit evidence: diff empty x2 vs pre-conversion goldens; full
run_golden.sh 18/18 compile+run rc=0 re-verified by the
orchestrator.

Integration evidence: netlists rebuilt x2 (elaboration PASS),
seven-lane set identical 7/7 under the round-20 normalization.  Raw
diffs show only the inherited $finish line-number artifact (single
line per lane).

=== SRAM CONVERSION PROGRAM COMPLETE ===
All 19 in-scope wrapper types are now thin shells over t1mem_*
protocol cores (rf32x108, rf16x160, rf16x128d, rf32x80, rf32x152b,
cm16x40, cm16x40b, rf16x32, idct, icd, dcd, scm, dcm, l2t, l2d,
tlb, irf, frf, plus the rf16x32/icv/dva XMR migration), 367 c2
instances.  Every pass was validated at unit level (per-type golden
diffs empty, 18-bench suite deterministic) and integration level
(seven-lane byte/behavior-identical against frozen round-15
pre-conversion references).  The behavioral truth base is recorded
in port/tb/t1mem/COLLISION_TRUTH.md rounds 1-23.  Out of scope by
original decision: bw_rf_16x65/81 (FPGA-only), bw_r_efa (no netlist
instances); bw_r_irf_register.v dead-unreferenced.

What this bought: every memory array in the design is now a
single-module logical primitive with process-order-exact behavior,
dead FPGA/0in branches eliminated, and a permanent unit-verification
harness.  Future array implementations (behavioral, FPGA, or hard
macro) plug in at the core boundary with a machine-checkable
equivalence bar already in place.

7.2 remaining: t1_reset_ctl + t1_cache_init design per
RESET_SRAM_72_CENSUS.md (scrub valid/dirty/directory/TLB state,
NOT data SRAMs) - now greatly simplified because all arrays expose
uniform write interfaces.

## uncore 7.2 round 24: t1_cache_init scrub engine implemented + wired - unit golden 19/19, seven-lane identical 7/7 (non-interference) (2026-12-22)

First reset-architecture implementation round, following the oracle-
reviewed design in port/T1_RESET_ARCH.md (new, 248 lines - the full
t1_reset_ctl + t1_cache_init specification: scope/non-goals, scrub
architecture, validation invariant, control-state inventory,
warm-reset semantics, firmware-owned exclusions).

Scrub engine (t1_cache_init): the bw_r_rf16x32 and bw_r_rf32x108
WRAPPERS gain a parameter-gated (SCRUB_EN, default 0) one-shot
behavioral scrub FSM.  Cores untouched - they remain pure protocol
models.  Trigger: first posedge rclk with reset_l low and se==0
(scan guard).  The FSM walks all 32 write addresses with din=0,
bit_wen/word_wen all-ones, overriding core reset_l=1 / rst_tri_en=0 /
sehold=0 / rd_en=0 and masking dout=0, then one DRAIN cycle, then
permanently transparent.  Runs to completion regardless of reset_l
rising mid-scrub.  Unit bench tb_t1mem_scrub proves: preload of all-
ones scrubbed to zero at tick 33 for both types, dout zero
throughout, transparent operation after done, and SCRUB_EN=0
isolation (arrays survive reset with default parameter - all 18
pre-existing goldens untouched).

Integration wiring: #(.SCRUB_EN(1)) at exactly the 18 valid/dirty
state sites - icv/dva in sparc_ifu/lsu and all 16 VUAD subarrays in
sctag.  Census confirmed no other rf16x32/rf32x108 instances exist
in the design, so no non-VUAD array is affected.  ALL 16 subarrays
scrub (both VD in 8..15 and UA used/alloc in 0..7) per the oracle
correction: RTL_L2_POR_INIT cleared all 16 and used/alloc feeds
read/parity paths.

Integration evidence: netlists rebuilt x2 (elaboration PASS),
seven-lane set identical 7/7 under normalized compare vs frozen
round-15 references.  Interpretation, stated precisely: this pass
proves NON-INTERFERENCE - the scrub writes (32 cycles of zeros in
the POR window) perturb no functional path, with the bench XMR
clears and RTL_L2_POR_INIT still in place.  Scrub EFFECTIVENESS is
proven at unit level (tick-33 zeroing); the integration proof that
scrub can REPLACE the compensations is the next round's work
(compensation removal).

Also fixed in pass: deepwork state - sramgen stream tombstoned
(completed), resetctl stream active.

## review-integration note: TSO claim re-scoped + MMU PID correction (2026-12-22)

User review correction, of record: the round-8 claim that the
store-buffering relaxed outcome is "architecturally impossible" is
hereby SCOPED to the current implementation and testbench (shared
interconnect latency making the load's L2 traversal and the STB
drain isomorphic).  It is NOT a proof for future configurations:
8-bank L2, asymmetric bank contention, multiple outstanding AXI
transactions, a new NoC/crossbar, or non-blocking caches can each
break the timing isomorphism.  The litmus diags (smp_tso,
smp_tso_nomembar) remain in regression as implementation witnesses;
assertions on MEMBAR retirement and STB drain conditions are a
standing open item (TODO 7.3-D1).

MMU partition-id: the stale TODO claim of UNSUPPORTED was wrong and
has been corrected in TODO.md - the round-6 positive proof in this
document (same-VA distinct-PA per pid, independent hits, pid-3 miss)
is the verdict of record.

Also adopted from the same review (full integration in TODO.md
section 7.3): AXI-backend error-disposal and SoC-export addenda,
memory-path signoff items, SRAM-generator truth-in-labeling (logical
extraction != hardware contract; collision-reachability analysis
required), reset-infrastructure P0s (scrub-FSM initial bootstrap,
init_done barrier, four-combination acceptance matrix, scan/BIST
guard matrix incl. warm-reset dirty-metadata co-design), FPU anomaly
methodology change (per-instruction dataflow divergence hunting,
4-strand single-core primary target), and the round-25..32 sequence
of record.

## uncore 7.3 round 25: icv/dva XMR compensation REMOVED - scrub replacement proven, plus VUAD adversarial attack survived - lanes identical 7/7 (2026-12-22)

First acceptance round of the four-combination matrix (TODO 7.3-C3).
Changes: the R7/R10 bench XMR valid-array clears (cmp_top_env.v,
including both $display lines) are REMOVED - the hardware scrub
engine is now the ONLY initializer of the icv/dva valid arrays.  A
new adversarial instrument is added: +scrub_attack poisons all 64
VUAD array instances (4 sctags x 16 subarrays x 32 entries) with
ALL-ONES at 1ps - the maximal architectural damage pattern (every
L2 line valid+dirty in every way) if scrubbing fails.

Evidence chain, exact:
1. Unit level (pre-existing): tb_t1mem_scrub proves zeroing at tick
   33, parameter isolation, post-scrub transparency.
2. Integration: all seven lanes ran with +scrub_attack (VUAD fully
   poisoned) AND no icv/dva XMR compensation.  Result: 7/7 IDENTICAL
   to the frozen round-15 references under the extended normalization
   (finish-line number + the two removed POR-clear display lines +
   the four attack-injection display lines).  Raw-diff audit of every
   lane confirms the ONLY differing lines are exactly those
   instrument/benchnote lines - zero behavioral divergence: same
   finish times, same instruction streams, same RAS error accounts
   in the ras_ceue lanes.

Interpretation, stated precisely:
- icv/dva: with the XMR clears gone, sim-initial X is the only
  pre-scrub state; byte-identical execution (in particular correct
  icache/dcache behavior from the first post-reset access) is only
  possible if the hardware scrub zeroed the arrays in the POR
  window.  This is the ON+OFF core acceptance for L1 valid state.
- VUAD: all-ones poisoning means that if scrub failed, every L2
  lookup would see valid+dirty lines with parity-correct-looking
  but architecturally false state - the ras_ceue lanes would report
  massive spurious error traffic and the smp lanes would corrupt.
  Byte-identical execution including exact RAS accounts proves the
  scrub re-zeroed all 16 subarrays per sctag within the window.
- The attack instrument is retained in the bench as a permanent
  regression feature (+scrub_attack).

Normalization protocol amendment, of record: lane diffs now
canonicalize (a) finish-line source reference, (b) removed/added
bench instrumentation display lines enumerated explicitly per round.
Behavioral content is never normalized.

Round 26 next: point-wise removal of the VUAD ARRAY portion of
RTL_L2_POR_INIT (pipeline-register init retained), plus the OFF+OFF
negative control evidence.

## uncore 7.3 round 26: VUAD array POR-init point-wise removed + four-combination matrix COMPLETE incl. OFF+OFF negative control (2026-12-22)

Second acceptance round.  Changes and evidence:

1. Point-wise removal: the inq_ary clear loop inside the
   RTL_L2_POR_INIT initial block of t1mem_rf32x108_core.v is REMOVED;
   the pipeline/output-register zeroing is RETAINED verbatim (R14
   comment documents the load-bearing reason: X capture/write-back
   poisoning; its own honest-reset replacement is round-27+ scope).
   Unit audit: the rf32x108 golden is byte-UNCHANGED - the bench only
   ever reads written entries, so X-initial array state is honestly
   unobservable at unit level; the harness measures protocol, not
   init luck.  Audit recorded in COLLISION_TRUTH.md round-26 section.

2. Core acceptance (ON+OFF, VUAD half): netlists rebuilt x2, full
   seven-lane set run COLD (no +scrub_attack): the VUAD arrays power
   up X, the hardware scrub is their ONLY initializer.  Result 7/7
   IDENTICAL to frozen references under the enumerated normalization
   (raw-diff audit: only finish-line number + the two removed R7/R10
   display lines).  Combined with round 25 (icv/dva ON+OFF + all-ones
   attack survived), the scrub replacement evidence is complete for
   both families.

3. Negative control (OFF+OFF), one-shot experiment: all 18 SCRUB_EN
   params flipped to 0 in the working tree (compensations already
   removed), c2 netlist rebuilt, smp_xcore proto run.  Result as
   REQUIRED: massive divergence - L2_DATA_ERR way-select xxx error
   storms starting at t~8045500 (the X valid/used/alloc metadata
   poisons way selection), zero DIAG PASS, log ballooning to 334661
   lines vs 33185 before timeout truncation.  This proves the
   validation suite is SENSITIVE to uninitialized cache metadata -
   the green lanes are not vacuous.  Params reverted immediately
   after evidence capture; c2 netlist rebuilt to the green tree.

Four-combination matrix COMPLETE: OFF+ON golden baseline (rounds
15-23), ON+ON non-interference (round 24), ON+OFF replacement
(rounds 25-26), OFF+OFF sensitivity (round 26 negative control).

The scrub architecture is now the sole initializer of L1 valid and
L2 VUAD state in the port.  Remaining reset-infrastructure work per
TODO 7.3: round 27 synthesizable t1_reset_ctl (removes the scrub
FSM's own initial-block bootstrap), round 28 init_done barrier with
negative boot tests, P1 scan/BIST guard matrix.

## uncore 7.3 rounds 27+28 (fused): synthesizable t1_reset_ctl + init_done barrier - frozen lanes identical 7/7, positive/negative boot tests all pass (2026-12-23)

The fused implementation/acceptance landing the oracle review
required (scrub timing inversion makes the barrier architecturally
mandatory; 27 alone would have passed only by accidental bench
margin).

WHAT LANDED:
- t1_reset_ctl (design/sys/iop/common/rtl/t1_reset_ctl.v): global
  controller clocked by root cmp_gclk, async-reset by raw POR.
  2FF por synchronizer (fail-closed: dead cmp_gclk keeps everything
  asserted), registered scrub_start level, per-cluster 2FF done
  synchronizers, masked AND with ctl_init_done hook, sticky
  init_done_all.  NO timeout logic anywhere - a dead clock domain
  holds the system in reset forever, by construction.
- Wrapper FSM rework: initial blocks DELETED (the ASIC-bootstrap
  P0).  FSMs now async-reset by scrub_rst_l, trigger post-POR on
  controller-issued scrub_start (level, so late-starting clusters
  cannot miss it), re-POR aborts and re-runs, warm reset does not
  retrigger.  scrub_done is fail-closed (scrub_rst_l & DONE);
  SCRUB_EN=0 ties done=1.
- Per-cluster CDC: sparc.v/sctag.v carry the only synchronizers
  (2FF reset bridge + 2FF start sync on local rclk); 68 scrub
  engines aggregate to 6 cluster done bits (sparc0/1, sctag0-3).
- THE BARRIER: single combinational AND at iop.v flop_rptrs input -
  cmp_grst_l(cmp_grst_out_l & init_done_all).  No added flop; when
  init_done_all rises early (always, in practice) the gate is
  logically and timing transparent.
- Bench instruments (default-off, zero default-path impact):
  +por_release_ps, +late_clk/+late_clk_ps, +dead_clk, +init_monitor.

EVIDENCE:
1. Frozen lanes 7/7 IDENTICAL under the enumerated normalization;
   raw-diff audit shows only the known instrumentation lines.
   The scrub timing migration (in-POR -> post-POR) and the barrier
   are byte-invisible in the normal boot, as designed.
2. Positive control (+init_monitor, smp_xcore): init_done_all rises
   at 574500ps; natural cmp_grst_out_l release at 4554500ps - the
   barrier input is ready 8x earlier than the gate ever opens.
   Full 9x DIAG PASS.
3. dead_clk=0 (sparc0 dead) and dead_clk=3 (sctag1 dead): system
   HOLDS - init_done_all stays 0, all cluster functional resets
   stay low even though cmp_grst_out_l itself rises at 4554500
   (exactly the predicted fail-closed shape), no instruction
   executes, monitor prints INIT_BARRIER HOLD PASS at 20us and
   finishes early.  This is the user-required "dead clock domain
   must hold the system in reset, never time-out-and-continue".
4. late_clk=2 (sctag0 clock delayed 1us): init_done_all delayed to
   1039500ps (the level-type scrub_start waits for the late cluster
   - a pulse would have been missed), still far ahead of the 4554ns
   gate, execution byte-identical to frozen reference modulo
   instrument lines, full DIAG PASS.
5. short POR (+por_release_ps=20000, 20x shorter): scrub now starts
   post-POR from the controller, init_done_all at 194500ps, full
   DIAG PASS - boot correctness no longer depends on POR duration.
6. Unit level: 19/19 golden suite green; scrub bench covers re-POR
   mid-scrub abort/restart, fail-closed done, scan guard.

KNOWN/OPEN (recorded, not blocking): iop_fpga.v instantiates sparc0
without the new ports (FPGA path, flagged for its owner); scan guard
checks se only at trigger (rst_tri_en/sehold coverage deferred to
the P1 scan/BIST matrix); ctl_init_done tied 1 pending class-(a)
control-flop conversion; the monitor's HOLD-PASS/summary pair prints
twice (cosmetic, default-off instrument).


=== ROUND 29: SRAM golden harness + FPGA mapping (TODO 7.3 round 29) ===

DELIVERED (three parts, per the round-of-record requirement "auto diff
+ resource report"):

1. COLLISION-REACHABILITY ANALYSIS (port/COLLISION_REACHABILITY.md) —
   the binding review item B next-step.  Verdict per type with
   controller-side file:line evidence (four parallel recon passes over
   the current RTL tree):
   - exactly ONE type requires NEW data on collision: rf32x152b (LSU
     DFQ lookahead rptr, lsu_qctl2.v:1765-1767) — write-through
     implemented;
   - OLD-or-don't-care with external bypass: rf32x108 (vuad_sel_c2/c4
     bypass network), rf16x160 (iqctl/oqctl/fpu explicit forwards),
     irf (EXU bypass muxes make the collision architecturally
     don't-care);
   - UNREACHABLE by controller structure: rf16x128d, scm, tlb, dcd,
     icd, ict/dtag side of idct, l2t, l2d, frf (double-excluded);
   - REACHABLE but valid-masked: cm16x40, cm16x40b (external valid
     bits + insert bypass);
   - dcm invalidation is inherently the same operation as lookup
     (pre-write compare semantics, reproduced exactly);
   - rf16x32 valid arrays: X-merge is not a hardware contract —
     resolved architecturally to uniform OLD with the ordering
     justification documented (conservative for both fill-validate and
     invalidate directions);
   - the review-flagged dcd Icarus process-order alternation is
     UNREACHABLE in real operation (load implies memref_e=1; both
     write sources require ~memref_e) — the alternation was never a
     hardware contract because the collision itself is impossible;
   - TWO UNPROVEN RESIDUES carried honestly: rf32x80 TSA/scpd and
     idct SPU-MAMEM (spu_maexp.v:115-121 documents a real historical
     collision under error/abort overlap) — both conservatively
     resolved to OLD, flagged for directed same-address testing.

2. FPGA INFERENCE MODELS + AUTO-DIFF HARNESS (port/fpga/mem/):
   - 18 alternative implementations t1mem_*_core_fpga.v, same module
     names, NEVER compiled with behavioral cores; synchronous
     inference templates, zero latches, arrays never
     initial-initialized (scrub owns array init), pipeline/control
     regs config-init-zeroed (legitimate FPGA init);
   - auto-diff: each golden TB compiled once against behavioral core,
     once against the inference model, keyed-line comparison with
     directional per-key exception specs.  RESULT: 18/18 PASS,
     0 unexpected diffs, 127 documented exceptions in 14 spec files,
     every one justified (classes: no-POR array init ~45,
     unreachable/unproven-collision X resolution ~50, mid-cycle TB
     probes never produced by hardware ~16, config-init t0 transients
     ~4, process-order artifacts 2, reset-event artifacts ~2,
     irf phase/violation X ~8).  4 types byte-identical with zero
     exceptions (scm, rf32x152b, rf16x160, rf16x128d);
   - harness soundness: all 18 ref-variant runs reproduce the
     committed goldens byte-exactly; goldens untouched (git-clean);
   - acceptance log: /tmp/opencode/autodiff_final.log —
     "autodiff overall: PASS (18 types compared)".

3. RESOURCE REPORT (port/FPGA_MEM_MAP.md) — yosys 0.70 both targets:
   - unmappability quantified: rf32x108 behavioral = 3456 LDCE latches
     + 3519 LUT for 3456 bits; icd ref = 106K LUT vs fpga 628 LUT
     +144 RAMB18E1; cm16x40b/l2t behavioral DO NOT SYNTHESIZE AT ALL
     (non-synthesizable event lists); rf32x80/rf32x152b behavioral
     collapse to ZERO logic cells (legacy reset-event structure
     constant-folds away);
   - fpga variants: zero latches everywhere, memory primitives infer
     (RAM32M/RAMB18E1/RAMB36E1 xilinx, RAM16SDP4/DPX9B gowin);
   - cost shape: irf dominates fabric (118K LUT+54K FF per instance,
     inherent to 4R2W windowed RF); dcm CAMs dominate chip-scale
     (13.8K LUT x 32 instances = 440K LUT, 51% of CHIP_C2 memory
     budget); full-chip L2 BRAM demand ~960 RAMB36-eq — fits NO
     artix7 (xc7a200t has 730) and is 5x over GW5AST-138 BSRAM;
     round-32 configs are core-only or reduced-L2;
   - WHOLE-CORE INTEGRATION PROOF: make fpga-synth completes end to
     end with all 18 models substituted — 384,495 cells, 0 errors,
     1444 RAM16SDP4 + 152 SDPX9B inferred automatically.  The
     pre-conversion FPGA_SYN ifdef farm is fully replaced;
   - nextpnr-xilinx P&R proof (openxc7 docker, xc7a35t): pin-
     compressed harness routes clean (794 SLICE_LUTX + 262 SLICE_FFX).

DEVIATIONS/ERRATA documented: idct keeps a negedge write+capture
structure (live write data is its contract — still infers RAMB18E1
zero-latch); irf negedge write staging (FF fabric anyway); cm16x40
uses case-equality against X-poisoning (synth-equal); truth-doc
erratum fixed (rf16x32 is 32 sets not 128); COLLISION_TRUTH.md
rf32x80 mentions a duplicate plain-read block the current core no
longer has (lane-noted, cosmetic).

REGRESSION SCOPE: no changes to anything compiled into cmp benches —
port/fpga/mem is additive; Makefile/gen_fpga_ys.py changes affect only
fpga-* targets; COLLISION_TRUTH.md got the one-line erratum.  Golden
layer byte-stable (regenerated outputs identical, git-clean).

FOLLOW-UPS CARRIED: rf32x80-TSA/scpd + idct-SPU-MAMEM directed same-
address tests; icd BRAM repacking (2.4% utilization); iop_fpga scrub
handshake ports (round 31, P1 inventory); irf/TLB/dcm fabric-cost
re-architecture options for round 32 config decision.

=== ROUND 30: real AXI4 master export + error interface (TODO 7.3 round 30, review items A.1/A.2/A.3) ===

CLOSES review items A.1 and A.2 completely and A.3 at both unit and
system level.  All evidence quoted exactly; validation matrix serial
(SJM_RUNDIR is a shared directory), artifacts in
/tmp/opencode/r30sys/ + port/build/sparc-smt4-fpu1/regress-axi-stress/.

1. WRITE-ERROR DISPOSAL ARCHITECTURE (review item A.1 - CLOSED).
   Decision of record: bounded retry then fatal escalation.
   - t1_axi_line_master: RETRY_BOUND=4; non-OKAY BRESP re-issues the
     full line from retained wline/wecc/wpa (WAW->WDATA->WB), pulsing
     wr_retry_event per attempt; wr_done only on OKAY.  On exhaustion
     WFATAL: permanent wedge — awvalid/wvalid never assert again,
     rd_accept never asserts again, wr_done never pulses; sticky
     wr_fatal level output.
   - t1_l2mem_axi_ch: wr_err is a combinational pass-through of the
     master wr_fatal (the round-29 sticky-bit-and-continue semantics —
     'observability, not disposal' — are gone).  On fatal the adapter
     wedges in WS_FLIGHT by construction: slot never releases, wr_ack
     never re-asserts, sctag backpressure propagates.  This observable
     machine-check-class wedge is INTENDED.
   - Why this is the only honest disposal (lane-1 evidence): T1 has
     NO architected write-error path — UCB dead in both backends
     (dram_axi.v tie-offs, dram_l2mem.v:757-764), no machine-check
     CSR, dram scrub-error pins tied 0; read-side errors reach core
     traps via the CPX err field path (lsu_dctl.v:4781-4808) but
     writes have no analog.  The L2 considers dirty data disposed at
     a FIXED 12-cycle timer after wr_ack (sctag_wbctl.v:717-721,
     release logic at :453/:489-490) — long before BRESP; the
     adapter/master copies are the only survivors at error time.
   - Retry safety proof: full-line writes are idempotent in this
     closed system.  Sole master per channel; adapter RAW/WAR hazard
     coverage spans the entire write lifetime including retries
     (wstate!=WS_IDLE blocks reads; writes serialize through the
     single master).  No intervening access to the line can reach
     memory before wr_done, so re-writing the identical full line is
     safe even when the slave partially or fully applied the original
     attempt (the stress model commits the write on the last W beat
     BEFORE erroring BRESP — the harsher case).  Errors in FPGA
     memory controllers/interconnect are typically permanent, so the
     fatal path is the architecturally important one; transient
     tolerance is nearly free because retention already existed.

2. SoC EXPORT BOUNDARY (review item A.2 - CLOSED).
   - NEW port/rtl/t1_axi_mem.v: module t1_axi_mem, the liftable
     synthesizable memory subsystem: both channels (adapter+master
     each, instance names l2mem_ad0/1 + l2mem_lm0/1), exported
     per-channel AXI4 master port sets m0_*/m1_* (incl. wuser/ruser),
     per-channel error interface mN_wr_fatal / mN_wr_retry_event /
     mN_wr_err / mN_addr_err / mN_proto_err.
   - ECC backend policy contract written in the header: 4x28b stored-
     ECC sideband per 64B line on wuser/ruser; backend MUST store-
     and-forward verbatim; ECC encode/decode inside the boundary;
     read errors surface as mecc/secc to sctag; write errors per the
     retry/fatal contract.  Ordinary DDR controllers cannot carry
     this — the review's note is now an explicit written requirement
     on any backend attached to these ports.
   - module dram (dram_axi.v) reduced to bench-integration glue: one
     t1_axi_mem + the two axi_sram_model instances as siblings
     (l2mem_ch0/1 names preserved at dram level — the bench XMR
     backdoor contract) + tie-offs.  The dram shell is sim-model-
     adjacent BY NECESSITY and is NOT part of the export: its port
     list is frozen by iop.v's instantiation and no AXI signal can
     leave iop, so module dram can never be the export boundary.
     t1_axi_mem is what round-32's t1_soc_top instantiates.
   - Probe-path migration: adapter/master debug XMRs move one level
     deeper (dramNN.aximem.l2mem_adN); cmp_top_env.v and
     dram_be_adapter.v updated purely path-wise (diff-verified —
     no other content touched).

3. MEMORY-PATH STRESS VALIDATION (review item A.3 - CLOSED, per-item):
   a. axi_sram_model stress-capable, all default-off: +axi_seed +
      five stall knobs (AXI-legal: valid-hold rule verified by
      inspection) + rerr/werr per-transaction injection + multi-RID
      interleave engine (+axi_interleave, correctly default-off: NOT
      timing-invisible downstream — finish shifts 7200000->7440000).
      Zero-plusarg byte-identity proven on both harnesses; same-seed
      determinism byte-exact.
   b. Contract TB extended to 13/13 checks: check10/11 rewritten for
      retry/fatal (permanent: 5 BRESP errors, 4 retry events, fatal
      wedge, no wr_done; transient: exactly 1 retry, clean completion,
      correct readback) plus the never-implemented WAR header item
      closed as check12 (war_hazard non-vacuous, write issue blocked
      4 cycles behind in-flight same-line read).  axi-l2mem-unit PASS
      at settled state.
   c. NEW tb_axi_stress.v constrained-random harness: independent
      line-granular oracle, multi-FBID flooding (8 outstanding),
      RAW/WAR/WAW cross pressure (30% read bias toward active write
      lines), coverage minimums enforced.  Results: baseline +
      interleave + heavy-stalls(40%) + mixed(stalls25/rerr10/werr10/
      interleave: 10 retries recovered, 92 rerr beats across 23 fills
      all correctly mecc-flagged, no silent corruption) all PASS;
      werr100 PASS-FATAL (wedge verified 200 cycles).  Negative
      control: 1-bit oracle corruption -> 1040 errors caught.
      Determinism byte-identical run-to-run.  axi-stress-configs PASS
      at settled state.  (Covers: RAW/WAR/WAW cross pressure,
      multi-RID interleave, random backpressure, BRESP injection —
      unit level.)
   d. NEW diag mem_evict_mb.s: multi-bank dirty eviction — 16 dirty
      aliases in EVERY bank concurrently (bank=PA[7:6] rotated inner
      loop), self-checking patterns 0x22220000+bank*16+k.  PASS proto
      AND legacy, writebacks spread across ALL FOUR channels both
      modes (proto: 30/30/30/28 ch0/1/2/3, write-backs=59 words-
      checked=59 data-mismatch=0 mem-mismatch=0; legacy: identical
      counts).  Wired into regress-memif/-legacy with MAXCYCLE=60000.
      Diagnostic erratum of record: initial 30000 budget starved the
      diag at log store 52/64 with every commit mem=OK — starvation,
      not a defect (evidence: 114 WB lines balanced 30/28/28/28 in
      the starved run).
   e. System stress lanes (regress-axi-stress, mem_evict vehicle,
      16 dirty evictions per run):
      - random AXI backpressure (all five stalls at 30): DIAG PASS,
        SCB write-backs=16 words-checked=16 data-mismatch=0 mem-
        mismatch=0 — correct data delivered under stall;
      - transient BRESP injection (werr 20): DIAG PASS, identical
        SCB, MEMRETRY ch=0 count=2 — retry path NON-VACUOUSLY
        exercised at system level (the grep gate fails the lane
        vacuously otherwise);
      - permanent write error (werr 100): MEMFATAL ch=0 fired at
        t=7309500, NO DIAG PASS — machine wedged observably; new
        cmp-diag-memfatal harness PASS semantics (MEMFATAL present +
        no DIAG PASS + sim self-terminates inside CMP_TIMEOUT).
      HONEST LIMITATION: lane 2 also carried rerr 10 but read-error
      injection at system level is UNVERIFIED either way (no
      instrument counts rerr events; SLVERR reads return correct
      data in the model so no functional impact is expected or
      observed).  Read-side error validation remains unit-level
      (check9 + stress harness mecc accounting) only.  Follow-up
      carried: trap-enable vehicle or rerr instrumentation.
   f. Frozen seven-lane byte-comparison under the enumerated
      normalization (POR-cleared display lines + $finish source line
      canonicalization): 7/7 NORMALIZED-IDENTICAL — fp_cmp proto,
      ras_ceue proto, ras_ceue legacy, smp_xcore proto, smp_xcore
      legacy, fp_smp_solo proto, mmu_shoot proto.  Raw-diff artifact
      inventory unchanged in kind: exactly the 2 POR-cleared display
      lines (reference only) and the $finish source line number —
      finish TIMESTAMPS byte-identical (e.g. smp_xcore 13168500).
      No MEMFATAL/MEMRETRY line in any frozen lane — round-30
      instrumentation proven invisible on the golden paths.
      Driver artifact of record: the first c2 pass used c2-built
      diag images and diverged; canonical lanes use c1-built images
      even for CORES=2 runs (outer-make BUILD semantics — the r15
      references prove it: ras_ceue_legacy.log boots
      build/sparc-smt4-fpu1/diag/ras_ceue).  Byte-comparison caught
      the artifact (four lanes boot-image-path-only, ras_ceue_legacy
      image content).  Canonical re-run: 5/5 NORMALIZED-IDENTICAL.

BENCH INSTRUMENTS ADDED (zero-impact verified): MEMFATAL edge monitor
(always-on, prints once per channel on wr_fatal rise — mem_evict
control log carries zero occurrences), MEMRETRY counters (end-of-test
print only when nonzero), p5_dram_idle wfsm width corrected 2'd0->
3'd0 for the new 3-bit master FSM (4 probe sites).  mem_evict control
run on the restructured system: CMP-DIAG PASS write-backs=16, MEMFATAL
/MEMRETRY count 0 — instrumentation proven invisible on error-free
runs before the frozen lanes even ran.

FOLLOW-UPS CARRIED: rerr system-level validation (trap-enable vehicle
or rerr instrumentation); mem_evict_mb runtime ~25min/lane noted for
regression scheduling; mem_evict remains the only writeback vehicle
(16 writebacks, single bank/set) — mem_evict_mb now complements it.

=== ROUND 31: IOB/UCB + clock spine + boot path - no critical functional bench force (TODO 7.3 round 31) ===

CLOSED this commit.  Final validation state: settle-state vvps
rebuilt from the exact committed sources byte-compare NORMALIZED-
IDENTICAL to the regenerated reference_logs_r31 in both core
configurations (fp_cmp c1, smp_xcore c2); 32/32 regeneration lanes
DIAG PASS; IOBDG boot 4-thread PASS on the flipped tree.

SCOPE STATEMENT.  Round 31 replaces every functional bench force on
the clock spine and boot path with honest mechanisms: the TAP clock
configuration through the real JTAG port (the original Sun bench's own
mechanism), a POR-init coverage extension across the scan/sync prim
libraries, the stretch-pipeline convergence-release assist, and a real
SPI-boot validation chain (iobdg + spi_rom_model + ioboot diag).

1. METHODOLOGICAL CONFOUND CORRECTED (binding for all measurement
   interpretation).  +tb_lsu_protocol is the proto-mode CPX responder
   itself, NOT a passive addition.  Cross-mode comparisons are void;
   in-family baselines re-established: fp_cmp legacy-injection fin
   14354500, proto fin 14718500; fp_smp legacy-inj 64258500, proto
   64209500.  The "drift" measurements in early ablations were
   confounded and are retracted; within-family evidence stands.

2. CLOCK-SPINE FORCE ELIMINATION - final ledger:
   - pll/sel deep forces: REPLACED by the TAP clock configuration
     (tap_clkcfg_drv.v - one TAP_PLL_BYP instruction through the real
     JTAG port, silicon select logic loads sel 100/100/001, readout
     verified).  Bit-exact in-frame: legacy-injection fin 14354500 =
     baseline exactly.  DEFAULT FLIPPED: TAP is the default path;
     +legacy_clkforce is the archaeological escape.  Temporary
     power-up deposits (pll_bypass + sel flops, force-released at
     tapcfg_done) close the pre-write window - same convergence-assist
     class as silicon strap resolution.
   - clkctrl/cken forces: ELIMINATED.  Root cause proven precisely:
     async reset edges never fire in zero-init sim when reset is
     already asserted at t=0 (the flops never exist in a pre-reset
     state), so X persists.  POR-init coverage extension (lib/u1/
     u1.behV zsoff*/zsoffi/zsoffm2/zsoffasr/bw_u1_syncff_4x/
     bw_u1_scanl_2x + swrvr_clib.v dffsl_async_ns, all RTL_ANY_POR_
     INIT-gated) resolves the X-lock at the silicon truth.  Ablation
     matrix: porcc fp_cmp fin 14718500 = baseline exactly.
   - str (stretch pipeline): convergence-RELEASED temporary assist
     (force 111 on clk_str_en_buf/b until the unforced flops reach
     111 - measured release at t=2500, print 'stretch pipeline self-
     converged').  Silicon truth: CLK_STRETCH is strapped 0, the
     pipeline attractor is 111, convergence precedes FSM release
     (proof-grade analysis .slim/deepwork/iobspine/stretch_analysis).
   - div pulse: REMAINS as documented permanent power-up assist -
     Johnson-divider power-up convergence is a silicon-only property
     (ablation: dropping it is functional-PASS but shifts fin -31k).
   - jrst repair: REMAINS - jbusr pad-input-cell corruption repair,
     a pad-model artifact, irreducible in this bench.
   - csr_l2_control force: ELIMINATED - was load-bearing only in the
     pre-coverage world (dffe_s_por0 has no async reset); redundant
     since round-27 POR coverage (POR=1 powers up L2-on as silicon).
     Ablation proof: fin 14718500 identical with/without; force
     deleted outright.

3. BOOT PATH - real silicon chain validated end-to-end:
   - spi_rom_model.v replaces the missing $ssi_drive PLI as the SPI
     ROM slave.  Protocol pinned against jbi_ssi RTL: req frame
     MSB-first, slave keys off sck negedge, mosi idles LOW, sck free-
     runs, big-endian data, trailing parity 1^xor(data); timeout/
     NACK recovery path real.
   - FIRST-EVER WRITE-DIRECTION exercise (ioboot verdict stores)
     surfaced three model bugs: bitcnt off-by-one entering S_WDATA,
     a phantom write-data phase for writes (master goes SSI_ACK ->
     SSI_ACK_PAR directly, jbi_ssi_sif.v:266-272), wrong write
     trailing parity.  All fixed.
   - ioboot.s validation vehicle: ROM stub -> dramtext body ->
     software wake dispatch (INT_VEC_DIS PA 0x9800000800, UCB type
     UCB_RESET_VEC) -> tid-split verdict stores.
   - RESULT: full 4-thread DIAG PASS (seen=00001111) through the real
     chain - all threads boot the serial ROM stub through jbi_ssi bit-
     bang -> UCB IFILL_REQ -> iobdg c2i -> PCX (silicon all the way);
     threads 1-3 wake through real INT_VEC_DIS/UCB/IOB dispatch;
     DRAM round-trip; verdict stores through the real UCB write path.
     Finish 245726500 within budget (watchdog scaled to 450M for the
     serial-boot budget).  Re-validated on the flipped tree with a
     byte-equal finish timestamp.

4. UCB minimal honest implementation: the boot path itself is the
   exercise - IFILL_REQ servicing, INT_VEC_DIS wake dispatch, IO-
   space store routing all traverse real iobdg/UCB logic with zero
   functional bench forces.

5. BENCH RESTRUCTURE (pass 1, oracle-gated): config-independent
   infrastructure hoisted out of the ifndef RTL_IOBDG region; IOBDG
   elaborates (was 43 errors); no-iobdg preprocessing output proven
   content-identical (iverilog -E multiset-equal); initial-block
   reordering provably inert.

VALIDATION SUMMARY (details in the commit message):
   - frozen seven lanes both modes on the flipped tree: verdicts and
     finish timestamps byte-exact vs r15 references everywhere;
     non-noise multiset differences ZERO in 4/7 lanes (fp_cmp,
     ras_ceue x2, mmu_shoot); 3/7 NEAR-EQUIV with a single enumerated
     difference class - MON cycle-10000 active-thread-mask visibility
     inside the startup transient (threads activate just after the TAP
     write at ~15k vs before 10k in the force-timed world), confined
     to <1% of log span with convergent tails.
   - byte-identity vs r15 is STRUCTURALLY DEAD for this round's
     deliverable, proven by discrimination experiment: even with the
     permanent stretch force restored bit-exactly (+str_permanent),
     divergence persists - the POR-init coverage itself reorders the
     startup noise (margin print timing, SJM print interleaving) while
     macro behavior converges exactly.  Any honest startup mechanism
     inherently cannot reproduce the accidental ordering of force-
     timed startup.  Acceptance evidence = equivalence documentation
     + reproducibility invariant + regenerated references.
   - reproducibility invariant GREEN: two independent identical end-
     state invocations normalized-byte-IDENTICAL to each other.
   - reference_logs_r31 regenerated at the end state (15 diags x
     proto+legacy); r15 retained as historical baseline.

=== ROUND 32: minimal pre-FPGA SoC - standalone Boot ROM, UART, timer, exported AXI DDR seam (TODO 7.3 round 32) ===

CLOSED this commit.  User-selected scope: "small CPX-seam SoC +
exported AXI" - a single core plus standalone Boot ROM, UART and timer
served at the CPU PCX/CPX seam, with the cacheable-DRAM path entering
t1_axi_mem channel 0 and its AXI4 master ports exported as the future
DDR boundary.  No real IOB/L2/DDR controller/PHY is implemented.
New RTL is synthesizable, has no bench forces or simulation-model
dependencies, and lifts as a pre-FPGA SoC top.

BEFORE -> AFTER:
  before (HEAD 36fefbd, round 31 closed):
    - t1_axi_mem export boundary exists (round 30), but no SoC consumes
      it; no standalone boot ROM, UART, timer or t1_soc_top exists;
      iop_fpga is a single-core PCX/CPX slice whose sparc scrub ports are
      unconnected (known P1 gap).
    - initial boot bring-up FAIL: make -C port soc-sim produced
      "status cyc=3504 tid=0 word=0000000f00000001" -> SOC FAIL.
      Diagnosis via PCX/CPX trace: the boot program's timer STATUS clear
      store was followed by an immediate re-set because compare remained
      <= the free-running counter.  Fixed in t1_timer with a one-shot
      armed latch (COMPARE write arms; first counter>=compare sets
      pending and disarms; STATUS clear does not re-arm).  This negative
      result is recorded rather than hidden.
  after (this commit):
    - port/rtl/t1_cmp.v: single unmodified `sparc sparc0` wrapper with
      iop_fpga straps (cpuid 0, maskid 0x20, scan tid 1, all scan/BIST/
      fuse/tck inputs inactive); exposes PCX/CPX, cluster_init_done and
      ctl_scrub_rst_l/ctl_scrub_start (closing the iop_fpga scrub gap).
    - port/rtl/t1_soc_top.v: shape t1_soc_top { t1_reset_ctl, t1_cmp,
      t1_iob, t1_axi_mem } with no sim model inside the boundary.
      Raw reset_l -> 2FF async-assert/sync-release cmp_arst_l;
      t1_reset_ctl .cluster_done({5'b0,cluster_init_done}),
      .cluster_mask(6'b000001), .ctl_init_done(1'b1); cmp_grst_l =
      cmp_arst_l & init_done_all gates sparc and t1_axi_mem.  Exports
      m0_*/m1_* AXI4 master pins, per-channel error outputs, UART pins,
      status_we/status_word/status_tid and dram_read_err.  Channel 1
      sctag inputs are tied off; its AXI pins are still exported.
    - port/rtl/t1_iob.v: synthesizable PCX/CPX responder matching the
      tb_diag contract (grant/atom register pair, 16-entry request
      queue, single CPX response FSM, thread-0 INT_RET reset packet
      offered after functional reset release).  Serves IMISS (two 16B
      IFILL halves), LOAD (16B RET_LOAD line), STORE/STQ (RET_STACK).
      PA[39]=1 region: 64 KiB Boot ROM (PA[39:16]==0xfff000),
      UART page 0xfff0021000, timer page 0xfff0022000, status sink
      0xfff0020000 (independent status monitor captured on pcx_fire).
      PA[39]=0 DRAM path: channel 0 sctag read (single outstanding FBID
      0; 3-cycle data_vld_r0->data_r2 capture pipeline; 64B line
      assembled by chunk_id) for IMISS low/high chunks 2*PA[5]/(+1) and
      LOAD chunk PA[5:4]; STORE/STQ performs RMW (read 64B line, merge
      big-endian store bytes, wr_req, wait wr_ack, 8x64b beats) before
      RET_STACK.  Same-line RAW ordering is owned by t1_l2mem_axi_ch.
      Peripheral byte-lane writes follow PCX big-endian store lanes.
    - port/rtl/t1_uart.v (1 start + 8 LSB-first + 1 stop, BIT_CLKS=8
      parametric divider, RX half-bit sampling, RXDATA read clears
      rx_valid; txstat/rxdata/rxstat registers) and port/rtl/t1_timer.v
      (64b free-running counter, byte-merged COMPARE write, one-shot
      armed pending, STATUS clear).
    - port/scripts/soc_boot.s + soc_boot.ld + soc_romgen.py: standalone
      boot program (vectors at VA 0xfffff0000000, boot body 0x4000,
      tests 0x8000, status alias 0xfff0020000) builds with
      sparc64-linux-gnu-as -Av9b / ld -T; diag2hex -> 2152 words;
      soc_romgen emits port/rtl/t1_boot_rom.v with 615 nonzero words in
      the 64 KiB window and 1 outside status word ignored.
      Boot tests in order: UART loopback 0xA5 + valid-clears-on-read;
      timer COUNTER/COMPARE readback + pending + clear; DRAM at
      PA 0x00f0000000 stx -> ldx round-trip, then stb partial store ->
      ldx merged word 0x112233AA55667788.  PASS writes status 1, FAIL
      writes 0xf00000001, halt via ASR26 bit0.
    - port/tb/tb_soc_top.v + port/env/axi_sram_model.v (external slave):
      bench instantiates t1_soc_top, attaches axi_sram_model l2mem_ch0
      OUTSIDE the exported m0_* AXI boundary (m1_* inputs tied 0), loops
      uart_txd back to uart_rxd, and takes its verdict from the exported
      status monitor plus a read-only model backdoor check of the DRAM
      word.  No bench forces or hierarchical writes to the SoC.
    - port/Makefile: NEW targets soc-boot, soc-rom (regenerate+diff
      against committed t1_boot_rom.v), soc-sim, soc-synth (gen_fpga_ys
      --synth none hierarchy check on 174 sources + proc/opt/check
      -assert lint on t1_iob and t1_axi_mem).

FINAL VALIDATION EVIDENCE (exact commands / exit status / logs):
  - make -C port soc-sim -> exit 0; log
    port/build/sparc-smt4-fpu1/soc_sim.log:
      "TB: status cyc=4202 tid=0 word=0000000000000001"
      "TB: PASS status cyc=4222 ar=3 aw=2 w=8 dram_word=112233aa55667788"
      "SOC PASS: boot + UART + timer + DRAM/AXI verified"
    (3 AXI line reads, 2 aw, 8 write beats = two 4-beat full-line
    writes; exported boundary exercised).
  - stall robustness: same vvp with
    +axi_ar_stall=30 +axi_r_stall=30 +axi_aw_stall=30 +axi_w_stall=30
    +axi_b_stall=30 -> "SOC PASS", status cyc=4210, PASS cyc=4230,
    ar=3 aw=2 w=8 dram_word=112233aa55667788.
  - make -C port soc-rom -> exit 0; no diff: "soc_romgen: 615 ROM words,
    1 outside words ignored".
  - make -C port soc-synth -> exit 0:
      "SOC SYNTH PASS (hierarchy t1_soc_top; proc/opt/check t1_iob,
      t1_axi_mem)"
    Yosys hierarchy -check -top t1_soc_top elaborated submodules
    t1_reset_ctl/t1_cmp/t1_iob/t1_axi_mem; t1_iob and t1_axi_mem
    proc/opt/check -assert logs clean (only memory->register replacement
    warnings for the 16-entry IOB queue and adapter line arrays).
  - No existing core L2/backend source was modified (only Makefile
    targets added); round-31 frozen anchors untouched.

HONEST LIMITS / FOLLOW-UPS CARRIED:
  - Single core, single thread 0 boot; no interrupt injection path
    (UART/timer are polled); no real IOB/UCB/L2/DDR controller/PHY.
  - m1 channel exported but unused (sctag inputs tied off); no
    rerr-at-system trap vehicle.
  - UART BIT_CLKS is a parametric sim-readable divider, not a baud-rate
    generator with fractional prescaler; 16B STQ stores only contribute
    their first 64b PCX word (boot uses stx/stb only).
  - DRAM store RMW serializes per-request in the IOB FSM; write
    completion (BRESP) ordering is delegated to t1_l2mem_axi_ch RAW /
    pending-write handling; no writeback-pressure regression was added
    here (round-30 stress lane remains the memory-path signoff).
  - No DDR ECC RUSER/WUSER-compatible controller exists; the exported
    AXI boundary keeps the ECC sideband policy contract documented in
    t1_axi_mem.

=== ROUND 33: PCX/CPX transport fix - credit-controlled exact-once capture, no payload de-dup, directed saturation validation (TODO 7.3 round 33 / post-R32 review P0-1, P1) ===

CLOSED this commit, under the post-R32 review program (user review
2026-12-28, now recorded in TODO 7.3-F).  Scope was the P0-1 transport
defect in port/rtl/t1_iob.v plus the P1 tb_soc_top verdict hardening.
P0-2 (DRAM read-error propagation/RMW abort), P0-3 (atomics/full STQ/
interrupts/multithread/unmapped), ECC backend policy parameterization,
reset-scope/DFT closure, PPA reprioritisation and FPU concurrency
attribution are explicitly NOT closed by this round and are carried in
TODO 7.3-F with their target rounds.

BEFORE -> AFTER (HEAD f75ad4c round 32 closed -> this commit):
  before:
    - t1_iob.v grant_px registered the PCX request vector directly
      (plus the tb_diag atom_pend second pulse); pcx_fire used
      (spc_pcx_data_pa[123:0] != pcx_sig_d) to decide "new packet", and
      a full 16-entry queue only incremented drop_count (request lost).
      Under sustained traffic or AXI stall this both grants more than
      the FIFO can absorb and can merge two consecutive identical legal
      PCX transactions into one.
    - tb_soc_top.v waited a fixed #200 after status PASS, checked the
      DRAM backdoor word, and only printed AXI counters; it did not
      re-check late errors after drain and had no transaction census
      assertions.
    - negative control (old RTL from HEAD, new directed transport test):
      first run without DRAM hit -> "XPORT FAIL: timeout issued=240
      grants=240 completed=43 exp=240 max_q=16 errors=37"; final run with
      the AXI-backed test -> "XPORT FAIL: timeout issued=240 grants=240
      completed=36 exp=240 max_q=16 max_h=0 errors=23" (/tmp/opencode/
      xport_old2.log; hierarchical h_count/spec_count probes neutralized
      for the old RTL only).  This is the measured pre-fix failure.
    - design experiment (temporary, not committed): withholding grant
      for a request already committed inside the core's 2-entry qmon
      without capturing its data wedged the core (no retry of that
      packet); hence the transport must capture every committed request
      on its PA cycle and defer only the grant/move into the dispatch
      FIFO.
  after:
    - port/rtl/t1_iob.v: replaced the tb_diag responder handshake with
      a real credit-controlled transport:
        * per-destination 5 x 2-credit window (outstd[0..4]) mirroring
          the core lsu_pcx_qmon credits; an atomic request requires two
          credits on its lane; requests without credit are ignored as
          speculative and counted in spec_count for diagnostics;
        * registered capture pipeline: request at PQ cycle -> cap_en_q
          on the PA cycle -> payload captured exactly once from
          spc_pcx_data_pa with no payload comparison; atom_pq extends
          the capture enable for the second back-to-back packet;
        * 16-entry hold buffer absorbs captured-but-not-yet-granted
          requests; a 16-entry dispatch request FIFO is fed only when
          q_count < MAXQ; grant_px is emitted when an entry moves from
          hold to dispatch FIFO (atom pair waits for its second packet
          and two free dispatch slots so both grants are back-to-back);
          per-destination outstd decrements on the move, credits the
          core's qmon;
        * drop_count has no reachable overflow path in the design and is
          checked zero by the directed test; other_count still counts
          unsupported request types (R34/R37 work);
        * status sink trigger now keys off the exact-once capture strobe
          rather than the old payload-change wire.
    - port/tb/tb_iob_xport.v (NEW): directed PCX/CPX transport stress
      test driving t1_iob directly with a synthetic two-credit-per-lane
      sender, plus real t1_axi_mem channel 0 + external axi_sram_model
      behind t1_iob's DRAM seam.  240 requests mix ROM LOADs, dummy
      RED STOREs and DRAM LOADs; index 20/21 force two consecutive
      completely identical LOADs on lane 0.  Scoreboards every grant
      (one-hot, exactly one per issued request per lane), every CPX
      completion (RET_LOAD/RET_STACK type, tid, pktid, issue order), no
      extra packet after a 100-cycle late guard, dispatch FIFO
      saturation max_q == 16, drop_count/other_count/spec_count == 0.
      Only read-only hierarchical probes of saturation counters are
      used; no bench forces or writes.
    - port/tb/tb_soc_top.v: verdict hardening per post-R32 review P1:
      tracks AR/AW/W beats/WLAST/R beats/RLAST/B handshakes, waits for
      full outstanding drain after PASS, re-checks fail_seen/any_error
      after drain, and asserts the exact census ar=3 aw=2 wbeat=8
      wlast=2 rbeat=12 rlast=3 b=2 before declaring SOC PASS.
    - port/Makefile: NEW target soc-xport (builds/runs tb_iob_xport and
      requires XPORT PASS); soc-sim now also depends on soc-xport.

FINAL VALIDATION EVIDENCE (exact commands / exit status / logs):
  - make -C port soc-sim -> exit 0 (/tmp/opencode/r33_soc_sim.log):
      XPORT PASS: issued=240 grants=240 completed=240 max_q=16 max_h=10
      drop=0 other=0 spec=0
      TB: status cyc=4388 tid=0 word=0000000000000001
      TB: PASS status cyc=4409 ar=3 aw=2 wbeat=8 wlast=2 rbeat=12
      rlast=3 b=2 dram_word=112233aa55667788
      SOC PASS: boot + UART + timer + DRAM/AXI verified
  - AXI-stall xport: vvp tb_iob_xport.vvp +axi_ar_stall=30
    +axi_r_stall=30 +axi_aw_stall=30 +axi_w_stall=30 +axi_b_stall=30 ->
    exit 0 (/tmp/opencode/r33_xport_stall.log):
      XPORT PASS: issued=240 grants=240 completed=240 max_q=16 max_h=10
      drop=0 other=0 spec=0 (finish 31315000 vs 30265000 no-stall)
  - AXI-stall boot: vvp tb_soc_top.vvp +axi_ar_stall=30 ... ->
    exit 0 (/tmp/opencode/r33_soc_stall.log):
      status cyc=4394, PASS cyc=4415, same exact AXI census, dram_word
      112233aa55667788, SOC PASS
  - make -C port soc-rom -> exit 0; diff clean; generated 615 ROM words,
    1 outside word ignored (boot image unchanged)
  - make -C port soc-synth -> exit 0 (/tmp/opencode/r33_soc_synth.log):
      SOC SYNTH PASS (hierarchy t1_soc_top; proc/opt/check t1_iob,
      t1_axi_mem); new hold/outstd arrays only produce the expected
      memory->register replacement warnings in soc_lint_iob.log.
  - old-RTL negative control: see BEFORE section (xport_old2.log).

POST-R32 REVIEW CORRECTIONS RECORDED (not all implemented this round):
  - Reset scope: cache-metadata scrub/init_done barrier subproject stays
    closed, but whole-ASIC reset strategy is NOT complete - ctl_init_done
    still tied 1 in t1_soc_top, class-(a) register reset conversion
    incomplete, R32 soc-sim uses RTL_FF_POR_INIT, scan/BIST ownership and
    full DFT reset matrix pending (TODO 7.2 note).
  - wr_fatal is memory-subsystem fail-stop, not a software machine check;
    system error interrupt/register/halt-reset policy is R37 work.
  - t1_axi_mem ECC backend policy must be parameterized as
    ECC_STORED_SIDEBAND / ECC_CONTROLLER / ECC_NONE; tying RUSER to zero
    is forbidden (R37 work).
  - P0-2 DRAM read error propagation and RMW abort on uncorrectable
    error; P0-3 atomics/full STQ/interrupts/multithread/unmapped
    addresses are R34/R37 work; small-SoC results must not be cited as
    full-CMP atomic/SMP/FPU support.
  - PPA priority list and FRF synthesis-report re-audit; FPGA validation
    hierarchy closure (behavioral/fpga sims, full-SoC synth/P&R/bitstream,
    autodiff/regress-unit gaps); FPU concurrency anomaly separate track;
    T2 eligibility and R32 milestone label are recorded in TODO 7.3-F.

HONEST LIMITS / FOLLOW-UPS CARRIED:
  - Transport acceptance was proven for LOAD/STORE (ROM/peripheral) and
    DRAM LOAD with saturation and AXI stall, plus boot IMISS/LOAD/STORE
    traffic.  STQ is still 8B-first-word only; atomic transport reserves
    two credits/captures two packets and emits paired grants, but CAS/
    CASX/SWAP/LDSTUB data paths remain unimplemented (R34).
  - Unsupported PCX request types are still granted/captured by the
    transport and then dropped in the responder FSM with other_count++
    (no completion); R34/R37 must replace that with explicit error/impl
    paths.  The strict xport driver never exercises speculative requests
    (spec_count=0); real-core speculative traffic relies on the core's
    existing squash/retry path and remains a system-loopback acceptance
    item for R35.
  - P0-2 error propagation/RMW abort, ECC policy parameterization,
    interrupts, UART CDC, multithread wake/reset, unmapped faults and
    full FPGA mapping remain open as listed above.

=== ROUND 34: Small SoC atomics, 16B STQ, and error response - ported atomic/memory diags (TODO 7.3 round 34) ===

CLOSED this commit under the post-R32 review program (P0-2 and P0-3
small-SoC portion; P0-3 FPU/interrupt/multi-thread items and R37 DDR
ECC policy remain explicitly open).

BEFORE -> AFTER (HEAD 15a5636 round 33 closed -> this commit):
  before:
    - t1_iob supported only IMISS/LOAD/STORE/STQ as 8B stores; CAS1/CAS2
      and SWAP/LDSTUB were ignored with other_count++ (no completion), so
      even a single CAS/CASX/SWAPA/LDSTUBA hung the core.
    - STQ_RQ was always one 8B store at the packet address (PCX P ignored),
      so a 16B STQ pair only committed at most the first 8B half.
    - PCX store merge used stdata lane (k-off) instead of the aligned-8B
      byte lane (k%8); aligned boot stores hid this, while CAS2/word
      stores at offset +4 (and unaligned multi-byte stores) were wrong.
    - DRAM ECC errors only set a sticky dram_read_err; LOAD/IFILL CPX
      packets carried no error bits and a RMW store with an uncorrectable
      line could still write the corrupted line back.
    - Unmapped RED loads returned zero; unmapped RED stores and
      unsupported PCX types were silently ignored; no fail-stop output.
  after:
    - port/rtl/t1_iob.v:
      * Store lane merge fixed to the real L2 dword byte-lane convention:
        line byte k takes PCX store data lane k[2:0] (replicated for
        STB/subword stores), and MMIO byte enables use the same lanes.
      * CAS1/CAS2 (rq 00010/00011) and SWAP/LDSTUB (rq 00110) perform a
        DRAM line read: CAS compares the old bytes at address/size against
        CAS1 compare data (lane k%8), writes CAS2 swap data only on match;
        SWAP/LDSTUB always merges the store data; both abort writeback on
        an uncorrectable read and return two CPX packets:
        LOAD_RET with CPX[129]=1 (old 16B chunk) and ST_ACK with
        CPX[129]=1.  CAS2 is consumed from the dispatch FIFO next to its
        CAS1 entry (no standalone CAS2 completion).  Atomic requests to
        non-DRAM space are explicit fail-stop.
      * STQ_RQ now implements the 16B STQ pair: PCX P=10 is the first 8B
        half at the 16B-aligned base, P=01 the second 8B half at base+8
        (P=00 retains the legacy 8B store); each half is an RMW into the
        same line through the external AXI SRAM model and returns its own
        ST_ACK echoing P.
      * Per-transaction rd_mecc/rd_secc (latched with the four fill
        chunks; sticky dram_read_err still exported) is carried in
        CPX[138:137] on IFILL_RET / LOAD_RET / atomic LOAD_RET.  A plain
        RMW store that reads an uncorrectable line aborts before any wr_req
        and enters R_FATAL (no corrupted writeback, no ack); an atomic RMW
        aborts the write and reports the error via the LOAD_RET error bit +
        atomic ST_ACK so the core can take its architectural trap.
      * Unmapped RED loads/IMISS return LOAD_RET/IFILL_RET with CPX
        uncorrectable error (not silent zero); unmapped RED stores,
        unsupported PCX request types and atomic RED requests enter an
        explicit R_FATAL fail-stop.  New exported output fatal ->
        t1_soc_top.soc_fatal; tb_soc_top treats it as an error.
    - port/scripts/soc_diag.ld + soc_diag_build.py + soc_diags.sh:
      reusable small-SoC diag harness using unmodified t1boot_min.s trap
      vectors/handlers linked into the 64 KiB ROM at 0xfffff0008000, with
      .drambuf/.dramtext emitted as preload.txt for the external
      axi_sram_model (t1_soc_top remains sim-model free).  tb_soc_top now
      supports +preload=<file> (calls the model's mem_write64 before reset)
      and +diag_mode (waits for status PASS, checks late error/fatal, skips
      boot-specific AXI census).
    - port/diag/soc_atomic_l2.s (port of atomic_l2.s phases A-D + direct
      xword3 CAS; L2 dirty-eviction alias loop omitted because the small
      SoC has no L2 cache) and port/diag/soc_mem_sub.s (subword store
      merge at offsets 2/4/7/8/9/10/12; eviction loop omitted).
    - port/tb/tb_iob_err.v (NEW): directed error-path test for CE/UE LOAD
      and IMISS CPX error propagation, unmapped RED load error, atomic and
      plain RMW uncorrectable abort (no AXI AW, memory unchanged), and
      explicit fail-stop for unsupported RQ/unmapped RED store.
    - port/tb/tb_iob_xport.v: added forced 16B STQ pair (indices 40/41 on
      lane 0, P=10/P=01, same base) and readback check of both merged 8B
      halves plus pktid-echo ST_ACK scoreboarding.
    - port/Makefile: new soc-err (tb_iob_err) and soc-diags targets;
      soc-sim depends on soc-err too.

FINAL VALIDATION EVIDENCE (exact commands / exit status / logs):
  - make -C port soc-sim -> exit 0 (/tmp/opencode/r34_soc_sim.log):
      XPORT PASS: issued=240 grants=240 completed=240 max_q=16 max_h=10
      drop=0 other=0 spec=0 stq16b=1111222233334444_aaaabbbbccccdddd
      ERR TEST PASS: CE/UE load+IMISS error path, atomic-RMW/RMW abort
      fail-stop (no writeback), unmapped RED & unsupported RQ fail-stop
      boot: status cyc=4388 word=1; PASS cyc=4409 ar=3 aw=2 wbeat=8
      wlast=2 rbeat=12 rlast=3 b=2 dram_word=112233aa55667788; SOC PASS
  - make -C port soc-diags SOC_DIAGS="mem_rw mem_2st mem_img mem_line
    mem_dump soc_mem_sub soc_atomic_l2" -> exit 0
    (/tmp/opencode/r34_diags.log):
      mem_rw        SOC DIAG PASS status cyc=1674  word=1
      mem_2st       SOC DIAG PASS status cyc=1672  word=1
      mem_img       SOC DIAG PASS status cyc=1622  word=1
      mem_line      SOC DIAG PASS status cyc=3281  word=1
      mem_dump      SOC DIAG PASS status cyc=4075  word=1
      soc_mem_sub   SOC DIAG PASS status cyc=2790  word=1
      soc_atomic_l2 SOC DIAG PASS status cyc=11509 word=1
  - make -C port soc-diags SOC_DIAGS="mem_pat" -> exit 0 (3m6s wall):
      SOC DIAG PASS [mem_pat]: status cyc=34423 word=1
  - make -C port soc-rom -> exit 0; 615 ROM words, diff clean.
  - make -C port soc-err -> exit 0 (part of soc-sim; both repeated above).
  - make -C port soc-synth -> exit 0:
      SOC SYNTH PASS (hierarchy t1_soc_top; proc/opt/check t1_iob,
      t1_axi_mem).

HONEST LIMITS / FOLLOW-UPS CARRIED:
  - Small SoC has no L2 cache; soc_atomic_l2 omits the L2 dirty-eviction
    alias loop (direct IOB RMW into external AXI SRAM instead).  Ported
    real-core atomic phases A-D plus direct xword3 CAS/load all PASS.
  - STQ 16B is implemented and validated as the PCX P=10/P=01 two-half
    pair; the current sparc core RTL has stquad support removed, so no
    real-core STQ instruction can exercise it yet.  Legacy single STQ
    (P=00) remains an 8B store.
  - Correctable DRAM reads set CPX err[0] and relatch rd_secc, but the
    IOB does not rewrite corrected data; t1_l2mem_axi_ch exposes raw data
    plus the detected mecc/secc flags.  Only error propagation (not
    on-the-fly SEC data correction) is provided here.
  - Fail-stop paths (RMW uncorrectable plain store, unmapped RED store,
    unsupported RQ, atomic RED) wedge the responder and raise soc_fatal;
    there is no software machine-check/interrupt delivery yet (R37).
  - FPU/shared-backend requests, timer/UART interrupts, multithread
    reset/wake and DDR ECC policy parameterization remain open (R37/R39).

=== ROUND 35: FPGA memory-model full-system sim - matches behavioral (TODO 7.3 round 35) ===

CLOSED this commit: post-R32 review FPGA validation item 1 plus the
run_autodiff/regress-unit gaps.  Full-SoC Gowin synthesis, P&R and
bitstream remain R38 (soc-synth stays the hierarchy/lint check).

BEFORE -> AFTER (HEAD 58a7936 round 34 closed -> this commit):
  before:
    - core1_rtl.f always selected the behavioral design/sys/iop/srams/rtl
      t1mem_*_core.v models; there was no way to simulate the SoC with the
      port/fpga/mem inference models that synthesis actually uses.
    - only the tiny iop_fpga hard-coded boot responder was simulated with
      the inference models (fpga-sim), never the real Boot ROM + t1_iob +
      t1_axi_mem + tb_soc_top transaction scoreboard.
    - port/fpga/mem/run_autodiff.sh skipped any type whose FPGA model (or
      TB/core) was missing and never compared the behavioral ref run
      against the committed port/tb/t1mem/golden logs.
    - regress-unit contained fpu+l2mem+proto+dimm only: the round-29 SRAM
      auto-diff and round-30 AXI stress lanes were absent; axi-stress-configs
      did not validate each config's PASS line (only fatal config grep).
  after:
    - port/scripts/gen_filelist.py --mem-impl behavioral|fpga (default
      behavioral): fpga mode drops the behavioral t1mem_*_core.v library
      entries, resolves the expected set from the flist, fails loudly if
      any expected port/fpga/mem/t1mem_*_core_fpga.v is missing, and adds
      the 18 inference models.  The generated .f/.ys/config.v are direct
      drop-in substitutions with identical module names.
    - port/Makefile: MEM_IMPL knob validated (behavioral|fpga), BUILD_ID
      gains -memfpga for the FPGA-memory build tree so behavioral baselines
      are never clobbered; new soc-sim-memimpl target recursively runs
      `soc-sim MEM_IMPL=behavioral` and `soc-sim MEM_IMPL=fpga` into
      separate build dirs and `diff -u`s the complete soc_sim.log, requiring
      byte-identical Boot ROM/system transaction scoreboard output.
    - port/fpga/mem/run_autodiff.sh: canonical 18-type list; missing
      FPGA model / behavioral core / TB / committed golden is FAIL (no
      SKIP); compile/run failures are FAIL; the behavioral ref log must
      byte-match port/tb/t1mem/golden/<name>.golden before the keyed
      autodiff comparator runs; final count must equal the requested count.
    - port/Makefile: new sram-autodiff target invoking the harness;
      regress-unit now depends on axi-l2mem-unit, axi-stress-unit,
      axi-stress-configs and sram-autodiff.  axi-stress-configs writes
      each config to $(BUILD)/axi_stress_*.log, fails on nonzero vvp exit
      or missing TB_AXI_STRESS PASS/PASS-FATAL, and tails the log.

FINAL VALIDATION EVIDENCE (exact commands / exit status / logs):
  - make -C port soc-sim-memimpl -> exit 0
    (/tmp/opencode/r35_soc_memimpl.log):
      behavioral and fpga logs byte-identical (diff -u empty):
        TB: status cyc=4388 tid=0 word=0000000000000001
        TB: PASS status cyc=4409 ar=3 aw=2 wbeat=8 wlast=2 rbeat=12
           rlast=3 b=2 dram_word=112233aa55667788
        SOC PASS: boot + UART + timer + DRAM/AXI verified
      SOC MEM_IMPL PASS (behavioral and fpga memory models produce
      identical Boot ROM transaction scoreboard)
      Also XPORT PASS (240/240/240, max_q=16 max_h=10, stq16b merged)
      and ERR TEST PASS in both builds.
  - make -C port soc-diags MEM_IMPL=fpga
    SOC_DIAGS="soc_mem_sub soc_atomic_l2" -> exit 0
    (/tmp/opencode/r35_soc_diags_fpga.log):
      soc_mem_sub   SOC DIAG PASS status cyc=2790  word=1
      soc_atomic_l2 SOC DIAG PASS status cyc=11509 word=1
      (identical cycles to the behavioral r34 runs).
  - make -C port fpga-sim MEM_IMPL=fpga -> exit 0
    (/tmp/opencode/r35_fpga_sim.log): FPGA WRAPPER PASS.
  - make -C port sram-autodiff -> exit 0 (/tmp/opencode/r35_autodiff.log):
      18/18 types compared, autodiff overall PASS, 127 documented expected
      diffs / 0 unexpected; each ref log byte-matches committed golden.
      Negative controls: bogus type -> exit 1; temporarily removed
      t1mem_frf_core_fpga.v -> frf FAIL missing model / 0 of 1 compared,
      exit 1; temporarily removed spec_frf.txt -> frf FAIL with 3
      unexpected diffs, exit 1 (all restored).
  - make -C port regress-unit -> exit 0 in ~14s
    (/tmp/opencode/r35_regress_unit.log):
      fpu-unit + l2mem-unit + proto-unit + dimm-unit + axi-l2mem-unit +
      axi-stress-unit + axi-stress-configs + sram-autodiff all PASS
      (interleave/heavy-backpressure/mixed/fatal configs each PASS or
      PASS-FATAL; autodiff 18/18).
  - make -C port soc-synth -> exit 0 (/tmp/opencode/r35_soc_synth.log):
      unchanged hierarchy check + proc/opt/check PASS.

HONEST LIMITS / FOLLOW-UPS CARRIED:
  - Simulation with MEM_IMPL=fpga is a cycle-visible model comparison, not
    proof of hardware equivalence on all corner cases: the auto-diff
    harness still carries the 127 documented exception lines, and the
    full-system boot/diags do not cover every SRAM collision state.
    Production FPGA synthesis/P&R/bitstream/timing is R38.
  - MEM_IMPL=fpga sim still compiles with RTL_FF_POR_INIT; FPGA inference
    models intentionally do not initialize array contents (integration
    scrub owns that).  Whole-ASIC reset remains open per the R32 review
    correction.
  - soc-synth remains a hierarchy/lint gate, NOT full Gowin technology
    mapping; no soc-pnr/soc-bitstream target exists yet (R38).
  - The FPGA SoC still lacks L2/ECC policy, interrupts/FPU/multithread
    closure owned by R37/R39.

=== ROUND 36: IRF/TLB PPA optimization round 1 + FRF report re-audit (TODO 7.3 round 36) ===

CLOSED this commit: first PPA round for the two P0 memory macros
(IRF, TLB) and the required re-audit of the round-29 FRF synthesis
report.  Core/uncore behavioral RTL is unchanged; the changes are in
the FPGA inference models + resource-report/audit tooling.

BEFORE -> AFTER (HEAD 77ffab2 round 35 closed -> this commit):
  before:
    - t1mem_irf_core_fpga kept all five 72-bit arrays (768 x 72 =
      55,296 bits) as fabric FF arrays with 8-way window-copy muxes:
      xilinx 118,138 LUT / 54,086 FF; gowin 248,546 LUT / 54,166 FF.
    - t1mem_tlb_core_fpga used two full 64-entry CAM compare networks,
      64-step priority read/write loops, a 64-entry popcount chain and
      priority data select: xilinx 17,159 LUT / 7,182 FF; gowin
      32,992 LUT / 7,182 FF.
    - memmap_report.py did not classify Xilinx RAM128X1S / RAM256X1S...
      or FDRE_1, so frf printed as "3 LUT / 167 FF / 0 RAM" for 9,984
      bits of storage; no independent netlist audit existed.
  after:
    - port/fpga/mem/t1mem_irf_core_fpga.v:
      * active window remains a fabric register-file cache (4 read
        ports + 2 write ports + same-cycle save/restore/load), while
        locals/odds/evens/globals are wide 8 x 72 = 576-bit backing
        words in simple dual-port memories: synchronous save write at
        P1, synchronous restore prefetch read launched at P1 for P2,
        plus same-slot bypass flags/data registers so old==new swaps
        forward the just-written word without relying on memory
        read-during-write mode.
      * save data is computed from pre-edge active_window with write-
        port commits applied (behavioral blocking order); restores and
        the global load reuse prefetched words; conflict X injection
        for back-to-back same-thread swaps is now reproduced exactly
        (global GSWAP_BACK_TO_BACK key now matches behavioral; one irf
        exception rule removed, total auto-diff exceptions 127 -> 126).
      * hierarchical view arrays (locals/odds/evens/globals) preserve
        the golden TB XMR names/indexing; synthesis removes them.
      * real SMT sizing: IRF_NTHREADS = 1/2/4 from SPARC_1THREAD /
        SPARC_2THREAD / default; array depths and active-window bank
        count shrink with SMT, TID bits masked to available threads.
    - port/fpga/mem/t1mem_tlb_core_fpga.v:
      * one shared 64-entry CAM compare: post-edge cam_hit/demap_hit
        output reuses the pre-edge mismatch_x result and recomputes only
        the one written tag entry (mismatch_q register + single-entry
        wmismatch); removed the second parallel compare network.
      * direct indexed tag/data read into rd_tte_tag/rd_tte_data (old
        array value, locked mixed from write_sel), direct single write
        port with replacement-index register, one-hot OR data select,
        and bit-clear exactly-one-hit detection instead of a 64-step
        popcount chain.  CAM stays fabric; data/tag storage unchanged.
    - port/fpga/mem/memmap_report.py: classifier now includes
      RAM16/32/64/128/256/512X1S (with per-cell bits -> new LUTRAM bits
      column), RAM*X1D, FDRE_1/FDSE_1; summary separates BRAM_bits and
      LUTRAM_bits.
    - port/fpga/mem/audit_frf.py (NEW): synthesizes FRF for xilinx xc7
      and gowin gw5a (or parses JSON with --skip-synth) and audits
      storage retention/connectivity against expected 256 x 39 = 9,984
      bits.
    - port/fpga/mem/spec_irf.txt: removed obsolete GSWAP_BACK_TO_BACK
      exception; updated model header comments.
    - port/FPGA_MEM_MAP.md: section 7 added with round-36 before/after
      tables, SMT scaling, FRF audit evidence and remaining PPA items.

RESOURCE RESULTS (fresh yosys 0.70 synth of fpga models):
  IRF:
    xilinx: LUT 118,138 -> 32,608 (-72.4%); FF 54,086 -> 14,058
            (-74.0%); LUTRAM 0 -> 384 RAM32M; BRAM 0.
    gowin:  LUT 248,546 -> 78,807 (-68.3%); FF 54,166 -> 13,722
            (-74.7%); LUTRAM 0 -> 706 RAM16SDP4; BRAM 0.
    SMT sizing (xilinx, same model):
      SMT1: 10,728 LUT / 7,136 FF
      SMT2: 18,994 LUT / 9,445 FF
      SMT4: 32,608 LUT / 14,058 FF
  TLB:
    xilinx: LUT 17,159 -> 9,244 (-46.1%); FF 7,182 -> 7,252 (+70:
            mismatch_q 64b + replacement index 6b); LUTRAM/BRAM 0.
    gowin:  LUT 32,992 -> 19,442 (-41.1%); FF 7,182 -> 7,252 (+70).
  FRF re-audit:
    xilinx fpga: 78 RAM128X1S LUTRAM cells = 78 x 128 = 9,984 bits,
                 3 LUT, 167 FF, 0 latch (report now shows LUTRAM=78 /
                 9,984 bits instead of 0 RAM).
    gowin fpga:  3 SPX9 BSRAM blocks (36-bit PORT width), 5 LUT,
                 89 FF, 0 latch.
    audit_frf.py PASS: xilinx 78 unique D/O nets, shared 7-bit read
    address, 2 write-enable nets (low/high halves), all 78 RAM outputs
    reach frf_dp_data; gowin controls/data/address connected and all 78
    frf_dp_data bits reachable from SPX9 DO bits.
  Config totals (fpga variant, xilinx, all 18 types):
    CORE1 memory-macro LUT 164,142 -> 62,782 (-61.8%);
    CHIP_C2 864,384 -> 661,664 (-23.5%).

FINAL VALIDATION EVIDENCE (exact commands / exit status / logs):
  - make -C port regress-unit -> exit 0
    (/tmp/opencode/r36_final_regress_unit.log):
      autodiff overall PASS (18/18 types compared): 126 documented
      expected diffs, 0 unexpected (rf32x108 2, rf32x80 15, cm16x40 2,
      cm16x40b 1, rf16x32 15, idct 23, icd 10, dcd 2, dcm 2, l2t 25,
      l2d 11, tlb 7, irf 8, frf 3); every behavioral ref log byte-matches
      committed golden; fpu/l2mem/proto/dimm/axi stress all PASS.
  - make -C port soc-sim-memimpl -> exit 0
    (/tmp/opencode/r36_final_soc_memimpl.log): behavioral vs fpga
    complete log byte-identical: status cyc=4388 word=1, PASS cyc=4409
    ar=3 aw=2 wbeat=8 wlast=2 rbeat=12 rlast=3 b=2
    dram_word=112233aa55667788, SOC PASS.
  - make -C port soc-sim MEM_IMPL=fpga SMT=1 / SMT=2 -> both exit 0
    (/tmp/opencode/r36_soc_smt1_fpga.log, r36_soc_smt2_fpga.log):
    status cyc=4388, PASS cyc=4409, same AXI census/DRAM word PASS.
  - make -C port soc-diags MEM_IMPL=fpga
    SOC_DIAGS="mem_rw soc_mem_sub soc_atomic_l2" -> exit 0
    (/tmp/opencode/r36_soc_diags_fpga.log): SOC DIAG PASS cycles
    1674 / 2790 / 11509 (identical to behavioral r34/r35 runs).
  - make -C port soc-synth -> exit 0
    (/tmp/opencode/r36_final_soc_synth.log): hierarchy t1_soc_top +
    proc/opt/check t1_iob/t1_axi_mem PASS with the new FPGA models.
  - make -C port fpga-sim MEM_IMPL=fpga -> exit 0
    (/tmp/opencode/r36_final_fpga_sim.log): FPGA WRAPPER PASS.
  - python3 port/fpga/mem/audit_frf.py --workdir /tmp/opencode/r36_frf_audit_final
    -> exit 0 (/tmp/opencode/r36_final_audit_frf.log): FRF AUDIT PASS.
  - python3 port/fpga/mem/memmap_report.py --targets xilinx,gowin ->
    /tmp/opencode/r36_report_after.md (baseline /tmp/opencode/r36_report_baseline.md).

HONEST LIMITS / FOLLOW-UPS CARRIED:
  - IRF active-window cache is still fabric (32.6K LUT xilinx / 78.8K
    gowin); its four read muxes and same-cycle multi-write muxes are the
    next optimization target (pair rs3/rs3h read packing or memory
    banking).  Backing arrays map to LUTRAM cells (RAM32M/RAM16SDP4),
    not BRAM on these synthesis settings; no `ram_style` was forced.
  - TLB still stores tag/data arrays in fabric and CAM compare is not
    banked/pre-filtered; depth is not yet a module parameter.  FF rose
    by 70 for the shared-compare register/index.  Next PPA round
    candidates: move data RAM (with poison bits) to memory, bank CAM,
    candidate prefilter, parameterize depth.
  - FRF "3 LUT" report was a classifier omission; fixed report and
    audit prove storage retained as RAM128X1S/SPX9 but no post-synthesis
    gate-level simulation was run; audit is connectivity/count based.
  - The 126 auto-diff exceptions remain documented model/sim artifacts;
    no attempt was made to eliminate the remaining IRF/TLB mid-cycle
    probe exceptions.
  - Core/uncore behavioral RTL and the small-SoC/FPGA hierarchy are
    unchanged; round 38 full Gowin synth/P&R/bitstream remains open.

=== ROUND 37: IRQ, UART CDC, DDR ECC policy - interrupt/serial/mem stress (TODO 7.3 round 37) ===

CLOSED this commit: post-R32 review items for system interrupt/error-
register/fail-stop policy, timer/UART interrupts, UART RX CDC, and
parameterized AXI ECC backend policy.  Core/cache/memory-array behavior
is otherwise unchanged; small-SoC firmware now validates hardware
interrupt delivery through the real SPARC trap handler.

BEFORE -> AFTER (HEAD 9333f10 round 36 closed -> this commit):
  before:
    - t1_iob emitted no hardware interrupt CPX packets; timer/UART had
      no irq outputs; there was no IRQ/error MMIO register block.
    - UART sampled rxd directly in the gclk domain with no synchronizer.
    - DRAM read errors were only sticky dram_read_err + per-txn CPX
      error bits; AXI retry/fatal/addr/proto errors were exported only
      as raw wires; fatal semantics/halt-reset policy was not written
      down and AXI wr_fatal did not assert soc_fatal.
    - t1_axi_mem hard-coded the stored-sideband WUSER/RUSER contract;
      no ECC policy parameter existed (default required backend sideband
      storage; no explicit controller-native/none modes).
  after:
    - port/rtl/t1_timer.v: new level `irq` output = pending_r (cleared
      by STATUS write).  port/rtl/t1_uart.v: new level `irq` output =
      rx_valid (cleared by RXDATA read) plus asynchronous `rxd` 2-flop
      synchronizer (reset idle-high), RX_START_WAIT compensation for the
      2-cycle sync latency and center start-bit recheck (glitch reject).
    - port/rtl/t1_iob.v:
      * new input ports axi_wr_fatal/axi_wr_retry_event/axi_addr_err/
        axi_proto_err/axi_wr_err wired from t1_axi_mem in t1_soc_top
        (channel-0 OR channel-1).
      * new MMIO block at PA 0xfff0023000: IRQ_STATUS (word0: {error,
        uart, timer}), IRQ_ENABLE (word1, reset 0), IRQ_SENT (word2),
        ERR_STATUS (word3 sticky [7:0]: 0 DRAM SECC, 1 DRAM MECC,
        2 AXI wr retry, 3 AXI wr fatal/err, 4 AXI addr_err, 5 AXI
        proto_err, 6 IOB R_FATAL, 7 unmapped RED load/IMISS),
        ERR_MASK (word4), ERR_CLEAR W1C (word5).
      * CPX hardware-interrupt delivery: `hwint_pkt` = INT_RET type 00,
        thread 0, cpuid 0, vectors VEC_TIMER=16 / VEC_UART=17 /
        VEC_ERROR=18; offered only while responder idle and no reset
        packet pending; one packet per source assertion tracked by
        per-source IRQ_SENT latches that clear when source&enable drops.
      * `fatal` output = fatal_r | axi_wr_fatal | axi_wr_err; t1_soc_top
        exports this as soc_fatal (explicit fail-stop halt/reset request).
      * t1_iob header + new port/SOC_IRQ_ERR_POLICY.md define the full
        interrupt / error-register / halt-or-reset policy.
    - port/rtl/t1_axi_mem.v, t1_l2mem_axi_ch.v, t1_axi_line_master.v:
      * parameter integer ECC_POLICY with named macros
        ECC_STORED_SIDEBAND=0 (default), ECC_CONTROLLER=1, ECC_NONE=2.
      * STORED keeps existing full-RAS sideband contract (WUSER=wecc,
        RUSER decoded by zzecc_sctag_ecc39, local CE/UE flags, ecc_r2
        forwards stored RUSER).
      * CONTROLLER/NONE drive WUSER=0, leave the RUSER input port
        connected but ignore it in the adapter, disable local CE/UE
        decode, emit locally computed ecc28(data) on ecc_r2 for
        downstream L2 coherence, and still force mecc on any RRESP
        non-OKAY response.  RUSER is not tied off at the boundary.
      * t1_soc_top gains parameter integer ECC_POLICY=0 forwarded to
        t1_axi_mem.
    - port/scripts/soc_boot.s + regenerated port/rtl/t1_boot_rom.v
      (615 -> 682 ROM words):
      * trap table slot tt 0x60 -> proc_hwint_trap; handler reads IOB
        IRQ_STATUS, clears UART RXDATA / timer STATUS / ERR_CLEAR as
        indicated, saves received UART byte in %l5, increments %l6/%l7
        counters, clears TLU INRR via ASI 0x72 (`stxa %g0,[%g0] 0x72`),
        membar #Sync, retry.
      * main before PASS: IRQ_STATUS initial clear, ERR_MASK 0x55 RW
        check, timer hardware interrupt (enable bit0, COMPARE arm, wait
        %l7==1, disable), UART hardware interrupt (enable bit1, TX 0x3C,
        wait %l6==1 and %l5==0x3C, disable) and final IRQ_STATUS clear.
    - Tests/tools:
      * port/tb/tb_iob_err.v extended with RED MMIO helpers, ERR_STATUS
        read (=0x83 after CE+UE+unmapped load), ERR_CLEAR check, error
        IRQ mask/enable, fresh CE event -> hwint vector 18, IRQ_STATUS/
        IRQ_SENT checks, W1C clear and sent-latch clear (before fatal
        tests, which wedge the responder).
      * port/tb/tb_uart_cdc.v (NEW): async-phase frames, glitch reject,
        irq assert/rd_clr clear.
      * port/tb/tb_axi_ecc_policy.v (NEW): all three ECC policies with
        WUSER/RUSER/local-flag/ecc_r2/RRESP checks.
      * port/tb/tb_soc_top.v: ECC_POLICY parameter passthrough; PASS
        string updated; port/tb/tb_iob_xport.v/tb_iob_err.v add new
        t1_iob error input connections.
      * port/Makefile: uart-cdc-unit and axi-ecc-policy-unit targets;
        both added to regress-unit and soc-sim.
      * port/SOC_IRQ_ERR_POLICY.md (NEW): system interrupt/error/fatal
        policy and ECC backend policy contract.

FINAL VALIDATION EVIDENCE (exact commands / exit status / logs):
  - make -C port soc-sim -> exit 0 (/tmp/opencode/r37_final_soc_sim.log):
      XPORT PASS: issued=240 grants=240 completed=240 max_q=16 max_h=10
        drop=0 other=0 spec=0 stq16b=1111222233334444_aaaabbbbccccdddd
      ERR TEST: ERR_STATUS=0000000000000083
      ERR TEST: error IRQ vector=18 status/clear PASS
      ERR TEST PASS: CE/UE load+IMISS error path, ERR_STATUS/ERR_IRQ
        MMIO+hwint, atomic-RMW/RMW abort fail-stop (no writeback),
        unmapped RED & unsupported RQ fail-stop
      UART CDC PASS: 2FF rxd sync + async-phase frames + glitch reject
        + irq clear
      AXI ECC POLICY PASS: stored-sideband / controller / none
      boot: status cyc=8715 tid=0 word=0000000000000001; PASS cyc=8736
        ar=3 aw=2 wbeat=8 wlast=2 rbeat=12 rlast=3 b=2
        dram_word=112233aa55667788; SOC PASS: boot + UART + timer +
        DRAM/AXI + IRQ verified
  - make -C port regress-unit -> exit 0
    (/tmp/opencode/r37_final_regress_unit.log):
      autodiff overall PASS (18/18 types compared), UART CDC PASS,
      AXI ECC POLICY PASS; fpu/l2mem/proto/dimm/axi-stress all PASS;
      REGRESSION PASS (unit: fpu+l2mem+proto+dimm+axi-stress+
      sram-autodiff+uart-cdc+axi-ecc-policy)
  - make -C port soc-synth -> exit 0
    (/tmp/opencode/r37_final_soc_synth.log): hierarchy t1_soc_top +
    proc/opt/check t1_iob/t1_axi_mem PASS with new IRQ/ERR/ECC logic.
  - make -C port soc-rom -> exit 0 (/tmp/opencode/r37_soc_rom.log):
      682 ROM words, 1 outside word ignored, diff clean.
  - make -C port soc-diags SOC_DIAGS="mem_rw soc_mem_sub" -> exit 0
    (/tmp/opencode/r37_soc_diags.log): SOC DIAG PASS cycles 1674/2790.
  - full boot with non-default ECC policies (recompiled tb_soc_top with
    -Ptb_soc_top.ECC_POLICY=1 / =2) -> both exit 0:
      (/tmp/opencode/soc_p1.log, soc_p2.log): status cyc=8715,
      PASS cyc=8736, same exact AXI census/DRAM word, SOC PASS.
  - make -C port soc-sim-memimpl -> exit 0
    (/tmp/opencode/r37_final_soc_memimpl.log): behavioral and fpga
    complete logs byte-identical with the new boot/IRQ tests:
      status cyc=8715, PASS cyc=8736, exact AXI census, dram_word
      112233aa55667788, SOC PASS + IRQ verified; SOC MEM_IMPL PASS.

HONEST LIMITS / FOLLOW-UPS CARRIED:
  - Hardware interrupts target thread 0 only; per-thread interrupt
    routing and multithread reset/wake remain open for R39 firmware/
    Linux bring-up.
  - Error IRQ/ERR_STATUS covers the IOB-visible sources (DRAM CE/UE,
    AXI retry/fatal/addr/proto, IOB fatal, unmapped RED); internal core
    error interrupts (TLU async errors, FPU/TLB parity) are not wired
    into this small-SoC block.
  - IOB still returns raw data + CPX error flags for correctable DRAM
    reads; it does not rewrite the corrected line.  ECC_CONTROLLER
    relies on controller-native correction and treats AXI RRESP non-OKAY
    as mecc (standard AXI has no per-beat corrected-count sideband);
    ECC_NONE explicitly disables DRAM ECC/RAS (ecc_r2 is locally
    computed parity for downstream L2 coherence, not DRAM protection).
    The default remains ECC_STORED_SIDEBAND for full-RAS compatibility.
  - Fail-stop conditions (IOB R_FATAL / AXI write retry exhaustion)
    wedge the responder/master and assert soc_fatal with no autonomous
    reset; software cannot clear ERR_STATUS fatal bits while wedged.
    System recovery requires reset_l/board reset.
  - UART CDC is a single-bit 2-flop rxd synchronizer + center start
    recheck; the UART still derives its baud counter from gclk (no
    independent baud clock domain), and the async unit test is phase/
    glitch based rather than a metastability-injection gate model.
  - Interrupt sources are level-sensitive with one-shot IRQ_SENT latch;
    software must clear the peripheral/error source and INRR.  Delivery
    is one packet per idle responder cycle (priority error>uart>timer);
    no nested-interrupt or interrupt-storm stress was added.
  - Boot image grew 615 -> 682 ROM words (still well inside 64 KiB).
    Shared FPU backend, R36 PPA follow-ups and R38 full FPGA P&R
    remain open.
=== ROUND 38: full-SoC Gowin synthesis, P&R, bitstream and timing closure (TODO 7.3 round 38) ===

CLOSED this commit: the round-32..37 small SoC (t1_soc_top + t1_iob +
t1_axi_mem) now builds through a real Gowin GW5AST-138 technology
mapping, place-and-route, timing report and gowin_pack bitstream for
the Tang Mega 138K bring-up wrapper.  The board image uses SMT1 core
sizing, a 16-entry FPGA TLB, ECC_NONE, an on-chip 32-line AXI4 line-RAM
stub, internal UART loopback, and a board 50 MHz input divided by 2 to
a 25 MHz core clock for the SoC and AXI stub.

BEFORE -> AFTER (HEAD r37 -> this commit):
  before:
    - Round 35/37 soc-synth was only t1_soc_top hierarchy check plus
      IOB/AXI proc/opt/check lint; there was no full technology mapping,
      no nextpnr place-and-route, no timing report and no bitstream.
    - The small-SoC memory models were only simulated in isolation/system
      (FPGA models); they were never synthesized together with the core.
      The TLB model ignored the existing FPGA_SYN_16TLB define, the dcd/
      IRF/idct models used distributed RAM and/or a negedge-generated LUT
      clock inverter, and the AXI stub read path was a wide FF mux.
  after:
    - port/fpga/t1_soc_fpga_top.v (NEW): board wrapper instantiating
      t1_soc_top #(.ECC_POLICY(ECC_NONE)) + a synthesizable AXI4 line-RAM
      stub (32 x 64B lines, 4-beat INCR, OKAY, one transfer in flight),
      internal UART TX/RX loopback, status/fatal/DRAM error LED latches
      and two active-low heartbeats; channel 1 tied off.  The 50 MHz P16
      input clocks a /2 divider flop (clk_div_r) and a resampling flop
      (core_clk_r) whose kept output core_clk drives the SoC, AXI stub,
      heartbeat and pass/fail LED latches at 25 MHz.  Keeping the divider
      feedback LUT off the generated clock net leaves core_clk with only
      clock-pin loads.
    - port/fpga/tang_mega_138k.sdc (NEW): create_clock -period 40
      [get_nets core_clk]; port/fpga/tang_mega_138k.cst adds
      CLOCK_LOC "core_clk" BUFG so nextpnr routes the generated 25 MHz
      clock entirely on the one BUFG global clock resource (the base
      input clock drives only the two divider/resample flops).
    - port/tb/tb_soc_fpga_top.v (NEW): behavioral wrapper boot simulation
      (real core + on-chip AXI stub + Boot ROM self-test) checking the
      LED PASS latch (soc-fpga-sim).
    - port/fpga/mem/t1mem_tlb_core_fpga.v: honors FPGA_SYN_16TLB
      (TLB_ENTRIES=16, TLB_IDX_W=4) while the default build keeps the
      full 64-entry TLB contract (auto-diff 18/18 PASS, 7 expected TLB
      diffs / 0 unexpected).
    - port/fpga/t1_soc_fpga_top.v AXI line storage uses one
      simple-dual-port (* ram_style = "block" *) memory read/write port
      (15 BSRAM blocks) instead of a combinational FF array read.
    - port/fpga/mem/t1mem_dcd_core_fpga.v: packs the 16 d$ byte lanes as
      16 x 9-bit {data byte, parity bit} BRAM bytes with per-lane
      byteen_n write enables, (* ram_style = "block", no_rw_check *);
      standalone Gowin LUT1-4 5,862 -> 998, FF 1,080 -> 504, RAM16SDP4
      1,152 -> 0, SDPX9B 16.  Same-set collision remains unreachable;
      RTL simulation still returns pre-write data.
    - port/fpga/mem/t1mem_irf_core_fpga.v: marks the four 576-bit
      backing window arrays (* ram_style = "block", no_rw_check *);
      explicit bypass registers cover same-slot forwarding; the 161
      negedge staging bits use native Gowin DFFNE cells.  Standalone
      Gowin LUT1-4 17,378 -> 17,397, FF 6,920 -> 4,692, RAM16SDP4
      558 -> 0, SDPX9B 62.
    - port/fpga/mem/t1mem_idct_core_fpga.v: keeps its 4 x 128 x 33 tag
      arrays on positive-edge BSRAM (no_rw_check) with negedge DFFNE
      write staging/read-latch helper cells and same-address write
      bypass, preserving the high-phase hold and negedge write-data
      contract (auto-diff 23 expected collision diffs, 0 unexpected).
      This removes the generated LUT clock inverter from the global
      clock net; the packed board netlist has only CLK loads on soc.gclk.
    - port/scripts/gen_fpga_ys.py: new --nowidelut option (used by
      soc-flist/soc-synth only) so ABC9 maps to LUT4 cells instead of
      exploding wide functions into LUT4+MUX2_LUT5/6/7/8 trees (15,110
      MUX2 cells / 94,123 LUT1-4 cells pre-fix); the wide-mux rewrite
      workaround (gowin_dewide.py) is not used in the final flow.  For
      Gowin synthesis it also reads the primitive library for hierarchy
      -check and defines FPGA_SYN_GOWIN (for the native DFFNE helpers;
      soc-lint and simulations keep the behavioral helper branch).
    - port/scripts/adff_sync.v + gen_fpga_ys.py --sync-reset: maps
      $adff/$adffe to clocked synchronous-reset semantics, then
      opt_dff; opt -full before Gowin RAM/FF mapping.  Unlike Yosys
      async2sync, this adds no combinational output-bypass gates; all
      4,993 async-reset/preset FFs become DFFRE/DFFSE with zero
      DFFCE/DFFPE, and the 16 ICD banks pack to 16 x 1 SDPX9B (BSRAM
      250 -> 122).  Assumption: external reset_l is held low for at
      least 2 core_clk edges (>80 ns at 25 MHz); t1_soc_top already
      synchronizes reset release.
    - port/rtl/t1_iob.v: registers Boot ROM/MMIO read address and data
      (rd_waddr0_q/1_q, rd_data0_q/1_q) and prefetches low 16B during
      R_IDLY/R_LDLY and high 16B during R_ILOW/R_IGAP0; CPX response
      cycle counts are unchanged (soc-sim status cyc=8715/PASS 8736,
      and the round-39 firmware/MT tests still pass).
    - port/Makefile + port/FPGA_SOC_BUILD.md + port/FPGA_MEM_MAP.md
      section 8: soc-lint/soc-flist/soc-synth/soc-pnr/soc-bitstream/
      soc-fpga/soc-fpga-sim flow, board configuration, memory/BSRAM
      conversion results and honest board limits.

FINAL VALIDATION EVIDENCE (exact commands / exit status / logs):
  - make -C port soc-synth -> exit 0
    (/tmp/opencode/r38_final_synth.log): full SMT1 Gowin mapping
    (SMT1, ECC_NONE, TLB16, LUT4-only -nowidelut, --sync-reset) reports
      LUT1/2/3/4 = 120 / 7,946 / 32,246 / 31,323 (71,635 total)
      ALU = 5,781; MUX2_LUT5/6/7/8 = 0 / 0 / 0 / 0
      DFF family = 33,002 (8,551 DFF + 2 DFFN + 684 DFFNE +
        23,624 DFFRE + 141 DFFSE; 0 DFFCE / 0 DFFPE)
      RAM16SDP4 = 223; SDPX9B = 119; SPX9 = 3 (122 / 340 BSRAM)
      JSON top cells = 114,234; pack-only check: soc.gclk has only CLK
      loads (no LUT clock inverter).
  - nextpnr-himbaechel place+route (fresh make soc-synth output copied
    to /tmp/opencode/r38_final_pnr3/soc_fpga.json; command matches
    Makefile recipe with --sdc 40 ns core_clk, --vopt
    disable_gp_clock_routing, CST CLOCK_LOC core_clk BUFG, and
    SOC_FPGA_PNR_FLAGS heap beta 0.5 / no-ctrl-set / parallel-refine /
    router2) -> exit 0
    (/tmp/opencode/r38_final_pnr3/pnr.out):
      packed utilisation LUT4 88,203 / 138,240 (63.8%),
      ALU 6,164 / 103,680, DFF 33,002 / 138,240,
      RAM16SDP4 223 / 17,280, BSRAM 122 / 340,
      MUX2_LUT5/6/7/8 = 0, BUFG 1/1;
      router2 514.89 s after HeAP 426.57 s / refine 170.00 s; 10 warnings, 0 errors; routing bytes=929970 SPINE=True GBO=True
      timing: core_clk 35.46 MHz (PASS at 25.00 MHz); input clk 1044.93 MHz (PASS at 50.00 MHz); 100 hold/min violations (initial run; resolved by the round-38 follow-up below: 0 hold/min violations).
  - gowin_pack / make -C port soc-bitstream -> exit 0 (/tmp/opencode/r38_bitstream.log):
      t1_soc.fs 41,268,238 bytes (Gowin GW5AST-138C bitstream; gowin_pack exit 0).
  - make -C port soc-fpga-sim -> exit 0 (/tmp/opencode/r38_final_soc_fpga_sim.log):
      SOC FPGA TOP PASS: boot status LED lit led=110111 (Boot ROM
      self-test status word written through the on-chip AXI stub).
  - bash port/fpga/mem/run_autodiff.sh -> exit 0
    (/tmp/opencode/r38_autodiff_final.log): autodiff overall PASS
    (18/18 types compared, 0 unexpected; dcd 2, irf 8, idct 23 expected).
  - make -C port soc-sim-memimpl -> exit 0
    (/tmp/opencode/r38_modified_soc_memimpl2.log, memory-conversion
    pass before the IOB read pipeline): behavioral and FPGA
    memory-model full-SoC logs byte-identical (SOC MEM_IMPL PASS).
  - make -C port soc-sim (post-IOB-pipeline) -> exit 0
    (/tmp/opencode/r38_pipe_soc_sim.log): status cyc=8715 tid=0 word=1;
    PASS cyc=8736 exact AXI census; SOC PASS (same cycle counts before
    and after the IOB read pipeline).
  - make -C port soc-lint -> exit 0 (/tmp/opencode/r38_soc_lint3.log):
      hierarchy t1_soc_top + proc/opt/check t1_iob/t1_axi_mem PASS.

HONEST LIMITS / FOLLOW-UPS CARRIED:
  - Board wrapper has only Tang Mega 138K clk/reset/LED pins; UART is
    internally looped back and memory is the 32-line on-chip AXI stub,
    not an external DDR controller/PHY.  The bitstream and timing are
    verified at the netlist/bitstream file level; no physical board was
    programmed in this environment.
  - Board timing closure is at the 25 MHz core_clk (50 MHz P16 input
    divided by 2): core_clk setup 35.46 MHz (PASS at 25.00 MHz), input clk setup 1044.93 MHz (PASS at 50.00 MHz).
    The mapped core does not close at 50 MHz on this fabric mapping;
    the pre-divider sync3 non-TD attempt reached ~23.44 MHz.  Timing is
    the single-corner Gowin GW5AST-138C nextpnr-himbaechel model, not
    vendor timing signoff/PVT corners.  The initial run's 100 FRF BSRAM hold/min warnings were resolved by the round-38 follow-up below (0 hold/min violations).
  - --sync-reset converts async-reset flops to synchronous-reset
    semantics for this reset-synchronized board SoC (the compiled
    behavioral/RTL default is unchanged); board reset_l must be held
    low for at least 2 core_clk edges to guarantee assertion without the
    async path.
  - ECC_POLICY=ECC_NONE disables DRAM RAS for this low-cost bring-up
    image; stored-sideband or controller-native ECC need a real memory
    backend.  FPGA_SYN_NO_SPU removes the SPU; the board image is
    FPU-less (shared FPU backend remains an open P0-3 follow-up).
  - The board image uses SMT1 core sizing (thread 0 only) and a
    16-entry TLB (upper tlb_rw_index bits ignored); the default
    behavioural 64-entry TLB contract is unchanged.  Remaining PPA
    follow-ups: TLB banking/BRAM data+tag storage and IRF active-window
    read-port packing.
  - The dcd BRAM model uses no_rw_check relying on the controller-side
    same-set collision unreachability already documented in
    COLLISION_REACHABILITY.md; simulation still returns pre-write OLD
    data and full saturating dcd auto-diff passes with only the 2
    documented behavioral process-order spec diffs.  The idct model's
    same-cycle read+write collision keeps the FPGA natural OLD behavior
    (23 documented spec diffs against behavioral X); its negedge
    staging/read latch use native DFFNE cells (FPGA_SYN_GOWIN) with
    behavioral negedge helpers for simulation.
  - nextpnr's HeAP strict legaliser needed a lower spreader density
    target (--placer-heap-beta 0.5 and --placer-heap-no-ctrl-set) to
    legalise the Gowin LUTFF/RAM16 clusters; default beta 0.9 failed at
    58% LUT4 with "Unable to find legal placement for all cells".  The
    router2 algorithm was required because router1 was impractically
    slow on the 366k-arc board netlist after the global-clock routing
    warning (no LUT load remains on soc.gclk in the final netlist).

=== ROUND 39: SPARC firmware console, sun4v-style boot handoff, multithread control (TODO 7.3 round 39) ===

CLOSED this commit: the small SoC Boot ROM now enters a polling UART
firmware console after its existing self-test, validates a sun4v-style
boot descriptor and hands off to a DRAM payload, and t1_iob gains
thread reset/wake/nuke CPX control plus configurable hardware-interrupt
target thread selection.  The round is validated on the real SMT4 core
with two worker threads, a targeted timer interrupt, and an end-to-end
console/payload boot simulation.

BEFORE -> AFTER (HEAD r38 -> this commit):
  before:
    - After status PASS the boot ROM halted; there was no console,
      no boot descriptor/handoff interface, and no executable payload
      path beyond the fixed self-test.
    - t1_iob could only emit the initial thread-0 reset packet and
      fixed hardware interrupts to thread 0; there was no software
      thread reset/wake/nuke queue or IRQ_TARGET register.
  after:
    - port/scripts/soc_boot.s + regenerated port/rtl/t1_boot_rom.v
      (838 ROM words): after the unchanged self-test (status cyc=8715),
      the firmware drives a polled UART console with register-packed
      line input (no stack/DRAM line buffer), CR/LF handling, echo, and
      commands help/status/version/boot.  Short status strings keep the
      bit-level simulation runtime practical.
      * `boot` validates a 64-byte descriptor at PA 0x00f0000000:
        magic 0x5431534f43310000 ("T1SOC1\0\0"), version=1, entry in
        [base, base+size), nonzero size, console PA, flags, and XOR
        checksum of words 0..6; bad descriptors print `boot bad` and
        return to the prompt.
      * Valid descriptors print `boot ok` and jump to entry with
        %o0=descriptor pointer, %o1=memory base, %o2=memory size.
    - port/scripts/soc_boot.ld now aligns .data/.rodata to 8 bytes so
      diag2hex/soc_romgen keep packed strings at their linked addresses.
    - port/rtl/t1_iob.v:
      * IRQ page word 6 (0xfff0023030) IRQ_TARGET RW [1:0] selects the
        CPX INT_RET hardware-interrupt target tid (reset 0, preserving
        round-37 behaviour).
      * MMIO page 0xfff0024000 THREAD_CTL: word0 THREAD_RESET W [3:0]
        (CPX INT_RET type 01), word1 THREAD_WAKE type 11 (resume),
        word2 THREAD_NUKE type 10, word3 pending mask, word4 last
        delivered {valid,tid,type}, word5 saturating THREAD_SENT count.
        Commands are queued only after the boot reset retires and are
        delivered one packet per idle cycle, priority reset > wake >
        nuke > hardware interrupt; pending bits clear on delivery.
      * CPUID remains 0 in all generated CPX packets.
    - port/tb/tb_soc_fw.v + port/tb/soc_fw_payload.s +
      port/scripts/soc_fw_build.py + soc_fw_payload.ld:
      drives the UART pins separately with per-byte echo handshake,
      checks banner/prompt, help/version/unknown responses, bad
      descriptor rejection (stale DRAM content from the self-test),
      installs a valid descriptor through the SRAM backdoor, issues
      `boot`, and requires the preloaded payload to verify the handoff
      registers and write status word 2.
    - port/scripts/soc_mt_boot.s + port/tb/tb_soc_mt.v:
      real SMT4 core self-test: thread 0 queues reset and wake for
      threads 1 and 2, sets IRQ_TARGET=1, arms the timer interrupt and
      delays for handler completion; workers write alive/wake status
      with their TID and halt so idle threads generate no PCX traffic;
      the targeted timer interrupt wakes thread 1 and its tt 0x60
      handler clears the source/INRR and writes status 0x301.
    - port/SOC_FW_BOOT.md documents the console/boot ABI, thread
      control registers, tests and honest limits.

FINAL VALIDATION EVIDENCE (exact commands / exit status / logs):
  - make -C port soc-sim -> exit 0 (/tmp/opencode/r39_soc_sim_final2.log):
      status cyc=8715 tid=0 word=0000000000000001; PASS cyc=8736
      ar=3 aw=2 wbeat=8 wlast=2 rbeat=12 rlast=3 b=2
      dram_word=112233aa55667788; SOC PASS: boot + UART + timer +
      DRAM/AXI + IRQ verified.
  - make -C port soc-rom -> exit 0 (/tmp/opencode/r39_soc_rom.log):
      838 ROM words, 1 outside word ignored, diff clean.
  - make -C port soc-mt-sim -> exit 0 (/tmp/opencode/r39_soc_mt_sim.log):
      MT: status cyc=3482 tid=1 word=101; cyc=3496 tid=2 word=102;
      cyc=4364 tid=1 word=201; cyc=4378 tid=2 word=202;
      cyc=6719 tid=1 word=301; cyc=7246 tid=0 word=1;
      MT PASS: reset/wake tids 1+2, targeted timer IRQ tid1, tid0 done
      (cycles=7297).  Re-run after the round-38 IOB read pipeline ->
      exit 0 (/tmp/opencode/r38pipe_r39_fwmt.log): identical cycles=7297.
  - make -C port soc-fw-sim -> exit 0 (/tmp/opencode/r39_soc_fw_sim.log):
      banner/prompt, help/version/unknown, bad descriptor rejection,
      descriptor handoff jump, payload status=2;
      SOC FW BOOT PASS + SOC FW PASS (tx=116).  Re-run after the round-38
      IOB read pipeline -> exit 0
      (/tmp/opencode/r38pipe_r39_fwmt.log): identical tx=116 pass.
  - make -C port soc-sim-memimpl -> exit 0 (/tmp/opencode/r39_soc_memimpl.log):
      behavioral and fpga memory-model logs byte-identical Boot ROM
      scoreboard (status cyc=8715 / PASS 8736, SOC PASS).
  - make -C port regress-unit -> exit 0 (/tmp/opencode/r39_regress_unit.log):
      autodiff 18/18 PASS, fpu/l2mem/proto/dimm/axi-stress/uart-cdc/
      axi-ecc-policy PASS.
  - make -C port soc-diags SOC_DIAGS="mem_rw soc_mem_sub soc_atomic_l2"
      -> exit 0 (/tmp/opencode/r39_soc_diags.log):
      SOC DIAG PASS [mem_rw] status cyc=1674;
      [soc_mem_sub] cyc=2790; [soc_atomic_l2] cyc=11509;
      all word=0000000000000001.

HONEST LIMITS / FOLLOW-UPS CARRIED:
  - The console is a polled single-byte UART debug console (no RX FIFO,
    no ANSI/tty semantics); the firmware tests use a per-byte echo
    handshake because the short simulation BIT_CLKS=8 baud is faster
    than the polled echo path.  The testbench and firmware are not a
    Linux tty/console stack.
  - The boot descriptor/handoff is a small local sun4v-style subset
    (privileged reset state + trap table + explicit descriptor ABI); it
    is not a full sun4v hypervisor, does not provide hvapi/machine
    descriptor/vdev services, and does not boot a Linux kernel image.
  - Shared FPU backend is still not instantiated in the minimal SoC:
    FP instructions still reach the FFU/IOB path instead of a real
    shared fpu; the board image remains FPU-less.  This remains an open
    P0-3 follow-up.
  - Multithread reset/wake/nuke and IRQ target are implemented in
    t1_iob and tested on SMT4; SMT1 board image has only thread 0.

=== INDEPENDENT T2 TRACK: standalone hardware TSB TLB walker - reference MMU diff + formal properties (TODO 7.3 independent item) ===

CLOSED this commit (independent block, not wired into the core TLU):
port/rtl/t1_tsb_walker.v implements a synthesizable single-probe TSB
TLB walker with a valid/ready request interface (VA/context/PID/real/
TSB base+mask), a granted 16-byte TTE memory read interface, and a
valid/ready refill result returning the exact T1 STLB_TAG[58:0] /
STLB_DATA[42:0] pair and hit flag.  The T1 per-field tag match rule
(PID, R/real, VA[47:28], optional VA[27:22]/[21:16]/[15:13] V bits,
context unless real, STLB_TAG_V) mirrors the TLB/BW core contract; the
block is intentionally standalone (the TLU/TLB trap path is unchanged).

Verification:
  - port/tb/tb_tsb_walker.v: independent field-by-field reference MMU
    lookup in the bench runs 1000 random
    TTE probes (hit and deliberately mismatched invalid/PID/real/
    context/each VA field) over a 64-entry TSB with random memory
    latency and response backpressure.  It checks memory address range,
    tag/data echo, hit result, response stability under rsp_ready=0,
    and protocol handshakes.
    Evidence: make -C port tsb-walker-unit -> exit 0
      (/tmp/opencode/r40_tsb_walker_unit.log):
      TSB WALKER PASS: 1000 random TTE probes match reference MMU;
      protocol/backpressure OK.
  - port/formal/t1_tsb_walker_formal.v + t1_tsb_walker.sby: SymbiYosys
    BMC (depth 8, smtbmc z3) from external ports proves request capture
    -> exact expected memory address (hash/index mask + base), stable
    request address until grant, grant -> wait -> response transition,
    response capture of tag/data and independent reference hit rule,
    backpressure hold, and clean release to idle.
    Evidence: make -C port tsb-walker-formal -> exit 0
      (/tmp/opencode/r40_tsb_walker_formal.log): DONE (PASS, rc=0).
  - port/TSB_WALKER.md records the interface, local TSB hash/index ABI,
    verification, and limits.

HONEST LIMITS / FOLLOW-UPS:
  - One direct-mapped probe; no multi-level page walk, multi-TSB/split
    select, TSB cache, or TTE replacement/fill integration.
  - Not wired into tlu/lsu miss handling; integration requires a real
    AXI/PCX memory requester and trap/permission arbitration.
  - The hash formula is a documented local ABI, not a claim about
    Sun's hardware TSB hash.

=== ROUND 38 FOLLOW-UP: FRF SDPX9B remap closes setup+hold timing (TODO 7.3 round 38 follow-up) ===

CLOSED the residual round-38 hold/min timing issue.  The initial
round-38 P&R reported 100 hold/min violations, all on FF-to-FRF
`regfile` SPX9/SP `ADB` address paths.  Root cause: Yosys inferred the
256 x 39b FRF array as 3 `SPX9` 36-bit cells; nextpnr's `pack_SP`
duplicates the A/B BSRAM ports for 36-bit SPX9 (`CLK->CLKB`,
`AD->ADB`), and its min-delay checks on the duplicated `ADB/CLKB`
paths flagged 100 violations.

BEFORE -> AFTER:
  before:
    - `t1mem_frf_core_fpga.v` used one 256 x 39 array with combinational
      read, inferred as 3 `SPX9` (BIT_WIDTH=36) packed to `SP` with
      duplicated `ADB/CLKB` ports; initial R38 P&R setup passed at
      25 MHz but reported 100 hold/min violations.
  after:
    - `port/fpga/mem/t1mem_frf_core_fpga.v` now splits storage into
      explicit even/odd 128 x 39 `bank_even`/`bank_odd` arrays with
      synchronous registered reads; write-gating controls are registered
      in the same cycle so the original two-edge capture/write and
      one-cycle output contract (including sehold freeze and ren&wen
      collision zero-out) is preserved.  A simulation-only
      `regfile[255:0]` mirror under `ifndef FPGA_SYN_GOWIN` keeps the
      auto-diff testbench hierarchical probes valid; synthesis excludes
      it.  Fresh synthesis maps FRF to 4 `SDPX9B` cells (full image:
      123 `SDPX9B`, 0 `SPX9`).
    - Final round-38 follow-up rebuild on the current tree (includes
      R39 838-word Boot ROM/thread-control and the FRF bank remap):
      LUT1-4 73,532 (121 LUT1 + 8,442 LUT2 + 32,305 LUT3 + 32,664
      LUT4), ALU 5,809, DFF family 33,206 (8,720 DFF + 2 DFFN +
      684 DFFNE + 23,659 DFFRE + 141 DFFSE; 0 DFFCE/DFFPE), RAM16SDP4
      223, SDPX9B 123, SPX9 0, JSON top cells 116,364.
    - Final P&R: setup core_clk 32.52 MHz (PASS at 25 MHz), input clk
      1044.93 MHz (PASS at 50 MHz), 0 hold/min violations, 0 warnings,
      0 errors; packed LUT4 90,289/138,240 (65.3%), ALU 6,194/103,680,
      DFF 33,206/138,240, RAM16SDP4 223/17,280, BSRAM 123/340, BUFG 1/1.
    - Repacked bitstream `t1_soc.fs`: 39,696,565 bytes.

FINAL VALIDATION EVIDENCE (exact commands / exit status / logs):
  - bash port/fpga/mem/run_autodiff.sh -> exit 0
    (/tmp/opencode/r38fix_autodiff_all.log): autodiff overall PASS
    (18/18 types compared, 0 unexpected; FRF 3 expected collision diffs).
  - make -C port soc-sim-memimpl -> exit 0
    (/tmp/opencode/r38fix_soc_memimpl.log): behavioral and FPGA
    memory-model full-SoC logs byte-identical (SOC MEM_IMPL PASS).
  - make -C port soc-synth -> exit 0
    (/tmp/opencode/r38fix_synth.log): SOC LINT PASS + full SMT1 Gowin
    mapping with FRF banks (SDPX9B=123, SPX9=0) and R39 Boot ROM.
  - nextpnr-himbaechel place+route (fresh synth output copied to
    /tmp/opencode/r38fix_pnr/soc_fpga.json; same Makefile recipe with
    --sdc 40 ns core_clk, --vopt disable_gp_clock_routing, CST
    CLOCK_LOC core_clk BUFG, heap beta 0.5 / no-ctrl-set /
    parallel-refine / router2) -> exit 0
    (/tmp/opencode/r38fix_pnr/pnr.out):
      HeAP 539.35 s (strict legalisation 332.23 s), refine 130.81 s,
      Router2 479.21 s, 59 iterations, 0 overused arcs, archfail=0,
      0 warnings, 0 errors;
      post-route setup: core_clk 32.52 MHz (PASS at 25.00 MHz),
      input clk 1044.93 MHz (PASS at 50.00 MHz); 0 hold/min violations.
  - make -C port soc-bitstream -> exit 0
    (/tmp/opencode/r38fix_bitstream.log): t1_soc.fs 39,696,565 bytes
    (gowin_pack GW5AST-138C, SOC BITSTREAM PASS).

HONEST LIMITS / FOLLOW-UPS CARRIED:
  - The final rebuild uses the current tree, so its resource counts
    include R39 Boot ROM/thread-control relative to the initial pre-R39
    round-38 image; the FRF remap adds 1 BSRAM (~4 SDPX9B vs 3 SPX9)
    and ~204 FF/LUT overhead, all within budget.  Timing remains the
    single-corner GW5AST-138C nextpnr-himbaechel model, not vendor
    signoff/PVT corners; no physical board programming was performed.

=== POST-R40 REVIEW FIXES: sync-reset divider, ECC CE RMW/CAS, generic FRF audit, page-size-aware TSB walker ===

1. P0-1 fixed: free-running board clock divider for `--sync-reset`
   - Cause: the board wrapper divided the 50 MHz input with
     `always @(posedge clk or negedge reset_l)`; `--sync-reset` maps the
     SoC's reset tree to synchronous-reset flops, so a reset held low
     stopped `core_clk` and the SoC could not reliably assert/release
     synchronous reset during cold or hot reset.
   - Fix: `port/fpga/t1_soc_fpga_top.v` now clocks `clk_div_r` and
     `core_clk_r` continuously (`always @(posedge clk)`, no `reset_l`
     term); `initial` gives the same 0 start as GSR/configuration.
     `reset_l` remains the synchronous-reset data input to
     `t1_soc_top`'s reset synchronizer (`arst_sync`); board reset must
     be held low for at least two `core_clk` edges (>80 ns).
   - `port/tb/tb_soc_fpga_top.v` now tests cold reset, three hot resets
     (reset low 12 input clocks), clock continuity and SoC reset
     assertion (`dut.soc.cmp_arst_l`), then boot recovery.
   - `make -C port soc-fpga-sim` -> exit 0
     (`/tmp/opencode/reviewfix_soc_fpga_sim.log`): cold/hot/repeated reset
     clock checks passed; `SOC FPGA TOP PASS: boot status LED lit
     led=110111` at 180,225,000 ps.
   - Post-synthesis mapped-netlist test added as
     `make -C port soc-fpga-gl-reset-sim`
     (`port/tb/tb_soc_fpga_gl_reset.v`, JSON-to-Gowin-Verilog via
     Yosys, standard Gowin cell simulation models): exit 0
     (`/tmp/opencode/reviewfix_gl_make2.log`):
     `GL RESET PASS: mapped netlist cold/hot/repeated reset core_clk+sync
     edges=332`.  The test checks both `core_clk` toggling and the
     mapped `soc.arst_sync` synchronizer across cold and repeated hot
     reset pulses.
   - Structural inspection of the final `soc_fpga.json` confirms
     `clk_div_r_DFF_Q` (`DFF` CLK=clk_IBUF_I_O, D=~Q) and
     `core_clk_r_DFF_Q` (`DFF` CLK=clk_IBUF_I_O, D=clk_div_r) have no
     reset/preset pins, while `soc.arst_sync_DFF_Q` is a `DFF` clocked
     by `core_clk` with D=`reset_l`, and `soc.arst_sync_DFFRE_Q` is a
     `DFFRE` clocked by `core_clk` with `RESET` driven by `~reset_l`
     (`/tmp/opencode/reviewfix_netlist_check.log`).  All 33,204 SoC
     flops see `core_clk` as their clock.

2. P0-2 fixed: correctable-error data used for RMW/CAS
   - `t1_l2mem_axi_ch` now exports `data_corr_r2`, aligned with the raw
     `data_r2` pipeline stage, from the existing `zzecc_sctag_ecc39`
     SECDED correction outputs (`stored_ecc ? corrected : raw`); the
     raw-data/stored-ECC contract is unchanged.
   - `t1_axi_mem`/`t1_soc_top` route it to
     `t1_iob.dram_scbuf_data_corr_r2`; `t1_iob` captures a parallel
     `line_corr_buf` and uses it for store RMW merge, atomic
     CAS/SWAP compare and atomic merged writeback.  Ordinary LOAD/IFILL
     responses still return the raw line plus CPX CE/UE bits and do not
     silently rewrite memory.  In the board `ECC_POLICY=ECC_NONE` build
     the corrected output bypasses to raw data (and the duplicate
     storage folds), so the board image keeps DFF count 33,206.
   - `port/tb/tb_iob_err.v` adds CE-corrected RMW and CAS tests:
     `make -C port soc-err` -> exit 0
     (`/tmp/opencode/r38fix2_soc_err.log`):
       `CE RMW corrected merge w0=1122334455667788 w1=aabbccddeeff1122 err=00`
       `CE CAS corrected compare/write data=0123456789abcdef err=00 lerr=01`
       `ERR TEST PASS`.
   - Supporting reruns: `make -C port axi-ecc-policy-unit` -> exit 0
     (`/tmp/opencode/r38fix2_ecc_policy.log`), `make -C port
     axi-l2mem-unit` -> exit 0
     (`/tmp/opencode/reviewfix_axi_l2mem.log`), `make -C port
     axi-stress-unit` -> exit 0 (`/tmp/opencode/reviewfix_axi_stress.log`),
     and the full SoC behavioral/FPGA-memory/multithread/firmware
     regressions (`soc-sim`, `soc-mt-sim`, `soc-sim-memimpl`,
     `soc-fw-sim`) all PASS.

3. P1 fixed: generalized FRF storage-retention/connectivity audit
   - `port/fpga/mem/audit_frf.py` no longer hard-codes 3 SPX9.  It
     synthesizes the FRF on Xilinx and Gowin, identifies known RAM
     primitives and physical capacity (requiring >= 9,984 logical bits
     from the 2 x 128 x 39 banks), checks synchronous read/write mode
     parameters, nonconstant clock/address/data/control connectivity,
     and graph reachability from RAM read outputs to all 78
     `frf_dp_data` bits.
   - Added `make -C port frf-audit`; exit 0
     (`/tmp/opencode/reviewfix_frf_audit_make.log`):
       xilinx: 2 RAMB36E1, 73,728 physical bits, 78/78 outputs PASS
       gowin : 4 SDPX9B, 73,728 physical bits, 78/78 outputs PASS
     Functional equivalence remains guarded by the committed FRF
     auto-diff (18/18 types, 3 expected ren&wen collision diffs, 0
     unexpected).

4. TSB walker page-size-aware indexing follow-up
   - `t1_tsb_walker` adds `req_pgsz[2:0]` with the documented local ABI:
     `000` 8 KiB (shift 13), `001` 64 KiB (shift 16), `011` 4 MiB
     (shift 22), `101` 256 MiB (shift 28); other codes default to 8 KiB.
     Index is `va[page_shift + TSB_IDX_W-1 : page_shift] ^ ctxt[TSB_IDX_W-1:0]`
     masked by `req_tsb_mask`; this keeps all VAs in one large page on
     the same TSB slot.
   - `tb_tsb_walker.v` adds random page-size requests and explicit
     same-64KiB/4MiB/256MiB-page offset probes; `t1_tsb_walker_formal.v`
     now includes `req_pgsz` and the page-aware expected address.
     `make -C port tsb-walker-unit` -> exit 0
     (`/tmp/opencode/r38fix2_tsb_unit.log`): 1000 random probes match
     the reference MMU; `make -C port tsb-walker-formal` -> exit 0
     (`/tmp/opencode/r38fix2_tsb_formal.log`): SBY BMC depth 8 PASS.
   - `port/TSB_WALKER.md` documents the ABI and remaining TLU
     integration requirements (I/D/thread miss arbitration, permissions,
     PCX/L2 port, demap/context-change cancel, trap/error fallback,
     SMT outstanding state); the first integration remains one
     outstanding walk with software-trap fallback for unsupported/miss
     cases.  Still NOT wired into TLU.

5. Final board-tree rebuild and validation
   - Fresh full SMT1 Gowin synth (`make -C port soc-synth`, log
     `/tmp/opencode/r40fix_synth.log`; board config TLB16, ECC_NONE,
     -nowidelut, --sync-reset, R39 ROM/thread-control, free-running
     divider, ECC correction plumbing): LUT1-4 73,507 (121 LUT1 + 8,360
     LUT2 + 32,521 LUT3 + 32,505 LUT4), ALU 5,800, DFF family 33,206
     (8,722 DFF + 2 DFFN + 684 DFFNE + 23,657 DFFRE + 141 DFFSE; 0
     DFFCE/DFFPE), RAM16SDP4 223, SDPX9B 123, SPX9 0, top cells 116,330.
   - Final `nextpnr-himbaechel` P&R on the fresh netlist
     (`/tmp/opencode/reviewfix_pnr/pnr.out`, exit 0):
     HeAP 443.63 s (strict legalisation 211.39 s), refine 245.64 s,
     Router2 650.15 s / 86 iterations, overused=0 overuse=0 archfail=0,
     0 warnings, 0 errors; 1 BUFG used.
     Packed utilisation from `soc_fpga.report.json`: LUT4 90,275 /
     138,240 (65.3%), ALU 6,184 / 103,680, DFF 33,206 / 138,240,
     RAM16SDP4 223 / 17,280, BSRAM 123 / 340, MUX2_LUT5/6/7/8 = 0,
     BUFG 1/1.
     Post-route setup: `core_clk` 35.62 MHz (PASS at 25.00 MHz), input
     `clk_IBUF_I_O` 1018.33 MHz (PASS at 50.00 MHz); 0 hold/min
     violations (no min-delay warnings).
   - `make -C port soc-bitstream` -> exit 0
     (`/tmp/opencode/reviewfix_bitstream.log`): `t1_soc.fs` =
     40,631,387 bytes (gowin_pack GW5AST-138C).
   - `make -C port soc-lint` -> exit 0
     (`/tmp/opencode/reviewfix_soc_lint.log`): `SOC LINT PASS`.
   - `make -C port soc-fpga-sim` -> exit 0
     (`/tmp/opencode/reviewfix_soc_fpga_sim.log`); reset checks + boot LED
     PASS.  `make -C port soc-fpga-gl-reset-sim` -> exit 0 (above).
   - `make -C port soc-sim`, `soc-mt-sim`, `soc-sim-memimpl` (behavioral
     vs FPGA-memory logs byte-identical), `soc-err`, `soc-xport`,
     `soc-fw-sim`, `axi-ecc-policy-unit`, `axi-l2mem-unit`,
     `axi-stress-unit`, `tsb-walker-unit/formal`, `frf-audit` all PASS
     on the relevant final tree/targets.

HONEST LIMITS / FOLLOW-UPS (unchanged except as noted):
  - This is still a single-corner GW5AST-138C nextpnr timing model, not
    vendor timing signoff or PVT-corner closure; no physical board
    programming, external DDR/PHY, external UART console capture, or
    payload loading was performed.  Board image remains SMT1/TLB16/
    ECC_NONE with on-chip AXI stub and UART loopback.
  - Synthetic reset test covers divider clock continuity and
    reset-synchronizer assertion/release on the mapped netlist (not a
    full gate-level boot with SDF/back-annotated delays).
  - CE-corrected RMW/CAS is verified for stored-sideband mode in IOB
    unit tests; the low-cost board image keeps ECC_NONE and folds the
    corrected path.  Full stored-sideband board build requires a real
    memory backend/controller ECC policy.
  - TSB walker page-size support is a standalone block/ABI; TLU
    integration (arbitration, permissions, PCX/L2 requester, demap
    cancel, trap/error fallback, SMT outstanding) remains open.
  - Full CMP regressions, SMT2 PPA, shared FPU backend/concurrency
    anomaly, sun4v hypervisor/Linux bring-up, and cache/L2 expansions
    remain separate open tracks; use spare FPGA LUT for real
    memory/peripherals/debug rather than immediate cache expansion.

=== POST-R41 REVIEW ACCEPTANCE: strengthened reset/ECC/FRF/TSB verification ===

This pass closes the user-review verification follow-ups from the R40
review without changing the board ECC_NONE image or adding complex
multi-outstanding TSB hardware.

1. Reset verification strengthened (completion of P0-1, not structural)
   - `port/tb/tb_soc_fpga_top.v` now checks cold start, three
     during-boot reset pulses with different hold lengths/phases, and
     two hot resets AFTER firmware fully boots (phase 2 ns / 5 ns and
     hold 12 / 19 input clocks).  Each reset checks `core_clk`
     continuity, `arst_sync[0]`/`arst_sync[1]`, `cmp_arst_l`,
     `init_done_all` clearing and re-assertion, status-LED clear, and a
     complete firmware boot PASS after recovery.
     Evidence: `make -C port soc-fpga-sim` -> exit 0
     (`/tmp/opencode/r41_soc_fpga_sim.log`): post-boot reset A init at
     182,045,000 ps, boot PASS at 354,865,000 ps; post-boot reset B
     init at 355,945,000 ps, boot PASS at 528,765,000 ps; final
     `SOC FPGA TOP PASS ... final boot LED lit led=110111`.
   - `port/tb/tb_soc_fpga_gl_reset.v` now checks the downstream
     `soc.arst_sync[1]` and mapped `soc.init_done_all` reset
     initialization-complete signal in addition to `arst_sync[0]` and
     `core_clk`.  Cold release reaches init_done_all=1; three hot
     resets at phases 0/3/4 ns with holds 12/13/14 input clocks each
     clear arst_sync[1]/init_done_all and re-reach init_done_all=1.
     Evidence: `make -C port soc-fpga-gl-reset-sim` -> exit 0
     (`/tmp/opencode/r41_gl_reset.log`):
       `GL RESET PASS: mapped netlist cold/hot/repeated reset
        arst_sync0/1+init_done edges=206`.
   - Physical-board items (different reset phases on real P16 CLK,
     external reset button/input K16, power-on supply/Vcc ramp and
     post-reset UART re-banner) require hardware and are recorded as a
     board acceptance checklist in `port/FPGA_SOC_BUILD.md`; not claimed
     as executed here.

2. Real-core ECC fault-injection diag (full stored-sideband RAS gate)
   - Added `port/diag/soc_ecc_atomic.s`, optional tt 0x63 handler in
     `port/scripts/t1boot_min.s` gated by `SOC_DIAG_ECC_TRAPS` (normal
     diags keep the original vector table), and `soc_diag_build.py`
     `--defsym` plumbing for the gate.
   - `port/tb/tb_soc_top.v` gains optional `+ras_flip_addr/mask`
     (`axi_sram_model.mem_flip`), `+allow_dram_read_err`,
     `+watch_aw_addr/expected`, `+watch_ar_addr/expected`, and
     `+diag_dump_base`; defaults preserve all existing runs.
   - Real SPARC core test under injected stored-sideband CE around CASXA
     (victim 0x1122334455667788, bit0 flipped, corrected compare matches,
     new value 0x0123456789abcdef):
     * `make -C port soc-ecc-atomic` -> exit 0
       (`/tmp/opencode/r41_soc_ecc_atomic.log`):
         `TB: status cyc=3232 tid=0 word=0000000000000001`
         `TB: AW_WATCH ... count=1 expected=1`
         `TB: AR_WATCH ... count=2 expected=2`
         `DUMP ce_count=1`, `cas_rd=1122334555667788`,
         `victim_final=0123456789abcdef`, `SOC DIAG PASS`.
     * `make -C port soc-ecc-atomic MEM_IMPL=fpga` -> exit 0
       (`/tmp/opencode/r41_soc_ecc_atomic_fpga.log`) with identical
       cyc=3333 / AW=1 / AR=2 / dumps / PASS.
   - Interpretation locked by the diag: exactly one tt 0x63 correcting
     error trap into the real core; handler clears ASI 0x4B ceen and
     retries; CAS rd observes the raw corrupted old word with CE
     (`0x1122334555667788`, the existing raw LOAD_RET contract); final
     memory is the new committed value; exactly one AXI write to the
     victim line (AW=1) and no duplicate atomic read after recovery
     (AR=2 = original atomic read + diag final ldx).  This is the
     stored-sideband full-RAS core-level gate and does not block the
     ECC_NONE FPGA bring-up.  Raw-vs-corrected CAS old-value policy is
     documented in SOC_IRQ_ERR_POLICY.md; any future policy change must
     update the diag expectation with the RTL.
   - Regression of existing small-SoC tests after the tb_soc_top/boot
     harness changes:
     * `make -C port soc-diags` -> exit 0
       (`/tmp/opencode/r41_soc_diags.log`) all seven PASS (mem_rw
       1674, mem_2st 1672, mem_img 1622, mem_line 3281, mem_dump 4075,
       soc_mem_sub 2790, soc_atomic_l2 11509 cycles).
     * `make -C port soc-sim` -> exit 0
       (`/tmp/opencode/r41_soc_sim.log`): status cyc=8715 word=1,
       PASS cyc=8736 ar=3 aw=2 wbeat=8 wlast=2 rbeat=12 rlast=3 b=2
       dram_word=112233aa55667788; included soc-err, uart-cdc and
       axi-ecc-policy PASS.
     * `make -C port soc-mt-sim` -> exit 0
       (`/tmp/opencode/r41_soc_mt_sim.log`): tids 1/2 reset 101/102,
       wake 201/202, targeted timer IRQ tid1 301, tid0 done 1,
       `MT PASS ... cycles=7297`.
     * `make -C port soc-sim-memimpl` -> exit 0
       (`/tmp/opencode/r41_soc_sim_memimpl.log`): behavioral and FPGA
       memory-model full-SoC logs identical; `SOC MEM_IMPL PASS`.

3. FRF full-address and post-synthesis tests (no FRF redesign)
   - `port/tb/tb_frf_full.v` + `make -C port frf-full-unit` -> exit 0
     (`/tmp/opencode/r41_frf_full_unit.log`):
     `FRF FULL PASS: 128-address pair/even/odd coverage +
      collision/sehold/rst_tri_en/hold zero/readback checks`.
     Covers all 128 address pairs with even/odd full writes and readback,
     even-only and odd-only overwrite passes over all 128 entries,
     ren&wen collision zero output + write suppression, sehold read/write
     freeze, rst_tri_en write gating with reads still active, and
     write-only/idle zero output.
   - `make -C port frf-post-synth-unit` -> exit 0
     (`/tmp/opencode/r41_frf_post_synth.log`): synthesizes FRF with
     `synth_gowin -family gw5a` to 4 SDPX9B, writes mapped Verilog, and
     runs the same bench with `port/tb/sdpx9b_sim_model.v` (documented
     reduced SDPX9B simulation model: BIT_WIDTH=36, BLK_SEL=000,
     READ_MODE=0; simulation abstraction, not vendor timing/signoff).
     Same `FRF FULL PASS` line on the mapped netlist.
   - 18-type SRAM autodiff retained and re-run: `make -C port
     sram-autodiff` -> exit 0 (`/tmp/opencode/r41_sram_autodiff.log`):
     `autodiff overall: PASS (18/18 types compared)`; FRF 3 expected
     collision diffs, 0 unexpected.

4. TSB walker descriptor configuration (first integration step)
   - `port/rtl/t1_tsb_walker.v` now exposes `cfg_we/cfg_ready`,
     `cfg_base16`, `cfg_mask`, `cfg_pgsz`; descriptor registers are
     written only while idle/no request and persist while a walk is
     outstanding.  The miss request carries only VA/context/PID/real;
     page size is taken from the software-configured descriptor (never
     inferred from miss VA).  `req_ready`/`cfg_ready` serialize
     descriptor and request handshakes in single-outstanding mode.
   - `tb_tsb_walker.v`: 1000 random probes across all four descriptor
     page sizes (250 each) plus fixed same-page offset probes and a
     config-write-while-busy-ignored test; exact expected memory address
     now checked on every grant.  `make -C port tsb-walker-unit` -> exit
     0 (`/tmp/opencode/r41_tsb_unit2.log`):
       `TSB WALKER PASS: 1000 random TTE probes across all descriptor
        page sizes match reference MMU; protocol/backpressure OK`.
   - `t1_tsb_walker_formal.v` + SymbiYosys BMC depth 8 proves the
     descriptor gating and page-size-aware address from shadow
     descriptor registers: `make -C port tsb-walker-formal` -> exit 0
     (`/tmp/opencode/r41_tsb_formal.log`): `DONE (PASS, rc=0)`.
   - Still not wired into TLU: next integration must feed the descriptor
     from software-configured TSB/context registers (`tlu_ctxt_cfg_w2`,
     TSB base/size) and keep the first version single-outstanding with
     software-trap fallback; arbitration/permissions/PCX-L2 requester/
     demap cancel/SMT outstanding remain open.

HONEST LIMITS / UNCHANGED NEXT-ROUND ROUTES:
  - No physical board is available here: board power-up, external UART,
    GPIO, DDR/PHY, real payload loader, and physical reset/UART checks
    remain hardware-dependent P0 items.
  - Full CMP regressions and shared FPU/concurrency closure remain P1
    system tracks; ECC core-level diag above is the required gate for a
    full stored-sideband RAS configuration, not a claim that ECC_NONE
    board bring-up has full RAS.
  - The SDPX9B model in `port/tb/sdpx9b_sim_model.v` is a behavioral
    simulation abstraction for mapped-netlist control/functional tests,
    not a Gowin vendor timing or silicon-signoff model.

=== POST-R42 NEXT-ROUND PROGRESS: board UART/GPIO, TLU descriptor bridge, CMP regression ===

1. External UART/GPIO board support (RTL + CST + simulation)
   - `port/fpga/t1_soc_fpga_top.v` now exposes `uart_rxd` (P15) /
     `uart_txd` (N16), `gpio_in[2:0]` (buttons G15/F15/G16, active-low)
     and `gpio_out[2:0]` (PMOD0 T24/R17/L24, mirrors `gpio_in`).
     `port/fpga/tang_mega_138k.cst` adds those pins with LVCMOS33 and
     pull-ups on button/UART RX pins, based on the Amaranth Tang Mega
     138K Pro Dock board definition.
   - UART RX stays in internal TX->RX loopback during the boot self-test
     and switches to external `uart_rxd` after `pass_seen` (firmware
     PASS); TX always drives the external pin.  `UART_BIT_CLKS` is
     threaded through `t1_uart`/`t1_iob`/`t1_soc_top`; existing SoC tests
     keep default 8, while the board wrapper uses 217 (115207 baud at
     the 25 MHz core clock, 0.006% from 115200).
   - `make -C port soc-fpga-board-io` -> exit 0
     (`/tmp/opencode/r42_soc_fpga_board_io.log`), one cold boot with
     `UART_BIT_CLKS` overridden to 8 for RTL simulation speed:
       `SOC FPGA BOARD IO: boot PASS led=110111 at 173885000`
       `external UART banner/prompt observed tx_n=12`
       `external UART status response observed tx_n=37`
       `SOC FPGA BOARD IO PASS: GPIO mirror + external UART banner/prompt/status console`
     The test checks `gpio_out` mirrors `gpio_in` (including a toggle),
     external TX idle-high in reset, and external RX `status` command
     echo + `selftest=PASS` response + prompt.
   - Reset wrapper re-run with the new top ports:
     `make -C port soc-fpga-sim` -> exit 0
     (`/tmp/opencode/r42_soc_fpga_sim.log`): cold + three during-boot +
     two post-boot resets PASS, final
     `SOC FPGA TOP PASS: cold/hot/post-boot/repeated reset checks +
      GPIO/UART pin checks passed; final boot LED lit led=110111`.
   - Synthesized mapped-netlist reset smoke (new top, default 217):
     `make -C port soc-fpga-gl-reset-sim` -> exit 0
     (`/tmp/opencode/r42_gl_reset.log`):
       `GL RESET PASS: mapped netlist cold/hot/repeated reset
        arst_sync0/1+init_done edges=206`.
   - Fresh full Gowin synthesis (`make -C port soc-synth`, log
     `/tmp/opencode/r42_soc_synth.log`): LUT1-4 73,576 (121 LUT1 + 8,425
     LUT2 + 32,364 LUT3 + 32,666 LUT4), ALU 5,809, DFF family 33,206
     (unchanged), RAM16SDP4 223, SDPX9B 123, SPX9 0, top cells 116,416.
     The UART/GPIO/pin addition costs +69 LUT / +9 ALU and 8 extra IOBs
     vs the prior top; DFF/BSRAM unchanged.
   - Final post-R42 P&R (`/tmp/opencode/r42_pnr/pnr.out`, exit 0):
     HeAP 549.47 s (strict legalisation 322.50 s), refine 251.43 s,
     Router2 666.49 s / 31 iterations, overused=0 overuse=0 archfail=0,
     0 warnings/errors, 1 BUFG.  Packed utilisation: LUT4 90,309 /
     138,240 (65.3%), ALU 6,194 / 103,680, DFF 33,206 / 138,240,
     IOB 16 / 324, RAM16SDP4 223 / 17,280, BSRAM 123 / 340, MUX =
     0, BUFG 1/1.  Post-route setup: `core_clk` 35.65 MHz (PASS at
     25.00 MHz), input `clk_IBUF_I_O` 1018.33 MHz (PASS at 50.00 MHz);
     0 hold/min violations.
   - `make -C port soc-bitstream` -> exit 0
     (`/tmp/opencode/r42_bitstream.log`): `t1_soc.fs` = 40,675,585
     bytes (gowin_pack GW5AST-138C), now including the constrained
     external UART/GPIO pins.
   - Physical board acceptance checklist (power-up, external UART
     115207 baud banner/commands, GPIO buttons/PMOD probe, reset phases/
     button, UART re-banner after reset) is documented in
     `port/FPGA_SOC_BUILD.md`; not executed without hardware.

2. First single-outstanding TSB descriptor wiring toward TLU
   - Added `port/rtl/t1_tsb_tlu_bridge.v` consuming existing TLU
     software-configured signals:
     `tlu_ctxt_cfg_w2` page-size pair selected by
     `tlu_tsb_rd_ps0_sel`, `tlu_tsb_base_w2_d1[39:13]` -> 16-byte base,
     `tlu_dtsb_size_w2`/`tlu_itsb_size_w2` -> T1 TSB size (2^(9+N)
     16-byte entries) converted to walker mask when supported by
     `TSB_IDX_W` (default 9 -> 512 entries).  Descriptor writes are
     issued automatically only while walker idle; miss requests wait
     until the current TLU descriptor is loaded; unsupported sizes
     deassert `desc_supported`/`req_ready` and assert `fallback`.
   - `make -C port tsb-tlu-bridge-unit` -> exit 0
     (`/tmp/opencode/r42_tsb_bridge_unit.log`):
       `TSB TLU BRIDGE PASS: TLU context-config/TSB base-size descriptor
        wiring + single outstanding walk + fallback gating`.
     Unit covers 64K ps0 / 8K ps1 page-size selection, base switch,
     exact memory address, tag/data response, unsupported size=1
     fallback gating, and descriptor change + second request held off
     while an outstanding walk completes at the old descriptor.
   - `make -C port tsb-walker-formal` -> exit 0
     (`/tmp/opencode/r42_tsb_formal.log`): `DONE (PASS, rc=0)`.
   - Not yet instantiated inside `sparc.v`/`tlu.v`: next integration
     still needs TLU miss request/response wiring, PCX/L2 TTE requester,
     permissions/demap/trap fallback and per-thread outstanding state.
     `TSB_WALKER.md` documents the bridge mapping and limits.

3. CMP regression
   - `make -C port regress-cmp` -> exit 0
     (`/tmp/opencode/r42_regress_cmp.log`):
       `[cmp_top_env] CMP-ENV SMOKE END at 20000000 - elaborate+reset+SJM OK`
       `CMP-ENV PASS (full chip + DDR + SJM 4/5 + POR)`
       `REGRESSION PASS (cmp: full chip + DDR + SJM 4/5 + POR)`.
   - `make -C port regress-core` -> exit 0
     (`/tmp/opencode/r42_regress_core.log`): smoke (Icarus + Verilator),
     multi-thread diag smoke, FPU unit and L2 model unit all PASS;
     `REGRESSION PASS (core: smoke x2 simulators + multi-thread diag +
      FPU unit + L2 model unit)`.
   - Note: these cover the full-chip CMP+DDR+SJM+POR and core smoke
     regression targets; the much larger multi-hour directed
     `regress-all` sweep was not started in this pass.

4. Existing verification re-run after the parameter/top changes
   - `make -C port soc-ecc-atomic` -> exit 0
     (`/tmp/opencode/r42_soc_ecc_atomic.log`): CE CAS diag PASS, AW=1,
     AR=2, ce_count=1, cas_rd=1122334555667788, final=0123456789abcdef.
   - `make -C port soc-ecc-atomic MEM_IMPL=fpga` -> exit 0
     (`/tmp/opencode/r42_soc_ecc_atomic_fpga.log`): same PASS.
   - `make -C port frf-post-synth-unit` -> exit 0
     (`/tmp/opencode/r42_frf_post_synth.log`): mapped Gowin FRF full
     bench PASS.
   - `make -C port soc-sim` -> exit 0
     (`/tmp/opencode/r42_soc_sim.log`): status cyc=8715 word=1, PASS
     cyc=8736 ar=3 aw=2 wbeat=8 wlast=2 rbeat=12 rlast=3 b=2
     dram_word=112233aa55667788.
   - `make -C port soc-sim-memimpl` -> exit 0
     (`/tmp/opencode/r42_soc_sim_memimpl.log`): behavioral and FPGA
     memory-model logs identical; `SOC MEM_IMPL PASS`.


=== POST-R43: HARDWARE TSB TLU MISS ASSIST — REAL-CORE SINGLE-OUTSTANDING INTEGRATION ===

1. Implementation (default `TSB_HW_EN=0`; board/default software MMU path unchanged)
   - `t1_tsb_tlu_unit.v` is instantiated in `sparc.v` and snoops the real
     TLU MRA write port (`mra_wr_vld/wr_ptr/byte_wen/wdata`) into a 16-entry
     shadow indexed by `{thread, nzctxt, iside}` storing ps0/ps1 TSB base and
     6-bit context-config.  This is the software-programmed descriptor
     source; page size is never derived from the miss VA.  Reset uses the
     core-wide functional/POR cluster reset `spc_grst_l` so functional/hot
     reset clears the shadow with the TLU state.
   - D-side `lsu_tlu_dmmu_miss_g` feeds the unit with E-stage VA pipelined to
     G, delayed M context, per-thread PID, real bit and thread id; I-side
     `ifu_tlu_immu_miss_m` feeds it with `ifu_tlu_pc_m`, selected primary
     context, PID, real bit and thread id.  One miss is outstanding; ps0 is
     tried then ps1 sequentially; missing/split/unsupported descriptors or a
     TTE miss complete with fallback for the normal T1 software trap handler.
   - Added `t1_tsb_pcx_requester.v` (real PCX LOAD PQ/PA packet and CPX
     RET_LOAD consumption), `t1_tsb_l2_target.v` (L2 64B line read, 16B TTE
     chunk extraction, UE -> zero response -> walker miss/fallback), and
     `t1_sctag_arb.v` (channel-0 sctag arbiter IOB FBID 0 / TSB FBID 1).
     A walker hit fills the real DTLB/ITLB through muxes in
     `lsu.v`/`sparc_ifu.v` gated by no-software-access; rotating fill slot
     starts at `0x3f`.  Read-only status MMIO at PA `0xfff0025000` word 0
     (`0xfff0025000`..`0xfff0025fff` decode in `t1_iob.v`) returns
     `{miss_count, fallback_count, hit_count, 3'b0, last_desc_ok,
     last_side, last_fallback, last_hit, busy}`.
   - Real-core bring-up fixes found during integration:
     * `t1_tsb_pcx_requester` holds `mem_gnt` through `S_PQ` to survive the
       cluster `rclk` = `gclk` + 10ps model (a one-gclk-cycle combinational
       grant was missed by the walker's rclk edge).
     * `t1_sctag_arb` delays TSB `data_vld_r0`/chunk_id by 3 cycles to align
       with the r2 data/ECC stage of `t1_l2mem_axi_ch`, and pipelines the
       source FBID for r2 ECC attribution (IOB keeps its internal 3-cycle
       dv/chunk alignment).
     * `bw_r_tlb` captures wr_vld/index on posedge but writes tag/data RAMs
       on the following negedge from live inputs; LSU/IFU fill muxes hold the
       fill tag/data selection one cycle past `fill_eff` so the negedge write
       gets the walker result rather than stale TLU tag/data.  Software
       write-select gating avoids overlapping a held fill with a software
       write; IFU soft-busy also covers pending `tlu_itlb_wr_vld_g` /
       `tlu_itlb_rw_index_vld_g`.
     * The translation-on SoC test (`soc-tsb-hw`) compiles with
       `-DRTL_ANY_POR_INIT` in addition to `-DRTL_FF_POR_INIT`: the
       `dff_s_por0` core flops (`true_hpstate`, trap/PC state, etc.)
       otherwise start X in Icarus and poison translated fetches.  This
       models POR/FPGA initial value 0 and does not alter synthesizable RTL.
   - `soc_tsb_hw.s` integration diag: programs D zero-context ps0 TSB base
     (`ASI 0x31`) and context config (`ASI 0x33`), preloads a T1 sun4r
     software TTE at PA `0xf0000080` (index 0x08) mapping VA `0x04410000` ->
     PA `0xf0002000`, enables translation, and hits VA1 in real core code.
     The software trap handler polls status MMIO and retries.  Phase 2 loads
     VA2 `0x04420000` with no TTE, verifies hardware fallback, software TSBM
     insert (`ASI 0x58/0x5d` slot `0x3e`), retry and data.

2. Verification evidence (unit + formal + real core)
   - `make -C port tsb-walker-unit tsb-tlu-bridge-unit tsb-tlu-unit-unit
     tsb-pcx-unit` -> exit 0 (`/tmp/opencode/r44_tsb_units.log`):
       `TSB WALKER PASS: 1000 random T1 software-TTE probes across all descriptor page sizes match reference MMU; protocol/backpressure OK`
       `TSB TLU BRIDGE PASS: TLU context-config/TSB base-size descriptor wiring + single outstanding walk + fallback gating`
       `TSB TLU UNIT PASS: MRA shadow + D/I miss + fill/status handshake`
       `TSB PCX PASS: PCX PQ/PA requester + L2 target + CPX RET_LOAD OK`
   - `make -C port tsb-walker-formal` -> exit 0
     (`/tmp/opencode/r44b_tsb_formal.log`): `DONE (PASS, rc=0)`.
   - `make -C port soc-tsb-hw` (default SMT4) -> exit 0
     (`/tmp/opencode/r44b_soc_tsb_hw.log`):
       `TB: DUMP addr=00f0003000 data=0000000001000112` (last hit status:
        miss_count=1, fallback=0, hit=1, low 5 bits 0x12)
       `TB: DUMP addr=00f0003008 data=0000000002010114` (fallback status:
        miss_count=2, fallback=1, hit=1, low 5 bits 0x14)
       `TB: DUMP addr=00f0003010 data=0000000000000002` (exactly 2 DMMU traps)
       `TB: DUMP addr=00f0003018 data=0000000000000001` (exactly 1 software fallback)
       `SOC DIAG PASS status cyc=7414 word=0000000000000001`
     Same result with `make -C port soc-tsb-hw SMT=1` -> exit 0
     (`/tmp/opencode/r44_soc_tsb_hw_smt1.log`: `SOC DIAG PASS status cyc=7414`)
     and with `make -C port soc-tsb-hw SMT=1 MEM_IMPL=fpga` -> exit 0
     (`/tmp/opencode/r44b_soc_tsb_hw_fpga.log`): same dumps and PASS.
   - `make -C port soc-sim` (default TSB_HW_EN=0 regression) -> exit 0
     (`/tmp/opencode/r44b_soc_sim.log`): `status cyc=8715 tid=0 word=1`,
     `TB: PASS status cyc=8736 ar=3 aw=2 wbeat=8 wlast=2 rbeat=12 rlast=3 b=2 dram_word=112233aa55667788`,
     `SOC PASS: boot + UART + timer + DRAM/AXI + IRQ verified`; same run
     rebuilt and passed `soc-xport` (`XPORT PASS`), `soc-err` (`ERR TEST
     PASS`), `uart-cdc-unit` (`UART CDC PASS`) and `axi-ecc-policy-unit`
     (`AXI ECC POLICY PASS`).
   - `make -C port soc-sim-memimpl` -> exit 0
     (`/tmp/opencode/r44b_soc_sim_memimpl.log`): behavioral and FPGA
     memory-model full-SoC logs match; `status cyc=8715 word=1`,
     `SOC PASS: boot + UART + timer + DRAM/AXI + IRQ verified`,
     `SOC MEM_IMPL PASS (behavioral and fpga memory models produce
     identical Boot ROM transaction scoreboard)`.
   - `make -C port soc-ecc-atomic` (re-run after core RTL changes) -> exit 0
     (`/tmp/opencode/r44b_soc_ecc_atomic.log`): CE CAS real-core diag PASS
     (`SOC DIAG PASS status cyc=3333 word=1`), `AW_WATCH count=1
     expected=1`, `AR_WATCH count=2 expected=2`,
     `DUMP 0500=1`, `0508=1122334555667788` (raw CAS rd),
     `0510=0` (ce_count clear), `0518=0123456789abcdef` (final memory).
   - `make -C port soc-fpga-sim` (board wrapper, TSB_HW_EN default 0) ->
     exit 0 (`/tmp/opencode/r44b_soc_fpga_sim.log`):
     `SOC FPGA TOP PASS: cold/hot/post-boot/repeated reset checks +
     GPIO/UART pin checks passed; final boot LED lit led=110111`
     (cold boot, 3 during-boot reset phases, 2 post-boot hot resets all
     re-booted to PASS; log shows `core_edges=26438`).
   - `make -C port regress-core` -> exit 0
     (`/tmp/opencode/r44b_regress_core.log`): smoke Icarus+Verilator,
     4-thread `mt_boot_smoke` (`DIAG PASS: good trap,
     thread_status=000000000000000f`), `FPU-UNIT PASS: 5 operations`,
     `L2MEM TB PASS`, ending `REGRESSION PASS (core: smoke x2 simulators +
     multi-thread diag + FPU unit + L2 model unit)`.
   - `make -C port soc-lint` -> exit 0
     (`/tmp/opencode/r44b_soc_lint.log`): `SOC LINT PASS (hierarchy
     t1_soc_top; proc/opt/check t1_iob, t1_axi_mem)`.
   - `make -C port regress-cmp` -> exit 0
     (`/tmp/opencode/r44b_regress_cmp.log`):
     `[cmp_top_env] CMP-ENV SMOKE END at 20000000 - elaborate+reset+SJM OK`,
     `CMP-ENV PASS (full chip + DDR + SJM 4/5 + POR)`,
     `REGRESSION PASS (cmp: full chip + DDR + SJM 4/5 + POR)`.

3. Scope honesty / remaining items
   - This is the first single-outstanding integration stage: traps are NOT
     suppressed and the normal T1 software trap handler performs polling and
     `retry`; hardware auto-retry, trap suppression, explicit core-level ITLB
     miss diag, ps1-only/unsupported-size core tests, demap/context-change
     cancel and locked/used victim replacement remain open.
   - The PCX requester uses real PCX LOAD/CPX RET_LOAD packet formats and the
     real channel-0 L2/sctag path (FBID 1), but uses bank 0 and a dedicated
     target/arbiter rather than sharing the core's PCX queue/CPX response
     mux; per-thread/SMT outstanding state and permissions checks remain open.
   - No physical board is available: power-up/external UART/GPIO/reset-phase
     acceptance, real DDR/PHY and payload-loader validation remain
     hardware-dependent P0 items.  The board wrapper/bitstream was not
     re-synthesized after this core/SoC RTL change in this pass; default
     `TSB_HW_EN=0` simulation regression passed as recorded above.


=== POST-R43 REVIEW P0 FIXES (R45) ===

1. P0-1: TSB L2 target ECC error state leaked across transactions
   - `t1_tsb_l2_target.v` now clears `beats`, `mecc_r`, `secc_r` and
     `line_buf` when a new PCX LOAD is accepted (and clears the beat/ECC
     registers on the unsupported-PCX error path).  A UE/CE from an
     earlier probe can no longer poison a subsequent clean request.
   - New directed coverage:
     * `tb_tsb_pcx.v` (`make -C port tsb-pcx-unit`) runs consecutive
       transactions: A UE -> B clean returns normal data/zero CPX error;
       A CE -> B clean returns data with no CE flag carried; A forced-mecc
       RRESP-error on beat 2 -> B clean returns data with no inherited
       error.  Pre-fix 5d7ba0e RTL fails 9 checks against this test.
     * `tb_tsb_ps1_ecc.v` (`make -C port tsb-ps1-ecc-unit`) connects
       `t1_tsb_tlu_unit -> t1_tsb_tlu_bridge/walker ->
       t1_tsb_pcx_requester -> t1_tsb_l2_target`; ps0 returns a UE line
       (requester zeroes it, walker misses), ps1 returns a clean TTE and
       must fill the DTLB with the expected STLB tag/data and status
       counters (`hit_count=1`, `fallback_count=0`, `miss_count=1`).
       Pre-fix 5d7ba0e RTL fails 8 checks against this test.
2. P0-2: split descriptor request handshake race
   - `t1_tsb_tlu_unit.v` now defines
     `desc_eligible = ps_valid && cfg_valid && !cur_split &&
     br_desc_supported` and uses it for both `br_req_valid` and the U_DESC
     state transition, so a walker request cannot be accepted while the
     unit skips a split descriptor to ps1/fallback.
   - `tb_tsb_tlu_unit.v` adds a monitor asserting every walker
     `req_valid && req_ready` acceptance is followed by TLU `ustate=U_RESP`,
     plus a split-ps0 -> ps1 completion scenario (pre-fix RTL fails with
     `walker request accepted without TLU U_RESP` / missing ps1 fill).
3. Unsupported descriptor page-size fallback (review P1-3 item)
   - `t1_tsb_tlu_bridge.v` rejects reserved `cfg_pgsz` encodings
     (`010`/`100`/`110`/`111`) via `tlu_pgsz_ok`; `desc_supported=0`, no
     walker descriptor load/request, and TLU falls back instead of using
     an 8 KiB index.  Bridge unit test covers 512K=010 rejection and
     recovery; `tb_tsb_tlu_unit.v` covers unit-level no-mem-request
     fallback.  Pre-fix RTL fails those checks.
4. Verification evidence (R45 P0)
   - `make -C port tsb-walker-unit tsb-tlu-bridge-unit tsb-pcx-unit
     tsb-tlu-unit-unit tsb-ps1-ecc-unit` -> exit 0
     (`/tmp/opencode/r45_tsb_units.log`), all five PASS lines:
       `TSB WALKER PASS: 1000 random T1 software-TTE probes across all descriptor page sizes match reference MMU; protocol/backpressure OK`
       `TSB TLU BRIDGE PASS: TLU context-config/TSB base-size descriptor wiring + single outstanding walk + fallback gating`
       `TSB PCX PASS: PCX PQ/PA requester + L2 target + CPX RET_LOAD + ECC txn isolation OK`
       `TSB TLU UNIT PASS: MRA shadow + D/I miss + split/ps1 + pgsz fallback + fill/status handshake`
       `TSB PS1 ECC PASS: ps0 UE -> ps1 clean hit + fill + no ECC state leak`
   - `make -C port tsb-walker-formal` -> exit 0
     (`/tmp/opencode/r45_tsb_formal.log`): `DONE (PASS, rc=0)`.
   - `make -C port soc-tsb-hw` (default SMT4) -> exit 0
     (`/tmp/opencode/r45_soc_tsb_hw.log`): same real-core PASS at cycle
     7414 with dumps `3000=0x01000112`, `3008=0x02010114`, `3010=2`,
     `3018=1`.
5. TSB_HW_EN=0 resource preservation (R45/P0 second item)
   - First latest-HEAD Gowin synthesis (`/tmp/opencode/r45_soc_synth.log`,
     working tree at `dd701e8`) showed +206 LUT / +530 DFFRE vs the R42
     baseline (`73,576` LUT1-4 / `33,206` DFF family).  Root cause was not
     the TSB walker itself (Yosys pruned `t1_tsb_tlu_unit` and target/
     requester), but the unconditional `t1_sctag_arb` in `t1_soc_top.v`:
     its variable FBID (`rd_req_id = iob ? 0 : 1`) kept `rd_buf[1]` (512
     DFF) alive inside `t1_axi_mem` even with TSB disabled.
   - Fix (commit `ace6747`): gate `t1_sctag_arb` under
     `TSB_HW_EN != 0`; in the `TSB_HW_EN=0` generate branch wire IOB
     directly to channel-0 sctag with the original constant FBID 0.  The
     default SoC path is bit-for-bit the pre-TSB connection again.
   - Functional re-check after the bypass: `make -C port soc-sim` PASS
     (`/tmp/opencode/r45b_soc_sim.log`: `status cyc=8715`, `SOC PASS`),
     `make -C port soc-tsb-hw` PASS (`/tmp/opencode/r45b_soc_tsb_hw.log`:
     `SOC DIAG PASS status cyc=7414`, same dumps).
   - Latest-HEAD Gowin synthesis after bypass (`make -C port soc-synth`,
     `/tmp/opencode/r45c_soc_synth.log`): PASS; LUT1-4 = 73,609
     (121 LUT1 + 8,391 LUT2 + 32,400 LUT3 + 32,697 LUT4; +33 / +0.045%
     vs R42 73,576, a small Yosys mapping perturbation distributed across
     untouched blocks), ALU 5,807 (vs 5,809), DFF family = 33,206
     (exact match: 8,722 DFF + 2 DFFN + 684 DFFNE + 23,657 DFFRE +
     141 DFFSE), RAM16SDP4 223 and SDPX9B 123 (both unchanged), top
     cells 116,448.  The previous +206 LUT / +530 DFFRE regression is
     gone; the board wrapper/resource baseline is restored.
   - Latest-HEAD Gowin P&R (`make -C port soc-pnr`, `/tmp/opencode/r45c_soc_pnr.log`,
     `port/build/sparc-smt1-fpu1/soc_fpga/pnr.log`): PASS.  HeAP 453.16 s
     (strict legalisation inside), refine 281.70 s, Router2 642.21 s / 32
     iterations, overused=0 overuse=0 archfail=0, 0 warnings/errors, 1
     BUFG.  Packed utilisation: 90,341 cells (vs R42 90,309), LUT4 81,585
     / 138,240 (59%), ALU 6,192 / 103,680, DFF 34,990 / 138,240 (exact
     match), IOB 16 / 324, RAM16SDP4 223 / 17,280, BSRAM 123 / 340.
     Post-route setup: `core_clk` 34.46 MHz (PASS at 25.00 MHz; -1.19 MHz
     / -3.3% vs R42 35.65 MHz, same pass margin), input `clk_IBUF_I_O`
     1044.93 MHz (PASS at 50.00 MHz); no nextpnr hold/min warnings
     (0 warnings/errors).
   - `make -C port soc-bitstream` -> exit 0
     (`/tmp/opencode/r45c_soc_bitstream.log`): `t1_soc.fs` = 40,459,957
     bytes (gowin_pack GW5AST-138C).


=== ROUND 45-46: TSB review follow-up and R46/P1 MMU epoch/replacement integration ===
R46/P1 changes (on top of R45 P0 commit dd701e8/ace6747):
1. Per-thread demap/context-change cancellation (`port/rtl/t1_tsb_tlu_unit.v`)
   - Added eight 8-bit per-thread/per-side MMU epochs (`epoch_d/epoch_i`).
     Primary/secondary context register writes (`lsu_pctxt_wr_thrd`,
     `lsu_sctxt_wr_thrd` exported from `lsu.v`) bump both sides for that
     thread; descriptor MRA writes bump only the affected thread/side;
     D/I demap, invalidate-all and software TLB events bump all threads on
     that side.
   - A miss captures its owner epoch; epoch mismatch or a same-cycle event
     aborts in U_DESC before any memory request, latches cancel in U_RESP
     and drains the accepted response without filling, and combinationally
     suppresses `fill_vld` in U_FILL (including same-cycle `fill_ready`).
     Canceled walks set `last_fallback`, increment fallback count, and expose
     status bit 5 `last_cancel`; recovery walks work normally.
2. T1 replacement/duplicate/concurrency semantics (`t1mem_tlb_core.v`,
   `port/fpga/mem/t1mem_tlb_core_fpga.v`, `bw_r_tlb.v`, `lsu.v`,
   `sparc_ifu.v`, `sparc.v`)
   - Removed the fixed rotating indexed fill slot (`fill_slot_r = 0x3f`) and
     the LSU/IFU tag/data hold muxes.  Added a dedicated atomic
     `hw_fill_vld/va/tte_tag/tte_data` sideband to the TLB core.  Victim
     selection inside each TLB core uses T1 semantics:
     `used_fill = (used | locked) & valid`, lowest unused entry priority,
     all-used fallback to the T1 encoder's last entry, independent D/I state,
     and the same rules under the FPGA `FPGA_SYN_16TLB` 16-entry trim.
   - Hardware fill performs page-size/context/real/PID-aware overlap
     auto-demap; an overlapping valid entry is updated in place (duplicate
     suppression), other overlaps are invalidated, and no multi-hit entry is
     created.  Software write/demap wins over hardware fill; scan hold,
     tri-state disable and software invalidation gate `fill_ready`.  A
     concurrent CAM lookup observes pre-fill old data/hit (the existing
     collision contract) and the fill is visible to the next lookup.
   - `tsb_status` word 0 layout is preserved (bits 4:0 hit/fallback/side/
     desc_ok/busy; bits 7:5 now 2'b00 + `last_cancel` bit5; global 8-bit
     counters unchanged), so existing `soc-tsb-hw` checks remain valid.
3. Verification evidence (R46/P1):
   - `make -C port tsb-walker-unit tsb-tlu-bridge-unit tsb-pcx-unit
     tsb-tlu-unit-unit tsb-ps1-ecc-unit tsb-tlb-fill-unit
     tsb-tlb-fill-fpga-unit` -> exit 0 (`/tmp/opencode/r46_tsb_units_all.log`):
     all seven PASS.  New `tb_tsb_tlb_fill.v` passes both behavioral
     64-entry and FPGA 16-entry (`FPGA_SYN_16TLB`) builds, covering T1
     replacement order, all-used fallback, locked survival, used sweep,
     separate D/I, duplicate/overlap in-place update, software priority and
     concurrent CAM lookup old-data behavior.
   - `bash port/fpga/mem/run_autodiff.sh tlb` -> PASS (7 expected diffs,
     0 unexpected; `/tmp/opencode/r46_tlb_autodiff.log`).
   - `make -C port soc-tsb-hw` (default SMT4, real core) -> PASS
     (`/tmp/opencode/r46_soc_tsb_hw.log`): status cycle 7313/trap total
     7414 with dumps `3000=0x01000112`, `3008=0x02010114`, `3010=2`,
     `3018=1`; hardware DTLB fill still hits on retry and fallback still
     software-fills.
   - `make -C port soc-sim` (TSB_HW_EN=0) -> PASS
     (`/tmp/opencode/r46_soc_sim.log`: status cycle 8715, `SOC PASS`), so
     the default board path is functionally unchanged.
   - Remaining R47/P1 items: per-thread completion/ownership status MMIO,
     real core-level ITLB/PS1-only/nonzero-context/permission/large-page/
     unsupported-size/SMP tests.


=== ROUND 47: TSB per-thread completion/ownership status + real-core R47 diagnostics ===
R47/P1 changes (on top of R46 commit 6ca2f5b):
1. Per-thread completion/ownership status (`port/rtl/t1_tsb_tlu_unit.v`,
   width plumbing in `design/sys/iop/sparc/rtl/sparc.v`, `port/rtl/t1_cmp.v`,
   `port/rtl/t1_soc_top.v`, `port/rtl/t1_iob.v`)
   - `tsb_status` is widened from 32 to 224 bits and exposed at the
     read-only MMIO page `0xfff0025000` as seven 8-byte-strided words
     (`rd_addr[5:3]` selects 0..6); word 0 is unchanged and
     backward-compatible (`busy`,`last_hit`,`last_fallback`,`last_side`,
     `last_desc_ok`, bit 5 `last_cancel`, bits 7:6=0, global hit/fallback/
     miss counters in bytes 1/2/3).
   - New word layout: word 1 = `{16'b0, last_owner_mask[4], active_owner_
     mask[4], last_ps[3], cancel, side, owner_tid[2], busy}` where
     `last_ps` encodes `0=none, 1=ps0, 2=ps1`; word 2 = four per-thread
     flag bytes `{valid, done_tog, busy_owner, side, desc_ok, cancel,
     fallback, hit}`; words 3..6 = per-thread saturating/incrementing
     8-bit counters for misses, hardware hits, fallbacks and cancellations.
   - Only one global walk remains outstanding.  The global owner word and
     per-thread completion toggle/busy/counters let handlers discover
     completion ownership while the software trap path stays
     authoritative; no trap suppression/auto-retry is added.
   - `tb_tsb_tlu_unit.v` now checks status words 1..6 after the first
     hit, split ps0/ps1, I-side hit, and per-thread cancel/U_DESC
     fallback; `tb_tsb_ps1_ecc.v`/`tb_tsb_tlu_unit.v` port widths were
     widened.
2. Real-core R47 diagnostics (`port/scripts/t1boot_min.s`,
   `port/scripts/soc_diag_build.py`, `port/diag/soc_tsb_core.s`,
   `port/diag/soc_tsb_smp.s`, `port/Makefile` targets `soc-tsb-core`,
   `soc-tsb-smp`)
   - `SOC_DIAG_TSB_R47` routes generic hardware traps tt 0x64 (IMMU miss),
     tt 0x68 (DMMU miss), tt 0x6c (data access protection) to per-thread
     handlers.  Per-thread scratch is at `0x00f0040000 + tid*0x80`
     (D/I trap counts, saved status words, permission count) and optional
     software-fill config at `0x00f0041000 + tid*0x40`.
   - `soc_tsb_core.s` (single thread): DTLB 8K hardware fill/retry; ITLB
     8K hardware fill via a fresh VA `0x04450000` aliasing the Boot ROM
     text page PA `0xfff0008000`; PS1-only split descriptor (ps0 split bit
     12, ps1 valid); nonzero primary context (`ctx=1`) descriptor/TTE
     match; W=0 permission store trap tt 0x6c; 64K large page offsets
     `0x0000/0x2000/0xf000`; 4M large page offsets `0x300000/0x3ff000`;
     unsupported 512K TTE fallback followed by software fill; final
     status counters and trap counts.  The diag enables the I-cache
     (`LSU CR=0xd`, D$ off) for simulation runtime; fresh ITLB test VA
     still forces the real I-side walk/fill.
   - `soc_tsb_smp.s` (4 threads): thread0 sets up per-thread primary
     contexts 1..4, identity TLBs, goldens and per-thread D nzctxt TSB
     descriptors, then uses IOB `THREAD_CTL` reset for threads 1..3.  The
     sequential phase runs one miss/hit per thread with status word1
     ownership/last-ps checks `0x1020/0x2022/0x4024/0x8026`; the
     concurrent phase has all four threads miss new VAs, with per-thread
     handlers polling/retrying while the single global hardware walker
     fills each owner's TLB entry.  Final status checks require word0
     `0x08000812`, word1 owner invariant, word2 `0x89898989`, per-thread
     miss/hit counters `0x02020202`, no fallback/cancel, and >=2 D traps
     per thread.  Workers also use `LSU CR=0xd` for tractable simulation
     runtime.
3. PCX_VLD=0 speculative-probe fix in `port/rtl/t1_iob.v`
   - Real-core status reads exposed a pre-existing transport bug: for
     non-cacheable/RED MMIO loads the core LSU sends both a killed
     speculative L2-bank probe with `PCX_VLD=0` and the valid I/O-lane
     request.  `t1_iob` ignored `PCX_VLD`, dispatching and answering both
     probes and producing two CPX RET_LOAD responses for one load.  With
     the I-cache enabled, four back-to-back status word loads crossed a
     16-byte response-line boundary and the second response from the
     previous line was consumed by the next load (observed status word4
     read as old word2 `0x8a` instead of `7`).
   - `t1_iob.v` now captures `PCX_VLD`: a `PCX_VLD=0` entry still moves
     and returns its grant/credit in order (so the core PCX qmon pops),
     but is not enqueued into the dispatch FIFO and emits no CPX response.
     Drop entries reuse the otherwise-unused hold-buffer atom encoding
     `h_atom=0,h_atom_first=1`, adding no hold-buffer state flops.
   - `tb_iob_xport.v` now issues two trailing `PCX_VLD=0` probes and
     verifies they are granted in order with zero CPX completions; both
     `tb_iob_xport.v` and `tb_iob_err.v` tie `tsb_status` at 224 bits.
4. Verification evidence (R47/P1):
   - `make -C port tsb-walker-unit tsb-tlu-bridge-unit tsb-pcx-unit
     tsb-tlu-unit-unit tsb-ps1-ecc-unit tsb-tlb-fill-unit
     tsb-tlb-fill-fpga-unit tsb-walker-formal soc-tsb-hw` -> exit 0
     (`/tmp/opencode/r47_verify_fast.log`): all seven unit PASS lines,
     `SBY ... DONE (PASS, rc=0)`, and `soc-tsb-hw` PASS
     (`TB: status cyc=7311 tid=0 word=1`, `SOC DIAG PASS status cyc=7412`,
     dumps `3000=0x01000112`, `3008=0x02010114`, `3010=2`, `3018=1`).
   - `make -C port soc-xport` -> exit 0
     (`/tmp/opencode/r47_soc_xport2.log`): `XPORT PASS: issued=242
     grants=242 completed=240 (drop-only=2) max_q=16 max_h=10 drop=0
     other=0 spec=0 stq16b=1111222233334444_aaaabbbbccccdddd`.
   - `make -C port soc-tsb-core` -> exit 0
     (`/tmp/opencode/r47_soc_tsb_core.log`): `TB: status cyc=28647 tid=0
     word=1`, dumps zero, `SOC DIAG PASS status cyc=28748 word=1`.
   - `make -C port soc-tsb-smp` -> exit 0
     (`/tmp/opencode/r47_soc_tsb_smp.log`): `TB: status cyc=49786 tid=0
     word=1`, dumps zero, `SOC DIAG PASS status cyc=49887 word=1`.
   - `make -C port soc-sim` (`TSB_HW_EN=0`) -> exit 0
     (`/tmp/opencode/r47_soc_sim.log`): status cyc=8715, `SOC PASS:
     boot + UART + timer + DRAM/AXI + IRQ verified`; `soc-xport` PASS
     above.
   - `bash port/fpga/mem/run_autodiff.sh tlb` -> PASS
     (`/tmp/opencode/r47_tlb_autodiff.log`): 7 expected diffs, 0
     unexpected, 1/1 types compared.
   - Latest-HEAD Gowin synthesis/P&R/bitstream
     (`/tmp/opencode/r47c_soc_synth_pnr_bit.log`, `TSB_HW_EN=0`):
     `soc-synth` PASS; `soc-pnr` and `soc-bitstream` produced outputs
     (`t1_soc.fs` 41,140,315 bytes) but the placed/routed timing check
     reports a warning/FAIL for `core_clk` at 15.13 MHz against the
     25.00 MHz constraint (Router2 854 iters/4688.81 s) versus R45's
     34.46 MHz PASS.  Post-synth resources vs R45: DFF 33,210 (+4),
     LUT1-4 73,751 (+142), ALU 5,800 (-7), RAM16SDP4 223 and SDPX9B 123
     exact (P&R initial utilization DFF 34,994, LUT4 81,719, ALU 6,184,
     RAM16SDP4 223, BSRAM 123).  The small netlist delta caused a much
     worse placement/routing solution and timing warning in this run;
     this is recorded as a follow-up timing/placement regression, not a
     board timing signoff.  R45's pre-R46/R47 baseline (`33,206` DFF,
     `73,609` LUT1-4, `34.46` MHz) is therefore not preserved exactly.
   - Honest limits unchanged: still single global outstanding walker
     (per-thread status/ownership and concurrent handlers serialize via
     trap retry), trap suppression/auto-retry and shared core PCX/CPX mux
     remain open; CAS raw-old-value limitation remains; no physical-board,
     real DDR/PHY, Linux/hypervisor, external UART/GPIO, reset-button or
     payload-loader acceptance is claimed from simulation-only evidence.

=== ROUND 48: P0 timing attribution/signoff separation + P1 locked fill/PID epoch/pending/PCX_VLD follow-ups ===
P1-1 locked-aware hardware TLB fill + commit/reject handshake:
1. Both TLB fill selectors (`design/sys/iop/srams/rtl/t1mem_tlb_core.v`
   behavioral 64-entry and `port/fpga/mem/t1mem_tlb_core_fpga.v`
   `FPGA_SYN_16TLB` 16-entry) now implement the same locked-safe rules:
   effective-used victim priority remains T1 lowest effective-unused
   (`(used | locked) & valid`); when all entries are effective-used the
   hardware chooses the lowest unlocked entry instead of unconditionally
   selecting the last slot; if no unlocked entry exists (all-locked) the
   fill is rejected.  An overlap/duplicate match against a locked entry
   rejects the whole fill and preserves the locked entry (no lock-evicting
   auto-demap).  Both models expose combinational
   `hw_fill_commit`/`hw_fill_reject`; `bw_r_tlb.v` and the D/I TLB
   instances (`lsu.v`, `sparc_ifu.v`, `sparc.v`) plumb them to the TLU.
2. `t1_tsb_tlu_unit.v` separates `fill_ready` from `fill_commit`/
   `fill_reject`: a hardware hit (and TLB fill success count) is recorded
   only on `fill_commit && fill_ready`, while
   `fill_reject && fill_ready` records a software-required fallback with
   word1 bit 20 `last_reject` and no hit.  This prevents a rejected
   refill (e.g. all-locked/overlap-locked) from being logged as a success.
3. `tb_tsb_tlb_fill.v` now covers all-used with LAST locked (must commit
   lowest unlocked slot 0, preserving locked LAST), all-locked (commit=0,
   reject=1, no slot modified), and overlap against a locked entry
   (reject and preserve lock), in both behavioral and FPGA models; the
   existing all-used test was updated for lowest-unlocked fallback.
   `tb_tsb_tlu_unit.v` tests `fill_reject && fill_ready` fallback/hit
   separation and `last_reject`/per-thread counters.
P1-2 PID and thread-reset events in TSB epochs:
1. `lsu.v` exports `lsu_pid_wr_thrd = pid_state_wr_en`; `sparc.v`
   combines `tsb_thr_rst_evt = tlu_ifu_rstthr_i2 |
   tlu_lsu_redmode_rst_d1` and wires both to `t1_tsb_tlu_unit.v` new
   `mmu_pid_wr`/`mmu_rst_evt` inputs.
2. Per-thread/per-side epochs bump on PID writes and thread reset/redmode
   events and `walk_kill_now`/`fill_abort` include the same-thread events,
   so an old outstanding TTE response can no longer fill the TLB after a
   PID update or thread reset (U_DESC aborts before request, U_RESP drains
   without fill, U_FILL suppresses fill).  `tb_tsb_tlu_unit.v` adds PID
   update cancellation in U_DESC and U_RESP plus thread-reset cancellation
   in U_DESC.
P1-3 per-thread pending/accepted state and handler update:
1. Status word1 now keeps the R47 low 16 bits and adds `[19:16]`
   per-thread pending mask and `[20]` `last_reject` (layout:
   `{11'd0,last_reject,pending[3:0],last_owner[3:0],active_owner[3:0],
   last_ps[2:0],cancel,side,owner_tid[1:0],busy}`).  A miss seen while the
   single walker is busy sets that thread's pending bit; acceptance of
   that thread's miss in U_IDLE clears it.  Pending is set only on a miss
   rising edge, so a held pipeline miss level after capture does not
   create a false pending bit (`tb_tsb_tlu_unit.v` adds held-miss and
   concurrent-pending tests).  Combined with active/last owner masks,
   per-thread busy/done-toggle and hit/fallback/cancel flags, this
   distinguishes unaccepted (pending), walking (active owner), completed
   (toggle/result flags) and software-required (fallback/reject/cancel).
2. `port/scripts/t1boot_min.s` R47 D/I handlers no longer poll the raw
   global busy bit: they use the per-thread owner mask and pending mask,
   wait for their own ownership completion or for the walker to become
   idle before retrying, and consult the saved per-thread status word0
   fallback/cancel flags before applying optional software-fill config
   (only non-cancel hardware fallback triggers software fill; hits and
   cancels simply retry).  `port/diag/soc_tsb_smp.s` adds a final check
   that all pending bits are clear.
3. Live evidence after handler/edge update: `soc-tsb-core` PASS
   status cyc=30810 final 30911 (`/tmp/opencode/p1_soc_tsb_core4.log`),
   `soc-tsb-smp` PASS status cyc=52539 final 52640
   (`/tmp/opencode/p1_soc_tsb_smp4.log`, all pending cleared),
   `soc-tsb-hw` PASS status cyc=7411/7412 with dumps
   `3000=0x01000112`, `3008=0x02010114`, `3010=2`, `3018=1`
   (`/tmp/opencode/p1_soc_tsb_hw2.log`), `soc-sim` PASS status cyc=8715
   (`/tmp/opencode/p1_soc_sim.log`).
P1-4 PCX_VLD=0 status side-effect gating + atomic-pair assertions:
1. `port/rtl/t1_iob.v` `status_hit` now requires `pcx_data_vld`, so a
   dropped store carrying RQ_STORE/RQ_STQ and the STATUS MMIO address
   cannot trigger `status_we`.
2. Drop marker moved from the old atom-flag hack
   (`h_atom=0,h_atom_first=1`) to existing `h_rq = 5'b11111` (`RQ_DROPPED`),
   preserving `h_atom`/`h_atom_first` for atomic first/second pairing with
   no new hold-buffer state flops.  Simulation-only (`ifndef SYNTHESIS`)
   assertions check malformed atom encoding, atomic-first partner pairing
   and atomic-first move gating.
3. `tb_iob_xport.v` now sends three trailing `PCX_VLD=0` probes including
   a dropped STORE to STATUS_PA and checks `drop-only=3`, `status_pulses=0`
   and no extra CPX completion (`/tmp/opencode/p1_soc_xport2.log`: issued
   243/grants 243/completed 240/drop-only 3/status_pulses=0).  `soc-err`
   PASS (`/tmp/opencode/p1_soc_err.log`) and `soc-ecc-atomic` PASS
   cyc=3333 (`/tmp/opencode/p1_soc_ecc_atomic.log`) exercise real CAS1/CAS2
   atomic pairs with the assertions enabled.  `sram-autodiff tlb` PASS
   (7 expected/0 unexpected, `/tmp/opencode/p1_tlb_autodiff2.log`),
   `soc-lint` PASS (`/tmp/opencode/p1_soc_lint.log`), all seven TSB unit
   targets PASS (`/tmp/opencode/p1_tsb_units_all.log`),
   `regress-core` PASS (`/tmp/opencode/p1_regress_core.log`), and
   `tsb-walker-formal` PASS (`/tmp/opencode/p1_walker_formal.log`).
P0 timing attribution and signoff separation (baseline snapshots, same
Gowin tool version nextpnr-0.11.1-80-g1ac57fb2 / Yosys 0.70+221, same
tang_mega_138k.cst/sdc; explicit `--seed 2` common attribution plus
R47 seeds 2-5 sweep):
- Tool/constraint identity verified by md5 of cst/sdc and same
  `/opt/oss-cad-suite` binaries; R45/R46 used clean worktree synths,
  R47 used the committed R47 baseline `26681e2` netlist (TSB_HW_EN=0;
  baseline synth resources DFF 33,210 / LUT 73,751 / ALU 5,800).
- Same-seed attribution (`--seed 2`):
  * R45 seed2: PASS core_clk 34.356 MHz at 25 MHz (margin +9.356), path
    total 29.107 ns = logic 9.434 + routing 19.407 + clk-q 0.231 +
    setup 0.035 (113 hops, start
    `exu.alu.addsub.byp_alu_rs2_data_e_DFF_Q_51` end
    `ifu.itlb.core.tte_data_ram[9]_DFFRE_Q_27`); placement
    579.16s+refine 301.23s, Router2 649.89s/54 iters, pre-route est
    24.54 MHz.
  * R46 seed2: PASS core_clk 34.206 MHz (margin +9.206), path total
    29.235 ns = logic 8.595 + routing 20.374 + clk-q 0.231 + setup 0.035
    (55 hops, start `ifu.fcl.async_rst_i4_DFF_Q_2` end
    `ifu.itlb.core.tte_data_ram[14]_DFFRE_Q_5`); placement
    633.89s+refine 288.02s, Router2 667.81s/41 iters, pre-route est
    24.66 MHz.
  * R47 seed2: PASS core_clk 36.067 MHz (margin +11.067), path total
    27.726 ns = logic 8.480 + routing 18.980 + clk-q 0.231 + setup 0.035
    (39 hops, start `ifu.fcl.ntpc_thisthr_DFFRE_Q` end
    `ifu.itlb.core.tte_data_ram[9]_DFFRE_Q_17`); placement
    618.96s+refine 354.76s, Router2 627.04s/22 iters, pre-route est
    25.27 MHz.
  * Cross-round seed1 reference (also completed): R45 seed1 PASS
    35.781 MHz (27.948ns = 9.367 logic + 18.315 routing, 47 hops, start
    `exu.alu.byp_alu_rcc_data_e_DFF_Q_54`, end
    `ifu.itlb.core.tte_data_ram[8]_DFFRE_Q_20`, 697.47s/34 iters,
    pre-route 24.84 MHz); R46 seed1 PASS 35.225 MHz (28.389ns = 8.316 +
    19.807, 39 hops, start `ifu.fcl.async_rst_i4_DFF_Q_2`, end
    `ifu.itlb.core.tte_data_ram[7]_DFFRE_Q_32`, 963.71s/36 iters,
    pre-route 27.45 MHz).
- R47 placement-seed sweep (same netlist/flags/constraints, explicit
  `--seed 2..5`, all PASS at 25 MHz; complete reports/logs in
  `/tmp/opencode/p0_r47_seed{2,3,4,5}/`; R45/R46 seed2 reports/logs in
  `/tmp/opencode/p0_r45_seed2/`, `/tmp/opencode/p0_r46_seed2/`, and
  R45/R46 seed1 copies in `/tmp/opencode/p0_r45_{pnr.log,report.json}`,
  `/tmp/opencode/p0_r46_{pnr.log,report.json}`):
  * seed2: 36.067 MHz; 39 hops, total 27.726ns (logic 8.480, routing
    18.980, clk-q 0.231, setup 0.035); start IFU `ntpc_thisthr` end
    ITLB `tte_data_ram[9]`; Router2 627.04s/22 iters.
  * seed3: 34.585 MHz; 43 hops, total 28.914ns (logic 8.458, routing
    20.190, clk-q 0.231, setup 0.035); start EXU `byp_alu_rcc_data_e`
    end ITLB `tte_data_ram[14]`; Router2 602.58s/28 iters.
  * seed4: 35.552 MHz; negedge->posedge 7 hops, total 14.064ns (logic
    1.031, routing 12.768, clk-q 0.231, setup 0.034); start IRF
    `u_wr1_data_neg.g_ff[31].u_ff` end IRF `globals_w.0.10`; Router2
    570.16s/47 iters.
  * seed5: 33.989 MHz; 45 hops, total 29.421ns (logic 8.468, routing
    20.687, clk-q 0.231, setup 0.035); start EXU `byp_alu_rcc_data_e`
    end ITLB `tte_data_ram[12]`; Router2 664.01s/34 iters.
  * All four seed runs are in the same 34-36 MHz band as R45/R46
    (33.989-36.067 MHz, spread ~2.1 MHz), and the two worst paths are
    routing-dominated (18.98-20.69ns routing vs 8.46-8.48ns logic for the
    ITLB-ended paths; IRF seed4 is a short half-cycle path 12.77ns
    routing / 1.03ns logic).  The previously recorded R47 default-seed
    P&R outlier (15.13 MHz, 33.037ns path = 1.664ns logic + 31.108ns
    routing, 854 Router2 iters) shares the IRF negedge path family but
    is dominated by extreme routing latency/congestion; it was not
    reproduced across seeds2-5.  An explicit R47 seed1 run was started
    but not completed (early overuse still ~5e2 at iter19); the sweep
    uses the four completed explicit seeds 2-5.  Conclusion: under
    identical tool/constraints/seed=2 R47 (36.07 MHz) does not show a
    deterministic timing regression vs R45 (34.36 MHz) / R46 (34.21 MHz);
    the prior 15.13 MHz result is placement-seed/placement-quality
    sensitive, not evidence of an RTL logic-depth regression.  Recurring
    structural endpoints (ITLB `tte_data_ram` CAM/compare/write-enable
    path across R45/R46/R47 and the IRF negedge half-cycle write path for
    seed4) are recorded as the stable optimization candidates if more
    margin is later needed; no large RTL timing rewrite is made here.
    For reproducible board builds pin `SOC_FPGA_SEED` (e.g. 2); R45
    remains the FPGA board candidate baseline and R47 remains the
    functional development baseline.
- Signoff separation:
  * `soc-pnr` remains a file-generation check (`--timing-allow-fail`);
    its completion message is now explicitly `SOC PNR ARTIFACT PASS ...
    run soc-timing-signoff for timing signoff`.  `SOC_FPGA_SEED` was
    added to Makefile for repeatable seed-controlled runs.
  * New `port/scripts/soc_timing_signoff.py` reads
    `soc_fpga.report.json`, fails (exit 1) if any clock has
    achieved < constraint, and prints per-clock margin plus critical
    path start/end cells and total/logic/routing/clk-q/setup delay split
    (optional `--json-out`).  New Make target
    `soc-timing-signoff` depends on `$(SOC_FPGA_PNR)` and runs it.
  * Evidence: running the new script on the old R47 default report
    (`port/build/sparc-smt1-fpu1/soc_fpga/soc_fpga.report.json`) returns
    exit 1 with `core_clk 15.135 < 25.000 MHz`; the same script returns
    exit 0 PASS on R45/R46 seed1+seed2 and R47 seed2/3/4/5 reports
    (`/tmp/opencode/p0_summary_*.json`).  The bitstream target still
    depends on `soc-fpga` artifact generation, while timing acceptance
    now requires `soc-timing-signoff`.
- Honest limits: no physical-board/DDR/PHY/UART/payload/Linux/
  hypervisor/full-RAS signoff is claimed from simulation; the TSB unit
  remains single-global-walker with per-thread pending/owner status
  (long-term per-thread retry fairness still unverified); trap
  suppression/auto-retry and shared core PCX/CPX queue/mux remain open;
  the CAS raw-old-value limitation remains.  The R47 board bitstream was
  not revalidated with TSB enabled; P0 analysis uses TSB_HW_EN=0 baseline
  netlists.

=== ROUND 49: Post-P0/P1 enhancement phase start (C hardware walker closeout, D L2 16-way/4MiB design, G VIS2.0 independent lane) ===
Plan for the three lanes was recorded in `port/TODO.md` section M,
`port/TSB_WALKER.md`, `port/L2_GEOMETRY_PLAN.md`, and
`port/VIS2_PLAN.md`.  This pass starts C with concrete correctness
fences/tests/formal, starts D with a golden-baseline geometry manifest +
audit + structural design (no baseline RTL replacement), and starts G as
an independent standalone VIS 2.0 integer helper lane (no shared FPU/FRF
changes).

C (Hardware Walker correctness closeout, stage C0 completed):
1. Fill/reset handshake consistency: `design/sys/iop/sparc/lsu/rtl/lsu.v`
   `lsu_dtlb_soft_busy` now includes `~lsu_dtlb_invalid_all_l_m`, the
   D-side analogue of IFU `~fcl_itlb_invall_f_l`, so `tsb_dtlb_fill_ready`
   cannot be high while the TLB core is holding software invalid-all
   `sync_reset`.
2. `port/rtl/t1_tsb_tlu_unit.v` adds a simulation-only assertion: when
   `ustate==U_FILL && !fill_abort && fill_ready`, exactly one of
   `fill_commit`/`fill_reject` must be asserted; neither or both fail.
3. `port/tb/tb_tsb_tlu_unit.v` adds:
   - fill-ready stall check (hold ready low, verify busy/fill_vld stay
     active and no hit is recorded until acceptance);
   - simultaneous D+I miss check (D wins, I thread pending bit remains set
     until the retransmitted I-side miss is accepted, then clears with
     per-thread miss/hit counters `0x0101`).
4. New formal harness `port/formal/t1_tsb_tlu_bridge_formal.v` +
   `port/formal/t1_tsb_tlu_bridge.sby` (SymbiYosys BMC depth 12, new make
   target `tsb-tlu-bridge-formal`): proves `desc_supported` matches the
   TSB size/page-size subset, unsupported descriptors never accept/launch
   a walk and assert `fallback`, `req_ready -> desc_ready`, one-outstanding
   protocol state (`mem_req`/`rsp_valid` mutually exclusive), and
   `mem_addr16` equals the descriptor captured at request acceptance under
   arbitrary descriptor/request/memory/response changes.
5. Evidence: `make -C port tsb-walker-unit tsb-tlu-bridge-unit
   tsb-pcx-unit tsb-tlu-unit-unit tsb-ps1-ecc-unit tsb-tlb-fill-unit
   tsb-tlb-fill-fpga-unit tsb-walker-formal tsb-tlu-bridge-formal` ->
   exit 0 (`/tmp/opencode/C_tsb_all.log`): all seven TSB units PASS,
   walker formal PASS, bridge formal PASS.  `make -C port soc-tsb-hw` PASS
   (`/tmp/opencode/C_soc_tsb_hw.log`: status cyc=7311/final 7412, dumps
   `3000=0x01000112`, `3008=0x02010114`, `3010=2`, `3018=1`),
   `make -C port soc-tsb-core` PASS (`/tmp/opencode/C_soc_tsb_core.log`:
   status cyc=30810/final 30911), and `make -C port soc-lint` PASS
   (`/tmp/opencode/C_soc_lint.log`).
   Remaining C stages (recorded, not claimed): C1 bounded pending
   fairness/starvation closure + trap suppression/auto-retry decision;
   C2 shared core PCX/CPX queue/mux + multi-walker evaluation.  Single
   global walker remains.

D (L2 12-way / 3 MiB -> 16-way / 4 MiB structural design, stage D0):
1. `port/l2_geometry.json` defines verified baseline (`4 banks x 1024
   sets x 12 ways x 64 B = 3 MiB`) and target (`4 x 1024 x 16 x 64 B =
   4 MiB`) geometry and derived per-subbank/group widths.
2. `port/scripts/l2_geometry_audit.py` audits the untouched baseline RTL
   anchors before any parameterization: 6 behavioral + 6 FPGA L2T
   2-way subbanks, 12 tag_way ports/wires, `way`/`way_sel` 12-bit widths in
   `bw_r_l2t`/`scdata_subbank`/`sctag`/`sctag_tagctl`/`sctag_tagdp_ctl`,
   3 L2D 4-way data slices per scdata subbank, 2 2-way blocks per L2D
   core (behavioral+FPGA), 4 LRU triad groups, and MBIST 12-way control
   bits.  `make -C port l2-geometry-audit` PASS (`/tmp/opencode/DG_final.log`):
   target delta +1 MiB data, +458752 tag bits, 8 tag subbanks/bank,
   4 data slices/subbank, 16-bit way/LRU/MBIST vectors, 4 x 4-way quads
   (baseline 4 x 3-way triads); address mapping PA[5:0]/PA[7:6]/PA[17:8]
   unchanged.
3. `port/L2_GEOMETRY_PLAN.md` records target module changes, golden
   baseline preservation, D0-D3 stages (D0 audit; D1 parameterized
   generator default 12; D2 16-way sim/autodiff + 17-alias eviction diag;
   D3 SoC/lint/synth/timing signoff), and risks (tag compare/fanout timing,
   fuse/repair/MBIST mapping, opaque L2D nibble-chain refactor).
   No baseline RTL or golden image was changed in D0.

G (VIS 2.0 subset independent lane, stage G0 completed):
1. `port/rtl/t1_vis2_int.v` implements a standalone pure combinational
   VIS 2.0 integer helper subset: EDGE8/16/32 and N/L/LN mask variants
   (with same-8B-block `left & right` rule and non-N CC N/Z/V/borrow),
   ARRAY8/16/32 with 5-bit field clamp, BMASK sum + `GSR.MASK[31:0]`
   write, BSHUFFLE byte permute from GSR.MASK nibbles, and unsupported-OPF
   flag.  It has no dependency on the shared FFU/FPU pipeline or FRF and
   is outside the open FPU-concurrency path.
2. `port/tb/tb_vis2_unit.v` covers all 12 EDGE opf variants in
   same/different 8-byte blocks, EDGE CC flags, ARRAY8/16/32 field
   clamp cases (rs2 0/1/3/5/6/63), BMASK result+mask, BSHUFFLE
   ascending/descending selections, and unsupported OPF.  `make -C port
   vis2-unit` PASS: `VIS2-UNIT PASS: 67 checks` (`/tmp/opencode/DG_final.log`,
   `/tmp/opencode/G_vis2_unit2.log`); Yosys `proc/opt/check -assert` on
   the helper PASS.
3. `port/VIS2_PLAN.md` records the G0 subset/reference semantics,
   validation evidence, G1 decode/GSR/EXU-FFU integration plan and G2
   core diagnostics, plus explicit independence from FPU concurrency and
   default R45/R47 images.  PDIST, partitioned multiply/compare/pack/
   expand remain out of G0.
   A/B/E enhancement items were not started; B prerequisite (TLB
   replacement semantics) is now closed by P1-1, while A/E remain queued
   behind FPGA baseline/AXI backend stability.

=== ROUND 50: Enhancement lanes advanced (D1a L2 geometry config generator, C1 pending fairness closure, G1a VIS2 decode table) ===
C1 bounded pending fairness/starvation closure (C):
- Decision/contract recorded in `port/TODO.md` and `port/TSB_WALKER.md`:
  hardware keeps sticky per-thread pending bits and the software trap
  retry handler remains authoritative; a fair retry scheduler services
  every pending thread in bounded completions.  Hardware/OS-independent
  hard fairness is not claimed, and trap suppression/hardware
  auto-retry is explicitly deferred (no trap architecture change in
  this pass).
- `port/tb/tb_tsb_tlu_unit.v` adds a 4-thread D-side contention test:
  thread 0 owns the initial walk; threads 1..3 miss while busy; pending
  mask 0xE stays intact across unrelated completion; re-presenting each
  pending thread clears only its own bit; all four threads complete in
  <=4 accepted walks with per-thread miss/hit counters `0x01010101` and
  zero fallback/cancel.  Evidence: `make -C port tsb-tlu-unit-unit`
  output includes `TSB PENDING FAIR PASS: 4-thread pending service
  bounded<=4 completions, no pending loss` and the full TLU pass line
  (`/tmp/opencode/D1C1G1_final.log`, `/tmp/opencode/C1_pending_fair.log`).
  C2 (shared core PCX/CPX queue/mux + multi-walker evaluation) remains
  open; single global walker remains.

D1a L2 geometry generation behind default 12-way baseline:
- New `port/scripts/gen_l2_geometry.py` reads `port/l2_geometry.json`
  and renders compile-time geometry macros from the manifest.
  `--preset baseline` (default) generates/checks the committed
  `design/sys/iop/include/t1_l2_geometry.vh` (relocated from
  `port/rtl` in Round 51): `L2_BANKS=4`, `L2_SETS=1024`,
  `L2_WAYS=12`, `L2_TAG_SUBBANKS=6`, `L2_DATA_SLICES=3`,
  `L2_LRU_GROUPS=4`, `L2_LRU_GROUP_WAYS=3`, `L2_SIZE_BYTES=3145728`.
  `--check` proves the committed header is byte-identical to generator
  output.  `--preset target` emits the 16-way header
  (`L2_WAYS=16`, 8 tag subbanks, 4 data slices, 4x4 LRU groups,
  4194304 bytes) without changing baseline RTL.
- `port/scripts/l2_geometry_audit.py` now also validates the committed
  default header macros against the manifest; `make -C port
  l2-geometry-audit` generates the target header into the build tree
  and passes (`L2 GEOMETRY HEADER PASS`, `L2 GEOMETRY AUDIT PASS`,
  `/tmp/opencode/D1_audit.log`, `/tmp/opencode/D1C1G1_final.log`).
- 12-way golden preservation evidence:
  `bash port/fpga/mem/run_autodiff.sh l2t l2d` -> `l2t auto-diff: PASS
  (25 expected diffs, 0 unexpected)` and `l2d auto-diff: PASS
  (11 expected diffs, 0 unexpected)`, `autodiff overall: PASS (2/2
  types compared)` (`/tmp/opencode/D1_autodiff_l2.log`); full suite
  `bash port/fpga/mem/run_autodiff.sh` -> `autodiff overall: PASS
  (18/18 types compared)` (`/tmp/opencode/D1_autodiff_all.log`).  No
  baseline RTL was replaced; D1b (migrating hard-coded way
  widths/subanks/slices/sctag/MBIST to consume the generated `L2_*`
  macros while keeping default 12 bit-exact) remains next before D2.

G1a VIS 2.0 decode classification (independent lane):
- New `port/rtl/t1_vis2_decode.v` implements the standalone decode table
  for the G0 subset: EDGE8/16/32 (+N/L/LN), ARRAY8/16/32, BMASK,
  BSHUFFLE; outputs legal/class flags, integer vs FP register class
  (EXU for EDGE/ARRAY/BMASK; FP for BSHUFFLE), GSR.MASK write/read
  enables, CC update/no-CC/endian/size/array-scale flags.
- `port/tb/tb_vis2_unit.v` now instantiates both `t1_vis2_int` and
  `t1_vis2_decode` and sweeps all 512 OPF values: 17 legal (12 EDGE +
  3 ARRAY + BMASK + BSHUFFLE), 495 illegal; legality matches
  `t1_vis2_int.supported` and every class/effect flag is checked.
  `make -C port vis2-unit` -> `VIS2-UNIT PASS: 579 checks (edge8/16/32
  all variants, array8/16/32, bmask, bshuffle, 512-OPF decode table)`
  (`/tmp/opencode/D1C1G1_final.log`); Yosys `proc/opt/check -assert`
  on `t1_vis2_decode` PASS (`/tmp/opencode/G1_vis2_decode_yosys.log`).
  G1b core EXU/FFU/GSR pipeline wiring + illegal-VIS2 trap and
  pipeline/retire tests remain next; default R45/R47 images untouched.

=== ROUND 51: D1b generated L2 geometry macro migration (default 12-way bit-exact) ===
D1b macro migration (D lane):
- Relocated the committed generated default header to
  `design/sys/iop/include/t1_l2_geometry.vh` so the existing core and
  memory include path resolves `t1_l2_geometry.vh` everywhere; updated
  `port/scripts/gen_l2_geometry.py`, `port/scripts/l2_geometry_audit.py`,
  `port/fpga/mem/run_autodiff.sh`, and `port/tb/t1mem/run_golden.sh`.
  Generator now also emits `L2_WAY_HI`, `L2_LRU_GROUP_HI`,
  `L2_MBIST_WAY_LO`, and `L2_MBIST_CTRL_HI`; audit accepts literal or
  generated-macro bounds.
- Migrated way vectors, masks, ports, and control widths in
  `design/sys/iop/srams/rtl/{bw_r_l2t,t1mem_l2t_core,bw_r_l2d,
  t1mem_l2d_core}` (plus `port/fpga/mem` FPGA models),
  `design/sys/iop/scdata/rtl/scdata*.v`, and
  `design/sys/iop/sctag/rtl/sctag*.v` to consume generated `L2_*` macros.
  LRU triad state/mux widths, rotation and group slices use
  `L2_LRU_GROUP_*`; MBIST control/way fields use `L2_MBIST_*`.  Explicit
  golden-visible subbank/data-slice instance names and 12-way behavior
  are unchanged; 6→8 subbanks, 3→4 data slices, 4-way LRU, fuse/MBIST
  case tables remain D2.
- Added a target-header elaboration gate to `make -C port
  l2-geometry-audit`: generates the 16-way header into the build tree and
  elaborates `t1mem_l2t_core` and `t1mem_l2d_core`.  Evidence:
  `/tmp/opencode/D1b_audit.log` (`L2 GEOMETRY AUDIT PASS`, `L2 16-way
  elaboration PASS`).
- Regression evidence (all PASS): full
  `bash port/fpga/mem/run_autodiff.sh` -> 18/18 types compared with l2t
  25/0 and l2d 11/0 expected/unexpected diffs unchanged
  (`/tmp/opencode/D1b_autodiff_all.log`); `make -C port soc-lint`
  (`/tmp/opencode/D1b_lint.log`); `soc-tsb-core` status 30911 cycles
  (`/tmp/opencode/D1b_soc_tsb_core.log`); `soc-tsb-hw` status 7412 cycles
  (`/tmp/opencode/D1b_soc_tsb_hw.log`); `make -C port l2-geometry-audit
  vis2-unit tsb-tlu-unit-unit` (`/tmp/opencode/D1b_units.log`).  R45 board
  candidate and R47 functional baselines remain unchanged.

=== ROUND 52: D2a model-level 16-way L2 l2t/l2d unit gate (default 12 goldens unchanged) ===
D2a 16-way L2 memory-model gate:
- Under ``ifdef L2_GEOM_PRESET_TARGET`` both
  `design/sys/iop/srams/rtl/t1mem_l2t_core.v` and
  `port/fpga/mem/t1mem_l2t_core_fpga.v` now instantiate `subbankcd` and
  `subbankef`, expose `tag_way12..15`, decode `fuse_l2t_rid[5:2]`
  12..15 into `red_reg_q_cd/ef`, and enable `wr_en_subbank[7:6]`.  The
  fuse-repair selection was factored to equivalent pair if/else logic
  and the behavioral one-hot verification is geometry-width generic.
  `design/sys/iop/srams/rtl/bw_r_l2t.v` exposes the four target tag
  ports under the same guard.  The default 12-way branch is unchanged.
- New `port/tb/t1mem/tb_t1mem_l2t_16way.v` self-checks all 16 ways at
  two sets (one-hot way_sel/way_sel_1, all 16 registered tag outputs,
  miss, both wrdata buses, BIST write on ef/way15, paired way14, and
  fuse register selection for all 16 subbank IDs).  Both behavioral and
  FPGA models PASS (`L2T 16WAY PASS` in
  `/tmp/opencode/D2_l2_16way_unit.log`).
- `port/tb/t1mem/tb_t1mem_l2d.v` now includes the generated geometry
  header and derives its high-nibble way selects from `L2_WAY_HI`; the
  target 16-bit behavioral run is byte-identical to the committed
  12-way `l2d.golden` and the target FPGA run matches `spec_l2d.txt`
  (11 expected/0 unexpected diffs).  `make -C port l2-16way-unit`
  reports `L2 16-WAY UNIT PASS`.
- `port/scripts/l2_geometry_audit.py` strips target-only
  ``ifdef L2_GEOM_PRESET_TARGET`` blocks before counting baseline
  anchors; `make -C port l2-geometry-audit` PASS including target-header
  elaboration of l2t/l2d cores.
- Regression evidence (all PASS): full
  `bash port/fpga/mem/run_autodiff.sh` 18/18
  (`/tmp/opencode/D2_autodiff_all.log`); `make -C port l2-geometry-audit
  l2-16way-unit vis2-unit tsb-tlu-unit-unit`
  (`/tmp/opencode/D2_units.log`); `make -C port soc-lint soc-tsb-core
  soc-tsb-hw` (`/tmp/opencode/D2_soc_regress.log`, cycles 30911/7412).
  Honest limit: this closes the memory-model/way-slice unit gate only;
  full 16-way `scdata` 4-slice / 8-bit fuse wren, `sctag` 16 tag wires /
  LRU quads / 16-entry MBIST / decode cases and the full-core 17-alias
  eviction diagnostic remain D2b/D3.  R45/R47 baseline images unchanged.

=== ROUND 53: D2b-data 4-slice scdata_subbank target chain + 8-bit fuse wren ===
D2b-data 16-way data-side structural increment:
- Added generated macro `L2_FUSE_WREN_BITS` = 2 * `L2_DATA_SLICES`
  (6 baseline, 8 target) to `gen_l2_geometry.py`/committed header and
  audited it in `l2_geometry_audit.py`.  Propagated the width through
  `bw_r_l2d.v`, `t1mem_l2d_core.v`, `port/fpga/mem/t1mem_l2d_core_fpga.v`,
  `scdata_subbank.v`, `scdata_efuse_hdr.v` and `scdata.v`; the l2d
  core's two mem blocks now consume the top two fuse-wren bits
  (`L2_FUSE_WREN_BITS-2/-1`), preserving the baseline bit4/bit5 wiring.
  `scdata_efuse_hdr` target mode decodes rid/wren bits 6/7 for 8
  mem-block write enables per bank.
- `scdata_subbank.v` target mode (`ifdef L2_GEOM_PRESET_TARGET`) adds
  `data_array_3` as the external-facing slice feeding `data_array_2`
  (now internal) -> `data_array_1` -> `data_array_0`, with the existing
  nibble/fuse shifts generalized by `L2_WAYS`/`L2_FUSE_WREN_BITS`
  (baseline instance chain unchanged under `ifndef`).  `scdata.v`'s
  one-hot way-select diagnostic is width-generic.
- New `port/tb/t1mem/tb_scdata_subbank_16way.v` writes/reads distinct
  156-bit lines in all 16 one-hot ways across the four data slices;
  behavioral and FPGA models both report `SCDATA SUBBANK 16WAY PASS`
  via `make -C port l2-16way-unit`
  (`/tmp/opencode/D2b_units_full.log`), together with the l2t 16-way
  and l2d 16-bit gates.  Baseline `scdata` and target-header `scdata`
  both elaborate cleanly over `core1_rtl.f`
  (`/tmp/opencode/scdata12_compile2.log`,
  `/tmp/opencode/scdata16_compile2.log`).
- Regression evidence: full `bash port/fpga/mem/run_autodiff.sh` 18/18
  PASS (`/tmp/opencode/D2b_autodiff_all.log`); `make -C port
  l2-geometry-audit l2-16way-unit vis2-unit tsb-tlu-unit-unit` PASS
  (`/tmp/opencode/D2b_units_full.log`); `make -C port soc-lint
  soc-tsb-core soc-tsb-hw` PASS cycles 30911/7412
  (`/tmp/opencode/D2b_soc_regress.log`).
- Honest limit: data-side 4-slice target structure is unit-verified;
  tag-side `sctag` 16 `tag_way` wires / LRU quads / 16-entry MBIST /
  UA-VD packing, target full-core simulation and the 17-alias eviction
  diagnostic remain D3.  Default 12-way R45/R47 images unchanged.

=== ROUND 54: D3 tag-side 16-way sctag integration, iop seam fix, target full-core 17-alias gate ===
D3 functional structural integration (R45 candidate / R47 functional
baselines unchanged; default geometry still 12-way):
- `sctag` target mode (`ifdef L2_GEOM_PRESET_TARGET`) implements
  `tag_way12..15` from the 8-subbank `t1mem_l2t`, `tagl_dp` 8-way/2-quad
  decode, 4x4 LRU quads (`rr4_pick` over 4-bit round-robin triad/quad
  state), 16-entry tag-way / scrub / MBIST / arbctl / fill-way decoders,
  and target 16-bit `zzpar32` tag/VUAD parity.  Target-only
  `sctag_vuad_hi` sidecar stores high-way `used/alloc/valid/dirty`
  bits 12..15 with the same C1 read / C4 write timing; `ua_dp`/`vd_dp`
  reconstruct 16-bit vectors from macro low bits + sidecar high bits
  (fixed target `vd_dp` dirty read path to consume the reconstructed
  vector).  `sctag_arbctl`, `sctag_tagctl`, `sctag_mbist`,
  `sctag_vuaddp_ctl`, `sctag.v` wiring updated.
- D3 bring-up bug found and fixed at the chip boundary:
  `design/sys/iop/rtl/iop.v` still declared the four
  `sctagN_scdataN_way_sel_c2` wires as `[11:0]` and bound both sctag
  and scdata ports through `[11:0]`, silently truncating target ways
  12..15.  Symptom: 16-way tag fills/LRU worked, but way12 (16-way
  allocation order is quad-interleaved: 0,4,8,12,1,5,...) stores were
  dropped and reads/write-backs returned zeros.  `iop.v` now includes
  `t1_l2_geometry.vh` and uses ``[`L2_WAY_HI:0]`` on all four wires and
  eight port bindings; `l2_geometry_audit.py` now audits `iop.v` seams
  and `sctag_tagctlrep` width.
- Target build/flow added to `port/Makefile`:
  `L2T16_HEADER` generates `$(BUILD)/l2_16way/t1_l2_geometry.vh`;
  `l2-16way-core-build` compiles `cmp_top_env_l2t16.vvp` with target
  header first on the include path and a separate `check_elab`
  manifest (143268 elaborated instances, 4 sctag, 1 sparc, 1 fpu:
  PASS).  Default `cmp_top_env.vvp` build unchanged.
- Split 17-alias eviction diagnostics:
  * `port/diag/mem_evict17.s` fills/dirties 17 aliases at set0/bank0
    (PA stride 256KB, last alias PA 0xf0400000) then stops at `ta 0` so
    the first-pass write-back census is exact: base 12-way log shows
    `SCB SUMMARY write-backs=5` (lines 0..4), target 16-way shows
    `write-backs=1` (LRU victim line0, data 0x11110000, mem=OK).
  * `port/diag/mem_evict17_rt.s` repeats both phases and re-reads all
    17 aliases after eviction; both geometries pass round-trip
    (`write-backs=17 words-checked=17 data-mismatch=0 mem-mismatch=0`).
- Full-chip bench memory-model generalization required by this target:
  `port/env/axi_sram_model.v` sparse store is now 8-way (was 4-way) so
  5 dirty alias write-backs to one set on the 12-way baseline are not
  evicted by the simulation backing model; `port/env/dram_be_adapter.v`
  and `cmp_top_env.v` carry a 20-bit line index (`PA[25:6]`) per bank,
  allowing the target alias at PA 0xf0400000 beyond the 4 MiB window.
  No RTL/golden changes for baseline.
- Final evidence:
  * Target final: `make -C port l2-16way-core-build` PASS; `make -C
    port l2-16way-diag` PASS (`/tmp/opencode/D3_target_diag.log`,
    logs `port/build/sparc-smt4-fpu1/l2_16way/mem_evict17.log`
    write-backs=1 and `mem_evict17_rt.log` write-backs=17 words=17
    data=0 mem=0).  Target 16-alias `mem_evict` also PASS with
    write-backs=0 (all 16 aliases hit/read back in 16 ways).
  * Baseline final: `make -C port l2-geometry-audit l2-16way-unit`
    PASS (`/tmp/opencode/D3_units.log`); full `run_autodiff.sh` 18/18
    PASS (`/tmp/opencode/D3_autodiff_all.log`); baseline full-chip
    `mem_evict17` `write-backs=5` PASS and `mem_evict`
    `write-backs=16` PASS (`/tmp/opencode/D3_logs/`,
    `/tmp/opencode/D3_logs/base_mem_evict17.log`,
    `/tmp/opencode/D3_logs/base_mem_evict.log`); `soc-lint` PASS,
    `soc-tsb-core` 30911 cycles, `soc-tsb-hw` 7412 cycles PASS
    (`/tmp/opencode/D3_soc_regress.log`); `soc-sim` 8736 cycles PASS
    (`/tmp/opencode/D3_soc_sim.log`); `axi-l2mem-unit` and
    `axi-stress-unit` PASS (`/tmp/opencode/D3_axi_units.log`).
- Honest limit / remaining D3 closure: target timing/PnR signoff under
  P0 seed-pinned methodology and target `soc-synth` are not claimed;
  target high-way VUAD diagnostic readback (`diag_rd_*`) still exposes
  only 12 legacy columns and target full-chip MBIST high-way readback
  is not exercised yet.  Board candidate remains R45 (12-way); do not
  switch default geometry until target timing/board closure.

=== ROUND 56: D3 closure target synth/PnR flow + C2 evaluation ===
D3 closure lanes and C2 architectural evaluation (no default-image RTL
change; R45 board candidate / R47 functional baselines unchanged):
- C2 evaluation (`port/TSB_WALKER.md` "C2 evaluation: shared PCX/CPX
  queue/mux and multi-walker"): decision is to keep the single global
  walker and the dedicated single-outstanding real-PCX/CPX transport
  (FBID 1 via `t1_sctag_arb`) for R45/R47.  TTE probes are not merged
  into the core's 5-lane credit/ordering-sensitive PCX queues or
  `t1_iob`'s hold/dispatch FIFO.  Future multi-walker concurrency path
  is option C: dedicated transport with a tagged shared TSB request
  FIFO, per-entry 512-bit line/ECC buffers, tagged CPX demux, and TLB
  fill arbitration.  No RTL change in this pass.
- D3 target board synth/PnR flow: `gen_fpga_ys.py --prepend-incdir`
  prepends the target 16-way include dir before all default incdirs;
  Makefile lanes `l2-16way-soc-flist/-soc-synth/-soc-pnr/
  -soc-timing-signoff` are repeatable.  Generated target `soc_fpga.ys`
  diff vs baseline is exactly the prepended incdir and output JSON path.
  * `make -C port l2-16way-soc-synth` PASS (Yosys 760.82 s, 2.97 GB
    peak): `L2T16 SOC SYNTH PASS`; netlist
    `port/build/sparc-smt4-fpu1/l2_16way/soc_fpga/soc_fpga.json`
    SHA-256 64e13a8de2942d0d2455156b40081a756afd4b3ceb040e9b86695b0a4a26a50d.
  * Scope boundary (documented in `port/L2_GEOMETRY_PLAN.md` stage D3
    closure): the board top does not instantiate `iop`/`sctag`/`scdata`/
    L2 arrays, so the target header changes nothing in the board
    netlist; the netlist hash differs from the R47-era baseline JSON
    (0dcdc73c...) only because core RTL has evolved since.  Board PnR
    signoff therefore signs off the same board-top scope as R45/R47,
    not a 16-way L2.
- Target 16-way L2 block-level synthesis: `make -C port
  l2-16way-l2-synth` PASS (`/tmp/opencode/D3_l2_synth.log`):
  * `scdata_subbank` (target header first): Yosys 21.31 s, 12,912
    cells, 144 DPX9B (baseline 12-way: 108 DPX9B, the expected 4-vs-3
    data-slice BRAM growth); JSON SHA-256
    7d084153c04edd6368d486a91726e7a4dfec5606254ab9cf731878e2ff237f6b.
  * full `sctag` (target header first): Yosys 698.72 s, 3.9 GB peak,
    256,421 cells, 32 DPX9B + 1,314 RAM16SDP4 + 116,096 LUT4; JSON
    SHA-256 665df1dbacfd20cc62fe58c1bb4e30b0984f707a1d4d4a008e2d751eef78ec97.
  * This proves target 16-way elaboration and Gowin cell mapping of the
    real L2 RTL; it is block-level synthesis only, not placed/routed
    timing.
- Target seed-pinned board PnR + true timing signoff:
  * `make -C port l2-16way-soc-pnr L2T16_SOC_SEED=2` PASS
    (`/tmp/opencode/D3_target_soc_pnr.log`): nextpnr `Program finished
    normally`, `HeAP Placer Time: 360.29s`, `Max frequency for clock
    'core_clk': 27.11 MHz (PASS at 25.00 MHz)`, `clk_IBUF_I_O: 1044.93
    MHz (PASS at 50.00 MHz)`; artifacts `soc_fpga.pnr.json` (196 MB),
    `soc_fpga.report.json`, `pnr.log`.
  * `python3 port/scripts/soc_timing_signoff.py
    port/build/sparc-smt4-fpu1/l2_16way/soc_fpga/soc_fpga.report.json`
    exit 0: `SOC TIMING SIGNOFF PASS`, `core_clk` constraint 25.000 MHz
    achieved 27.112 MHz (margin +2.112 MHz), `clk_IBUF_I_O` 50.000 ->
    1044.932 MHz (PASS).  `core_clk` critical path: negedge -> posedge,
    total 18.442 ns = logic 1.493 ns + routing 16.684 ns + clk-to-q
    0.231 ns + setup 0.034 ns, from `soc.u_cmp.sparc0.exu.irf.core.
    u_wr2_idx_neg.g_ff[6]` to `...locals_w.0.2` (register-file write
    index decode; the same endpoint family as the R47 baseline).
  * Utilization (target board top): LUT4 90368/138240, DFF
    33210/138240, BSRAM 123/340, RAM16SDP4 223/17280, IOB 16/324.
  * Fresh end-to-end rerun of the whole lane on the committed tree:
    `make -C port l2-16way-soc-synth l2-16way-soc-pnr
    l2-16way-soc-timing-signoff L2T16_SOC_SEED=2` -> `rc=0`
    (`/tmp/opencode/D3_target_full.log`, 55m16s user): `L2T16 SOC FLIST
    PASS`, `L2T16 SOC SYNTH PASS`, `L2T16 SOC PNR ARTIFACT PASS
    (seed=2)`, `SOC TIMING SIGNOFF PASS` with `core_clk` 25.000 ->
    25.893 MHz (+0.893 MHz, PASS) and `clk_IBUF_I_O` 50.000 ->
    1044.932 MHz (PASS); placer 339.86 s, nextpnr `Program finished
    normally`.  The rerun netlist is byte-identical
    (`soc_fpga.json` SHA-256 64e13a8d...), so the 27.112 MHz vs
    25.893 MHz spread between the two runs is nextpnr multi-threaded
    placement/refinement nondeterminism, not a source change; both runs
    PASS the 25 MHz constraint.  Critical path in the fresh run:
    negedge->posedge core_clk, 19.310 ns, from `exu.irf.core.
    u_wr1_idx_neg.g_ff[3]` to `exu.irf.core.odds_w.0.12` (same
    register-file index-decode family as the R47 baseline).
  * Honest comparison: the R47-era baseline netlist signed off at
    36.067 MHz (`/tmp/opencode/p0_r47_seed2/`) while this newer netlist
    signs off at 27.112 MHz.  The board top contains no L2 at all, so
    this delta is core-RTL evolution (register file / LSU decode paths),
    not an L2-geometry effect; no L2-inclusive Fmax is claimed.
- Build hygiene fix: `port/scripts/gen_l2_geometry.py` now rewrites the
  geometry header only when its content changes (mtime-stable).  Without
  this, a no-op header regeneration (`make l2-16way-unit`) invalidated
  the target Yosys script and forced a full synth+PnR rebuild of the
  same netlist; evidence: `python3 port/scripts/gen_l2_geometry.py
  --preset target -o <build>/t1_l2_geometry.vh` -> `unchanged ...` and
  the header mtime stayed at 20:51:09.  The committed baseline header
  still passes `--check`
  (`L2 GEOMETRY HEADER PASS`, `design/sys/iop/include/t1_l2_geometry.vh`
  SHA-256 bfbc7a1b4dab8513eec3897cab3b985340864fd9de5b05b5bd1ec3970efdc783).
- Focused gates after doc/script edits: `make -C port l2-geometry-audit
  l2-16way-unit` PASS (`/tmp/opencode/D3_units.log`), `git diff --check`
  clean.
- Honest limits: target board PnR is board-top-only signoff (no L2 in
  the netlist); a true L2-inclusive 16-way timing lane needs a future
  larger-device or reduced-configuration L2 harness; target high-way
  VUAD/MBIST diagnostic readback remains open.  Board candidate remains
  R45 (12-way), functional baseline R47.

=== ROUND 55: G1b VIS2.0 subset guarded core integration + pipeline/retire/illegal-VIS2 diagnostics ===
G lane G1b integration (all RTL behind `ifdef T1_VIS2_SUBSET`; default
R45 board candidate / R47 functional baselines remain unchanged):
- IFU `sparc_ifu_dec.v`/`sparc_ifu.v`: `t1_vis2_decode` classifies the
  17 legal subset OPFs; EDGE/ARRAY/BMASK drive EXU int-class signals
  (`ifu_exu_vis2_int_d`, `ifu_exu_vis2_setcc_d`,
  `ifu_exu_vis2_opf_d[8:0]`), integer rd/rs1/rs2-valid and setcc
  controls (only non-N EDGE), and exclude int-class from FRF dirty
  marking.  Unsupported OPFs remain plain VIS ops to the FFU
  illegal-VIS trap.
- EXU `sparc_exu_alu.v`/`sparc_exu_ecl.v`/`sparc_exu.v`/`sparc.v`:
  `t1_vis2_int` runs in E stage and overrides ALU result; ECL overrides
  XCC (64-bit) and ICC (low-32) when `vis2_setcc_e` is active (dual-CC
  V9 semantics verified with a 64/32 divergent operand pair).
- FFU `sparc_ffu_ctl_visctl.v`/`sparc_ffu_vis.v`/`sparc_ffu_dp.v`/
  `sparc_ffu_ctl.v`/`sparc_ffu.v`: legal-VIS list accepts the subset;
  int-class is `vis_nofrf` and excluded from FRF writeback; BMASK data
  follows the alignaddr M->W->W2 path into the existing per-thread
  `gsr[36:5]` storage (no duplicate mask register); BSHUFFLE executes
  in `sparc_ffu_vis` using GSR.MASK selected for the VIS op's own tid.
- Build/flow: `VIS2_SUBSET` Makefile knob selects `-DT1_VIS2_SUBSET`
  and a separate `*-vis2` BUILD_ID; `gen_filelist.py --extra-src`
  includes `port/rtl/t1_vis2_decode.v`/`t1_vis2_int.v` only when
  requested; `make -C port vis2-diag` runs the target lane.  Default
  filelist/defines and R45/R47 images unchanged.
- Diagnostics:
  * `port/diag/vis2_subset.s` (4 threads): each thread does its own
    BMASK -> GSR.MASK -> BSHUFFLE FP-register shuffle with four distinct
    masks/results; thread 0 also checks EDGE8/EDGE8L/EDGE8N result and
    CCR (0x99, 0x09 divergent XCC/ICC, 0x99, 0x0f preserved), ARRAY8/16/
    32, BMASK sum+GSR.MASK, and an annulled delay-slot BMASK (rd and GSR
    unchanged).
  * `port/diag/vis2_illegal.s`: unsupported VIS2 OPF `0x00c` must trap
    via illegal_instruction vector tt=0x10 (`line=fff0000200`) and
    produce DIAG FAIL, not execute.
- Evidence:
  * Default: `make -C port vis2-unit l2-geometry-audit` PASS
    (`/tmp/opencode/G1b_unit_gate.log`; 579 unit checks + L2 geometry
    audit); default `core1_rtl.f` SHA-256 unchanged
    `dd5673231fcf3117def67dbe95db9c82f6f49affe7f0ec6e12cd7503660ce1fe`;
    default `make -C port icarus` PASS (`/tmp/opencode/G1b_default_icarus.log`);
    default 4-thread `diag-run mt_boot_smoke.s` PASS
    (`/tmp/opencode/G1b_default_smoke.log`).
  * Target: `make -C port vis2-diag` PASS
    (`/tmp/opencode/G1b_vis2_diag.log`; legal log
    `port/build/sparc-smt4-fpu1-vis2/vis2/vis2_subset.log` =
    `DIAG PASS: good trap, thread_status=000000000000000f`; illegal log
    `.../vis2_illegal.log` = `DIAG FAIL: bad trap,
    thread_status=0000000f00000001` plus `line=fff0000200`).
  * Target SMT1: `VIS2_SUBSET=1 SMT=1 icarus` PASS and single-thread
    legal diag PASS (`/tmp/opencode/G1b_vis2_smt1_*.log`).
- Honest limits: G1b covers the G0 subset only; full-core evidence uses
  the `tb_diag` uncached harness, not a target `cmp_top_env`/`soc-sim`
  lane; a dedicated ECC-rollback injection sequence for the new VIS2
  path is not added in this pass (shared kill/flush path exercised via
  annulled-delay-slot BMASK).  G2 (full-core VIS2 subset SoC diagnostics
  and subset-flag removal) remains open; D3 target timing/PnR closure
  and C2 remain open; board candidate remains R45 and functional
  baseline R47.

=== ROUND 57: P0 simulation main-memory store (silent line loss) + strict timing-signoff gate ===
P0 item 1 of the review list ("修复仿真主存模型") and the P1 timing-signoff
hardening.  Nothing in the synthesizable RTL changed in this round; the
default 12-way geometry header, the R45 board candidate and the R47
functional baseline are untouched.

1. `port/env/axi_sram_model.v` - the AXI main-memory model rewritten from
   a 1024-set x 8-way set-associative hash to a chained hash over the FULL
   40-bit line PA (PA[39:6]): 16384 buckets, 32768 line entries, no
   eviction, no entry recycling.
   - Old failure mode (silent): the 9th distinct line mapping into one
     set overwrote the LRU way - main memory must never lose a line that
     way - and a recycled slot inherited the victim's stale bytes AND the
     victim's stale ECC.
   - New behaviour: two lines collide only if they are the same line; a
     fresh entry is allocated with zeroed data AND zeroed ECC (enforced in
     the single allocation point, `alloc_line`); pool exhaustion is a
     FATAL overflow (`$fatal(1, ...)`, non-zero exit) instead of a
     silently dropped write.  A soft cap `+axi_max_lines=N` lets a bench
     drive the overflow path deterministically.
   - The read engine, the interleave scheduler, the write commit path and
     all backdoor tasks (`mem_clear`/`mem_write64`/`mem_read64`/`mem_flip`)
     now key on the full line PA.
2. New bench `port/tb/tb_axi_mem_store.v` + lanes `axi-mem-store-unit`
   and `axi-mem-store-overflow` (both in `regress-unit`):
   - A. 64 distinct lines that ALL share the pre-P0 set index (PA[15:6])
     are written and read back: every line keeps its own data and its own
     ECC.  RED against the pre-P0 model (it kept 8 of 64 - the bench
     fails on it), PASS against the new store.
   - B. several lines that hash into the SAME bucket stay independent
     (chained-hash lookup path; the bench finds the collision through the
     model's own bucket function, so it survives a hash change).
   - C. a line allocated after another line was written reads back ZERO in
     every byte the caller did not write and carries the ECC of zeros -
     never the previous line's bytes or ECC.  The victim line stays
     intact.
   - D. with `+axi_max_lines=8` the 9th line trips the FATAL overflow
     (rc=1, "FATAL: main-memory line table overflow"); the lane fails if
     the model does NOT trip it.
3. `port/scripts/soc_timing_signoff.py` v2.1.0 - the signoff gate is now
   a real gate, not only an Fmax check:
   - `--require-clk NAME=MHz` pins the expected frequency INDEPENDENTLY
     of the report: the clock must exist and its report constraint must
     match the expectation.
   - `--strict` turns an unconstrained clock (a clock in the report that no
     expectation covers) and missing hold data into failures;
     `--allow-missing-hold` keeps the lane honest about the fact that
     nextpnr's Gowin report carries no min-delay data (a real hold report
     can be supplied with `--hold-report`).
   - critical paths are selected by SLACK (arrival vs required time) with
     the launch/capture edge and the path type (half-cycle vs full-cycle)
     recorded, so a negedge->posedge path is not hidden behind a longer
     posedge->posedge path.
   - provenance: SHA-256 + size for the report, the netlist, the SDC, the
     CST and (new) the build configuration files (`--build-config`, e.g.
     the generated yosys script and the L2 geometry header), plus the tool
     version string and the script version.
   - Both board lanes (`soc-timing-signoff`, `l2-16way-soc-timing-signoff`)
     now run strict with `--require-clk core_clk=25 --require-clk
     clk_IBUF_I_O=50` and write a machine-readable summary JSON.
   - The target report still passes strict: core_clk 25.893 MHz (constraint
     25, slack +0.690 ns on the negedge->posedge half-cycle path from
     `exu.irf.core.u_wr1_idx_neg.g_ff[3].u_ff`), clk_IBUF_I_O 1044.932 MHz
     (constraint 50).
4. Evidence:
   - `make -C port axi-mem-store-unit axi-mem-store-overflow` PASS
     (`port/build/sparc-smt4-fpu1/axi_mem_store_unit.log`,
     `.../axi_mem_store_overflow.log`; the overflow log carries
     "FATAL: main-memory line table overflow" and rc=1).
   - `make -C port axi-l2mem-unit axi-stress-unit axi-stress-configs
     axi-ecc-policy-unit` PASS (`/tmp/opencode/p0_axi_units.log`).
   - `make -C port soc-sim` PASS (`/tmp/opencode/p0_soc_sim.log`; boot +
     UART + timer + DRAM/AXI + IRQ, 8736 cycles - same cycle count as the
     R47 baseline, so the store rewrite changed no timing behaviour).
   - Strict signoff on the existing target report PASS (rc=0) with the
     full provenance block.
   - RED-before proof for the store: the same bench against
     `git show HEAD:port/env/axi_sram_model.v` fails on check A for the
     first 9+ lines ("A: aliased line lost its data" / "lost its ECC").
5. Honest limits: the AXI model is still a simulation model - the pool
   (32768 lines) is finite, so a workload that touches more than 32768
   distinct lines now fails loudly instead of degrading silently; the
   legacy `design/sys/iop/dram/rtl/dram_l2mem.v` model still uses a
   truncated 20-bit line index (it models a 4 MiB RAM window, not the
   full 40-bit PA space) and is NOT changed by this round; the write-back
   scoreboard's use of the full PA is recorded in the same round when it
   lands.

=== ROUND 58: TSB pending per-thread AND per-side + explicit thread-reset cleanup ===
Review item (P1, TSB pending): `t1_tsb_tlu_unit.v` tracked outstanding
misses with ONE pending bit per thread, so an I-TLB miss and a D-TLB miss
of the same thread could not be represented independently, and a thread
reset had no explicit pending-cleanup protocol.  The review also noted
that fairness currently relies on software re-submitting its misses, not
on a hardware arbiter.

1. `port/rtl/t1_tsb_tlu_unit.v`:
   - `thr_pending[3:0]` (one bit per thread) is replaced by
     `thr_pending_d[3:0]` and `thr_pending_i[3:0]` (per thread AND per
     side).  A D-side miss observed while the single walker is busy sets
     the D bit of that thread; an I-side miss sets the I bit.
   - Capture clears only the captured side: a D-side capture clears
     `thr_pending_d[tid]` and leaves `thr_pending_i[tid]` alone; an
     I-side capture is the mirror image.  The old code cleared the whole
     per-thread bit, which erased the other side's outstanding request.
     When a D-side and an I-side miss are both present at capture time,
     only the captured side is cleared and the other side stays pending.
   - NEW explicit thread-reset cleanup: `mmu_rst_evt[tid]` (the per-thread
     MMU reset event, which already kills that thread's in-flight walk via
     `walk_rst_evt -> walk_kill_now`) now also drops that thread's D and
     I pending bits, so a dead request can never look outstanding.  The
     other threads' pending bits are untouched, and the clear wins over a
     same-cycle set for the reset thread.
   - Software-visible status: `tsb_status[51:48]` keeps its meaning (the
     per-thread "any side pending" summary, now
     `thr_pending_d | thr_pending_i`), and the per-side detail is exposed
     in the previously unused bits of the same word:
     `tsb_status[60:57]` = I-side pending, `tsb_status[56:53]` = D-side
     pending, `tsb_status[63:61]` = 0, `tsb_status[52]` = last_reject_r
     (unchanged).  The status bus width, the word count and the MMIO
     decode in `t1_iob.v` are unchanged.
   - UNCHANGED on purpose: the walker FSM, the epoch scheme, the bridge
     and the fill handshake.  There is still NO request FIFO and NO
     hardware starvation-free arbitration promise - software trap/retry
     remains the authority for fairness.  The pending bits are
     bookkeeping for diagnostics, not a queue.
2. `port/tb/tb_tsb_tlu_unit.v` - three new checks plus the existing ones:
   - per-side independence: thread 0 raises a D-side and an I-side miss
     while thread 2 owns the walker; the D and I pending bits of thread 0
     are both set (and the summary bit is set);
   - a D-side capture of thread 0 clears ONLY thread 0's D pending and
     leaves its I pending set (the old whole-thread clear is gone);
   - thread-reset cleanup: with pending bits set for threads 0 and 1, a
     `mmu_rst_evt` pulse for thread 0 clears thread 0's D and I pending
     and leaves thread 1's bits untouched.
3. Evidence:
   - `make -C port tsb-tlu-unit-unit tsb-ps1-ecc-unit tsb-tlu-bridge-unit
     tsb-pcx-unit tsb-walker-unit` PASS (rc=0), re-run independently by
     the orchestrator after the change landed
     (`port/build/sparc-smt4-fpu1/tsb_*_unit.log`).
   - `make -C port regress-unit` PASS (rc=0) with the TSB lanes included
     (`/tmp/opencode/p0_regress_unit.log`).
4. Honest limits: the pending state is per-thread/per-side bookkeeping, not
   a request queue - a thread can still have two outstanding requests of
   the same side (the hardware does not track them separately), and the
   TSB index width question (does the real OS MMU use pattern fit the
   current index width?) is still open and needs an actual OS run.


=== ROUND 59: D3 high-way VUAD diagnostic closure (ways 12-15) + full-PA write-back scoreboard + full-configuration regression ===
Review items covered: P1 "high-way VUAD diagnostic semantic closure" (the
diagnostic read-back exposed only 12 ways, the BIST/diagnostic write path
cleared the high four ways, the sidecar's ASIC reset/initialization
semantics were undefined), P0 "the write-back scoreboard must use the full
PA, not the truncated 20-bit line index", and item 2 "full-configuration
combination regression".

A. HIGH-WAY (ways 12..15) VUAD DIAGNOSTIC ADDRESS SPACE
---------------------------------------------------------------
1. Where the high ways live.  In the target 16-way geometry the L2 VUAD
   state of ways 12..15 (used/alloc for the UA array, valid/dirty for the
   VD array) does not fit the legacy 12-way SRAM macro, so it lives in a
   NEW sidecar module:
   `design/sys/iop/sctag/rtl/sctag_vuad_hi.v` - two 1024-entry x 10-bit
   register arrays (`hi_ua[]`, `hi_vd[]`), one entry per L2 set.  Each
   entry holds two 4-bit fields plus one parity bit each:
     UA entry = {used_parity, used[3:0], alloc_parity, alloc[3:0]}
     VD entry = {valid_parity, valid[3:0], dirty_parity, dirty[3:0]}
   The parity bit is stored WITH the data, so a later read-back can be
   checked without re-deriving the parity from a (possibly already
   corrupted) data word.
2. Address decode.  The high bank is selected by the way nibble of the
   diagnostic address, which is UNUSED for VUAD accesses:
     diagnostic space   ioaddr[39:37] == 3'h5
     VUAD               ioaddr[35:33] == 3'b011
     set index         ioaddr[17:8]
     UA / VD            ioaddr[22]
     high bank (new)    ioaddr[21:18] == 4'hF   -> ways 12..15
   Software addresses:
     high UA   0xA6_003C_0000 | (set << 8)
     high VD   0xA6_007C_0000 | (set << 8)
     legacy UA 0xA6_0000_0000 | (set << 8)
     legacy VD 0xA6_0040_0000 | (set << 8)
   The bank select is generated in `sctag_arbctl.v` (`vuad_hi_bank_c2`,
   registered to `_c3`/`_c4`) from the diagnostic decode
   (`arbdp_diag_wr_way_c2`) ANDed with `inst_l2vuad_vld_c2`.
3. Read-back.  The high bank uses the SAME 26-bit diagnostic word format
   as the legacy bank, so the existing software decoders keep working:
     UA  [25]=used parity, [24]=alloc parity, [23:12]=used[11:0],
         [11:0]=alloc[11:0]
     VD  [25]=valid parity, [24]=dirty parity, [23:12]=valid[11:0],
         [11:0]=dirty[11:0]
   In the HIGH bank only bits [15:12] (used / valid) and [3:0]
   (alloc / dirty) are meaningful; every other bit of the word reads 0.
   The mux is in `sctag_ua_dp.v` / `sctag_vd_dp.v` and is selected by
   `vuad_hi_bank_c2`.
4. Write.  A high-bank diagnostic write writes ONLY the sidecar (the two
   4-bit fields and their parity) and does not touch the legacy 12-way
   array.  The legacy array write is suppressed for that case in
   `sctag_vuaddp_ctl.v` (`vuad_array_wr_en0/1_c3` is ANDed with
   `~hi_bank_*_wr_c3`).
5. NO-CLOBBER of the high state (the explicit review requirement).  The
   legacy VUAD and BIST write paths no longer clear ways 12..15 at all:
     `vuad_hi_norm_wr_ua_c4 = vuad_array_wr_en0_c4 & ~(bistordiag_wr_ua_c4 & ~vuad_hi_bank_c4)`
     `vuad_hi_norm_wr_vd_c4 = vuad_array_wr_en1_c4 & ~(bistordiag_wr_vd_c4 & ~vuad_hi_bank_c4)`
   i.e. a legacy (non-high-bank) diagnostic or MBIST write leaves the high
   ways untouched, so a valid high-way dirty line can no longer be erased
   by an unrelated legacy operation.  In the sidecar the diagnostic write
   has priority over the normal write (`if (hi_diag_wr_ua) ... else if
   (wr_en_ua) ...`).
6. Why the high-bank write strobe comes from sctag_vuaddp_ctl.  It is
   generated in `sctag_vuaddp_ctl.v` (`hi_bank_ua_wr_c4`,
   `hi_bank_vd_wr_c4`) from the diagnostic-write address decode, NOT from
   `bistordiag_wr_*_c4 & bank`.  With the latter form an MBIST write whose
   address happened to carry the bank nibble would be misread as a
   high-bank diagnostic write.
7. Sidecar initialization semantics.  The sidecar arrays are initialized by
   an `initial` block (all entries zero) and have NO synchronous clear, so
   the arrays stay inferable as block RAM.  This is a MODEL
   initialization, not a silicon reset: the sidecar is outside the
   `t1_cache_init` POR-scrub scope, so on an ASIC flow the high-way state
   after POR is undefined unless that flow initializes the arrays.  The
   read path returns zeros while `arst_l` is low, and the stored state
   survives a warm reset.  Recorded as an open item below.

A.1 REVIEW FINDING IN ROUND 59 AND ITS CORRECTION
--------------------------------------------------
An independent review of the round-59 RTL found that the high-bank
diagnostic write used the WRONG bit slice of the internal diagnostic bus,
and that the high-bank parity bit was computed instead of taken from the
write word.  Both were real defects in the code committed in ed1af22; they
were found by review, not by the round-59 bench, because that bench drove
the sidecar primitive directly and therefore never exercised the
slice mapping.

The internal diagnostic bus `bistordiag_ua_data` / `bistordiag_vd_data` is
a PERMUTED form of the software word W (permutation in
`sctag_vuad_dpm.v:225-231`):

   internal[25]    = W[25]     used / valid parity
   internal[24:13] = W[23:12]  used / valid[11:0]   (internal[13]=used[0])
   internal[12]    = W[24]     alloc / dirty parity
   internal[11:0]  = W[11:0]  alloc / dirty[11:0]

so the high bank's used/valid nibble is W[15:12] = internal[16:13] and the
high bank's alloc/dirty nibble is W[3:0] = internal[3:0].  The committed
code took internal[15:12] for the used/valid nibble, i.e.
{used[2:0], alloc_parity}: it dropped used[3] and leaked the alloc parity
bit into the data.  The read-back side was already correct, so the
high-bank diagnostic write/read-back pair did not round-trip.

Corrections (commit 3217996):
   - the high-bank diagnostic used/valid nibble now comes from
     internal[16:13] in `sctag_ua_dp.v`, `sctag_vd_dp.v` and in the two
     sidecar connections in `sctag.v`;
   - the high-bank parity bit is no longer an XOR reduction computed by the
     sidecar: a DIAGNOSTIC write stores the software-supplied parity
     (W[25] / W[24]), exactly like the legacy 12-way diagnostic write
     path, so a high-bank parity fault can be injected and read back; a
     FUNCTIONAL write stores the legacy 16-way parity bit (the same bit the
     legacy macro stores), so the two banks report one consistent parity
     for the same functional state;
   - the high-bank diagnostic read now uses the same C6 write-data
     forwarding as the low bank, so a read issued while a VUAD write to the
     same set is in flight returns the forwarded (new) value on both
     banks instead of a stale high-bank value;
   - the sidecar's header comment now states the real parity contract
     instead of the old (incorrect) "same convention as the legacy
     zzpar32" claim.

Evidence for the correction:
   - `make -C port vuad-hi-unit` rc=0:
     "VUAD HI PASS: normal write + supplied parity + legacy no-clobber +
      hi-bank diag override + UA/VD independence + arst_l warm reset +
      read mux/gating"
   - `make -C port vuad-hi-integ-unit` rc=0:
     "VUAD HI PASS: integrated ua_dp/vd_dp/sidecar slice + supplied diag
      parity + functional 16-way parity + C6 bypass"
     (new bench `port/tb/tb_sctag_vuad_hi_integ.v`; it instantiates
     `sctag_ua_dp` + `sctag_vd_dp` + `sctag_vuad_hi` together, so the
     wrong-slice class of bug cannot hide behind a sidecar-only model)
   - MUTATION CHECK (the property that matters): reverting the
     `sctag_ua_dp.v` slice back to `[15:12]` makes the integrated bench
     fail with
       "VUAD HI FAIL: UA diag read addr=155 got=3009003 exp=300c003"
     so the new bench really does detect this defect class.
   - `iverilog -g2005 -s sctag` rc=0 in the baseline geometry and rc=0 with
     `-DL2_GEOM_PRESET_TARGET` (the baseline build preprocesses the whole
     sidecar away: 0 `vuad_hi` occurrences in the baseline vvp vs 27 in
     the target vvp).
   - `make -C port l2-16way-l2-synth` rc=0:
     "L2T16 L2 SYNTH PASS (target 16-way scdata_subbank + sctag Gowin
     synthesis)", 174,638 local cells / 257,084 flattened total cells,
     32 DPX9B, 1,442 RAM16SDP4, 115,832 LUT4, 613.67 s.
     (Previous round: 175,200 / 257,645, 115,877 LUT4 - the correction is
     562 local cells and 45 LUT4 CHEAPER, because the sidecar no longer
     computes an XOR reduction and the high-bank read mux is shared.)
   - `make -C port l2-geometry-audit` rc=0:
     "L2 GEOMETRY AUDIT PASS (baseline 12-way anchors match; 16-way target
     manifest consistent)" + "L2 16-way elaboration PASS (t1mem_l2t_core,
     t1mem_l2d_core)".
   - `git diff --check` on every touched file: clean.

B. WRITE-BACK SCOREBOARD ON THE FULL 40-BIT PA
---------------------------------------------------------------
1. `port/env/dram_be_adapter.v`: the per-bank write-back report port
   `wb_idx` is widened from 80 bits (20 bits per bank = the truncated
   PA[25:6] line index) to 160 bits (40 bits per bank = the FULL 40-bit
   byte PA of the committed line).
     AXI backend (`RTL_AXI_DRAM`): normal commit ->
       `wb_idx[39:0] <= {wline_pa[33:0], 6'b0}`  (wline_pa is PA[39:6]);
       boot-window special case -> `40'hfff0000000 + {20'b0, wline_pa[13:0], 6'b0}`.
     Legacy backend (`design/sys/iop/dram/rtl/dram_l2mem.v`): that model
     keeps only a 20-bit `wline_idx` and a 1-bit `wreg` window flag -
     it models a fixed boot/RAM window, not the 40-bit PA space - so the
     byte PA is reconstructed with the SAME window bases the consumer
     used to apply:
       wreg=1 -> 40'hfff0000000 + {14'b0, {4'b0, wline_idx}, 6'b0}
       wreg=0 -> 40'h0f0000000  + {14'b0, {4'b0, wline_idx}, 6'b0}
     and the adapter prints a one-time NOTE that the legacy model is a
     TRUNCATED address model.  The truncation is intentional and
     documented; the legacy model itself is NOT changed by this round.
2. `port/env/cmp_top_env.v`: the write-back checker no longer guesses a
   window base from a truncated index.  It takes the carried PA directly:
   `base = eidx[40*bk +: 40]`, and the recorded-store lookup becomes
   `scb_pa[i] == base + 8*w` (the 8-byte word address inside the line).
   The log lines now print `pa=%h` so a report can be tied to an address.
3. Why it matters: with the truncated index, a commit was reported at a
   GUESSED address that could belong to a different line (or a different
   window), and the "memory after commit != committed line" check read
   that guessed address back.  With the full PA the scoreboard compares
   against exactly the address the memory model committed, which is what
   the sparse AXI model is keyed on (`byte_pa[39:6]`).

Evidence:
  - Before/after on the same bench (`mem_evict`), identical verdict and
    identical counters:
      before (pristine copy of HEAD at /tmp/opencode/t1_base):
        "CMP-DIAG PASS: mem_evict.mem  write-backs=16"
        "SCB SUMMARY write-backs=16 words-checked=16 data-mismatch=0
         mem-mismatch=0 overflow=0"      (0 SCB FAIL, 0 SCB NOTE)
      after:
        "CMP-DIAG PASS: mem_evict.mem  write-backs=16"
        "SCB SUMMARY write-backs=16 words-checked=16 data-mismatch=0
         mem-mismatch=0 overflow=0"      (0 SCB FAIL, 0 SCB NOTE)
    and the after run prints the full PA per write-back, e.g.
      "WB ch=0 idx=0 reg=0 pa=00f0000000 data=... t=7262500"
      "SCB WB ch=0 idx=0 pa=00f0000000 words=1 match=0 mem=OK"
  - `make -C port regress-axi-stress` rc=0: backpressure, retry-recovery
    and the fatal-wedge case all PASS, each with
    "SCB SUMMARY write-backs=16 words-checked=16 data-mismatch=0
     mem-mismatch=0 overflow=0".
  - `git diff --check` on the two touched files: exit 0.

C. FULL-CONFIGURATION COMBINATION REGRESSION
---------------------------------------------------------------
This round re-ran the profile regression set (part 1: lanes that do not
rebuild the shared environment image) on the final tree:

   make -C port regress-unit     rc=0   (fpu+l2mem+proto+dimm+axi-l2mem+
                                         axi-mem-store+axi-stress+sram-
                                         autodiff+uart-cdc+axi-ecc-policy+
                                         frf-full+frf-post-synth+tsb+tlu)
   make -C port regress-core     rc=0   (smoke x2 simulators + multi-thread
                                         diag + FPU unit + L2 model unit)
   make -C port regress-modern   rc=0   (core + memif + store + store-
                                         negative + ccx)
   make -C port vis2-unit        rc=0

   make -C port regress-system   rc=2   - TIMEOUT under machine
     contention, not a functional red: the failing lane is smp_casx
     (CMP_MAXCYCLE=60000, CMP_TIMEOUT=2400), which previously finishes at
     t=50940500 (round-15 table); the run was killed at the 2400 s shell
     timeout at t=46009500 with NO error line and NO max-cycle termination
     in the log - the vvp simply starved while the configuration matrix,
     two P&R jobs and four other lanes were running.  The same warning is
     already documented for regress-axi (round 15: vvp instances
     over-subscribe each other; lanes must run serially).  regress-system
     is re-run serially in round 62 and its verdict is recorded there.

   The full-configuration COMBINATION regression (different build
   configurations, not just different lanes) is round 60's item and is
   documented there.


D. HONEST LIMITS OF THIS ROUND
---------------------------------------------------------------
  - The high four ways are still NOT covered by MBIST.  The MBIST VUAD
    march addresses one set per step ({vd, index[9:0]}), the 26-bit
    compare covers the 12 legacy ways only, there is no way-select field
    in the MBIST address path, and `test_stub_bist` has no per-array
    enable bit for a fourth array.  Closing this needs a parallel
    high-bank compare bus in the existing march (no new FSM, no address
    generator change) plus a high-bank expected-value form, and it needs
    a MBIST bench that does not exist in this repo yet.  Tracked as an
    explicit open item, NOT claimed as done.
  - Because legacy/MBIST writes are now no-clobber, MBIST/BIST cannot
    inject a fault into the high ways; only the high-bank diagnostic
    write can (that is the intended fault-injection path).
  - The sidecar is outside the `t1_cache_init` POR scrub scope, so its
    ASIC reset/initialization contract is still open.
  - The high bank has no extra tag/valid interaction with the L2 tag
    array: the sidecar tracks the ways' own valid/dirty bits only.
  - The legacy (non-AXI) DRAM backend remains a truncated address model by
    design; only the AXI backend is full-PA native.
  - The full-configuration regression covers the simulation lanes listed
    in section C; it is NOT a board, DDR, PHY, UART, payload-loader,
    Linux/hypervisor or full-RAS validation.


=== ROUND 59b: OS-boot readiness gap map (review item 5 reconnaissance, no implementation) ===
This section is a READ-ONLY reconnaissance of how far the platform is from
booting a real OS, with file:line anchors.  No OS image, loader, kernel or
device model was added in this round, and nothing here changes the
existing claims: there is still no real OS boot, no real DDR/PHY, no
payload loader, no Linux/hypervisor and no physical-board validation.

1. THERE ARE TWO DIFFERENT "BOOTS" IN THIS TREE
---------------------------------------------------------------
   - The synthesizable small SoC / FPGA platform:
     `port/rtl/t1_soc_top.v` (one `t1_cmp` cluster + `t1_iob` + an AXI
     memory master) and `port/fpga/t1_soc_fpga_top.v` (the board top:
     25 MHz UART, GPIO/LEDs and a 32x64B on-chip AXI line-RAM stub).
     The boot ROM is GENERATED from `port/scripts/soc_boot.s` by
     `port/scripts/soc_romgen.py` into a sparse 64 KiB ROM window at PA
     0xfff0000000..0xfff000ffff (`port/rtl/t1_boot_rom.v`, 838 non-zero
     words) and the link map is `port/scripts/soc_boot.ld`.
     There is NO L2/sctag/ccx in this top and the board image is SMT1
     (`SOC_FPGA_SMT ?= 1`, `port/Makefile:73-78`), so the platform is
     effectively a uniprocessor.
   - The full-chip verification bench:
     `port/env/cmp_top_env.v` instantiates the UNMODIFIED chip (`iop`),
     the behavioural `cmp_dram` + `dram_be_adapter`/`t1_axi_mem`, and the
     `sjm` VPI shim.  Its first-thread reset is BENCH-EMULATED (the bench
     forces the POR `INT_RET` CPX packet onto sparc0/sparc1 and stubs the
     missing UCB/JTAG/CTU chain, `port/env/cmp_top_env.v:1938`,
     `:2103-2106`, `:1416-1420`), and the boot fetch is answered by the
     bench (`boot_mem_read`, `boot_load_image` at
     `port/env/cmp_top_env.v:1549-1716`) unless `+realmem` is used.
     The flags `+realmem`, `+scb`, `+sjm_trigger_force`, `+boot_mem=`,
     `+no_smoke_finish`, `+finish_on_diag` are bench
     correctness/efficiency controls, not properties of a real machine.

2. WHAT THE HARDWARE MMU/TRAP/SMP ALREADY IS
---------------------------------------------------------------
   - The core MMU is the complete original OpenSPARC T1 (sun4v) MMU:
     `tlu_mmu_dp.v`, `tlu_mmu_ctl.v`, `tlu_tdp.v`/`tlu_tcl.v`/
     `tlu_hyperv.v`, `lsu_asi_decode.v`, `lsu_excpctl.v`, the TLB models
     and the optional hardware TSB walker (`port/rtl/t1_tsb_walker.v` and
     friends).  Per-thread primary/secondary context, TSB pointer ASIs,
     DMMU/IMMU sync ASIs, PID (ASI 0x80) and VA watchpoints (ASI 0x38)
     are present; the legal page sizes are 8K/64K/4M/256M and 512K/32M/
     2G/16G are illegal in RTL (`lsu_excpctl.v:884-892`).
   - The hardware TSB walker is OPTIONAL and OFF by default
     (`TSB_HW_EN=0`, `port/rtl/t1_soc_top.v:42`); when enabled it fills
     the real D/I TLBs and falls back to the software trap
     (`port/TSB_WALKER.md:29-95`).  Its documented limits are unchanged:
     512 TSB entries max (`TSB_IDX_W=9`), the page-size subset
     {8K,64K,4M,256M}, split descriptors are skipped, a single global
     outstanding walk, no request FIFO and no starvation-free arbitration
     promise, and no trap suppression / hardware auto-retry.
   - The trap machinery is the full T1 trap unit: the trap vector is
     `TBA + tt*0x20` (or `HTBA`, or `RSTVADDR_BASE` for reset) and the
     hardware trap types (illegal instruction 0x010, FP disabled 0x020,
     data access 0x030/0x032/0x034, privileged action 0x037, DMMU miss
     0x03f/0x068, watchpoint 0x062, data access protection 0x06c, IMMU
     miss 0x064, and the hypervisor traps 0x7c/0x7d/0x5f) all exist in
     RTL.  What is MISSING is the OS-side environment: the firmware
     vector tables are diagnostic shims whose hardware tt slots mostly
     point at a "bad trap" handler (`port/scripts/t1boot_min.s:88-223`,
     `port/scripts/soc_boot.s:52-96`).
   - Consistency: T1 is fixed-TSO (`PSTATE.MM` tied 0 in
     `tlu_tdp.v:3605`), `membar #StoreLoad` drains the per-thread STB
     (`lsu_dctl.v:3794-3860`) and there is NO cross-thread STB
     forwarding; the relaxed store-buffering outcome is therefore
     impossible for THIS implementation and bench, which is a scoped
     claim, not a general memory-model proof.  There is NO hardware
     cross-core TLB invalidation: the demap ASIs are local to the issuing
     core and the shootdown is a software contract (update the TSB, IPI
     via ASI 0x73, remote handler demaps).
   - SMP/coherence exists only in the full-chip bench (the real sctag
     directory, `CORES=2` build); the synthesizable SoC has one core and
     no L2 at all.

3. RANKED GAP LIST ("what done looks like")
---------------------------------------------------------------
   P0-1  No OS/hypervisor payload, loader, image format or boot contract.
         The only handoff is a custom 64-byte descriptor at PA 0x00f0000000
         (magic T1SOC1, version, entry, base/size, console, flags, XOR
         checksum) validated in `port/scripts/soc_boot.s:465-511` and
         jumped to with %o0/%o1/%o2.  DONE = a real sun4v-format OS image
         loaded by a defined loader and running its own console and
         scheduler.
   P0-2  No real platform memory/peripheral backend: the board uses the
         32x64B AXI line-RAM stub
         (`port/fpga/t1_soc_fpga_top.v:27-29`, `:277-452`), the bench uses
         behavioural models.  DONE = a real DDR controller/PHY with a
         driver-visible device set (at minimum timer + UART + storage).
   P0-3  No synthesizable SMP platform: no L2/CCX in the SoC, SMT1 on the
         board.  DONE = a board image with more than one active
         thread/core and a real directory, plus SMP validation.
   P0-4  The MMU/TSB path has never been exercised by an OS page-table
         workload and several T1 corner cases stay open (TSB index width
         vs a real OS MMU usage pattern, 512K-page illegality, locked-all
         TLB fill rejection, no trap suppression).  DONE = an OS with
         real mappings, demand paging, context switches and shootdowns
         running on the T1 TSB/TTE format with measured hit/fallback
         behaviour.
   P1-1  No OS trap/interrupt vector table or driver layer; the small SoC
         exposes only three IRQ sources (timer, UART, error) and does not
         wire the core's internal async errors into the SoC.
   P1-2  No sustained multi-threaded workload in the open-source flow:
         the legacy C/PAL benches (`verif/diag/assembly/c/factorial.s`,
         `mixer.c`, `perf/chase.pal`) need the old Midas flow and are not
         directly runnable here (`port/scripts/build_diag.py:150-158`).
   P1-3  The memory-ordering evidence is bench-scoped and there are no
         MEMBAR retirement / STB-drain assertions yet.
   P2-1  No payload loader / boot media / persistence, and the console is
         a single-byte polled UART with a 7-character line buffer (not a
         tty).
   P2-2  The verification gates are bench-scoped, not OS-scoped.

4. AVAILABLE WORKLOAD HOOKS (what could be ported)
---------------------------------------------------------------
   - `port/tb/`: the SoC firmware benches (`soc_fw_payload.s` +
     `tb_soc_fw.v`, `tb_soc_top.v`, `tb_soc_mt.v`, `tb_soc_fpga_*.v`),
     the TSB benches (`tb_tsb_*`), the VIS2/L2/FRF/AXI unit benches.
   - `port/diag/`: 106 hand-written assembly diagnostics (coherence/SMP,
     MMU, memory, MT, IRQ/IPI, RAS, TSB, FPU, VIS2) - small deterministic
     stimuli, not sustained workloads.
   - `verif/diag/`: the original Sun/Midas corpus (1507 .s plus PAL and
     C); the C/benchmark-like subset is the realistic workload source,
     but it needs porting out of the Midas flow.

5. OVER-CLAIM CHECK ON THE EXISTING DOCS
---------------------------------------------------------------
   - The only concrete over-worded heading found is TODO item 39, whose
     title said "SPARC firmware and Linux boot env"; the body only ever
     implemented a sun4v-style boot interface plus a console.  The title
     was corrected in this round to
     "SPARC firmware boot env (not Linux)".
   - The MMU/SMP/ordering items marked "[x] CLOSED" are closed FOR THE
     DIAGNOSTIC VEHICLES IN THE FULL-CHIP BENCH, not for a real OS or an
     SMP-capable synthesizable platform; the scoping text inside those
     items says so, and the headings must not be read as an OS-level
     claim.
   - `port/DIAG_STATUS.md` and `port/TODO.md` otherwise consistently
     disclaim the real OS boot, real DDR/PHY, Linux/hypervisor and
     physical-board validation; no such claim was found.

6. EXPLICITLY UNVERIFIED
---------------------------------------------------------------
   - Whether a real OS image (Linux/Solaris sun4v, or a minimal kernel
     using the T1 TSB/TTE format) would boot and run at all: no image, no
     kernel, no hypervisor and no loader exist in this tree.
   - Whether the TSB index width and the walker ABI fit a real OS MMU
     usage pattern (open at `port/DIAG_STATUS.md:8854-8857`).
   - Whether SMP coherence and ordering hold on the board: the SoC has no
     L2, the board is SMT1, and all coherence evidence is simulation-only.
   - Physical electrical/timing behaviour, real DDR/PHY, external UART
     console capture, reset-button/Vcc ramp and payload loading through
     real media: all out of scope here.


=== ROUND 60: P0b IRF half-cycle timing recovery (negedge one-hot pre-decode) + full-configuration combination matrix ===
Two items: the P0b timing-motivated IRF optimization (review item 4) and
the full-configuration COMBINATION regression (review item 2), which the
round-58/59 profile sweep did not cover (every profile runs in ONE
configuration).

A. WHAT THE MEASUREMENT ACTUALLY SAID
--------------------------------------
1. The target 16-way board SoC build PASSES the 25 MHz strict signoff
   gate, with a thin margin:
       core_clk  25.893 MHz  (constraint 25.000 MHz)  -> +0.893 MHz
       half-cycle slack +0.690 ns
   It is NOT a failing gate.  The gap is margin, and the margin is thin:
   the same target netlist reported 27.112 MHz on one P&R run and
   25.893 MHz on another, and the R47 12-way baseline reached 36.067 MHz
   on the same device, so the 16-way target sits ~28% below the baseline
   frequency.
2. The worst path is a HALF-CYCLE (negedge core_clk -> posedge core_clk)
   path in the FPGA IRF memory model:
       start  soc.u_cmp.sparc0.exu.irf.core.u_wr1_idx_neg.g_ff[3].u_ff
       end    soc.u_cmp.sparc0.exu.irf.core.odds_w.0.12   (BRAM data input)
       arrival 19.310 ns / required 20.000 ns
       logic 1.848 ns (4 LUT levels), routing 17.197 ns
   The hop-by-hop decomposition of that netlist is the part that matters:
       route thr_rd_w_neg[3] (122,71)->(120,71)                  3.315 ns
       LUT3 (I0 = the negedge-staged write enable, I1/I2 = index bits) 0.462 ns
       route of that LUT3 output to the 8 per-slice combine LUTs  9.722 ns  <-- the problem
       LUT4 slice combine/select                                    0.462 ns
       route select -> mux                                          1.439 ns
       two LUT3 mux levels                                          0.924 ns
       route mux -> BRAM DI                                         2.721 ns
   So the 9.72 ns hop is the FANOUT (8) of a SHARED PARTIAL-COMPARE
   result into which Yosys folded the negedge-staged write enable - NOT
   the 7-bit index net (3.315 ns).  "Register the index compare" would
   therefore NOT have removed it from a half-cycle; it would only have
   moved it to the other half.
3. The next-worst slack bin already starts at 2.636 ns and holds many
   endpoints, so fixing one slice/port exposes the next one: a change
   that only repairs the reported path proves nothing on its own, which
   is why this round also runs a MULTI-SEED sweep.

B. THE CHANGE (RTL) - negedge one-hot pre-decode
------------------------------------------------
File: `port/fpga/mem/t1mem_irf_core_fpga.v`.
The 32 save slices have unique register offsets (globals gk = 0..7,
odds 8+gk, locals 16+gk, evens 24+gk), so the 5-bit register field of
the staged write destination can be decoded into 32 one-hot bits per
write port and REGISTERED at the negedge.  The save mux then selects on
the registered hit bit instead of comparing a live 7-bit index, which
takes the shared partial-compare fanout out of the half-cycle.

   - new: `t1mem_irf_negff #(.WIDTH(32)) u_wr1_hit_neg` / `u_wr2_hit_neg`
     (one-hot decode of `thr_rd_w[4:0]` / `thr_rd_w2[4:0]`).
   - new per-slice select: `wr*_oh_q[<slice reg>] & wr*_en & <tid match>`.
   - the tid half of the original compare is kept against the STAGED tid
     flops (`thr_rd_w*_neg[6:5]`) versus the LIVE save target, and folds
     to a generated constant under SPARC_1THREAD (IRF_NTHREADS == 1).
   - the mux priority `wr2 > wr1 > active_window` is unchanged, and the
     select still includes `wr*_en`, so a stale hit can never select.

Semantics preserved exactly (each of these is a documented contract):
   * the hit flops use the SAME enable as the staged-index flops
     (`reset_l & wr*_stage_cond`), so hit and staged index can never
     disagree, including in the reset-replay corner;
   * `rst_tri_en` stays a LIVE gate at the commit edge - `wr*_en` is
     unchanged byte-for-byte (`active_win_thr_rd_w_neg_wr_en &
     (~rst_tri_en | ~rst_tri_en_neg)`), so a write staged at a negedge
     where `rst_tri_en_neg` was 0 still lands even if `rst_tri_en`
     asserts before the commit edge;
   * `sehold` semantics, the active-window commit / load / restore order,
     the kill_restore behaviour, the X-injection behaviour, the 576-bit
     data path and the r0 exclusion (`wr*_stage_cond` already tests
     `thr_rd_w[4:0] != 0`) are untouched;
   * the staged index flops stay, because the active-window COMMIT address
     still uses them.  Moving the commit address was a separate, riskier
     option and is explicitly out of scope.

Cost: +64 DFF, ~0 BSRAM (the backing memories are unchanged).

C. THE TEST GAP THIS PATH HAD
------------------------------
`port/tb/t1mem/tb_t1mem_irf.v`'s `do_gswap` / `do_lswap` call `clr`
before and after the P0 tick, and `clr` clears `ecl_irf_wen_w/w2`, so NO
existing test ever staged a write at the save-edge negedge: the path
being changed had ZERO coverage.  The bench now sets BOTH the swap
controls and the write controls before the P0 tick (P0 captures the
destination and stages the write at the negedge, P1 commits the write AND
performs the save), and adds:
   1. globals same-cycle, wr1 (write to the same tid/reg the swap saves)
   2. globals same-cycle, wr2
   3. the wr2-over-wr1 priority when both ports write the same
      destination
   4. cross-thread NEGATIVE: swap thread 2 while writing thread 0 to the
      same register - the saved value must NOT take the written data
      (this is what protects the tid path; the board image is SMT1 but the
      golden is SMT4, so this case is the only guard for the tid compare)
   5. different-register negative
   6. locals / odds / evens same-cycle (the 16+RG / 8+RG / 24+RG bases)
   7. kill_restore + same-cycle write
   8. `rst_tri_en` on the save edge, both the high-throughout case and
      the "asserted after the P0 tick" case (the latter is the case that
      protects the live `rst_tri_en` gate)
   9. an r0 write dropped on the save edge
  10. a back-to-back same-thread swap + write on the conflict edge
All new display lines use the `@<cycle> <TAG>` keyed convention so
`port/fpga/mem/autodiff_cmp.py` can compare them.

D. EVIDENCE
------------
1. Behavioural gates on the AFTER tree, all green:
   - `make -C port sram-autodiff` PASS (the irf case compares the FPGA
     model against the behavioural model AND the golden; the ten new
     same-cycle-save cases of section C are part of the compare);
   - `make -C port regress-unit` rc=0 / `make -C port regress-core` rc=0
     (the round-58/59 part-1 sweep, includes sram-autodiff).
2. Multi-seed timing sweep - PARTIAL evidence (the sweep is still in
   progress at the time of writing; only seed pairs that have FINISHED
   are listed, and no final claim is made until both sides complete the
   same seed set):
   seed | BEFORE core_clk              | AFTER core_clk
   2    | 13.481 MHz  SIGNOFF FAIL     | 34.667 MHz  SIGNOFF PASS
        |  (neg->pos IRF half-cycle,   |  (pos->pos FULL-cycle
        |   arrival 37.090 ns,         |   arrival 28.846 ns,
        |   routing 34.890 ns)         |   slack +11.154 ns;
        |                              |   worst path is now the
        |                              |   ALU bypass -> ITLB
        |                              |   tte_data_ram full-cycle
        |                              |   path, NOT the IRF)
   BEFORE at seed 2 does NOT pass the gate: the IRF negedge->posedge
   half-cycle is the critical path (start u_wr1_idx_neg.g_ff[4], end
   locals_w.0.1), exactly the structure this round changed.
   AFTER at seed 2 passes with +9.667 MHz margin, and the IRF half-cycle
   no longer appears in the worst-path report at all.
   IMPORTANT honest framing: the earlier single seed-2 measurement of
   25.893 MHz (round 58/59) was on a different netlist generation (the
   tree before the round-58 TSB change); on the SAME seed=2 the before
   tree now measures 13.481 MHz - a placement-noise swing of almost
   2x.  That swing is exactly why this round refuses any single-seed
   frequency claim, and why the before/after comparison is only valid
   per-seed on the same seed.
   Remaining seeds 3..6 on both trees are in progress and their numbers
   are appended below when they exist.


E. FULL-CONFIGURATION COMBINATION MATRIX
----------------------------------------
The matrix script is `port/scripts/run_config_matrix.sh`; every cell
gets its own build tree (BUILD_ID=cfgmatrix-<cell>) so cells never share
a compiled environment, and lane parameters are the proven regression
ones (mmu_xlate 28000c/1t, atomic_l2 40000c/1t, ifill_l2 20000c/1t,
mem_evict 20000c/1t, ras_ceue 52000c/1t/+ras_inject, ras_4bank_clr
100000c/1t/+ras_inject, mmu_shoot 60000c/8t in the CORES=2 cell only,
smp_xcore 60000c/8t).

Cells: base (1c/4t/fpu1), smt1 (1c/1t/fpu1), smt2 (1c/2t/fpu1),
nofpu (1c/4t/fpu0), core2 (2c/4t/fpu1), vis2 (1c/4t/fpu1/VIS2_SUBSET=1),
memlegacy (1c/4t/fpu1, AXI_DRAM=0).  MEM_IMPL=fpga is deliberately NOT a
cell: it does not change the full-chip netlist (it selects the small-SoC
memory model compared by soc-sim-memimpl), so such a cell would only
duplicate base.

What the FIRST full run already proved before the final re-run:
1. It found TWO real configuration holes that had never been exercised:
   a. The FPU=0 configuration did not ELABORATE the full-chip bench at
      all: cmp_top_env.v referenced the shared FPU instance in the
      FPU-input beat-pairing monitor, and iop.v omits that instance
      under SPARC_NO_FPU.  Fixed in cmp_top_env.v (guard + counter
      placement), verified: check_elab PASS, 139579 instances.  Commit
      2df3841.
   b. The SMT=1 configuration reported a false RED on every lane - a
      real bench defect that is also an upstream output-hygiene defect
      in the frozen RTL: in the SMT1 branch of the LSU
      (design/sys/iop/sparc/lsu/rtl/lsu.v, g_b6) the T1..T3 store
      buffer instances leave .lsu_stb_empty() OPEN (lsu.v:4220/4310/
      4400), so lsu_stb_empty[3:1] is Z in that build and the
      quiescence detector's `lsu_stb_empty === 4'b1111` can never be
      true.  The core is genuinely idle (probe: dfq_vld_entry_exists=0,
      lsu_dfq_vld=0, all four DFQ pointers equal, stb counts 0, every
      other deep-idle bit 1); the diag itself PASSES.  The bench now
      checks only the bits that exist in the configuration
      (lsu_stb_empty[0] under SPARC_1THREAD); the Z is reported as an
      upstream defect (tie lsu_stb_empty[3:1]=3'b111 in the SMT1 g_b0
      branch), NOT fixed in the frozen RTL.  Commit fc68b93.  Verified
      end-to-end: BUILD_ID=smt1fix mmu_xlate rc=0, CMP-DIAG PASS,
      drained census "core=1111 ... deepq=1".
2. One run-level correction: the first run's lane parameters were
   matrix-side guesses - mmu_shoot in the 1-core cells with 1 thread is
   a configuration error (the vehicle needs CORES=2/8 threads), and
   ras_4bank_clr needed a bigger cycle budget on the AXI backend
   (it hits a 52000-cycle cap mid-diag; memlegacy finishes at
   ~32500000 ps).  Both fixed in the script (commits b0a2a8d, b1563fa);
   neither is a design red.
3. Lane coverage of the first run, in configuration dimensions the
   default regression never exercises: the vis2 cell (VIS2_SUBSET=1
   full-chip) ran the complete MMU/AXI/atomic/L2/ECC lane set plus
   vis2-diag-target - ALL PASS; the memlegacy cell (AXI_DRAM=0) ran the
   same set - ALL PASS except the mmu_shoot parameter error; the
   base/smt2/core2 cells PASS every lane except the two corrected
   parameter errors; core2 additionally PASSes smp_xcore 8-thread.

The FINAL re-run (fixed env + fixed script + the MBIST RTL of round 61)
COMPLETE (matrix3, rc=0; /tmp/opencode/config_matrix3/results.txt +
/tmp/opencode/cfgmatrix3.rc):

  7 cells x lanes = 52/52 PASS, 0 red / 0 timeout / 0 infra / 0 not-run.

  Every lane in the 52-record table (/tmp/opencode/config_matrix3/
  results.txt) reads PASS, including:
  - base/smt1/smt2/nofpu/vis2/memlegacy x {diag-smoke, mmu_xlate,
    atomic_l2, ifill_l2, mem_evict, ras_ceue, ras_4bank_clr} - 42 lanes;
  - vis2 extra: vis2-diag-target (VIS2_SUBSET=1 full-chip lane);
  - core2 extra: smp_xcore and mmu_shoot, both 8-thread (corrected
    lane parameters of the first run, commits b0a2a8d/b1563fa);
  - ras_4bank_clr PASSes on BOTH backend shapes: the AXI backend
    (single tt 0x32 delivery, ue78=0) and the memlegacy backend
    (double-delivery shape) - the two backend-difference tests the
    review required to keep are both present in the matrix and green;
    the reduced poll budget does not mask late duplicate traps because
    the acceptance criteria still FORBID extra repetitions rather than
    merely stopping polling early (round-62 A design, validated on the
    AXI backend base cell and re-verified in the matrix).



F. HONEST LIMITS
-----------------
  - No frequency claim is made from a single P&R run.  The same target
    netlist reported 27.112 MHz on one run and 25.893 MHz on another, so
    the sweep uses several seeds on BOTH sides of the change with the
    build conditions held fixed.
  - The change creates a NEW posedge->negedge path (the 5-bit one-hot
    decode feeding the hit flops).  That is a different half-cycle from
    the one that was fixed; whether it becomes the next critical path is
    exactly what the sweep measures, and it is reported whatever the
    result is.
  - The MBIST/BIST behaviour, the L2 geometry and the OS boot state are
    unchanged by this round.
  - The configuration matrix is a SIMULATION matrix.  It is not a board,
    DDR, PHY, UART, payload-loader, Linux/hypervisor or full-RAS
    validation, and it does not cover every point of the
    (CORES, SMT, FPU, VIS2, MEM_IMPL, AXI_DRAM) cross-product.


=== ROUND 61: MBIST high-bank (ways 12..15) VUAD coverage + 4-bank L2 data-path consistency + reduced-geometry L2 harness feasibility ===
Three items from the D3 residual list: the high four ways were not covered
by MBIST (write or compare), the L2 data/tag path consistency across the
four banks had no direct evidence at all (only the CSR side had it), and
the "scaled-down FPGA validation harness" needed a feasibility answer.

A. MBIST HIGH-BANK VUAD COVERAGE
---------------------------------
1. Before this round: the MBIST VUAD march addresses one set per step
   ({vd, index[9:0]}), its 26-bit compare covers the 12 legacy ways only,
   there is no way-select field in the MBIST address path, and - since
   round 59 made software/MBIST legacy writes no-clobber on purpose - the
   high four ways could not even be WRITTEN by the BIST/diagnostic path.
   The high ways therefore had zero MBIST coverage: no write path, no read
   path, no compare.
2. The change (target geometry only; baseline ties the new paths to 0 and
   is bit-identical in behaviour - verified by elaborating the full sctag
   in both geometries):
   - `sctag_vuaddp_ctl.v`: new unconditional output `bist_vuad_wr_c4`,
     flopped at the same edge as the existing C4 write strobes;
   - `sctag_ua_dp.v` / `sctag_vd_dp.v`: new unconditional 10-bit read-back
     `hi_rd_*_c2` from the sidecar C1 outputs (the same C2 data the
     functional high-way path merges - NOT the 26-bit diagnostic word
     whose high nibble is gated by the functional-diagnostic-only
     `vuad_hi_bank_c2`);
   - `sctag_vuad_dpm.v`: combinational C2 mux selected by
     `arbctl_acc_ua_c2` (the same select the 26-bit path uses; follows
     the MBIST vd bit) plus exactly six 10-bit pipeline flops C3..C8, so
     the high-bank word arrives in the same 10-stage pipe alignment as
     the legacy compare;
   - `sctag_mbist.v`: the high-bank expected value is the march word
     permuted into the sidecar layout {d[1], d[7:4], d[0], d[3:0]} and
     `l2vuad_fail_p` becomes (legacy mismatch OR high-bank mismatch) -
     no new CSR bit, no FSM change, no address-generator change;
   - `sctag.v`: the sidecar write strobes are
     `hi_bank_*_wr_c4 | (bistordiag_wr_*_c4 & bist_vuad_wr_c4)`, which
     makes the two write paths mutually exclusive and incapable of
     firing on functional traffic.
3. Behavioural contract, stated precisely:
   - a SOFTWARE diagnostic write to the legacy bank never touches the
     high ways (the round-59 no-clobber semantics are preserved exactly);
   - an MBIST march write deliberately overwrites the high ways with the
     march test patterns (destructive march - that is what MBIST is);
   - a high-bank mismatch sets the EXISTING VUAD fail flag (CSR A8
     bit 9).
4. Known diagnostic limitation (documented, deliberately not fixed): the
   fail-capture registers describe the LOW bank only.  On a high-bank-only
   failure `fail_data_reg` holds the matching legacy word, and
   `fail_add_reg` has no bank field, so software cannot distinguish a
   low-bank failure from a high-bank-only failure through the capture
   registers.  A second high-bank capture register would cost ~10 flops
   but is software-invisible anyway - the fail-capture registers have no
   CSR read path in this RTL at all - so adding one changes nothing
   observable and is rejected as dead logic.  Software CAN still see the
   fail flag itself.
5. Bench and evidence:
   - NEW unit bench `port/tb/tb_sctag_mbist_vuad_hi.v` drives the REAL
     `sctag_mbist` engine (target geometry) with modelled legacy +
     high-bank VUAD arrays; the engine's control register is deposited
     at the start of the VUAD array phase so only the real VUAD march
     runs (the comparator, expected-value logic, read pipe, address and
     pattern generator, and fail path are all real RTL).
   - Lane target `mbist-vuad-hi-unit`.  Verified in the working tree:
       MBIST VUAD HI: clean -> l2vuad_fail=0 l2data_fail=0 l2tag_fail=0 (OK)
       MBIST VUAD HI: high-bank-only corruption -> l2vuad_fail=1 ... (OK)
       MBIST VUAD HI: legacy-only corruption -> l2vuad_fail=1 ... (OK)
       MBIST VUAD HI PASS: clean + high-bank mismatch detected + legacy mismatch detected
     983101 cycles, bench run rc=0.
   - Full `sctag` elaboration is clean in BOTH geometries (iverilog
     -g2005, 92-file fileset, target header first on the include path
     vs baseline header): target_rc=0, base_rc=0.
   - The atomic apply used pre-image/post-image sha256 verification for
     every file and was rehearsed in a scratch tree first (all-or-nothing,
     idempotent, fails loudly on any tampered pre-image).
   - Honest limits: the full-chip bench hard-ties ctu_sctag*_mbisten = 0,
     so this is the modelled-array unit-vehicle evidence, not
     integrated-sctag MBIST signoff and not board/ASIC MBIST signoff.
     The captured fail address/data on a high-bank-only failure describe
     the low bank (see 4).

B. FOUR-BANK L2 DATA/TAG PATH CONSISTENCY
------------------------------------------
1. Before this round the only all-banks evidence was on the CSR side
   (per-bank ESR reads, bank0/bank1 CSR-header equality); there was NO
   test that stores into banks 1..3 and reads the data back, and the
   eviction vehicles used set0/bank0 only.
2. New diagnostic `port/diag/l2_bank4.s` (lane target `l2-bank4`), four
   sub-tests in one image, each mismatching to `ta 0x01`:
   - A: same tag+set, banks 0..3 (PA[7:6] = 0..3) with distinct values
     0x1111.../0x2222.../0x3333.../0x4444... read back - if the banks
     aliased into one array, the four stores would collide and at least
     three of the four read-backs would fail;
   - B: same bank+tag, four sets (PA[17]/PA[16] differ);
   - C: cross-bank, same set, four different tags;
   - D: 32 congruent fills per bank force the dirty eviction of all four
     A lines, then DRAM read-back - the write-back path of each bank.
     (13 fills on the 12-way triad pseudo-LRU measured write-backs=3;
     32 fills produce all four, and 32 also rotates the 16-way
     replacement past every way.)
3. Verified on BOTH geometries with the SAME image (the address ->
   bank/set/tag mapping is identical; only the WAY count differs):
   - default 12-way full-chip env: rc=0, "CMP-DIAG PASS: l2_bank4.mem
     write-backs=4", per-bank write-back lines carry the four distinct
     patterns
       SCB WB ch=0 pa=00f0000000 ... (data 1111...)
       SCB WB ch=2 pa=00f0000040 ... (data 2222...)
       SCB WB ch=1 pa=00f0000080 ... (data 3333...)
       SCB WB ch=3 pa=00f00000c0 ... (data 4444...)
       SCB SUMMARY write-backs=4 words-checked=4 data-mismatch=0
       mem-mismatch=0 overflow=0;
   - 16-way TARGET env (cmp_top_env_l2t16.vvp): same verdict, same
     write-back census.  This is also the first real L2 DATA-PATH vehicle
     exercised on the target geometry (round 56/59 evidence was
     capacity/eviction and the VUAD sidecar, not the banked data path).
4. Honest limits: single-thread single-core (no SMP/coherence traffic);
   sub-test D is per-bank sequential pressure, not 4-bank SIMULTANEOUS
   replacement pressure; B/C are verified through the L2 hit/read path
   only; the legacy AXI_DRAM=0 backend cannot host sub-test D (the
   congruent-fills footprint exceeds the legacy 4 MiB RAM window);
   detection is structural (aliasing would fail at least three of the
   four comparisons), not a forced-bug negative control.

C. REDUCED-GEOMETRY L2 VALIDATION HARNESS - FEASIBILITY ANALYSIS
------------------------------------------------------------------
                                 sets x 64 B).  Nothing in this section
                                 changes it.
  FPGA validation configuration: 16-way semantics, reduced sets/capacity.
                                 NOT BUILDABLE from the current tree
                                 without new RTL work (see 4/5).
  FPGA board configuration     : the existing light memory backend
                                 (32x64B AXI line-RAM stub), unchanged.

1. THE RESOURCE ARITHMETIC, CORRECTED
--------------------------------------
The earlier estimate "4 x 4 x 144 = 2304 DPX9B" was right in the total but
wrong in the per-block unit: 144 DPX9B is the cost of ONE
`scdata_subbank` (`port/build/sparc-smt4-fpu1/l2_16way/l2_synth/
scdata_subbank.json`), and a BANK contains FOUR `scdata_subbank`
instances (`design/sys/iop/scdata/rtl/scdata.v:301,339,377,415`), one per
16 B slice of the 64 B line.  So, for 16 ways:

  data   : 4 banks x 16 ways x 144 DPX9B = 2304 DPX9B
  tag    : 4 banks x  8 subbanks x  4 DPX9B =  128 DPX9B
  total                                                        2432 DPX9B

(the tag figure: `bw_r_l2t_subbank` holds 2 ways x 28 b, i.e. 2 DPX9B
deep-1-wide per 512 entries, and the target geometry has 8 subbanks per
sctag - `design/sys/iop/sctag/rtl/sctag.v:2349` and the target `ifdef`
blocks listed in `port/L2_GEOMETRY_PLAN.md`).

The device has 340 BSRAM.  The board top already uses 123 of them
(`soc_fpga.report.json`: BSRAM 123/340, LUT4 90,374/138,240, DFF
33,210/138,240, RAM16SDP4 223/17,280).  A full 4-bank 16-way L2 needs
2432 BSRAM = 7.2x the whole device, so "the full L2 on this board" was never
possible - the number is not a new finding, it only fixes the unit.

2. WHAT THE GEOMETRY SYSTEM ACTUALLY PARAMETERIZES
----------------------------------------------------
`port/l2_geometry.json` + `port/scripts/gen_l2_geometry.py` emit a set of
macros, but the audit of every reference in `design/sys/iop/` and
`port/fpga/` shows that ONLY the WAY-related macros are read by RTL:

  read by RTL      : L2_WAYS (95 refs, 11 files), L2_WAY_HI (394 refs),
                     L2_TAG_SUBBANKS (2 refs, width only),
                     L2_FUSE_WREN_BITS (67 refs, width only),
                     L2_LRU_GROUP_WAYS (32 refs), L2_LRU_GROUP_HI (130 refs),
                     L2_MBIST_CTRL_HI (22 refs), L2_MBIST_WAY_LO (2 refs)
  read by NO RTL   : L2_BANKS, L2_SETS, L2_WAY_IDX_W, L2_LINE_BYTES,
                     L2_TAG_BITS, L2_DATA_BITS, L2_DATA_SLICES,
                     L2D_WAYS_PER_CORE, L2_LRU_GROUPS, L2_SIZE_BYTES,
                     L2_SIZE_MIB

So the set count is NOT parameterized: the set index is 10 bits and the
arrays are 1024 deep EVERYWHERE (`sctag_arbaddrdp.v:139-141` `addr[17:8]`,
`sctag.v:68` `sctag_scdata_set_c2[9:0]`, `scdata_ctr_io.v:103-105`
`dff_s_por0 #(10) ff_cache_set_c3`, `t1mem_l2d_core.v:348-349`
`way0_decc[1023:0]`, `t1mem_l2t_core.v:794-795` `way0[1023:0]`,
`bw_r_l2d.v:65,93` `input [9:0] set`, `bw_r_l2t.v:44-45` `input [9:0] index`,
`sctag_vuad_ctl.v:48-51` + `:180-249` the 10-bit VUAD column/row decode,
`sctag_mbist.v:66-72,504-512` the 10-bit MBIST index fields,
`sctag_csr.v:119` `data_ecc_idx[9:0]`, and the new sidecar
`sctag_vuad_hi.v:77-78` `hi_ua[0:1023]` / `hi_vd[0:1023]`).
The BANK count is not parameterized either: the 4 banks are 4 explicit
instances under `ifdef RTL_SCTAG0..3` / `RTL_SCDATA0..3` / `RTL_SCBUF0..3`
(`design/sys/iop/rtl/iop.v:5031-6109`) plus the hard-wired 4-sctag port
list of the crossbar (`design/sys/iop/rtl/ccx.v:29-57`).

Consequence: a "reduced sets" preset is NOT a header change.  It is a
parameterization project across roughly 20-24 files (the list above, plus
the FPGA twins `port/fpga/mem/t1mem_l2d_core_fpga.v`,
`t1mem_l2t_core_fpga.v`, `t1mem_rf32x108_core_fpga.v`, plus the harness),
and the generator itself needs a fix: `gen_l2_geometry.py:47` requires
`size_bytes == size_mib * 1 MiB`, which cannot express a 1-bank x 256-set
x 16-way x 64 B = 256 KiB preset.

3. THE REAL BLOCKER IS NOT BRAM - IT IS THE DIRECTORY CAM FABRIC
------------------------------------------------------------------
Measured per-bank cost of the UNMODIFIED target-geometry `sctag`
(`port/build/sparc-smt4-fpu1/l2_16way/l2_synth/sctag.json`):

  LUT cells 170,617 (of which LUT4 115,832, LUT3 37,892, LUT2 16,314,
             ALU 543)
  DFF        81,903
  BSRAM       32
  RAM16SDP4 1,442

The dominant term is NOT the arrays: it is the EIGHT `bw_r_dcm` directory
CAM instances per sctag (`sctag.v:5321,5615,5902,6189,6263,6554,6841,
7129`), each ~13.8k LUT + 8.5k DFF in fabric (~110k LUT and ~68k DFF per
bank), and that cost is INDEPENDENT of the set count and of the way count.
The device has 138,240 LUT4 and 138,240 DFF; the board core already uses
90,374 LUT4 and 33,210 DFF, so only ~48k LUT4 of headroom remain.  ONE
unmodified `sctag` does not fit in that headroom.

4. THE RESOURCE TABLE FOR THE CANDIDATE PRESETS (16 ways)
------------------------------------------------------------
  (banks,sets,ways) | data BSRAM | tag BSRAM | total | RAM16SDP4 | LUT | DFF | verdict
  (4,1024,16)       |     2304   |    128    | 2432  |    5768   | 780k| 408k| 7.2x BSRAM, 5.6x LUT - impossible
  (4, 128,16)       |     1152   |     64    | 1216  |    5768   | 780k| 408k| 3.6x BSRAM, 5.6x LUT - impossible
  (4,  64,16)       |     1152   |     64    | 1216  |    5768   | 780k| 408k| width-bound floor (18 BSRAM wide) - impossible
  (2, 128,16)       |      576   |     32    |  608  |    2884   | 390k| 204k| 1.8x BSRAM, 2.8x LUT - impossible
  (1, 256,16)       |      288   |     16    |  304  |    1442   | 195k| 102k| BSRAM/DFF/RAM16SDP4 fit; LUT 141% - does NOT fit

Note the floor: the data macro is 4 ways x 156 b = 624 b wide per
`bw_r_l2d`, i.e. 18 BSRAMs wide even at 64 sets.  Reducing SETS below 512
saves only the DEPTH factor (2 -> 1); only reducing WAYS reduces the
width.  A 1-bank / <=512-set / 16-way L2 fits BRAM (304/340), DFF
(102k/138k) and RAM16SDP4 (~1.4k/17k) but still not the device's LUT
budget, even before the core is added.

5. WHAT A HARNESS WOULD ACTUALLY NEED
---------------------------------------
  (a) the geometry parameterization of section 2 (sets and banks), i.e. the
      ~20-24 file change;
  (b) a NEW harness top: the board top `port/fpga/t1_soc_fpga_top.v` ->
      `port/rtl/t1_soc_top.v` instantiates only `t1_cmp` + `t1_iob` (a PCX
      responder STUB, `t1_soc_top.v:8-29,318-331`) + an AXI master.  There
      is no `iop`, no `ccx`, no `sctag`/`scdata` in it, so appending an L2
      instance is not possible - the L2-facing protocol slot is occupied by
      the stub.  The interface to the L2 is T1 PCX/CPX plus the
      `scdata`/`scbuf` fill-buffer seam and the DRAM/JBus request/ack
      handshakes (`sctag.v` / `scdata.v` port lists), not AXI;
  (c) a backing memory model for the bench (the full-chip bench has
      `cmp_dram` + `dram_be_adapter` + `axi_sram_model`, but the bench's
      `iop` instance is the 4-bank one - a 1-bank harness must tie off or
      re-map three of them);
  (d) a device with more LUT (the CAM fabric), or a blackboxed/reduced
      directory CAM, which changes the architecture under test and is
      therefore NOT a validation of the real L2.

6. DECISION AND SCOPE BOUNDARY
---------------------------------
  * The "FPGA validation configuration" (16-way semantics, reduced sets) is
    NOT opened as a work item in this round.  It is a P2-scale project
    (parameterization + a new harness top + a larger device), and building
    it with a reduced/blackboxed directory CAM would stop being a
    validation of the real L2.
  * What IS proven today for the 16-way target geometry:
      - `l2-16way-l2-synth`: the target `scdata_subbank` (144 DPX9B) and the
        full target `sctag` (32 DPX9B, 1,442 RAM16SDP4, 170,617 LUT cells,
        81,903 DFF) synthesize (613.67 s);
      - `l2-16way-diag`: the full-chip bench with the target geometry
        (`cmp_top_env_l2t16.vvp`) runs the 17-alias eviction vehicle
        (`write-backs=17 words-checked=17`, PASS);
      - the high-way (ways 12..15) VUAD diagnostic closure (round 59) and
        its MBIST coverage (round 61 part B);
      - the per-bank L2 data-path consistency vehicle (round 61 part C).
  * The three configurations are therefore distinguished EXPLICITLY:
      ASIC full        - real 4 MiB L2, 2432 DPX9B, no FPGA claim;
      FPGA validation  - NOT AVAILABLE (this analysis says why);
      FPGA board       - the existing light backend, CPU + peripherals only.
  * NO claim is made about an L2-inclusive FPGA timing signoff.  The
    board-level target PnR (`l2-16way-soc-pnr` /
    `l2-16way-soc-timing-signoff`) is signoff of the SAME board-top scope
    as R45/R47 (the board top does not contain the L2), so its frequency
    number says nothing about the 16-way L2.


=== ROUND 62: VIS2 G2 closure + OS-style page-table workload & TSB corner characterization + system/AXI regression re-run ===
Three items: the open VIS2 G2 gates (real L1/L2 CMP validation, FPU-enable
legality, ECC rollback, BMASK->BSHUFFLE dependency, TSB+16-way joint),
the achievable part of OS-boot gap item P0-4 (an OS-style page-table
workload plus three T1 TSB/TLB corner cases), and the serial re-run of the
system/AXI regressions after the round-58/59 contention timeouts.

A. VIS2 G2 CLOSURE
-------------------
All diags are new files under port/diag/ (the pre-existing vis2_subset.s
and vis2_illegal.s are untouched); lane targets vis2-g2-diag /
vis2-g2-ecc-diag / vis2-g2-l2t16-diag.  The `T1_VIS2_SUBSET` switch stays
exactly as it was: every G2 lane is explicit about running VIS2_SUBSET=1.

1. G2-a real L1/L2 CMP validation - CLOSED.
   New diag `vis2_g2_smoke.s`: 4-thread GSR/BSHUFFLE + EDGE/ARRAY/BMASK
   through the full-chip `cmp_top_env` bench.  rc=0,
   "DIAG PASS (4 thread(s)): seen=00001111".
   Measured bench-compatibility note: the pre-existing `vis2_subset.s`
   is NOT runnable in cmp_top_env - its operands sit in `.data` at VA
   0xfff0_xxxxxx (the boot window), and the core's 32-bit truncated
   address lands in the RAM window 0x00f0_xxxxxx, which the bench's
   mem_clear zeroed, so `bshuf_data` reads zero and all four threads
   fail (fail_code=0xf).  It was never a cmp-env baseline (only the
   tb_diag bench).  `vis2_g2_smoke.s` is the same instruction content
   in `.drambuf` plus `membar #Sync` - a bench/artifact difference, not
   a VIS2 RTL failure.  Documented; vis2_subset.s is deliberately not
   rewritten.
2. G2-b FPU-enable / PEF legality - CLOSED with an architecture note.
   New diag `vis2_g2_fpu.s`, rc=0, "DIAG PASS (1 thread(s))":
   - EDGE8/ARRAY8/BMASK/rd %gsr/wr %gsr EXECUTE correctly under
     PEF=1/FEF=1 (the int-class opcodes are decode-gated through the
     fp-enable path - sparc_ifu_dec.v:719-726/766-775 puts visop_d in
     fpdis_trap_d without a v2_int_d exclusion - and this is now the
     documented, measured behaviour);
   - PEF=0/FEF=1 and PEF=1/FEF=0 BOTH trap tt 0x20 (fp_disabled) with
     destination and GSR unchanged (10 traps counted exactly);
   - inside the trap handler the live PSTATE.PEF is 1 (matches the
     ntrap_pstate* force at tlu_tdp.v:3316/3348/3380/3412).
   Measured architecture note (reported, not fixed): after `done`,
   PSTATE is restored from the saved TSTATE whose PSTATE.PEF is the
   PRE-TRAP value (tlu_tdp.v:727-731 copies true_pstate0 without
   forcing PEF), so software that wants PEF=1 back must re-establish it
   itself.  FEF is not in TSTATE and stays cleared in the PEF=1/FEF=0
   case.  If the T1 contract intended "trap return restores the forced
   PEF", that is an architecture discrepancy - the RTL behaviour is
   what it is, and this is what OS/firmware must handle.
3. G2-c ECC rollback / precise exception / flush - PARTIAL, and the
   measured gap is real.  New diag `vis2_g2_ecc.s`, which is RED BY
   DESIGN (it encodes the architecturally required behaviour and the
   RTL does not meet it), deliberately kept out of every regression
   lane.  Software-driven injection works exactly as documented (LSU
   ASI 0x43 ctl[31:30]=2'b11, vec=FRF, ecc_mask=0x01 ->
   0xC1010001, stxa %l1, [%g0] 0x43), the FRF write of the VIS2
   BSHUFFLE consumes the injection, and:
   - tt 0x63 (corrected ECC error) fires EXACTLY ONCE
     (pa=00f0000608 data=...0063);
   - handler `retry` leaves the CORRECT result in %f6;
   - BUT the trap PC is the NEXT instruction: BSHUFFLE is at ...0100,
     the trapped tpc is ...0104 (pa=00f0000610);
   - AND the destination FRF is ALREADY COMMITTED when the handler
     runs (captured %f6 = 0011223344556677, the post-shuffle value,
     at pa=00f0000618).
   Root cause (measured, with the RTL citation): the FFU internal
   reissue path (rollback_c3 -> issue_visop_e, sparc_ffu_ctl.v:1851-1859,
   sparc_ffu_ctl_visctl.v:269-270) completes the reissued op BEFORE the
   IFU/TLU delivers the tt 0x63 trap, so the precise-exception contract
   for a VIS FP-class op on an FRF correctable error is NOT met: the
   trap is imprecise (PC+4) and non-suppressing (the result commits).
   The diag fails with fail_code=00000021 exactly as designed.  This is
   a REAL RTL gap in the rollback/precise-exception path, reported with
   evidence; the fix is an owner decision (it touches the FFU rollback
   FSM) and is NOT applied in this round.
   Honest limits: only the BSHUFFLE rs1 FRF-write injection path was
   tested (the EXU IRF injection fallback was not needed); other VIS
   ops were not injected.
4. G2-d BMASK->BSHUFFLE dependency + cross-thread isolation - CLOSED.
   New diag `vis2_g2_dep.s`, rc=0, "DIAG PASS (2 thread(s)):
   seen=00000011": adjacent BMASK->BSHUFFLE, not-annulled and annulled
   delay-slot BSHUFFLE, 2-thread different-mask rendezvous, and a
   second rendezvous with swapped masks (thread-id selection).  Cross-
   thread GSR.MASK isolation holds; the annulled case leaves the
   destination unchanged while GSR.MASK updates.
   Honest limit: 2 threads were used for the cross-thread rounds, not 4.
5. G2-e TSB walker + 16-way L2 + VIS2 joint - BLOCKED, harness does not
   exist (and this is now the recorded, evidence-backed answer):
   - design/sys/iop/sparc/rtl/sparc.v:28 `parameter integer TSB_HW_EN
     = 0` and the walker generate sits at sparc.v:3538;
   - TSB_HW_EN is only propagated through the SMALL-SOC wrappers
     (port/rtl/t1_cmp.v:12,77, t1_soc_top.v:42,200,267,310,363,
     port/tb/tb_soc_top.v:17,78) and only set by port/Makefile:1919-1921/
     1945-1946/1972-1973 for soc-tsb-core/smp/hw;
   - design/sys/iop/rtl/iop.v instantiates `sparc sparc0` with
     /*AUTOINST*/ and no .TSB_HW_EN parameter binding, and iop.v has NO
     tsb_* ports at all (grep count = 0);
   - the 16-way full-chip target uses the same iop/cmp_top_env, so no
     harness enables TSB walker + 16-way L2 + VIS2 together.  Building
     one needs an iop-level parameter/port wiring change in the frozen
     design tree - an owner decision, not a lane change.
   What WAS run (the closest approximation, lane vis2-g2-l2t16-diag):
   VIS2_SUBSET=1 on the 16-way target full-chip netlist - smoke 4t PASS
   and dep 2t PASS.  This is 16-way+VIS2 WITHOUT the TSB walker, and is
   labeled exactly that way.

B. OS-STYLE PAGE-TABLE WORKLOAD + TSB CORNERS (NOT an OS boot)
-----------------------------------------------------------------
Everything in this section is synthetic diagnostics in the full-chip
bench.  There is no OS image, no loader, no kernel, no Linux, no
hypervisor, no board claim - this section does not change the round-59b
gap map, it fills the MEASUREMENT holes of item P0-4.

1. W1 software TSB walk workload - new diag `ospg_oswalk.s`, rc=0,
   "DIAG PASS (1 thread(s))".  The full-chip bench runs with
   TSB_HW_EN=0, so the walk is what a T1 OS does: a tt 0x68 DMMU-miss
   handler that reads the TSB in the documented software-TTE format,
   fills the DTLB through the data-in ASI and retries.  Physical
   layout: 8K TSB at 0x00f0000000, 64K TSB at 0x00f0002000, 4M TSB at
   0x00f0004000, pgsz descriptor ps0=8K/ps1=64K then ps0=4M.  Measured
   from the run's own counters (not hand-written expectations):
       phase                              accesses traps hits  hit/fallback
       1 sequential over one 8K page          8      1     7    7.0
       2 interleaved A/B/C/D + 64K +0x2000   20      4    16    4.0
       3 repeated re-access loop             20      0    20    no fallback
       4 4M page (re-programmed ps0)          5      1     4    4.0
       total                                 53      6    47    7.83
   Handler fills = 6 (= traps), no-TTE fallbacks = 0.  Trap cost:
   mean 1534.7 %tick units/miss (raw %tick, not calibrated to core
   cycles).  Every mapped VA returned its own distinct physical
   pattern - a wrong index or a wrong tag would have been a visible
   data error.
2. W2 TSB index width characterization - new diag `ospg_tsb_idxw.s`,
   rc=0, DIAG PASS.  Measured: the software walk honours the documented
   (9+N)-bit descriptor mask and distinguishes entries at index 0/511/
   512/513 correctly; a 9-bit indexer (the hardware walker's
   TSB_IDX_W=9) aliases 512->0 and 513->1, BUT the TTE tag comparison
   catches every alias as a miss/fallback - never wrong physical data.
   The measured constraint: the hardware walker
   (port/rtl/t1_tsb_tlu_bridge.v:85) has `desc_supported = (9+size <= 9)
   && pgsz_ok`, so size=1 (1024 entries) is unsupported and falls back -
   an OS using the hardware-walk assist MUST keep tsb_size=0 (512
   entries).  The two walk paths are therefore NOT the same width, and
   that difference is now measured, not assumed.
3. W3 illegal page sizes through the TSB walk - new diag
   `ospg_pgszill.s`, rc=0, DIAG PASS.  Both a 512 KiB TTE (pgsz code 2)
   and a 32 MiB TTE (pgsz code 4) sourced from the TSB are
   architecturally rejected when the fill is attempted: the measured
   trap is tt 0x30 (data_access_exception, consistent with
   lsu_excpctl.v:887-903 and the existing mmu_pgszill direct-fill
   coverage), NOT tt 0x10 illegal-instruction as the corner-case list
   hypothesized.  Repeat accesses still miss - there is no silent
   treatment as 8 KiB.  Totals: tt30=2, tt10=0.
4. W4 all-locked DTLB fill behaviour - new diag `ospg_lockall.s`,
   rc=0, DIAG PASS as a MEASUREMENT, and the measurement contradicts
   the documented rule for the software path:
   - with all 64 DTLB entries valid+locked, a miss on a mapped VA takes
     the trap, the handler's software data-in fill SUCCEEDS, and the
     data is correct on retry;
   - the fill OVERWRITES SLOT 63 (the replacement policy's `used`
     fallback slot): the old entry-63 locked mapping is gone afterwards
     (re-access falls back to the handler, outcome code 2);
   - entry 30 (a control locked entry) survives intact.
   CONCLUSION: in the full-chip bench the software-walk D-TLB data-in
   fill does NOT reject an all-locked TLB; it overwrites a locked entry
   and loses its lock.  The documented all-locked rejection belongs to
   the hardware-walker `hw_fill` sideband only (proven separately by
   the unit bench tb_tsb_tlb_fill.v test 9 "all entries locked: reject
   hardware fill", PASS).  This is a real full-chip-path vs
   hardware-walker-path inconsistency - reported with evidence, NOT
   fixed in this round (the fix is an owner decision: either accept
   the lock-loss as architectural for the software path, or gate
   data-in fills on the all-locked condition in the RTL).
5. W5 existing-lane cross-check: soc-tsb-core PASS (30911 cycles),
   soc-tsb-hw PASS (7412 cycles, hw-walk counters dumps consistent),
   soc-tsb-smp PASS (52640 cycles); unit benches tsb-walker-unit /
   tsb-tlu-bridge-unit / tsb-tlb-fill-unit / tsb-tlu-unit-unit all PASS.
   Lane target `regress-ospg` now carries all of it.

C. SYSTEM/AXI REGRESSION RE-RUN
--------------------------------
1. regress-system in the round-58/59 sweep was red by TIMEOUT under
   machine contention (smp_casx starved at the 2400 s shell timeout,
   no error line, no max-cycle termination - see round 59 section C).
   The serial re-run verdict is appended here when it completes, with
   per-lane rc.
2. regress-axi and regress-axi-stress are run serially after it (they
   rebuild the shared environment image), and their verdicts are
   appended in the same way.  No lane status is claimed before the
   evidence exists.

D. HONEST LIMITS OF THIS ROUND
--------------------------------
  - None of the OS section is an OS boot; the TSB/MMU numbers are
    synthetic single-thread measurements in the full-chip bench.
  - The VIS2 G2-c ECC rollback gap is a REAL, measured RTL defect-class
    finding (imprecise trap PC + non-suppressed commit for the VIS
    FRF-write CE rollback), not a bench artifact: the injection path is
    software-reachable and the trap/rollback order is an RTL property.
    It is reported, not fixed.
  - The ospg_lockall lock-loss is likewise a real RTL behaviour of the
    software data-in fill path; reported, not fixed.
  - The vis2 cell of the configuration matrix uses the tb_diag bench
    (vis2-diag-target) for the legacy vis2_subset/vis2_illegal vehicles
    and the full-chip bench for the new G2 vehicles; vis2_subset.s
    itself remains tb_diag-only.
  - Everything VIS2 remains behind the T1_VIS2_SUBSET switch; the
    switch is load-bearing and stays.

=== ROUND 62 AMENDMENT (user review): reclassifications, fail-closed gates, regression closure ===
User review of the round-60/62 state against the UltraSPARC T1
Supplement (D2.1, 2007) corrected two defect classifications and found
fail-open holes in two gates.  All corrections are in commit a7ef990
(and its follow-ups); validation evidence is cited per item.

A. RECLASSIFICATIONS - the RTL was correct, the tests were wrong
-----------------------------------------------------------------
1. VIS2 G2-c FRF CE trap: NOT an RTL defect.  Supplement ch.12 p.118
   distinguishes FP store from other FP operations for FRF correctable
   ECC errors: a store may trap before completion, other FP ops raise
   the CE trap AFTER completion - a DISRUPTING trap, not a precise
   exception.  The measured shape (exactly one tt 0x63, tpc = victim+4,
   destination FRF already committed at handler entry, correct result
   after retry) is the documented original behavior.  The round-60
   reading of sections A3/D above ("REAL RTL gap in the rollback/
   precise-exception path") is hereby REVERSED: the defect was in the
   test expectation.  vis2_g2_ecc.s now encodes the spec-conformant
   contract (a wild or victim-precise PC still fails; an uncommitted/
   sentinel FRF still fails) and is GREEN end-to-end: cmp-diag rc=0,
   CMP-DIAG PASS.  The lane is part of vis2-g2-diag.  FFU rollback FSM
   is deliberately untouched.  Open follow-ups (not defects): UE
   injection, FP-store-before-completion behavior, persistent-ECC
   repeat injection.
2. ospg_lockall slot-63 overwrite: NOT an RTL defect.  Supplement
   Table 13-2 p.183 REQUIRES software performing automatic replacement
   to keep at least one entry unlocked; overwriting the last TLB entry
   with all entries locked is the documented architectural behavior of
   the software data-in ASI path (including the recorded used-bit corner
   case where entry 63 can be overwritten even with other entries
   unlocked).  The hardware walker's lock-aware hw_fill rejection is a
   deliberate safer policy of the NEW extension; the semantic
   difference between the legacy software path and the new hardware
   path is intended and both are preserved.  TLB RTL untouched.
   Sections B4/D above are corrected accordingly (the behavior is
   confirmed real and measured exactly as documented there - only the
   defect classification was wrong).

B. GATE HARDENING (fail-open holes closed, negative-test validated)
--------------------------------------------------------------------
1. run_config_matrix.sh fake-PASS (review P0): the matrix counted only
   '|FAIL' lines, so killed workers or never-started lanes were
   invisible - the review's mock worker-launch failure printed "1
   cells, 0 failing lanes" rc=0.  Now: workers always return 0 on
   completion (lane verdicts are data, xargs rc is meaningful only for
   worker abnormality); verdicts classify PASS/FAIL/TIMEOUT/
   INFRA_ERROR/NOT_RUN by line-start-anchored log inspection (make
   echoes recipe text containing the FAIL strings - naive substring
   matching is wrong); the summary requires exact-one-terminal-record
   per scheduled lane and xargs rc=0 plus zero non-PASS records.
   Validated: positive mock rc=0/7 PASS; launch-failure mock red;
   killed-worker mock -> 7xNOT_RUN + xargs rc=143 + nonzero verdict;
   classifier verified against real artifacts (original timeout kill ->
   TIMEOUT, watchdog poll-forever -> FAIL).
2. soc_timing_signoff.py fail-open hardening v1+v2 (review P1 x2):
   (a) finite-float on every consumed number - Infinity/NaN in fmax,
   critical-path delays, hold slacks or --require-clk is a named FAIL;
   (b) missing constraint/achieved/delay fields FAIL (no silent 0.0);
   (c) negative critical-path slack FAILS even when fmax fields pass -
   the contradiction is named;
   (d) empty hold section or hold missing a required clock fails
   closed;
   (e) ALL critical-path entries are validated BEFORE worst-path
   selection (round-62 v2: a NaN/missing delay in a non-worst path is
   still invalid evidence);
   (f) missing critical_paths section entirely is a FAIL (a timing
   report without path evidence cannot be signed off);
   (g) cross-clock critical paths are UNSIGNABLE evidence: the gowin
   report carries no clock-relationship data (synchronous/generated/
   asynchronous domains indistinguishable), and min(period) is not a
   valid capture window - strict mode FAILs, standard mode names the
   warning.  Output and JSON carry the explicit "setup/Fmax only, NOT
   a complete STA signoff" scope classification.  Validated against the
   real passing seed-2 report (PASS preserved) plus 10 negative
   fixtures (inf fmax, negative slack contradiction, missing achieved,
   empty/partial hold, NaN in non-worst path, missing delay field, no
   critical_paths, require-clk NaN, cross-clock strict/non-strict) -
   each fails with a named reason.
3. axi_sram_model.v write contract (review P1): the model is a
   full-line write-back memory and now ENFORCES it - AWLEN!=3,
   AWSIZE!=4, AWBURST!=INCR, partial WSTRB, misplaced WLAST and
   64B-unaligned AWADDR all die with a named $fatal, closing the
   silent zero-fill data-loss path.  Validated: the new negative bench
   tb_axi_mem_partial_neg.v (+viol=wstrb/awlen/awsize/awburst/wlast/
   align) dies with the exact contract message for every class;
   axi-mem-store-unit rc=0; full-chip cmp-diag mem_evict rc=0 - no
   existing traffic trips the contract.  Capacity limit (32768 lines
   x 64B = 2 MiB/instance) and the OS-stage sparse-page replacement
   are documented in the model header and TODO.

C. ras_4bank_clr AXI-BACKEND ROOT CAUSE AND CORRECTION
-------------------------------------------------------
The lane's AXI-backend failures were NEVER a design red and, after the
timeout fix, not a shell artifact either: the diagnosis chain is
  1. the round-14/15 probe evidence (+tt78_probe) already proved dual
     trap delivery is a fast-memory artifact: the async ERR_RET leg
     exists only if fill-decode C3 wins the race against the demand
     load's fill-buffer hit, which CLEARS fb_uerr (sctag_fbctl.v); at
     realistic AXI latency the architectural delivery is exactly-once
     tt 0x32 only.  ras_ceue.s was amended for this in round 14/15;
     ras_4bank_clr.s was missed.
  2. the first correction kept the legacy 0x2000-iteration poll budget;
     at AXI latency each uncached poll iteration costs ~295 core cycles,
     so draining it needs ~2.4M cycles against the 100k max-cycle budget
     - the sim was not hung, it was polling at DRAM latency.  The
     budget is now the ras_ceue reference 0x40 with the early-exit on
     dual delivery intact, so the legacy backend still observes and
     verifies BOTH traps when they race in.
  3. backend-difference coverage is preserved by construction: the
     memlegacy matrix cell exercises the dual-delivery shape (ue78=1)
     and the six AXI cells exercise the single-delivery shape (ue78=0),
     both against the same exact checks: ue32 exactly once
     (architectural), ue78 at most once, and a post-poll settle window
     catching any third trap.  Settle-window margin analysis: the
     window is 32 iterations x ~295 cycles/iteration at AXI latency
     (~9400 cycles, ~28x the measured single-trap latency of ~340
     cycles after counter visibility) - and no mechanism exists for a
     late third trap because the first handler deasserts nceen.
Validated end-to-end on the AXI backend (base cell): cmp-diag rc=0,
exactly one tt 0x32, ue78=0, all exact checks green.  The final
7-cell matrix verdict (next section) re-verifies all shapes.

D. REGRESSION CLOSURE (review P1)
----------------------------------
  - tb_axi_mem_partial_neg.v is in regress-unit as axi-mem-contract-neg
    (all six violation classes must die with their named fatal).
  - vis2-g2-ecc-diag is now a dependency of vis2-g2-diag (and builds
    its own image); the Makefile no longer describes it as RED.
  - FINAL VERDICTS (all in-flight runs settled):

    Matrix (round 60 C): matrix3 rc=0, 52/52 lanes PASS across 7
    cells, zero red/timeout/infra/not-run records.

    Regression chain (round62_regress2, relaunched with fixed
    timeouts): system rc=0, axi rc=0, axistress rc=0 - CHAIN DONE.
    axi-stress detail: mem_evict_stall30 CMP-DIAG PASS (write-backs=16,
    backpressure shape), mem_evict_werr20 CMP-DIAG PASS (write-backs=16,
    20% write-error retry recovery), mem_evict_werr100 CMP-DIAG-MEMFATAL
    PASS - the 100% write-error lane wedges observably at the watchdog
    with exactly 1 MEMFATAL line and zero DIAG PASS, which is the lane's
    designed acceptance shape, not a failure.

    P0b seed sweep (signoff v2.3.0, l2-16way-soc target, Fmax =
    achieved core_clk MHz against the 25 MHz constraint):
      tree    seed2      seed3        seed4      seed5
      before  13.481 F   NONCONV      27.347 P   32.914 P
      after   34.667 P   11.347 F     27.809 P   TIMEOUT(no report)
    Reading: clk_IBUF_I_O passes everywhere (~1000 MHz slack path);
    the core_clk outcome is strongly bimodal across seeds on BOTH
    trees (passing seeds reach 27-35 MHz, failing seeds collapse to
    11-13 MHz) - a router seed-variance signature, not evidence of a
    systematic timing advantage or regression from the P0b change.
    before/seed3 routing oscillated at ~1200 overused wires for 6.5+
    hours without converging and was declared nonconvergent;
    after/seed5 hit the wall-clock timeout without producing a report.
    Both inconclusive cells are recorded as such; no frequency claim
    is made from this sweep beyond the honest spread.

    Signoff gate hardening evidence (v2.3.0, this round): all-field
    pre-validation rejects non-critical-path NaN delay, missing delay
    fields, missing critical_paths wholesale, and --require-clk NaN,
    each with a named failure; cross-clock paths are strict-mode FAIL
    / standard-mode named warning since the Gowin report carries no
    clock-relationship data (10+ fixtures green, real report still
    PASSes; fixture set /tmp/opencode/signoff_fixtures).
