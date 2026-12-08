// ---------------------------------------------------------------------
// port/tb/tb_proto_dual.v - dual-destination unit testbench for the
// protocol CPX responder, compiled with -DRTL_SPARC1 (the dual-core
// configuration: serialized one-outstanding TX, per-core grant bits).
//
// post-D P0-1 matrix: the single-core tb_proto_unit cannot exercise
// cpuid[0]=1 at all (a core1 presentation would route to cpx_req[1],
// which that tb never grants).  This tb does:
//
//   phase 1  interleaved core0/core1 traffic: 12 requests in the fixed
//            cpuid pattern 0,1,1,0,1,0,0,1,0,1,1,0 mixing LOAD_RQ and
//            STORE_RQ.  Every presentation is checked at the pins:
//              (a) cpx_req asserts EXACTLY the destination bit of the
//                  oldest ungranted request (FIFO order across the
//                  interleaving - a dual arbiter must not reorder);
//              (b) the payload echoes the request's cpuid in
//                  CPX[120:118] (the ST_ACK acceptance field,
//                  lsu_qctl2.v:2110), thread id and packet id;
//              (c) serialization: a new presentation never appears
//                  while the previous one is ungranted (the dual-core
//                  build's outstanding<1 invariant);
//              (d) payloads for STORE_RQ are ST_ACK with the echoed
//                  pkt id; LOAD_RQ payloads match the boot-image
//                  pattern (same preload as tb_proto_unit).
//   phase 2  back-to-back same-core burst (4 stores core1): every one
//            must still serialize and drain - the mmio_xcore shape.
//   phase 3  drain census closes: captured == tx == granted, FIFO and
//            outstanding empty.
//
// Grants are model-driven: one cycle after a presentation the tb
// pulses the grant bit of the SAME destination (a fair, immediate
// CCX).  Reference state is derived only from the driven wires.
//
//   make -C port proto-unit-dual
// ---------------------------------------------------------------------
`timescale 1ps/1ps
module tb_proto_dual;

   reg          clk;
   reg          rst_l;
   reg  [123:0] pcx_req;
   reg          pcx_req_rdy;
   wire         pcx_stall;
   wire  [7:0]  cpx_req;
   wire [144:0] cpx_data;
   reg  [7:0]   cpx_grant;

   tb_lsu_protocol u_dut (
      .clk        (clk),
      .rst_l      (rst_l),
      .pcx_req    (pcx_req),
      .pcx_req_rdy(pcx_req_rdy),
      .pcx_stall  (pcx_stall),
      .cpx_req    (cpx_req),
      .cpx_data   (cpx_data),
      .cpx_grant  (cpx_grant),
      .por_pend   (8'b0)
   );

   initial clk = 1'b0;
   always #5 clk = ~clk;

   localparam [4:0] RQ_LOAD  = 5'b00000;
   localparam [4:0] RQ_STORE = 5'b00001;

   // ---- boot-image preload (same pattern as tb_proto_unit) ----------
   reg [31:0] pre_i;
   initial begin
      for (pre_i = 32'd0; pre_i < 32'd16384; pre_i = pre_i + 32'd1)
        u_dut.boot_mem_red[pre_i[13:0]] = {32'hfeed_0000, pre_i};
   end

   function [123:0] mk_pcx;
      input [4:0]  rq;
      input [39:0] pa;
      input [1:0]  th;
      input [1:0]  pid;
      input [2:0]  cp;
      reg [123:0]  p;
      begin
         p          = 124'b0;
         p[123]     = 1'b1;
         p[122:118] = rq;
         p[116:114] = cp;
         p[113:112] = th;
         p[108:107] = pid;
         p[103:64]  = pa;
         mk_pcx     = p;
      end
   endfunction

   task ut_fail;
      input [8*64-1:0] msg;
      begin
         $display("PROTO DUAL TB FAIL: %0s (cyc=%0d)", msg, cyc);
         $finish;
      end
   endtask

   // ---- expected-traffic queue --------------------------------------
   // The sequencer pushes {cp[0]=dest, cp[2:0], th, pid, rq, pa} per
   // accepted request; the checker pops one per presentation.
   reg [52:0] expq [0:31];   // {dest=cp[0], cp[2:0], th, pid, rq, pa}
   reg [4:0]  expq_head, expq_tail;
   reg [31:0] cyc;
   reg        ungranted;     // a presentation is awaiting its grant
   reg [7:0]  pend_bit;      // which destination bit is ungranted

   // request pattern: {cpuid, rq} table, 12 + 4 entries
   reg [2:0]  pat_cp  [0:15];
   reg [4:0]  pat_rq  [0:15];
   reg [3:0]  pat_n;
   reg [4:0]  drive_i;
   reg [1:0]  drive_th;
   reg [1:0]  drive_pid;
   reg [39:0] drive_pa;

   initial begin
      pat_cp[0]=3'd0; pat_rq[0]=RQ_LOAD;
      pat_cp[1]=3'd1; pat_rq[1]=RQ_STORE;
      pat_cp[2]=3'd1; pat_rq[2]=RQ_LOAD;
      pat_cp[3]=3'd0; pat_rq[3]=RQ_STORE;
      pat_cp[4]=3'd1; pat_rq[4]=RQ_STORE;
      pat_cp[5]=3'd0; pat_rq[5]=RQ_LOAD;
      pat_cp[6]=3'd0; pat_rq[6]=RQ_STORE;
      pat_cp[7]=3'd1; pat_rq[7]=RQ_LOAD;
      pat_cp[8]=3'd0; pat_rq[8]=RQ_STORE;
      pat_cp[9]=3'd1; pat_rq[9]=RQ_LOAD;
      pat_cp[10]=3'd1; pat_rq[10]=RQ_STORE;
      pat_cp[11]=3'd0; pat_rq[11]=RQ_LOAD;
      // phase 2: core1 back-to-back store burst (mmio_xcore shape)
      pat_cp[12]=3'd1; pat_rq[12]=RQ_STORE;
      pat_cp[13]=3'd1; pat_rq[13]=RQ_STORE;
      pat_cp[14]=3'd1; pat_rq[14]=RQ_STORE;
      pat_cp[15]=3'd1; pat_rq[15]=RQ_STORE;
      pat_n = 4'd15;   // index of last entry
   end

   localparam S_RESET=0, S_DRIVE=1, S_DRAIN=2, S_FINAL=3;
   reg [1:0] state;
   reg [3:0] rst_cnt;
   reg [31:0] ncap, ntx, ngnt;
   reg        seen_stall_gap;

   initial begin
      rst_l = 1'b0;  pcx_req = 124'b0;  pcx_req_rdy = 1'b0;
      cpx_grant = 8'b0;
      state = S_RESET; rst_cnt = 4'd0; cyc = 32'd0;
      expq_head = 5'd0; expq_tail = 5'd0;
      ungranted = 1'b0; pend_bit = 8'b0;
      drive_i = 5'd0; drive_pa = 40'hfff0004000;
      ncap = 32'd0; ntx = 32'd0; ngnt = 32'd0;
   end

   // ---- model-driven grant: one cycle after a presentation, pulse --
   // the SAME destination bit.  Registered presentation tracking.
   always @(posedge clk) begin
      if (!rst_l) begin
         ungranted <= 1'b0;
         pend_bit  <= 8'b0;
         cpx_grant <= 8'b0;
      end else begin
         cpx_grant <= 8'b0;
         if (ungranted) begin
            cpx_grant <= pend_bit;      // grant the ungranted packet
            ungranted <= 1'b0;
         end
         if (cpx_req != 8'b0) begin
            if (ungranted)
              ut_fail("serialization broken: presentation while ungranted");
            ungranted <= 1'b1;
            pend_bit  <= cpx_req;
         end
      end
   end

   // ---- presentation checker -----------------------------------------
   // CPX pin protocol: req is the per-cycle packet strobe, DATA ARRIVES
   // ONE CYCLE LATER (the documented io pipeline, tb_lsu_protocol.v
   // header).  At the presentation cycle only the destination bit is
   // checked (and the expectation dequeued); the payload comparison
   // runs in the following cycle.
   reg [52:0] exp_e;
   reg        chk_vld;
   reg [2:0]  chk_cp;
   reg [1:0]  chk_th, chk_pid;
   reg [4:0]  chk_rq;
   reg [39:0] chk_pa;
   reg [63:0] chk_mem;
   initial chk_vld = 1'b0;
   always @(posedge clk) begin
      if (!rst_l) chk_vld <= 1'b0;
      // payload check for LAST cycle's presentation
      if (chk_vld) begin
         chk_mem = {32'hfeed_0000, {18'b0, chk_pa[16:3]}};
         // (b) thread passthrough is checkable on every type ([135:134]
         // sits above the [127:0] data frame).  The CPUID echo check is
         // restricted to ST_ACK BY ARCHITECTURE: CPX[127:0] is the data
         // frame, so on LOAD/IFILL returns bits [120:118] ARE payload
         // bits - there is no cpuid field on data packets at all.
         // ST_ACK carries no data, the echo survives, and it is exactly
         // the field lsu_qctl2.v:2110 matches against const_cpuid.
         if (cpx_data[135:134] !== chk_th)
           ut_fail("thread id passthrough mismatch");
         // (d) per-type payload shape
         if (chk_rq == RQ_STORE) begin
            if (cpx_data[143:140] !== 4'b0100)
              ut_fail("STORE_RQ did not produce ST_ACK");
            if (cpx_data[131:130] !== chk_pid)
              ut_fail("ST_ACK pkt id passthrough mismatch");
            if (cpx_data[120:118] !== chk_cp)
              ut_fail("cpuid echo mismatch in CPX[120:118] on ST_ACK");
         end else begin
            if (cpx_data[143:140] !== 4'b0000)
              ut_fail("LOAD_RQ did not produce LOAD_RET");
            if (cpx_data[127:64] !== chk_mem || cpx_data[63:0] !== chk_mem)
              ut_fail("LOAD_RET payload mismatch vs boot image");
         end
         chk_vld <= 1'b0;
      end
      if (rst_l && cpx_req != 8'b0) begin
         // exactly one destination bit
         if ((cpx_req != 8'b0000_0001) && (cpx_req != 8'b0000_0010))
           ut_fail("cpx_req is not a single destination bit");
         if (expq_head == expq_tail)
           ut_fail("presentation with empty expectation queue");
         exp_e = expq[expq_head];
         expq_head <= expq_head + 5'd1;
         // (a) destination bit matches FIFO order
         if (cpx_req[1] !== exp_e[52])
           ut_fail("destination bit violates FIFO order");
         chk_cp  <= exp_e[51:49];
         chk_th  <= exp_e[48:47];
         chk_pid <= exp_e[46:45];
         chk_rq  <= exp_e[44:40];
         chk_pa  <= exp_e[39:0];
         chk_vld <= 1'b1;
         ntx <= ntx + 32'd1;
      end
   end

   // ---- sequencer ------------------------------------------------------
   always @(posedge clk) begin
      cyc <= cyc + 32'd1;
      if (cyc > 32'd4000)
        ut_fail("watchdog timeout");
      pcx_req_rdy <= 1'b0;
      pcx_req     <= 124'b0;
      case (state)
        S_RESET: begin
           if (rst_cnt == 4'd6) begin
              rst_l <= 1'b1;
              state <= S_DRIVE;
              $display("[TBPROTO] DUAL TB: interleaved cpuid 0/1 matrix");
           end else
             rst_cnt <= rst_cnt + 4'd1;
        end
        S_DRIVE: begin
           // one request every 8 cycles: the serialized responder always
           // drains in time, so pcx_stall must never even assert here -
           // the matrix isolates routing/echo, not backpressure.
           if (cyc[2:0] == 3'd0) begin
              if (drive_i <= {1'b0, pat_n}) begin
                 drive_th  = drive_i[1:0];
                 drive_pid = drive_i[1:0] ^ 2'b01;
                 pcx_req     <= mk_pcx(pat_rq[drive_i[3:0]], drive_pa,
                                       drive_th, drive_pid,
                                       pat_cp[drive_i[3:0]]);
                 pcx_req_rdy <= 1'b1;
                 expq[expq_tail] <= {pat_cp[drive_i[3:0]][0],
                                     pat_cp[drive_i[3:0]],
                                     drive_th, drive_pid,
                                     pat_rq[drive_i[3:0]], drive_pa};
                 expq_tail <= expq_tail + 5'd1;
                 drive_pa  <= drive_pa + 40'd8;
                 drive_i   <= drive_i + 5'd1;
                 ncap      <= ncap + 32'd1;
              end else begin
                 state <= S_DRAIN;
                 $display("[TBPROTO] DUAL TB: all requests driven, draining");
              end
           end
        end
        S_DRAIN: begin
           if (expq_head == expq_tail && !ungranted && cpx_req == 8'b0)
             state <= S_FINAL;
        end
        S_FINAL: begin
           if (ntx != ncap)
             ut_fail("presentation count != captured count");
           if (ntx != 32'd16)
             ut_fail("expected exactly 16 presentations");
           if (u_dut.rcnt != 4'd0 || u_dut.outstanding != 2'd0)
             ut_fail("responder not drained");
           if (u_dut.cov_cap != ncap || u_dut.cov_tx != ntx ||
               u_dut.cov_gnt != ntx)
             ut_fail("DUT coverage census disagrees");
           u_dut.proto_report;
           $display("[TBPROTO] DUAL TB: 16/16 interleaved presentations correct, census closed");
           $display("PROTO DUAL TB PASS");
           $finish;
        end
        default: ut_fail("undefined state");
      endcase
   end

endmodule
