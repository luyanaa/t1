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
   // Block RAM with explicit read/write on the rising edge (the
   // negative-edge write staging and read latch below keep the original
   // half-cycle contract without creating an inverted global clock).
   (* ram_style = "block", no_rw_check = 1 *) reg [32:0]   ictag_w0 [0:127];
   (* ram_style = "block", no_rw_check = 1 *) reg [32:0]   ictag_w1 [0:127];
   (* ram_style = "block", no_rw_check = 1 *) reg [32:0]   ictag_w2 [0:127];
   (* ram_style = "block", no_rw_check = 1 *) reg [32:0]   ictag_w3 [0:127];

   // Captured input flops.
   reg [6:0]    index_y;
   reg          rdreq_y, wrreq_y;
   reg [3:0]    dec_wrway_y;

   // Held read output (low-phase SA latch equivalent).
   wire [131:0] rdtag_sa_y;

   // ROM/RAM read data registers (absorbed into the BSRAM read ports).
   reg [32:0]   rd_bram_w0, rd_bram_w1, rd_bram_w2, rd_bram_w3;

   // Negative-edge next-state write staging registers.
   wire         wr_pending_q;
   wire [6:0]   wr_addr_q;
   wire [3:0]   wr_way_q;
   wire [131:0] wr_data_q;
   wire [131:0] wrtag_live = {wrtag_w3_y, wrtag_w2_y,
                              wrtag_w1_y, wrtag_w0_y};
   wire         wr_fire_neg = wrreq_y & reset_l & ~rst_tri_en;
   wire [6:0]   index_next = sehold ? index_y : index_x;

   wire [6:0]   index_x = index_sel_x ? index1_x : index0_x;

   initial begin
      index_y = 7'b0;
      rdreq_y = 1'b0;
      wrreq_y = 1'b0;
      dec_wrway_y = 4'b0;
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

   // Positive-edge BSRAM access.  The negative-edge staging below
   // captures the write (address/ways/live data) at the falling edge;
   // the array write lands at the next rising edge.  The BSRAM read
   // samples index_next at the rising edge and is latched into the
   // low-phase output register at the following falling edge, preserving
   // the original read timing and high-phase hold.  A same-edge read vs
   // staged write is bypassed with the staged write data (write happens
   // before the next rising-edge read).
   always @(posedge clk) begin
      rd_bram_w0 <= ictag_w0[index_next];
      rd_bram_w1 <= ictag_w1[index_next];
      rd_bram_w2 <= ictag_w2[index_next];
      rd_bram_w3 <= ictag_w3[index_next];
      if (wr_pending_q && wr_way_q[0]) ictag_w0[wr_addr_q] <= wr_data_q[32:0];
      if (wr_pending_q && wr_way_q[1]) ictag_w1[wr_addr_q] <= wr_data_q[65:33];
      if (wr_pending_q && wr_way_q[2]) ictag_w2[wr_addr_q] <= wr_data_q[98:66];
      if (wr_pending_q && wr_way_q[3]) ictag_w3[wr_addr_q] <= wr_data_q[131:99];
   end

   // Negative-edge input staging for write and output capture.
   assign wr_pending_q = wr_fire_neg_q;
   wire wr_fire_neg_q;
   t1mem_idct_negff #(.WIDTH(1))   u_wr_pending (
      .clk(clk), .en(1'b1), .d(wr_fire_neg), .q(wr_fire_neg_q));
   t1mem_idct_negff #(.WIDTH(7))   u_wr_addr (
      .clk(clk), .en(1'b1), .d(index_y), .q(wr_addr_q));
   t1mem_idct_negff #(.WIDTH(4))   u_wr_way (
      .clk(clk), .en(1'b1), .d(dec_wrway_y), .q(wr_way_q));
   t1mem_idct_negff #(.WIDTH(132)) u_wr_data (
      .clk(clk), .en(1'b1), .d(wrtag_live), .q(wr_data_q));

   wire [32:0] rd_eff_w0 =
      (wr_pending_q && wr_way_q[0] && (wr_addr_q == index_y)) ?
      wr_data_q[32:0] : rd_bram_w0;
   wire [32:0] rd_eff_w1 =
      (wr_pending_q && wr_way_q[1] && (wr_addr_q == index_y)) ?
      wr_data_q[65:33] : rd_bram_w1;
   wire [32:0] rd_eff_w2 =
      (wr_pending_q && wr_way_q[2] && (wr_addr_q == index_y)) ?
      wr_data_q[98:66] : rd_bram_w2;
   wire [32:0] rd_eff_w3 =
      (wr_pending_q && wr_way_q[3] && (wr_addr_q == index_y)) ?
      wr_data_q[131:99] : rd_bram_w3;

   t1mem_idct_negff #(.WIDTH(132)) u_rd_sa (
      .clk(clk), .en(rdreq_y & reset_l),
      .d({rd_eff_w3, rd_eff_w2, rd_eff_w1, rd_eff_w0}), .q(rdtag_sa_y));

   assign rdtag_w0_y = rdtag_sa_y[32:0];
   assign rdtag_w1_y = rdtag_sa_y[65:33];
   assign rdtag_w2_y = rdtag_sa_y[98:66];
   assign rdtag_w3_y = rdtag_sa_y[131:99];

endmodule // t1mem_idct_core


// Negative-edge register primitive for the idct model.  Simulation uses
// a behavioural negedge FF; synthesis uses Gowin native DFFNE cells so no
// inverted clock net/LUT is generated on the global clock.
module t1mem_idct_negff #(parameter WIDTH = 1) (
   input              clk,
   input              en,
   input  [WIDTH-1:0] d,
   output [WIDTH-1:0] q
);
`ifdef FPGA_SYN_GOWIN
   genvar i;
   generate
      for (i = 0; i < WIDTH; i = i + 1) begin : g_ff
         DFFNE u_ff (.D(d[i]), .CLK(clk), .CE(en), .Q(q[i]));
      end
   endgenerate
`else
   reg [WIDTH-1:0] q_r;
   initial q_r = {WIDTH{1'b0}};
   always @(negedge clk)
      if (en) q_r <= d;
   assign q = q_r;
`endif
endmodule
