// =====================================================================
// port/rtl/dram_axi.v - AXI memory-backed replacement for dram_l2mem's
// module dram (RTL_AXI_DRAM build).
//
// Same port list and DDR-PHY tie-offs as design/sys/iop/dram/rtl/dram_l2mem.v.
// Each L2 channel is:
//   sctag/scbuf <-> t1_l2mem_axi_ch <-> t1_axi_line_master <-> axi_sram_model
// The model instance names l2mem_ch0/l2mem_ch1 are load-bearing: the bench
// (dram_be_adapter / cmp_top_env) reaches their back-door tasks by XMR.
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

   // ---------------- channel 0: adapter / line master / model ----------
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

   wire [3:0]   c0_awid;
   wire [39:0]  c0_awaddr;
   wire [7:0]   c0_awlen;
   wire [2:0]   c0_awsize;
   wire [1:0]   c0_awburst;
   wire         c0_awvalid;
   wire         c0_awready;
   wire [127:0] c0_wdata;
   wire [15:0]  c0_wstrb;
   wire [27:0]  c0_wuser;
   wire         c0_wlast;
   wire         c0_wvalid;
   wire         c0_wready;
   wire [3:0]   c0_bid;
   wire [1:0]   c0_bresp;
   wire         c0_bvalid;
   wire         c0_bready;
   wire [3:0]   c0_arid;
   wire [39:0]  c0_araddr;
   wire [7:0]   c0_arlen;
   wire [2:0]   c0_arsize;
   wire [1:0]   c0_arburst;
   wire         c0_arvalid;
   wire         c0_arready;
   wire [3:0]   c0_rid;
   wire [127:0] c0_rdata;
   wire [27:0]  c0_ruser;
   wire [1:0]   c0_rresp;
   wire         c0_rlast;
   wire         c0_rvalid;
   wire         c0_rready;

   t1_l2mem_axi_ch l2mem_ad0 (
      .clk              (cmp_gclk),
      .rst_l            (cmp_grst_l),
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
      .ecc_r2           (dram_scbuf0_ecc_r2[27:0]),
      .mecc_err_r2      (dram_sctag0_mecc_err_r2),
      .secc_err_r2      (dram_sctag0_secc_err_r2),
      .addr_err         (l2mem_ch0_addr_err),
      .proto_err        (l2mem_ch0_proto_err),
      .wr_err           (l2mem_ch0_wr_err),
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
      .lm_wr_done_err   (c0_lm_wr_done_err)
   );

   t1_axi_line_master l2mem_lm0 (
      .clk             (cmp_gclk),
      .rst_l           (cmp_grst_l),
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
      .awid            (c0_awid),
      .awaddr          (c0_awaddr),
      .awlen           (c0_awlen),
      .awsize          (c0_awsize),
      .awburst         (c0_awburst),
      .awvalid         (c0_awvalid),
      .awready         (c0_awready),
      .wdata           (c0_wdata),
      .wstrb           (c0_wstrb),
      .wuser           (c0_wuser),
      .wlast           (c0_wlast),
      .wvalid          (c0_wvalid),
      .wready          (c0_wready),
      .bid             (c0_bid),
      .bresp           (c0_bresp),
      .bvalid          (c0_bvalid),
      .bready          (c0_bready),
      .arid            (c0_arid),
      .araddr          (c0_araddr),
      .arlen           (c0_arlen),
      .arsize          (c0_arsize),
      .arburst         (c0_arburst),
      .arvalid         (c0_arvalid),
      .arready         (c0_arready),
      .rid             (c0_rid),
      .rdata           (c0_rdata),
      .ruser           (c0_ruser),
      .rresp           (c0_rresp),
      .rlast           (c0_rlast),
      .rvalid          (c0_rvalid),
      .rready          (c0_rready)
   );

   axi_sram_model l2mem_ch0 (
      .clk             (cmp_gclk),
      .rst_l           (cmp_grst_l),
      .awid            (c0_awid),
      .awaddr          (c0_awaddr),
      .awlen           (c0_awlen),
      .awsize          (c0_awsize),
      .awburst         (c0_awburst),
      .awvalid         (c0_awvalid),
      .awready         (c0_awready),
      .wdata           (c0_wdata),
      .wstrb           (c0_wstrb),
      .wuser           (c0_wuser),
      .wlast           (c0_wlast),
      .wvalid          (c0_wvalid),
      .wready          (c0_wready),
      .bid             (c0_bid),
      .bresp           (c0_bresp),
      .bvalid          (c0_bvalid),
      .bready          (c0_bready),
      .arid            (c0_arid),
      .araddr          (c0_araddr),
      .arlen           (c0_arlen),
      .arsize          (c0_arsize),
      .arburst         (c0_arburst),
      .arvalid         (c0_arvalid),
      .arready         (c0_arready),
      .rid             (c0_rid),
      .rdata           (c0_rdata),
      .ruser           (c0_ruser),
      .rresp           (c0_rresp),
      .rlast           (c0_rlast),
      .rvalid          (c0_rvalid),
      .rready          (c0_rready)
   );

   // ---------------- channel 1: adapter / line master / model ----------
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

   wire [3:0]   c1_awid;
   wire [39:0]  c1_awaddr;
   wire [7:0]   c1_awlen;
   wire [2:0]   c1_awsize;
   wire [1:0]   c1_awburst;
   wire         c1_awvalid;
   wire         c1_awready;
   wire [127:0] c1_wdata;
   wire [15:0]  c1_wstrb;
   wire [27:0]  c1_wuser;
   wire         c1_wlast;
   wire         c1_wvalid;
   wire         c1_wready;
   wire [3:0]   c1_bid;
   wire [1:0]   c1_bresp;
   wire         c1_bvalid;
   wire         c1_bready;
   wire [3:0]   c1_arid;
   wire [39:0]  c1_araddr;
   wire [7:0]   c1_arlen;
   wire [2:0]   c1_arsize;
   wire [1:0]   c1_arburst;
   wire         c1_arvalid;
   wire         c1_arready;
   wire [3:0]   c1_rid;
   wire [127:0] c1_rdata;
   wire [27:0]  c1_ruser;
   wire [1:0]   c1_rresp;
   wire         c1_rlast;
   wire         c1_rvalid;
   wire         c1_rready;

   t1_l2mem_axi_ch l2mem_ad1 (
      .clk              (cmp_gclk),
      .rst_l            (cmp_grst_l),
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
      .addr_err         (l2mem_ch1_addr_err),
      .proto_err        (l2mem_ch1_proto_err),
      .wr_err           (l2mem_ch1_wr_err),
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
      .lm_wr_done_err   (c1_lm_wr_done_err)
   );

   t1_axi_line_master l2mem_lm1 (
      .clk             (cmp_gclk),
      .rst_l           (cmp_grst_l),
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
      .awid            (c1_awid),
      .awaddr          (c1_awaddr),
      .awlen           (c1_awlen),
      .awsize          (c1_awsize),
      .awburst         (c1_awburst),
      .awvalid         (c1_awvalid),
      .awready         (c1_awready),
      .wdata           (c1_wdata),
      .wstrb           (c1_wstrb),
      .wuser           (c1_wuser),
      .wlast           (c1_wlast),
      .wvalid          (c1_wvalid),
      .wready          (c1_wready),
      .bid             (c1_bid),
      .bresp           (c1_bresp),
      .bvalid          (c1_bvalid),
      .bready          (c1_bready),
      .arid            (c1_arid),
      .araddr          (c1_araddr),
      .arlen           (c1_arlen),
      .arsize          (c1_arsize),
      .arburst         (c1_arburst),
      .arvalid         (c1_arvalid),
      .arready         (c1_arready),
      .rid             (c1_rid),
      .rdata           (c1_rdata),
      .ruser           (c1_ruser),
      .rresp           (c1_rresp),
      .rlast           (c1_rlast),
      .rvalid          (c1_rvalid),
      .rready          (c1_rready)
   );

   axi_sram_model l2mem_ch1 (
      .clk             (cmp_gclk),
      .rst_l           (cmp_grst_l),
      .awid            (c1_awid),
      .awaddr          (c1_awaddr),
      .awlen           (c1_awlen),
      .awsize          (c1_awsize),
      .awburst         (c1_awburst),
      .awvalid         (c1_awvalid),
      .awready         (c1_awready),
      .wdata           (c1_wdata),
      .wstrb           (c1_wstrb),
      .wuser           (c1_wuser),
      .wlast           (c1_wlast),
      .wvalid          (c1_wvalid),
      .wready          (c1_wready),
      .bid             (c1_bid),
      .bresp           (c1_bresp),
      .bvalid          (c1_bvalid),
      .bready          (c1_bready),
      .arid            (c1_arid),
      .araddr          (c1_araddr),
      .arlen           (c1_arlen),
      .arsize          (c1_arsize),
      .arburst         (c1_arburst),
      .arvalid         (c1_arvalid),
      .arready         (c1_arready),
      .rid             (c1_rid),
      .rdata           (c1_rdata),
      .ruser           (c1_ruser),
      .rresp           (c1_rresp),
      .rlast           (c1_rlast),
      .rvalid          (c1_rvalid),
      .rready          (c1_rready)
   );

endmodule
`endif
