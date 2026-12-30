// =====================================================================
// port/tb/tb_iob_xport.v - round-33 directed PCX/CPX transport test.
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
//   * three trailing PCX_VLD=0 probes (including a dropped STORE to the
//     STATUS MMIO address) are granted but never dispatched/completed
//     and never pulse status_we;
//   * the dispatch FIFO must actually reach MAXQ=16 (proving the
//     credit-full/backpressure path was exercised), and drop_count /
//     other_count / spec_count must stay zero.
//
// No bench forces or hierarchical writes are used; only read-only
// probing of saturation counters and drop counters is performed.
// =====================================================================
`timescale 1ns/1ps

module tb_iob_xport;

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
   localparam integer NINV = 3;      // trailing PCX_VLD=0 squashed probes
   localparam integer NSEQ = NREQ + NINV;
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

   integer    issued, grants, completed, status_pulses;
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
   // driver + scoreboard
   // ------------------------------------------------------------------
   integer i;
   integer vi;
   reg [4:0]  pick_lane;
   reg [4:0]  pick_rq;
   reg [1:0]  pick_tid, pick_pid;
   reg [2:0]  pick_sz;
   reg [39:0] pick_addr;
   reg [63:0] pick_data;
   reg        pick_ok;
   reg        issue_now;
   reg [4:0]  issue_lane;
   reg [123:0] issue_payload;

   always @(posedge clk) begin
      if (!rst_l) begin
         spc_pcx_req_pq   <= 5'b0;
         spc_pcx_atom_pq  <= 1'b0;
         spc_pcx_data_pa  <= 124'b0;
         cur_payload      <= 124'b0;
         cur_valid        <= 1'b0;
         seq_idx          <= 0;
         rr_lane          <= 0;
         issued           <= 0;
         grants           <= 0;
         completed        <= 0;
         status_pulses    <= 0;
         exp_wr           <= 0;
         cycles           <= 0;
         errors           <= 0;
         max_q_seen       <= 0;
         max_h_seen       <= 0;
         for (i = 0; i < 5; i = i + 1) begin
            drv_out[i]      <= 0;
            issued_lane[i]  <= 0;
            grants_lane[i]  <= 0;
         end
      end else begin
         cycles <= cycles + 1;
         if (status_we)
            status_pulses <= status_pulses + 1;
         // Atomic-pair drop-marker invariant: a grant-only dropped packet
         // must preserve h_atom/h_atom_first so pair wait never deadlocks.
         if (dut.rst_l && (dut.h_count != 5'd0) &&
             dut.h_atom_first[dut.h_head] && !dut.h_atom[dut.h_head]) begin
            $display("XPORT ERROR: malformed atomic-pair hold encoding at cyc=%0d", cycles);
            errors = errors + 1;
         end

         // ---- drive PA payload for the request sampled this edge ----
         if (spc_pcx_req_pq != 5'b0 && cur_valid)
            spc_pcx_data_pa <= cur_payload;
         else
            spc_pcx_data_pa <= 124'b0;

         // ---- observe saturation and diagnostics ----
         if (dut.q_count > max_q_seen)
            max_q_seen <= dut.q_count;
         if (dut.h_count > max_h_seen)
            max_h_seen <= dut.h_count;

         // ---- grants: one pulse per accepted request, one lane only ---
         if (pcx_spc_grant_px != 5'b0) begin
            if ((pcx_spc_grant_px & (pcx_spc_grant_px - 5'b1)) != 5'b0) begin
               $display("XPORT ERROR: multi-hot grant %b at cyc=%0d",
                        pcx_spc_grant_px, cycles);
               errors = errors + 1;
            end else begin
               grants = grants + 1;
               for (i = 0; i < 5; i = i + 1) begin
                  if (pcx_spc_grant_px[i]) begin
                     grants_lane[i] = grants_lane[i] + 1;
                     if (drv_out[i] == 0) begin
                        $display("XPORT ERROR: grant lane %0d with no outstanding request at cyc=%0d",
                                 i, cycles);
                        errors = errors + 1;
                     end else begin
                        drv_out[i] = drv_out[i] - 1;
                     end
                  end
               end
            end
         end

         // ---- CPX completions ---------------------------------------
         if (cpx_rdy) begin
            if (cpx_data[143:140] == RET_INT) begin
               // boot reset packet from t1_iob, not a completion
            end else begin
               if (completed >= exp_wr) begin
                  $display("XPORT ERROR: extra CPX completion type=%b tid=%0d at cyc=%0d",
                           cpx_data[143:140], cpx_data[135:134], cycles);
                  errors = errors + 1;
               end else begin
                  if (cpx_data[143:140] !== exp_rq[completed]) begin
                     $display("XPORT ERROR: completion %0d type=%b expected=%b",
                              completed, cpx_data[143:140], exp_rq[completed]);
                     errors = errors + 1;
                  end
                  if (cpx_data[135:134] !== exp_tid[completed]) begin
                     $display("XPORT ERROR: completion %0d tid=%0d expected=%0d",
                              completed, cpx_data[135:134], exp_tid[completed]);
                     errors = errors + 1;
                  end
                  if (exp_rq[completed] == RET_STACK &&
                      cpx_data[131:130] !== exp_pid[completed]) begin
                     $display("XPORT ERROR: completion %0d pktid=%0d expected=%0d",
                              completed, cpx_data[131:130], exp_pid[completed]);
                     errors = errors + 1;
                  end
                  completed = completed + 1;
               end
            end
         end

         // ---- choose next request (strict two-credit window) --------
         pick_ok = 1'b0;
         pick_lane = 5'b0;
         pick_rq   = RQ_LOAD;
         pick_tid  = 2'b0;
         pick_pid  = 2'b0;
         pick_sz   = 3'b011;
         pick_addr = 40'b0;
         pick_data = 64'b0;

         if (seq_idx < NREQ) begin
            // forced 16B STQ pair on lane 0 (indices 40,41): same 16B-aligned
            // base address, P=10 first 8B, P=01 second 8B.
            if (seq_idx == 40 || seq_idx == 41) begin
               if ((seq_idx == 40 && drv_out[0] == 0) ||
                   (seq_idx == 41 && drv_out[0] == 1)) begin
                  pick_ok    = 1'b1;
                  pick_lane  = 5'b00001;
                  pick_rq    = RQ_STQ;
                  pick_tid   = 2'd1;
                  pick_pid   = (seq_idx == 40) ? 2'b10 : 2'b01;
                  pick_sz    = 3'b111;
                  pick_addr  = 40'h00_f000_2000;
                  pick_data  = (seq_idx == 40) ? 64'h1111222233334444
                                               : 64'haaaabbbbccccdddd;
               end
            end else if (seq_idx == 20 || seq_idx == 21) begin
               if ((seq_idx == 20 && drv_out[0] == 0) ||
                   (seq_idx == 21 && drv_out[0] == 1)) begin
                  pick_ok    = 1'b1;
                  pick_lane  = 5'b00001;
                  pick_rq    = RQ_LOAD;
                  pick_tid   = 2'd0;
                  pick_pid   = 2'd0;
                  pick_sz    = 3'b011;
                  pick_addr  = 40'hff_f000_8000;
                  pick_data  = 64'h0;
               end
            end else begin
               // round-robin across lanes with < 2 outstanding
               for (i = 0; i < 5; i = i + 1) begin
                  if (!pick_ok && drv_out[(rr_lane + i) % 5] < 2) begin
                     pick_ok   = 1'b1;
                     pick_lane = (5'b00001 << ((rr_lane + i) % 5));
                  end
               end
               if (pick_ok) begin
                  rr_lane = (rr_lane + 1) % 5;
                  pick_tid = seq_idx[1:0];
                  if ((seq_idx % 5) == 3) begin
                     pick_rq   = RQ_STORE;
                     pick_pid  = seq_idx[3:2];
                     pick_sz   = 3'b011;
                     pick_addr = 40'hff_f000_9000 + ((seq_idx & 7) * 8);
                     pick_data = 64'hA5A5_0000_0000_0000 | seq_idx;
                  end else if ((seq_idx % 4) == 0) begin
                     // DRAM LOAD: exercises the exported AXI4 boundary and
                     // can be slowed with the model's +axi_*_stall plusargs.
                     pick_rq   = RQ_LOAD;
                     pick_pid  = 2'd0;
                     pick_sz   = 3'b011;
                     pick_addr = 40'h00_f000_0000 + ((seq_idx & 7) * 8);
                     pick_data = 64'h0;
                  end else begin
                     pick_rq   = RQ_LOAD;
                     pick_pid  = 2'd0;
                     pick_sz   = 3'b011;
                     pick_addr = 40'hff_f000_8000 + ((seq_idx & 15) * 8);
                     pick_data = 64'h0;
                  end
               end
            end
         end else if (seq_idx < NSEQ) begin
            // Three trailing PCX_VLD=0 requests (killed speculative probes):
            // granted/credit-returned but never dispatched, no CPX
            // completion, and the dropped STORE to the status MMIO address
            // must not trigger the independent status monitor.
            if (seq_idx == NREQ && drv_out[0] < 2) begin
               pick_ok   = 1'b1;
               pick_lane = 5'b00001;
               pick_rq   = RQ_LOAD; pick_tid = 2'd0; pick_pid = 2'd0;
               pick_sz   = 3'b011; pick_addr = 40'hff_f002_5000;
               pick_data = 64'h0;
            end else if (seq_idx == NREQ+1 && drv_out[4] < 2) begin
               pick_ok   = 1'b1;
               pick_lane = 5'b10000;
               pick_rq   = RQ_STORE; pick_tid = 2'd0; pick_pid = 2'd0;
               pick_sz   = 3'b011; pick_addr = 40'hff_f002_0000;
               pick_data = 64'h1;
            end else if (seq_idx == NREQ+2 && drv_out[0] < 2) begin
               pick_ok   = 1'b1;
               pick_lane = 5'b00001;
               pick_rq   = RQ_LOAD; pick_tid = 2'd0; pick_pid = 2'd0;
               pick_sz   = 3'b011; pick_addr = 40'hff_f002_5010;
               pick_data = 64'h0;
            end
         end

         issue_now     = pick_ok;
         issue_lane    = pick_lane;
         issue_payload = 124'b0;

         if (issue_now) begin
            issue_payload = make_payload(pick_rq, pick_tid, pick_pid,
                                         pick_sz, pick_addr, pick_data);
            if (seq_idx >= NREQ)
               issue_payload[123] = 1'b0;   // PCX_VLD=0 drop-only request
            spc_pcx_req_pq  <= pick_lane;
            spc_pcx_atom_pq <= 1'b0;
            cur_payload     <= issue_payload;
            cur_valid       <= 1'b1;

            if (seq_idx < NREQ) begin
               if (pick_rq == RQ_STORE || pick_rq == RQ_STQ) begin
                  exp_rq[exp_wr]  = RET_STACK;
                  exp_tid[exp_wr] = pick_tid;
                  exp_pid[exp_wr] = pick_pid;
               end else begin
                  exp_rq[exp_wr]  = RET_LOAD;
                  exp_tid[exp_wr] = pick_tid;
                  exp_pid[exp_wr] = 2'b0;
               end
               exp_wr = exp_wr + 1;
            end
            issued = issued + 1;
            for (i = 0; i < 5; i = i + 1) begin
               if (pick_lane[i]) begin
                  drv_out[i] = drv_out[i] + 1;
                  issued_lane[i] = issued_lane[i] + 1;
               end
            end
            seq_idx = seq_idx + 1;
         end else begin
            spc_pcx_req_pq  <= 5'b0;
            spc_pcx_atom_pq <= 1'b0;
            cur_valid       <= 1'b0;
         end
      end
   end

   // ------------------------------------------------------------------
   // reset + verdict
   // ------------------------------------------------------------------
   initial begin
      // hold reset, then let the boot reset packet drain before traffic
      repeat (10) @(posedge clk);
      rst_l = 1'b1;
   end

   initial begin : verdict
      // wait for all requests to be issued and answered (invalid probes
      // are granted but produce no completion)
      wait (issued == NSEQ && completed == NREQ && grants == NSEQ);
      // late-packet guard: wait 100 idle cycles and confirm nothing else
      repeat (100) @(posedge clk);
      if (issued != NSEQ || completed != NREQ || grants != NSEQ ||
          status_pulses != 0) begin
         $display("XPORT FAIL: count drift issued=%0d grants=%0d completed=%0d",
                  issued, grants, completed);
         $finish;
      end
      for (vi = 0; vi < 5; vi = vi + 1) begin
         if (drv_out[vi] != 0) begin
            $display("XPORT FAIL: lane %0d still outstanding=%0d", vi, drv_out[vi]);
            errors = errors + 1;
         end
         if (grants_lane[vi] != issued_lane[vi]) begin
            $display("XPORT FAIL: lane %0d grants=%0d issued=%0d",
                     vi, grants_lane[vi], issued_lane[vi]);
            errors = errors + 1;
         end
      end
      if (max_q_seen != MAXQ) begin
         $display("XPORT FAIL: dispatch FIFO never filled (max_q=%0d, want %0d)",
                  max_q_seen, MAXQ);
         errors = errors + 1;
      end
      if (xport_fatal || dut.drop_count != 0 || dut.other_count != 0 ||
          dut.spec_count != 0 || status_pulses != 0) begin
         $display("XPORT FAIL: drop=%0d other=%0d spec=%0d",
                  dut.drop_count, dut.other_count, dut.spec_count);
         errors = errors + 1;
      end
      // 16B STQ pair must have merged both 8B halves at the 16B-aligned base
      l2mem_ch0.mem_read64(40'h00_f000_2000, stq_word0);
      l2mem_ch0.mem_read64(40'h00_f000_2008, stq_word1);
      if (stq_word0 !== 64'h1111222233334444 ||
          stq_word1 !== 64'haaaabbbbccccdddd) begin
         $display("XPORT FAIL: STQ 16B merge word0=%h word1=%h",
                  stq_word0, stq_word1);
         errors = errors + 1;
      end
      if (errors != 0) begin
         $display("XPORT FAIL: errors=%0d issued=%0d grants=%0d completed=%0d",
                  errors, issued, grants, completed);
         $finish;
      end
      $display("XPORT PASS: issued=%0d grants=%0d completed=%0d (drop-only=%0d) status_pulses=%0d max_q=%0d max_h=%0d drop=0 other=0 spec=0 stq16b=%h_%h",
               issued, grants, completed, NINV, status_pulses, max_q_seen, max_h_seen,
               stq_word0, stq_word1);
      $finish;
   end

   initial begin : timeout
      repeat (200000) @(posedge clk);
      $display("XPORT FAIL: timeout issued=%0d grants=%0d completed=%0d exp=%0d max_q=%0d max_h=%0d errors=%0d",
               issued, grants, completed, exp_wr, max_q_seen, max_h_seen, errors);
      $finish;
   end

endmodule
