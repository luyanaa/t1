// =====================================================================
// port/rtl/dram_axi.v - AXI memory-backed replacement for dram_l2mem's
// module dram (RTL_AXI_DRAM build).
//
// Same port list and DDR-PHY tie-offs as design/sys/iop/dram/rtl/dram_l2mem.v.
//
// ROUND 30: this module is BENCH-INTEGRATION GLUE ONLY, not the export
// boundary.  Its port list is frozen by iop.v's instantiation and no AXI
// signal can leave iop, so `module dram` can never be the liftable
// synthesizable memory subsystem.  That boundary is now module
// t1_axi_mem (port/rtl/t1_axi_mem.v), which owns both channels:
//   sctag/scbuf <-> t1_l2mem_axi_ch <-> t1_axi_line_master <-> AXI4 m0_*
//
// This shell contains only:
//   * one t1_axi_mem instance (aximem) wired to the sctag-facing pins,
//   * two axi_sram_model instances as SIBLINGS (l2mem_ch0 / l2mem_ch1)
//     attached to aximem's exported m0_*/m1_* AXI4 master ports,
//   * the existing DDR-PHY / scrub tie-offs.
// The two SRAM models are sim-model-adjacent by necessity and are NOT
// part of the export.  Their instance names l2mem_ch0/l2mem_ch1 are
// load-bearing: the bench (dram_be_adapter / cmp_top_env) reaches their
// back-door tasks by XMR at dram level.  The adapters/masters live one
// level deeper under aximem (probe paths dramNN.aximem.l2mem_adN/lmN).
// =====================================================================
`ifdef RTL_AXI_DRAM

module dram (/*AUTOARG*/
   // Outputs
   dram_io_addr0, dram_io_addr1, dram_io_bank0, dram_io_bank1,
   dram_io_cas0_l, dram_io_cas1_l, dram_io_channel_disabled0,
   dram_io_channel_disabled1, dram_io_cke0, dram_io_cke1,
   dram_io_clk_enable0, dram_io_clk_enable1, dram_io_cs0_l,
   dram_io_cs1_l, dram_io_data0_out, dram_io_data1_out,
   dram_io_drive_data0, dram_io_drive_data1, dram_io_drive_enable0,
   dram_io_drive_enable1, dram_io_pad_clk_inv0, dram_io_pad_clk_inv1,
   dram_io_pad_enable0, dram_io_pad_enable1, dram_io_ptr_clk_inv0,
   dram_io_ptr_clk_inv1, dram_io_ras0_l, dram_io_ras1_l,
   dram_io_write_en0_l, dram_io_write_en1_l, dram_sctag0_data_vld_r0,
   dram_sctag0_rd_ack, dram_sctag0_scb_mecc_err,
   dram_sctag0_scb_secc_err, dram_sctag0_wr_ack,
   dram_sctag1_data_vld_r0, dram_sctag1_rd_ack,
   dram_sctag1_scb_mecc_err, dram_sctag1_scb_secc_err,
   dram_sctag1_wr_ack, ucb_iob_data, ucb_iob_stall, ucb_iob_vld,
   dram_sctag0_chunk_id_r0, dram_sctag0_mecc_err_r2,
   dram_sctag0_rd_req_id_r0, dram_sctag0_secc_err_r2,
   dram_sctag1_chunk_id_r0, dram_sctag1_mecc_err_r2,
   dram_sctag1_rd_req_id_r0, dram_sctag1_secc_err_r2,
   dram_scbuf0_data_r2, dram_scbuf0_ecc_r2, dram_scbuf1_data_r2,
   dram_scbuf1_ecc_r2, dram_local_pt0_opened_bank,
   dram_local_pt1_opened_bank, dram_pt_max_banks_open_valid,
   dram_pt_max_time_valid, dram_pt_ucb_data, dram_clk_tr, dram_so,
   // Inputs
   dram_other_pt_max_banks_open_valid, dram_other_pt_max_time_valid,
   dram_other_pt_ucb_data, dram_other_pt0_opened_bank,
   dram_other_pt1_opened_bank, io_dram0_data_in, io_dram0_data_valid,
   io_dram0_ecc_in, io_dram1_data_in, io_dram1_data_valid,
   io_dram1_ecc_in, iob_ucb_data, iob_ucb_stall, iob_ucb_vld,
   scbuf0_dram_data_mecc_r5, scbuf0_dram_data_vld_r5,
   scbuf0_dram_wr_data_r5, scbuf1_dram_data_mecc_r5,
   scbuf1_dram_data_vld_r5, scbuf1_dram_wr_data_r5, sctag0_dram_addr,
   sctag0_dram_rd_dummy_req, sctag0_dram_rd_req,
   sctag0_dram_rd_req_id, sctag0_dram_wr_req, sctag1_dram_addr,
   sctag1_dram_rd_dummy_req, sctag1_dram_rd_req,
   sctag1_dram_rd_req_id, sctag1_dram_wr_req, clspine_dram_rx_sync,
   clspine_dram_tx_sync, clspine_jbus_rx_sync, clspine_jbus_tx_sync,
   dram_gdbginit_l, clk_dram_jbus_cken, clk_dram_dram_cken,
   clk_dram_cmp_cken, clspine_dram_selfrsh, global_shift_enable,
   dram_si, jbus_gclk, dram_gclk, cmp_gclk, dram_adbginit_l,
   dram_arst_l, jbus_grst_l, dram_grst_l, cmp_grst_l,
   ctu_tst_scanmode, ctu_tst_pre_grst_l, ctu_tst_scan_disable,
   ctu_tst_macrotest, ctu_tst_short_chain
   );

//////////////////////////////
// OUTPUTS
//////////////////////////////
/*UTOOUTPUT*/
// Beginning of automatic outputs (from unused autoinst outputs)
output [14:0]		dram_io_addr0;		// From dramctl0 of dramctl.v
output [14:0]		dram_io_addr1;		// From dramctl1 of dramctl.v
output [2:0]		dram_io_bank0;		// From dramctl0 of dramctl.v
output [2:0]		dram_io_bank1;		// From dramctl1 of dramctl.v
output			dram_io_cas0_l;		// From dramctl0 of dramctl.v
output			dram_io_cas1_l;		// From dramctl1 of dramctl.v
output			dram_io_channel_disabled0;// From dramctl0 of dramctl.v
output			dram_io_channel_disabled1;// From dramctl1 of dramctl.v
output			dram_io_cke0;		// From dramctl0 of dramctl.v
output			dram_io_cke1;		// From dramctl1 of dramctl.v
output			dram_io_clk_enable0;	// From dramctl0 of dramctl.v
output			dram_io_clk_enable1;	// From dramctl1 of dramctl.v
output [3:0]		dram_io_cs0_l;		// From dramctl0 of dramctl.v
output [3:0]		dram_io_cs1_l;		// From dramctl1 of dramctl.v
output [287:0]		dram_io_data0_out;	// From dramctl0 of dramctl.v
output [287:0]		dram_io_data1_out;	// From dramctl1 of dramctl.v
output			dram_io_drive_data0;	// From dramctl0 of dramctl.v
output			dram_io_drive_data1;	// From dramctl1 of dramctl.v
output			dram_io_drive_enable0;	// From dramctl0 of dramctl.v
output			dram_io_drive_enable1;	// From dramctl1 of dramctl.v
output 			dram_io_pad_clk_inv0;	// From dramctl0 of dramctl.v
output 			dram_io_pad_clk_inv1;	// From dramctl1 of dramctl.v
output			dram_io_pad_enable0;	// From dramctl0 of dramctl.v
output			dram_io_pad_enable1;	// From dramctl1 of dramctl.v
output [4:0]		dram_io_ptr_clk_inv0;	// From dramctl0 of dramctl.v
output [4:0]		dram_io_ptr_clk_inv1;	// From dramctl1 of dramctl.v
output			dram_io_ras0_l;		// From dramctl0 of dramctl.v
output			dram_io_ras1_l;		// From dramctl1 of dramctl.v
output			dram_io_write_en0_l;	// From dramctl0 of dramctl.v
output			dram_io_write_en1_l;	// From dramctl1 of dramctl.v
output			dram_sctag0_data_vld_r0;// From dramctl0 of dramctl.v
output			dram_sctag0_rd_ack;	// From dramctl0 of dramctl.v
output			dram_sctag0_scb_mecc_err;// From dramctl0 of dramctl.v
output			dram_sctag0_scb_secc_err;// From dramctl0 of dramctl.v
output			dram_sctag0_wr_ack;	// From dramctl0 of dramctl.v
output			dram_sctag1_data_vld_r0;// From dramctl1 of dramctl.v
output			dram_sctag1_rd_ack;	// From dramctl1 of dramctl.v
output			dram_sctag1_scb_mecc_err;// From dramctl1 of dramctl.v
output			dram_sctag1_scb_secc_err;// From dramctl1 of dramctl.v
output			dram_sctag1_wr_ack;	// From dramctl1 of dramctl.v
output [3:0]		ucb_iob_data;		// From dram_ucb of dram_ucb.v
output			ucb_iob_stall;		// From dram_ucb of dram_ucb.v
output			ucb_iob_vld;		// From dram_ucb of dram_ucb.v
output [1:0]		dram_sctag0_chunk_id_r0;// From dramctl0 of dramctl.v
output			dram_sctag0_mecc_err_r2;// From dramctl0 of dramctl.v
output [2:0]		dram_sctag0_rd_req_id_r0;// From dramctl0 of dramctl.v
output			dram_sctag0_secc_err_r2;// From dramctl0 of dramctl.v
output [1:0]		dram_sctag1_chunk_id_r0;// From dramctl1 of dramctl.v
output			dram_sctag1_mecc_err_r2;// From dramctl1 of dramctl.v
output [2:0]		dram_sctag1_rd_req_id_r0;// From dramctl1 of dramctl.v
output			dram_sctag1_secc_err_r2;// From dramctl1 of dramctl.v
output [127:0]		dram_scbuf0_data_r2;	// From dramctl0 of dramctl.v
output [27:0]		dram_scbuf0_ecc_r2;	// From dramctl0 of dramctl.v
output [127:0]		dram_scbuf1_data_r2;	// From dramctl1 of dramctl.v
output [27:0]		dram_scbuf1_ecc_r2;	// From dramctl1 of dramctl.v
output			dram_local_pt0_opened_bank;// From dramctl0 of dramctl.v
output			dram_local_pt1_opened_bank;// From dramctl1 of dramctl.v
output          	dram_pt_max_banks_open_valid;
output          	dram_pt_max_time_valid;
output [16:0]   	dram_pt_ucb_data;

// End of automatics

//////////////////////////////
// INPUTS
//////////////////////////////
/*UTOINPUT*/
// Beginning of automatic inputs (from unused autoinst inputs)
input          		dram_other_pt_max_banks_open_valid;
input          		dram_other_pt_max_time_valid;
input [16:0]   		dram_other_pt_ucb_data;
input			dram_other_pt0_opened_bank;// To dram_common_ctl of dram_common_ctl.v
input			dram_other_pt1_opened_bank;// To dram_common_ctl of dram_common_ctl.v
input [255:0]		io_dram0_data_in;	// To dramctl0 of dramctl.v
input			io_dram0_data_valid;	// To dramctl0 of dramctl.v
input [31:0]		io_dram0_ecc_in;	// To dramctl0 of dramctl.v
input [255:0]		io_dram1_data_in;	// To dramctl1 of dramctl.v
input			io_dram1_data_valid;	// To dramctl1 of dramctl.v
input [31:0]		io_dram1_ecc_in;	// To dramctl1 of dramctl.v
input [3:0]		iob_ucb_data;		// To dram_ucb of dram_ucb.v
input			iob_ucb_stall;		// To dram_ucb of dram_ucb.v
input			iob_ucb_vld;		// To dram_ucb of dram_ucb.v
input			scbuf0_dram_data_mecc_r5;// To dramctl0 of dramctl.v
input			scbuf0_dram_data_vld_r5;// To dramctl0 of dramctl.v
input [63:0]		scbuf0_dram_wr_data_r5;	// To dramctl0 of dramctl.v
input			scbuf1_dram_data_mecc_r5;// To dramctl1 of dramctl.v
input			scbuf1_dram_data_vld_r5;// To dramctl1 of dramctl.v
input [63:0]		scbuf1_dram_wr_data_r5;	// To dramctl1 of dramctl.v
input [39:5]		sctag0_dram_addr;	// To dramctl0 of dramctl.v
input			sctag0_dram_rd_dummy_req;// To dramctl0 of dramctl.v
input			sctag0_dram_rd_req;	// To dramctl0 of dramctl.v
input [2:0]		sctag0_dram_rd_req_id;	// To dramctl0 of dramctl.v
input			sctag0_dram_wr_req;	// To dramctl0 of dramctl.v
input [39:5]		sctag1_dram_addr;	// To dramctl1 of dramctl.v
input			sctag1_dram_rd_dummy_req;// To dramctl1 of dramctl.v
input			sctag1_dram_rd_req;	// To dramctl1 of dramctl.v
input [2:0]		sctag1_dram_rd_req_id;	// To dramctl1 of dramctl.v
input			sctag1_dram_wr_req;	// To dramctl1 of dramctl.v
// End of automatics

//////////////////////////////
//ddr test/clk signals
//////////////////////////////
input			clspine_dram_rx_sync;	// To dramctl0 of dramctl.v, ...
input			clspine_dram_tx_sync;	// To dramctl0 of dramctl.v, ...
input			clspine_jbus_rx_sync;	// To dramctl0 of dramctl.v, ...
input			clspine_jbus_tx_sync;	// To dramctl0 of dramctl.v, ...
input			dram_gdbginit_l;	// Debug init for repeatability @jubs freq
input           	clk_dram_jbus_cken;     // jbus clock enable
input           	clk_dram_dram_cken; 	// ddr clock enable
input           	clk_dram_cmp_cken;      // cmp clock enable
input           	clspine_dram_selfrsh;   // signal from clk to put in self refresh @jbus freq
input           	global_shift_enable;    // scan shift enable signal
output          	dram_clk_tr;             // debug trigger @ jbus freq

input			dram_si;
output			dram_so;

input           	jbus_gclk;              // jbus clock
input           	dram_gclk;              // ddr clock
input           	cmp_gclk;               // cmp clock

input			dram_adbginit_l;	// active low async reset of dbginit_l
input			dram_arst_l;		// active low async reset of rst_l
input           	jbus_grst_l;            // active low reset signal
input           	dram_grst_l;            // active low reset signal
input           	cmp_grst_l;             // active low reset signal

input			ctu_tst_scanmode;
input			ctu_tst_pre_grst_l;
input			ctu_tst_scan_disable;
input			ctu_tst_macrotest;
input			ctu_tst_short_chain;

   // ---- DDR-PHY-side ports: tied off ----
   assign dram_io_addr0                = 15'b0;
   assign dram_io_addr1                = 15'b0;
   assign dram_io_bank0                = 3'b0;
   assign dram_io_bank1                = 3'b0;
   assign dram_io_cas0_l               = 1'b1;
   assign dram_io_cas1_l               = 1'b1;
   assign dram_io_channel_disabled0    = 1'b0;
   assign dram_io_channel_disabled1    = 1'b0;
   assign dram_io_cke0 = 1'b1;
   assign dram_io_cke1 = 1'b1;
   assign dram_io_clk_enable0 = 1'b1;
   assign dram_io_clk_enable1 = 1'b1;
   assign dram_io_cs0_l                = 4'hF;
   assign dram_io_cs1_l                = 4'hF;
   assign dram_io_data0_out            = 288'b0;
   assign dram_io_data1_out            = 288'b0;
   assign dram_io_drive_data0          = 1'b0;
   assign dram_io_drive_data1          = 1'b0;
   assign dram_io_drive_enable0        = 1'b0;
   assign dram_io_drive_enable1        = 1'b0;
   assign dram_io_pad_clk_inv0         = 1'b0;
   assign dram_io_pad_clk_inv1         = 1'b0;
   assign dram_io_pad_enable0 = 1'b1;
   assign dram_io_pad_enable1 = 1'b1;
   assign dram_io_ptr_clk_inv0         = 5'b0;
   assign dram_io_ptr_clk_inv1         = 5'b0;
   assign dram_io_ras0_l               = 1'b1;
   assign dram_io_ras1_l               = 1'b1;
   assign dram_io_write_en0_l          = 1'b1;
   assign dram_io_write_en1_l          = 1'b1;
   assign ucb_iob_data                 = 4'b0;
   assign ucb_iob_stall                = 1'b0;
   assign ucb_iob_vld                  = 1'b0;
   assign dram_local_pt0_opened_bank   = 1'b0;
   assign dram_local_pt1_opened_bank   = 1'b0;
   assign dram_pt_max_banks_open_valid = 1'b0;
   assign dram_pt_max_time_valid       = 1'b0;
   assign dram_pt_ucb_data             = 17'b0;
   assign dram_clk_tr                  = 1'b0;
   assign dram_so                      = 1'b0;

   // R14: the line model implements no DRAM scrub engine, so these four
   // legacy dramctl scrub-status outputs must read as "no scrub error".
   // Left undriven they float Z -> X in the sctag fb_uerr_pend /
   // fb_cerr_pend flops at reset release, and the first EE-gated victim
   // fill turns the stale X into a spurious UE bit on the CPX error
   // field (fbctl_dis_uerr_c3 -> uerr_ack -> rtn_err_field_c8[1]),
   // which the core's unqualified ce_rep_i2/ue_rep_i2 logic then
   // propagates into the trap ttype/PC selection and wedges the chip.
   // (oracle probe chain probe_x/probe_pend: fup=x/fcp=x from
   // dsm=z/dss=z at t=4561500; verified fix reaches the CE trap at
   // tt 0x63 with zero L2_DATA_ERR.)
   assign dram_sctag0_scb_mecc_err     = 1'b0;
   assign dram_sctag0_scb_secc_err     = 1'b0;
   assign dram_sctag1_scb_mecc_err     = 1'b0;
   assign dram_sctag1_scb_secc_err     = 1'b0;
   wire l2mem_ch0_addr_err, l2mem_ch0_proto_err, l2mem_ch0_wr_err;
   wire l2mem_ch1_addr_err, l2mem_ch1_proto_err, l2mem_ch1_wr_err;

   // ---------------- channel 0: export boundary / SRAM model ----------
   wire [39:0] m0_awaddr;
   wire [7:0]  m0_awlen;
   wire [2:0]  m0_awsize;
   wire [1:0]  m0_awburst;
   wire        m0_awvalid;
   wire        m0_awready;
   wire [127:0] m0_wdata;
   wire [15:0] m0_wstrb;
   wire [27:0] m0_wuser;
   wire        m0_wlast;
   wire        m0_wvalid;
   wire        m0_wready;
   wire [3:0]  m0_bid;
   wire [1:0]  m0_bresp;
   wire        m0_bvalid;
   wire        m0_bready;
   wire [3:0]  m0_arid;
   wire [39:0] m0_araddr;
   wire [7:0]  m0_arlen;
   wire [2:0]  m0_arsize;
   wire [1:0]  m0_arburst;
   wire        m0_arvalid;
   wire        m0_arready;
   wire [3:0]  m0_rid;
   wire [127:0] m0_rdata;
   wire [27:0] m0_ruser;
   wire [1:0]  m0_rresp;
   wire        m0_rlast;
   wire        m0_rvalid;
   wire        m0_rready;

   wire [39:0] m1_awaddr;
   wire [7:0]  m1_awlen;
   wire [2:0]  m1_awsize;
   wire [1:0]  m1_awburst;
   wire        m1_awvalid;
   wire        m1_awready;
   wire [127:0] m1_wdata;
   wire [15:0] m1_wstrb;
   wire [27:0] m1_wuser;
   wire        m1_wlast;
   wire        m1_wvalid;
   wire        m1_wready;
   wire [3:0]  m1_bid;
   wire [1:0]  m1_bresp;
   wire        m1_bvalid;
   wire        m1_bready;
   wire [3:0]  m1_arid;
   wire [39:0] m1_araddr;
   wire [7:0]  m1_arlen;
   wire [2:0]  m1_arsize;
   wire [1:0]  m1_arburst;
   wire        m1_arvalid;
   wire        m1_arready;
   wire [3:0]  m1_rid;
   wire [127:0] m1_rdata;
   wire [27:0] m1_ruser;
   wire [1:0]  m1_rresp;
   wire        m1_rlast;
   wire        m1_rvalid;
   wire        m1_rready;

   wire        l2mem_ch0_wr_fatal, l2mem_ch0_wr_retry_event;
   wire        l2mem_ch1_wr_fatal, l2mem_ch1_wr_retry_event;
   wire [3:0]  m0_awid, m1_awid;

   t1_axi_mem aximem (
      .clk                      (cmp_gclk),
      .rst_l                    (cmp_grst_l),

      // channel 0 sctag-facing
      .sctag0_dram_addr         (sctag0_dram_addr[39:5]),
      .sctag0_dram_rd_req       (sctag0_dram_rd_req),
      .sctag0_dram_rd_req_id    (sctag0_dram_rd_req_id[2:0]),
      .sctag0_dram_rd_dummy_req (sctag0_dram_rd_dummy_req),
      .sctag0_dram_wr_req       (sctag0_dram_wr_req),
      .scbuf0_dram_data_vld_r5  (scbuf0_dram_data_vld_r5),
      .scbuf0_dram_wr_data_r5   (scbuf0_dram_wr_data_r5[63:0]),
      .dram_sctag0_rd_ack       (dram_sctag0_rd_ack),
      .dram_sctag0_wr_ack       (dram_sctag0_wr_ack),
      .dram_sctag0_data_vld_r0  (dram_sctag0_data_vld_r0),
      .dram_sctag0_chunk_id_r0  (dram_sctag0_chunk_id_r0[1:0]),
      .dram_sctag0_rd_req_id_r0 (dram_sctag0_rd_req_id_r0[2:0]),
      .dram_scbuf0_data_r2      (dram_scbuf0_data_r2[127:0]),
      .dram_scbuf0_ecc_r2       (dram_scbuf0_ecc_r2[27:0]),
      .dram_sctag0_mecc_err_r2  (dram_sctag0_mecc_err_r2),
      .dram_sctag0_secc_err_r2  (dram_sctag0_secc_err_r2),

      // channel 0 exported AXI4 master
      .m0_awid                  (m0_awid),
      .m0_awaddr                (m0_awaddr),
      .m0_awlen                 (m0_awlen),
      .m0_awsize                (m0_awsize),
      .m0_awburst               (m0_awburst),
      .m0_awvalid               (m0_awvalid),
      .m0_awready               (m0_awready),
      .m0_wdata                 (m0_wdata),
      .m0_wstrb                 (m0_wstrb),
      .m0_wuser                 (m0_wuser),
      .m0_wlast                 (m0_wlast),
      .m0_wvalid                (m0_wvalid),
      .m0_wready                (m0_wready),
      .m0_bid                   (m0_bid),
      .m0_bresp                 (m0_bresp),
      .m0_bvalid                (m0_bvalid),
      .m0_bready                (m0_bready),
      .m0_arid                  (m0_arid),
      .m0_araddr                (m0_araddr),
      .m0_arlen                 (m0_arlen),
      .m0_arsize                (m0_arsize),
      .m0_arburst               (m0_arburst),
      .m0_arvalid               (m0_arvalid),
      .m0_arready               (m0_arready),
      .m0_rid                   (m0_rid),
      .m0_rdata                 (m0_rdata),
      .m0_ruser                 (m0_ruser),
      .m0_rresp                 (m0_rresp),
      .m0_rlast                 (m0_rlast),
      .m0_rvalid                (m0_rvalid),
      .m0_rready                (m0_rready),
      .m0_wr_fatal              (l2mem_ch0_wr_fatal),
      .m0_wr_retry_event        (l2mem_ch0_wr_retry_event),
      .m0_addr_err              (l2mem_ch0_addr_err),
      .m0_proto_err             (l2mem_ch0_proto_err),
      .m0_wr_err                (l2mem_ch0_wr_err),

      // channel 1 sctag-facing
      .sctag1_dram_addr         (sctag1_dram_addr[39:5]),
      .sctag1_dram_rd_req       (sctag1_dram_rd_req),
      .sctag1_dram_rd_req_id    (sctag1_dram_rd_req_id[2:0]),
      .sctag1_dram_rd_dummy_req (sctag1_dram_rd_dummy_req),
      .sctag1_dram_wr_req       (sctag1_dram_wr_req),
      .scbuf1_dram_data_vld_r5  (scbuf1_dram_data_vld_r5),
      .scbuf1_dram_wr_data_r5   (scbuf1_dram_wr_data_r5[63:0]),
      .dram_sctag1_rd_ack       (dram_sctag1_rd_ack),
      .dram_sctag1_wr_ack       (dram_sctag1_wr_ack),
      .dram_sctag1_data_vld_r0  (dram_sctag1_data_vld_r0),
      .dram_sctag1_chunk_id_r0  (dram_sctag1_chunk_id_r0[1:0]),
      .dram_sctag1_rd_req_id_r0 (dram_sctag1_rd_req_id_r0[2:0]),
      .dram_scbuf1_data_r2      (dram_scbuf1_data_r2[127:0]),
      .dram_scbuf1_ecc_r2       (dram_scbuf1_ecc_r2[27:0]),
      .dram_sctag1_mecc_err_r2  (dram_sctag1_mecc_err_r2),
      .dram_sctag1_secc_err_r2  (dram_sctag1_secc_err_r2),

      // channel 1 exported AXI4 master
      .m1_awid                  (m1_awid),
      .m1_awaddr                (m1_awaddr),
      .m1_awlen                 (m1_awlen),
      .m1_awsize                (m1_awsize),
      .m1_awburst               (m1_awburst),
      .m1_awvalid               (m1_awvalid),
      .m1_awready               (m1_awready),
      .m1_wdata                 (m1_wdata),
      .m1_wstrb                 (m1_wstrb),
      .m1_wuser                 (m1_wuser),
      .m1_wlast                 (m1_wlast),
      .m1_wvalid                (m1_wvalid),
      .m1_wready                (m1_wready),
      .m1_bid                   (m1_bid),
      .m1_bresp                 (m1_bresp),
      .m1_bvalid                (m1_bvalid),
      .m1_bready                (m1_bready),
      .m1_arid                  (m1_arid),
      .m1_araddr                (m1_araddr),
      .m1_arlen                 (m1_arlen),
      .m1_arsize                (m1_arsize),
      .m1_arburst               (m1_arburst),
      .m1_arvalid               (m1_arvalid),
      .m1_arready               (m1_arready),
      .m1_rid                   (m1_rid),
      .m1_rdata                 (m1_rdata),
      .m1_ruser                 (m1_ruser),
      .m1_rresp                 (m1_rresp),
      .m1_rlast                 (m1_rlast),
      .m1_rvalid                (m1_rvalid),
      .m1_rready                (m1_rready),
      .m1_wr_fatal              (l2mem_ch1_wr_fatal),
      .m1_wr_retry_event        (l2mem_ch1_wr_retry_event),
      .m1_addr_err              (l2mem_ch1_addr_err),
      .m1_proto_err             (l2mem_ch1_proto_err),
      .m1_wr_err                (l2mem_ch1_wr_err)
   );

   // The two AXI SRAM models stay at dram level with their load-bearing
   // instance names (bench XMR back-door access: dramNN.l2mem_chN).
   // SPARSE_AXI_MEM (round-63 OS platform): substitute the page-granular
   // sparse memory (axi_sram_sparse, 65536 x 4KiB pages = 256 MiB guest
   // capacity per channel, host cost proportional to the page working
   // set).  Instance names, ports and backdoor task names are identical,
   // so every bench XMR is unaffected.  Default remains the small
   // deterministic 2 MiB line pool - diagnostics stay on the memory they
   // were characterized on.
`ifdef SPARSE_AXI_MEM
   axi_sram_sparse #(.POOLPAGES(65536), .NSETS(32768), .NSETBITS(15)) l2mem_ch0 (
`else
   axi_sram_model l2mem_ch0 (
`endif
      .clk             (cmp_gclk),
      .rst_l           (cmp_grst_l),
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

`ifdef SPARSE_AXI_MEM
   axi_sram_sparse #(.POOLPAGES(65536), .NSETS(32768), .NSETBITS(15)) l2mem_ch1 (
`else
   axi_sram_model l2mem_ch1 (
`endif
      .clk             (cmp_gclk),
      .rst_l           (cmp_grst_l),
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
`endif
