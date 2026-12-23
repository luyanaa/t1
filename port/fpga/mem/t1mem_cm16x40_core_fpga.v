// ========== Copyright Header Begin ==========================================
//
// OpenSPARC T1 Processor File: t1mem_cm16x40_core_fpga.v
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
// FPGA inference model for the 16 x 40 miss-buffer CAM (L2 tags).
//
// *** NEVER compile this file together with
// *** design/sys/iop/srams/rtl/t1mem_cm16x40_core.v - same module name,
// *** alternative implementation.
//
// CAM semantics: every entry is compared in parallel with the lookup key,
// so this is implemented as a flip-flop array (storage) plus parallel
// equality comparator fabric.  It is NOT a BRAM/LUTRAM inference; LUT/FF
// counts are intentionally significant.
//
// Cycle-visible contract reproduced:
//   - adr_w/adr_r/din/write_en/read_en/lookup_en/key capture at posedge
//     rclk into d1 registers, frozen while sehold is high;
//   - write to a one-hot non-zero adr_w lands at that same posedge
//     (equivalent to the behavioral Phase-1 write), qualified by the live
//     rst_l and ~rst_tri_en;
//   - lookup is a combinational parallel compare of the d1-captured key
//     against the array state after that edge (plain equality, NO
//     write-conflict X mask - the behavioral X mask is simulation-only
//     pessimism; hardware is masked by external valid bits and the
//     C3->C1 bypass, see COLLISION_TRUTH.md);
//   - dout is a registered capture of the read access: stale-holds when
//     read_en_d1=0, zero when rst_l=0 (combinational), all-ones for
//     adr_r=0 or rst_tri_en=1, X on non-zero same-address read+write;
//   - wordline 0 reads as all-ones and writes nothing.
//
// Divergences documented in spec_cm16x40.txt:
//   - the behavioral X-conflict mask on the written entry's match bits;
//   - behavioral-only $display ERROR lines omitted;
//   - arrays are never initial-initialized (no POR zeroing), so the
//     zero-key/POR golden rule differs for never-written entries.
////////////////////////////////////////////////////////////////////////

module t1mem_cm16x40_core( /*AUTOARG*/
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
reg             lookup_en_d1;
reg     [39:8]  key_d1;
reg             rst_l_d1;
reg             rst_tri_en_d1;
reg     [39:0]  dout_r;

reg     [15:0]  match_p;
reg     [15:0]  match_idx_p;

integer i;
integer m;

initial begin
   adr_w_d1      = 16'b0;
   adr_r_d1      = 16'b0;
   din_d1        = 40'b0;
   mb_wen_d1     = 1'b0;
   mb_ren_d1     = 1'b0;
   lookup_en_d1  = 1'b0;
   key_d1        = 32'b0;
   rst_l_d1      = 1'b0;
   rst_tri_en_d1 = 1'b0;
   dout_r        = 40'b0;
end

// effective new pipeline values (respect sehold freeze)
wire [15:0] adr_w_n  = sehold ? adr_w_d1  : adr_w;
wire [15:0] adr_r_n  = sehold ? adr_r_d1  : adr_r;
wire [39:0] din_n    = sehold ? din_d1    : din;
wire        mb_wen_n = sehold ? mb_wen_d1 : write_en;
wire        mb_ren_n = sehold ? mb_ren_d1 : read_en;
wire        lookup_n = sehold ? lookup_en_d1 : lookup_en;
wire [39:8] key_n    = sehold ? key_d1    : key;

always @(posedge rclk) begin
   adr_w_d1      <= adr_w_n;
   adr_r_d1      <= adr_r_n;
   din_d1        <= din_n;
   mb_wen_d1     <= mb_wen_n;
   mb_ren_d1     <= mb_ren_n;
   lookup_en_d1  <= lookup_n;
   key_d1        <= key_n;
   rst_l_d1      <= rst_l;
   rst_tri_en_d1 <= rst_tri_en;

   // CAM write: one-hot non-zero wordline only (addr 0 does nothing).
   if (mb_wen_n && ~rst_tri_en && rst_l) begin
      for (i = 0; i < 16; i = i + 1)
         if (adr_w_n == (16'b1 << i))
            mb_cam_data[i] <= din_n;
   end
end

// Parallel CAM compare: plain equality, no write-conflict X mask.
always @* begin
   match_p = 16'b0;
   match_idx_p = 16'b0;
   for (m = 0; m < 16; m = m + 1) begin
      if (rst_l && lookup_en_d1) begin
         match_p[m]     = (mb_cam_data[m][39:8] === key_d1[39:8]);
         match_idx_p[m] = (mb_cam_data[m][17:8] === key_d1[17:8]);
      end
   end
end

assign match = match_p;
assign match_idx = match_idx_p;

// Read access: posedge-sampled result register, stale-hold when ren=0.
always @(posedge rclk) begin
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
           default: ; // hold (behavioral default only displays an error)
         endcase
      end
   end
end

// Combinational reset clear on dout (rst_l low clears immediately).
assign dout = (~rst_l) ? 40'b0 : dout_r;

endmodule // t1mem_cm16x40_core
