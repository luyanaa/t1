`include "t1_l2_geometry.vh"
// ========== Copyright Header Begin ==========================================
//
// OpenSPARC T1 Processor File: t1mem_l2t_core_fpga.v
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
// FPGA inference model for the L2 tag array stack (6 subbanks x 2 ways
// x 1024 entries x 28b, plus fuse/redundancy registers).
//
// Round 29 (TODO 7.3): alternative implementation of the t1mem_l2t_core
// interface (including the bw_r_l2t_subbank submodule hierarchy the unit
// bench probes), written for FPGA memory-primitive inference.
//
// *** NEVER compile this file together with
// *** design/sys/iop/srams/rtl/t1mem_l2t_core.v - same module names
// *** (t1mem_l2t_core and bw_r_l2t_subbank), alternative implementation.
// *** Simulation regression uses the behavioral core; FPGA synthesis flists
// *** substitute this file.
//
// Cycle-visible contract reproduced exactly (see
// port/tb/t1mem/COLLISION_TRUTH.md and port/SRAM_SEMANTICS_MAP.md):
//   - inputs capture at posedge rclk into _d1 pipeline registers, frozen
//     while sehold is asserted; BIST enables override index/way/rden/wren;
//   - the array read result for the request captured at an edge is
//     registered into the tag_way*/way_sel outputs at the NEXT posedge;
//     lkup_tag_d1 is sampled live at that output-register edge and the
//     compare ignores tag bit 0, exactly as the behavioral model;
//   - a write request overwrites the full 28-bit tag (way 0/1 selected by
//     the 2-bit per-subbank way code; 00/11 write nothing) and is
//     qualified by the CURRENT rst_tri_en input;
//   - read-during-write on the same index is architecturally unreachable
//     (sctag_arbctl launches tag read and write mutually exclusively),
//     and the behavioral combinational X-then-negedge-0 sequence is
//     reproduced at the cycle-visible outputs: normal collision resolves
//     to 0 on the registered outputs, rst_tri_en collision leaves them X;
//   - write/no-op cycles clear the read-side outputs to 0 (precharge);
//     ren_d1=0 zeroes the response one cycle later (zeroing, not hold);
//   - fuse/redundancy registers: efc_sctag_fuse_clk1 posedge write of the
//     selected subbank/row register; arst_l low clears them immediately;
//     the top combinational select drives l2t_fuse_repair_{value,en}.
//
// Re-engineered into synchronous inference-friendly structures:
//   - every tag array is a single always @(posedge rclk) with one write
//     port and one registered read port (simple dual-port RAM / BRAM
//     template).  The behavioral negedge write + combinational
//     multi-driver temp_tag blocks are replaced by a single synchronous
//     single-port-per-way array whose write uses the request being
//     captured (no read-modify-write is needed: tags are full-word);
//   - the behavioral "comb read -> negedge write clears temp" sequence is
//     collapsed to a synchronous temp_tag expression gated by the
//     captured rst_tri_en (tri_d1);
//   - level-sensitive / blocking fuse always blocks are replaced by
//     posedge-fclk1 FFs with asynchronous negedge arst_l clear.
//
// Intentional divergences from the behavioral core (documented in
// port/fpga/mem/spec_l2t.txt with hardware-contract justification):
//   - the behavioral nonblocking/blocking collision time-share drives
//     temp_tag_way*=X during the high phase and 0 after the negedge when
//     rst_tri_en=0; the synchronous model has no half-cycle write, so the
//     registered output (0) is produced directly and the high-phase
//     internal probe differs while the cycle-visible output does not;
//   - internal array-probe keyed lines (WR_HI_BEFORE_NEG, COLL_HI_TEMP)
//     observe the array/temp state at the capture half-cycle; the write
//     has already landed at that posedge in the synchronous model;
//   - RTL_L2_POR_INIT array clear is NOT reproduced (arrays are never
//     initial-initialized here); only pipeline/control/output registers
//     are configuration-initialized to 0.  Unit-bench lines that read
//     never-written entries therefore observe X instead of the
//     simulation-only RTL_L2_POR_INIT zero;
//   - behavioral $display diagnostics for X/way-encoding checks are
//     dropped (X does not exist in synthesis; non-keyed noise).
////////////////////////////////////////////////////////////////////////

module t1mem_l2t_core( /*AUTOARG*/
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

input          fuse_l2t_wren;          //redundancy reg wr enable, qualified
input [5:0]    fuse_l2t_rid;           //rid <5:2> == subbank, <1:0> row/col
input [6:0]    fuse_l2t_repair_value;
input [1:0]    fuse_l2t_repair_en;
input	       efc_sctag_fuse_clk1;

input		rst_tri_en;
input 		si, se;
output 		so;
input		arst_l;
input		sehold;

output  [6:0]    l2t_fuse_repair_value;
output  [1:0]    l2t_fuse_repair_en;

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

reg	[27:0]	wrdata0_d1_l, wrdata1_d1_l ;
wire	[`L2_WAY_HI:0]	gbl_red_bank_id;
reg	[6:0]	l2t_fuse_repair_value;
reg	[1:0]	l2t_fuse_repair_en;

wire	[6:0]	red_reg_q_ab, red_reg_q_89, red_reg_q_67, red_reg_q_45 ;
wire	[6:0]	red_reg_q_01, red_reg_q_23;
wire	[1:0]	red_reg_enq_ab, red_reg_enq_89, red_reg_enq_67, red_reg_enq_45 ;
wire	[1:0]	red_reg_enq_01, red_reg_enq_23;
wire	[`L2_TAG_SUBBANKS-1:0]	wr_en_subbank;
wire	[6:0]	red_reg_q_cd, red_reg_q_ef;
wire	[1:0]	red_reg_enq_cd, red_reg_enq_ef;
wire	[27:0]	tag_wrdata0_px2, tag_wrdata1_px2 ;

// FPGA configuration-initialized pipeline data registers (never arrays).
initial begin
   wrdata0_d1_l = 28'b0;
   wrdata1_d1_l = 28'b0;
end

assign  tag_wrdata0_px2 = ( bist_wr_en ) ?  { bist_wrdata0[3:0],
                                          {3{bist_wrdata0[7:0]}} } : wrdata0;

assign  tag_wrdata1_px2 = ( bist_wr_en ) ?  { bist_wrdata1[3:0],
                                          {3{bist_wrdata1[7:0]}} } : wrdata1;

// Next captured write data (inverted, sehold recirculates).  The array
// write fires on the same posedge as the request capture, so the
// synchronous model consumes the next value directly (equivalent to the
// behavioral negedge seeing the freshly captured _d1 register).
wire [27:0] wrdata0_d1_l_nxt = (sehold) ? wrdata0_d1_l : ~tag_wrdata0_px2 ;
wire [27:0] wrdata1_d1_l_nxt = (sehold) ? wrdata1_d1_l : ~tag_wrdata1_px2 ;

always @(posedge rclk) begin
	wrdata0_d1_l <= wrdata0_d1_l_nxt ;
	wrdata1_d1_l <= wrdata1_d1_l_nxt ;
end

assign		way_sel_1 = way_sel ;

assign gbl_red_bank_id[0] = ( fuse_l2t_rid[5:2] == 4'd0) ;
assign gbl_red_bank_id[1] = ( fuse_l2t_rid[5:2] == 4'd1) ;
assign gbl_red_bank_id[2] = ( fuse_l2t_rid[5:2] == 4'd2) ;
assign gbl_red_bank_id[3] = ( fuse_l2t_rid[5:2] == 4'd3) ;
assign gbl_red_bank_id[4] = ( fuse_l2t_rid[5:2] == 4'd4) ;
assign gbl_red_bank_id[5] = ( fuse_l2t_rid[5:2] == 4'd5) ;
assign gbl_red_bank_id[6] = ( fuse_l2t_rid[5:2] == 4'd6) ;
assign gbl_red_bank_id[7] = ( fuse_l2t_rid[5:2] == 4'd7) ;
assign gbl_red_bank_id[8] = ( fuse_l2t_rid[5:2] == 4'd8) ;
assign gbl_red_bank_id[9] = ( fuse_l2t_rid[5:2] == 4'd9) ;
assign gbl_red_bank_id[10] = ( fuse_l2t_rid[5:2] == 4'd10) ;
assign gbl_red_bank_id[11] = ( fuse_l2t_rid[5:2] == 4'd11) ;
`ifdef L2_GEOM_PRESET_TARGET
assign gbl_red_bank_id[12] = ( fuse_l2t_rid[5:2] == 4'd12) ;
assign gbl_red_bank_id[13] = ( fuse_l2t_rid[5:2] == 4'd13) ;
assign gbl_red_bank_id[14] = ( fuse_l2t_rid[5:2] == 4'd14) ;
assign gbl_red_bank_id[15] = ( fuse_l2t_rid[5:2] == 4'd15) ;
`endif

assign  wr_en_subbank[0] = fuse_l2t_wren;
assign  wr_en_subbank[1] = fuse_l2t_wren;
assign  wr_en_subbank[2] = fuse_l2t_wren;
assign  wr_en_subbank[3] = fuse_l2t_wren;
assign  wr_en_subbank[4] = fuse_l2t_wren;
assign  wr_en_subbank[5] = fuse_l2t_wren;
`ifdef L2_GEOM_PRESET_TARGET
assign  wr_en_subbank[6] = fuse_l2t_wren;
assign  wr_en_subbank[7] = fuse_l2t_wren;
`endif

always @(*) begin
  {l2t_fuse_repair_en[1:0], l2t_fuse_repair_value[6:0]} = 9'b0;
  if (gbl_red_bank_id[0] | gbl_red_bank_id[1])
    {l2t_fuse_repair_en[1:0], l2t_fuse_repair_value[6:0]} =
      {red_reg_enq_01[1:0], red_reg_q_01[6:0]};
  else if (gbl_red_bank_id[2] | gbl_red_bank_id[3])
    {l2t_fuse_repair_en[1:0], l2t_fuse_repair_value[6:0]} =
      {red_reg_enq_23[1:0], red_reg_q_23[6:0]};
  else if (gbl_red_bank_id[4] | gbl_red_bank_id[5])
    {l2t_fuse_repair_en[1:0], l2t_fuse_repair_value[6:0]} =
      {red_reg_enq_45[1:0], red_reg_q_45[6:0]};
  else if (gbl_red_bank_id[6] | gbl_red_bank_id[7])
    {l2t_fuse_repair_en[1:0], l2t_fuse_repair_value[6:0]} =
      {red_reg_enq_67[1:0], red_reg_q_67[6:0]};
  else if (gbl_red_bank_id[8] | gbl_red_bank_id[9])
    {l2t_fuse_repair_en[1:0], l2t_fuse_repair_value[6:0]} =
      {red_reg_enq_89[1:0], red_reg_q_89[6:0]};
  else if (gbl_red_bank_id[10] | gbl_red_bank_id[11])
    {l2t_fuse_repair_en[1:0], l2t_fuse_repair_value[6:0]} =
      {red_reg_enq_ab[1:0], red_reg_q_ab[6:0]};
`ifdef L2_GEOM_PRESET_TARGET
  else if (gbl_red_bank_id[12] | gbl_red_bank_id[13])
    {l2t_fuse_repair_en[1:0], l2t_fuse_repair_value[6:0]} =
      {red_reg_enq_cd[1:0], red_reg_q_cd[6:0]};
  else if (gbl_red_bank_id[14] | gbl_red_bank_id[15])
    {l2t_fuse_repair_en[1:0], l2t_fuse_repair_value[6:0]} =
      {red_reg_enq_ef[1:0], red_reg_q_ef[6:0]};
`endif
end

 bw_r_l2t_subbank 	subbank01(/*AUTOINST*/
                              .sout     (),
                              .wayselect0(way_sel[0]),
                              .wayselect1(way_sel[1]),
                              .tag_way0 (tag_way0[27:0]),
                              .tag_way1 (tag_way1[27:0]),
                              .red_reg_q_array2(red_reg_q_01[6:0]),
                              .red_reg_enq_array2(red_reg_enq_01[1:0]),
                              .index    (index[9:0]),
                              .bist_index(bist_index[9:0]),
                              .wr_en    (wr_en),
                              .bist_wr_en(bist_wr_en),
                              .rd_en    (rd_en),
                              .bist_rd_en(bist_rd_en),
                              .way      (way[1:0]),
                              .bist_way (bist_way[1:0]),
                              .wd_b_l   (wrdata0_d1_l_nxt[27:0]),
                              .lkuptag  (lkup_tag_d1[27:1]),
                              .rclk     (rclk),
                              .sehold   (sehold),
                              .se       (se),
                              .sin      (),
                              .rst_tri_en(rst_tri_en),
                              .arst_l   (arst_l),
                              .gbl_red_rid(fuse_l2t_rid[1:0]),
                              .gbl_red_reg_en(fuse_l2t_repair_en[1:0]),
                              .gbl_red_reg_d(fuse_l2t_repair_value[6:0]),
                              .fclk1    (efc_sctag_fuse_clk1),
                              .gbl_red_bank_id_top(gbl_red_bank_id[0]),
                              .gbl_red_bank_id_bottom(gbl_red_bank_id[1]),
                              .gbl_red_wr_en(wr_en_subbank[0]));

 bw_r_l2t_subbank 	subbank45(/*AUTOINST*/
                              .sout     (),
                              .wayselect0(way_sel[4]),
                              .wayselect1(way_sel[5]),
                              .tag_way0 (tag_way4[27:0]),
                              .tag_way1 (tag_way5[27:0]),
                              .red_reg_q_array2(red_reg_q_45[6:0]),
                              .red_reg_enq_array2(red_reg_enq_45[1:0]),
                              .index    (index[9:0]),
                              .bist_index(bist_index[9:0]),
                              .wr_en    (wr_en),
                              .bist_wr_en(bist_wr_en),
                              .rd_en    (rd_en),
                              .bist_rd_en(bist_rd_en),
                              .way      (way[5:4]),
                              .bist_way (bist_way[5:4]),
                              .wd_b_l   (wrdata0_d1_l_nxt[27:0]),
                              .lkuptag  (lkup_tag_d1[27:1]),
                              .rclk     (rclk),
                              .sehold   (sehold),
                              .se       (se),
                              .sin      (),
                              .rst_tri_en(rst_tri_en),
                              .arst_l   (arst_l),
                              .gbl_red_rid(fuse_l2t_rid[1:0]),
                              .gbl_red_reg_en(fuse_l2t_repair_en[1:0]),
                              .gbl_red_reg_d(fuse_l2t_repair_value[6:0]),
                              .fclk1    (efc_sctag_fuse_clk1),
                              .gbl_red_bank_id_top(gbl_red_bank_id[4]),
                              .gbl_red_bank_id_bottom(gbl_red_bank_id[5]),
                              .gbl_red_wr_en(wr_en_subbank[1]));

 bw_r_l2t_subbank 	subbank89(/*AUTOINST*/
                              .sout     (),
                              .wayselect0(way_sel[8]),
                              .wayselect1(way_sel[9]),
                              .tag_way0 (tag_way8[27:0]),
                              .tag_way1 (tag_way9[27:0]),
                              .red_reg_q_array2(red_reg_q_89[6:0]),
                              .red_reg_enq_array2(red_reg_enq_89[1:0]),
                              .index    (index[9:0]),
                              .bist_index(bist_index[9:0]),
                              .wr_en    (wr_en),
                              .bist_wr_en(bist_wr_en),
                              .rd_en    (rd_en),
                              .bist_rd_en(bist_rd_en),
                              .way      (way[9:8]),
                              .bist_way (bist_way[9:8]),
                              .wd_b_l   (wrdata0_d1_l_nxt[27:0]),
                              .lkuptag  (lkup_tag_d1[27:1]),
                              .rclk     (rclk),
                              .sehold   (sehold),
                              .se       (se),
                              .sin      (),
                              .rst_tri_en(rst_tri_en),
                              .arst_l   (arst_l),
                              .gbl_red_rid(fuse_l2t_rid[1:0]),
                              .gbl_red_reg_en(fuse_l2t_repair_en[1:0]),
                              .gbl_red_reg_d(fuse_l2t_repair_value[6:0]),
                              .fclk1    (efc_sctag_fuse_clk1),
                              .gbl_red_bank_id_top(gbl_red_bank_id[8]),
                              .gbl_red_bank_id_bottom(gbl_red_bank_id[9]),
                              .gbl_red_wr_en(wr_en_subbank[2]));

 bw_r_l2t_subbank 	subbank23(/*AUTOINST*/
                              .sout     (),
                              .wayselect0(way_sel[2]),
                              .wayselect1(way_sel[3]),
                              .tag_way0 (tag_way2[27:0]),
                              .tag_way1 (tag_way3[27:0]),
                              .red_reg_q_array2(red_reg_q_23[6:0]),
                              .red_reg_enq_array2(red_reg_enq_23[1:0]),
                              .index    (index[9:0]),
                              .bist_index(bist_index[9:0]),
                              .wr_en    (wr_en),
                              .bist_wr_en(bist_wr_en),
                              .rd_en    (rd_en),
                              .bist_rd_en(bist_rd_en),
                              .way      (way[3:2]),
                              .bist_way (bist_way[3:2]),
                              .wd_b_l   (wrdata1_d1_l_nxt[27:0]),
                              .lkuptag  (lkup_tag_d1[27:1]),
                              .rclk     (rclk),
                              .sehold   (sehold),
                              .se       (se),
                              .sin      (),
                              .rst_tri_en(rst_tri_en),
                              .arst_l   (arst_l),
                              .gbl_red_rid(fuse_l2t_rid[1:0]),
                              .gbl_red_reg_en(fuse_l2t_repair_en[1:0]),
                              .gbl_red_reg_d(fuse_l2t_repair_value[6:0]),
                              .fclk1    (efc_sctag_fuse_clk1),
                              .gbl_red_bank_id_top(gbl_red_bank_id[2]),
                              .gbl_red_bank_id_bottom(gbl_red_bank_id[3]),
                              .gbl_red_wr_en(wr_en_subbank[3]));

 bw_r_l2t_subbank       subbank67(/*AUTOINST*/
                                  .sout (),
                                  .wayselect0(way_sel[6]),
                                  .wayselect1(way_sel[7]),
                                  .tag_way0(tag_way6[27:0]),
                                  .tag_way1(tag_way7[27:0]),
                                  .red_reg_q_array2(red_reg_q_67[6:0]),
                                  .red_reg_enq_array2(red_reg_enq_67[1:0]),
                                  .index(index[9:0]),
                                  .bist_index(bist_index[9:0]),
                                  .wr_en(wr_en),
                                  .bist_wr_en(bist_wr_en),
                                  .rd_en(rd_en),
                                  .bist_rd_en(bist_rd_en),
                                  .way  (way[7:6]),
                                  .bist_way(bist_way[7:6]),
                                  .wd_b_l(wrdata1_d1_l_nxt[27:0]),
                                  .lkuptag(lkup_tag_d1[27:1]),
                                  .rclk (rclk),
                                  .sehold(sehold),
                                  .se   (se),
                                  .sin  (),
                                  .rst_tri_en(rst_tri_en),
                                  .arst_l(arst_l),
                                  .gbl_red_rid(fuse_l2t_rid[1:0]),
                                  .gbl_red_reg_en(fuse_l2t_repair_en[1:0]),
                                  .gbl_red_reg_d(fuse_l2t_repair_value[6:0]),
                                  .fclk1(efc_sctag_fuse_clk1),
                                  .gbl_red_bank_id_top(gbl_red_bank_id[6]),
                                  .gbl_red_bank_id_bottom(gbl_red_bank_id[7]),
                                  .gbl_red_wr_en(wr_en_subbank[4]));

 bw_r_l2t_subbank       subbankab(/*AUTOINST*/
                                  .sout (),
                                  .wayselect0(way_sel[10]),
                                  .wayselect1(way_sel[11]),
                                  .tag_way0(tag_way10[27:0]),
                                  .tag_way1(tag_way11[27:0]),
                                  .red_reg_q_array2(red_reg_q_ab[6:0]),
                                  .red_reg_enq_array2(red_reg_enq_ab[1:0]),
                                  .index(index[9:0]),
                                  .bist_index(bist_index[9:0]),
                                  .wr_en(wr_en),
                                  .bist_wr_en(bist_wr_en),
                                  .rd_en(rd_en),
                                  .bist_rd_en(bist_rd_en),
                                  .way  (way[11:10]),
                                  .bist_way(bist_way[11:10]),
                                  .wd_b_l(wrdata1_d1_l_nxt[27:0]),
                                  .lkuptag(lkup_tag_d1[27:1]),
                                  .rclk (rclk),
                                  .sehold(sehold),
                                  .se   (se),
                                  .sin  (),
                                  .rst_tri_en(rst_tri_en),
                                  .arst_l(arst_l),
                                  .gbl_red_rid(fuse_l2t_rid[1:0]),
                                  .gbl_red_reg_en(fuse_l2t_repair_en[1:0]),
                                  .gbl_red_reg_d(fuse_l2t_repair_value[6:0]),
                                  .fclk1(efc_sctag_fuse_clk1),
                                  .gbl_red_bank_id_top(gbl_red_bank_id[10]),
                                  .gbl_red_bank_id_bottom(gbl_red_bank_id[11]),
                                  .gbl_red_wr_en(wr_en_subbank[5]));
`ifdef L2_GEOM_PRESET_TARGET
 bw_r_l2t_subbank 	subbankcd(/*AUTOINST*/
                              // Outputs
                              .sout     (),
                              .wayselect0(way_sel[12]),
                              .wayselect1(way_sel[13]),
                              .tag_way0 (tag_way12[27:0]),
                              .tag_way1 (tag_way13[27:0]),
                              .red_reg_q_array2(red_reg_q_cd[6:0]),
                              .red_reg_enq_array2(red_reg_enq_cd[1:0]),
                              // Inputs
                              .index    (index[9:0]),
                              .bist_index(bist_index[9:0]),
                              .wr_en    (wr_en),
                              .bist_wr_en(bist_wr_en),
                              .rd_en    (rd_en),
                              .bist_rd_en(bist_rd_en),
                              .way      (way[13:12]),
                              .bist_way (bist_way[13:12]),
                              .wd_b_l   (wrdata0_d1_l_nxt[27:0]),
                              .lkuptag  (lkup_tag_d1[27:1]),
                              .rclk     (rclk),
                              .sehold   (sehold),
                              .se       (se),
                              .sin      (),
                              .rst_tri_en(rst_tri_en),
                              .arst_l   (arst_l),
                              .gbl_red_rid(fuse_l2t_rid[1:0]),
                              .gbl_red_reg_en(fuse_l2t_repair_en[1:0]),
                              .gbl_red_reg_d(fuse_l2t_repair_value[6:0]),
                              .fclk1    (efc_sctag_fuse_clk1),
                              .gbl_red_bank_id_top(gbl_red_bank_id[12]),
                              .gbl_red_bank_id_bottom(gbl_red_bank_id[13]),
                              .gbl_red_wr_en(wr_en_subbank[6]));
 bw_r_l2t_subbank 	subbankef(/*AUTOINST*/
                              // Outputs
                              .sout     (),
                              .wayselect0(way_sel[14]),
                              .wayselect1(way_sel[15]),
                              .tag_way0 (tag_way14[27:0]),
                              .tag_way1 (tag_way15[27:0]),
                              .red_reg_q_array2(red_reg_q_ef[6:0]),
                              .red_reg_enq_array2(red_reg_enq_ef[1:0]),
                              // Inputs
                              .index    (index[9:0]),
                              .bist_index(bist_index[9:0]),
                              .wr_en    (wr_en),
                              .bist_wr_en(bist_wr_en),
                              .rd_en    (rd_en),
                              .bist_rd_en(bist_rd_en),
                              .way      (way[15:14]),
                              .bist_way (bist_way[15:14]),
                              .wd_b_l   (wrdata1_d1_l_nxt[27:0]),
                              .lkuptag  (lkup_tag_d1[27:1]),
                              .rclk     (rclk),
                              .sehold   (sehold),
                              .se       (se),
                              .sin      (),
                              .rst_tri_en(rst_tri_en),
                              .arst_l   (arst_l),
                              .gbl_red_rid(fuse_l2t_rid[1:0]),
                              .gbl_red_reg_en(fuse_l2t_repair_en[1:0]),
                              .gbl_red_reg_d(fuse_l2t_repair_value[6:0]),
                              .fclk1    (efc_sctag_fuse_clk1),
                              .gbl_red_bank_id_top(gbl_red_bank_id[14]),
                              .gbl_red_bank_id_bottom(gbl_red_bank_id[15]),
                              .gbl_red_wr_en(wr_en_subbank[7]));
`endif


endmodule


// FPGA inference subbank: synchronous single read/write port per way
// array, registered read data, registered outputs.
module	bw_r_l2t_subbank(/*AUTOARG*/
   // Outputs
   sout, wayselect0, wayselect1, tag_way0, tag_way1,
   red_reg_q_array2, red_reg_enq_array2,
   // Inputs
   index, bist_index, wr_en, bist_wr_en, rd_en, bist_rd_en, way,
   bist_way, wd_b_l, lkuptag, rclk, sehold, se, sin, rst_tri_en,
   arst_l, gbl_red_rid, gbl_red_reg_en, gbl_red_reg_d, fclk1,
   gbl_red_bank_id_top, gbl_red_bank_id_bottom, gbl_red_wr_en
   );

input	[9:0]	index;
input	[9:0]	bist_index;
input		wr_en;
input		bist_wr_en;
input		rd_en;
input		bist_rd_en;
input	[1:0]	way;
input	[1:0]	bist_way;

input	[27:0]	wd_b_l ; //inverted data
input	[27:1]	lkuptag; //live, not flopped here

input		rclk;
input		sehold;
input		se;
input		sin;
input		rst_tri_en;

input		arst_l;  // redundancy registers
input	[1:0]	gbl_red_rid;
input	[1:0]	gbl_red_reg_en;
input	[6:0]	gbl_red_reg_d;
input		fclk1;
input		gbl_red_bank_id_top;
input		gbl_red_bank_id_bottom;
input		gbl_red_wr_en ;

output 		sout;
output		wayselect0;
output		wayselect1;
output	[27:0]	tag_way0 ;
output	[27:0]	tag_way1 ;
output	[6:0]	red_reg_q_array2;
output	[1:0]	red_reg_enq_array2;

reg		wayselect0;
reg		wayselect1;
reg	[27:0]	tag_way0, tag_way1;
reg	[27:0]	way0_rdata, way1_rdata;

reg	[9:0]	index_d1;
reg	[1:0]	way_d1;
reg		wren_d1, rden_d1 ;
reg		tri_d1;

// The tag arrays the unit bench probes hierarchically (way0/way1).  They
// are never initial-initialized.
reg	[27:0]	way0[1023:0] ;
reg	[27:0]	way1[1023:0] ;

// Redundancy registers (control state; async-cleared by arst_l).
reg    [7:0]   rid_subbank0_reg0 ;
reg    [7:0]   rid_subbank0_reg1 ;
reg    [8:0]   rid_subbank0_reg2 ;
reg    [8:0]   rid_subbank0_reg3 ;
reg    [7:0]   rid_subbank1_reg0 ;
reg    [7:0]   rid_subbank1_reg1 ;
reg    [8:0]   rid_subbank1_reg2 ;
reg    [8:0]   rid_subbank1_reg3 ;

reg [1:0]	red_reg_enq_array2;
reg [6:0]	red_reg_q_array2;
wire	[3:0]	red_reg;

// FPGA configuration-initialized pipeline / control / output registers.
initial begin
   wayselect0   = 1'b0;
   wayselect1   = 1'b0;
   tag_way0     = 28'b0;
   tag_way1     = 28'b0;
   way0_rdata   = 28'b0;
   way1_rdata   = 28'b0;
   index_d1     = 10'b0;
   way_d1       = 2'b0;
   wren_d1      = 1'b0;
   rden_d1      = 1'b0;
   tri_d1       = 1'b0;
end

////////////////////////////
// REDUNDANCY LOGIC
////////////////////////////
assign	red_reg = { gbl_red_bank_id_top, gbl_red_bank_id_bottom, gbl_red_rid[1:0] };

// Synchronous fusion register write + asynchronous arst_l clear
// (behavioral always @(posedge fclk1 or arst_l) restructured).
always	@(posedge fclk1 or negedge arst_l) begin
	if(!arst_l) begin
		rid_subbank0_reg0 <= 8'b0 ;
		rid_subbank0_reg1 <= 8'b0 ;
		rid_subbank0_reg2 <= 9'b0 ;
		rid_subbank0_reg3 <= 9'b0 ;
		rid_subbank1_reg0 <= 8'b0 ;
		rid_subbank1_reg1 <= 8'b0 ;
		rid_subbank1_reg2 <= 9'b0 ;
		rid_subbank1_reg3 <= 9'b0 ;
	end
	 else if(gbl_red_wr_en) begin
                case(red_reg)
                4'b1000: rid_subbank0_reg0 <= {gbl_red_reg_d[5:0], gbl_red_reg_en[1:0]};
                4'b1001: rid_subbank0_reg1 <= {gbl_red_reg_d[5:0], gbl_red_reg_en[1:0]};
                4'b1010: rid_subbank0_reg2 <= {gbl_red_reg_d[6:0], gbl_red_reg_en[1:0]};
                4'b1011: rid_subbank0_reg3 <= {gbl_red_reg_d[6:0], gbl_red_reg_en[1:0]};
                4'b0100: rid_subbank1_reg0 <= {gbl_red_reg_d[5:0], gbl_red_reg_en[1:0]};
                4'b0101: rid_subbank1_reg1 <= {gbl_red_reg_d[5:0], gbl_red_reg_en[1:0]};
                4'b0110: rid_subbank1_reg2 <= {gbl_red_reg_d[6:0], gbl_red_reg_en[1:0]};
                4'b0111: rid_subbank1_reg3 <= {gbl_red_reg_d[6:0], gbl_red_reg_en[1:0]};
                default: ; // Do nothing
                endcase
        end
end

always @(*) begin
                case(red_reg)
                4'b1000:
                { red_reg_q_array2, red_reg_enq_array2 }  = {1'b0,rid_subbank0_reg0};
                4'b1001:
                { red_reg_q_array2, red_reg_enq_array2 }  = {1'b0,rid_subbank0_reg1};
                4'b1010:
                { red_reg_q_array2, red_reg_enq_array2 }  = rid_subbank0_reg2;
                4'b1011:
                { red_reg_q_array2, red_reg_enq_array2 }  = rid_subbank0_reg3;
                4'b0100:
                { red_reg_q_array2, red_reg_enq_array2 }  = {1'b0,rid_subbank1_reg0};
                4'b0101:
                { red_reg_q_array2, red_reg_enq_array2 }  = {1'b0,rid_subbank1_reg1};
                4'b0110:
                { red_reg_q_array2, red_reg_enq_array2 }  = rid_subbank1_reg2;
                4'b0111:
                { red_reg_q_array2, red_reg_enq_array2 }  = rid_subbank1_reg3;
                default:
                { red_reg_q_array2, red_reg_enq_array2 }  = 9'b0;
                endcase
end

//////////////////////////////
// REQUEST CAPTURE PIPELINE
//////////////////////////////
wire [9:0] index_nxt = (sehold) ? index_d1 :
                       ((bist_wr_en | bist_rd_en) ? bist_index : index);
wire [1:0] way_nxt   = (sehold) ? way_d1 :
                       ((bist_wr_en | bist_rd_en) ? bist_way : way);
wire       wren_nxt  = (sehold) ? wren_d1 : (bist_wr_en | wr_en);
wire       rden_nxt  = (sehold) ? rden_d1 : (bist_rd_en | rd_en);

always	@(posedge rclk) begin
	index_d1 <= index_nxt;
	way_d1   <= way_nxt;
	wren_d1  <= wren_nxt;
	rden_d1  <= rden_nxt;
	// Sample the write-suppression input at the capture edge (equivalent
	// to the behavioral negedge write seeing the stable cycle value).
	tri_d1   <= rst_tri_en;
end

//////////////////////////////
// WRITE OPERATION (synchronous, full-word)
//////////////////////////////
wire wr_fire = wren_nxt & ~rst_tri_en;
wire wr_way0 = wr_fire & (way_nxt == 2'b01);
wire wr_way1 = wr_fire & (way_nxt == 2'b10);
wire [27:0] wdata = ~wd_b_l;

// One always block per array: one write port + one registered read port
// (same address index_nxt), simple dual-port RAM / BRAM inferable.
always @(posedge rclk) begin
	if (wr_way0) way0[index_nxt] <= wdata;
	way0_rdata <= way0[index_nxt];
end

always @(posedge rclk) begin
	if (wr_way1) way1[index_nxt] <= wdata;
	way1_rdata <= way1[index_nxt];
end

//////////////////////////////
// READ / COMPARE OPERATION
//////////////////////////////
// Collision resolution: with rst_tri_en=0 the behavioral negedge write
// block clears temp_tag_way*=0 before the output-register edge; with
// rst_tri_en=1 that block is suppressed and temp stays X.  The synchronous
// model gates the X on the captured tri_d1 and produces the final 0
// directly (no read-available data in a collision cycle).
wire [27:0] temp_tag_way0;
wire [27:0] temp_tag_way1;
wire        temp_wayselect0;
wire        temp_wayselect1;

assign temp_tag_way0 = (rden_d1) ? (wren_d1 ? (tri_d1 ? 28'bx : 28'b0)
                                           : way0_rdata) : 28'b0;
assign temp_tag_way1 = (rden_d1) ? (wren_d1 ? (tri_d1 ? 28'bx : 28'b0)
                                           : way1_rdata) : 28'b0;

assign temp_wayselect0 = (rden_d1) ? (lkuptag == temp_tag_way0[27:1]) : 1'b0;
assign temp_wayselect1 = (rden_d1) ? (lkuptag == temp_tag_way1[27:1]) : 1'b0;

// Output registers (behavioral posedge registration of temp values).
always	@(posedge rclk) begin
        wayselect0 <= temp_wayselect0;
        wayselect1 <= temp_wayselect1;
	tag_way0 <= temp_tag_way0;
	tag_way1 <= temp_tag_way1;
end

assign sout = 1'b0;

endmodule
