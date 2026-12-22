// ========== Copyright Header Begin ==========================================
// 
// OpenSPARC T1 Processor File: bw_r_frf.v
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
// Round 24 SRAM/CAM logical-type conversion (TODO 7.2).
// Thin wrapper: protocol core lives in t1mem_frf_core (F12 family).
// Port list, widths and directions are unchanged from the pre-conversion
// wrapper; scan ports si/se/so preserved structurally through the core
// (never exercised in cmp lanes).
module bw_r_frf (/*AUTOARG*/
   // Outputs
   so, frf_dp_data, 
   // Inputs
   rclk, si, se, sehold, rst_tri_en, ctl_frf_wen, ctl_frf_ren, 
   dp_frf_data, ctl_frf_addr
   ) ;
   input rclk;
   input si;
   input se;
   input sehold;
   input rst_tri_en;
   input [1:0] ctl_frf_wen;
   input ctl_frf_ren;
   input [77:0] dp_frf_data;
   input [6:0]   ctl_frf_addr;

   output so;
   output [77:0] frf_dp_data;


   t1mem_frf_core core (
      .so            (so),
      .frf_dp_data   (frf_dp_data),
      .rclk          (rclk),
      .si            (si),
      .se            (se),
      .sehold        (sehold),
      .rst_tri_en    (rst_tri_en),
      .ctl_frf_wen   (ctl_frf_wen),
      .ctl_frf_ren   (ctl_frf_ren),
      .dp_frf_data   (dp_frf_data),
      .ctl_frf_addr  (ctl_frf_addr)
   );

endmodule // bw_r_frf
