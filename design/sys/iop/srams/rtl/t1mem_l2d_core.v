`include "t1_l2_geometry.vh"
// ========== Copyright Header Begin ==========================================
// 
// OpenSPARC T1 Processor File: bw_r_l2d.v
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
// Round 22 SRAM/CAM logical-type conversion (TODO 7.2).
// Logical type: F10 family - l2d data array stack (two 32k x 2-way x 156b
// instances plus redundancy polarity inverters).  Provenance: bw_r_l2d.v
// moved verbatim to t1mem_l2d_core together with the internal
// bw_r_l2d_rep_bot / bw_r_l2d_rep_top / bw_r_l2d_32k modules; dead
// DEFINE_0IN / FPGA_SYN* branches removed per SRAM_CONVERSION_ARCH.md 4.4.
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
   // Beginning of automatic inputs (from unused autoinst inputs)
   input		arst_l;			// To bot_rep of bw_r_l2d_rep_bot.v
   input		col_offset;		// To bot_rep of bw_r_l2d_rep_bot.v
   input [155:0]	decc_in;		// To bot_rep of bw_r_l2d_rep_bot.v
   input [155:0]	decc_read_in;		// To mem_0 of bw_r_l2d_32k.v
   input		efc_scdata_fuse_clk1;	// To bot_rep of bw_r_l2d_rep_bot.v
   input		efc_scdata_fuse_clk2;	// To bot_rep of bw_r_l2d_rep_bot.v
   input		fuse_l2d_data_in;	// To bot_rep of bw_r_l2d_rep_bot.v
   input		fuse_l2d_rden;		// To bot_rep of bw_r_l2d_rep_bot.v
   input [2:0]		fuse_l2d_rid;		// To bot_rep of bw_r_l2d_rep_bot.v
   input [`L2_FUSE_WREN_BITS-1:0]		fuse_l2d_wren;		// To bot_rep of bw_r_l2d_rep_bot.v
   input		fuse_read_data_in;	// To bot_rep of bw_r_l2d_rep_bot.v
   input		mem_write_disable;	// To bot_rep of bw_r_l2d_rep_bot.v
   input		rclk;			// To mem_0 of bw_r_l2d_32k.v, ...
   input [155:0]	scbuf_scdata_fbdecc_bot;// To top_rep of bw_r_l2d_rep_top.v
   input [155:0]	scbuf_scdata_fbdecc_top;// To top_rep of bw_r_l2d_rep_top.v
   input [155:0]	scdata_scbuf_decc_bot;	// To bot_rep of bw_r_l2d_rep_bot.v
   input [155:0]	scdata_scbuf_decc_top;	// To bot_rep of bw_r_l2d_rep_bot.v
   input		se;			// To bot_rep of bw_r_l2d_rep_bot.v
   input		sehold;			// To bot_rep of bw_r_l2d_rep_bot.v
   input [9:0]		set;			// To bot_rep of bw_r_l2d_rep_bot.v
   input		si;			// To bot_rep of bw_r_l2d_rep_bot.v
   input [`L2_WAY_HI:0]		way_sel;		// To bot_rep of bw_r_l2d_rep_bot.v
   input [3:0]		word_en;		// To bot_rep of bw_r_l2d_rep_bot.v
   input		wr_en;			// To bot_rep of bw_r_l2d_rep_bot.v
   // End of automatics

   output [2:0]		fuse_l2d_rid_buf;	// From bot_rep of bw_r_l2d_rep_bot.v
   output 		fuse_l2d_data_in_buf;	// From bot_rep of bw_r_l2d_rep_bot.v
   output 		arst_l_buf;		// From bot_rep of bw_r_l2d_rep_bot.v
   output 		se_buf;			// From bot_rep of bw_r_l2d_rep_bot.v
   output		sehold_buf;		// From bot_rep of bw_r_l2d_rep_bot.v
   output 		fuse_l2d_rden_buf;	// From bot_rep of bw_r_l2d_rep_bot.v
   output [`L2_FUSE_WREN_BITS-1:0]		fuse_l2d_wren_buf;	// From bot_rep of bw_r_l2d_rep_bot.v
   output 		fuse_clk1_buf;
   output 		fuse_clk2_buf;
   output 		mem_write_disable_buf;
   
   /*AUTOOUTPUT*/
   // Beginning of automatic outputs (from unused autoinst outputs)
   output		col_offset_buf;		// From top_rep of bw_r_l2d_rep_top.v
   output [155:0]	decc_in_buf;		// From top_rep of bw_r_l2d_rep_top.v
   output [155:0]	decc_out;		// From mem_1 of bw_r_l2d_32k.v
   output		l2d_fuse_data_out;	// From mem_0 of bw_r_l2d_32k.v
   output [155:0]	scbuf_scdata_fbdecc_bot_buf;// From bot_rep of bw_r_l2d_rep_bot.v
   output [155:0]	scbuf_scdata_fbdecc_top_buf;// From bot_rep of bw_r_l2d_rep_bot.v
   output [155:0]	scdata_scbuf_decc_bot_buf;// From top_rep of bw_r_l2d_rep_top.v
   output [155:0]	scdata_scbuf_decc_top_buf;// From top_rep of bw_r_l2d_rep_top.v
   output [9:0]		set_buf;		// From top_rep of bw_r_l2d_rep_top.v
   output		so;			// From mem_0 of bw_r_l2d_32k.v
   output [`L2_WAY_HI:0]	way_sel_buf;		// From top_rep of bw_r_l2d_rep_top.v
   output [3:0]		word_en_buf;		// From top_rep of bw_r_l2d_rep_top.v
   output		wr_en_buf;		// From top_rep of bw_r_l2d_rep_top.v
   // End of automatics

   wire [155:0] 	decc_out_0;
   wire 		l2d_fuse_data_out_0;
   
   /*AUTOWIRE*/
   // Beginning of automatic wires (for undeclared instantiated-module outputs)
   wire			col_offset_l;		// From bot_rep of bw_r_l2d_rep_bot.v
   wire [155:0]		decc_in_l;		// From bot_rep of bw_r_l2d_rep_bot.v
   wire [155:0]		fbdb_l;			// From top_rep of bw_r_l2d_rep_top.v
   wire [155:0]		fbdt_l;			// From top_rep of bw_r_l2d_rep_top.v
   wire			fuse_read_data_in_buf;	// From bot_rep of bw_r_l2d_rep_bot.v
   wire [155:0]		sbdb_l;			// From bot_rep of bw_r_l2d_rep_bot.v
   wire [155:0]		sbdt_l;			// From bot_rep of bw_r_l2d_rep_bot.v
   wire [9:0]		set_l;			// From bot_rep of bw_r_l2d_rep_bot.v
   wire			si_buf;			// From bot_rep of bw_r_l2d_rep_bot.v
   wire [`L2_WAY_HI:0]		way_sel_l;		// From bot_rep of bw_r_l2d_rep_bot.v
   wire [3:0]		word_en_l;		// From bot_rep of bw_r_l2d_rep_bot.v
   wire			wr_en_l;		// From bot_rep of bw_r_l2d_rep_bot.v
   // End of automatics



   bw_r_l2d_rep_bot  bot_rep (/*AUTOINST*/
			      // Outputs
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
			      // Inputs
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
   

   bw_r_l2d_rep_top  top_rep (/*AUTOINST*/
			      // Outputs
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
			      // Inputs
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
   

			      
   /*
    bw_r_l2d_32k	AUTO_TEMPLATE(
    .way_sel_l(way_sel_l[@"(+ 9 (* @ 2))":@"(+ 8 (* @ 2))"]),
    .fuse_l2d_wren(fuse_l2d_wren_buf[@"(+ 4 @)"]),
    .fuse_l2d_rden(fuse_l2d_rden_buf),
    .si(si_buf),
    .se(se_buf),
    .arst_l(arst_l_buf),
    .sehold(sehold_buf),
    .mem_write_disable(mem_write_disable_buf),
    .fuse_l2d_rid(fuse_l2d_rid_buf[2:0]),
    .fuse_clk1(fuse_clk1_buf),
    .fuse_clk2(fuse_clk2_buf),
    .fuse_l2d_data_in(fuse_l2d_data_in_buf),
    .fuse_read_data_in(fuse_read_data_in_buf));
    */

   
   bw_r_l2d_32k mem_0(
		      //Inputs
           	      .si		(scan_out_0),
		      .fuse_read_data_in(l2d_fuse_data_out_0),
		      //Outputs
		      .decc_out(decc_out_0[155:0]),
		      /*AUTOINST*/
		      // Outputs
		      .so		(so),
		      .l2d_fuse_data_out(l2d_fuse_data_out),
		      // Inputs
		      .decc_in_l	(decc_in_l[155:0]),
		      .decc_read_in	(decc_read_in[155:0]),
		      .word_en_l	(word_en_l[3:0]),
		      .way_sel_l	(way_sel_l[`L2_WAY_HI-2:`L2_WAY_HI-3]),	 // Templated
		      .set_l		(set_l[9:0]),
		      .col_offset_l	(col_offset_l),
		      .wr_en_l		(wr_en_l),
		      .rclk		(rclk),
		      .arst_l		(arst_l_buf),		 // Templated
		      .mem_write_disable(mem_write_disable_buf), // Templated
		      .sehold		(sehold_buf),		 // Templated
		      .se		(se_buf),		 // Templated
		      .fuse_l2d_wren	(fuse_l2d_wren_buf[`L2_FUSE_WREN_BITS-2]),	 // Templated
		      .fuse_l2d_rden	(fuse_l2d_rden_buf),	 // Templated
		      .fuse_l2d_rid	(fuse_l2d_rid_buf[2:0]), // Templated
		      .fuse_clk1	(fuse_clk1_buf),	 // Templated
		      .fuse_clk2	(fuse_clk2_buf),	 // Templated
		      .fuse_l2d_data_in	(fuse_l2d_data_in_buf));	 // Templated
   
   bw_r_l2d_32k  mem_1(
		       //Inputs
		       .decc_read_in(decc_out_0),
		       //Outputs
		       .l2d_fuse_data_out(l2d_fuse_data_out_0),
		       .so		(scan_out_0),
		       /*AUTOINST*/
		       // Outputs
		       .decc_out	(decc_out[155:0]),
		       // Inputs
		       .decc_in_l	(decc_in_l[155:0]),
		       .word_en_l	(word_en_l[3:0]),
		       .way_sel_l	(way_sel_l[`L2_WAY_HI:`L2_WAY_HI-1]),	 // Templated
		       .set_l		(set_l[9:0]),
		       .col_offset_l	(col_offset_l),
		       .wr_en_l		(wr_en_l),
		       .rclk		(rclk),
		       .arst_l		(arst_l_buf),		 // Templated
		       .mem_write_disable(mem_write_disable_buf), // Templated
		       .sehold		(sehold_buf),		 // Templated
		       .se		(se_buf),		 // Templated
		       .si		(si_buf),		 // Templated
		       .fuse_l2d_wren	(fuse_l2d_wren_buf[`L2_FUSE_WREN_BITS-1]),	 // Templated
		       .fuse_l2d_rden	(fuse_l2d_rden_buf),	 // Templated
		       .fuse_l2d_rid	(fuse_l2d_rid_buf[2:0]), // Templated
		       .fuse_clk1	(fuse_clk1_buf),	 // Templated
		       .fuse_clk2	(fuse_clk2_buf),	 // Templated
		       .fuse_l2d_data_in(fuse_l2d_data_in_buf),	 // Templated
		       .fuse_read_data_in(fuse_read_data_in_buf)); // Templated

endmodule // bw_r_l2d

// ---- internal l2d hierarchy moved verbatim from bw_r_l2d_32k.v ----
// ========== Copyright Header Begin ==========================================
// 
// OpenSPARC T1 Processor File: bw_r_l2d_32k.v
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
   
   // Test signals
   input  		mem_write_disable;
   input 		sehold;
   input 		se;
   input 		si;
   

   // Efuse inputs
   input 		fuse_l2d_wren;
   input 		fuse_l2d_rden;
   input [2:0] 		fuse_l2d_rid;
   input 		fuse_clk1;
   input 		fuse_clk2;
   input 		fuse_l2d_data_in;
   input 		fuse_read_data_in;


   output [155:0] 	decc_out ;
   output 		so;

   // Efuse outputs
   output 		l2d_fuse_data_out;
      
   reg [155:0] 		tmp_decc_out;
   reg [155:0] 		decc_out_tmp;
   reg [155:0] 		reg_decc_in;   

   reg [155:0] 		way0_decc[1023:0] ;
   reg [155:0] 		way1_decc[1023:0] ;
`ifdef RTL_L2_POR_INIT
   // Simulation-only POR clear of the L2 data array (see bw_r_l2t.v).
   integer por_i;
   initial begin
      for (por_i = 0; por_i < 1024; por_i = por_i + 1) begin
         way0_decc[por_i] = 156'b0;
         way1_decc[por_i] = 156'b0;
      end
   end
`endif
    
   wire			acc_en_d1;
   reg [1:0] 		way_sel_d1;
   reg [9:0] 		set_d1;
   reg [3:0] 		word_en_d1;
   reg 			wr_en_d1;
   reg [155:0] 		decc_in_d1;
   reg [155:0] 		decc_out_d1;
   reg 			col_offset_d1;
   
   wire	[1:0] 		way_sel_sehold;
   wire	[9:0] 		set_sehold;
   wire	[3:0] 		word_en_sehold;
   wire 		wr_en_sehold;
   wire [155:0] 	decc_in_sehold;
   wire 		col_offset;
   
   wire [155:0] 	decc_out ;

// JC begin
// Because of this 2 cycle block,
// The following codes are just helping me for Innologic verification 
// stop_1_cyc: when col_offset = 1, the next cycle will be ignore
// keep_rd_out: The output data will be kept for another cycle
   reg			keep_rd_out;
   reg			stop_1_cyc;
   always @(posedge rclk) begin
      if (col_offset && (|way_sel_sehold)) begin
         stop_1_cyc <= 1'b1;
      end
      else stop_1_cyc <= 1'b0;
      if (acc_en_d1 & ~wr_en_d1) begin
	 keep_rd_out <= 1'b1;
      end
      else keep_rd_out <= 1'b0;
   end
// JC end  


   assign 		wr_en_sehold = (sehold) ? wr_en_d1 : ~wr_en_l;
   assign 		set_sehold = (sehold) ? set_d1 : ~set_l;
   assign 		way_sel_sehold = (sehold) ? way_sel_d1 : ~way_sel_l;
   assign 		word_en_sehold = (sehold) ? word_en_d1 : ~word_en_l;
// In Circuits, we use se to disable write, however, I modified testbench as following 
// to verify write disable:
//     force inno_tb_top.xtor.xcnt.se_l = ~mem_write_disable ;

   assign 		col_offset = (stop_1_cyc || mem_write_disable ) ? (1'b0) : ~col_offset_l ;
 
   assign acc_en_d1 = col_offset_d1 & (|way_sel_d1);   

   always @(posedge rclk) begin
      col_offset_d1 <= col_offset;
      way_sel_d1  <= way_sel_sehold;
      set_d1  <= set_sehold;
      word_en_d1 <= word_en_sehold;
      wr_en_d1  <= wr_en_sehold;
// JC 
// EVEN THOUGH We don't have any write data latch,
// Our write-data drivers act like latch which gating by 
// Worden signals.
      decc_in_d1 <= ~decc_in_l;
// JC 
//This is NOT output flops, but we can keep read outs for
// 2 cycles.      
      decc_out_d1 <= decc_out_tmp;
   end      
  

   always @(/*AUTOSENSE*/acc_en_d1 or decc_in_d1 or set_d1
	    or way_sel_d1 or word_en_d1 or wr_en_d1) begin
      
`ifdef	INNO_MUXEX
`else
//----- PURELY FOR VERIFICATION -----------------------
      if(wr_en_d1==1'bx) begin
	`ifdef MODELSIM
         $display("L2_DATA_ERR"," wr en error %b ", wr_en_d1);
	`else
         $display("ERROR: L2_DATA_ERR:  wr en error %b " , wr_en_d1);
	`endif	
      end
//----- PURELY FOR VERIFICATION -----------------------
`endif


//////////////////
// MEMORY ACCESS
//////////////////

      if (acc_en_d1) begin

`ifdef	INNO_MUXEX
`else
//----- PURELY FOR VERIFICATION -----------------------
	 if(set_d1==10'bx) begin
	`ifdef MODELSIM 
            $display("ERROR: L2_DATA_ERR:  index error %h " , set_d1[9:0]);
	`else
            $display("L2_DATA_ERR"," index error %h ", set_d1[9:0]);
	`endif
	 end
//----- PURELY FOR VERIFICATION -----------------------
`endif


	if (~wr_en_d1) begin
	   //////////////////////////
	   // 16 or 64B byte read 
	   //////////////////////////
	   decc_out_tmp = way_sel_d1[0] ? way0_decc[set_d1] : way1_decc[set_d1];
//JC: For keeping data for 2 cycle
//	   keep_rd_out = 2'b01;	   
	end

	else begin
	   //////////////////////////
      	   // Store word/dword OR 64B store
	   //////////////////////////
	   tmp_decc_out = way_sel_d1[0] ? way0_decc[set_d1] : way1_decc[set_d1];
	   
//	   keep_rd_out = 2'b00;	   
	   //////////////////////////////////////
	   // Write data based on Word enables.
	   //////////////////////////////////////
	   
	   reg_decc_in[155:117] = (decc_in_d1[155:117] & {39{word_en_d1[3]}} |
				   tmp_decc_out[155:117] & {39{~word_en_d1[3]}});
	   reg_decc_in[116:78] = (decc_in_d1[116:78] & {39{word_en_d1[2]}} |
				  tmp_decc_out[116:78] & {39{~word_en_d1[2]}});
	   reg_decc_in[77:39] = (decc_in_d1[77:39] & {39{word_en_d1[1]}} |
				 tmp_decc_out[77:39] & {39{~word_en_d1[1]}});
	   reg_decc_in[38:0] = (decc_in_d1[38:0] & {39{word_en_d1[0]}} |
				tmp_decc_out[38:0] & {39{~word_en_d1[0]}});
	   
	   if (way_sel_d1[0]) way0_decc[set_d1] =  reg_decc_in;
	   if (way_sel_d1[1]) way1_decc[set_d1] =  reg_decc_in;
	   
	   //////////////////////////////////////////////////////////
	   // the store data gets reflected onto the read output bus
	   //////////////////////////////////////////////////////////

//           decc_out_tmp[155:0] = reg_decc_in[155:0];
// Store data is *not* reflected onto the read output bus in the physical implementation

	     decc_out_tmp[155:0] = 156'b0;
	   
	end // of write operation

      end
      
      else begin
	// no access
	 decc_out_tmp[155:0] = 156'b0;
      end
      
   end // of always block
   // Modeling wired-OR

// JC we don't have any flop in this level
//   assign decc_out[155:0] = decc_out_d1[155:0] | decc_read_in[155:0];   

   assign decc_out[155:0] = (acc_en_d1 & ~wr_en_d1) ? 156'bX : (keep_rd_out) ? 
			    (decc_out_d1[155:0] | decc_read_in[155:0]) : 
			    (decc_out_tmp[155:0] | decc_read_in[155:0]);
   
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
   
   always @(arst_l or fuse_clk1 or fuse_l2d_rid or fuse_l2d_wren or fuse_l2d_rden 
            or fuse_l2d_data_in or fuse_read_data_in 
	    or s_red_reg0 or s_red_reg1 or s_red_reg2 
	    or s_red_reg3 or s_red_reg4 or s_red_reg5) begin

      if (!arst_l) begin
         m_red_reg0[8:0] = 9'b0;
         m_red_reg1[8:0] = 9'b0;
         m_red_reg2[8:0] = 9'b0;
         m_red_reg3[8:0] = 9'b0;
         m_red_reg4[8:0] = 9'b0;
         m_red_reg5[8:0] = 9'b0;
      end

      if (arst_l && fuse_clk1) begin
      
      /////////////////////////////////
      // Write operation
      /////////////////////////////////
      
         if (fuse_l2d_wren) begin
	    case (fuse_l2d_rid) //selecting among the six registers
	      3'b101: m_red_reg0[8:0] = {s_red_reg0[7:0], fuse_l2d_data_in};// bottom odd row
	      3'b011: m_red_reg1[8:0] = {s_red_reg1[7:0], fuse_l2d_data_in};// bottom even row
	      3'b010: m_red_reg2[8:0] = {s_red_reg2[7:0], fuse_l2d_data_in};// bottom column
	      3'b100: m_red_reg3[8:0] = {s_red_reg3[7:0], fuse_l2d_data_in};// top odd row
	      3'b001: m_red_reg4[8:0] = {s_red_reg4[7:0], fuse_l2d_data_in};// top even row
	      3'b000: m_red_reg5[8:0] = {s_red_reg5[7:0], fuse_l2d_data_in};// top column
	      default: ;
	    endcase // case(fuse_l2d_rid)
         end // if (fuse_l2d_wren)
      
      /////////////////////////////////
      // Read operation
      /////////////////////////////////
      
//JC This is just temporary fix for read operation, rid = 3'b111 will turn on everything
         else if (fuse_l2d_rden) begin
		      m_red_reg0[8:0] = {s_red_reg0[7:0], fuse_read_data_in};
		      m_red_reg1[8:0] = {s_red_reg1[7:0], s_red_reg0[8]};
		      m_red_reg2[8:0] = {s_red_reg2[7:0], s_red_reg1[8]};
		      m_red_reg3[8:0] = {s_red_reg3[7:0], s_red_reg2[8]};
		      m_red_reg4[8:0] = {s_red_reg4[7:0], s_red_reg3[8]};
		      m_red_reg5[8:0] = {s_red_reg5[7:0], s_red_reg4[8]};
              end // if (fuse_l2d_rden)

      end // if (fuse_clk1)

   end // always @ (fuse_clk1 or...

//   always @(posedge efc_scdata_fuse_clk1) begin

   always @(arst_l or fuse_clk2 or fuse_l2d_rid or fuse_l2d_wren or fuse_l2d_rden 
	    or m_red_reg0 or m_red_reg1 or m_red_reg2 
	    or m_red_reg3 or m_red_reg4 or m_red_reg5) begin

      if (!arst_l) begin
         m_red_reg0[8:0] = 9'b0;
         m_red_reg1[8:0] = 9'b0;
         m_red_reg2[8:0] = 9'b0;
         m_red_reg3[8:0] = 9'b0;
         m_red_reg4[8:0] = 9'b0;
         m_red_reg5[8:0] = 9'b0;
      end

      if (fuse_clk2) begin
      
         if (fuse_l2d_wren) begin
	    case (fuse_l2d_rid) //selecting among the six registers
	      3'b101: s_red_reg0[8:0] = m_red_reg0[8:0];// bottom odd row
	      3'b011: s_red_reg1[8:0] = m_red_reg1[8:0];// bottom even row
	      3'b010: s_red_reg2[8:0] = m_red_reg2[8:0];// bottom column
	      3'b100: s_red_reg3[8:0] = m_red_reg3[8:0];// top odd row
	      3'b001: s_red_reg4[8:0] = m_red_reg4[8:0];// top even row
	      3'b000: s_red_reg5[8:0] = m_red_reg5[8:0];// top column
	     default: ;
	    endcase // case(fuse_l2d_rid)
         end // if (fuse_l2d_wren)
         else if (fuse_l2d_rden) begin
	        s_red_reg0[8:0] = m_red_reg0[8:0];// bottom odd row
	        s_red_reg1[8:0] = m_red_reg1[8:0];// bottom even row
	        s_red_reg2[8:0] = m_red_reg2[8:0];// bottom column
	        s_red_reg3[8:0] = m_red_reg3[8:0];// top odd row
	        s_red_reg4[8:0] = m_red_reg4[8:0];// top even row
	      	s_red_reg5[8:0] = m_red_reg5[8:0];// top column
              end // if (fuse_l2d_rden)

      end // if (fuse_clk2)

   end // always @ (fuse_clk2 or...
   
endmodule // bw_r_l2d_32k


// ---- bw_r_l2d_rep_bot moved verbatim from bw_r_l2d_rep_bot.v ----
// ========== Copyright Header Begin ==========================================
// 
// OpenSPARC T1 Processor File: bw_r_l2d_rep_bot.v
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
   
   ///////////////////////////////////////////////////////////////////////
   // Non-inverting Buffers
   ///////////////////////////////////////////////////////////////////////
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
   
   ///////////////////////////////////////////////////////////////////////
   // Inverting Buffers
   ///////////////////////////////////////////////////////////////////////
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



// ---- bw_r_l2d_rep_top moved verbatim from bw_r_l2d_rep_top.v ----
// ========== Copyright Header Begin ==========================================
// 
// OpenSPARC T1 Processor File: bw_r_l2d_rep_top.v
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
      
   ///////////////////////////////////////////////////////////////////////
   // Inverting Buffers
   ///////////////////////////////////////////////////////////////////////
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
