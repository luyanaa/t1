// ========== Copyright Header Begin ==========================================
//
// OpenSPARC T1 Processor File: t1_reset_ctl.v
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
// t1_reset_ctl: synthesizable power-on-reset / init-done controller.
//
// Boot-order contract (T1_RESET_ARCH.md sections 2, 4, 8):
//
//   raw POR (por_l low)
//     -> cluster clocks on
//     -> controller reset release: scrub_rst_l rises (2FF synchronized
//        release in cmp_gclk), then scrub_start rises one cycle later
//     -> control-state init (ctl_init_done) and parallel scrub engines
//        (each cluster reports cluster_done[i] through its own 2FF
//        synchronizer)
//     -> all present/required clusters done (cluster_mask[i] selects which
//        cluster_done bits participate; masked-off bits are ignored)
//     -> init_done_all latches sticky high
//     -> functional reset release, boot ROM
//
// Fail-closed behavior: while POR is low or cmp_gclk is dead, the async
// resets hold scrub_rst_l=0, scrub_start=0 and init_done_all=0.  A dead or
// late clock domain keeps its cluster_done bit at 0 and therefore holds
// init_done_all low forever -- there is NO timeout-and-continue logic.
//
// Re-POR: por_l low asynchronously re-clears every synchronizer/state flop
// (including init_done_all); after release the whole sequence restarts.
// Warm reset does not touch this block: the POR domain is raw POR only.
////////////////////////////////////////////////////////////////////////

module t1_reset_ctl(
   input        cmp_gclk,        // root cmp_gclk, before cluster gating
   input        por_l,           // raw POR (cmp_arst_l), async active-low
   input  [5:0] cluster_done,    // per-cluster init-done levels (bit i)
   input  [5:0] cluster_mask,    // 1 = cluster present/required
   input        ctl_init_done,   // control-state init hook (tie 1'b1 for now)
   output       scrub_rst_l,     // active-low level: async-asserted by POR
   output       scrub_start,     // active-high LEVEL, held until all done
   output       init_done_all    // active-high sticky level
   );

   // ------------------------------------------------------------------
   // 2FF synchronizer for POR release in the cmp_gclk domain.
   // Async assert on por_l, synchronous release: scrub_rst_l stays low
   // until two cmp_gclk edges after por_l rises.  Clock dead + POR low
   // still clears the flops (async clear needs no clock).
   // ------------------------------------------------------------------
   reg [1:0] por_sync;
   always @(posedge cmp_gclk or negedge por_l) begin
      if (!por_l)
         por_sync <= 2'b00;
      else
         por_sync <= {por_sync[0], 1'b1};
   end
   assign scrub_rst_l = por_sync[1];

   // ------------------------------------------------------------------
   // Per-cluster init-done synchronizers: each cluster_done bit gets its
   // own 2FF sync, async-reset to 0 by POR.  A dead cluster clock leaves
   // the corresponding bit at 0 (fail-closed).
   // ------------------------------------------------------------------
   wire [5:0] cluster_done_sync;
   genvar gi;
   generate
      for (gi = 0; gi < 6; gi = gi + 1) begin : g_done_sync
         reg [1:0] done_ff;
         always @(posedge cmp_gclk or negedge por_l) begin
            if (!por_l)
               done_ff <= 2'b00;
            else
               done_ff <= {done_ff[0], cluster_done[gi]};
         end
         assign cluster_done_sync[gi] = done_ff[1];
      end
   endgenerate

   // Masked-off clusters are treated as already done; required clusters
   // must have their synchronized done bit high.
   wire all_clusters_done = &(cluster_done_sync | ~cluster_mask);
   wire all_init_done     = por_sync[1] & ctl_init_done & all_clusters_done;

   // Sticky init-done level.  Once set it holds until raw POR re-asserts
   // (async clear).  No timeout path exists.
   reg init_done_all_r;
   always @(posedge cmp_gclk or negedge por_l) begin
      if (!por_l)
         init_done_all_r <= 1'b0;
      else if (all_init_done)
         init_done_all_r <= 1'b1;
   end
   assign init_done_all = init_done_all_r;

   // ------------------------------------------------------------------
   // scrub_start: registered one cycle AFTER scrub_rst_l release, held
   // high as a level until init_done_all latches (all masked clusters
   // done).  Async cleared by POR so it is 0 during reset.
   // ------------------------------------------------------------------
   reg scrub_start_r;
   always @(posedge cmp_gclk or negedge por_l) begin
      if (!por_l)
         scrub_start_r <= 1'b0;
      else if (init_done_all_r)
         scrub_start_r <= 1'b0;
      else if (por_sync[1])
         scrub_start_r <= 1'b1;
   end
   assign scrub_start = scrub_start_r;

endmodule // t1_reset_ctl
