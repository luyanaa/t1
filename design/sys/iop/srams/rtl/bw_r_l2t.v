`include "t1_l2_geometry.vh"
// ========== Copyright Header Begin ==========================================
//
// OpenSPARC T1 Processor File: bw_r_l2t.v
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
// Thin wrapper: protocol core and the internal bw_r_l2t_subbank module
// hierarchy live in t1mem_l2t_core (F9 family).  Port list, widths and
// directions are unchanged from the pre-conversion wrapper.
module bw_r_l2t( /*AUTOARG*/
   // Outputs
   so, l2t_fuse_repair_value, l2t_fuse_repair_en, way_sel, way_sel_1,
   tag_way0, tag_way1, tag_way2, tag_way3, tag_way4, tag_way5,
   tag_way6, tag_way7, tag_way8, tag_way9, tag_way10, tag_way11,
`ifdef L2_GEOM_PRESET_TARGET
   tag_way12, tag_way13, tag_way14, tag_way15,
`endif
   // Inputs
   index, bist_index, rd_en, bist_rd_en, way, bist_way, wr_en,
   bist_wr_en, wrdata0, bist_wrdata0, wrdata1, bist_wrdata1,
   lkup_tag_d1, rclk, fuse_l2t_wren, fuse_l2t_rid,
   fuse_l2t_repair_value, fuse_l2t_repair_en, efc_sctag_fuse_clk1,
   rst_tri_en, si, se, arst_l, sehold
   );

// select xbar

input	[9:0]	index ; // from addrdp
input	[9:0]	bist_index ; // BIST INPUT


input		rd_en ;  // enable from arbctl is speculatively asserted.
input		bist_rd_en ; // BIST INPUT

input	[`L2_WAY_HI:0]	way; // way for a fill/tag write
input	[`L2_WAY_HI:0]	bist_way;// BIST INPUT

input	 	wr_en; // on a fill in px2 or a diag/tecc write.
input		bist_wr_en ; // BIST INPUT

input	[27:0]	wrdata0 ; // wr tag
input	[7:0]	bist_wrdata0 ; // wr tag
input	[27:0]	wrdata1 ; // wr tag
input	[7:0]	bist_wrdata1 ; // wr tag

input	[27:1]	lkup_tag_d1 ; //ecc bits are appended to this tag.

input		rclk;

// input	[3:0]	tag_stm ;  ?? may not be needed.


input          fuse_l2t_wren;          //redundancy reg wr enable, qualified
input [5:0]    fuse_l2t_rid;           //redundancy register id <5:2> == subbank, <1:0> determines row/col red.
input [6:0]    fuse_l2t_repair_value;  //data in for redundancy register
input [1:0]    fuse_l2t_repair_en;     //enable bits to turn on redundancy
input	       efc_sctag_fuse_clk1;




input		rst_tri_en;
input 		si, se;
output 		so;
input		arst_l;
input		sehold;

output  [6:0]    l2t_fuse_repair_value;  //data out for redundancy register
output  [1:0]    l2t_fuse_repair_en;     //enable bits out

output	[`L2_WAY_HI:0]	way_sel; // compare outputs
output	[`L2_WAY_HI:0]	way_sel_1; // compare outputs

output	[27:0] tag_way0;
output	[27:0] tag_way1;
output	[27:0] tag_way2;
output	[27:0] tag_way3;
output	[27:0] tag_way4;
output	[27:0] tag_way5;
output	[27:0] tag_way6;
output	[27:0] tag_way7;
output	[27:0] tag_way8;
output	[27:0] tag_way9;
output	[27:0] tag_way10;
output	[27:0] tag_way11;
`ifdef L2_GEOM_PRESET_TARGET
output	[27:0] tag_way12;
output	[27:0] tag_way13;
output	[27:0] tag_way14;
output	[27:0] tag_way15;
`endif

   t1mem_l2t_core core (
      .so(so),
      .l2t_fuse_repair_value(l2t_fuse_repair_value),
      .l2t_fuse_repair_en(l2t_fuse_repair_en),
      .way_sel(way_sel),
      .way_sel_1(way_sel_1),
      .tag_way0(tag_way0),
      .tag_way1(tag_way1),
      .tag_way2(tag_way2),
      .tag_way3(tag_way3),
      .tag_way4(tag_way4),
      .tag_way5(tag_way5),
      .tag_way6(tag_way6),
      .tag_way7(tag_way7),
      .tag_way8(tag_way8),
      .tag_way9(tag_way9),
      .tag_way10(tag_way10),
      .tag_way11(tag_way11),
`ifdef L2_GEOM_PRESET_TARGET
      .tag_way12(tag_way12),
      .tag_way13(tag_way13),
      .tag_way14(tag_way14),
      .tag_way15(tag_way15),
`endif
      .index(index),
      .bist_index(bist_index),
      .rd_en(rd_en),
      .bist_rd_en(bist_rd_en),
      .way(way),
      .bist_way(bist_way),
      .wr_en(wr_en),
      .bist_wr_en(bist_wr_en),
      .wrdata0(wrdata0),
      .bist_wrdata0(bist_wrdata0),
      .wrdata1(wrdata1),
      .bist_wrdata1(bist_wrdata1),
      .lkup_tag_d1(lkup_tag_d1),
      .rclk(rclk),
      .fuse_l2t_wren(fuse_l2t_wren),
      .fuse_l2t_rid(fuse_l2t_rid),
      .fuse_l2t_repair_value(fuse_l2t_repair_value),
      .fuse_l2t_repair_en(fuse_l2t_repair_en),
      .efc_sctag_fuse_clk1(efc_sctag_fuse_clk1),
      .rst_tri_en(rst_tri_en),
      .si(si),
      .se(se),
      .arst_l(arst_l),
      .sehold(sehold)
   );

endmodule
