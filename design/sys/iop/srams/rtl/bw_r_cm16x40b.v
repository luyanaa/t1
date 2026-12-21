// ========== Copyright Header Begin ==========================================
// 
// OpenSPARC T1 Processor File: bw_r_cm16x40b.v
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
// 16 x 40 DUAL PORTED CAM (registered lookup outputs).
//
// Round 18 SRAM/CAM logical-type conversion (TODO 7.2).
// Thin wrapper: protocol core lives in t1mem_cm16x40b_core (F5 family,
// dual-ported CAM, negedge lookup / posedge registered match).  Port
// list, widths and directions are unchanged from the pre-conversion
// wrapper; scan ports se/si/so remain inert and unconnected exactly as
// before conversion.
////////////////////////////////////////////////////////////////////////

module bw_r_cm16x40b( /*AUTOARG*/
   // Outputs
   dout, match, match_idx, so, 
   // Inputs
   adr_w, din, write_en, rst_tri_en, adr_r, read_en, lookup_en, key, 
   rclk, sehold, se, si, rst_l
   );

input   [15:0]  adr_w ; // set up to +ve edge
input   [39:0]  din;    // set up to +ve edge
input           write_en;       // +ve edge clk; write enable
input		rst_tri_en;
input   [15:0]  adr_r;  // set up to +ve edge
input           read_en;
output  [39:0]  dout;
input           lookup_en;      // set up to -ve edge
input   [39:8]  key;    // set up to -ve edge
output  [15:0]  match ;
output  [15:0]  match_idx ;
input   rclk ;
input   sehold, se, si, rst_l;
output  so ;

   t1mem_cm16x40b_core core (
      .dout       (dout),
      .match      (match),
      .match_idx  (match_idx),
      .adr_w      (adr_w),
      .din        (din),
      .write_en   (write_en),
      .rst_tri_en (rst_tri_en),
      .adr_r      (adr_r),
      .read_en    (read_en),
      .lookup_en  (lookup_en),
      .key        (key),
      .rclk       (rclk),
      .sehold     (sehold),
      .rst_l      (rst_l)
   );

endmodule // bw_r_cm16x40b
