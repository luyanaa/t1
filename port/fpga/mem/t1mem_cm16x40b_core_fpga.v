// ========== Copyright Header Begin ==========================================
//
// OpenSPARC T1 Processor File: t1mem_cm16x40b_core_fpga.v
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
// FPGA inference model for the 16 x 40 dual-ported CAM (fb/wb/rdma tags,
// registered lookup outputs).
//
// *** NEVER compile this file together with
// *** design/sys/iop/srams/rtl/t1mem_cm16x40b_core.v - same module name,
// *** alternative implementation.
//
// Parallel CAM compare is implemented as FF array + equality fabric.
//
// Dual-edge restructuring: the behavioral core samples lookup_en/key and
// compares on negedge rclk, then registers match/match_idx at the next
// posedge.  Inputs are controller flop-launched and quasi-static within
// the cycle, so the cycle-visible behavior is equivalently implemented
// single-edge: at posedge N capture key/lookup_en and compare against the
// array state after the posedge-N write into match_p_r, and register the
// match/match_idx outputs from match_p_r at posedge N+1 (same two-tick
// latency seen by the harness).  The write-vs-lookup collision naturally
// sees the NEW array value (behavioral core has no X-conflict mask).
//
// Read access matches cm16x40 (same non-zero wordline read+write -> X).
// Divergences documented in spec_cm16x40b.txt:
//   - behavioral-only $display ERROR lines omitted;
//   - arrays are never initial-initialized (no POR zeroing).
////////////////////////////////////////////////////////////////////////

module t1mem_cm16x40b_core( /*AUTOARG*/
   // Outputs
   dout, match, match_idx,
   // Inputs
   adr_w, din, write_en, rst_tri_en, adr_r, read_en, lookup_en, key,
   rclk, sehold, rst_l
   );

input   [15:0]  adr_w ;
input   [39:0]  din;
input           write_en;
input           rst_tri_en;
input   [15:0]  adr_r;
input           read_en;
output  [39:0]  dout;
input           lookup_en;
input   [39:8]  key;
output  [15:0]  match;
output  [15:0]  match_idx;
input   rclk;
input   sehold, rst_l;

reg     [39:0]  mb_cam_data[15:0] ;

reg     [15:0]  adr_w_d1;
reg     [15:0]  adr_r_d1;
reg     [39:0]  din_d1;
reg             mb_wen_d1;
reg             mb_ren_d1;
reg             rst_l_d1;
reg             rst_tri_en_d1;
reg     [39:0]  dout_r;

reg     [15:0]  match_p_r;
reg     [15:0]  match_idx_p_r;
reg     [15:0]  match_r;
reg     [15:0]  match_idx_r;

reg     [15:0]  match_p_c;
reg     [15:0]  match_idx_p_c;
reg     [39:0]  ary_after [15:0];

integer i;
integer m;

initial begin
   adr_w_d1       = 16'b0;
   adr_r_d1       = 16'b0;
   din_d1         = 40'b0;
   mb_wen_d1      = 1'b0;
   mb_ren_d1      = 1'b0;
   rst_l_d1       = 1'b0;
   rst_tri_en_d1  = 1'b0;
   dout_r         = 40'b0;
   match_r        = 16'b0;
   match_idx_r    = 16'b0;
   match_p_r      = 16'b0;
   match_idx_p_r  = 16'b0;
end

wire [15:0] adr_w_n  = sehold ? adr_w_d1  : adr_w;
wire [15:0] adr_r_n  = sehold ? adr_r_d1  : adr_r;
wire [39:0] din_n    = sehold ? din_d1    : din;
wire        mb_wen_n = sehold ? mb_wen_d1 : write_en;
wire        mb_ren_n = sehold ? mb_ren_d1 : read_en;

wire wr_fire = mb_wen_n && ~rst_tri_en && rst_l;

// Array state after this edge's write (used by the compare sampled at
// this edge so the lookup sees the post-write array, matching the
// behavioral negedge compare that follows the posedge write).
always @* begin
   for (m = 0; m < 16; m = m + 1) begin
      if (wr_fire && (adr_w_n == (16'b1 << m)))
         ary_after[m] = din_n;
      else
         ary_after[m] = mb_cam_data[m];
   end
end

// Compare in the same single-edge stage as the key/lookup capture.
always @* begin
   match_p_c = 16'b0;
   match_idx_p_c = 16'b0;
   for (m = 0; m < 16; m = m + 1) begin
      if (rst_l && lookup_en) begin
         match_p_c[m]     = (ary_after[m][39:8] === key[39:8]);
         match_idx_p_c[m] = (ary_after[m][17:8] === key[17:8]);
      end
   end
end

always @(posedge rclk) begin
   adr_w_d1      <= adr_w_n;
   adr_r_d1      <= adr_r_n;
   din_d1        <= din_n;
   mb_wen_d1     <= mb_wen_n;
   mb_ren_d1     <= mb_ren_n;
   rst_l_d1      <= rst_l;
   rst_tri_en_d1 <= rst_tri_en;

   // CAM write (one-hot non-zero wordline).
   if (wr_fire) begin
      for (i = 0; i < 16; i = i + 1)
         if (adr_w_n == (16'b1 << i))
            mb_cam_data[i] <= din_n;
   end

   // Reset clears the lookup pipeline asynchronously in the behavioral
   // core (match_p cleared at rst_l assert, registered match next clk).
   if (~rst_l) begin
      match_p_r     <= 16'b0;
      match_idx_p_r <= 16'b0;
      match_r       <= 16'b0;
      match_idx_r   <= 16'b0;
   end else begin
      match_r       <= match_p_r;
      match_idx_r   <= match_idx_p_r;
      match_p_r     <= match_p_c;
      match_idx_p_r <= match_idx_p_c;
   end

   // Read access pipeline.
   if (~rst_l) begin
      dout_r <= 40'b0;
   end else if (mb_ren_n) begin
      if (rst_tri_en) begin
         dout_r <= 40'hff_ffff_ffff;
      end else if (mb_wen_n && (adr_r_n == adr_w_n) && (adr_r_n != 16'b0)) begin
         dout_r <= {40{1'bx}};
      end else begin
         case (adr_r_n)
           16'h0000: dout_r <= 40'hff_ffff_ffff;
           16'h0001: dout_r <= mb_cam_data[0];
           16'h0002: dout_r <= mb_cam_data[1];
           16'h0004: dout_r <= mb_cam_data[2];
           16'h0008: dout_r <= mb_cam_data[3];
           16'h0010: dout_r <= mb_cam_data[4];
           16'h0020: dout_r <= mb_cam_data[5];
           16'h0040: dout_r <= mb_cam_data[6];
           16'h0080: dout_r <= mb_cam_data[7];
           16'h0100: dout_r <= mb_cam_data[8];
           16'h0200: dout_r <= mb_cam_data[9];
           16'h0400: dout_r <= mb_cam_data[10];
           16'h0800: dout_r <= mb_cam_data[11];
           16'h1000: dout_r <= mb_cam_data[12];
           16'h2000: dout_r <= mb_cam_data[13];
           16'h4000: dout_r <= mb_cam_data[14];
           16'h8000: dout_r <= mb_cam_data[15];
           default: ;
         endcase
      end
   end
end

assign dout = (~rst_l) ? 40'b0 : dout_r;
assign match = match_r;
assign match_idx = match_idx_r;

endmodule // t1mem_cm16x40b_core
