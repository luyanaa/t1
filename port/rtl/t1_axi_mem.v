// =====================================================================
// port/rtl/t1_axi_mem.v - synthesizable AXI4 memory subsystem export
// boundary for the T1 L2 memory stack (module t1_axi_mem).
//
// Why this module exists (round 30 architecture decision)
// -------------------------------------------------------
// The design-level module `dram` (port/rtl/dram_axi.v) has a port list
// frozen by design/sys/iop/rtl/iop.v's instantiation: it exposes the
// legacy DDR-PHY / sctag / scrub pins only.  No AXI signal can leave
// `iop`, so `module dram` can never itself be the liftable export
// boundary.  The synthesizable unit that can be lifted out is therefore
// the per-channel AXI stack in THIS module:
//
//   sctag/scbuf <-> t1_l2mem_axi_ch <-> t1_axi_line_master <-> AXI4
//
// `module dram` is reduced to bench-integration glue: one t1_axi_mem
// instance plus the two axi_sram_model instances (which stay at dram
// level with their load-bearing l2mem_ch0/l2mem_ch1 names for bench
// XMR back-door access), the wiring between this module's exported AXI
// master ports and those models, and the existing DDR-PHY / scrub
// tie-offs.  The dram shell is sim-model-adjacent by necessity and is
// NOT part of the export; t1_axi_mem is.
//
// Instance names inside t1_axi_mem (probe-path contract)
// ------------------------------------------------------
//   l2mem_ad0 / l2mem_lm0  (channel 0)
//   l2mem_ad1 / l2mem_lm1  (channel 1)
// The bench reaches adapter/master internals by XMR
// (cmp_top.iop.dramNN.aximem.l2mem_adN.*), so these names must not
// change.
//
// AXI4 geometry and transaction contract
// --------------------------------------
//   * 128-bit data bus, 40-bit physical address, WSTRB full strobes only.
//   * 64B L2 lines: 4-beat INCR bursts (AxSIZE=4 = 16B/beat, AxLEN=3,
//     AxBURST=INCR).
//   * Writes: awid=0, single write in flight per channel.
//   * Reads: arid[2:0] = FBID (arid[3]=0), up to 8 outstanding reads per
//     channel (one per FBID); R beats of different lines may interleave.
//
// ECC backend policy contract (wuser/ruser sideband)
// --------------------------------------------------
//   Round 37: ECC policy is a module parameter:
//     ECC_POLICY = `ECC_STORED_SIDEBAND (0, default):
//       existing full-RAS stored-sideband contract below; backend must
//       store and return WUSER/RUSER[27:0] verbatim.
//     ECC_POLICY = `ECC_CONTROLLER (1):
//       DDR controller owns native ECC.  WUSER is driven 0, RUSER is
//       ignored by the local decoder, RRESP errors still force mecc,
//       and ecc_r2 carries locally computed parity of returned data for
//       downstream L2 coherence.
//     ECC_POLICY = `ECC_NONE (2):
//       low-cost FPGA bring-up; stored-sideband ECC and local DRAM ECC
//       check are explicitly disabled (WUSER=0, RUSER ignored, RRESP
//       errors force mecc, ecc_r2 computed from data); DRAM RAS
//       capability is intentionally sacrificed.
//   * In ECC_STORED_SIDEBAND mode, WUSER/RUSER[27:0] on every 16B beat
//     carry the stored-ECC sideband
//     for the enclosing 64B line: 4 x 28-bit stored ECC words, one per
//     beat/16B chunk, packed consistently across the 4 beats of a line
//     (a beat's own 28 bits correspond to its 16B chunk; the backend
//     treats the 28-bit field as opaque per-beat metadata).
//   * The AXI backend MUST store-and-forward this sideband VERBATIM on
//     writes (WUSER -> memory -> RUSER).  It must not recompute, fold,
//     relocate, or drop bits: the ECC encode/decode lives inside this
//     boundary, not in the backend.
//   * Read-side ECC check is performed INSIDE this boundary (in
//     t1_l2mem_axi_ch over the returned ruser/rdata) and errors surface
//     toward sctag as mecc/secc (dram_sctagN_mecc_err_r2 /
//     dram_sctagN_secc_err_r2).  A non-OKAY RRESP forces mecc on the
//     affected beats (never clean).
//   * Write-side error disposal is owned by t1_axi_line_master: a
//     non-OKAY BRESP re-issues the retained full line up to its
//     RETRY_BOUND, pulsing wr_retry_event per retry; if retries are
//     exhausted the master enters a sticky wr_fatal wedge (awvalid/
//     wvalid/rd_accept never assert again, wr_done never pulses) and
//     the adapter wedges in-flight so sctag backpressure propagates.
//     wr_fatal/wr_retry_event are exported per channel, and wr_err is
//     the adapter's pass-through of wr_fatal.
//
// The module is pure Verilog-2005, synthesizable, and contains no
// memory-array or behavioral-model constructs; the actual storage /
// AXI slave is attached outside the boundary at the m0_/m1_ ports.
// =====================================================================

`ifndef ECC_STORED_SIDEBAND
 `define ECC_STORED_SIDEBAND 0
 `define ECC_CONTROLLER      1
 `define ECC_NONE            2
`endif

module t1_axi_mem #(
   parameter integer ECC_POLICY = `ECC_STORED_SIDEBAND
) (
   input              clk,
   input              rst_l,

   // ---------------- channel 0: sctag-facing interface --------------
   input  [39:5]      sctag0_dram_addr,
   input              sctag0_dram_rd_req,
   input  [2:0]       sctag0_dram_rd_req_id,
   input              sctag0_dram_rd_dummy_req,
   input              sctag0_dram_wr_req,
   input              scbuf0_dram_data_vld_r5,
   input  [63:0]      scbuf0_dram_wr_data_r5,
   output             dram_sctag0_rd_ack,
   output             dram_sctag0_wr_ack,
   output             dram_sctag0_data_vld_r0,
   output [1:0]       dram_sctag0_chunk_id_r0,
   output [2:0]       dram_sctag0_rd_req_id_r0,
   output [127:0]     dram_scbuf0_data_r2,
   output [127:0]     dram_scbuf0_data_corr_r2,
   output [27:0]      dram_scbuf0_ecc_r2,
   output             dram_sctag0_mecc_err_r2,
   output             dram_sctag0_secc_err_r2,

   // ---------------- channel 0: exported AXI4 master ----------------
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

   // ---------------- channel 0: error / status outputs --------------
   output             m0_wr_fatal,
   output             m0_wr_retry_event,
   output             m0_addr_err,
   output             m0_proto_err,
   output             m0_wr_err,

   // ---------------- channel 1: sctag-facing interface --------------
   input  [39:5]      sctag1_dram_addr,
   input              sctag1_dram_rd_req,
   input  [2:0]       sctag1_dram_rd_req_id,
   input              sctag1_dram_rd_dummy_req,
   input              sctag1_dram_wr_req,
   input              scbuf1_dram_data_vld_r5,
   input  [63:0]      scbuf1_dram_wr_data_r5,
   output             dram_sctag1_rd_ack,
   output             dram_sctag1_wr_ack,
   output             dram_sctag1_data_vld_r0,
   output [1:0]       dram_sctag1_chunk_id_r0,
   output [2:0]       dram_sctag1_rd_req_id_r0,
   output [127:0]     dram_scbuf1_data_r2,
   output [27:0]      dram_scbuf1_ecc_r2,
   output             dram_sctag1_mecc_err_r2,
   output             dram_sctag1_secc_err_r2,

   // ---------------- channel 1: exported AXI4 master ----------------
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

   // ---------------- channel 1: error / status outputs --------------
   output             m1_wr_fatal,
   output             m1_wr_retry_event,
   output             m1_addr_err,
   output             m1_proto_err,
   output             m1_wr_err
);

   // ================================================================
   // channel 0: adapter <-> line master <-> exported m0_* AXI port
   // ================================================================
   wire        c0_lm_rd_req;
   wire [33:0] c0_lm_rd_pa;
   wire [2:0]  c0_lm_rd_id;
   wire        c0_lm_rd_accept;
   wire        c0_lm_rd_beat_vld;
   wire [2:0]  c0_lm_rd_beat_id;
   wire [127:0] c0_lm_rd_beat_data;
   wire [27:0] c0_lm_rd_beat_ecc;
   wire        c0_lm_rd_beat_err;
   wire        c0_lm_rd_beat_last;
   wire        c0_lm_wr_req;
   wire [33:0] c0_lm_wr_pa;
   wire [511:0] c0_lm_wr_data;
   wire [111:0] c0_lm_wr_ecc;
   wire        c0_lm_wr_accept;
   wire        c0_lm_wr_done;
   wire        c0_lm_wr_done_err;

   t1_l2mem_axi_ch #(.ECC_POLICY(ECC_POLICY)) l2mem_ad0 (
      .clk              (clk),
      .rst_l            (rst_l),
      .pa               (sctag0_dram_addr[39:5]),
      .rd_req           (sctag0_dram_rd_req),
      .rd_req_id        (sctag0_dram_rd_req_id[2:0]),
      .rd_dummy_req     (sctag0_dram_rd_dummy_req),
      .wr_req           (sctag0_dram_wr_req),
      .wr_data_vld      (scbuf0_dram_data_vld_r5),
      .wr_data          (scbuf0_dram_wr_data_r5[63:0]),
      .rd_ack           (dram_sctag0_rd_ack),
      .wr_ack           (dram_sctag0_wr_ack),
      .data_vld_r0      (dram_sctag0_data_vld_r0),
      .chunk_id_r0      (dram_sctag0_chunk_id_r0[1:0]),
      .rd_req_id_r0     (dram_sctag0_rd_req_id_r0[2:0]),
      .data_r2          (dram_scbuf0_data_r2[127:0]),
      .data_corr_r2     (dram_scbuf0_data_corr_r2[127:0]),
      .ecc_r2           (dram_scbuf0_ecc_r2[27:0]),
      .mecc_err_r2      (dram_sctag0_mecc_err_r2),
      .secc_err_r2      (dram_sctag0_secc_err_r2),
      .addr_err         (m0_addr_err),
      .proto_err        (m0_proto_err),
      .wr_err           (m0_wr_err),
      .lm_rd_req        (c0_lm_rd_req),
      .lm_rd_pa         (c0_lm_rd_pa),
      .lm_rd_id         (c0_lm_rd_id),
      .lm_rd_accept     (c0_lm_rd_accept),
      .lm_rd_beat_vld   (c0_lm_rd_beat_vld),
      .lm_rd_beat_id    (c0_lm_rd_beat_id),
      .lm_rd_beat_data  (c0_lm_rd_beat_data),
      .lm_rd_beat_ecc   (c0_lm_rd_beat_ecc),
      .lm_rd_beat_err   (c0_lm_rd_beat_err),
      .lm_rd_beat_last  (c0_lm_rd_beat_last),
      .lm_wr_req        (c0_lm_wr_req),
      .lm_wr_pa         (c0_lm_wr_pa),
      .lm_wr_data       (c0_lm_wr_data),
      .lm_wr_ecc        (c0_lm_wr_ecc),
      .lm_wr_accept     (c0_lm_wr_accept),
      .lm_wr_done       (c0_lm_wr_done),
      .lm_wr_done_err   (c0_lm_wr_done_err),
      .lm_wr_fatal      (m0_wr_fatal)
   );

   t1_axi_line_master #(.ECC_POLICY(ECC_POLICY)) l2mem_lm0 (
      .clk             (clk),
      .rst_l           (rst_l),
      .rd_req          (c0_lm_rd_req),
      .rd_pa           (c0_lm_rd_pa),
      .rd_id           (c0_lm_rd_id),
      .rd_accept       (c0_lm_rd_accept),
      .rd_beat_vld     (c0_lm_rd_beat_vld),
      .rd_beat_id      (c0_lm_rd_beat_id),
      .rd_beat_data    (c0_lm_rd_beat_data),
      .rd_beat_ecc     (c0_lm_rd_beat_ecc),
      .rd_beat_err     (c0_lm_rd_beat_err),
      .rd_beat_last    (c0_lm_rd_beat_last),
      .wr_req          (c0_lm_wr_req),
      .wr_pa           (c0_lm_wr_pa),
      .wr_data         (c0_lm_wr_data),
      .wr_ecc          (c0_lm_wr_ecc),
      .wr_accept       (c0_lm_wr_accept),
      .wr_done         (c0_lm_wr_done),
      .wr_done_err     (c0_lm_wr_done_err),
      .wr_fatal        (m0_wr_fatal),
      .wr_retry_event  (m0_wr_retry_event),
      .awid            (m0_awid),
      .awaddr          (m0_awaddr),
      .awlen           (m0_awlen),
      .awsize          (m0_awsize),
      .awburst         (m0_awburst),
      .awvalid         (m0_awvalid),
      .awready         (m0_awready),
      .wdata           (m0_wdata),
      .wstrb           (m0_wstrb),
      .wuser           (m0_wuser),
      .wlast           (m0_wlast),
      .wvalid          (m0_wvalid),
      .wready          (m0_wready),
      .bid             (m0_bid),
      .bresp           (m0_bresp),
      .bvalid          (m0_bvalid),
      .bready          (m0_bready),
      .arid            (m0_arid),
      .araddr          (m0_araddr),
      .arlen           (m0_arlen),
      .arsize          (m0_arsize),
      .arburst         (m0_arburst),
      .arvalid         (m0_arvalid),
      .arready         (m0_arready),
      .rid             (m0_rid),
      .rdata           (m0_rdata),
      .ruser           (m0_ruser),
      .rresp           (m0_rresp),
      .rlast           (m0_rlast),
      .rvalid          (m0_rvalid),
      .rready          (m0_rready)
   );

   // ================================================================
   // channel 1: adapter <-> line master <-> exported m1_* AXI port
   // ================================================================
   wire        c1_lm_rd_req;
   wire [33:0] c1_lm_rd_pa;
   wire [2:0]  c1_lm_rd_id;
   wire        c1_lm_rd_accept;
   wire        c1_lm_rd_beat_vld;
   wire [2:0]  c1_lm_rd_beat_id;
   wire [127:0] c1_lm_rd_beat_data;
   wire [27:0] c1_lm_rd_beat_ecc;
   wire        c1_lm_rd_beat_err;
   wire        c1_lm_rd_beat_last;
   wire        c1_lm_wr_req;
   wire [33:0] c1_lm_wr_pa;
   wire [511:0] c1_lm_wr_data;
   wire [111:0] c1_lm_wr_ecc;
   wire        c1_lm_wr_accept;
   wire        c1_lm_wr_done;
   wire        c1_lm_wr_done_err;

   t1_l2mem_axi_ch #(.ECC_POLICY(ECC_POLICY)) l2mem_ad1 (
      .clk              (clk),
      .rst_l            (rst_l),
      .pa               (sctag1_dram_addr[39:5]),
      .rd_req           (sctag1_dram_rd_req),
      .rd_req_id        (sctag1_dram_rd_req_id[2:0]),
      .rd_dummy_req     (sctag1_dram_rd_dummy_req),
      .wr_req           (sctag1_dram_wr_req),
      .wr_data_vld      (scbuf1_dram_data_vld_r5),
      .wr_data          (scbuf1_dram_wr_data_r5[63:0]),
      .rd_ack           (dram_sctag1_rd_ack),
      .wr_ack           (dram_sctag1_wr_ack),
      .data_vld_r0      (dram_sctag1_data_vld_r0),
      .chunk_id_r0      (dram_sctag1_chunk_id_r0[1:0]),
      .rd_req_id_r0     (dram_sctag1_rd_req_id_r0[2:0]),
      .data_r2          (dram_scbuf1_data_r2[127:0]),
      .ecc_r2           (dram_scbuf1_ecc_r2[27:0]),
      .mecc_err_r2      (dram_sctag1_mecc_err_r2),
      .secc_err_r2      (dram_sctag1_secc_err_r2),
      .addr_err         (m1_addr_err),
      .proto_err        (m1_proto_err),
      .wr_err           (m1_wr_err),
      .lm_rd_req        (c1_lm_rd_req),
      .lm_rd_pa         (c1_lm_rd_pa),
      .lm_rd_id         (c1_lm_rd_id),
      .lm_rd_accept     (c1_lm_rd_accept),
      .lm_rd_beat_vld   (c1_lm_rd_beat_vld),
      .lm_rd_beat_id    (c1_lm_rd_beat_id),
      .lm_rd_beat_data  (c1_lm_rd_beat_data),
      .lm_rd_beat_ecc   (c1_lm_rd_beat_ecc),
      .lm_rd_beat_err   (c1_lm_rd_beat_err),
      .lm_rd_beat_last  (c1_lm_rd_beat_last),
      .lm_wr_req        (c1_lm_wr_req),
      .lm_wr_pa         (c1_lm_wr_pa),
      .lm_wr_data       (c1_lm_wr_data),
      .lm_wr_ecc        (c1_lm_wr_ecc),
      .lm_wr_accept     (c1_lm_wr_accept),
      .lm_wr_done       (c1_lm_wr_done),
      .lm_wr_done_err   (c1_lm_wr_done_err),
      .lm_wr_fatal      (m1_wr_fatal)
   );

   t1_axi_line_master #(.ECC_POLICY(ECC_POLICY)) l2mem_lm1 (
      .clk             (clk),
      .rst_l           (rst_l),
      .rd_req          (c1_lm_rd_req),
      .rd_pa           (c1_lm_rd_pa),
      .rd_id           (c1_lm_rd_id),
      .rd_accept       (c1_lm_rd_accept),
      .rd_beat_vld     (c1_lm_rd_beat_vld),
      .rd_beat_id      (c1_lm_rd_beat_id),
      .rd_beat_data    (c1_lm_rd_beat_data),
      .rd_beat_ecc     (c1_lm_rd_beat_ecc),
      .rd_beat_err     (c1_lm_rd_beat_err),
      .rd_beat_last    (c1_lm_rd_beat_last),
      .wr_req          (c1_lm_wr_req),
      .wr_pa           (c1_lm_wr_pa),
      .wr_data         (c1_lm_wr_data),
      .wr_ecc          (c1_lm_wr_ecc),
      .wr_accept       (c1_lm_wr_accept),
      .wr_done         (c1_lm_wr_done),
      .wr_done_err     (c1_lm_wr_done_err),
      .wr_fatal        (m1_wr_fatal),
      .wr_retry_event  (m1_wr_retry_event),
      .awid            (m1_awid),
      .awaddr          (m1_awaddr),
      .awlen           (m1_awlen),
      .awsize          (m1_awsize),
      .awburst         (m1_awburst),
      .awvalid         (m1_awvalid),
      .awready         (m1_awready),
      .wdata           (m1_wdata),
      .wstrb           (m1_wstrb),
      .wuser           (m1_wuser),
      .wlast           (m1_wlast),
      .wvalid          (m1_wvalid),
      .wready          (m1_wready),
      .bid             (m1_bid),
      .bresp           (m1_bresp),
      .bvalid          (m1_bvalid),
      .bready          (m1_bready),
      .arid            (m1_arid),
      .araddr          (m1_araddr),
      .arlen           (m1_arlen),
      .arsize          (m1_arsize),
      .arburst         (m1_arburst),
      .arvalid         (m1_arvalid),
      .arready         (m1_arready),
      .rid             (m1_rid),
      .rdata           (m1_rdata),
      .ruser           (m1_ruser),
      .rresp           (m1_rresp),
      .rlast           (m1_rlast),
      .rvalid          (m1_rvalid),
      .rready          (m1_rready)
   );

endmodule
