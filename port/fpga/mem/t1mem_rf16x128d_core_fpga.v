// ========== Copyright Header Begin ==========================================
//
// OpenSPARC T1 Processor File: t1mem_rf16x128d_core_fpga.v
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
// FPGA inference model for the 16 x 128 R1W1 RF with decoded one-hot
// wordlines (L2 miss-buffer data array).
//
// Round 29 (TODO 7.3): alternative implementation of the
// t1mem_rf16x128d_core module interface, written for FPGA memory-
// primitive inference (distributed RAM / flip-flops at this shallow
// depth).
//
// *** NEVER compile this file together with
// *** design/sys/iop/srams/rtl/t1mem_rf16x128d_core.v - same module name,
// *** alternative implementation.  Simulation regression uses the
// *** behavioral core; FPGA synthesis flists substitute this file.
//
// Cycle-visible contract reproduced exactly (see
// port/tb/t1mem/COLLISION_TRUTH.md):
//   - all inputs captured at posedge rclk into _d1 pipeline registers,
//     frozen while sehold is asserted; rst_tri_en_d1 captures the live
//     rst_tri_en ungated (behavioral "trigger" flop);
//   - rd_wl/wr_wl one-hot wordlines decoded to binary internally
//     (case statement, invalid/zero decode yields X like behavioral);
//   - full-word synchronous write, no mask, only on a nonzero wr_wl;
//   - read: rst_tri_en_d1 -> all-ones; else same-wordline read+write
//     conflict (wr_en_d1 & ~rst_tri_en & rd_wl_d1==wr_wl_d1) or zero
//     masked read wordline -> all-X; else array[rd_index].  The X and
//     all-ones combinational values reproduce the behavioral outputs
//     (sim-only instrumentation; synthesis treats them as don't-care);
//   - reset_l low: dout combinationally zero, writes inhibited, array
//     untouched; ren_d1 low with reset_l high: dout stale-holds the
//     last read value (implemented with a clocked hold register so no
//     latch is inferred).
//
// Same-wordline read/write collisions are structurally unreachable in
// real operation (sctag_mbctl.v:2623-2624, 2703-2704 "read and write in
// same cyc not allowed"); the model implements the contract of the
// rendered behavioral block above for completeness.
//
// Intentional divergences from the behavioral core (sim-only
// instrumentation, never fire in legal operation):
//   - X-pointer / X-write-enable $display diagnostics dropped (X does
//     not exist in synthesis);
//   - RTL_L2_POR_INIT array clear replaced by FPGA-style initial-zero of
//     pipeline/control registers only (legitimate configuration-
//     initialized state on Xilinx/Gowin/ECP5; the ARRAY is never
//     initialized here - the t1_cache_init scrub engine owns array
//     initialization in system integration).
////////////////////////////////////////////////////////////////////////

module t1mem_rf16x128d_core(/*AUTOARG*/
   // Outputs
   dout,
   // Inputs
   din, rd_wl, wr_wl, read_en, wr_en, rst_tri_en, rclk,
   reset_l, sehold
   );

   input [127:0]  din; // data input
   input [15:0]   rd_wl;   // read wordline (one-hot)
   input [15:0]   wr_wl;   // write wordline (one-hot)
   input          read_en;
   input          wr_en;   // used in conjunction with wordline/wr_en
   input          rst_tri_en ; // gates off writes during SCAN.
   input          rclk;
   input          reset_l;
   input          sehold; // hold scan in data.

   output [127:0] dout;

   // capture pipeline (posedge rclk, sehold freeze except rst_tri_en_d1)
   reg [127:0]   wrdata_d1;
   reg           wr_en_d1;
   reg [15:0]    wr_wl_d1, rd_wl_d1;
   reg           ren_d1;
   reg           rst_tri_en_d1;

   // output stale-hold register (keep=last read value while ren_d1=0)
   reg [127:0]   dout_hold;

   // FPGA configuration-initialized pipeline/control state (NOT the
   // array).  Legitimate on Xilinx/Gowin/ECP5 configuration; see header.
   initial begin
      wrdata_d1     = 128'b0;
      wr_en_d1      = 1'b0;
      wr_wl_d1      = 16'b0;
      rd_wl_d1      = 16'b0;
      ren_d1        = 1'b0;
      rst_tri_en_d1 = 1'b0;
      dout_hold     = 128'b0;
   end

   always @(posedge rclk) begin
      wrdata_d1 <= (sehold) ? wrdata_d1 : din;
      wr_en_d1  <= (sehold) ? wr_en_d1  : wr_en;
      wr_wl_d1  <= (sehold) ? wr_wl_d1  : wr_wl;
      ren_d1    <= (sehold) ? ren_d1    : read_en;
      rd_wl_d1  <= (sehold) ? rd_wl_d1  : rd_wl;

      rst_tri_en_d1 <= rst_tri_en; // not a real flop; trigger only
   end

   // memory array: async-read / sync-write, 16 x 128, full-word writes
   reg [127:0] ary [15:0];

   // ---- write decode (one-hot -> binary, X on invalid)
   reg [3:0] wr_idx;
   always @* begin
      case (wr_wl_d1)
        16'h0001: wr_idx = 4'h0;
        16'h0002: wr_idx = 4'h1;
        16'h0004: wr_idx = 4'h2;
        16'h0008: wr_idx = 4'h3;
        16'h0010: wr_idx = 4'h4;
        16'h0020: wr_idx = 4'h5;
        16'h0040: wr_idx = 4'h6;
        16'h0080: wr_idx = 4'h7;
        16'h0100: wr_idx = 4'h8;
        16'h0200: wr_idx = 4'h9;
        16'h0400: wr_idx = 4'ha;
        16'h0800: wr_idx = 4'hb;
        16'h1000: wr_idx = 4'hc;
        16'h2000: wr_idx = 4'hd;
        16'h4000: wr_idx = 4'he;
        16'h8000: wr_idx = 4'hf;
        default:  wr_idx = 4'bx;
      endcase
   end

   wire wr_onehot = (wr_wl_d1 != 16'b0) &&
                    ((wr_wl_d1 & (wr_wl_d1 - 16'b1)) == 16'b0);
   wire wr_fire   = reset_l && wr_en_d1 && !rst_tri_en && wr_onehot;

   always @(posedge rclk) begin
      if (wr_fire)
         ary[wr_idx] <= wrdata_d1;
   end

   // ---- read decode (one-hot after rst_tri_en masking)
   wire [15:0] rd_wl_masked = rd_wl_d1 & {16{~rst_tri_en}};

   reg [3:0] rd_idx;
   always @* begin
      case (rd_wl_masked)
        16'h0001: rd_idx = 4'h0;
        16'h0002: rd_idx = 4'h1;
        16'h0004: rd_idx = 4'h2;
        16'h0008: rd_idx = 4'h3;
        16'h0010: rd_idx = 4'h4;
        16'h0020: rd_idx = 4'h5;
        16'h0040: rd_idx = 4'h6;
        16'h0080: rd_idx = 4'h7;
        16'h0100: rd_idx = 4'h8;
        16'h0200: rd_idx = 4'h9;
        16'h0400: rd_idx = 4'ha;
        16'h0800: rd_idx = 4'hb;
        16'h1000: rd_idx = 4'hc;
        16'h2000: rd_idx = 4'hd;
        16'h4000: rd_idx = 4'he;
        16'h8000: rd_idx = 4'hf;
        default:  rd_idx = 4'bx;
      endcase
   end

   wire rd_zero     = (rd_wl_masked == 16'b0);
   wire rd_conflict = (wr_en_d1 && !rst_tri_en &&
                       (rd_wl_d1 == wr_wl_d1)) || rd_zero;

   wire [127:0] rd_array = ary[rd_idx];
   wire [127:0] rd_data  = rst_tri_en_d1 ? {128{1'b1}} :
                           rd_conflict   ? {128{1'bx}} : rd_array;

   // dout behavior: reset_l low -> 0; reset_l high and ren_d1=1 ->
   // rd_data; reset_l high and ren_d1=0 -> stale-hold last read value.
   // The hold register is clocked so no level-sensitive latch is
   // inferred.
   always @(posedge rclk) begin
      if (!reset_l)
         dout_hold <= 128'b0;
      else if (ren_d1)
         dout_hold <= rd_data;
   end

   assign dout = (!reset_l) ? 128'b0 :
                 (ren_d1)   ? rd_data : dout_hold;

endmodule // t1mem_rf16x128d_core
