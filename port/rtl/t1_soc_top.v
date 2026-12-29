// =====================================================================
// port/rtl/t1_soc_top.v - minimal pre-FPGA SoC top (round 32).
//
// Shape (review A.2 target minus the full IOB/L2/DDR controller):
//
//   t1_soc_top
//     ├─ t1_reset_ctl   reset / scrub / init-done controller
//     ├─ t1_cmp         single `sparc` core cluster wrapper (PCX/CPX seam)
//     ├─ t1_iob         synthesizable PCX/CPX responder + Boot ROM +
//     │                  UART + timer + thread-status sink, with a
//     │                  cacheable-DRAM bridge into channel 0
//     └─ t1_axi_mem     exported AXI4 master boundary (m0_*/m1_*),
//                        ECC backend policy inside the boundary
//
// No simulation model is instantiated here.  The AXI slave (SRAM model,
// future DDR controller, ...) attaches OUTSIDE the exported m0_*/m1_*
// ports.  Channel 1 is unused by the minimal SoC: its sctag inputs are
// tied off and its AXI master pins are still exported for uniformity.
//
// Reset topology (matches the iop single-cluster pattern):
//   raw reset_l -> 2FF async-assert/sync-release -> cmp_arst_l
//   t1_reset_ctl (por_l = cmp_arst_l) produces scrub_rst_l/scrub_start
//   and init_done_all (sticky after the cluster reports init done)
//   cmp_grst_l = cmp_arst_l & init_done_all, held low until init done.
//
// Round 37 system policy (see port/SOC_IRQ_ERR_POLICY.md):
//   - ECC_POLICY parameter (0 stored sideband / 1 controller / 2 none)
//     is forwarded to t1_axi_mem; RUSER/WUSER are not tied off here.
//   - t1_iob combines timer/UART/error interrupts into CPX INT_RET
//     packets and exports fatal = IOB R_FATAL | AXI wr fatal/err as
//     soc_fatal.  soc_fatal is an explicit halt/reset request; there is
//     no autonomous reset.  MMIO 0xfff0023000 holds IRQ/ERR registers.
// =====================================================================

module t1_soc_top #(
   // 0 = ECC_STORED_SIDEBAND, 1 = ECC_CONTROLLER, 2 = ECC_NONE
   parameter integer ECC_POLICY = 0,
   // UART clocks per bit (default 8 for short simulation loops; board
   // wrapper overrides for 115200 baud at 25 MHz)
   parameter integer UART_BIT_CLKS = 8
) (
   input              gclk,
   input              reset_l,

   // UART pins (loopback in the bench)
   input              uart_rxd,
   output             uart_txd,

   // exported thread-status monitor and memory/error status
   output             status_we,
   output [63:0]      status_word,
   output [1:0]       status_tid,
   output             dram_read_err,
   output             soc_fatal,

   // ---------------- exported channel 0 AXI4 master ----------------
   output [3:0]       m0_awid,
   output [39:0]      m0_awaddr,
   output [7:0]       m0_awlen,
   output [2:0]       m0_awsize,
   output [1:0]       m0_awburst,
   output             m0_awvalid,
   input              m0_awready,
   output [127:0]     m0_wdata,
   output [15:0]      m0_wstrb,
   output [27:0]      m0_wuser,
   output             m0_wlast,
   output             m0_wvalid,
   input              m0_wready,
   input  [3:0]       m0_bid,
   input  [1:0]       m0_bresp,
   input              m0_bvalid,
   output             m0_bready,
   output [3:0]       m0_arid,
   output [39:0]      m0_araddr,
   output [7:0]       m0_arlen,
   output [2:0]       m0_arsize,
   output [1:0]       m0_arburst,
   output             m0_arvalid,
   input              m0_arready,
   input  [3:0]       m0_rid,
   input  [127:0]     m0_rdata,
   input  [27:0]      m0_ruser,
   input  [1:0]       m0_rresp,
   input              m0_rlast,
   input              m0_rvalid,
   output             m0_rready,
   output             m0_wr_fatal,
   output             m0_wr_retry_event,
   output             m0_addr_err,
   output             m0_proto_err,
   output             m0_wr_err,

   // ---------------- exported channel 1 AXI4 master ----------------
   output [3:0]       m1_awid,
   output [39:0]      m1_awaddr,
   output [7:0]       m1_awlen,
   output [2:0]       m1_awsize,
   output [1:0]       m1_awburst,
   output             m1_awvalid,
   input              m1_awready,
   output [127:0]     m1_wdata,
   output [15:0]      m1_wstrb,
   output [27:0]      m1_wuser,
   output             m1_wlast,
   output             m1_wvalid,
   input              m1_wready,
   input  [3:0]       m1_bid,
   input  [1:0]       m1_bresp,
   input              m1_bvalid,
   output             m1_bready,
   output [3:0]       m1_arid,
   output [39:0]      m1_araddr,
   output [7:0]       m1_arlen,
   output [2:0]       m1_arsize,
   output [1:0]       m1_arburst,
   output             m1_arvalid,
   input              m1_arready,
   input  [3:0]       m1_rid,
   input  [127:0]     m1_rdata,
   input  [27:0]      m1_ruser,
   input  [1:0]       m1_rresp,
   input              m1_rlast,
   input              m1_rvalid,
   output             m1_rready,
   output             m1_wr_fatal,
   output             m1_wr_retry_event,
   output             m1_addr_err,
   output             m1_proto_err,
   output             m1_wr_err
);

   // ----------------------------------------------------------------
   // raw reset -> async-assert, synchronous-release cmp_arst_l
   // ----------------------------------------------------------------
   reg [1:0] arst_sync;
   always @(posedge gclk or negedge reset_l) begin
      if (!reset_l)
         arst_sync <= 2'b00;
      else
         arst_sync <= {arst_sync[0], 1'b1};
   end
   wire cmp_arst_l = arst_sync[1];

   // ----------------------------------------------------------------
   // reset / init controller
   // ----------------------------------------------------------------
   wire scrub_rst_l;
   wire scrub_start;
   wire init_done_all;
   wire cluster_init_done;

   t1_reset_ctl u_reset_ctl (
      .cmp_gclk      (gclk),
      .por_l         (cmp_arst_l),
      .cluster_done  ({5'b0, cluster_init_done}),
      .cluster_mask  (6'b000001),
      .ctl_init_done (1'b1),
      .scrub_rst_l   (scrub_rst_l),
      .scrub_start   (scrub_start),
      .init_done_all (init_done_all)
   );

   wire cmp_grst_l = cmp_arst_l & init_done_all;

   // ----------------------------------------------------------------
   // single-core cluster + PCX/CPX seam
   // ----------------------------------------------------------------
   wire [4:0]   spc_pcx_req_pq;
   wire         spc_pcx_atom_pq;
   wire [123:0] spc_pcx_data_pa;
   wire [4:0]   pcx_spc_grant_px;
   wire         cpx_spc_data_rdy_cx2;
   wire [144:0] cpx_spc_data_cx2;

   t1_cmp u_cmp (
      .gclk               (gclk),
      .cmp_arst_l         (cmp_arst_l),
      .cmp_grst_l         (cmp_grst_l),
      .adbginit_l         (cmp_arst_l),
      .gdbginit_l         (cmp_grst_l),
      .ctu_tst_pre_grst_l (1'b1),
      .cluster_cken       (1'b1),
      .ctl_scrub_rst_l    (scrub_rst_l),
      .ctl_scrub_start    (scrub_start),
      .cluster_init_done  (cluster_init_done),
      .spc_pcx_req_pq     (spc_pcx_req_pq),
      .spc_pcx_atom_pq    (spc_pcx_atom_pq),
      .spc_pcx_data_pa    (spc_pcx_data_pa),
      .pcx_spc_grant_px   (pcx_spc_grant_px),
      .cpx_spc_data_rdy_cx2 (cpx_spc_data_rdy_cx2),
      .cpx_spc_data_cx2   (cpx_spc_data_cx2)
   );

   // ----------------------------------------------------------------
   // IOB bridge <-> t1_axi_mem channel 0 sctag seam
   // ----------------------------------------------------------------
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

   t1_iob #(.UART_BIT_CLKS(UART_BIT_CLKS)) u_iob (
      .clk                    (gclk),
      .rst_l                  (cmp_grst_l),
      .spc_pcx_req_pq         (spc_pcx_req_pq),
      .spc_pcx_atom_pq        (spc_pcx_atom_pq),
      .spc_pcx_data_pa        (spc_pcx_data_pa),
      .pcx_spc_grant_px       (pcx_spc_grant_px),
      .cpx_spc_data_rdy_cx2   (cpx_spc_data_rdy_cx2),
      .cpx_spc_data_cx2       (cpx_spc_data_cx2),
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
      .uart_rxd               (uart_rxd),
      .uart_txd               (uart_txd),
      .status_we              (status_we),
      .status_word            (status_word),
      .status_tid             (status_tid),
      .dram_read_err          (dram_read_err),
      .axi_wr_fatal           (m0_wr_fatal | m1_wr_fatal),
      .axi_wr_retry_event     (m0_wr_retry_event | m1_wr_retry_event),
      .axi_addr_err           (m0_addr_err | m1_addr_err),
      .axi_proto_err          (m0_proto_err | m1_proto_err),
      .axi_wr_err             (m0_wr_err | m1_wr_err),
      .fatal                  (soc_fatal)
   );

   // ----------------------------------------------------------------
   // exported AXI4 boundary (channel 1 sctag inputs tied off)
   // ----------------------------------------------------------------
   t1_axi_mem #(.ECC_POLICY(ECC_POLICY)) u_axi_mem (
      .clk                       (gclk),
      .rst_l                     (cmp_grst_l),

      // channel 0: IOB bridge
      .sctag0_dram_addr          (sctag0_dram_addr),
      .sctag0_dram_rd_req        (sctag0_dram_rd_req),
      .sctag0_dram_rd_req_id     (sctag0_dram_rd_req_id),
      .sctag0_dram_rd_dummy_req  (sctag0_dram_rd_dummy_req),
      .sctag0_dram_wr_req        (sctag0_dram_wr_req),
      .scbuf0_dram_data_vld_r5   (scbuf0_dram_data_vld_r5),
      .scbuf0_dram_wr_data_r5    (scbuf0_dram_wr_data_r5),
      .dram_sctag0_rd_ack        (dram_sctag0_rd_ack),
      .dram_sctag0_wr_ack        (dram_sctag0_wr_ack),
      .dram_sctag0_data_vld_r0   (dram_sctag0_data_vld_r0),
      .dram_sctag0_chunk_id_r0   (dram_sctag0_chunk_id_r0),
      .dram_sctag0_rd_req_id_r0  (dram_sctag0_rd_req_id_r0),
      .dram_scbuf0_data_r2       (dram_scbuf0_data_r2),
      .dram_scbuf0_data_corr_r2  (dram_scbuf0_data_corr_r2),
      .dram_scbuf0_ecc_r2        (dram_scbuf0_ecc_r2),
      .dram_sctag0_mecc_err_r2   (dram_sctag0_mecc_err_r2),
      .dram_sctag0_secc_err_r2   (dram_sctag0_secc_err_r2),

      // channel 0: exported m0_* AXI4 master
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

      // channel 1: unused in the minimal SoC, sctag inputs tied off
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

      // channel 1: exported m1_* AXI4 master
      .m1_awid                   (m1_awid),
      .m1_awaddr                 (m1_awaddr),
      .m1_awlen                  (m1_awlen),
      .m1_awsize                 (m1_awsize),
      .m1_awburst                (m1_awburst),
      .m1_awvalid                (m1_awvalid),
      .m1_awready                (m1_awready),
      .m1_wdata                  (m1_wdata),
      .m1_wstrb                  (m1_wstrb),
      .m1_wuser                  (m1_wuser),
      .m1_wlast                  (m1_wlast),
      .m1_wvalid                 (m1_wvalid),
      .m1_wready                 (m1_wready),
      .m1_bid                    (m1_bid),
      .m1_bresp                  (m1_bresp),
      .m1_bvalid                 (m1_bvalid),
      .m1_bready                 (m1_bready),
      .m1_arid                   (m1_arid),
      .m1_araddr                 (m1_araddr),
      .m1_arlen                  (m1_arlen),
      .m1_arsize                 (m1_arsize),
      .m1_arburst                (m1_arburst),
      .m1_arvalid                (m1_arvalid),
      .m1_arready                (m1_arready),
      .m1_rid                    (m1_rid),
      .m1_rdata                  (m1_rdata),
      .m1_ruser                  (m1_ruser),
      .m1_rresp                  (m1_rresp),
      .m1_rlast                  (m1_rlast),
      .m1_rvalid                 (m1_rvalid),
      .m1_rready                 (m1_rready),
      .m1_wr_fatal               (m1_wr_fatal),
      .m1_wr_retry_event         (m1_wr_retry_event),
      .m1_addr_err               (m1_addr_err),
      .m1_proto_err              (m1_proto_err),
      .m1_wr_err                 (m1_wr_err)
   );

endmodule
