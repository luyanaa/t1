// ========== Copyright Header Begin ==========================================
// 
// OpenSPARC T1 Processor File: bw_r_rf32x152b.v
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
// 32 X 152 DFQ register file with deterministic write-through bypass.
//
// Round 18 SRAM/CAM logical-type conversion (TODO 7.2).
// Thin wrapper: protocol core lives in t1mem_rf32x152b_core (F2 family,
// posedge-capture write-through RF).  Port list, widths and directions
// are unchanged from the pre-conversion wrapper; scan ports se/si/so
// remain inert (se forwarded only to the vestigial capture flops, si/so
// unconnected) exactly as before conversion.
////////////////////////////////////////////////////////////////////////

module bw_r_rf32x152b (/*AUTOARG*/
   // Outputs
   dout, so, 
   // Inputs
   rd_en, rd_adr, wr_en, wr_adr, din, 
   si, se, sehold, rclk, rst_tri_en, reset_l);  

parameter NUMENTRIES = 32 ;     // number of entries in dfq 

input [4:0]   rd_adr;     // read adr. 
input         rd_en;      // read pointer
input         wr_en;      // write pointer vld
input [4:0]   wr_adr;     // write adr.
input [151:0] din;            // wr data 
input             rclk;       // clock
input         reset_l;    // active low reset
input         rst_tri_en; // reset and scan  
input         sehold;     // scan hold 
input             si;             // scan in 
input             se;             // scan enable 

output  [151:0] dout ; // data read out
output                  so ;   // scan out  

   t1mem_rf32x152b_core #(.NUMENTRIES(NUMENTRIES)) core (
      .dout       (dout),
      .rd_adr     (rd_adr),
      .rd_en      (rd_en),
      .wr_en      (wr_en),
      .wr_adr     (wr_adr),
      .din        (din),
      .rclk       (rclk),
      .reset_l    (reset_l),
      .rst_tri_en (rst_tri_en),
      .sehold     (sehold),
      .se         (se)
   );

endmodule // bw_r_rf32x152b
