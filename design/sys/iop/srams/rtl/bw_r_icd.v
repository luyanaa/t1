// ========== Copyright Header Begin ==========================================
// 
// OpenSPARC T1 Processor File: bw_r_icd.v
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
// Icache data array (4096 x 34b, 4 ways).
//
// Round 20 SRAM/CAM logical-type conversion (TODO 7.2).
// Thin wrapper: protocol core lives in t1mem_icd_core (F7 family,
// posedge-capture I$ data RF with low-phase SA latch, posedge output
// registers, negedge write, any-collision-X and redundancy registers).
// Port list, widths and directions are unchanged from the pre-conversion
// wrapper; scan ports si/so remain inert (se forwarded to the wrdata
// capture macro) exactly as before conversion.
////////////////////////////////////////////////////////////////////////

module bw_r_icd(/*AUTOARG*/
   // Outputs
   icd_wsel_fetdata_s1, icd_wsel_topdata_s1, icd_fuse_repair_value, 
   icd_fuse_repair_en, so, 
   // Inputs
   rclk, se, si, reset_l, sehold, fdp_icd_index_bf, ifq_icd_index_bf, 
   fcl_icd_index_sel_ifq_bf, ifq_icd_wrway_bf, ifq_icd_worden_bf, 
   ifq_icd_wrdata_i2, fcl_icd_rdreq_bf, fcl_icd_wrreq_bf, 
   bist_ic_data, rst_tri_en, ifq_icd_data_sel_old_i2, 
   ifq_icd_data_sel_fill_i2, ifq_icd_data_sel_bist_i2, fuse_icd_wren, 
   fuse_icd_rid, fuse_icd_repair_value, fuse_icd_repair_en, 
   efc_spc_fuse_clk1
   );

   input          rclk, 
                  se, 
                  si,
                  reset_l;
   input          sehold;
   
   input [11:2]   fdp_icd_index_bf,    // index to write to/read from
                  ifq_icd_index_bf;
   input          fcl_icd_index_sel_ifq_bf;

   input [1:0]    ifq_icd_wrway_bf;    // way to write to
   input [3:0]    ifq_icd_worden_bf;   // word to write to (ignore index 1:0)
   input [135:0]  ifq_icd_wrdata_i2;   // 128b data, 4b sw, 4b parity

   input          fcl_icd_rdreq_bf,
		              fcl_icd_wrreq_bf;

   input [7:0]    bist_ic_data;        // needs to be expanded
   input          rst_tri_en;
   
   // datain mux selects
   input          ifq_icd_data_sel_old_i2,
                  ifq_icd_data_sel_fill_i2,
                  ifq_icd_data_sel_bist_i2;

   // efuse values for redundancy
   input         fuse_icd_wren;         
   input [3:0]   fuse_icd_rid;         
   input [7:0]   fuse_icd_repair_value;
   input [1:0]   fuse_icd_repair_en;

   // efuse non ovl clks
   input         efc_spc_fuse_clk1;  // use this clk to talk to fuse hdr
   // outputs
   output [135:0]  icd_wsel_fetdata_s1,
		               icd_wsel_topdata_s1;

   // redundancy reg read
   output [7:0]    icd_fuse_repair_value;
   output [1:0]    icd_fuse_repair_en;
   
   output          so;

   t1mem_icd_core core (
      .icd_wsel_fetdata_s1   (icd_wsel_fetdata_s1),
      .icd_wsel_topdata_s1   (icd_wsel_topdata_s1),
      .icd_fuse_repair_value (icd_fuse_repair_value),
      .icd_fuse_repair_en    (icd_fuse_repair_en),
      .rclk                  (rclk),
      .se                    (se),
      .reset_l               (reset_l),
      .sehold                (sehold),
      .fdp_icd_index_bf      (fdp_icd_index_bf),
      .ifq_icd_index_bf      (ifq_icd_index_bf),
      .fcl_icd_index_sel_ifq_bf(fcl_icd_index_sel_ifq_bf),
      .ifq_icd_wrway_bf      (ifq_icd_wrway_bf),
      .ifq_icd_worden_bf     (ifq_icd_worden_bf),
      .ifq_icd_wrdata_i2     (ifq_icd_wrdata_i2),
      .fcl_icd_rdreq_bf      (fcl_icd_rdreq_bf),
      .fcl_icd_wrreq_bf      (fcl_icd_wrreq_bf),
      .bist_ic_data          (bist_ic_data),
      .rst_tri_en            (rst_tri_en),
      .ifq_icd_data_sel_old_i2 (ifq_icd_data_sel_old_i2),
      .ifq_icd_data_sel_fill_i2(ifq_icd_data_sel_fill_i2),
      .ifq_icd_data_sel_bist_i2(ifq_icd_data_sel_bist_i2),
      .fuse_icd_wren         (fuse_icd_wren),
      .fuse_icd_rid          (fuse_icd_rid),
      .fuse_icd_repair_value (fuse_icd_repair_value),
      .fuse_icd_repair_en    (fuse_icd_repair_en),
      .efc_spc_fuse_clk1     (efc_spc_fuse_clk1)
   );

endmodule // bw_r_icd
