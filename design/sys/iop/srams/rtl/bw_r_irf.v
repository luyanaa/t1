// ========== Copyright Header Begin ==========================================
// 
// OpenSPARC T1 Processor File: bw_r_irf.v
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
/*
//  Module Name: bw_r_irf
//	Description: Register file with 3 read ports and 2 write ports.  Has 
//				32 registers per thread with 4 threads.  Reading and writing
//				the same register concurrently produces x.
*/

// Round 24 SRAM/CAM logical-type conversion (TODO 7.2).
// Thin wrapper: protocol core lives in t1mem_irf_core (F11 family).
// Port list, widths and directions are unchanged from the pre-conversion
// wrapper; scan ports si/so remain inert exactly as before conversion.
module bw_r_irf (/*AUTOARG*/
   // Outputs
   so, irf_byp_rs1_data_d_l, irf_byp_rs2_data_d_l, 
   irf_byp_rs3_data_d_l, irf_byp_rs3h_data_d_l, 
   // Inputs
   rclk, reset_l, si, se, sehold, rst_tri_en, ifu_exu_tid_s2, 
   ifu_exu_rs1_s, ifu_exu_rs2_s, ifu_exu_rs3_s, ifu_exu_ren1_s, 
   ifu_exu_ren2_s, ifu_exu_ren3_s, ecl_irf_wen_w, ecl_irf_wen_w2, 
   ecl_irf_rd_m, ecl_irf_rd_g, byp_irf_rd_data_w, byp_irf_rd_data_w2, 
   ecl_irf_tid_m, ecl_irf_tid_g, rml_irf_old_lo_cwp_e, 
   rml_irf_new_lo_cwp_e, rml_irf_old_e_cwp_e, rml_irf_new_e_cwp_e, 
   rml_irf_swap_even_e, rml_irf_swap_odd_e, rml_irf_swap_local_e, 
   rml_irf_kill_restore_w, rml_irf_cwpswap_tid_e, rml_irf_old_agp, 
   rml_irf_new_agp, rml_irf_swap_global, rml_irf_global_tid
   ) ;
   input rclk;
   input reset_l;
   input si;
   input se;
   input sehold;
   input rst_tri_en;
   input [1:0]  ifu_exu_tid_s2;  // s stage thread
   input [4:0]  ifu_exu_rs1_s;  // source addresses
   input [4:0]  ifu_exu_rs2_s;
   input [4:0]  ifu_exu_rs3_s;
   input ifu_exu_ren1_s;        // read enables for all 3 ports
   input ifu_exu_ren2_s;
   input ifu_exu_ren3_s;
   input ecl_irf_wen_w;        // write enables for both write ports
   input ecl_irf_wen_w2;
   input [4:0]  ecl_irf_rd_m;   // w destination
   input [4:0]  ecl_irf_rd_g;  // w2 destination
   input [71:0] byp_irf_rd_data_w;// write data from w1
   input [71:0] byp_irf_rd_data_w2;     // write data from w2
   input [1:0]  ecl_irf_tid_m;  // w stage thread
   input [1:0]  ecl_irf_tid_g; // w2 thread

   input [2:0]  rml_irf_old_lo_cwp_e;  // current window pointer for locals and odds
   input [2:0]  rml_irf_new_lo_cwp_e;  // target window pointer for locals and odds
   input [2:1]  rml_irf_old_e_cwp_e;  // current window pointer for evens
   input [2:1]  rml_irf_new_e_cwp_e;  // target window pointer for evens
   input        rml_irf_swap_even_e;
   input        rml_irf_swap_odd_e;
   input        rml_irf_swap_local_e;
   input        rml_irf_kill_restore_w;
   input [1:0]  rml_irf_cwpswap_tid_e;

   input [1:0]  rml_irf_old_agp; // alternate global pointer
   input [1:0]  rml_irf_new_agp; // alternate global pointer
   input        rml_irf_swap_global;
   input [1:0]  rml_irf_global_tid;
   
   output       so;
   output [71:0] irf_byp_rs1_data_d_l;
   output [71:0] irf_byp_rs2_data_d_l;
   output [71:0] irf_byp_rs3_data_d_l;
   output [31:0] irf_byp_rs3h_data_d_l;

   t1mem_irf_core core (
      .so                        (so),
      .irf_byp_rs1_data_d_l      (irf_byp_rs1_data_d_l),
      .irf_byp_rs2_data_d_l      (irf_byp_rs2_data_d_l),
      .irf_byp_rs3_data_d_l      (irf_byp_rs3_data_d_l),
      .irf_byp_rs3h_data_d_l     (irf_byp_rs3h_data_d_l),
      .rclk                      (rclk),
      .reset_l                   (reset_l),
      .si                        (si),
      .se                        (se),
      .sehold                    (sehold),
      .rst_tri_en                (rst_tri_en),
      .ifu_exu_tid_s2            (ifu_exu_tid_s2),
      .ifu_exu_rs1_s             (ifu_exu_rs1_s),
      .ifu_exu_rs2_s             (ifu_exu_rs2_s),
      .ifu_exu_rs3_s             (ifu_exu_rs3_s),
      .ifu_exu_ren1_s            (ifu_exu_ren1_s),
      .ifu_exu_ren2_s            (ifu_exu_ren2_s),
      .ifu_exu_ren3_s            (ifu_exu_ren3_s),
      .ecl_irf_wen_w             (ecl_irf_wen_w),
      .ecl_irf_wen_w2            (ecl_irf_wen_w2),
      .ecl_irf_rd_m              (ecl_irf_rd_m),
      .ecl_irf_rd_g              (ecl_irf_rd_g),
      .byp_irf_rd_data_w         (byp_irf_rd_data_w),
      .byp_irf_rd_data_w2        (byp_irf_rd_data_w2),
      .ecl_irf_tid_m             (ecl_irf_tid_m),
      .ecl_irf_tid_g             (ecl_irf_tid_g),
      .rml_irf_old_lo_cwp_e      (rml_irf_old_lo_cwp_e),
      .rml_irf_new_lo_cwp_e      (rml_irf_new_lo_cwp_e),
      .rml_irf_old_e_cwp_e       (rml_irf_old_e_cwp_e),
      .rml_irf_new_e_cwp_e       (rml_irf_new_e_cwp_e),
      .rml_irf_swap_even_e       (rml_irf_swap_even_e),
      .rml_irf_swap_odd_e        (rml_irf_swap_odd_e),
      .rml_irf_swap_local_e      (rml_irf_swap_local_e),
      .rml_irf_kill_restore_w    (rml_irf_kill_restore_w),
      .rml_irf_cwpswap_tid_e     (rml_irf_cwpswap_tid_e),
      .rml_irf_old_agp           (rml_irf_old_agp),
      .rml_irf_new_agp           (rml_irf_new_agp),
      .rml_irf_swap_global       (rml_irf_swap_global),
      .rml_irf_global_tid        (rml_irf_global_tid)
   );

endmodule // bw_r_irf
