// ========== Copyright Header Begin ==========================================
//
// OpenSPARC T1 Processor File: t1mem_idct_core_fpga.v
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
// FPGA inference model for the I$/D$ tag + SPU MAMEM array (bw_r_idct).
//
// Alternative implementation of the t1mem_idct_core module interface.
// *** NEVER compile this file together with
// *** design/sys/iop/srams/rtl/t1mem_idct_core.v - same module name,
// *** alternative implementation.  Simulation regression uses the
// *** behavioral core; FPGA synthesis flists substitute this file.
//
// Cycle-visible contract reproduced:
//   - inputs (rdreq/dispatch wrreq, shared index mux, dec_wrway) capture
//     at posedge under ~sehold;
//   - read data is the array contents for index_y, captured into the
//     low-phase output register on the falling edge (so the output holds
//     the old value through the high phase and updates in the low phase,
//     and HOLDS across no-read and reset_l-low cycles - unlike other types);
//   - per-way write (dec_wrway_y) on the falling edge using LIVE
//     unflopped wrtag_wX_y (sampled at the write edge, not at posedge);
//   - reset_l gates both read capture and write; rst_tri_en gates writes
//     only;
//   - simultaneous rdreq_y & wrreq_y is a collision: behavioral drives all
//     4 ways X.  ict/dtag collisions are functionally unreachable
//     (memref_e / inst_access_bf exclusions); SPU MAMEM reachability is
//     unproven but the historical spu_maexp.v comment suggests a real
//     error/abort overlap once occurred.  This model implements natural
//     synchronous behavior (collision returns pre-write OLD data and the
//     write lands); behavioral all-X is sim-only pessimism, spec-excepted.
//
// Arrays are never initial-initialized; pipeline/control state is
// configuration-initialized to zero.
////////////////////////////////////////////////////////////////////////

module t1mem_idct_core(/*AUTOARG*/
   // Outputs
   rdtag_w0_y, rdtag_w1_y, rdtag_w2_y, rdtag_w3_y, 
   // Inputs
   rclk, reset_l, sehold, rst_tri_en, index0_x, index1_x, 
   index_sel_x, dec_wrway_x, rdreq_x, wrreq_x, wrtag_w0_y, 
   wrtag_w1_y, wrtag_w2_y, wrtag_w3_y
   );

   input          rclk, 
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

   input [32:0]   wrtag_w0_y;      // write data, not flopped
   input [32:0]   wrtag_w1_y;      //
   input [32:0]   wrtag_w2_y;      //
   input [32:0]   wrtag_w3_y;      //

   output [32:0] rdtag_w0_y;    // read data split into 4 ports
   output [32:0] rdtag_w1_y;    // not flopped
   output [32:0] rdtag_w2_y;    // 
   output [32:0] rdtag_w3_y;    // 

   wire         clk;
   assign       clk = rclk;

   // 4 ways x 128 sets x 33b storage.  Never initial-initialized.
   reg [32:0]   ictag_w0 [0:127];
   reg [32:0]   ictag_w1 [0:127];
   reg [32:0]   ictag_w2 [0:127];
   reg [32:0]   ictag_w3 [0:127];

   // Captured input flops.
   reg [6:0]    index_y;
   reg          rdreq_y, wrreq_y;
   reg [3:0]    dec_wrway_y;

   // Held read output (low-phase SA latch equivalent).
   reg [131:0]  rdtag_sa_y;

   wire [6:0]   index_x = index_sel_x ? index1_x : index0_x;

   initial begin
      index_y = 7'b0;
      rdreq_y = 1'b0;
      wrreq_y = 1'b0;
      dec_wrway_y = 4'b0;
      rdtag_sa_y = 132'b0;
   end

   // Input capture on posedge, ~sehold gated.
   always @(posedge clk) begin
      if (~sehold) begin
         rdreq_y <= rdreq_x;
         wrreq_y <= wrreq_x;
         index_y <= index_x;
         dec_wrway_y <= dec_wrway_x;
      end
   end

   // Read capture + write on the falling edge.  Read samples pre-write
   // array state (natural OLD collision outcome); output holds when
   // rdreq_y/reset_l are low.  Write uses live wrtag_wX_y.
   always @(negedge clk) begin
      if (rdreq_y & reset_l) begin
         rdtag_sa_y[32:0]  <= ictag_w0[index_y];
         rdtag_sa_y[65:33] <= ictag_w1[index_y];
         rdtag_sa_y[98:66] <= ictag_w2[index_y];
         rdtag_sa_y[131:99]<= ictag_w3[index_y];
      end
      if (wrreq_y & reset_l & ~rst_tri_en) begin
         if (dec_wrway_y[0]) ictag_w0[index_y] <= wrtag_w0_y;
         if (dec_wrway_y[1]) ictag_w1[index_y] <= wrtag_w1_y;
         if (dec_wrway_y[2]) ictag_w2[index_y] <= wrtag_w2_y;
         if (dec_wrway_y[3]) ictag_w3[index_y] <= wrtag_w3_y;
      end
   end

   assign rdtag_w0_y = rdtag_sa_y[32:0];
   assign rdtag_w1_y = rdtag_sa_y[65:33];
   assign rdtag_w2_y = rdtag_sa_y[98:66];
   assign rdtag_w3_y = rdtag_sa_y[131:99];

endmodule // t1mem_idct_core
