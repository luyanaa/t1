`ifdef RTL_L2MEM_DRAM

// ---------------------------------------------------------------------
// dram_l2mem_ch - one L2 memory channel: 32B-granular request in, four
// 16B fill beats out.  Backed by a 4 MB (PA[22:5]) 128-bit array.
//
// Read:  rd_req (level) + pa[34:0]=PA[39:5] + rd_req_id
//        -> rd_ack (1 clk) -> 4 beats: data_vld_r0 with chunk_id 0..3
//        -> data_r2/ecc_r2 valid two clocks after data_vld_r0 (matches
//           the r0 -> r1 -> r2 staging sctag does for the fill buffer).
// Write: wr_req (level) + 64b beats on wr_data with wr_data_vld
//        -> wr_ack when the beat stream ends.
// ---------------------------------------------------------------------
module dram_l2mem_ch (
   input         clk,
   input         rst_l,
   input  [34:0] pa,              // PA[39:5] (32B granular)
   input         rd_req,
   input  [2:0]  rd_req_id,
   input         rd_dummy_req,
   input         wr_req,
   input         wr_data_vld,
   input  [63:0] wr_data,
   output        rd_ack,
   output        wr_ack,
   output        data_vld_r0,
   output [1:0]  chunk_id_r0,
   output [2:0]  rd_req_id_r0,
   output [127:0] data_r2,
   output [27:0]  ecc_r2,
   output         mecc_err_r2,
   output         secc_err_r2
);

   // 128K x 128b = 4 MB window, indexed by PA[22:5] (32B chunks)
   reg [127:0] mem [0:65535];

   integer i;
   initial begin
      for (i = 0; i < 65536; i = i + 1) mem[i] = 128'b0;
   end

   reg [2:0]  rstate;        // 0 idle, 1 ack, 2..5 beats 0..3
   reg [16:0] rbase;         // PA[22:5] of the request
   reg [2:0]  rid_q;
   reg        wr_busy;
   reg [16:0] wbase;
   reg [2:0]  wbeat;
   reg [3:0]  wto;

   reg [127:0] dp1, dp2;
   reg         ack_r, wack_r;

   wire [16:0] rq_base  = pa[17:0];         // PA[22:5]
   wire [2:0]  beat     = rstate - 3'd2;
   wire [16:0] beat_idx = rbase + {15'b0, beat[1:0]};
   wire [16:0] widx     = wbase + {15'b0, wbeat[2:1]};
   wire [127:0] beat_data = mem[beat_idx];

   assign rd_ack        = ack_r;
   assign wr_ack        = wack_r;
   assign data_vld_r0   = (rstate >= 3'd2) && (rstate <= 3'd5);
   assign chunk_id_r0   = beat[1:0];
   assign rd_req_id_r0  = rid_q;
   assign data_r2       = dp2;
   assign ecc_r2        = 28'b0;
   assign mecc_err_r2   = 1'b0;
   assign secc_err_r2   = 1'b0;

   // Power-up state: dram_gclk only starts after cmp_grst_l may already be
   // released, so a purely synchronous reset would leave rstate X forever.
   initial begin
      rstate = 3'd0; rbase = 17'b0; rid_q = 3'b0;
      wr_busy = 1'b0; wbase = 17'b0; wbeat = 3'b0; wto = 4'b0;
      ack_r = 1'b0; wack_r = 1'b0;
      dp1 = 128'b0; dp2 = 128'b0;
   end

   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         rstate <= 3'd0; rbase <= 17'b0; rid_q <= 3'b0;
         wr_busy <= 1'b0; wbase <= 17'b0; wbeat <= 3'b0; wto <= 4'b0;
         ack_r <= 1'b0; wack_r <= 1'b0;
         dp1 <= 128'b0; dp2 <= 128'b0;
      end else begin
         ack_r <= 1'b0;
         wack_r <= 1'b0;

         // ---- read side ----------------------------------------------
         if (rstate == 3'd0) begin
            if (rd_req) begin
               rbase <= rq_base;
               rid_q <= rd_req_id;
               rstate <= 3'd1;
            end
         end else if (rstate == 3'd1) begin
            ack_r <= 1'b1;
            rstate <= 3'd2;
         end else if (rstate == 3'd5) begin
            rstate <= 3'd0;
         end else begin
            rstate <= rstate + 3'd1;
         end

         // fill-data pipeline: r0 beat at T, data_r2 at T+2
         dp1 <= beat_data;
         dp2 <= dp1;

         // ---- write side ---------------------------------------------
         if (!wr_busy) begin
            if (wr_data_vld) begin
               wr_busy <= 1'b1;
               wbase   <= rq_base;
               wbeat   <= 3'b1;
               wto     <= 4'b0;
               mem[rq_base] <= {mem[rq_base][127:64], wr_data};
            end
         end else if (wr_data_vld) begin
            wbeat <= wbeat + 3'b1;
            wto   <= 4'b0;
            // beat b (8B) fills half (b%2) of the 16B line (b/2)
            if (wbeat[0])
               mem[widx] <= {wr_data, mem[widx][63:0]};
            else
               mem[widx] <= {mem[widx][127:64], wr_data};
         end else begin
            wack_r  <= 1'b1;
            wr_busy <= 1'b0;
         end

         if (!wr_busy && wr_req) begin
            wto <= wto + 4'b1;
            if (wto == 4'hf) begin
               wack_r <= 1'b1;   // no data ever arrived: release the store
               wto    <= 4'b0;
            end
         end
      end
   end
endmodule

// =====================================================================
// dram_l2mem.v - L2 memory-port stub for the FPGA/iverilog port.
//
// The real `dram` block ends in DDR2 pads plus an analog data-capture
// macro; neither exists on FPGA, and in the port build `io_dram*_data_valid`
// has no driver at all, which poisons every L2 fill (dram_dp.v:446).
//
// This replacement keeps the SAME module name and the SAME port list, so
// iop.v needs no edit, drops the whole DDR PHY, and answers the L2 memory
// port (sctag <-> scbuf handshake) from a flat word array with fixed
// latency.  That handshake is the natural Wishbone/AXI4 attach point:
// swapping `dram_l2mem_ch` for a bus master is the only change needed to
// reach real memory later.
// =====================================================================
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

   dram_l2mem_ch l2mem_ch0 (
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
      .secc_err_r2      (dram_sctag0_secc_err_r2)
   );

   dram_l2mem_ch l2mem_ch1 (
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
      .secc_err_r2      (dram_sctag1_secc_err_r2)
   );
endmodule
`endif
