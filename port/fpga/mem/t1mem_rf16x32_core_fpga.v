// ========== Copyright Header Begin ==========================================
//
// OpenSPARC T1 Processor File: t1mem_rf16x32_core_fpga.v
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
// FPGA inference model for the 512-bit icache/dcache valid-bit array
// (bw_r_rf16x32: 32 sets x 4 lines x 4 ways x 1b, 5-bit set from
// wr_adr[6:2], line/way selected by bit_wen[15:0]).
//
// Round 29 (TODO 7.3): alternative implementation of the
// t1mem_rf16x32_core module interface, written for FPGA memory-primitive
// inference (distributed RAM / flip-flops at this shallow depth).
//
// *** NEVER compile this file together with
// *** design/sys/iop/srams/rtl/t1mem_rf16x32_core.v - same module name,
// *** alternative implementation.  Simulation regression uses the
// *** behavioral core; FPGA synthesis flists substitute this file.
//
// Cycle-visible contract reproduced exactly (see
// port/tb/t1mem/COLLISION_TRUTH.md bw_r_rf16x32 and the bench):
//   - inputs (rd_en/wr_en, rd_index = rd_adr1_sel ? rd_adr1 : rd_adr2,
//     wr_adr[6:2], bit_wen[15:0], din) capture at posedge rclk into _d1
//     pipeline registers, frozen while sehold is asserted;
//   - dout is the 4 way valid bits of the selected set/line, and is
//     combinationally zero when reset_l is low or rdreq_d1 is low
//     (idle/no-read zeroes, it does not hold);
//   - bit_wen[15:0] is bit-granular over the 16 valid bits of a set:
//     bit 4*line+way enables writing din into that line/way bit of the
//     set selected by wr_adr[6:2]; write is suppressed while reset_l is
//     low or rst_tri_en is high;
//   - the behavioral negedge-write / high-phase SA-latch structure is
//     restructured to a synchronous posedge write plus asynchronous read
//     mux.  The write of the inputs captured at posedge N lands at
//     posedge N+1 (the cycle boundary at which the behavioral negedge
//     write is visible to the next captured read), and the read resolves
//     combinationally from the array state before that write.  This makes
//     the cycle-visible result on every non-collision case identical to
//     the behavioral core, including the latch high/low phase behavior
//     of the bench (the read value can only change at a posedge).
//
// Same-set read/write collision resolution (binding architectural
// decision):
//
//   The behavioral core's merge table (when rd_index_d1[6:2] ==
//   wr_index_d1[6:2], with wr_data = bit_wen_d1[read-line slice] and
//   wrreq_d1 & ~rst_all):
//       old0/new0 -> 0,  old0/new1 -> X,
//       old1/new0 -> 0,  old1/new1 -> 1.
//   Such collisions ARE reachable (icv: fetch read vs invalidate/ASI
//   write; dva: load-E read vs fill/snoop-E write) and the consumers have
//   NO bypass.  X is not implementable in hardware, so this model
//   implements the uniform OLD-data collision outcome: a read resolves
//   from the pre-write array state.
//
//   Justification (orchestrator decision, recorded verbatim):
//   "(1) for the fill/validate direction, OLD is the conservative-safe
//   outcome - a load reading the colliding valid bit sees valid=0, takes
//   a miss, and orders behind the completing fill; NEW would expose a hit
//   on data whose array write has not yet landed (coherence violation);
//   (2) for the invalidate direction, OLD means the load observes the
//   pre-invalidation state, which is TSO-defensible because the load can
//   be ordered before the store that caused the invalidation; (3) the
//   behavioral X for old0->new1 documents that the original authors did
//   not define this case - it is sim-only pessimism, not a contract."
//   The behavioral old1/new0 -> 0 result (invalidate visible immediately)
//   is the only non-X case where OLD differs from the behavioral table;
//   those bench keys are spec-excepted in spec_rf16x32.txt with this
//   justification text.
//
// Intentional divergences from the behavioral core (sim-only
// instrumentation, never fire in legal operation):
//   - the X read/collision instrumentation and synopsys translate_off
//     monitor area are dropped (X does not exist in synthesis);
//   - pipeline/control registers are initial-zeroed (legitimate
//     configuration-initialized state on Xilinx/Gowin/ECP5); the ARRAY is
//     NEVER initialized here - the t1_cache_init scrub engine owns array
//     initialization in system integration.
////////////////////////////////////////////////////////////////////////

module t1mem_rf16x32_core(/*AUTOARG*/
   // Outputs
   dout,
   // Inputs
   rclk, reset_l, sehold, rst_tri_en, rd_adr1, rd_adr2,
   rd_adr1_sel, rd_en, wr_adr, wr_en, bit_wen, din
   );

   input        rclk;
   input        reset_l;
   input        sehold;       // scan enable hold
   input        rst_tri_en;

   // 11:5(I);10:4(D)
   input [6:0]  rd_adr1;      // rd address-1
   input [6:0]  rd_adr2;      // rd address-2
   input        rd_adr1_sel;  // sel rd addr 1
   input        rd_en;        // rd enable

   // 11:7(I);10:6(D)
   input [6:2]  wr_adr;       // wr address (set)
   input        wr_en;        // wr enable
   input [15:0] bit_wen;      // write enable with bit select
   input        din;          // write data

   output [3:0] dout;         // valid bits for tag compare

   // mux merged with flop on read index
   wire [6:0] rd_index = rd_adr1_sel ? rd_adr1 : rd_adr2;

   // capture pipeline (behavioral: posedge rclk, sehold freeze)
   reg [6:2]  wr_index_d1;
   reg [6:0]  rd_index_d1;
   reg        rdreq_d1;
   reg        wrreq_d1;
   reg [15:0] bit_wen_d1;
   reg        din_d1;

   // FPGA configuration-initialized pipeline/control state (NOT the
   // array).  Legitimate on Xilinx/Gowin/ECP5 configuration; see header.
   initial begin
      wr_index_d1 = 5'b0;
      rd_index_d1 = 7'b0;
      rdreq_d1    = 1'b0;
      wrreq_d1    = 1'b0;
      bit_wen_d1  = 16'b0;
      din_d1      = 1'b0;
   end

   always @(posedge rclk) begin
      if (~sehold) begin
         rdreq_d1    <= rd_en;
         wrreq_d1    <= wr_en;
         rd_index_d1 <= rd_index;
         wr_index_d1 <= wr_adr;
         bit_wen_d1  <= bit_wen;
         din_d1      <= din;
      end
   end

   // 512-bit storage array: idcv_ary[{set[4:0], line[1:0], way[1:0]}].
   // Async-read / sync-write.  At this shallow depth FPGA tools map this
   // to distributed RAM or FF slices; no ram_style is forced so the
   // resource report shows the natural inference.  NEVER initialized.
   reg [511:0] idcv_ary;

   // Write: synchronous posedge write of the PREVIOUS cycle's captured
   // write controls (the write lands at the same edge that captures the
   // next read, matching the behavioral negedge-write visibility).  The
   // array holds the pre-write data for the read captured at this edge,
   // which yields the uniform OLD-data collision outcome.
   wire wr_fire = wrreq_d1 && reset_l && !rst_tri_en;

   always @(posedge rclk) begin
      if (wr_fire) begin
         // line 0 (set, 2'b00, way)
         if (bit_wen_d1[0])  idcv_ary[{wr_index_d1[6:2], 2'b00, 2'b00}] <= din_d1;
         if (bit_wen_d1[1])  idcv_ary[{wr_index_d1[6:2], 2'b00, 2'b01}] <= din_d1;
         if (bit_wen_d1[2])  idcv_ary[{wr_index_d1[6:2], 2'b00, 2'b10}] <= din_d1;
         if (bit_wen_d1[3])  idcv_ary[{wr_index_d1[6:2], 2'b00, 2'b11}] <= din_d1;
         // line 1
         if (bit_wen_d1[4])  idcv_ary[{wr_index_d1[6:2], 2'b01, 2'b00}] <= din_d1;
         if (bit_wen_d1[5])  idcv_ary[{wr_index_d1[6:2], 2'b01, 2'b01}] <= din_d1;
         if (bit_wen_d1[6])  idcv_ary[{wr_index_d1[6:2], 2'b01, 2'b10}] <= din_d1;
         if (bit_wen_d1[7])  idcv_ary[{wr_index_d1[6:2], 2'b01, 2'b11}] <= din_d1;
         // line 2
         if (bit_wen_d1[8])  idcv_ary[{wr_index_d1[6:2], 2'b10, 2'b00}] <= din_d1;
         if (bit_wen_d1[9])  idcv_ary[{wr_index_d1[6:2], 2'b10, 2'b01}] <= din_d1;
         if (bit_wen_d1[10]) idcv_ary[{wr_index_d1[6:2], 2'b10, 2'b10}] <= din_d1;
         if (bit_wen_d1[11]) idcv_ary[{wr_index_d1[6:2], 2'b10, 2'b11}] <= din_d1;
         // line 3
         if (bit_wen_d1[12]) idcv_ary[{wr_index_d1[6:2], 2'b11, 2'b00}] <= din_d1;
         if (bit_wen_d1[13]) idcv_ary[{wr_index_d1[6:2], 2'b11, 2'b01}] <= din_d1;
         if (bit_wen_d1[14]) idcv_ary[{wr_index_d1[6:2], 2'b11, 2'b10}] <= din_d1;
         if (bit_wen_d1[15]) idcv_ary[{wr_index_d1[6:2], 2'b11, 2'b11}] <= din_d1;
      end
   end

   // Read: asynchronous mux over the 4 ways of the selected set/line.
   wire [3:0] rd_data;
   assign rd_data[0] = idcv_ary[{rd_index_d1[6:2], rd_index_d1[1:0], 2'b00}];
   assign rd_data[1] = idcv_ary[{rd_index_d1[6:2], rd_index_d1[1:0], 2'b01}];
   assign rd_data[2] = idcv_ary[{rd_index_d1[6:2], rd_index_d1[1:0], 2'b10}];
   assign rd_data[3] = idcv_ary[{rd_index_d1[6:2], rd_index_d1[1:0], 2'b11}];

   assign dout = (reset_l && rdreq_d1) ? rd_data : 4'b0000;

endmodule // t1mem_rf16x32_core
