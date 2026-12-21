// ========== Copyright Header Begin ==========================================
// 
// OpenSPARC T1 Processor File: bw_r_rf32x80.v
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
// 32 X 80 Trap Stack Array register file (dual-ported).
//
// Round 18 SRAM/CAM logical-type conversion (TODO 7.2).
// Thin wrapper: protocol core lives in t1mem_rf32x80_core (F3 family,
// posedge-capture nibble-masked RF, incl. legacy negedge/posedge
// reset_l blocks).  Port list, widths and directions are unchanged from
// the pre-conversion wrapper; scan ports se/si/so remain inert (se
// forwarded only to the vestigial capture flops, si/so unconnected)
// exactly as before conversion.
////////////////////////////////////////////////////////////////////////

module bw_r_rf32x80 (/*AUTOARG*/
   // Outputs
   dout, so, 
   // Inputs
   rd_en, rd_adr, wr_en, nib_wr_en, wr_adr, din, 
   si, se, sehold, rclk, rst_tri_en, reset_l);	

parameter NUM_TPL = 6 ;			// 6 supported trap levels.
parameter NUM_ENTRIES = 32 ;	// 8 entries per thread

input [4:0]   rd_adr;	  // read adr. 
input	      rd_en;	  // read pointer
input         wr_en;	  // write pointer vld
input [19:0]  nib_wr_en;  // enable write of a byte in tsa. 
input [4:0]   wr_adr;	  // write adr.
input [79:0] din;	      // wr data for tsa.
input		  rclk;	      // clock
input         reset_l;    // active low reset
input         rst_tri_en; // reset and scan  
input         sehold;     // scan hold 
input		  si;		  // scan in 
input		  se;		  // scan enable 

output	[79:0] dout ; // rd data for tsa.
output			so ;   // scan out write 

   t1mem_rf32x80_core #(.NUM_TPL(NUM_TPL), .NUM_ENTRIES(NUM_ENTRIES)) core (
      .dout        (dout),
      .rd_adr      (rd_adr),
      .rd_en       (rd_en),
      .wr_en       (wr_en),
      .nib_wr_en   (nib_wr_en),
      .wr_adr      (wr_adr),
      .din         (din),
      .rclk        (rclk),
      .reset_l     (reset_l),
      .rst_tri_en  (rst_tri_en),
      .sehold      (sehold),
      .se          (se)
   );

endmodule // bw_r_rf32x80
