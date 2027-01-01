`include "t1_l2_geometry.vh"
// ========== Copyright Header Begin ==========================================
// 
// OpenSPARC T1 Processor File: sctag_vuad_hi.v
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
`ifdef L2_GEOM_PRESET_TARGET
// Target-only high-way (ways 12..15) VUAD side storage.  The legacy 26-bit
// VUAD macros keep ways 0..11 (plus their parity); this small register array
// holds the extra used/alloc/valid/dirty bits with the same px2->C1 read and
// C4 write timing as the macro path.
//
// Storage layout (10 bits per entry):
//   hi_ua[addr] = {used_par,  used[3:0],  alloc_par, alloc[3:0]}
//   hi_vd[addr] = {valid_par, valid[3:0], dirty_par, dirty[3:0]}
//
// Write sources (sctag.v):
//  - SOFTWARE diagnostic write to the high bank (ioaddr[21:18] == 4'hF):
//    hi_diag_wr_*_c4 = hi_bank_*_wr_c4.  A software diagnostic write to the
//    LEGACY bank never asserts either strobe, so it never clobbers the high
//    ways (round-59 no-clobber property).
//  - MBIST VUAD march write: sctag.v also asserts hi_diag_wr_*_c4 from
//    bistordiag_wr_*_c4 & bist_vuad_wr_c4.  The MBIST march therefore
//    DELIBERATELY overwrites the high ways with test patterns (a destructive
//    march), and the MBIST comparator reads them back through the parallel
//    10-bit bus (hi_rd_ua_c2 / hi_rd_vd_c2 -> sctag_vuad_dpm).
//  - Functional (non-diagnostic) write: wr_en_*_c4 with the functional data
//    and legacy 16-way parity.
//
// Parity contract:
//  - a diagnostic write -- software diagnostic OR MBIST march write --
//    stores the supplied diagnostic parity bit verbatim (bistordiag_*_data
//    [25]/[12] in the legacy layout), so a parity fault can be injected in
//    the high bank and the MBIST expected word includes that parity bit;
//  - a functional write stores the legacy 16-way array parity
//    (parity_wr_data_c4 from ua_dp/vd_dp), so the low and high banks report
//    one consistent parity value for the same functional state.
module sctag_vuad_hi(
   input          rclk,
   input          arst_l,
   input          sehold,
   input  [9:0]   rd_addr1,
   input  [9:0]   rd_addr2,
   input          rd_addr_sel,
   input          array_rd_en,
   input  [9:0]   wr_addr,
   input          wr_en_ua,
   input          wr_en_vd,
   input  [3:0]   used_hi_c4,
   input  [3:0]   alloc_hi_c4,
   input  [3:0]   valid_hi_c4,
   input  [3:0]   dirty_hi_c4,
   input          used_par_hi_c4,
   input          alloc_par_hi_c4,
   input          valid_par_hi_c4,
   input          dirty_par_hi_c4,
   input          hi_diag_wr_ua,
   input          hi_diag_wr_vd,
   input  [3:0]   diag_used_hi_c4,
   input  [3:0]   diag_alloc_hi_c4,
   input  [3:0]   diag_valid_hi_c4,
   input  [3:0]   diag_dirty_hi_c4,
   input          diag_used_par_hi_c4,
   input          diag_alloc_par_hi_c4,
   input          diag_valid_par_hi_c4,
   input          diag_dirty_par_hi_c4,
   output [3:0]   used_hi_c1,
   output [3:0]   alloc_hi_c1,
   output [3:0]   valid_hi_c1,
   output [3:0]   dirty_hi_c1,
   output         used_par_hi_c1,
   output         alloc_par_hi_c1,
   output         valid_par_hi_c1,
   output         dirty_par_hi_c1
);
   reg [9:0] hi_ua [0:1023];
   reg [9:0] hi_vd [0:1023];
   reg [9:0] rd_idx_d1;
   reg       rd_en_d1;
   wire [9:0] rd_idx_sel = rd_addr_sel ? rd_addr1 : rd_addr2;
   wire [9:0] rd_ua_w = (arst_l && rd_en_d1) ? hi_ua[rd_idx_d1] : 10'b0;
   wire [9:0] rd_vd_w = (arst_l && rd_en_d1) ? hi_vd[rd_idx_d1] : 10'b0;

   // ---------------------------------------------------------------------
   // Power-on initialization / reset contract (explicit semantics):
   //  - the high-way state is POR-initialized to the clean state (all high
   //    ways unused/invalid/clean): ASIC = POR-initialized SRAM, FPGA = the
   //    `initial` block below.  It is NOT cleared by a functional reset;
   //    while arst_l is low the read path returns zeros, but the stored
   //    state survives a warm reset.
   //  - this is the SAME contract as the legacy 12-way VUAD RF array
   //    (bw_r_rf32x108), which is only scrubbed at POR by the t1_cache_init
   //    scrub engine.  The sidecar is NOT covered by that scrub engine.
   //  - the parity bit is written together with its data, so a warm reset
   //    keeps the data/parity pair consistent.
   // Do NOT add a synchronous array clear: it would prevent block-RAM
   // inference and blow up the FPGA resources.
   // ---------------------------------------------------------------------
   integer hi_i;
   initial begin
      for (hi_i = 0; hi_i < 1024; hi_i = hi_i + 1) begin
         hi_ua[hi_i] = 10'b0;
         hi_vd[hi_i] = 10'b0;
      end
      rd_idx_d1 = 10'b0;
      rd_en_d1  = 1'b0;
   end

   always @(posedge rclk) begin
      if (!arst_l) begin
         rd_idx_d1 <= 10'b0;
         rd_en_d1  <= 1'b0;
      end else if (!sehold) begin
         rd_idx_d1 <= rd_idx_sel;
         rd_en_d1  <= array_rd_en;
      end
      if (arst_l && !sehold) begin
         if (hi_diag_wr_ua)
           hi_ua[wr_addr] <= {diag_used_par_hi_c4,  diag_used_hi_c4,
                              diag_alloc_par_hi_c4, diag_alloc_hi_c4};
         else if (wr_en_ua)
           hi_ua[wr_addr] <= {used_par_hi_c4,  used_hi_c4,
                              alloc_par_hi_c4, alloc_hi_c4};
         if (hi_diag_wr_vd)
           hi_vd[wr_addr] <= {diag_valid_par_hi_c4, diag_valid_hi_c4,
                              diag_dirty_par_hi_c4, diag_dirty_hi_c4};
         else if (wr_en_vd)
           hi_vd[wr_addr] <= {valid_par_hi_c4,  valid_hi_c4,
                              dirty_par_hi_c4, dirty_hi_c4};
      end
   end

   assign used_hi_c1     = rd_ua_w[8:5];
   assign alloc_hi_c1    = rd_ua_w[3:0];
   assign used_par_hi_c1 = rd_ua_w[9];
   assign alloc_par_hi_c1= rd_ua_w[4];
   assign valid_hi_c1    = rd_vd_w[8:5];
   assign dirty_hi_c1    = rd_vd_w[3:0];
   assign valid_par_hi_c1= rd_vd_w[9];
   assign dirty_par_hi_c1= rd_vd_w[4];
endmodule
`endif
