// ========== Copyright Header Begin ==========================================
//
// OpenSPARC T1 Processor File: t1mem_rf32x152b_core_fpga.v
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
// FPGA inference model for the 32 x 152 R1W1 DFQ register file
// (LSU D$ fill queue).
//
// Round 29 (TODO 7.3): alternative implementation of the
// t1mem_rf32x152b_core module interface, written for FPGA
// memory-primitive inference (distributed RAM at this shallow depth).
//
// *** NEVER compile this file together with
// *** design/sys/iop/srams/rtl/t1mem_rf32x152b_core.v - same module name,
// *** alternative implementation.  Simulation regression uses the
// *** behavioral core; FPGA synthesis flists substitute this file.
//
// Cycle-visible contract reproduced exactly (see
// port/tb/t1mem/COLLISION_TRUTH.md and port/FPGA_MEM_MAP.md):
//   - inputs are captured at posedge rclk into _d1 pipeline registers,
//     frozen while sehold is asserted (the sehold mux selects the
//     captured value; the behavioural core drives its access logic from
//     the combinational mux output, so live inputs are used when
//     sehold=0 and recirculated _d1 values when sehold=1);
//   - full-word synchronous write at posedge rclk when
//     wr_en (sehold-muxed) & ~rst_tri_en & reset_l; the array is
//     never initialised here (the wrapper/integration owns POR state);
//   - registered read at posedge rclk when rd_en (sehold-muxed) is set
//     (NOT gated by reset_l: a read while reset_l is low overwrites the
//     reset-induced X with stored data, matching the behavioral core);
//   - same-address read/write collision BYPASSES THE NEW WRITE DATA.
//     This is a hardware contract, not an Icarus artifact: the DFQ read
//     address is the lookahead pointer (lsu_qctl2.v:1765-1767 advances
//     rptr in the same cycle the popped slot is rewritten), so the
//     architectural collision outcome is the incoming entry.  The model
//     reproduces the deterministic bypass (`if (wr_vld & addr match)
//     local_dout <= din`) rather than the pre-write array word;
//   - reset_l assertion AND release drive dout to all-X until a read
//     overwrites it, as recorded by the behavioral `always @(~reset_l)`
//     block (the TB records X at both edges).  This is modelled
//     synchronously with posedge-rclk flags plus a combinational output
//     mux (no asynchronous/latch element): `reset_x_pending` is set by
//     any clock edge while reset_l is low or by reset release and cleared
//     by the next read; `rd_while_rst_low` lets a read performed while
//     reset_l is low expose stored data before release re-injects X.
//
// Intentional divergences from the behavioral core (sim-only
// instrumentation, never fire in legal operation):
//   - X-pointer / X-write-enable $display diagnostics dropped (X does
//     not exist in synthesis);
//   - RTL_L2_POR_INIT pipeline initial block replaced by FPGA-style
//     initial-zero of pipeline/control/output registers only (the ARRAY
//     is never initialized here - integration owns array initialization).
////////////////////////////////////////////////////////////////////////

module t1mem_rf32x152b_core(/*AUTOARG*/
   // Outputs
   dout,
   // Inputs
   rd_en, rd_adr, wr_en, wr_adr, din,
   se, sehold, rclk, rst_tri_en, reset_l
   );

   parameter NUMENTRIES = 32 ;     // number of entries in dfq

   input [4:0]    rd_adr;     // read adr.
   input          rd_en;      // read pointer
   input          wr_en;      // write pointer vld
   input [4:0]    wr_adr;     // write adr.
   input [151:0]  din;        // wr data
   input          rclk;       // clock
   input          reset_l;    // active low reset
   input          rst_tri_en; // reset and scan
   input          sehold;     // scan hold
   input          se;         // scan enable

   output [151:0] dout;       // data read out

   // capture pipeline (behavioral: posedge rclk, sehold freeze)
   reg [4:0]     rd_adr_d1;
   reg           rd_en_d1;
   reg [4:0]     wr_adr_d1;
   reg           wr_en_d1;
   reg [151:0]   din_d1;

   // output register and synchronous reset-X tracking
   reg [151:0]   local_dout;
   reg           reset_x_pending;
   reg           rd_while_rst_low;

   // FPGA configuration-initialized pipeline/control state (NOT the
   // array).  Legitimate on Xilinx/Gowin/ECP5 configuration; see header.
   initial begin
      rd_adr_d1        = 5'b0;
      rd_en_d1         = 1'b0;
      wr_adr_d1        = 5'b0;
      wr_en_d1         = 1'b0;
      din_d1           = 152'b0;
      local_dout       = 152'b0;
      reset_x_pending  = 1'b0;
      rd_while_rst_low = 1'b0;
   end

   // memory array: async-read / sync-write (distributed RAM at depth 32)
   reg [151:0]   dfq_mem [NUMENTRIES-1:0];

   // capture pipeline at posedge rclk; sehold recirculates captured values
   always @(posedge rclk) begin
      rd_adr_d1 <= (sehold) ? rd_adr_d1 : rd_adr;
      rd_en_d1  <= (sehold) ? rd_en_d1  : rd_en;
      wr_adr_d1 <= (sehold) ? wr_adr_d1 : wr_adr;
      wr_en_d1  <= (sehold) ? wr_en_d1  : wr_en;
      din_d1    <= (sehold) ? din_d1    : din;
   end

   // ATPG/scan sehold muxes: sehold selects the captured controls/data,
   // otherwise live inputs pass through (matches behavioral access logic).
   wire [4:0]   sehold_rd_adr = (sehold) ? rd_adr_d1 : rd_adr;
   wire         sehold_rd_en  = (sehold) ? rd_en_d1  : rd_en;
   wire [4:0]   sehold_wr_adr = (sehold) ? wr_adr_d1 : wr_adr;
   wire         sehold_wr_en  = (sehold) ? wr_en_d1  : wr_en;
   wire [151:0] sehold_din    = (sehold) ? din_d1    : din;

   // write qualification: reset_l and scan inhibit write; 152b full word.
   wire wr_vld = sehold_wr_en & ~rst_tri_en & reset_l;

   // asynchronous array read (distributed RAM read port)
   wire [151:0] ary_rd = dfq_mem[sehold_rd_adr];

   // registered output with NEW-data collision bypass and reset-X model
   always @(posedge rclk) begin
      if (wr_vld)
         dfq_mem[sehold_wr_adr] <= sehold_din;

      if (sehold_rd_en) begin
         if (wr_vld & (sehold_wr_adr[4:0] == sehold_rd_adr[4:0]))
            local_dout <= sehold_din;          // deterministic NEW bypass
         else
            local_dout <= ary_rd;              // PRE-write array state
      end

      // synchronous reset-X tracking: any edge while reset_l is low
      // marks X pending for the subsequent release; a read overwrites it
      // (reads are not gated by reset_l).  A read performed while reset_l
      // is low is allowed to expose data until release re-injects X.
      if (!reset_l) begin
         reset_x_pending <= 1'b1;
         if (sehold_rd_en)
            rd_while_rst_low <= 1'b1;
      end else begin
         if (sehold_rd_en)
            reset_x_pending <= 1'b0;
         rd_while_rst_low <= 1'b0;
      end
   end

   // combinational X injection at reset boundaries (matches behavioral
   // `always @(~reset_l)` output-injection semantics; legal on dout).
   assign dout = (!reset_l)
                 ? (rd_while_rst_low ? local_dout : 152'hx)
                 : (reset_x_pending  ? 152'hx      : local_dout);

endmodule // t1mem_rf32x152b_core
