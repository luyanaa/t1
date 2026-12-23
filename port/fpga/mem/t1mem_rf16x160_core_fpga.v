// ========== Copyright Header Begin ==========================================
//
// OpenSPARC T1 Processor File: t1mem_rf16x160_core_fpga.v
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
// FPGA inference model for the 16 x 160 R1W1 RF (L2 IQ/OQ, FPU inq,
// scbuf FB/WB/RDMA, TLU mra).
//
// Round 29 (TODO 7.3): alternative implementation of the
// t1mem_rf16x160_core module interface, written for FPGA memory-primitive
// inference (distributed RAM / flip-flops at this shallow depth).
//
// *** NEVER compile this file together with
// *** design/sys/iop/srams/rtl/t1mem_rf16x160_core.v - same module name,
// *** alternative implementation.  Simulation regression uses the
// *** behavioral core; FPGA synthesis flists substitute this file.
//
// Cycle-visible contract reproduced exactly (see
// port/tb/t1mem/COLLISION_TRUTH.md):
//   - write-side inputs (din, wr_en, word_wen, byte_wen, wr_adr) are
//     captured at posedge wr_clk into _d1 pipeline registers, frozen
//     while sehold is asserted;
//   - read-side inputs (read_en, rd_adr) are captured at posedge rd_clk
//     into _d1 pipeline registers, frozen while sehold is asserted; the
//     two clock ports are kept separate even though every instantiation
//     drives them from the same clock;
//   - array writes are synchronous to wr_clk and read resolution is
//     asynchronous from the array state visible after the capture edge,
//     reproducing the uniform OLD-data outcome on same-entry collisions
//     (the IQ/OQ/FPU consumers forward new data with external bypass
//     networks: sctag_iqctl.v:406, sctag_oqctl.v:1178-1204,
//     fpu_in_ctl.v:433);
//   - write mask: each 8-bit byte j is gated by byte_wen_d1[j] and each
//     of its bits by word_wen_d1[p%4] (bit-interleaved within the byte,
//     repeating at offsets 0..7), replicated exactly from the behavioral
//     write loop;
//   - write enable qualification uses the CURRENT rst_tri_en input
//     (not a dummy flop), matching the behavioral core;
//   - reset_l low: dout combinationally zero, writes inhibited, array
//     contents untouched;
//   - ren_d1 low with reset_l high: dout stale-holds the last read value
//     (behavioral read branch does nothing), implemented here with a
//     clocked hold register so no latch is inferred.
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

module t1mem_rf16x160_core(/*AUTOARG*/
   // Outputs
   dout,
   // Inputs
   din, rd_adr, wr_adr, read_en, wr_en, rst_tri_en, word_wen,
   byte_wen, rd_clk, wr_clk, reset_l, sehold
   );

   input [159:0]  din; // data input
   input [3:0]    rd_adr;   // read addr
   input [3:0]    wr_adr;  // write addr
   input          read_en;
   input          wr_en;   // used in conjunction with word_wen/byte_wen
   input          rst_tri_en ; // gates off writes during SCAN.
   input [3:0]    word_wen; // word enables ( tie to Vdd if unused )
   input [19:0]   byte_wen; // byte enables ( tie to Vdd if unused )
   input          rd_clk;
   input          wr_clk;
   input          reset_l;
   input          sehold; // hold scan in data.

   output [159:0] dout;

   // write-side capture pipeline (posedge wr_clk, sehold freeze)
   reg [159:0]   wrdata_d1;
   reg [3:0]     word_wen_d1;
   reg [19:0]    byte_wen_d1;
   reg [3:0]     wrptr_d1;
   reg           wr_en_d1;

   // read-side capture pipeline (posedge rd_clk, sehold freeze)
   reg [3:0]     rdptr_d1;
   reg           ren_d1;

   // output stale-hold register (keep=last read value while ren_d1=0)
   reg [159:0]   dout_hold;

   // FPGA configuration-initialized pipeline/control state (NOT the
   // array).  Legitimate on Xilinx/Gowin/ECP5 configuration; see header.
   initial begin
      wrdata_d1   = 160'b0;
      word_wen_d1 = 4'b0;
      byte_wen_d1 = 20'b0;
      wrptr_d1    = 4'b0;
      wr_en_d1    = 1'b0;
      rdptr_d1    = 4'b0;
      ren_d1      = 1'b0;
      dout_hold   = 160'b0;
   end

   always @(posedge wr_clk) begin
      wrdata_d1   <= (sehold) ? wrdata_d1   : din;
      wr_en_d1    <= (sehold) ? wr_en_d1    : wr_en;
      word_wen_d1 <= (sehold) ? word_wen_d1 : word_wen;
      byte_wen_d1 <= (sehold) ? byte_wen_d1 : byte_wen;
      wrptr_d1    <= (sehold) ? wrptr_d1    : wr_adr;
   end

   always @(posedge rd_clk) begin
      ren_d1   <= (sehold) ? ren_d1   : read_en;
      rdptr_d1 <= (sehold) ? rdptr_d1 : rd_adr;
   end

   wire wr_fire = reset_l && wr_en_d1 && !rst_tri_en;

   // Bit-interleaved slice organization.  The behavioral write loop
   // steps i by 8 (byte index j = i/8) and writes bits i+0..i+7 with
   // word_wen_d1[(bit offset) % 4] and byte_wen_d1[j].  Hence bit p of
   // the 160-bit word is written iff word_wen_d1[p % 4] and
   // byte_wen_d1[p / 8] are set.  Each byte therefore splits into four
   // 2-bit word-lane slices (offsets k and k+4 share word_wen[k]):
   // 20 bytes x 4 lanes = 80 16x2 slices, each with a single write
   // enable, which is exactly what FPGA distributed-RAM primitives offer.
   wire [159:0] rd_data;

   genvar gj, gk;
   generate
      for (gj = 0; gj < 20; gj = gj + 1) begin : g_byte
         for (gk = 0; gk < 4; gk = gk + 1) begin : g_lane
            reg [1:0] mem [0:15];
            always @(posedge wr_clk) begin
               if (wr_fire && word_wen_d1[gk] && byte_wen_d1[gj])
                  mem[wrptr_d1] <= {wrdata_d1[8*gj + gk + 4],
                                    wrdata_d1[8*gj + gk]};
            end
            wire [1:0] rd_word;
            assign rd_word = mem[rdptr_d1];
            assign rd_data[8*gj + gk]     = rd_word[0];
            assign rd_data[8*gj + gk + 4] = rd_word[1];
         end
      end
   endgenerate

   // Read is asynchronous from the array.  The write of the colliding
   // capture edge has not yet landed when the combinational read
   // resolves from the pre-edge array state -> uniform OLD data, the
   // documented hardware contract for this array (IQ/OQ/FPU bypass
   // networks forward the new data).
   //
   // dout behavior: reset_l low -> 0; reset_l high and ren_d1=1 ->
   // current array read; reset_l high and ren_d1=0 -> stale-hold last
   // read value.  The hold register is clocked so no level-sensitive
   // latch is inferred; its capture happens on the edge where a read
   // was previously active, preserving the value that was being shown.
   always @(posedge rd_clk) begin
      if (!reset_l)
         dout_hold <= 160'b0;
      else if (ren_d1)
         dout_hold <= rd_data;
   end

   assign dout = (!reset_l) ? 160'b0 :
                 (ren_d1)   ? rd_data : dout_hold;

endmodule // t1mem_rf16x160_core
