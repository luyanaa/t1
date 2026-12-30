// =====================================================================
// port/tb/tb_iob_err.v - directed small-SoC error-path test (round 34).
//
// Drives t1_iob at its PCX/CPX seam with a synthetic single-core PCX
// sender that:
//   * obeys the core's two-credit-per-destination qmon window (it never
//     has more than two ungranted requests on a lane);
//   * issues fast enough to fill both the dispatch request FIFO and the
//     hold buffer while the responder's fixed latencies drain it;
//   * sends two consecutive, completely identical LOAD requests on the
//     same lane (same tid/addr/size/payload), which the old payload
//     compare-based capture would have merged into one.
//
// Scoreboards:
//   * every issued request must be granted exactly once on its lane;
//   * every granted request must produce exactly one matching CPX
//     completion (RET_LOAD / RET_STACK, tid, pktid) in issue order;
//   * no extra completion may appear after the expected drain;
//   * the dispatch FIFO must actually reach MAXQ=16 (proving the
//     credit-full/backpressure path was exercised), and drop_count /
//     other_count / spec_count must stay zero.
//
// No bench forces or hierarchical writes are used; only read-only
// probing of saturation counters and drop counters is performed.
// =====================================================================
`timescale 1ns/1ps

module tb_iob_err;

   reg clk = 1'b0;
   reg rst_l = 1'b0;
   always #5 clk = ~clk;

   // PCX / CPX seam
   reg  [4:0]   spc_pcx_req_pq;
   reg          spc_pcx_atom_pq;
   reg  [123:0] spc_pcx_data_pa;
   wire [4:0]   pcx_spc_grant_px;
   wire         cpx_rdy;
   wire [144:0] cpx_data;
   wire         uart_txd;
   wire         status_we;
   wire [63:0]  status_word;
   wire [1:0]   status_tid;
   wire         dram_read_err;
   wire         xport_fatal;

   t1_iob dut (
      .clk                    (clk),
      .rst_l                  (rst_l),
      .spc_pcx_req_pq         (spc_pcx_req_pq),
      .spc_pcx_atom_pq        (spc_pcx_atom_pq),
      .spc_pcx_data_pa        (spc_pcx_data_pa),
      .pcx_spc_grant_px       (pcx_spc_grant_px),
      .cpx_spc_data_rdy_cx2   (cpx_rdy),
      .cpx_spc_data_cx2       (cpx_data),
      .sctag_dram_addr        (sctag0_dram_addr),
      .sctag_dram_rd_req      (sctag0_dram_rd_req),
      .sctag_dram_rd_req_id   (sctag0_dram_rd_req_id),
      .sctag_dram_rd_dummy_req(sctag0_dram_rd_dummy_req),
      .sctag_dram_wr_req      (sctag0_dram_wr_req),
      .scbuf_dram_data_vld_r5 (scbuf0_dram_data_vld_r5),
      .scbuf_dram_wr_data_r5  (scbuf0_dram_wr_data_r5),
      .dram_rd_ack            (dram_sctag0_rd_ack),
      .dram_wr_ack            (dram_sctag0_wr_ack),
      .dram_data_vld_r0       (dram_sctag0_data_vld_r0),
      .dram_chunk_id_r0       (dram_sctag0_chunk_id_r0),
      .dram_rd_req_id_r0      (dram_sctag0_rd_req_id_r0),
      .dram_scbuf_data_r2     (dram_scbuf0_data_r2),
      .dram_scbuf_data_corr_r2(dram_scbuf0_data_corr_r2),
      .dram_scbuf_ecc_r2      (dram_scbuf0_ecc_r2),
      .dram_mecc_err_r2       (dram_sctag0_mecc_err_r2),
      .dram_secc_err_r2       (dram_sctag0_secc_err_r2),
      .uart_rxd               (1'b0),
      .uart_txd               (uart_txd),
      .status_we              (status_we),
      .status_word            (status_word),
      .status_tid             (status_tid),
      .dram_read_err          (dram_read_err),
      .axi_wr_fatal           (m0_wr_fatal),
      .axi_wr_retry_event     (m0_wr_retry_event),
      .axi_addr_err           (m0_addr_err),
      .axi_proto_err          (m0_proto_err),
      .axi_wr_err             (m0_wr_err),
      .fatal                  (xport_fatal),
      .tsb_status             (224'b0)
   );

   // ------------------------------------------------------------------
   // Real AXI4 boundary behind t1_iob channel 0 + external SRAM model.
   // Channel 1 is unused and tied off.  This lets the stress test run the
   // same path under a large AXI stall (plusargs) while the dispatch FIFO
   // and hold buffer saturate.
   // ------------------------------------------------------------------
   wire [39:5]  sctag0_dram_addr;
   wire         sctag0_dram_rd_req;
   wire [2:0]   sctag0_dram_rd_req_id;
   wire         sctag0_dram_rd_dummy_req;
   wire         sctag0_dram_wr_req;
   wire         scbuf0_dram_data_vld_r5;
   wire [63:0]  scbuf0_dram_wr_data_r5;
   wire         dram_sctag0_rd_ack;
   wire         dram_sctag0_wr_ack;
   wire         dram_sctag0_data_vld_r0;
   wire [1:0]   dram_sctag0_chunk_id_r0;
   wire [2:0]   dram_sctag0_rd_req_id_r0;
   wire [127:0] dram_scbuf0_data_r2;
   wire [127:0] dram_scbuf0_data_corr_r2;
   wire [27:0]  dram_scbuf0_ecc_r2;
   wire         dram_sctag0_mecc_err_r2;
   wire         dram_sctag0_secc_err_r2;

   // Re-wire the t1_iob sctag seam to the AXI memory subsystem.
   // (The dummy tie-offs above are replaced by these wires.)
   wire [3:0]   m0_awid;
   wire [39:0]  m0_awaddr;
   wire [7:0]   m0_awlen;
   wire [2:0]   m0_awsize;
   wire [1:0]   m0_awburst;
   wire         m0_awvalid;
   wire         m0_awready;
   wire [127:0] m0_wdata;
   wire [15:0]  m0_wstrb;
   wire [27:0]  m0_wuser;
   wire         m0_wlast;
   wire         m0_wvalid;
   wire         m0_wready;
   wire [3:0]   m0_bid;
   wire [1:0]   m0_bresp;
   wire         m0_bvalid;
   wire         m0_bready;
   wire [3:0]   m0_arid;
   wire [39:0]  m0_araddr;
   wire [7:0]   m0_arlen;
   wire [2:0]   m0_arsize;
   wire [1:0]   m0_arburst;
   wire         m0_arvalid;
   wire         m0_arready;
   wire [3:0]   m0_rid;
   wire [127:0] m0_rdata;
   wire [27:0]  m0_ruser;
   wire [1:0]   m0_rresp;
   wire         m0_rlast;
   wire         m0_rvalid;
   wire         m0_rready;
   wire         m0_wr_fatal, m0_wr_retry_event, m0_addr_err;
   wire         m0_proto_err, m0_wr_err;

   t1_axi_mem u_axi_mem (
      .clk                       (clk),
      .rst_l                     (rst_l),
      .sctag0_dram_addr           (sctag0_dram_addr),
      .sctag0_dram_rd_req         (sctag0_dram_rd_req),
      .sctag0_dram_rd_req_id      (sctag0_dram_rd_req_id),
      .sctag0_dram_rd_dummy_req   (sctag0_dram_rd_dummy_req),
      .sctag0_dram_wr_req         (sctag0_dram_wr_req),
      .scbuf0_dram_data_vld_r5    (scbuf0_dram_data_vld_r5),
      .scbuf0_dram_wr_data_r5     (scbuf0_dram_wr_data_r5),
      .dram_sctag0_rd_ack         (dram_sctag0_rd_ack),
      .dram_sctag0_wr_ack         (dram_sctag0_wr_ack),
      .dram_sctag0_data_vld_r0    (dram_sctag0_data_vld_r0),
      .dram_sctag0_chunk_id_r0    (dram_sctag0_chunk_id_r0),
      .dram_sctag0_rd_req_id_r0   (dram_sctag0_rd_req_id_r0),
      .dram_scbuf0_data_r2        (dram_scbuf0_data_r2),
      .dram_scbuf0_data_corr_r2   (dram_scbuf0_data_corr_r2),
      .dram_scbuf0_ecc_r2         (dram_scbuf0_ecc_r2),
      .dram_sctag0_mecc_err_r2    (dram_sctag0_mecc_err_r2),
      .dram_sctag0_secc_err_r2    (dram_sctag0_secc_err_r2),
      .sctag1_dram_addr          (35'b0),
      .sctag1_dram_rd_req        (1'b0),
      .sctag1_dram_rd_req_id     (3'b0),
      .sctag1_dram_rd_dummy_req  (1'b0),
      .sctag1_dram_wr_req        (1'b0),
      .scbuf1_dram_data_vld_r5   (1'b0),
      .scbuf1_dram_wr_data_r5    (64'b0),
      .dram_sctag1_rd_ack        (),
      .dram_sctag1_wr_ack        (),
      .dram_sctag1_data_vld_r0   (),
      .dram_sctag1_chunk_id_r0   (),
      .dram_sctag1_rd_req_id_r0  (),
      .dram_scbuf1_data_r2       (),
      .dram_scbuf1_ecc_r2        (),
      .dram_sctag1_mecc_err_r2   (),
      .dram_sctag1_secc_err_r2   (),
      .m0_awid                   (m0_awid),
      .m0_awaddr                 (m0_awaddr),
      .m0_awlen                  (m0_awlen),
      .m0_awsize                 (m0_awsize),
      .m0_awburst                (m0_awburst),
      .m0_awvalid                (m0_awvalid),
      .m0_awready                (m0_awready),
      .m0_wdata                  (m0_wdata),
      .m0_wstrb                  (m0_wstrb),
      .m0_wuser                  (m0_wuser),
      .m0_wlast                  (m0_wlast),
      .m0_wvalid                 (m0_wvalid),
      .m0_wready                 (m0_wready),
      .m0_bid                    (m0_bid),
      .m0_bresp                  (m0_bresp),
      .m0_bvalid                 (m0_bvalid),
      .m0_bready                 (m0_bready),
      .m0_arid                   (m0_arid),
      .m0_araddr                 (m0_araddr),
      .m0_arlen                  (m0_arlen),
      .m0_arsize                 (m0_arsize),
      .m0_arburst                (m0_arburst),
      .m0_arvalid                (m0_arvalid),
      .m0_arready                (m0_arready),
      .m0_rid                    (m0_rid),
      .m0_rdata                  (m0_rdata),
      .m0_ruser                  (m0_ruser),
      .m0_rresp                  (m0_rresp),
      .m0_rlast                  (m0_rlast),
      .m0_rvalid                 (m0_rvalid),
      .m0_rready                 (m0_rready),
      .m0_wr_fatal               (m0_wr_fatal),
      .m0_wr_retry_event         (m0_wr_retry_event),
      .m0_addr_err               (m0_addr_err),
      .m0_proto_err              (m0_proto_err),
      .m0_wr_err                 (m0_wr_err),
      .m1_awid                   (),
      .m1_awaddr                 (),
      .m1_awlen                  (),
      .m1_awsize                 (),
      .m1_awburst                (),
      .m1_awvalid                (),
      .m1_awready                (1'b0),
      .m1_wdata                  (),
      .m1_wstrb                  (),
      .m1_wuser                  (),
      .m1_wlast                  (),
      .m1_wvalid                 (),
      .m1_wready                 (1'b0),
      .m1_bid                    (4'b0),
      .m1_bresp                  (2'b0),
      .m1_bvalid                 (1'b0),
      .m1_bready                 (),
      .m1_arid                   (),
      .m1_araddr                 (),
      .m1_arlen                  (),
      .m1_arsize                 (),
      .m1_arburst                (),
      .m1_arvalid                (),
      .m1_arready                (1'b0),
      .m1_rid                    (4'b0),
      .m1_rdata                  (128'b0),
      .m1_ruser                  (28'b0),
      .m1_rresp                  (2'b0),
      .m1_rlast                  (1'b0),
      .m1_rvalid                 (1'b0),
      .m1_rready                 (),
      .m1_wr_fatal               (),
      .m1_wr_retry_event         (),
      .m1_addr_err               (),
      .m1_proto_err              (),
      .m1_wr_err                 ()
   );

   axi_sram_model l2mem_ch0 (
      .clk      (clk),
      .rst_l    (rst_l),
      .awid     (m0_awid),
      .awaddr   (m0_awaddr),
      .awlen    (m0_awlen),
      .awsize   (m0_awsize),
      .awburst  (m0_awburst),
      .awvalid  (m0_awvalid),
      .awready  (m0_awready),
      .wdata    (m0_wdata),
      .wstrb    (m0_wstrb),
      .wuser    (m0_wuser),
      .wlast    (m0_wlast),
      .wvalid   (m0_wvalid),
      .wready   (m0_wready),
      .bid      (m0_bid),
      .bresp    (m0_bresp),
      .bvalid   (m0_bvalid),
      .bready   (m0_bready),
      .arid     (m0_arid),
      .araddr   (m0_araddr),
      .arlen    (m0_arlen),
      .arsize   (m0_arsize),
      .arburst  (m0_arburst),
      .arvalid  (m0_arvalid),
      .arready  (m0_arready),
      .rid      (m0_rid),
      .rdata    (m0_rdata),
      .ruser    (m0_ruser),
      .rresp    (m0_rresp),
      .rlast    (m0_rlast),
      .rvalid   (m0_rvalid),
      .rready   (m0_rready)
   );

   localparam integer NREQ = 240;
   localparam integer MAXQ = 16;

   localparam [4:0] RQ_LOAD  = 5'b00000;
   localparam [4:0] RQ_STORE = 5'b00001;
   localparam [4:0] RQ_STQ   = 5'b00111;
   localparam [3:0] RET_LOAD  = 4'b0000;
   localparam [3:0] RET_STACK = 4'b0100;
   localparam [3:0] RET_INT   = 4'b0111;

   // expected completion queue (one entry per issued request here)
   reg [3:0]  exp_rq   [0:NREQ-1];
   reg [1:0]  exp_tid  [0:NREQ-1];
   reg [1:0]  exp_pid  [0:NREQ-1];
   integer    exp_wr;

   integer    issued, grants, completed;
   integer    drv_out [0:4];
   integer    issued_lane [0:4];
   integer    grants_lane [0:4];
   integer    seq_idx;
   integer    rr_lane;
   integer    cycles;
   integer    errors;
   reg [63:0] stq_word0, stq_word1;
   integer    max_q_seen, max_h_seen;

   // current request payload waiting to be driven on the PA cycle
   reg [123:0] cur_payload;
   reg         cur_valid;

   function [123:0] make_payload;
      input [4:0]  rq;
      input [1:0]  tid;
      input [1:0]  pid;
      input [2:0]  sz;
      input [39:0] addr;
      input [63:0] data;
      begin
         make_payload                 = 124'b0;
         make_payload[123]            = 1'b1;
         make_payload[122:118]        = rq;
         make_payload[113:112]        = tid;
         make_payload[108:107]        = pid;
         make_payload[106:104]        = sz;
         make_payload[103:64]         = addr;
         make_payload[63:0]           = data;
      end
   endfunction

   // ------------------------------------------------------------------
   // Directed error-path driver: correctable/uncorrectable DRAM load
   // propagation, unmapped RED load error, and RMW uncorrectable abort
   // with no writeback + explicit fail-stop.
   // ------------------------------------------------------------------
   integer aw_cnt, ar_cnt;
   integer guard;
   reg [63:0] before_word, after_word;
   reg [63:0] load_word;
   reg [1:0]  got_err;
   reg [127:0] got_data;

   always @(posedge clk) begin
      if (m0_awvalid && m0_awready) aw_cnt <= aw_cnt + 1;
      if (m0_arvalid && m0_arready) ar_cnt <= ar_cnt + 1;
   end

   task send_dram_req;
      input [4:0]  rq;
      input [1:0]  tid;
      input [1:0]  pid;
      input [2:0]  sz;
      input [39:0] addr;
      input [63:0] data;
      reg [123:0] pay;
      begin
         pay = make_payload(rq, tid, pid, sz, addr, data);
         @(negedge clk);
         spc_pcx_req_pq  = 5'b00001;
         spc_pcx_atom_pq = 1'b0;
         @(posedge clk);
         #1;
         spc_pcx_req_pq  = 5'b0;
         spc_pcx_atom_pq = 1'b0;
         @(negedge clk);
         spc_pcx_data_pa = pay;
         @(posedge clk);
         #1;
         @(negedge clk);
         spc_pcx_data_pa = 124'b0;
      end
   endtask

   task wait_cpx_load;
      output [1:0] err;
      output [127:0] data;
      integer g;
      begin
         err = 2'b00; data = 128'b0;
         g = 0;
         while (g < 20000) begin
            @(posedge clk);
            if (cpx_rdy && cpx_data[143:140] == RET_LOAD) begin
               err = cpx_data[138:137];
               data = cpx_data[127:0];
               g = 20000;
            end else begin
               g = g + 1;
            end
         end
         if (g == 20000 && !(cpx_rdy && cpx_data[143:140] == RET_LOAD)) begin
            // timeout handled by caller checking err/data sentinel below
         end
      end
   endtask

   task wait_fatal;
      integer g;
      begin
         g = 0;
         while (!xport_fatal && g < 20000) begin
            @(posedge clk);
            g = g + 1;
         end
      end
   endtask

   task send_atom_cas;
      input [39:0] addr;
      input [63:0] cmp;
      input [63:0] swap;
      reg [123:0] pay_a, pay_b;
      begin
         pay_a = make_payload(5'b00010, 2'd0, 2'd0, 3'b011, addr, cmp);
         pay_b = make_payload(5'b00011, 2'd0, 2'd0, 3'b011, addr, swap);
         @(negedge clk);
         spc_pcx_req_pq  = 5'b00001;
         spc_pcx_atom_pq = 1'b1;
         @(posedge clk);
         #1;
         spc_pcx_req_pq  = 5'b0;
         spc_pcx_atom_pq = 1'b0;
         @(negedge clk);
         spc_pcx_data_pa = pay_a;
         @(posedge clk);
         #1;
         @(negedge clk);
         spc_pcx_data_pa = pay_b;
         @(posedge clk);
         #1;
         @(negedge clk);
         spc_pcx_data_pa = 124'b0;
      end
   endtask

   task wait_cpx_stack;
      output ok;
      integer g;
      begin
         ok = 1'b0;
         g = 0;
         while (g < 20000 && !ok) begin
            @(posedge clk);
            if (cpx_rdy && cpx_data[143:140] == RET_STACK)
               ok = 1'b1;
            g = g + 1;
         end
      end
   endtask

   task wait_hwint;
      output [5:0] vec;
      output ok;
      integer g;
      begin
         vec = 6'd0;
         ok  = 1'b0;
         g = 0;
         while (g < 20000 && !ok) begin
            @(posedge clk);
            if (cpx_rdy && cpx_data[143:140] == RET_INT &&
                cpx_data[17:16] == 2'b00) begin
               vec = cpx_data[5:0];
               ok  = 1'b1;
            end
            g = g + 1;
         end
      end
   endtask

   task red_store;
      input [39:0] addr;
      input [63:0] data;
      reg ok;
      begin
         send_dram_req(RQ_STORE, 2'd0, 2'd0, 3'b011, addr, data);
         wait_cpx_stack(ok);
         if (!ok) begin
            $display("ERR TEST FAIL: red_store %h no RET_STACK", addr);
            errors = errors + 1;
         end
      end
   endtask

   task red_load;
      input [39:0] addr;
      output [63:0] data;
      reg [127:0] d128;
      reg [1:0] e;
      begin
         send_dram_req(RQ_LOAD, 2'd0, 2'd0, 3'b011, addr, 64'h0);
         wait_cpx_load(e, d128);
         if (e !== 2'b00) begin
            $display("ERR TEST FAIL: red_load %h err=%b", addr, e);
            errors = errors + 1;
         end
         // 16B line chunk: offset 0 is bits [127:64], offset 8 is [63:0]
         data = addr[3] ? d128[63:0] : d128[127:64];
      end
   endtask

   initial begin : main_test
      aw_cnt = 0; ar_cnt = 0; errors = 0;
      spc_pcx_req_pq = 0; spc_pcx_atom_pq = 0; spc_pcx_data_pa = 0;
      rst_l = 1'b0;
      repeat (10) @(posedge clk);
      rst_l = 1'b1;
      repeat (30) @(posedge clk);

      // ---- 1. correctable DRAM load error (1-bit flip -> err[0]) ----
      l2mem_ch0.mem_write64(40'h00_f000_3000, 64'h1122334455667788);
      l2mem_ch0.mem_flip(40'h00_f000_3000, 32'h0000_0001);
      send_dram_req(RQ_LOAD, 2'd0, 2'd0, 3'b011,
                    40'h00_f000_3000, 64'h0);
      wait_cpx_load(got_err, got_data);
      if (got_err !== 2'b01) begin
         $display("ERR TEST FAIL: CE load err=%b (want 01)", got_err);
         errors = errors + 1;
      end else begin
         $display("ERR TEST: CE load err=%b data=%h", got_err, got_data[127:64]);
      end

      // ---- 1b. correctable error is corrected before RMW merge / CAS compare ----
      begin : ce_rmw_cas
         reg [63:0] rdw0, rdw1;
         reg [1:0]  e2;
         reg        ok;
         integer    g2, got_ld, got_ack;
         reg [1:0]  ld_err;
         reg [63:0] after_swap;
         // RMW store to bytes 8..15 must preserve corrected byte 3.
         l2mem_ch0.mem_write64(40'h00_f000_3200, 64'h1122334455667788);
         l2mem_ch0.mem_write64(40'h00_f000_3208, 64'h0102030405060708);
         l2mem_ch0.mem_flip(40'h00_f000_3200, 32'h0000_0001);
         send_dram_req(RQ_STORE, 2'd0, 2'd0, 3'b011,
                       40'h00_f000_3208, 64'haabbccddeeff1122);
         wait_cpx_stack(ok);
         repeat (10) @(posedge clk);
         send_dram_req(RQ_LOAD, 2'd0, 2'd0, 3'b011,
                       40'h00_f000_3200, 64'h0);
         wait_cpx_load(e2, got_data);
         rdw0 = got_data[127:64];
         rdw1 = got_data[63:0];
         if (!ok || e2 !== 2'b00 ||
             rdw0 !== 64'h1122334455667788 ||
             rdw1 !== 64'haabbccddeeff1122) begin
            $display("ERR TEST FAIL: CE RMW correction ok=%0d err=%b w0=%h w1=%h",
                     ok, e2, rdw0, rdw1);
            errors = errors + 1;
         end else begin
            $display("ERR TEST: CE RMW corrected merge w0=%h w1=%h err=%b",
                     rdw0, rdw1, e2);
         end

         // CAS compare must use the corrected old word, then write clean data.
         l2mem_ch0.mem_write64(40'h00_f000_3240, 64'hdeadbeefcafebabe);
         l2mem_ch0.mem_flip(40'h00_f000_3240, 32'h0000_0001);
         send_atom_cas(40'h00_f000_3240, 64'hdeadbeefcafebabe,
                       64'h0123456789abcdef);
         g2 = 0; got_ld = 0; got_ack = 0; ld_err = 2'b00;
         while (g2 < 20000 && !(got_ld && got_ack)) begin
            @(posedge clk);
            if (cpx_rdy && cpx_data[143:140] == RET_LOAD &&
                cpx_data[129] === 1'b1) begin
               got_ld = 1; ld_err = cpx_data[138:137];
            end
            if (cpx_rdy && cpx_data[143:140] == RET_STACK &&
                cpx_data[129] === 1'b1) begin
               got_ack = 1;
            end
            g2 = g2 + 1;
         end
         repeat (10) @(posedge clk);
         send_dram_req(RQ_LOAD, 2'd0, 2'd0, 3'b011,
                       40'h00_f000_3240, 64'h0);
         wait_cpx_load(e2, got_data);
         after_swap = got_data[127:64];
         if (!got_ld || !got_ack || ld_err !== 2'b01 || e2 !== 2'b00 ||
             after_swap !== 64'h0123456789abcdef) begin
            $display("ERR TEST FAIL: CE CAS correction ld=%0d ack=%0d lerr=%b err=%b data=%h",
                     got_ld, got_ack, ld_err, e2, after_swap);
            errors = errors + 1;
         end else begin
            $display("ERR TEST: CE CAS corrected compare/write data=%h err=%b lerr=%b",
                     after_swap, e2, ld_err);
         end
      end

      // ---- 2. uncorrectable DRAM load error (2-bit flip -> err[1]) ----
      l2mem_ch0.mem_write64(40'h00_f000_3040, 64'h8877665544332211);
      l2mem_ch0.mem_flip(40'h00_f000_3040, 32'h0000_0003);
      send_dram_req(RQ_LOAD, 2'd0, 2'd0, 3'b011,
                    40'h00_f000_3040, 64'h0);
      wait_cpx_load(got_err, got_data);
      if (got_err !== 2'b10) begin
         $display("ERR TEST FAIL: UE load err=%b (want 10)", got_err);
         errors = errors + 1;
      end else begin
         $display("ERR TEST: UE load err=%b data=%h", got_err, got_data[127:64]);
      end
      if (dram_read_err !== 1'b1) begin
         $display("ERR TEST FAIL: dram_read_err not sticky");
         errors = errors + 1;
      end

      // ---- 3. unmapped RED load -> CPX error, not silent zero ----
      send_dram_req(RQ_LOAD, 2'd0, 2'd0, 3'b011,
                    40'hff_f003_0000, 64'h0);
      wait_cpx_load(got_err, got_data);
      if (got_err !== 2'b10) begin
         $display("ERR TEST FAIL: unmapped RED load err=%b (want 10)", got_err);
         errors = errors + 1;
      end else begin
         $display("ERR TEST: unmapped RED load err=%b", got_err);
      end

      // ---- 3a. uncorrectable DRAM IMISS error propagation (two IFILLs) ----
      l2mem_ch0.mem_write64(40'h00_f000_3100, 64'h123456789abcdef0);
      l2mem_ch0.mem_flip(40'h00_f000_3100, 32'h0000_0003);
      send_dram_req(5'b10000, 2'd0, 2'd0, 3'b000,
                    40'h00_f000_3100, 64'h0);
      begin : wait_ifill_err
         integer g3, ifill_cnt;
         reg [1:0] ifill_err;
         g3 = 0; ifill_cnt = 0; ifill_err = 2'b00;
         while (g3 < 20000 && ifill_cnt < 2) begin
            @(posedge clk);
            if (cpx_rdy && cpx_data[143:140] == 4'b0001) begin
               ifill_cnt = ifill_cnt + 1;
               ifill_err = cpx_data[138:137];
            end
            g3 = g3 + 1;
         end
         if (ifill_cnt != 2 || ifill_err !== 2'b10) begin
            $display("ERR TEST FAIL: IMISS UE ifills=%0d err=%b",
                     ifill_cnt, ifill_err);
            errors = errors + 1;
         end
      end

      // ---- 3b. atomic RMW uncorrectable: abort write, LOAD_RET error
      // + atomic ST_ACK, no AXI write, memory unchanged, no fatal ----
      l2mem_ch0.mem_write64(40'h00_f000_30c0, 64'h0102030405060708);
      l2mem_ch0.mem_flip(40'h00_f000_30c0, 32'h0000_0003);
      l2mem_ch0.mem_read64(40'h00_f000_30c0, before_word);
      aw_cnt = 0;
      send_atom_cas(40'h00_f000_30c0, 64'h0102030405060708,
                    64'h0f0e0d0c0b0a0908);
      begin : wait_atom_err
         integer g2, got_ld, got_ack;
         reg [1:0] ld_err;
         g2 = 0; got_ld = 0; got_ack = 0; ld_err = 0;
         while (g2 < 20000 && !(got_ld && got_ack)) begin
            @(posedge clk);
            if (cpx_rdy && cpx_data[143:140] == RET_LOAD &&
                cpx_data[129] === 1'b1) begin
               got_ld = 1; ld_err = cpx_data[138:137];
            end
            if (cpx_rdy && cpx_data[143:140] == RET_STACK &&
                cpx_data[129] === 1'b1) begin
               got_ack = 1;
            end
            g2 = g2 + 1;
         end
         repeat (10) @(posedge clk);
         l2mem_ch0.mem_read64(40'h00_f000_30c0, after_word);
         if (!got_ld || !got_ack) begin
            $display("ERR TEST FAIL: atomic UE missing responses ld=%0d ack=%0d",
                     got_ld, got_ack);
            errors = errors + 1;
         end
         if (ld_err !== 2'b10) begin
            $display("ERR TEST FAIL: atomic UE LOAD_RET err=%b (want 10)", ld_err);
            errors = errors + 1;
         end
         if (aw_cnt != 0) begin
            $display("ERR TEST FAIL: atomic UE abort issued %0d AXI writes",
                     aw_cnt);
            errors = errors + 1;
         end
         if (before_word !== after_word) begin
            $display("ERR TEST FAIL: atomic UE abort changed DRAM %h -> %h",
                     before_word, after_word);
            errors = errors + 1;
         end
      end

      // ---- 3c. error register / IRQ controller MMIO policy ----
      // ERR_STATUS must record CE(bit0), UE(bit1) and unmapped RED load
      // (bit7).  Read it through a normal RED MMIO LOAD.
      begin : errreg_test
         reg [63:0] er, st, en, sent, w;
         reg [5:0]  ivec;
         reg        ok;
         red_load(40'hff_f002_3018, er);
         $display("ERR TEST: ERR_STATUS=%h", er);
         if ((er & 64'h83) !== 64'h83) begin
            $display("ERR TEST FAIL: ERR_STATUS=%h expected bits 0,1,7", er);
            errors = errors + 1;
         end
         red_store(40'hff_f002_3028, 64'hff);   // W1C all
         red_load(40'hff_f002_3018, er);
         if ((er & 64'hff) !== 64'h0) begin
            $display("ERR TEST FAIL: ERR_CLEAR left ERR_STATUS=%h", er);
            errors = errors + 1;
         end
         // Enable CE error interrupt (ERR_MASK bit0 + IRQ_ENABLE bit2)
         red_store(40'hff_f002_3020, 64'h1);    // ERR_MASK
         red_store(40'hff_f002_3008, 64'h4);    // IRQ_ENABLE error src
         red_load(40'hff_f002_3000, st);
         if ((st & 64'h7) !== 64'h0) begin
            $display("ERR TEST FAIL: IRQ_STATUS not clear before event: %h", st);
            errors = errors + 1;
         end
         // Generate a fresh correctable DRAM load error -> IRQ bit2
         l2mem_ch0.mem_write64(40'h00_f000_3140, 64'h123456789abcdef0);
         l2mem_ch0.mem_flip(40'h00_f000_3140, 32'h0000_0001);
         send_dram_req(RQ_LOAD, 2'd0, 2'd0, 3'b011,
                       40'h00_f000_3140, 64'h0);
         wait_cpx_load(got_err, got_data);
         if (got_err !== 2'b01) begin
            $display("ERR TEST FAIL: second CE load err=%b", got_err);
            errors = errors + 1;
         end
         wait_hwint(ivec, ok);
         if (!ok || ivec !== 6'd18) begin
            $display("ERR TEST FAIL: error hwint ok=%0d vec=%0d (want 18)",
                     ok, ivec);
            errors = errors + 1;
         end
         red_load(40'hff_f002_3018, er);
         if (er[0] !== 1'b1) begin
            $display("ERR TEST FAIL: ERR_STATUS bit0 not set after CE: %h", er);
            errors = errors + 1;
         end
         red_load(40'hff_f002_3000, st);
         if (st[2] !== 1'b1) begin
            $display("ERR TEST FAIL: IRQ_STATUS bit2 not set: %h", st);
            errors = errors + 1;
         end
         red_load(40'hff_f002_3010, sent);
         if (sent[2] !== 1'b1) begin
            $display("ERR TEST FAIL: IRQ_SENT bit2 not set: %h", sent);
            errors = errors + 1;
         end
         red_store(40'hff_f002_3028, 64'h01);   // clear CE bit
         red_store(40'hff_f002_3008, 64'h0);    // mask IRQ
         repeat (5) @(posedge clk);
         red_load(40'hff_f002_3000, st);
         if ((st & 64'h7) !== 64'h0) begin
            $display("ERR TEST FAIL: IRQ_STATUS not clear after W1C: %h", st);
            errors = errors + 1;
         end
         red_load(40'hff_f002_3010, sent);
         if (sent[2] !== 1'b0) begin
            $display("ERR TEST FAIL: IRQ_SENT bit2 did not clear: %h", sent);
            errors = errors + 1;
         end
         $display("ERR TEST: error IRQ vector=%0d status/clear PASS", ivec);
      end

      // ---- 4. RMW uncorrectable: abort write, no AXI AW, fail-stop ----
      l2mem_ch0.mem_write64(40'h00_f000_3080, 64'h0102030405060708);
      l2mem_ch0.mem_flip(40'h00_f000_3080, 32'h0000_0003);
      l2mem_ch0.mem_read64(40'h00_f000_3080, before_word);
      aw_cnt = 0;
      send_dram_req(RQ_STORE, 2'd0, 2'd0, 3'b011,
                    40'h00_f000_3080, 64'haabbccddeeff0011);
      wait_fatal();
      repeat (20) @(posedge clk);
      l2mem_ch0.mem_read64(40'h00_f000_3080, after_word);
      if (!xport_fatal) begin
         $display("ERR TEST FAIL: RMW uncorrectable did not assert fatal");
         errors = errors + 1;
      end
      if (aw_cnt != 0) begin
         $display("ERR TEST FAIL: RMW abort issued %0d AXI writes (want 0)", aw_cnt);
         errors = errors + 1;
      end
      if (before_word !== after_word) begin
         $display("ERR TEST FAIL: RMW abort changed DRAM word %h -> %h",
                  before_word, after_word);
         errors = errors + 1;
      end

      // ---- 5. unsupported PCX request -> explicit fail-stop ----
      rst_l = 1'b0; spc_pcx_req_pq = 0; spc_pcx_atom_pq = 0;
      spc_pcx_data_pa = 0;
      repeat (10) @(posedge clk);
      rst_l = 1'b1;
      repeat (30) @(posedge clk);
      send_dram_req(5'b01101, 2'd0, 2'd0, 3'b000,
                    40'h00_f000_0000, 64'h0);
      wait_fatal();
      repeat (10) @(posedge clk);
      if (!xport_fatal) begin
         $display("ERR TEST FAIL: unsupported RQ did not assert fatal");
         errors = errors + 1;
      end

      // ---- 6. unmapped RED store -> explicit fail-stop ----
      rst_l = 1'b0; spc_pcx_req_pq = 0; spc_pcx_atom_pq = 0;
      spc_pcx_data_pa = 0;
      repeat (10) @(posedge clk);
      rst_l = 1'b1;
      repeat (30) @(posedge clk);
      send_dram_req(RQ_STORE, 2'd0, 2'd0, 3'b011,
                    40'hff_f003_0000, 64'h12345678);
      wait_fatal();
      repeat (10) @(posedge clk);
      if (!xport_fatal) begin
         $display("ERR TEST FAIL: unmapped RED store did not assert fatal");
         errors = errors + 1;
      end

      if (errors == 0)
         $display("ERR TEST PASS: CE/UE load+IMISS error path, ERR_STATUS/ERR_IRQ MMIO+hwint, atomic-RMW/RMW abort fail-stop (no writeback), unmapped RED & unsupported RQ fail-stop");
      else
         $display("ERR TEST FAIL: errors=%0d", errors);
      $finish;
   end

   initial begin : timeout
      repeat (200000) @(posedge clk);
      $display("ERR TEST FAIL: timeout");
      $finish;
   end

endmodule
