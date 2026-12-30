`include "t1_l2_geometry.vh"
// ========== Copyright Header Begin ==========================================
//
// OpenSPARC T1 Processor File: t1mem_l2d_core_fpga.v
// Copyright (c) 2006 Sun Microsystems, Inc.  All Rights Reserved.
// DO NOT ALTER OR REMOVE COPYRIGHT NOTICES.
//
// The above named program is free software; you can redistribute it and/or
// modify it under the terms of the GNU General Public
// License version 2 as published by the Free Software Foundation.
//
// The above named program is distributed in the hope that it will be
// useful, but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
// General Public License for more details.
//
// You should have received a copy of the GNU General Public
// License along with this work; if not, write to the Free Software
// Foundation, Inc., 51 Franklin St, Fifth Floor, Boston, MA 02110-1301, USA.
//
// ========== Copyright Header End ============================================
////////////////////////////////////////////////////////////////////////
// FPGA inference model for the L2 data array stack (two 1024 x 2-way x
// 156b bw_r_l2d_32k instances plus the redundancy polarity inverters).
//
// Round 29 (TODO 7.3): alternative implementation of the t1mem_l2d_core
// interface (including the bw_r_l2d_32k / bw_r_l2d_rep_bot /
// bw_r_l2d_rep_top submodule hierarchy the unit bench probes), written
// for FPGA memory-primitive inference.
//
// *** NEVER compile this file together with
// *** design/sys/iop/srams/rtl/t1mem_l2d_core.v - same module names,
// *** alternative implementation.  Simulation regression uses the
// *** behavioral core; FPGA synthesis flists substitute this file.
//
// Cycle-visible contract reproduced exactly (see
// port/tb/t1mem/COLLISION_TRUTH.md and port/SRAM_SEMANTICS_MAP.md):
//   - all controls (wr_en, set, way_sel, word_en, col_offset) capture at
//     posedge rclk through the sehold recirculation mux; decc_in_d1 is
//     captured unconditionally every posedge; mem_0 uses way_sel[9:8],
//     mem_1 uses way_sel[11:10], lower bits ignored;
//   - an active read cycle drives decc_out all-X (legal combinational
//     don't-care output, 156'bx); the read result appears on the NEXT
//     cycle through decc_out_d1/keep_rd_out ORed with decc_read_in, then
//     zero; the mem_0.decc_out -> mem_1.decc_read_in daisy OR chain is
//     preserved;
//   - write is a word_en-masked read-modify-write over four 39-bit words
//     per 156-bit word; way_sel[0] takes priority as the RMW base and
//     both ways are written when both local way bits are set;
//     store data is not reflected on the read output;
//   - stop_1_cyc kills the cycle after any col_offset & |way_sel access
//     (read or write); mem_write_disable forces col_offset low;
//   - rst_tri_en is not an input of this block (the wrapper supplies
//     direction gating through the captured controls);
//   - fuse redundancy registers: fuse_clk1/2 clocked shift/capture chain
//     (m_red/s_red), arst_l clears m_red only, l2d_fuse_data_out is
//     s_red_reg5[8].
//
// Re-engineered into synchronous inference-friendly structures:
//   - the behavioral level-sensitive/blocking combinational array
//     access (async read + blocking write) is split into a 1-cycle
//     pipeline: the request captured at posedge N supplies the read
//     port (old array data available during cycle N, used for the read
//     output register and the word_en merge), and the merged value is
//     written by a single synchronous write port at posedge N+1;
//   - each way array is one always @(posedge rclk) with one write port
//     and one registered read port (simple dual-port BRAM template, no
//     other writes to the array);
//   - the behavioral fuse always blocks (level-sensitive on
//     arst_l/fuse_clk1/fuse_clk2 with shared m_red multi-driver) are
//     restructured to posedge-clocked FFs with async negedge arst_l
//     clear on m_red and a single posedge fuse_clk2 driver on s_red.
//
// Intentional divergences from the behavioral core (documented in
// port/fpga/mem/spec_l2d.txt with hardware-contract justification):
//   - the direct array-probe keyed lines (WR_CAP_HI / WR_CAP_LIVE_CHANGED)
//     observe the array right after the capture posedge; the behavioral
//     combinational write lands in that cycle while the synchronous BRAM
//     write lands on the following posedge.  All cycle-visible outputs
//     are unaffected because stop_1_cyc forces a dead cycle between
//     accesses;
//   - RTL_L2_POR_INIT array clear is NOT reproduced (arrays are never
//     initial-initialized here); only pipeline/control/output registers
//     are configuration-initialized to 0.  Unit-bench digest and
//     never-written-entry reads therefore observe X instead of the
//     simulation-only RTL_L2_POR_INIT zero;
//   - behavioral $display diagnostics ("L2_DATA_ERR") are dropped (X does
//     not exist in synthesis; non-keyed noise).
////////////////////////////////////////////////////////////////////////

module t1mem_l2d_core (/*AUTOARG*/
   // Outputs
   wr_en_buf, word_en_buf, way_sel_buf, so, set_buf, 
   scdata_scbuf_decc_top_buf, scdata_scbuf_decc_bot_buf, 
   scbuf_scdata_fbdecc_top_buf, scbuf_scdata_fbdecc_bot_buf, 
   l2d_fuse_data_out, decc_out, decc_in_buf, col_offset_buf, 
   fuse_l2d_rid_buf, fuse_l2d_data_in_buf, arst_l_buf, se_buf, 
   sehold_buf, fuse_l2d_rden_buf, fuse_l2d_wren_buf, fuse_clk1_buf, 
   fuse_clk2_buf, mem_write_disable_buf, 
   // Inputs
   wr_en, word_en, way_sel, si, set, sehold, se, 
   scdata_scbuf_decc_top, scdata_scbuf_decc_bot, 
   scbuf_scdata_fbdecc_top, scbuf_scdata_fbdecc_bot, rclk, 
   mem_write_disable, fuse_read_data_in, fuse_l2d_wren, fuse_l2d_rid, 
   fuse_l2d_rden, fuse_l2d_data_in, efc_scdata_fuse_clk2, 
   efc_scdata_fuse_clk1, decc_read_in, decc_in, col_offset, arst_l
   );

   /*AUTOINPUT*/
   input		arst_l;
   input		col_offset;
   input [155:0]	decc_in;
   input [155:0]	decc_read_in;
   input		efc_scdata_fuse_clk1;
   input		efc_scdata_fuse_clk2;
   input		fuse_l2d_data_in;
   input		fuse_l2d_rden;
   input [2:0]		fuse_l2d_rid;
   input [`L2_FUSE_WREN_BITS-1:0]		fuse_l2d_wren;
   input		fuse_read_data_in;
   input		mem_write_disable;
   input		rclk;
   input [155:0]	scbuf_scdata_fbdecc_bot;
   input [155:0]	scbuf_scdata_fbdecc_top;
   input [155:0]	scdata_scbuf_decc_bot;
   input [155:0]	scdata_scbuf_decc_top;
   input		se;
   input		sehold;
   input [9:0]		set;
   input		si;
   input [`L2_WAY_HI:0]		way_sel;
   input [3:0]		word_en;
   input		wr_en;

   output [2:0]		fuse_l2d_rid_buf;
   output 		fuse_l2d_data_in_buf;
   output 		arst_l_buf;
   output 		se_buf;
   output		sehold_buf;
   output 		fuse_l2d_rden_buf;
   output [`L2_FUSE_WREN_BITS-1:0]		fuse_l2d_wren_buf;
   output 		fuse_clk1_buf;
   output 		fuse_clk2_buf;
   output 		mem_write_disable_buf;
   output		col_offset_buf;
   output [155:0]	decc_in_buf;
   output [155:0]	decc_out;
   output		l2d_fuse_data_out;
   output [155:0]	scbuf_scdata_fbdecc_bot_buf;
   output [155:0]	scbuf_scdata_fbdecc_top_buf;
   output [155:0]	scdata_scbuf_decc_bot_buf;
   output [155:0]	scdata_scbuf_decc_top_buf;
   output [9:0]		set_buf;
   output		so;
   output [`L2_WAY_HI:0]	way_sel_buf;
   output [3:0]		word_en_buf;
   output		wr_en_buf;

   wire [155:0] 	decc_out_0;
   wire 		l2d_fuse_data_out_0;
   wire			col_offset_l;
   wire [155:0]		decc_in_l;
   wire [155:0]		fbdb_l;
   wire [155:0]		fbdt_l;
   wire			fuse_read_data_in_buf;
   wire [155:0]		sbdb_l;
   wire [155:0]		sbdt_l;
   wire [9:0]		set_l;
   wire			si_buf;
   wire [`L2_WAY_HI:0]		way_sel_l;
   wire [3:0]		word_en_l;
   wire			wr_en_l;

   wire [155:0] scan_out_0;

   bw_r_l2d_rep_bot  bot_rep (
			      .fuse_l2d_rden_buf(fuse_l2d_rden_buf),
			      .fuse_l2d_wren_buf(fuse_l2d_wren_buf[`L2_FUSE_WREN_BITS-1:0]),
			      .si_buf	(si_buf),
			      .arst_l_buf(arst_l_buf),
			      .se_buf	(se_buf),
			      .sehold_buf(sehold_buf),
			      .fuse_l2d_rid_buf(fuse_l2d_rid_buf[2:0]),
			      .fuse_read_data_in_buf(fuse_read_data_in_buf),
			      .fuse_l2d_data_in_buf(fuse_l2d_data_in_buf),
			      .word_en_l(word_en_l[3:0]),
			      .col_offset_l(col_offset_l),
			      .set_l	(set_l[9:0]),
			      .wr_en_l	(wr_en_l),
			      .way_sel_l(way_sel_l[`L2_WAY_HI:0]),
			      .decc_in_l(decc_in_l[155:0]),
			      .scbuf_scdata_fbdecc_top_buf(scbuf_scdata_fbdecc_top_buf[155:0]),
			      .scbuf_scdata_fbdecc_bot_buf(scbuf_scdata_fbdecc_bot_buf[155:0]),
			      .sbdt_l	(sbdt_l[155:0]),
			      .sbdb_l	(sbdb_l[155:0]),
			      .fuse_clk1_buf(fuse_clk1_buf),
			      .fuse_clk2_buf(fuse_clk2_buf),
			      .mem_write_disable_buf(mem_write_disable_buf),
			      .fuse_l2d_rden(fuse_l2d_rden),
			      .fuse_l2d_wren(fuse_l2d_wren[`L2_FUSE_WREN_BITS-1:0]),
			      .si	(si),
			      .arst_l	(arst_l),
			      .se	(se),
			      .sehold	(sehold),
			      .fuse_l2d_rid(fuse_l2d_rid[2:0]),
			      .fuse_read_data_in(fuse_read_data_in),
			      .fuse_l2d_data_in(fuse_l2d_data_in),
			      .word_en	(word_en[3:0]),
			      .col_offset(col_offset),
			      .set	(set[9:0]),
			      .wr_en	(wr_en),
			      .way_sel	(way_sel[`L2_WAY_HI:0]),
			      .decc_in	(decc_in[155:0]),
			      .fbdt_l	(fbdt_l[155:0]),
			      .fbdb_l	(fbdb_l[155:0]),
			      .scdata_scbuf_decc_top(scdata_scbuf_decc_top[155:0]),
			      .scdata_scbuf_decc_bot(scdata_scbuf_decc_bot[155:0]),
			      .efc_scdata_fuse_clk1(efc_scdata_fuse_clk1),
			      .efc_scdata_fuse_clk2(efc_scdata_fuse_clk2),
			      .mem_write_disable(mem_write_disable));

   bw_r_l2d_rep_top  top_rep (
			      .word_en_buf(word_en_buf[3:0]),
			      .col_offset_buf(col_offset_buf),
			      .set_buf	(set_buf[9:0]),
			      .wr_en_buf(wr_en_buf),
			      .way_sel_buf(way_sel_buf[`L2_WAY_HI:0]),
			      .decc_in_buf(decc_in_buf[155:0]),
			      .fbdt_l	(fbdt_l[155:0]),
			      .fbdb_l	(fbdb_l[155:0]),
			      .scdata_scbuf_decc_top_buf(scdata_scbuf_decc_top_buf[155:0]),
			      .scdata_scbuf_decc_bot_buf(scdata_scbuf_decc_bot_buf[155:0]),
			      .word_en_l(word_en_l[3:0]),
			      .col_offset_l(col_offset_l),
			      .set_l	(set_l[9:0]),
			      .wr_en_l	(wr_en_l),
			      .way_sel_l(way_sel_l[`L2_WAY_HI:0]),
			      .decc_in_l(decc_in_l[155:0]),
			      .scbuf_scdata_fbdecc_top(scbuf_scdata_fbdecc_top[155:0]),
			      .scbuf_scdata_fbdecc_bot(scbuf_scdata_fbdecc_bot[155:0]),
			      .sbdt_l	(sbdt_l[155:0]),
			      .sbdb_l	(sbdb_l[155:0]));

   bw_r_l2d_32k mem_0(
		      .si		(scan_out_0),
		      .fuse_read_data_in(l2d_fuse_data_out_0),
		      .decc_out(decc_out_0[155:0]),
		      .so		(so),
		      .l2d_fuse_data_out(l2d_fuse_data_out),
		      .decc_in_l	(decc_in_l[155:0]),
		      .decc_read_in	(decc_read_in[155:0]),
		      .word_en_l	(word_en_l[3:0]),
		      .way_sel_l	(way_sel_l[`L2_WAY_HI-2:`L2_WAY_HI-3]),
		      .set_l		(set_l[9:0]),
		      .col_offset_l	(col_offset_l),
		      .wr_en_l		(wr_en_l),
		      .rclk		(rclk),
		      .arst_l		(arst_l_buf),
		      .mem_write_disable(mem_write_disable_buf),
		      .sehold		(sehold_buf),
		      .se		(se_buf),
		      .fuse_l2d_wren	(fuse_l2d_wren_buf[`L2_FUSE_WREN_BITS-2]),
		      .fuse_l2d_rden	(fuse_l2d_rden_buf),
		      .fuse_l2d_rid	(fuse_l2d_rid_buf[2:0]),
		      .fuse_clk1	(fuse_clk1_buf),
		      .fuse_clk2	(fuse_clk2_buf),
		      .fuse_l2d_data_in	(fuse_l2d_data_in_buf));

   bw_r_l2d_32k  mem_1(
		       .decc_read_in(decc_out_0),
		       .l2d_fuse_data_out(l2d_fuse_data_out_0),
		       .so		(scan_out_0),
		       .decc_out	(decc_out[155:0]),
		       .decc_in_l	(decc_in_l[155:0]),
		       .word_en_l	(word_en_l[3:0]),
		       .way_sel_l	(way_sel_l[`L2_WAY_HI:`L2_WAY_HI-1]),
		       .set_l		(set_l[9:0]),
		       .col_offset_l	(col_offset_l),
		       .wr_en_l		(wr_en_l),
		       .rclk		(rclk),
		       .arst_l		(arst_l_buf),
		       .mem_write_disable(mem_write_disable_buf),
		       .sehold		(sehold_buf),
		       .se		(se_buf),
		       .si		(si_buf),
		       .fuse_l2d_wren	(fuse_l2d_wren_buf[`L2_FUSE_WREN_BITS-1]),
		       .fuse_l2d_rden	(fuse_l2d_rden_buf),
		       .fuse_l2d_rid	(fuse_l2d_rid_buf[2:0]),
		       .fuse_clk1	(fuse_clk1_buf),
		       .fuse_clk2	(fuse_clk2_buf),
		       .fuse_l2d_data_in	(fuse_l2d_data_in_buf),
		       .fuse_read_data_in(fuse_read_data_in_buf));

endmodule // t1mem_l2d_core


// ---- internal l2d hierarchy (32k array; FPGA inference rewrite) ----
module bw_r_l2d_32k (/*AUTOARG*/
   // Outputs
   decc_out, so, l2d_fuse_data_out, 
   // Inputs
   decc_in_l, decc_read_in, word_en_l, way_sel_l, set_l, 
   col_offset_l, wr_en_l, rclk, arst_l, mem_write_disable, 
   sehold, se, si, fuse_l2d_wren, fuse_l2d_rden, 
   fuse_l2d_rid, fuse_clk1, fuse_clk2, 
   fuse_l2d_data_in, fuse_read_data_in
   );

   input [155:0]	decc_in_l;
   input [155:0] 	decc_read_in;
   input [3:0] 		word_en_l;
   input [1:0] 		way_sel_l;
   input [9:0] 		set_l;
   input		col_offset_l;
   input		wr_en_l;
   input 		rclk;
   input 		arst_l;

   input  		mem_write_disable;
   input 		sehold;
   input 		se;
   input 		si;

   input 		fuse_l2d_wren;
   input 		fuse_l2d_rden;
   input [2:0] 		fuse_l2d_rid;
   input 		fuse_clk1;
   input 		fuse_clk2;
   input 		fuse_l2d_data_in;
   input 		fuse_read_data_in;

   output [155:0] 	decc_out ;
   output 		so;

   output 		l2d_fuse_data_out;

   // Positive-polarity views of the inverted buffer inputs (rep_bot).
   wire [155:0] decc_in_live   = ~decc_in_l;
   wire [3:0]   word_en_live   = ~word_en_l;
   wire [1:0]   way_sel_live   = ~way_sel_l;
   wire [9:0]   set_live       = ~set_l;
   wire         col_offset_live= ~col_offset_l;
   wire         wr_en_live     = ~wr_en_l;

   // Pipeline control registers (captured request).
   reg [1:0] 		way_sel_d1;
   reg [9:0] 		set_d1;
   reg [3:0] 		word_en_d1;
   reg 			wr_en_d1;
   reg [155:0] 		decc_in_d1;
   reg [155:0] 		decc_out_d1;
   reg 			col_offset_d1;
   reg			keep_rd_out;
   reg			stop_1_cyc;

   // FPGA configuration-initialized pipeline / output registers (NOT arrays).
   initial begin
      way_sel_d1    = 2'b0;
      set_d1        = 10'b0;
      word_en_d1    = 4'b0;
      wr_en_d1      = 1'b0;
      decc_in_d1    = 156'b0;
      decc_out_d1   = 156'b0;
      col_offset_d1 = 1'b0;
      keep_rd_out   = 1'b0;
      stop_1_cyc    = 1'b0;
      way0_rdata    = 156'b0;
      way1_rdata    = 156'b0;
   end

   // Simple dual-port storage, one always block per array.
   reg [155:0] 		way0_decc[1023:0] ;
   reg [155:0] 		way1_decc[1023:0] ;
   reg [155:0] 		way0_rdata;
   reg [155:0] 		way1_rdata;

   // Next captured control values (sehold recirculation mux).
   wire [1:0] way_sel_sel = (sehold) ? way_sel_d1 : way_sel_live;
   wire [9:0] set_sel     = (sehold) ? set_d1     : set_live;
   wire [3:0] word_en_sel = (sehold) ? word_en_d1 : word_en_live;
   wire       wr_en_sel   = (sehold) ? wr_en_d1   : wr_en_live;
   wire       col_offset_sel = (stop_1_cyc || mem_write_disable) ? 1'b0
                                                                 : col_offset_live;

   wire acc_d1    = col_offset_d1 & (|way_sel_d1);
   wire active_rd = acc_d1 & ~wr_en_d1;
   wire wr_acc    = acc_d1 & wr_en_d1;

   // RMW merge for the request held in the d1 stage (old data is the
   // registered read result for that same request).
   wire [155:0] base_decc = way_sel_d1[0] ? way0_rdata : way1_rdata;
   wire [155:0] reg_decc_in;
   assign reg_decc_in[155:117] = word_en_d1[3] ? decc_in_d1[155:117] : base_decc[155:117];
   assign reg_decc_in[116:78]  = word_en_d1[2] ? decc_in_d1[116:78]  : base_decc[116:78];
   assign reg_decc_in[77:39]   = word_en_d1[1] ? decc_in_d1[77:39]   : base_decc[77:39];
   assign reg_decc_in[38:0]    = word_en_d1[0] ? decc_in_d1[38:0]    : base_decc[38:0];

   wire wr_way0 = wr_acc & way_sel_d1[0];
   wire wr_way1 = wr_acc & way_sel_d1[1];

   always @(posedge rclk) begin
      if (wr_way0) way0_decc[set_d1] <= reg_decc_in;
      way0_rdata <= way0_decc[set_sel];
   end

   always @(posedge rclk) begin
      if (wr_way1) way1_decc[set_d1] <= reg_decc_in;
      way1_rdata <= way1_decc[set_sel];
   end

   // Request capture, stop/keep pipeline, and read-output register.
   always @(posedge rclk) begin
      col_offset_d1 <= col_offset_sel;
      way_sel_d1    <= way_sel_sel;
      set_d1        <= set_sel;
      word_en_d1    <= word_en_sel;
      wr_en_d1      <= wr_en_sel;
      decc_in_d1    <= decc_in_live;
      // stop_1_cyc: kill the cycle after any col_offset & |way_sel access
      stop_1_cyc    <= col_offset_sel & (|way_sel_sel);
      // keep_rd_out / decc_out_d1 hold the previous cycle's read result
      keep_rd_out   <= active_rd;
      decc_out_d1   <= active_rd ? (way_sel_d1[0] ? way0_rdata : way1_rdata)
                                 : 156'b0;
   end

   // Cycle-visible output: active read drives legal don't-care X; the
   // following cycle holds the registered read data ORed with the
   // incoming wired-OR bus; otherwise the incoming bus passes through.
   assign decc_out[155:0] = (active_rd) ? 156'bX :
                            (keep_rd_out) ? (decc_out_d1[155:0] | decc_read_in[155:0]) :
                            (decc_read_in[155:0]);

/////////////////////////////////////////////////////////////////////
// Redundancy Registers
/////////////////////////////////////////////////////////////////////

   reg [8:0] 	s_red_reg0;
   reg [8:0] 	s_red_reg1;
   reg [8:0] 	s_red_reg2;
   reg [8:0] 	s_red_reg3;
   reg [8:0] 	s_red_reg4;
   reg [8:0] 	s_red_reg5;

   reg [8:0] 	m_red_reg0;
   reg [8:0] 	m_red_reg1;
   reg [8:0] 	m_red_reg2;
   reg [8:0] 	m_red_reg3;
   reg [8:0] 	m_red_reg4;
   reg [8:0] 	m_red_reg5;

   wire	     l2d_fuse_data_out;

assign l2d_fuse_data_out = s_red_reg5[8];

   // m_red chain: fuse_clk1 edge, asynchronous arst_l clear.
   always @(posedge fuse_clk1 or negedge arst_l) begin
      if (!arst_l) begin
         m_red_reg0 <= 9'b0;
         m_red_reg1 <= 9'b0;
         m_red_reg2 <= 9'b0;
         m_red_reg3 <= 9'b0;
         m_red_reg4 <= 9'b0;
         m_red_reg5 <= 9'b0;
      end
      else if (fuse_l2d_wren) begin
         case (fuse_l2d_rid)
            3'b101: m_red_reg0 <= {s_red_reg0[7:0], fuse_l2d_data_in};
            3'b011: m_red_reg1 <= {s_red_reg1[7:0], fuse_l2d_data_in};
            3'b010: m_red_reg2 <= {s_red_reg2[7:0], fuse_l2d_data_in};
            3'b100: m_red_reg3 <= {s_red_reg3[7:0], fuse_l2d_data_in};
            3'b001: m_red_reg4 <= {s_red_reg4[7:0], fuse_l2d_data_in};
            3'b000: m_red_reg5 <= {s_red_reg5[7:0], fuse_l2d_data_in};
            default: ;
         endcase
      end
      else if (fuse_l2d_rden) begin
         m_red_reg0 <= {s_red_reg0[7:0], fuse_read_data_in};
         m_red_reg1 <= {s_red_reg1[7:0], s_red_reg0[8]};
         m_red_reg2 <= {s_red_reg2[7:0], s_red_reg1[8]};
         m_red_reg3 <= {s_red_reg3[7:0], s_red_reg2[8]};
         m_red_reg4 <= {s_red_reg4[7:0], s_red_reg3[8]};
         m_red_reg5 <= {s_red_reg5[7:0], s_red_reg4[8]};
      end
   end

   // s_red chain: fuse_clk2 edge copy (no reset, matching behavioral
   // uninitialized s_red startup).
   always @(posedge fuse_clk2) begin
      if (fuse_l2d_wren) begin
         case (fuse_l2d_rid)
            3'b101: s_red_reg0 <= m_red_reg0;
            3'b011: s_red_reg1 <= m_red_reg1;
            3'b010: s_red_reg2 <= m_red_reg2;
            3'b100: s_red_reg3 <= m_red_reg3;
            3'b001: s_red_reg4 <= m_red_reg4;
            3'b000: s_red_reg5 <= m_red_reg5;
            default: ;
         endcase
      end
      else if (fuse_l2d_rden) begin
         s_red_reg0 <= m_red_reg0;
         s_red_reg1 <= m_red_reg1;
         s_red_reg2 <= m_red_reg2;
         s_red_reg3 <= m_red_reg3;
         s_red_reg4 <= m_red_reg4;
         s_red_reg5 <= m_red_reg5;
      end
   end

endmodule // bw_r_l2d_32k


// ---- bw_r_l2d_rep_bot (combinational polarity buffers) ----
module bw_r_l2d_rep_bot (/*AUTOARG*/
   // Outputs
   fuse_l2d_rden_buf, fuse_l2d_wren_buf, si_buf, arst_l_buf, se_buf, 
   sehold_buf, fuse_l2d_rid_buf, fuse_read_data_in_buf, 
   fuse_l2d_data_in_buf, word_en_l, col_offset_l, set_l, wr_en_l, 
   way_sel_l, decc_in_l, scbuf_scdata_fbdecc_top_buf, 
   scbuf_scdata_fbdecc_bot_buf, sbdt_l, sbdb_l, fuse_clk1_buf, 
   fuse_clk2_buf, mem_write_disable_buf, 
   // Inputs
   fuse_l2d_rden, fuse_l2d_wren, si, arst_l, se, sehold, 
   fuse_l2d_rid, fuse_read_data_in, fuse_l2d_data_in, word_en, 
   col_offset, set, wr_en, way_sel, decc_in, fbdt_l, fbdb_l, 
   scdata_scbuf_decc_top, scdata_scbuf_decc_bot, 
   efc_scdata_fuse_clk1, efc_scdata_fuse_clk2, mem_write_disable
   );

   input           fuse_l2d_rden;
   input [`L2_FUSE_WREN_BITS-1:0] 	   fuse_l2d_wren;
   input 	   si;
   input 	   arst_l;
   input 	   se;
   input 	   sehold;
   input [2:0] 	   fuse_l2d_rid;
   input 	   fuse_read_data_in;
   input 	   fuse_l2d_data_in;
   input [3:0] 	   word_en;
   input 	   col_offset;
   input [9:0] 	   set;
   input 	   wr_en;
   input [`L2_WAY_HI:0]	   way_sel;
   input [155:0]   decc_in;
   input [155:0]   fbdt_l;
   input [155:0]   fbdb_l;
   input [155:0]   scdata_scbuf_decc_top;
   input [155:0]   scdata_scbuf_decc_bot;
   input 	   efc_scdata_fuse_clk1;
   input 	   efc_scdata_fuse_clk2;
   input 	   mem_write_disable;

   output 	   fuse_l2d_rden_buf;
   output [`L2_FUSE_WREN_BITS-1:0]    fuse_l2d_wren_buf;
   output 	   si_buf;
   output 	   arst_l_buf;
   output 	   se_buf;
   output 	   sehold_buf;
   output [2:0]    fuse_l2d_rid_buf;
   output 	   fuse_read_data_in_buf;
   output 	   fuse_l2d_data_in_buf;
   output [3:0]    word_en_l;
   output 	   col_offset_l;
   output [9:0]    set_l;
   output 	   wr_en_l;
   output [`L2_WAY_HI:0]   way_sel_l;
   output [155:0]  decc_in_l;
   output [155:0]  scbuf_scdata_fbdecc_top_buf;
   output [155:0]  scbuf_scdata_fbdecc_bot_buf;
   output [155:0]  sbdt_l;
   output [155:0]  sbdb_l;
   output 	   fuse_clk1_buf;
   output 	   fuse_clk2_buf;
   output 	   mem_write_disable_buf;

   assign fuse_l2d_rden_buf = fuse_l2d_rden;
   assign fuse_l2d_wren_buf[`L2_FUSE_WREN_BITS-1:0] = fuse_l2d_wren[`L2_FUSE_WREN_BITS-1:0];
   assign si_buf = si;
   assign arst_l_buf = arst_l;
   assign se_buf = se;
   assign sehold_buf = sehold;
   assign fuse_l2d_rid_buf[2:0] = fuse_l2d_rid[2:0];
   assign fuse_read_data_in_buf = fuse_read_data_in;
   assign fuse_l2d_data_in_buf = fuse_l2d_data_in;
   assign fuse_clk1_buf = efc_scdata_fuse_clk1;
   assign fuse_clk2_buf = efc_scdata_fuse_clk2;
   assign mem_write_disable_buf = mem_write_disable;

   assign word_en_l[3:0] = ~word_en[3:0];
   assign col_offset_l = ~col_offset;
   assign set_l[9:0] = ~set[9:0];
   assign wr_en_l = ~wr_en;
   assign way_sel_l = ~way_sel;
   assign decc_in_l[155:0] = ~decc_in[155:0];
   assign scbuf_scdata_fbdecc_top_buf[155:0] = ~fbdt_l[155:0];
   assign scbuf_scdata_fbdecc_bot_buf[155:0] = ~fbdb_l[155:0];
   assign sbdt_l[155:0] = ~scdata_scbuf_decc_top[155:0];
   assign sbdb_l[155:0] = ~scdata_scbuf_decc_bot[155:0];

endmodule // bw_r_l2d_rep_bot


// ---- bw_r_l2d_rep_top (combinational polarity buffers) ----
module bw_r_l2d_rep_top (/*AUTOARG*/
   // Outputs
   word_en_buf, col_offset_buf, set_buf, wr_en_buf, way_sel_buf, 
   decc_in_buf, fbdt_l, fbdb_l, scdata_scbuf_decc_top_buf, 
   scdata_scbuf_decc_bot_buf, 
   // Inputs
   word_en_l, col_offset_l, set_l, wr_en_l, way_sel_l, decc_in_l, 
   scbuf_scdata_fbdecc_top, scbuf_scdata_fbdecc_bot, sbdt_l, sbdb_l
   );

   input [3:0]     word_en_l;
   input 	   col_offset_l;
   input [9:0] 	   set_l;
   input 	   wr_en_l;
   input [`L2_WAY_HI:0]    way_sel_l;
   input [155:0]   decc_in_l;
   input [155:0]   scbuf_scdata_fbdecc_top;
   input [155:0]   scbuf_scdata_fbdecc_bot;
   input [155:0]   sbdt_l;
   input [155:0]   sbdb_l;

   output [3:0]    word_en_buf;
   output 	   col_offset_buf;
   output [9:0]    set_buf;
   output 	   wr_en_buf;
   output [`L2_WAY_HI:0]   way_sel_buf;
   output [155:0]  decc_in_buf;
   output [155:0]  fbdt_l;
   output [155:0]  fbdb_l;
   output [155:0]  scdata_scbuf_decc_top_buf;
   output [155:0]  scdata_scbuf_decc_bot_buf;

   assign word_en_buf[3:0] = ~word_en_l[3:0];
   assign col_offset_buf = ~col_offset_l;
   assign set_buf[9:0] = ~set_l[9:0];
   assign wr_en_buf = ~wr_en_l;
   assign way_sel_buf[`L2_WAY_HI:0] = ~way_sel_l[`L2_WAY_HI:0];
   assign decc_in_buf[155:0] = ~decc_in_l[155:0];
   assign fbdt_l[155:0] = ~scbuf_scdata_fbdecc_top[155:0];
   assign fbdb_l[155:0] = ~scbuf_scdata_fbdecc_bot[155:0];
   assign scdata_scbuf_decc_top_buf[155:0] = ~sbdt_l[155:0];
   assign scdata_scbuf_decc_bot_buf[155:0] = ~sbdb_l[155:0];

endmodule // bw_r_l2d_rep_top
