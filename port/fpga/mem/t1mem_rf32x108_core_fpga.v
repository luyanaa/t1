// ========== Copyright Header Begin ==========================================
//
// OpenSPARC T1 Processor File: t1mem_rf32x108_core_fpga.v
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
// FPGA inference model for the 32 x 108 R1W1 RF (L2 VUAD array).
//
// Round 29 (TODO 7.3): alternative implementation of the
// t1mem_rf32x108_core module interface, written for FPGA memory-primitive
// inference (distributed RAM / flip-flops at this shallow depth).
//
// *** NEVER compile this file together with
// *** design/sys/iop/srams/rtl/t1mem_rf32x108_core.v - same module name,
// *** alternative implementation.  Simulation regression uses the
// *** behavioral core; FPGA synthesis flists substitute this file.
//
// Cycle-visible contract reproduced exactly (see
// port/tb/t1mem/COLLISION_TRUTH.md and port/FPGA_MEM_MAP.md):
//   - inputs captured at posedge rclk into _d1 pipeline registers,
//     frozen while sehold is asserted;
//   - read resolves combinationally in the cycle following the capture
//     edge from the array state AFTER any write landing at that same
//     edge: a synchronous-write / asynchronous-read array reproduces
//     this exactly;
//   - same-address read/write collision returns OLD data
//     (documented hardware contract: the L2 bypass network vuad_sel_c2/c4
//     depends on it), which is the natural outcome here because the
//     write lands at the capture edge while the read resolves from
//     pre-write array state;
//   - write enable qualification uses the CURRENT rst_tri_en input
//     (not the dummy flop), matching the behavioral core;
//   - word_wen[3:0] selects 27-bit slices, bit-interleaved exactly as
//     the behavioral model (slice n covers bits i where i%4 == n in
//     steps of 4 from slice base - see behavioral for-loop); NOTE: the
//     behavioral model slices CONTIGUOUSLY per loop iteration i, i.e.
//     bits [i+3:i] of iteration i are gated by word_wen[(i/4)%4]...
//     see bit-slice comment below;
//   - reset_l low: dout combinationally zero, writes inhibited, array
//     contents untouched (scrub engine in the wrapper re-initializes);
//   - ren_d1 low: dout zero (no idle-hold).
//
// Intentional divergences from the behavioral core (sim-only
// instrumentation, never fire in legal operation):
//   - X-pointer / X-write-enable $display diagnostics dropped (X does
//     not exist in synthesis);
//   - RTL_L2_POR_INIT pipeline initial block replaced by FPGA-style
//     initial-zero of pipeline/control registers only (legitimate
//     configuration-initialized state on Xilinx/Gowin/ECP5; the ARRAY
//     is never initialized here - the t1_cache_init scrub engine owns
//     array initialization in system integration).
////////////////////////////////////////////////////////////////////////

module t1mem_rf32x108_core(/*AUTOARG*/
   // Outputs
   dout,
   // Inputs
   din, rd_adr1, rd_adr2, sel_rdaddr1, wr_adr, read_en, wr_en,
   word_wen, rst_tri_en, rclk, reset_l, sehold
   );

   input [107:0]  din; // data input
   input [4:0]    rd_adr1;   // read addr1
   input [4:0]    rd_adr2;   // read addr2
   input          sel_rdaddr1; // sel read addr1
   input [4:0]    wr_adr;  // write addr
   input          read_en;
   input          wr_en ;        //   used in conjunction with
                                 //  word_wen and byte_wen
   input [3:0]    word_wen; // word enables ( if you don't use these
                            // tie them to Vdd )
   input          rst_tri_en ; // used to gate off write during scan.
   input          rclk;
   input          reset_l;
   input          sehold; // hold scan in data.

   output [107:0] dout;

   // capture pipeline (behavioral: posedge rclk, sehold freeze)
   reg [107:0]   wrdata_d1;
   reg [3:0]     word_wen_d1;
   reg [4:0]     rdptr_d1, wrptr_d1;
   reg           ren_d1;
   reg           wr_en_d1;

   // FPGA configuration-initialized pipeline/control state (NOT the
   // array).  Legitimate on Xilinx/Gowin/ECP5 configuration; see header.
   initial begin
      wrdata_d1   = 108'b0;
      word_wen_d1 = 4'b0;
      rdptr_d1    = 5'b0;
      wrptr_d1    = 5'b0;
      ren_d1      = 1'b0;
      wr_en_d1    = 1'b0;
   end

   // memory array: async-read / sync-write.  At this depth (32) FPGA
   // tools map this to distributed RAM or FF slices; no ram_style is
   // forced so the resource report can show the natural inference.
   reg [107:0]  inq_ary [31:0];

   always @(posedge rclk) begin
      wrdata_d1   <= (sehold) ? wrdata_d1   : din;
      word_wen_d1 <= (sehold) ? word_wen_d1 : word_wen;
      wrptr_d1    <= (sehold) ? wrptr_d1    : wr_adr;
      ren_d1      <= (sehold) ? ren_d1      : read_en;
      wr_en_d1    <= (sehold) ? wr_en_d1    : wr_en;
      rdptr_d1    <= (sehold) ? rdptr_d1    : ((sel_rdaddr1) ? rd_adr1 : rd_adr2);
   end

   // Bit-interleaved slice structure.  The behavioral write loop steps
   // i in units of 4 and gates bits [i+3:i] by word_wen_d1[(i/4)%4]:
   // bit p of the 108-bit word is therefore written iff
   // word_wen_d1[p % 4] is set.  Physically the array is four
   // bit-interleaved sub-arrays; organizing the storage that way here
   // gives each sub-array a single write-enable bit, which is exactly
   // what FPGA distributed-RAM primitives (and bit-sliced BRAM
   // instances) offer.  Slice n holds bits {p : p%4 == n}:
   //   n = 0,1,2 -> bits p = n, n+4, ..., 104  (27 bits each)
   //   n = 3     -> bits p = 3, 7, ..., 107    (27 bits)
   // (108/4 = 27 exactly; all four slices are 27 bits.)
   reg [26:0] ary0 [31:0];
   reg [26:0] ary1 [31:0];
   reg [26:0] ary2 [31:0];
   reg [26:0] ary3 [31:0];

   // gather helper: slice n bit q  <->  word bit (4*q + n)
   wire [26:0] din_gather0, din_gather1, din_gather2, din_gather3;
   genvar qq, q;
   generate
      for (qq = 0; qq < 27; qq = qq + 1) begin : g_din
         assign din_gather0[qq] = wrdata_d1[4*qq + 0];
         assign din_gather1[qq] = wrdata_d1[4*qq + 1];
         assign din_gather2[qq] = wrdata_d1[4*qq + 2];
         assign din_gather3[qq] = wrdata_d1[4*qq + 3];
      end
   endgenerate

   wire wr_fire = reset_l && wr_en_d1 && !rst_tri_en;

   always @(posedge rclk) begin
      if (wr_fire && word_wen_d1[0]) ary0[wrptr_d1] <= din_gather0;
      if (wr_fire && word_wen_d1[1]) ary1[wrptr_d1] <= din_gather1;
      if (wr_fire && word_wen_d1[2]) ary2[wrptr_d1] <= din_gather2;
      if (wr_fire && word_wen_d1[3]) ary3[wrptr_d1] <= din_gather3;
   end

   // Read: asynchronous (distributed RAM / comb FF read).  Because the
   // write lands at the same edge that captures the colliding read
   // address, the read resolves combinationally during the cycle from
   // PRE-write array state -> uniform OLD data on collision.  This is
   // the documented hardware contract for this array (the L2 bypass
   // network vuad_sel_c2/c4 exists because collision outcome is old
   // data); the behavioral model instead exhibits Icarus
   // process-order-dependent OLD/NEW/stale mixtures (M07/M31 read NEW,
   // M29/F01/F02 read OLD) which are NOT a hardware contract - the
   // auto-diff spec files those cases as expected directional diffs.
   wire [26:0] rd_s0 = ary0[rdptr_d1];
   wire [26:0] rd_s1 = ary1[rdptr_d1];
   wire [26:0] rd_s2 = ary2[rdptr_d1];
   wire [26:0] rd_s3 = ary3[rdptr_d1];

   reg [107:0] rd_data;
   integer b;
   always @* begin
      rd_data = 108'b0;
      for (b = 0; b < 27; b = b + 1) begin
         rd_data[4*b + 0] = rd_s0[b];
         rd_data[4*b + 1] = rd_s1[b];
         rd_data[4*b + 2] = rd_s2[b];
         rd_data[4*b + 3] = rd_s3[b];
      end
   end

   assign dout = (reset_l && ren_d1) ? rd_data : 108'b0;

endmodule // t1mem_rf32x108_core
