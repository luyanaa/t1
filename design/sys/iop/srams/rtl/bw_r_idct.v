// ========== Copyright Header Begin ==========================================
// 
// OpenSPARC T1 Processor File: bw_r_idct.v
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
// 512 X 33b X 4-way icache/dcache tag block.
//
// Round 20 SRAM/CAM logical-type conversion (TODO 7.2).
// Thin wrapper: protocol core lives in t1mem_idct_core (F7 family,
// posedge-capture tag RF with low-phase SA latch, negedge per-way write
// and any-collision-X read).  Port list, widths and directions are
// unchanged from the pre-conversion wrapper; scan ports se/si/so and adj
// remain inert exactly as before conversion.
////////////////////////////////////////////////////////////////////////

module bw_r_idct(/*AUTOARG*/
   // Outputs
   rdtag_w0_y, rdtag_w1_y, rdtag_w2_y, rdtag_w3_y, so, 
   // Inputs
   rclk, se, si, reset_l, sehold, rst_tri_en, index0_x, index1_x, 
   index_sel_x, dec_wrway_x, rdreq_x, wrreq_x, wrtag_w0_y, 
   wrtag_w1_y, wrtag_w2_y, wrtag_w3_y, adj
   );

   input          rclk, 
                  se, 
                  si, 
                  reset_l;      // active LOW reset

   input          sehold;
   input          rst_tri_en;
   
   input [6:0]    index0_x;     // read/write address0
   input [6:0]    index1_x;     // read/write address1

   input          index_sel_x;  // selects between index1 and index0

   input [3:0]    dec_wrway_x;  // way -- functions as a write enable
                                // per 33b
                                   
   input          rdreq_x,      // read enable
		              wrreq_x;      // write enable

   // Don't use rdreq and wrreq to gate off the clock, since these are
   // critical.  A separate power down signal can be supplied if
   // needed. 
   
   input [32:0]   wrtag_w0_y;      // write data, not flopped
   input [32:0]   wrtag_w1_y;      //
   input [32:0]   wrtag_w2_y;      //
   input [32:0]   wrtag_w3_y;      //

   input [3:0]    adj;
   

   output [32:0] rdtag_w0_y;    // read data split into 4 ports
   output [32:0] rdtag_w1_y;    // not flopped
   output [32:0] rdtag_w2_y;    // 
   output [32:0] rdtag_w3_y;    // 

   output        so;

   t1mem_idct_core core (
      .rdtag_w0_y   (rdtag_w0_y),
      .rdtag_w1_y   (rdtag_w1_y),
      .rdtag_w2_y   (rdtag_w2_y),
      .rdtag_w3_y   (rdtag_w3_y),
      .rclk         (rclk),
      .reset_l      (reset_l),
      .sehold       (sehold),
      .rst_tri_en   (rst_tri_en),
      .index0_x     (index0_x),
      .index1_x     (index1_x),
      .index_sel_x  (index_sel_x),
      .dec_wrway_x  (dec_wrway_x),
      .rdreq_x      (rdreq_x),
      .wrreq_x      (wrreq_x),
      .wrtag_w0_y   (wrtag_w0_y),
      .wrtag_w1_y   (wrtag_w1_y),
      .wrtag_w2_y   (wrtag_w2_y),
      .wrtag_w3_y   (wrtag_w3_y)
   );

endmodule // bw_r_idct
