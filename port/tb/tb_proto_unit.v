// ---------------------------------------------------------------------
// port/tb/tb_proto_unit.v - directed unit testbench for the protocol
// CPX responder (port/env/tb_lsu_protocol.v).
//
// R3-P1-1: closes the R2 acceptance gap.  Every system regression is
// latency-bound (fifo_hw 1/8, stall_cyc 0 in all 18 R2 proto runs,
// +proto_tx_stall=100 only reached 2/8), so the P0-1 credit backpressure
// was proven SAFE but never EXERCISED.  This tb instantiates the
// responder directly and plays the CCX side at the pins:
//
//   phase 0  reset + idle: no stall, no presentations while empty
//   phase 1  one LOAD_RQ and one STORE_RQ end to end (capture, FIFO,
//            presentation, grant, payload at the CPX pin)
//   phase 2  saturation: TX grants withheld, one request per cycle
//            until pcx_stall is observed, then CREDITS-1 more (the
//            stall is combinational on rcnt_next, so the observation
//            cycle's request is already in flight and counted) - the
//            FIFO must land on exactly 8/8 with no tripwire, and
//            pcx_stall must hold HIGH across 12+ checked cycles
//   phase 3  grant-on drain: FIFO 8 -> 0, census intact
//   phase 4  back-to-back: 6 IMISS_RQ on consecutive cycles must give
//            6 consecutive cpx_req presentations, all granted
//   phase 5  the three tripwires, each fired EXACTLY once (none has
//            ever fired in a system run - this is the only place they
//            are proven live):
//              (a) unsupported rq type           -> never answered
//              (b) one request past the budget   -> fifo full, dropped
//              (c) grant with nothing outstanding -> unexpected grant
//
// Reference model: an independent checker mirrors the FIFO/outstanding
// state and predicts pcx_stall, cpx_req and cpx_data EVERY cycle from
// the driven wires alone; expected payloads are recomputed from the
// boot-image preload pattern, not from the DUT's build_resp.  PROTO TB
// PASS appears only if every cycle matched and the census closed.
//
// Compile with -DPROTO_UNIT_TB (see the proto-unit Makefile target):
// tb_lsu_protocol then reads local boot-image shadow arrays (preloaded
// below) and its +proto_probe section is compiled out.  The full-chip
// build never defines the macro, so the shipped netlist is unchanged.
//
//   make -C port proto-unit
// ---------------------------------------------------------------------
`timescale 1ps/1ps
module tb_proto_unit;

   // ---- DUT wiring ---------------------------------------------------
   reg          clk;
   reg          rst_l;
   reg  [123:0] pcx_req;
   reg          pcx_req_rdy;
   wire         pcx_stall;
   wire  [7:0]  cpx_req;
   wire [144:0] cpx_data;

   reg  [1:0]   m_outst;                    // model outstanding (below)
   reg          grant_en;                   // model-gated continuous grant
   reg          grant_pulse;                // one-shot grant (tripwire c)
   wire         g0 = grant_pulse | (grant_en && (m_outst != 2'd0));
   wire [7:0]   cpx_grant = {7'b0, g0};

   tb_lsu_protocol u_dut (
      .clk        (clk),
      .rst_l      (rst_l),
      .pcx_req    (pcx_req),
      .pcx_req_rdy(pcx_req_rdy),
      .pcx_stall  (pcx_stall),
      .cpx_req    (cpx_req),
      .cpx_data   (cpx_data),
      .cpx_grant  (cpx_grant),
      .por_pend   (8'b0)   // R11: no POR injection in the unit bench
   );

   initial clk = 1'b0;
   always #5 clk = ~clk;

   // +proto_tx_stall is a system-run knob; here the tb owns the timing.
   initial begin
      if ($test$plusargs("proto_tx_stall")) begin
         $display("PROTO TB FAIL: +proto_tx_stall is not supported in the unit tb");
         $finish;
      end
   end

   // ---- constants (iop.h request types) ------------------------------
   localparam [4:0] RQ_IMISS = 5'b10000;
   localparam [4:0] RQ_LOAD  = 5'b00000;
   localparam [4:0] RQ_STORE = 5'b00001;

   // ---- boot-image preload -------------------------------------------
   // Pattern: boot_mem_red[i] = {32'hfeed_0000, i[31:0]}.  The model
   // derives every expected payload from this pattern directly.
   // boot_mem_low is never read (all addresses here are RED window).
   reg [31:0] pre_i;
   initial begin
      for (pre_i = 32'd0; pre_i < 32'd16384; pre_i = pre_i + 32'd1)
        u_dut.boot_mem_red[pre_i[13:0]] = {32'hfeed_0000, pre_i};
   end

   // ---- PCX packet builder (iop.h field positions) -------------------
   function [123:0] mk_pcx;
      input [4:0]  rq;
      input [39:0] pa;
      input [1:0]  th;
      input [1:0]  pid;
      input [2:0]  cp;
      reg [123:0]  p;
      begin
         p          = 124'b0;
         p[123]     = 1'b1;              // PCX_VLD
         p[122:118] = rq;                // PCX_RQ
         p[116:114] = cp;                // PCX_CP (requesting cpu)
         p[113:112] = th;                // PCX_TH
         p[108:107] = pid;               // PCX_P
         p[103:64]  = pa;                // PCX_AD
         mk_pcx     = p;
      end
   endfunction

   // ---- expected CPX response ----------------------------------------
   // Built ONLY from the iop.h field positions and the preload pattern
   // above - deliberately not a copy of the DUT's build_resp, so a
   // bit-position slip in the DUT shows up as a cpx_data mismatch.
   function [144:0] exp_resp;
      input [123:0] pr;
      reg [144:0]   p;
      reg [39:0]    pa;
      reg [31:0]    pw;
      begin
         pa = pr[103:64];
         p  = 145'b0;
         p[144]     = 1'b1;              // CPX_VLD
         p[135:134] = pr[113:112];       // thread passthrough
         // P0-1 matrix: CPX cpuid must echo PCX_CP on EVERY response.
         // The cpuid equality gate cpx_local_st_ack_type
         // (lsu_qctl2.v:2110) feeds cpx_st_ack_tid -> stb_state_ack,
         // the ordering bookkeeping (retirement itself is
         // cpuid-independent); the pre-fix responder left these bits
         // zero, silently disabling that bookkeeping for core1.
         p[120:118] = pr[116:114];       // cpuid passthrough
         pw = pa[2] ? {18'b0, pa[16:3]} : 32'hfeed_0000;   // prog word
         case (pr[122:118])
           RQ_IMISS: begin
              p[143:140] = 4'b0001;      // IFILL_RET
              p[136]     = 1'b1;         // CPX_NC
              p[130]     = 1'b1;         // CPX_IF4B
              p[127:96]  = 32'h0100_0000;
              p[95:64]   = 32'h0100_0000;
              p[63:32]   = 32'h0100_0000;
              p[31:0]    = 32'h0100_0000;
              case (pa[3:2])
                2'd0: p[127:96] = pw;
                2'd1: p[95:64]  = pw;
                2'd2: p[63:32]  = pw;
                2'd3: p[31:0]   = pw;
              endcase
           end
           RQ_LOAD: begin
              p[143:140] = 4'b0000;      // LOAD_RET
              p[136]     = 1'b1;         // CPX_NC
              // R3.5 P0-1: mirror the doubleword into both halves of the
              // 16B frame, matching the DUT's fixed LOAD_RET layout (the
              // LSU reads [127:64] at pa[3]=0, [63:0] at pa[3]=1).
              p[127:64]  = {32'hfeed_0000, {18'b0, pa[16:3]}};
              p[63:0]    = {32'hfeed_0000, {18'b0, pa[16:3]}};
           end
           RQ_STORE, 5'b00111: begin     // STORE_RQ / STQ_RQ -> ST_ACK
              p[143:140] = 4'b0100;
              p[131:130] = pr[108:107];  // pkt id passthrough
           end
           default: p[144] = 1'b0;       // unsupported: never answered
         endcase
         exp_resp = p;
      end
   endfunction

   // ---- independent reference model ----------------------------------
   // All posedge reads see pre-commit (previous-cycle) values and all
   // writes are NBA, so checker, model and DUT agree on which cycle is
   // being compared - race-free by construction.
   reg [144:0] exp_pkt;
   reg         exp_v;
   reg         m_cap, m_pop;
   reg [3:0]   m_rcnt, m_rcnt_n;
   reg [1:0]   m_outst_n;
   reg [2:0]   m_rhead, m_rtail;
   reg [144:0] m_fifo [0:7];
   reg [144:0] m_data_stage;
   reg [144:0] m_data_q;
   reg         m_pop_q;
   reg         e_stall;
   reg [15:0]  m_cap_tot, m_tx_tot, m_gnt_tot;
   reg [15:0]  cnt_unsup, cnt_full, cnt_ugnt;

   wire busy = (m_rcnt != 4'd0) || (m_outst != 2'd0);

   always @* begin
      exp_pkt   = exp_resp(pcx_req);
      exp_v     = exp_pkt[144];
      m_cap     = (pcx_req_rdy === 1'b1) && (pcx_req[123] === 1'b1)
                  && (exp_v === 1'b1) && (m_rcnt < 4'd8);
      m_pop     = (m_rcnt != 4'd0) && (m_outst < 2'd2);
      m_rcnt_n  = m_rcnt + {3'b0, m_cap} - {3'b0, m_pop};
      m_outst_n = m_outst + {1'b0, m_pop}
                  - ((g0 === 1'b1 && m_outst != 2'd0) ? 2'd1 : 2'd0);
      e_stall   = (m_rcnt_n + 4'd3) > 4'd8;
   end

   // ---- stimulus: the CCX side, one clocked state machine ------------
   localparam S_RESET=0, S_IDLE=1, S_P1A=2, S_P1B=3, S_P1S=4, S_P1T=5,
              S_SAT=6, S_HOLD=7, S_DRAIN=8, S_B2B=9, S_B2BW=10,
              S_UNSUP=11, S_UNSUPW=12, S_REFILL=13, S_TRIPF=14,
              S_TRIPFW=15, S_REDRAIN=16, S_GNTPRE=17, S_GNT=18,
              S_GNTW=19, S_FINAL=20;
   reg [5:0]  state;
   reg [3:0]  rst_cnt, hold_cnt, waitc;
   reg        seen_busy;
   reg [39:0] sat_pa, b2b_pa;
   reg        sat_counting;
   reg [1:0]  sat_remaining;
   reg [3:0]  b2b_j;
   reg [31:0] cyc;
   reg [15:0] req_total, b2b_req0;
   reg        b2b_win, b2b_seen;
   reg [31:0] b2b_first, b2b_last;

   initial begin
      rst_l = 1'b0;        pcx_req = 124'b0;      pcx_req_rdy = 1'b0;
      grant_en = 1'b0;     grant_pulse = 1'b0;
      state = S_RESET;     rst_cnt = 4'd0;        hold_cnt = 4'd0;
      waitc = 4'd0;        seen_busy = 1'b0;
      sat_pa = 40'hfff0001000;  b2b_pa = 40'hfff0002010;
      sat_counting = 1'b0; sat_remaining = 2'd0;
      b2b_j = 4'd0;        cyc = 32'd0;
      req_total = 16'd0;   b2b_req0 = 16'd0;
      b2b_win = 1'b0;      b2b_seen = 1'b0;
      b2b_first = 32'd0;   b2b_last = 32'd0;
      m_rcnt = 4'd0;       m_outst = 2'd0;
      m_rhead = 3'd0;      m_rtail = 3'd0;
      m_data_stage = 145'b0; m_data_q = 145'b0;   m_pop_q = 1'b0;
      m_cap_tot = 16'd0;   m_tx_tot = 16'd0;      m_gnt_tot = 16'd0;
      cnt_unsup = 16'd0;   cnt_full = 16'd0;      cnt_ugnt = 16'd0;
   end

   task ut_fail;
      input [8*64-1:0] msg;
      begin
         $display("PROTO TB FAIL: %0s (state=%0d cyc=%0d)", msg, state, cyc);
         $finish;
      end
   endtask

   // checker + model update: compare the cycle that just ended at the
   // pins, then advance the model state.
   always @(posedge clk) begin
      if (!rst_l) begin
         m_rcnt <= 4'd0;   m_outst <= 2'd0;
         m_rhead <= 3'd0;  m_rtail <= 3'd0;
         m_data_stage <= 145'b0;  m_data_q <= 145'b0;  m_pop_q <= 1'b0;
         m_cap_tot <= 16'd0; m_tx_tot <= 16'd0; m_gnt_tot <= 16'd0;
         cnt_unsup <= 16'd0; cnt_full <= 16'd0; cnt_ugnt <= 16'd0;
         req_total <= 16'd0; b2b_req0 <= 16'd0;
         b2b_win <= 1'b0;    b2b_seen <= 1'b0;
         b2b_first <= 32'd0; b2b_last <= 32'd0;
      end else begin
         // ---- per-cycle output checks ----
         if (pcx_stall !== e_stall)
           ut_fail("pcx_stall mismatch vs model");
         if (cpx_req !== {7'b0, m_pop_q})
           ut_fail("cpx_req mismatch vs model");
         if (cpx_data !== m_data_q)
           ut_fail("cpx_data mismatch vs model");
         // ---- internal state cross-check (localizes drift) ----
         if (u_dut.rcnt !== m_rcnt || u_dut.outstanding !== m_outst ||
             u_dut.rhead !== m_rhead || u_dut.rtail !== m_rtail)
           ut_fail("DUT FIFO state diverged from model");
         // ---- tripwire mirroring (each must fire exactly once) ----
         if (pcx_req_rdy === 1'b1 && pcx_req[123] === 1'b1) begin
            if (exp_v !== 1'b1)
              cnt_unsup <= cnt_unsup + 16'd1;
            else if (m_rcnt >= 4'd8)
              cnt_full <= cnt_full + 16'd1;
         end
         if (g0 === 1'b1 && m_outst == 2'd0)
           cnt_ugnt <= cnt_ugnt + 16'd1;
         // ---- global presentation census + b2b window span ----
         // Counted here (not in the sequencer) so presentations that
         // happen while the sequencer is still driving are not missed.
         if (cpx_req[0] === 1'b1) begin
            req_total <= req_total + 16'd1;
            if (b2b_win) begin
               if (!b2b_seen) begin
                  b2b_seen  <= 1'b1;
                  b2b_first <= cyc;
               end
               b2b_last <= cyc;
            end
         end
         // ---- model update (mirrors the DUT datapath) ----
         if (m_cap) begin
            m_fifo[m_rtail] <= exp_pkt;
            m_rtail <= m_rtail + 3'd1;
         end
         if (m_pop) begin
            m_data_stage <= m_fifo[m_rhead];
            m_rhead <= m_rhead + 3'd1;
         end
         m_data_q <= m_data_stage;
         m_pop_q  <= m_pop;
         m_rcnt   <= m_rcnt_n;
         m_outst  <= m_outst_n;
         m_cap_tot <= m_cap_tot + {15'b0, m_cap};
         m_tx_tot  <= m_tx_tot + {15'b0, m_pop};
         if (g0 === 1'b1 && m_outst != 2'd0)
           m_gnt_tot <= m_gnt_tot + 16'd1;
      end
   end

   always @(posedge clk) begin
      cyc <= cyc + 32'd1;
      if (cyc > 32'd4000) begin
         $display("PROTO TB FAIL: watchdog timeout (state=%0d)", state);
         $finish;
      end
      // defaults for this cycle's drives (overridden below as needed)
      pcx_req_rdy <= 1'b0;
      pcx_req     <= 124'b0;
      grant_pulse <= 1'b0;
      case (state)
        S_RESET: begin
           if (rst_cnt == 4'd5) begin
              rst_l <= 1'b1;
              $display("[TBPROTO] UNIT TB: phase 0 reset-idle");
              state <= S_IDLE;
           end else
             rst_cnt <= rst_cnt + 4'd1;
        end
        S_IDLE: begin
           if (pcx_stall !== 1'b0 || cpx_req !== 8'b0)
             ut_fail("idle: stall or presentation while FIFO empty");
           if (rst_cnt == 4'd8) begin
              grant_en <= 1'b1;
              $display("[TBPROTO] UNIT TB: phase 1 single LOAD_RQ handshake");
              state    <= S_P1A;
           end else
             rst_cnt <= rst_cnt + 4'd1;
        end
        S_P1A: begin
           pcx_req     <= mk_pcx(RQ_LOAD, 40'hfff0000010, 2'd0, 2'd0, 3'd2);
           pcx_req_rdy <= 1'b1;
           state       <= S_P1B;
        end
        S_P1B: begin
           if (busy) seen_busy <= 1'b1;
           else if (seen_busy) begin
              seen_busy <= 1'b0;
              $display("[TBPROTO] UNIT TB: phase 1b STORE_RQ -> ST_ACK");
              state     <= S_P1S;
           end
        end
        S_P1S: begin
           pcx_req     <= mk_pcx(RQ_STORE, 40'hfff0000018, 2'd1, 2'b01, 3'd4);
           pcx_req_rdy <= 1'b1;
           state       <= S_P1T;
        end
        S_P1T: begin
           if (busy) seen_busy <= 1'b1;
           else if (seen_busy) begin
              seen_busy <= 1'b0;
              grant_en  <= 1'b0;          // withhold grants: saturate
              $display("[TBPROTO] UNIT TB: phase 2 saturation burst (grants withheld)");
              state     <= S_SAT;
           end
        end
        // saturation: one request per cycle; after pcx_stall is first
        // observed drive CREDITS-1 more (the observation cycle's request
        // is already in flight - stall is combinational on rcnt_next),
        // then stop.  The FIFO must land on exactly 8/8, no tripwire.
        S_SAT: begin
           if (pcx_stall === 1'b1 && !sat_counting) begin
              sat_counting  <= 1'b1;
              sat_remaining <= 2'd1;
           end
           if (!sat_counting || sat_remaining != 2'd0) begin
              pcx_req     <= mk_pcx(RQ_LOAD, sat_pa, 2'd0, 2'd0, 3'd2);
              pcx_req_rdy <= 1'b1;
              sat_pa      <= sat_pa + 40'd8;
              if (sat_counting)
                sat_remaining <= sat_remaining - 2'd1;
           end else begin
              hold_cnt <= 4'd12;
              $display("[TBPROTO] UNIT TB: phase 2b stall hold at the credit boundary");
              state    <= S_HOLD;
           end
        end
        S_HOLD: begin
           if (pcx_stall !== 1'b1)
             ut_fail("pcx_stall dropped during the hold");
           if (hold_cnt != 4'd0)
             hold_cnt <= hold_cnt - 4'd1;
           else begin
              grant_en  <= 1'b1;          // CCX grants again: drain
              seen_busy <= 1'b0;
              $display("[TBPROTO] UNIT TB: phase 3 grant-on drain");
              state     <= S_DRAIN;
           end
        end
        S_DRAIN: begin
           if (busy) seen_busy <= 1'b1;
           else if (seen_busy) begin
              seen_busy <= 1'b0;
              b2b_pa    <= 40'hfff0002010;
              b2b_j     <= 4'd0;
              b2b_win   <= 1'b1;
              b2b_seen  <= 1'b0;
              b2b_req0  <= req_total;
              $display("[TBPROTO] UNIT TB: phase 4 back-to-back IMISS x6");
              state     <= S_B2B;
           end
        end
        // back-to-back: 6 IMISS packets on consecutive cycles, grants
        // on.  All 6 must be captured (rdy is a per-cycle strobe) and
        // presented as 6 CONSECUTIVE cpx_req cycles - the handshake
        // the CCX srcq depends on (N consecutive req cycles = N packets).
        S_B2B: begin
           pcx_req     <= mk_pcx(RQ_IMISS, b2b_pa, b2b_j[1:0], 2'd0, {b2b_j[1:0], 1'b0});
           pcx_req_rdy <= 1'b1;
           b2b_pa      <= b2b_pa + 40'd12;
           b2b_j       <= b2b_j + 4'd1;
           if (b2b_j == 4'd5)
             state <= S_B2BW;
        end
        S_B2BW: begin
           if (busy) seen_busy <= 1'b1;
           else if (seen_busy) begin
              // 6 presentations inside a 5-cycle span = 6 CONSECUTIVE
              // cpx_req cycles (one packet per cycle, per-cycle strobe).
              if ((req_total - b2b_req0) != 16'd6)
                ut_fail("back-to-back presentation count != 6");
              if (!b2b_seen || (b2b_last - b2b_first) != 32'd5)
                ut_fail("back-to-back presentations not consecutive");
              b2b_win   <= 1'b0;
              seen_busy <= 1'b0;
              state     <= S_UNSUP;
           end
        end
        // ---- tripwire (a): unsupported rq type ----
        S_UNSUP: begin
           pcx_req     <= mk_pcx(5'b11111, 40'hfff000f008, 2'd1, 2'd0, 3'd0);
           pcx_req_rdy <= 1'b1;
           waitc       <= 4'd3;
           $display("[TBPROTO] UNIT TB: phase 5 tripwire (a) unsupported rq");
           state       <= S_UNSUPW;
        end
        S_UNSUPW: begin
           if (waitc == 4'd0) begin
              if (cnt_unsup != 16'd1)
                ut_fail("unsupported-rq tripwire did not fire exactly once");
              grant_en     <= 1'b0;
              sat_pa       <= 40'hfff0003000;
              sat_counting <= 1'b0;
              sat_remaining <= 2'd0;
              $display("[TBPROTO] UNIT TB: phase 5 refill to 8/8");
              state        <= S_REFILL;
           end else
             waitc <= waitc - 4'd1;
        end
        // ---- refill to 8/8 (same credit-limited burst as S_SAT) ----
        S_REFILL: begin
           if (pcx_stall === 1'b1 && !sat_counting) begin
              sat_counting  <= 1'b1;
              sat_remaining <= 2'd1;
           end
           if (!sat_counting || sat_remaining != 2'd0) begin
              pcx_req     <= mk_pcx(RQ_LOAD, sat_pa, 2'd0, 2'd0, 3'd2);
              pcx_req_rdy <= 1'b1;
              sat_pa      <= sat_pa + 40'd8;
              if (sat_counting)
                sat_remaining <= sat_remaining - 2'd1;
           end else begin
              state <= S_TRIPF;
           end
        end
        // ---- tripwire (b): one request past the credit budget ----
        S_TRIPF: begin
           pcx_req     <= mk_pcx(RQ_LOAD, 40'hfff0003800, 2'd0, 2'd0, 3'd6);
           pcx_req_rdy <= 1'b1;
           waitc       <= 4'd3;
           $display("[TBPROTO] UNIT TB: phase 5 tripwire (b) one past the budget");
           state       <= S_TRIPFW;
        end
        S_TRIPFW: begin
           if (waitc == 4'd0) begin
              if (cnt_full != 16'd1)
                ut_fail("fifo-full tripwire did not fire exactly once");
              grant_en  <= 1'b1;
              seen_busy <= 1'b0;
              state     <= S_REDRAIN;
           end else
             waitc <= waitc - 4'd1;
        end
        S_REDRAIN: begin
           if (busy) seen_busy <= 1'b1;
           else if (seen_busy) begin
              seen_busy <= 1'b0;
              grant_en  <= 1'b0;
              waitc     <= 4'd2;
              state     <= S_GNTPRE;
           end
        end
        // ---- tripwire (c): grant with nothing outstanding ----
        S_GNTPRE: begin
           if (waitc == 4'd0) begin
              grant_pulse <= 1'b1;
              waitc       <= 4'd3;
              $display("[TBPROTO] UNIT TB: phase 5 tripwire (c) unexpected grant");
              state       <= S_GNTW;
           end else
             waitc <= waitc - 4'd1;
        end
        S_GNTW: begin
           if (waitc == 4'd0) begin
              if (cnt_ugnt != 16'd1)
                ut_fail("unexpected-grant tripwire did not fire exactly once");
              waitc <= 4'd2;
              state <= S_FINAL;
           end else
             waitc <= waitc - 4'd1;
        end
        S_FINAL: begin
           if (waitc == 4'd0) begin
              if (m_rcnt != 4'd0 || m_outst != 2'd0)
                ut_fail("not quiescent at finish");
              if (m_cap_tot == 16'd0 || m_cap_tot != m_tx_tot ||
                  m_tx_tot != m_gnt_tot)
                ut_fail("drain census mismatch (captured/tx/granted)");
              if (u_dut.cov_cap != m_cap_tot || u_dut.cov_tx != m_tx_tot ||
                  u_dut.cov_gnt != m_gnt_tot)
                ut_fail("DUT coverage census disagrees with the model");
              if (u_dut.cov_hw != 16'd8)
                ut_fail("fifo high-watermark is not 8/8");
              if (u_dut.cov_outst_hw != 4'd2)
                ut_fail("outstanding high-watermark is not 2/2");
              if (u_dut.cov_stall_cyc == 16'd0)
                ut_fail("pcx_stall never asserted");
              $display("[TBPROTO] UNIT TB: FIFO saturated to 8/8, stall held high, census cap=%0d tx=%0d granted=%0d",
                       m_cap_tot, m_tx_tot, m_gnt_tot);
              u_dut.proto_report;
              $display("PROTO TB PASS");
              $finish;
           end else
             waitc <= waitc - 4'd1;
        end
        default: ut_fail("undefined state");
      endcase
   end

endmodule
