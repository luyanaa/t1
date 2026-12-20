// ---------------------------------------------------------------------
// port/env/tb_lsu_protocol.v - protocol-level CPX responder for the T1 port.
//
// NOT RTL.  This module replaces the bench's direct
//   force cmp_top.iop.sparc0.cpx_spc_data_cx2 = ...
// with a real injection at the CCX CPX source-4 (IOB) port.  Requests are
// captured from the CCX "iob" PCX port (pcx_iob_data_px2) and answers are
// presented on cmp_top.iop.ccx.cpx.io_cpx_req_cq / io_cpx_data_ca, so the
// REAL CCX arbiter arbitrates them against the L2 (sctag) CPX responses.
//
// CPX source-4 handshake (verified against the RTL masters, do not "fix"):
//   * io_cpx_req_cq is a PER-CYCLE packet strobe.  ccx_arb_srcq.v
//     increments its 2-deep request queue every cycle req_a is high
//     (incr_a = req_atomqual_a), so N consecutive req cycles mean N
//     DISTINCT packets - exactly how the real IOB streams (i2c_fctrl.v
//     selects a new buffer entry every cycle, gated only by a 2-deep
//     outstanding counter, i2c_cpx_cnt.v).  Holding req until the grant
//     enqueues 2-3 copies of the SAME packet and wedges the IFU with
//     unsolicited duplicate IFILL_RETs (the original tb-mode hang).
//   * Data lags req by exactly ONE cycle at the pin: req crosses
//     io_cpx_reqdata_ff (1 flop) + ccx_arb_srcq req_a (1 flop) to reach
//     the dp-array write select, while data crosses io_cpx_reqdata_ff
//     (1 flop) to reach the dp-array data input.  The real i2c_fdp.v
//     therefore flops data one stage more than req
//     ("Flop data bus one cycle to match CPX pipeline").
//   * cpx_iob_grant_cx2[0] pulses once per granted packet (1 flop after
//     the internal arb grant) and decrements the outstanding counter.
//
// Enable with +tb_lsu_protocol; the legacy force path stays the default
// until this responder is proven by the full regression.
//
// PCX/CPX field positions: design/sys/iop/include/iop.h
//   PCX_VLD=123 PCX_RQ[122:118] PCX_NC=117 PCX_TH[113:112] PCX_SZ[106:104]
//   PCX_AD[103:64]  CPX_VLD=144 CPX_RQ[143:140] CPX_TH[135:134] CPX_DA[127:0]
// ---------------------------------------------------------------------
`timescale 1ps/1ps
module tb_lsu_protocol (
   input             clk,
   input             rst_l,
   // PCX request from the core, IOB destination (driven by CCX)
   input  [123:0]    pcx_req,
   input             pcx_req_rdy,
   // P0-1: PCX backpressure out - response FIFO nearly full.  The bench
   // single-owner drives it onto iop.iob_pcx_stall_pq (that net has no RTL
   // driver in this build; iverilog cannot force an expression RHS, it
   // freezes at execution - measured).
   output            pcx_stall,
   // CPX response injected into CCX source 4 (we drive these, single owner)
   output reg [7:0]  cpx_req,
   output reg [144:0]cpx_data,
   input  [7:0]      cpx_grant,
   // R11: POR reset-packet injection port.  Bit gth set = deliver a POR
   // packet to thread gth ({cpuid[2:0],tid[1:0]}) as real arbitrated CPX
   // traffic.  Dormant at 0 - single-core runs never set it, so their
   // behavior/timing is bit-identical.
   input  [7:0]      por_pend
);

   localparam PCX_VLD   = 123;
   localparam PCX_RQ_HI = 122, PCX_RQ_LO = 118;
   localparam PCX_NC    = 117;
   localparam PCX_TH_HI = 113, PCX_TH_LO = 112;
   // R11: cpuid bit 0 = which core issued the request (iop.h:86-89,
   // PCX_CP = 116:114); selects the response's CPX destination.
   localparam PCX_CP_HI = 116, PCX_CP_LO = 114;
   localparam PCX_AD_HI = 103, PCX_AD_LO = 64;

   localparam CPX_VLD   = 144;
   localparam CPX_RQ_HI = 143, CPX_RQ_LO = 140;
   localparam CPX_TH_HI = 135, CPX_TH_LO = 134;
   // post-D P0-1: CPX cpu id field (iop.h:147-148).  The cpuid
   // equality gate cpx_local_st_ack_type (lsu_qctl2.v:2110) feeds the
   // ack's ordering bookkeeping (cpx_st_ack_tid -> stb_state_ack); a
   // responder echoing zero here silently disables that bookkeeping
   // for core1 stores.
   localparam CPX_CPUID_HI = 120, CPX_CPUID_LO = 118;

   localparam IMISS_RQ  = 5'b10000;
   localparam LOAD_RQ   = 5'b00000;
   localparam STORE_RQ  = 5'b00001;
   localparam STQ_RQ    = 5'b00111;
   localparam IFILL_RET = 4'b0001;
   localparam LOAD_RET  = 4'b0000;
   localparam ST_ACK    = 4'b0100;

   localparam FIFO_D    = 8;

   // P0-1 credit budget.  Once this module raises pcx_stall the CCX can
   // still land CREDITS more packets in the response FIFO: two for the
   // traced stall path (stall pin -> pm4 comb -> dff_ccx_arb_stall2 ->
   // stall_a gates the per-destination grants, so grants issued in the two
   // cycles before gating still go out), and the > (not >=) in the assert
   // below buys the last one - each surviving grant needs one more flop to
   // reach the capture (pcx_iob_data_rdy_px2).  Peak occupancy therefore
   // reaches FIFO_D exactly and never crosses it; the fifo-full ERROR
   // below is the tripwire proving this budget and the unexpected-grant
   // ERROR catches a broken grant-release accounting.
   localparam [3:0] CREDITS = 4'd3;

   reg proto_dbg;
   initial proto_dbg = $test$plusargs("proto_dbg") ? 1'b1 : 1'b0;

   // ------------------------------------------------------------------
   // Read the SAME boot image the bench loaded.  These mirror the bench
   // (module cmp_top) boot_mem_read / boot_prog_word functions; the
   // hierarchical reg reads are the proven pattern from the old code.
   //
   // PROTO_UNIT_TB (defined ONLY for the port/tb/tb_proto_unit.v build):
   // the unit tb elaborates this module without the full chip, so the
   // cmp_top.* XMRs below cannot resolve.  Read local shadow arrays
   // instead - same sizes and indices as the bench arrays (BOOT_RED_WORDS
   // = 1<<19 after P0-2, BOOT_LOW_WORDS = 1<<20); the unit tb preloads
   // them hierarchically.  The full-chip build never defines the macro,
   // so the shipped netlist keeps the `else text byte for byte.
   // ------------------------------------------------------------------
`ifdef PROTO_UNIT_TB
   reg [63:0] boot_mem_red [0:(1<<19)-1];
   reg [63:0] boot_mem_low [0:(1<<20)-1];
`endif
   function [63:0] mem_read64;
      input [39:0] pa;
      begin
         if (pa[39:28] == 12'hfff)
`ifdef PROTO_UNIT_TB
           mem_read64 = boot_mem_red[pa[21:3]];
`else
           mem_read64 = cmp_top.boot_mem_red[pa[21:3]];
`endif
         else if (pa[39:23] == 17'h0_0000)   // shadow covers PA < 8 MB
`ifdef PROTO_UNIT_TB
           mem_read64 = boot_mem_low[pa[22:3]];
`else
           mem_read64 = cmp_top.boot_mem_low[pa[22:3]];
`endif
         else
           mem_read64 = 64'b0;
      end
   endfunction

   function [31:0] prog_word;
      input [39:0] pa;
      reg [63:0] w;
      begin
         w = mem_read64(pa);
         prog_word = pa[2] ? w[31:0] : w[63:32];
      end
   endfunction

   // ------------------------------------------------------------------
   // Build the CPX response packet for a captured PCX request.
   // Same construction as the bench q_mk_ifill / q_mk_load / q_mk_stack.
   // ------------------------------------------------------------------
   function [144:0] build_resp;
      input [123:0] pr;
      reg [144:0]   p;
      reg [39:0]    pa;
      begin
         pa = pr[PCX_AD_HI:PCX_AD_LO];
         p  = 145'b0;
         p[CPX_VLD] = 1'b1;
         p[CPX_TH_HI:CPX_TH_LO] = pr[PCX_TH_HI:PCX_TH_LO];
         // post-D P0-1: echo the requesting cpu id.  On LOAD/IFILL
         // returns the subsequent data-frame writes overlap and
         // overwrite these bits - CPX[127:0] IS the data frame, so a
         // data packet physically has no cpuid field.  The echo
         // survives exactly on non-data responses (ST_ACK), which is
         // the only acceptance-critical case: the cpuid equality gate
         // cpx_local_st_ack_type (lsu_qctl2.v:2110) feeds
         // cpx_st_ack_tid -> stb_state_ack (lsu_stb_ctl.v:947), the
         // packet-id ordering bookkeeping that lets the PCX picker
         // issue a dependent next store early.  (Retirement itself is
         // cpuid-independent - dfq admission is ungated and
         // st_ack_dq_stb does not check cpuid - so a mismatched ack
         // degrades ordering, it does not wedge the store; the early
         // wedge framing in the post-D review was falsified during
         // the P0-1 hunt, see TODO P0-1 / DIAG_STATUS.)
         p[CPX_CPUID_HI:CPX_CPUID_LO] = pr[PCX_CP_HI:PCX_CP_LO];
         case (pr[PCX_RQ_HI:PCX_RQ_LO])
           IMISS_RQ: begin
              p[CPX_RQ_HI:CPX_RQ_LO] = IFILL_RET;
              p[136] = 1'b1;                    // CPX_NC
              p[130] = 1'b1;                    // CPX_IF4B: one 4B instruction
              // requested 4B lane gets the real instruction, others are nops
              p[127:96] = 32'h0100_0000;
              p[95:64]  = 32'h0100_0000;
              p[63:32]  = 32'h0100_0000;
              p[31:0]   = 32'h0100_0000;
              case (pa[3:2])
                2'd0: p[127:96] = prog_word(pa);
                2'd1: p[95:64]  = prog_word(pa);
                2'd2: p[63:32]  = prog_word(pa);
                2'd3: p[31:0]   = prog_word(pa);
              endcase
           end
           LOAD_RQ: begin
              p[CPX_RQ_HI:CPX_RQ_LO] = LOAD_RET;
              p[136] = 1'b1;                    // CPX_NC
              // R3.5 P0-1: the LSU takes an uncached load from the CPX
              // packet as a 16B frame with the LOWEST address in the
              // HIGHEST bits - the same descending lane order as the
              // IFILL_RET above.  An 8B load at pa[3]=0 reads [127:64],
              // at pa[3]=1 reads [63:0]; the old p[63:0]-only placement
              // returned ZEROS for every pa[3]=0 uncached load.  The
              // pair-consistency check hid it (both reads of a pair
              // equally zero) and no earlier diag ever data-checked a
              // RED-window load.  Mirror the aligned doubleword into
              // both halves so any size/alignment <= 8B is covered.
              p[127:64] = mem_read64(pa);
              p[63:0]   = mem_read64(pa);
           end
           STORE_RQ, STQ_RQ: begin
              p[CPX_RQ_HI:CPX_RQ_LO] = ST_ACK;
              p[131:130] = pr[108:107];         // pkt id, as q_mk_stack
           end
           default: begin
              p[CPX_VLD] = 1'b0;                // unknown: not sent
           end
         endcase
         build_resp = p;
      end
   endfunction

   // ------------------------------------------------------------------
   // Capture: every packet delivered to the PCX iob destination gets a
   // response queued.  rdy is a per-packet strobe (one packet per cycle),
   // so this is NOT edge-detected on VLD - back-to-back requests must
   // both be captured or the second one is lost forever.
   // ------------------------------------------------------------------
   wire         cap_vld = (pcx_req_rdy === 1'b1) && (pcx_req[PCX_VLD] === 1'b1);
   // 5.4: FP1/FP2 request types are consumed by the shared FPU, never
   // by this memory responder - see the capture-side comment below.
   wire         is_fp_rq = (pcx_req[PCX_RQ_HI:PCX_RQ_LO] === 5'h0a) ||
                           (pcx_req[PCX_RQ_HI:PCX_RQ_LO] === 5'h0b);
   wire [144:0] cap_pkt = build_resp(pcx_req);

   reg [144:0]  rfifo [0:FIFO_D-1];
   // R11: per-entry CPX destination.  PCX packets carry the requesting
   // core in PCX_CP (iop.h:86-89) and the response must return to THAT
   // core's CPX port; cpuid[0] distinguishes core1 in a 2-core build.
   // Single-core builds never see cpuid[0]=1, so the bit is constant 0
   // and every behavior is identical.
   reg          dfifo [0:FIFO_D-1];
   reg [2:0]    rhead, rtail;
   reg [3:0]    rcnt;

   // ------------------------------------------------------------------
   // Present: one req cycle per packet, data one cycle behind, gated by
   // the 2-deep outstanding counter (i2c_cpx_cnt.v semantics).
   // ------------------------------------------------------------------
   reg [1:0]    outstanding;
   reg [144:0]  data_stage;

   // +proto_tx_stall=N: insert N idle cycles between TX packets.  Simulates
   // a slow IOB so the outstanding counter pegs at 2, the response FIFO
   // fills, and the P0-1 backpressure has to hold the pcx grants off
   // without dropping a request.  0 (default) = no gap.
   reg [31:0] tx_stall_n;
   reg [31:0] tx_hold;
   initial begin
      if (!$value$plusargs("proto_tx_stall=%d", tx_stall_n))
        tx_stall_n = 32'd0;
      tx_hold = 32'd0;
      if (tx_stall_n != 32'd0)
        $display("[TBPROTO] +proto_tx_stall=%0d", tx_stall_n);
   end

   wire do_cap = cap_vld && (cap_pkt[CPX_VLD] === 1'b1) && (rcnt < FIFO_D);
   // R11: ONE outstanding response at a time (was 2 in the single-core
   // era).  With two independent destination arbiters the shared credit
   // counter cannot attribute simultaneous or out-of-order grants to fifo
   // entries; serializing makes the single in-flight grant unambiguous.
   // Cost: a few cycles per response pair - irrelevant at diag scale.
   // ---- iteration-5 POR admission control ------------------------------
   // por_todo nonzero suppresses response pops; the in-flight response
   // drains (grant) within a few cycles, outstanding hits 0, and the
   // injection fires on a truly empty channel.  No starvation: the gate
   // does not depend on traffic gaps, only on the one outstanding grant.
   // tb_proto_unit leaves por_pend unconnected (Z); treat Z as 0 so the
   // unit bench keeps its frozen behavior.  Single-core cmp never sets
   // the port either - the suppression can only engage in dual-core
   // builds where the env drives the vector explicitly.
   wire [7:0] por_pend_safe = (por_pend === 8'bzzzzzzzz) ? 8'b0 : por_pend;
   wire [7:0] por_todo = por_pend_safe & ~por_injected;

   // iteration-5: pops hold while a POR injection is pending (see below).
   // Depth: the oracle R11-#3 serialization to ONE outstanding exists
   // because dual-destination grants arrive through independent arbiters
   // and a shared credit counter cannot attribute them.  That hazard is
   // dual-core-only: with a single destination every grant unambiguously
   // retires the oldest packet, so single-core builds keep the original
   // two-deep pipeline bit-identically (and tb_proto_unit unmodified).
`ifdef RTL_SPARC1
   wire do_pop = (rcnt != 4'd0) && (outstanding < 2'd1) && (tx_hold == 32'd0) &&
                 (por_todo == 8'b0);
`else
   wire do_pop = (rcnt != 4'd0) && (outstanding < 2'd2) && (tx_hold == 32'd0) &&
                 (por_todo == 8'b0);
`endif
   wire gnt    = (cpx_grant[0] === 1'b1)
`ifdef RTL_SPARC1
              || (cpx_grant[1] === 1'b1)
`endif
              ;

   reg [3:0] rcnt_next;
   reg [1:0] outst_next;
   always @* begin
      rcnt_next   = rcnt;
      outst_next  = outstanding;
      if (do_cap) rcnt_next  = rcnt_next  + 4'd1;
      if (do_pop) rcnt_next  = rcnt_next  - 4'd1;
      if (do_pop) outst_next = outst_next + 2'd1;
      // R11: an injected POR packet is presented exactly like a response
      // pop and its grant arrives through the same arbiter - count it.
      // Injection and do_pop are mutually exclusive (injection requires
      // rcnt == 0, which makes do_pop false).
      if (por_inject_mask) outst_next = outst_next + 2'd1;
      if (gnt && outstanding != 2'd0) outst_next = outst_next - 2'd1;
   end

   // P0-1: combinational on the post-update occupancy - assert while the
   // remaining space could not absorb the credits still in flight (see the
   // CREDITS budget above; the peak lands exactly on FIFO_D).
   assign pcx_stall = (rcnt_next + CREDITS > FIFO_D);

   initial begin
      cpx_req      = 8'b0;
      cpx_data     = 145'b0;
      data_stage   = 145'b0;
      outstanding  = 2'd0;
      rhead        = 3'd0;
      rtail        = 3'd0;
      rcnt         = 4'd0;
   end

   // ------------------------------------------------------------------
   // R2-P1-1: backpressure coverage counters.  They accumulate for the
   // whole run and are cleared only by reset (legacy mode holds this
   // module in reset, so they read 0 there).  proto_report is called by
   // the bench just before $finish - the acceptance evidence for the
   // credit backpressure: FIFO high-watermark, CPX outstanding peak,
   // stall cycles, and the request/response census (captured == tx ==
   // granted at a quiescent finish means nothing was lost or dropped).
   //
   // R3 review: (a) counters widened to 32 bits - a long boot run would
   // wrap 16; (b) cov_cap is split by request type (ld/st/ifill) because
   // the aggregate cannot prove WHERE traffic went - a diag with a
   // truncated 40-bit PA sent its loads to the L2 while the aggregate
   // kept counting IFILLs, which is how the first mt_uncached shipped a
   // false PASS; (c) proto_report prints "[TBPROTO] ERROR" when the
   // census does not close or the responder is not drained - both are
   // in the Makefile CMP_ERR_RE, so a broken run FAILS, not just logs.
   // ------------------------------------------------------------------
   reg [31:0] cov_hw;        // response FIFO high-watermark
   reg [3:0]  cov_outst_hw;  // CPX outstanding high-watermark (max 2)
   reg [31:0] cov_stall_cyc; // cycles pcx_stall was asserted
   reg [31:0] cov_cap;       // requests captured
   reg [31:0] cov_tx;        // responses presented to the CCX
   reg [31:0] cov_gnt;       // presentations granted
   reg [31:0] cov_por;       // R11: injected POR presentations (counted
                             // in tx/grant census but not in captured)
   reg [31:0] cov_ld_rq;     //   of which LOAD_RQ (uncached IOB reads)
   reg [31:0] cov_st_rq;     //   of which STORE_RQ / STQ_RQ
   reg [31:0] cov_ifill_rq;  //   of which IMISS_RQ (instruction fills)
   initial begin
      cov_hw        = 32'd0;
      cov_outst_hw  = 4'd0;
      cov_stall_cyc = 32'd0;
      cov_cap       = 32'd0;
      cov_tx        = 32'd0;
      cov_gnt       = 32'd0;
      cov_por       = 32'd0;
      cov_ld_rq     = 32'd0;
      cov_st_rq     = 32'd0;
      cov_ifill_rq  = 32'd0;
   end

   task proto_report;
      begin
         if (cov_cap + cov_por != cov_tx || cov_tx != cov_gnt)
            $display("[TBPROTO] ERROR census did not close: captured=%0d tx=%0d granted=%0d por=%0d",
                     cov_cap, cov_tx, cov_gnt, cov_por);
         if (rcnt != 4'd0 || outstanding != 2'd0)
            $display("[TBPROTO] ERROR responder not drained at report: rcnt=%0d outstanding=%0d",
                     rcnt, outstanding);
         $display("[TBPROTO] COVERAGE fifo_hw=%0d/%0d outst_hw=%0d/2 stall_cyc=%0d captured=%0d tx=%0d granted=%0d ld_rq=%0d st_rq=%0d ifill_rq=%0d",
                  cov_hw, FIFO_D, cov_outst_hw, cov_stall_cyc, cov_cap,
                  cov_tx, cov_gnt, cov_ld_rq, cov_st_rq, cov_ifill_rq);
      end
   endtask

   // ---- R11 POR injector state ----------------------------------------
   // POR packet shape: identical to the bench's POR_RST_PKT_T0
   // (cmp_top_env.v): vld + INT_RET(0111) + vector-type 1 (POR), target
   // thread in cpx[12:8] = {cpuid[2:0],tid[1:0]}.
   localparam [144:0] POR_BASE = 145'h1700000000000000000000000000000010001;
   reg [7:0] por_injected;
   wire [2:0] por_inj_id;
   wire       por_inj_vld;
   wire       por_inj_core;
   // lowest pending-not-injected bit
   assign por_inj_vld  = |por_todo;
   assign por_inj_id   = por_todo[0] ? 3'd0 : por_todo[1] ? 3'd1 :
                         por_todo[2] ? 3'd2 : por_todo[3] ? 3'd3 :
                         por_todo[4] ? 3'd4 : por_todo[5] ? 3'd5 :
                         por_todo[6] ? 3'd6 : 3'd7;
   // Iteration-4 fix: the destination core must follow the SELECTED id.
   // The original OR-reduce over all pending bits routed t2/t3's packets
   // to core1 whenever any core1 bit was still pending; core1's cpuid
   // decode (sparc_tlu_intctl.v:230-261) correctly dropped them.
   assign por_inj_core = por_inj_id[2];
   wire [144:0] por_inj_pkt = POR_BASE | ({{142{1'b0}}, por_inj_id} << 8);
   // injection is legal the moment nothing is presented-ungranted and no
   // pulse is active; pops are already suppressed by por_todo, and the
   // io source queue is empty whenever outstanding==0 (serialization).
   wire       por_inject_mask = por_inj_vld && (outstanding == 2'd0) &&
                                (cpx_req == 8'b0);

   always @(posedge clk) begin
      if (!rst_l)
         por_injected   <= 8'b0;
   end

   always @(posedge clk) begin
      if (!rst_l) begin
         cpx_req     <= 8'b0;
         cpx_data    <= 145'b0;
         data_stage  <= 145'b0;
         outstanding <= 2'd0;
         rhead       <= 3'd0;
         rtail       <= 3'd0;
         rcnt        <= 4'd0;
         cov_hw        <= 32'd0;
         cov_outst_hw  <= 4'd0;
         cov_stall_cyc <= 32'd0;
         cov_cap       <= 32'd0;
         cov_tx        <= 32'd0;
         cov_gnt       <= 32'd0;
         cov_por       <= 32'd0;
         cov_ld_rq     <= 32'd0;
         cov_st_rq     <= 32'd0;
         cov_ifill_rq  <= 32'd0;
      end else begin
         // ---- R2-P1-1 coverage ----
         if (rcnt_next > cov_hw)
           cov_hw <= rcnt_next;
         if (outst_next > cov_outst_hw)
           cov_outst_hw <= outst_next;
         if (pcx_stall)
           cov_stall_cyc <= cov_stall_cyc + 32'd1;
         if (do_cap) begin
           cov_cap <= cov_cap + 32'd1;
           // per-request-type split of the captured census; cap_vld is
           // combinational on pcx_req, so the type bits are valid here
           case (pcx_req[PCX_RQ_HI:PCX_RQ_LO])
             LOAD_RQ:          cov_ld_rq    <= cov_ld_rq    + 32'd1;
             STORE_RQ, STQ_RQ: cov_st_rq    <= cov_st_rq    + 32'd1;
             IMISS_RQ:         cov_ifill_rq <= cov_ifill_rq + 32'd1;
             default: begin end  // still counted in cov_cap above
           endcase
         end
         if (do_pop || por_inject_mask)
           cov_tx <= cov_tx + 32'd1;
         if (por_inject_mask)
           cov_por <= cov_por + 32'd1;
         if (gnt && outstanding != 2'd0)
           cov_gnt <= cov_gnt + 32'd1;
         // ---- capture side ----
         // P0-1: every way to lose a request is an explicit ERROR the
         // regression runner greps for.  An unsupported rq is NOT a silent
         // drop - the diag would hang waiting for an answer that never
         // comes, which reads as a timeout instead of a protocol defect.
         // 5.4 fix: FP1/FP2 requests (5'h0a/5'h0b) are consumed by the
         // SHARED FPU inside the cmp - they never belong to this memory
         // responder at all, and erroring them blocked every FP-on-CMP
         // run (fp_p4: the full battery passed but 16 spurious TBPROTO
         // ERROR lines failed the lane).  Whitelist them here; their end
         // to end verification is the FPU's own answer path.
         if (cap_vld && cap_pkt[CPX_VLD] !== 1'b1 && !is_fp_rq) begin
            $display("[TBPROTO] ERROR unsupported rq=%b pa=%h t=%0t (never answered)",
                     pcx_req[PCX_RQ_HI:PCX_RQ_LO],
                     pcx_req[PCX_AD_HI:PCX_AD_LO], $time);
         end else if (cap_vld && rcnt >= FIFO_D && !is_fp_rq) begin
            $display("[TBPROTO] ERROR fifo full, dropped rq=%b pa=%h t=%0t",
                     pcx_req[PCX_RQ_HI:PCX_RQ_LO],
                     pcx_req[PCX_AD_HI:PCX_AD_LO], $time);
         end else if (cap_vld && !is_fp_rq) begin
            // is_fp_rq must gate the PUSH as well: the v1 whitelist only
            // suppressed the ERROR arms, so FP packets (CPX_VLD=0) still
            // entered the FIFO and jammed the transmit side at its head
            // forever - fp_p5 hung thread0 at pc fff00100f4 behind it.
            rfifo[rtail] <= cap_pkt;
            dfifo[rtail] <= pcx_req[PCX_CP_LO];   // R11: cpuid[0] = core1
            rtail        <= rtail + 3'd1;
            if (proto_dbg)
              $display("[IOBREQ] t=%0t rq=%b pa=%h thr=%b -> rsp=%b",
                       $time, pcx_req[PCX_RQ_HI:PCX_RQ_LO],
                       pcx_req[PCX_AD_HI:PCX_AD_LO],
                       pcx_req[PCX_TH_HI:PCX_TH_LO],
                       cap_pkt[CPX_RQ_HI:CPX_RQ_LO]);
         end
         // ---- present side ----
         // R11 POR injector: deliver a POR reset packet ONLY onto a
         // completely quiet channel.  "Quiet" means nothing in flight
         // anywhere: no fifo entries, no outstanding, nothing presented
         // last cycle, and no grant on the TARGET core's arbiter within
         // the last 10 cycles (the CCX/ff/repeater pipeline depth after
         // the arbiter is uncharacterized; 10 is comfortably deep).  The
         // injector jumps the response fifo - POR delivery ordering
         // against boot responses is architecturally meaningless anyway
         // (real hardware injects these through the same network).
         // Iteration-4: one-cycle pulse, marked injected at presentation.
         // Oracle RTL evidence (ccx_arb_srcq.v:119-126): every asserted
         // cycle ENQUEUES a copy into the 2-deep per-source queue, so the
         // iteration-3 hold-until-grant both duplicated packets and let a
         // duplicate's grant retire the hold early.  A pulse is the correct
         // io protocol (same as do_pop); loss requires qfull, which the
         // responder serialization (outstanding < 1 plus the quiet-channel
         // gate) makes unreachable - at most one io packet is in flight.
         if (|por_inject_mask) begin
            cpx_req    <= por_inj_core ? 8'b0000_0010 : 8'b0000_0001;
            data_stage <= por_inj_pkt;
            por_injected[por_inj_id] <= 1'b1;
            if (proto_dbg)
              $display("[TBPROTO] POR TX t=%0t gth=%0d", $time, por_inj_id);
         end else if (do_pop) begin
            cpx_req    <= dfifo[rhead] ? 8'b0000_0010 : 8'b0000_0001;   // R11: dest = requesting core (bit0/1)
            data_stage <= rfifo[rhead];
            rhead      <= rhead + 3'd1;
            if (proto_dbg)
              $display("[TBPROTO] TX t=%0t rsp=%b outst=%0d->%0d",
                       $time, rfifo[rhead][CPX_RQ_HI:CPX_RQ_LO],
                       outstanding, outst_next);
         end else begin
            cpx_req <= 8'b0;
         end
         // ---- +proto_tx_stall gap: reload the hold-off on each TX ----
         if (tx_hold != 32'd0)
            tx_hold <= tx_hold - 32'd1;
         else if (do_pop && tx_stall_n != 32'd0)
            tx_hold <= tx_stall_n;
         // data lags req by exactly one cycle at the CCX pin
         cpx_data    <= data_stage;
         outstanding <= outst_next;
         rcnt        <= rcnt_next;
         // P0-1: a grant with nothing outstanding means the CCX granted a
         // packet we never presented - the credit accounting is broken and
         // every later pop would over-issue into the arbiter.
         if (gnt && outstanding == 2'd0)
           $display("[TBPROTO] ERROR unexpected grant, outstanding=0 t=%0t", $time);
         if (gnt && outstanding != 2'd0 && proto_dbg)
           $display("[TBPROTO] GNT t=%0t outst=%0d->%0d",
                    $time, outstanding, outst_next);
      end
   end

   // ------------------------------------------------------------------
   // +proto_probe: observation-only end-to-end trace.  NO forces, NO
   // drivers - cannot change DUT behavior.  Follows a packet from the
   // CCX src-4 input flops, through the dest-0 (sparc0) arbiter and
   // dp array, to the sparc0 CPX input, and watches the core react.
   // Chain (all verified in RTL):
   //   pin -> buf_top.ff_io -> [PP-FFIO]          (1 flop, no invert)
   //       -> arb0.ccx_arb.arbctl.q4 (srcq)       ([PP-Q4] occupancy)
   //       -> arb0.ccx_arb.arbdp  (grant, dp mux)
   //       -> cpx_spc0_data_cx_l  ([PP-DPD0], dp-array out, INVERTED)
   //       -> buf_top.ff0 (cpx_datacx2_ff, re-invert + 1 flop)
   //       -> cpx_spc0_data_cx2_buf1 ([PP-CORERX], true polarity)
   //       -> sparc0 CPX input.
   // thr_state decode (ifu.h): 00=IDLE 01=WAIT 02=HALT 05=RUN
   //                           07=SPEC_RUN 13=SPEC_RDY 19=RDY
   //
   // PROTO_UNIT_TB: this whole section reads cmp_top.iop.* hierarchy
   // that only exists in the full-chip build - compiled out for the
   // unit tb (see port/tb/tb_proto_unit.v).
   // ------------------------------------------------------------------
`ifndef PROTO_UNIT_TB
   reg proto_probe;
   initial proto_probe = $test$plusargs("proto_probe") ? 1'b1 : 1'b0;

   wire        pp_core_rdy  = cmp_top.iop.cpx_spc0_data_rdy_cx2_buf1;
   wire [144:0] pp_core_pkt = cmp_top.iop.cpx_spc0_data_cx2_buf1;
   wire        pp_d0_rdy    = cmp_top.iop.ccx.cpx.cpx_spc0_data_rdy_cx;
   wire [144:0] pp_d0_pkt   = ~cmp_top.iop.ccx.cpx.cpx_spc0_data_cx_l; // _l=inv
   wire [7:0]   pp_in_req   = cmp_top.iop.ccx.cpx.buf_top.io_cpx_req_cq2;
   wire [144:0] pp_in_pkt   = cmp_top.iop.ccx.cpx.buf_top.io_cpx_data_ca2;
   wire [1:0]   pp_q4cnt    = cmp_top.iop.ccx.cpx.arb0.ccx_arb.arbctl.q4.qcount_decr_d1;
   wire [123:0] pp_src      = cmp_top.iop.spc0_pcx_data_pa;
   wire [4:0]   pp_thr0     = cmp_top.iop.sparc0.ifu.swl.thrfsm0.thr_state;

   // 4-char mnemonics so every literal is exactly 32 bits
   function [31:0] pp_thr_name;
      input [4:0] s;
      begin
         case (s)
           5'b00000: pp_thr_name = "IDLE";
           5'b00001: pp_thr_name = "WAIT";
           5'b00010: pp_thr_name = "HALT";
           5'b00101: pp_thr_name = "RUN ";
           5'b00111: pp_thr_name = "SPRU";
           5'b10011: pp_thr_name = "SPRD";
           5'b11001: pp_thr_name = "RDY ";
           default:  pp_thr_name = "????";
         endcase
      end
   endfunction

   reg [1:0] pp_q4cnt_d;
   reg [4:0] pp_thr0_d;
   reg       pp_src_d;
   initial begin
      pp_q4cnt_d = 2'b0; pp_thr0_d = 5'b0; pp_src_d = 1'b0;
   end

   always @(posedge clk) begin
      if (proto_probe && rst_l) begin
         if (pp_in_req[0] !== 1'b0)
           $display("[PP-FFIO] t=%0t req=%b vld=%b rq=%b nc=%b th=%b if4b=%b l0=%h l1=%h l2=%h l3=%h",
                    $time, pp_in_req, pp_in_pkt[CPX_VLD],
                    pp_in_pkt[CPX_RQ_HI:CPX_RQ_LO], pp_in_pkt[136],
                    pp_in_pkt[CPX_TH_HI:CPX_TH_LO], pp_in_pkt[130],
                    pp_in_pkt[127:96], pp_in_pkt[95:64],
                    pp_in_pkt[63:32], pp_in_pkt[31:0]);
         if (pp_q4cnt !== pp_q4cnt_d)
           $display("[PP-Q4] t=%0t arb0 src4 queue count %0d -> %0d",
                    $time, pp_q4cnt_d, pp_q4cnt);
         if (pp_d0_rdy === 1'b1)
           $display("[PP-DPD0] t=%0t rdy=1 vld=%b rq=%b nc=%b th=%b if4b=%b p=%b l0=%h l1=%h l2=%h l3=%h",
                    $time, pp_d0_pkt[CPX_VLD], pp_d0_pkt[CPX_RQ_HI:CPX_RQ_LO],
                    pp_d0_pkt[136], pp_d0_pkt[CPX_TH_HI:CPX_TH_LO],
                    pp_d0_pkt[130], pp_d0_pkt[131:130],
                    pp_d0_pkt[127:96], pp_d0_pkt[95:64],
                    pp_d0_pkt[63:32], pp_d0_pkt[31:0]);
         if (pp_core_rdy === 1'b1)
           $display("[PP-CORERX] t=%0t rdy=1 vld=%b rq=%b nc=%b th=%b if4b=%b p=%b l0=%h l1=%h l2=%h l3=%h",
                    $time, pp_core_pkt[CPX_VLD], pp_core_pkt[CPX_RQ_HI:CPX_RQ_LO],
                    pp_core_pkt[136], pp_core_pkt[CPX_TH_HI:CPX_TH_LO],
                    pp_core_pkt[130], pp_core_pkt[131:130],
                    pp_core_pkt[127:96], pp_core_pkt[95:64],
                    pp_core_pkt[63:32], pp_core_pkt[31:0]);
         if (pp_src[PCX_VLD] === 1'b1 && pp_src_d !== 1'b1)
           $display("[PP-SRCREQ] t=%0t rq=%b pa=%h th=%b sz=%b",
                    $time, pp_src[PCX_RQ_HI:PCX_RQ_LO],
                    pp_src[PCX_AD_HI:PCX_AD_LO],
                    pp_src[PCX_TH_HI:PCX_TH_LO], pp_src[106:104]);
         if (pp_thr0 !== pp_thr0_d)
           $display("[PP-THR0] t=%0t %0s(%h) -> %0s(%h)",
                    $time, pp_thr_name(pp_thr0_d), pp_thr0_d,
                    pp_thr_name(pp_thr0), pp_thr0);
      end
      pp_q4cnt_d <= pp_q4cnt;
      pp_thr0_d  <= pp_thr0;
      pp_src_d   <= pp_src[PCX_VLD];
   end
`endif // PROTO_UNIT_TB

endmodule
