// ========== Copyright Header Begin ==========================================
//
// OpenSPARC T1 Processor File: t1mem_frf_core_fpga.v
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
// FPGA inference model for the 128-pair x 39b FP register file.
//
// Round 29 (TODO 7.3): alternative implementation of the
// t1mem_frf_core module interface.  NEVER compile together with
// design/sys/iop/srams/rtl/t1mem_frf_core.v - same module name,
// alternative implementation.
//
// Cycle-visible contract reproduced (see port/tb/t1mem/COLLISION_TRUTH.md
// and port/FPGA_MEM_MAP.md):
//   - all inputs captured at posedge rclk into _d1 registers (sehold
//     freeze);
//   - read resolves combinationally from the captured address in the
//     cycle after capture, and is registered into frf_dp_data at the
//     NEXT posedge (one-cycle read response);
//   - write: gated wen_d1[x] & ~ren_d1 & ~rst_tri_en (see rst_tri_en
//     note below), two independent 39b halves at {addr,0}/{addr,1};
//   - read suppressed to zero when ren_d1 low; ren&wen coincidence:
//     behavioral emits X (or 0 under RTL_FF_POR_INIT) - see collision
//     note below;
//   - rst_tri_en: behavioral samples it at negedge and gates writes with
//     the negedge-sampled value.  Inputs are controller-flop-launched at
//     posedge boundaries in real operation, so a posedge sample is
//     cycle-visibly equivalent for hardware traffic; the unit TB drives
//     rst_tri_en changes at cycle boundaries, which is also equivalent.
//     Implemented as posedge-sampled.
//   - scan chain (si/so/se) is stubbed: scan is out of scope for the
//     inference models; so tied to 0.  The behavioral scan chain never
//     affects functional outputs.
//
// Collision verdict (from controller evidence): UNREACHABLE - the FFU
// controller ANDs ctl_frf_wen with ~ctl_frf_ren (sparc_ffu_ctl.v:
// 1416-1417) and the core additionally suppresses the write when ren_d1
// is set.  The golden harness drives it anyway with
// -DRTL_FF_POR_INIT defined, where the behavioral read result is 0
// (NOT X).  The zero-outcome is reproduced exactly here: when both
// ren_d1 and any wen_d1 are set, read_data is zero.  This costs two
// LUTs and keeps the auto-diff exception-free.
//
// RTL_FF_POR_INIT-only behaviors intentionally not reproduced:
//   - regfile array initialization (arrays are never initialized in
//     the inference models; t1_cache_init/scrub owns array init and
//     the FRF has no scrub because architectural software never reads
//     unwritten FRF state in legal operation - see FPGA_MEM_MAP.md);
//   - f_def_bit X-sanitization (no X in synthesis).
////////////////////////////////////////////////////////////////////////

module t1mem_frf_core (/*AUTOARG*/
   // Outputs
   so, frf_dp_data,
   // Inputs
   rclk, si, se, sehold, rst_tri_en, ctl_frf_wen, ctl_frf_ren,
   dp_frf_data, ctl_frf_addr
   ) ;
   input rclk;
   input si;
   input se;
   input sehold;
   input rst_tri_en;
   input [1:0] ctl_frf_wen;
   input ctl_frf_ren;
   input [77:0] dp_frf_data;
   input [6:0]   ctl_frf_addr;

   output so;
   output [77:0] frf_dp_data;

   // scan out of scope for inference models
   assign so = 1'b0;

   reg [38:0]     regfile [255:0];

   reg            rst_tri_en_d1;
   reg            ren_d1;
   reg [6:0]      addr_d1;
   reg [1:0]      wen_d1;
   reg [77:0]     write_data_d1;

   // FPGA configuration-initialized pipeline/control state (NOT array)
   initial begin
      rst_tri_en_d1 = 1'b0;
      ren_d1        = 1'b0;
      addr_d1       = 7'b0;
      wen_d1        = 2'b0;
      write_data_d1 = 78'b0;
   end

   wire [7:0] regfile_index_low  = {addr_d1[6:0], 1'b0};
   wire [7:0] regfile_index_high = {addr_d1[6:0], 1'b1};

   // input capture at posedge, sehold freeze
   always @(posedge rclk) begin
      rst_tri_en_d1 <= rst_tri_en;
      if (!sehold) begin
         write_data_d1 <= dp_frf_data;
         addr_d1       <= ctl_frf_addr;
         wen_d1        <= ctl_frf_wen;
         ren_d1        <= ctl_frf_ren;
      end
   end

   // write: both halves independent, suppressed when read active
   // (matches behavioral; the ren&wen coincidence is unreachable from
   // the FFU anyway, see header)
   always @(posedge rclk) begin
      if (wen_d1[0] & ~ren_d1 & ~rst_tri_en_d1)
        regfile[regfile_index_low] <= write_data_d1[38:0];
      if (wen_d1[1] & ~ren_d1 & ~rst_tri_en_d1)
        regfile[regfile_index_high] <= write_data_d1[77:39];
   end

   // read: combinational from captured control, zero when no read or
   // ren&wen coincidence (RTL_FF_POR_INIT behavioral outcome, which is
   // what the golden harness compiles)
   wire wen_any = wen_d1[1] | wen_d1[0];
   wire [77:0] read_data = (~ren_d1) ? 78'b0 :
                           (wen_any)  ? 78'b0 :
                           {regfile[regfile_index_high],
                            regfile[regfile_index_low]};

   // registered output, one-cycle read response.  NOT sehold-held:
   // the behavioral output dff_s_por0 instances clock every posedge
   // even during sehold (only the input captures recirculate), so the
   // output register continues tracking read_data through a sehold
   // window.
   reg [77:0] out_d;
   initial out_d = 78'b0;
   always @(posedge rclk) begin
      out_d <= read_data;
   end
   assign frf_dp_data = out_d;

endmodule // t1mem_frf_core
