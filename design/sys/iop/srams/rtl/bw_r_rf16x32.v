// ========== Copyright Header Begin ==========================================
// 
// OpenSPARC T1 Processor File: bw_r_rf16x32.v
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
// 128 sets x 4 lines x 4 ways valid-bit register file (icache/dcache
// valid bits).
//
// Round 20 SRAM/CAM logical-type conversion (TODO 7.2).
// Thin wrapper: protocol core lives in t1mem_rf16x32_core (F8 family,
// posedge-capture valid-bit RF with high-phase SA latch and negedge
// write).  Port list, widths and directions are unchanged from the
// pre-conversion wrapper; scan ports se/si/so remain inert (si/so
// unconnected, se unused) exactly as before conversion.  The storage
// array name idcv_ary is preserved inside the core for bench XMR
// (cmp_top_env.v) compatibility via the added .core level.
////////////////////////////////////////////////////////////////////////

module bw_r_rf16x32 (/*AUTOARG*/
   // Outputs
   dout, so, 
   // Inputs
   rclk, se, si, reset_l, sehold, rst_tri_en, rd_adr1, rd_adr2, 
   rd_adr1_sel, rd_en, wr_adr, wr_en, bit_wen, din
   );

   input        rclk;
   input        se;
   input        si;
   input        reset_l;
   input        sehold;	      // scan enable hold
   input        rst_tri_en;
   
   // 11:5(I);10:4(D)
   input [6:0] 	rd_adr1 ;     // rd address-1
   input [6:0] 	rd_adr2 ;     // rd address-2

   input        rd_adr1_sel ;	// sel rd addr 1 
   input        rd_en ;		    // rd enable 

   // 11:7(I);10:6(D)
   input [6:2] 	wr_adr ;  // wr address 

   input        wr_en ;		// wr enable
   input [15:0] bit_wen ;	// write enable with bit select
   input        din ;		  // write data

   output [3:0]	dout ;    // valid bits for tag compare

   output       so;

   t1mem_rf16x32_core core (
      .dout       (dout),
      .rclk       (rclk),
      .reset_l    (reset_l),
      .sehold     (sehold),
      .rst_tri_en (rst_tri_en),
      .rd_adr1    (rd_adr1),
      .rd_adr2    (rd_adr2),
      .rd_adr1_sel(rd_adr1_sel),
      .rd_en      (rd_en),
      .wr_adr     (wr_adr),
      .wr_en      (wr_en),
      .bit_wen    (bit_wen),
      .din        (din)
   );

endmodule // bw_r_rf16x32
