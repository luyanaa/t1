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
   // CPX response injected into CCX source 4 (we drive these, single owner)
   output reg [7:0]  cpx_req,
   output reg [144:0]cpx_data,
   input  [7:0]      cpx_grant
);

   localparam PCX_VLD   = 123;
   localparam PCX_RQ_HI = 122, PCX_RQ_LO = 118;
   localparam PCX_NC    = 117;
   localparam PCX_TH_HI = 113, PCX_TH_LO = 112;
   localparam PCX_AD_HI = 103, PCX_AD_LO = 64;

   localparam CPX_VLD   = 144;
   localparam CPX_RQ_HI = 143, CPX_RQ_LO = 140;
   localparam CPX_TH_HI = 135, CPX_TH_LO = 134;

   localparam IMISS_RQ  = 5'b10000;
   localparam LOAD_RQ   = 5'b00000;
   localparam STORE_RQ  = 5'b00001;
   localparam STQ_RQ    = 5'b00111;
   localparam IFILL_RET = 4'b0001;
   localparam LOAD_RET  = 4'b0000;
   localparam ST_ACK    = 4'b0100;

   localparam FIFO_D    = 8;

   reg proto_dbg;
   initial proto_dbg = $test$plusargs("proto_dbg") ? 1'b1 : 1'b0;

   // ------------------------------------------------------------------
   // Read the SAME boot image the bench loaded.  These mirror the bench
   // (module cmp_top) boot_mem_read / boot_prog_word functions; the
   // hierarchical reg reads are the proven pattern from the old code.
   // ------------------------------------------------------------------
   function [63:0] mem_read64;
      input [39:0] pa;
      begin
         if (pa[39:28] == 12'hfff)
           mem_read64 = cmp_top.boot_mem_red[pa[16:3]];
         else if (pa[39:23] == 17'h0_0000)   // shadow covers PA < 8 MB
           mem_read64 = cmp_top.boot_mem_low[pa[22:3]];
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
              p[63:0] = mem_read64(pa);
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
   wire [144:0] cap_pkt = build_resp(pcx_req);

   reg [144:0]  rfifo [0:FIFO_D-1];
   reg [2:0]    rhead, rtail;
   reg [3:0]    rcnt;

   // ------------------------------------------------------------------
   // Present: one req cycle per packet, data one cycle behind, gated by
   // the 2-deep outstanding counter (i2c_cpx_cnt.v semantics).
   // ------------------------------------------------------------------
   reg [1:0]    outstanding;
   reg [144:0]  data_stage;

   wire do_cap = cap_vld && (cap_pkt[CPX_VLD] === 1'b1) && (rcnt < FIFO_D);
   wire do_pop = (rcnt != 4'd0) && (outstanding < 2'd2);
   wire gnt    = (cpx_grant[0] === 1'b1);

   reg [3:0] rcnt_next;
   reg [1:0] outst_next;
   always @* begin
      rcnt_next   = rcnt;
      outst_next  = outstanding;
      if (do_cap) rcnt_next  = rcnt_next  + 4'd1;
      if (do_pop) rcnt_next  = rcnt_next  - 4'd1;
      if (do_pop) outst_next = outst_next + 2'd1;
      if (gnt && outstanding != 2'd0) outst_next = outst_next - 2'd1;
   end

   initial begin
      cpx_req      = 8'b0;
      cpx_data     = 145'b0;
      data_stage   = 145'b0;
      outstanding  = 2'd0;
      rhead        = 3'd0;
      rtail        = 3'd0;
      rcnt         = 4'd0;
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
      end else begin
         // ---- capture side ----
         if (cap_vld && cap_pkt[CPX_VLD] !== 1'b1) begin
            if (proto_dbg)
              $display("[TBPROTO] DROP unknown rq t=%0t rq=%b pa=%h",
                       $time, pcx_req[PCX_RQ_HI:PCX_RQ_LO],
                       pcx_req[PCX_AD_HI:PCX_AD_LO]);
         end else if (cap_vld && rcnt >= FIFO_D) begin
            $display("[TBPROTO] ERROR fifo full, dropped rq=%b pa=%h t=%0t",
                     pcx_req[PCX_RQ_HI:PCX_RQ_LO],
                     pcx_req[PCX_AD_HI:PCX_AD_LO], $time);
         end else if (cap_vld) begin
            rfifo[rtail] <= cap_pkt;
            rtail        <= rtail + 3'd1;
            if (proto_dbg)
              $display("[IOBREQ] t=%0t rq=%b pa=%h thr=%b -> rsp=%b",
                       $time, pcx_req[PCX_RQ_HI:PCX_RQ_LO],
                       pcx_req[PCX_AD_HI:PCX_AD_LO],
                       pcx_req[PCX_TH_HI:PCX_TH_LO],
                       cap_pkt[CPX_RQ_HI:CPX_RQ_LO]);
         end
         // ---- present side ----
         if (do_pop) begin
            cpx_req    <= 8'b0000_0001;      // one cycle = one packet, dest 0
            data_stage <= rfifo[rhead];
            rhead      <= rhead + 3'd1;
            if (proto_dbg)
              $display("[TBPROTO] TX t=%0t rsp=%b outst=%0d->%0d",
                       $time, rfifo[rhead][CPX_RQ_HI:CPX_RQ_LO],
                       outstanding, outst_next);
         end else begin
            cpx_req <= 8'b0;
         end
         // data lags req by exactly one cycle at the CCX pin
         cpx_data    <= data_stage;
         outstanding <= outst_next;
         rcnt        <= rcnt_next;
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
   // ------------------------------------------------------------------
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

endmodule
