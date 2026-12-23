// ========== Copyright Header Begin ==========================================
//
// OpenSPARC T1 Processor File: t1mem_dcm_core_fpga.v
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
// FPGA inference model for the L2 directory CAM panels (dcm).
//
// *** NEVER compile this file together with
// *** design/sys/iop/srams/rtl/t1mem_dcm_core.v - same module names,
// *** alternative implementation (including dcm_panel_pair/dcm_panel).
//
// Each panel is 64 entries x (30b addr + 1b parity + 1b valid) stored in
// flip-flop arrays with a parallel CAM comparator; valid bite are stored
// in the panel state and reset by rst_l / rst_warm as in the behavioral
// core.  This is fabric, not a RAM inference.
//
// Single-edge (posedge rclk) restructuring, cycle-visible behavior:
//   - rd_en/wr_en/rw_addr/cam_en/inv_mask capture at posedge (sehold
//     holds); rst_warm is registered in dcm_panel_pair (sehold holds);
//     rst_tri_en_d1 captures unconditionally;
//   - the port read/write (behavioral negedge access) is resolved at the
//     capture edge using the just-captured controls: read returns
//     {addr,parity,valid_bit}, write is unconditional write-through
//     (rd_data = wr_data) and writes addr/parity/valid; a same-cycle
//     read+write is therefore write-through;
//   - CAM compare uses the Pre-Write addr_array snapshot, the delayed
//     valid bit copy (valid_pre), the live wr_data bus as key (bit2
//     selecting even/odd entry), and cam_en_d gated by rst_tri_en/d1;
//   - inv_mask qualified cam hits clear valid bits (reset_valid);
//   - valid bits are single-writer synchronous state, with rst_l / warm
//     clear semantics and write-bit priority; valid_bit is the one-cycle
//     delayed copy used by reads/CAM exactly like the behavioral core;
//   - lkup_hit is registered at the same posedge (behavioral comb result
//     visible in the cycle) and row_hit ORs the four panels.
//
// The behavioral core's multi-driver valid/addr_array structure (comb
// latch + negedge blocking writes) is restructured to single-writer
// synchronous registers preserving cycle-visible behavior.
// The behavioral mid-cycle live-wr_data/rd_data probes in tb_t1mem_dcm
// expose the negedge-vs-posedge split (hardware inputs are flop-launched,
// so this is a bench artifact) and are spec-excepted in spec_dcm.txt.
// Behavioral $display ERROR lines are omitted (IGN).
// Arrays/state are never initial-initialized.
////////////////////////////////////////////////////////////////////////

module t1mem_dcm_core( /*AUTOARG*/
   // Outputs
   row_hit, rd_data0, rd_data1, rd_data2, rd_data3, so_0, so_1,
   // Inputs
   cam_en, inv_mask0, inv_mask1, inv_mask2, inv_mask3, si_0, se_0,
   si_1, se_1, sehold_0, sehold_1, rclk, rd_en, rw_addr0,
   rw_addr1, rw_addr2, rw_addr3, rst_l_0, rst_l_1, rst_warm_0,
   rst_warm_1, wr_en, rst_tri_en_0, rst_tri_en_1, wr_data0, wr_data1,
   wr_data2, wr_data3
   );

output  [31:0]  row_hit;
output  [31:0]  rd_data0;
output  [31:0]  rd_data1;
output  [31:0]  rd_data2;
output  [31:0]  rd_data3;

input   [3:0]   cam_en;
input   [7:0]   inv_mask0;
input   [7:0]   inv_mask1;
input   [7:0]   inv_mask2;
input   [7:0]   inv_mask3;
input           si_0, se_0;
output          so_0;
input           si_1, se_1;
output          so_1;
input           sehold_0;
input           sehold_1;
input           rclk;
input   [3:0]   rd_en;
input   [5:0]   rw_addr0;
input   [5:0]   rw_addr1;
input   [5:0]   rw_addr2;
input   [5:0]   rw_addr3;
input           rst_l_0;
input           rst_l_1;
input           rst_warm_0;
input           rst_warm_1;
input   [3:0]   wr_en;
input           rst_tri_en_0;
input           rst_tri_en_1;
input   [32:0]  wr_data0;
input   [32:0]  wr_data1;
input   [32:0]  wr_data2;
input   [32:0]  wr_data3;

wire    [31:0]  bank1_hit;
wire    [31:0]  bank0_hit;

dcm_panel_pair panel_pair0(
   .so        (),
   .si        (),
   .se        (se_0),
   .bank_hit  (bank0_hit[31:0]),
   .rd_data0  (rd_data0[31:0]),
   .rd_data1  (rd_data1[31:0]),
   .cam_en    (cam_en[1:0]),
   .inv_mask0 (inv_mask0[7:0]),
   .inv_mask1 (inv_mask1[7:0]),
   .rclk      (rclk),
   .rd_en     (rd_en[1:0]),
   .rst_l     (rst_l_0),
   .rst_tri_en(rst_tri_en_0),
   .rst_warm  (rst_warm_0),
   .rw_addr0  (rw_addr0[5:0]),
   .rw_addr1  (rw_addr1[5:0]),
   .sehold    (sehold_0),
   .wr_data0  (wr_data0[32:0]),
   .wr_data1  (wr_data1[32:0]),
   .wr_en     (wr_en[1:0]));

assign row_hit = bank1_hit | bank0_hit;

dcm_panel_pair panel_pair1(
   .so        (),
   .si        (),
   .se        (se_1),
   .bank_hit  (bank1_hit[31:0]),
   .rd_data0  (rd_data2[31:0]),
   .rd_data1  (rd_data3[31:0]),
   .cam_en    (cam_en[3:2]),
   .inv_mask0 (inv_mask2[7:0]),
   .inv_mask1 (inv_mask3[7:0]),
   .rclk      (rclk),
   .rd_en     (rd_en[3:2]),
   .rst_l     (rst_l_1),
   .rst_tri_en(rst_tri_en_1),
   .rst_warm  (rst_warm_1),
   .rw_addr0  (rw_addr2[5:0]),
   .rw_addr1  (rw_addr3[5:0]),
   .sehold    (sehold_1),
   .wr_data0  (wr_data2[32:0]),
   .wr_data1  (wr_data3[32:0]),
   .wr_en     (wr_en[3:2]));

endmodule


module dcm_panel_pair( /*AUTOARG*/
   // Outputs
   so, bank_hit, rd_data0, rd_data1,
   // Inputs
   cam_en, inv_mask0, inv_mask1, rclk, rd_en, rst_l, rst_tri_en,
   rst_warm, rw_addr0, rw_addr1, sehold, wr_data0, wr_data1, wr_en,
   si, se
   );

input [1:0]             cam_en;
input [7:0]             inv_mask0;
input [7:0]             inv_mask1;
input                   rclk;
input [1:0]             rd_en;
input                   rst_l;
input                   rst_tri_en;
input                   rst_warm;
input [5:0]             rw_addr0;
input [5:0]             rw_addr1;
input                   sehold;
input [32:0]            wr_data0;
input [32:0]            wr_data1;
input [1:0]             wr_en;
input                   si, se;

output                  so;
output [31:0]           bank_hit;
output [31:0]           rd_data0;
output [31:0]           rd_data1;

wire    [31:0]  lkup_hit0, lkup_hit1;
reg             rst_warm_d;

initial begin
   rst_warm_d = 1'b0;
end

always @(posedge rclk)
   rst_warm_d <= (sehold) ? rst_warm_d : rst_warm;

dcm_panel panel0(
   .si        (),
   .so        (),
   .se        (se),
   .lkup_hit  (lkup_hit0[31:0]),
   .rd_data   (rd_data0[31:0]),
   .rd_en     (rd_en[0]),
   .wr_en     (wr_en[0]),
   .cam_en    (cam_en[0]),
   .wr_data   (wr_data0[32:0]),
   .rw_addr   (rw_addr0[5:0]),
   .inv_mask  (inv_mask0[7:0]),
   .rst_l     (rst_l),
   .rclk      (rclk),
   .rst_warm  (rst_warm_d),
   .rst_tri_en(rst_tri_en),
   .sehold    (sehold));

assign bank_hit = lkup_hit0 | lkup_hit1;

dcm_panel panel1(
   .si        (),
   .so        (),
   .se        (se),
   .lkup_hit  (lkup_hit1[31:0]),
   .rd_data   (rd_data1[31:0]),
   .rd_en     (rd_en[1]),
   .wr_en     (wr_en[1]),
   .cam_en    (cam_en[1]),
   .wr_data   (wr_data1[32:0]),
   .rw_addr   (rw_addr1[5:0]),
   .inv_mask  (inv_mask1[7:0]),
   .rst_l     (rst_l),
   .rclk      (rclk),
   .rst_warm  (rst_warm_d),
   .rst_tri_en(rst_tri_en),
   .sehold    (sehold));

endmodule


module dcm_panel( /*AUTOARG*/
   // Outputs
   lkup_hit, rd_data, so,
   // Inputs
   rd_en, wr_en, cam_en, wr_data, rw_addr, inv_mask, rst_l, rclk,
   rst_warm, si, se, rst_tri_en, sehold
   );

input           rd_en;
input           wr_en;
input           cam_en;
input   [32:0]  wr_data;
input   [5:0]   rw_addr;
input   [7:0]   inv_mask;

output  [31:0]  lkup_hit;
output  [31:0]  rd_data;

input           rst_l;
input           rclk;
input           rst_warm;
input           si, se;
output          so;
input           rst_tri_en;
input           sehold;

reg     [29:0]  addr_array[63:0];
reg     [63:0]  parity;
reg     [63:0]  valid_q;
reg     [63:0]  valid_bit_q;

reg             rd_en_d, wr_en_d;
reg             cam_en_d;
reg     [7:0]   inval_mask_d;
reg     [5:0]   rw_addr_d;
reg             rst_tri_en_d1;

reg     [31:0]  lkup_hit;
reg     [31:0]  rd_data;
reg     [63:0]  cam_hit;

// combinational next-state helpers
reg     [63:0]  cam_hit_c;
reg     [63:0]  reset_valid_c;
reg     [31:0]  lkup_hit_c;
reg     [63:0]  valid_next_c;
reg     [31:0]  rd_data_next_c;

integer i;

// capture/effective controls at this edge
wire        rd_en_n      = sehold ? rd_en_d      : rd_en;
wire        wr_en_n      = sehold ? wr_en_d      : wr_en;
wire [5:0]  rw_addr_n    = sehold ? rw_addr_d    : rw_addr;
wire        cam_en_n     = sehold ? cam_en_d     : cam_en;
wire [7:0]  inval_mask_n = sehold ? inval_mask_d : inv_mask;
wire        rst_tri_n    = rst_tri_en; // rst_tri_en_d1 captures always

wire rst_cond = (~rst_l) |
                (rst_warm & ~(rst_tri_en | rst_tri_n));
wire [63:0] valid_pre = rst_cond ? 64'b0 : valid_q;
wire cam_out_c = cam_en_n & ~(rst_tri_en | rst_tri_n);
wire wr_fire = wr_en_n & ~rst_tri_en;

// CAM compare: pre-write array snapshot, valid_pre = delayed valid bit,
// live wr_data as key (bit2 selects even/odd).
always @* begin
   cam_hit_c     = 64'b0;
   reset_valid_c = 64'b0;
   lkup_hit_c    = 32'b0;
   for (i = 0; i < 64; i = i + 1) begin
      if ((i % 2) == 0)
         cam_hit_c[i] = (wr_data[32:3] == addr_array[i]) &
                        cam_out_c & ~wr_data[2] & valid_pre[i];
      else
         cam_hit_c[i] = (wr_data[32:3] == addr_array[i]) &
                        cam_out_c &  wr_data[2] & valid_pre[i];
      reset_valid_c[i] = cam_hit_c[i] & inval_mask_n[i/8];
   end
   for (i = 0; i < 32; i = i + 1)
      lkup_hit_c[i] = cam_hit_c[2*i] | cam_hit_c[2*i+1];
end

// Single-writer synchronous valid-bit next state.
always @* begin
   if (rst_cond)
      valid_next_c = 64'b0;
   else if (cam_out_c)
      valid_next_c = valid_pre & ~reset_valid_c;
   else
      valid_next_c = valid_pre;
   if (wr_fire)
      valid_next_c[rw_addr_n] = wr_data[0];
end

// Read/write-through resolution.
always @* begin
   rd_data_next_c = rd_data;
   if (rd_en_n & ~rst_tri_en)
      rd_data_next_c = {addr_array[rw_addr_n], parity[rw_addr_n],
                        valid_pre[rw_addr_n]};
   if (wr_fire)
      rd_data_next_c = {wr_data[32:3], wr_data[1], wr_data[0]};
end

initial begin
   rd_en_d       = 1'b0;
   wr_en_d       = 1'b0;
   cam_en_d      = 1'b0;
   inval_mask_d  = 8'b0;
   rw_addr_d     = 6'b0;
   rst_tri_en_d1 = 1'b0;
   lkup_hit      = 32'b0;
   cam_hit       = 64'b0;
   // NOTE: addr_array, parity, valid_q, valid_bit_q and rd_data are
   // storage/output state and are intentionally NOT initialized.
end

always @(posedge rclk) begin
   rd_en_d       <= rd_en_n;
   wr_en_d       <= wr_en_n;
   rw_addr_d     <= rw_addr_n;
   cam_en_d      <= cam_en_n;
   inval_mask_d  <= inval_mask_n;
   rst_tri_en_d1 <= rst_tri_en;

   valid_q       <= valid_next_c;
   valid_bit_q   <= valid_pre;

   cam_hit       <= cam_hit_c;
   lkup_hit      <= lkup_hit_c;

   if (wr_fire) begin
      addr_array[rw_addr_n] <= wr_data[32:3];
      parity[rw_addr_n]     <= wr_data[1];
   end

   rd_data       <= rd_data_next_c;
end

endmodule
