// ========== Copyright Header Begin ==========================================
//
// OpenSPARC T1 Processor File: t1mem_irf_core_fpga.v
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
// FPGA inference model for the 4-thread x 32-register windowed integer
// register file (F11 family: 3 read ports + rs3h, 2 write ports,
// negedge write staging, posedge window save/restore).
//
// Round 29 (TODO 7.3): alternative implementation of the
// t1mem_irf_core module interface, written for FPGA inference.  A
// 4R2W windowed register file cannot map to block RAM (5 logical
// arrays with many simultaneous read/write ports); it is implemented
// as fabric flip-flop arrays with asynchronous read muxes.  No ram_style
// is forced.
//
// *** NEVER compile this file together with
// *** design/sys/iop/srams/rtl/t1mem_irf_core.v - same module name,
// *** alternative implementation.  Simulation regression uses the
// *** behavioral core; FPGA synthesis flists substitute this file.
//
// Cycle-visible contract reproduced exactly (see
// port/tb/t1mem/COLLISION_TRUTH.md section bw_r_irf and
// port/tb/t1mem/tb_t1mem_irf.v):
//   - posedge rclk capture of read controls (ren/rs/tid) and write
//     destinations (tid/rd for both ports), frozen while sehold=1;
//   - write enable/data (ecl_irf_wen_w/w2, byp_*_w/w2) are LIVE inputs
//     sampled at negedge rclk into the staging registers; the array
//     write lands on the following posedge rclk;
//   - write gating uses the live rst_tri_en and the negedge-sampled
//     rst_tri_en_neg exactly as the behavioral model
//     (staged_en & (~rst_tri_en | ~rst_tri_en_neg)); a late assertion
//     after the staging negedge still writes;
//   - window swap pipeline captured at P0, globals save at P1/load at
//     P2; locals/odds/evens save at P1/restore at P2, all in a single
//     posedge parallel register-transfer block whose ordering matches
//     the behavioral blocking assignments (just-committed writes are
//     visible to a same-edge save; restore overwrites active);
//   - kill_restore_w suppresses restore only (save still happens);
//   - rst_tri_en masks swap_*_m_vld (save and restore suppressed);
//   - r0 writes dropped, r0 reads forced zero (active-low all ones);
//   - rs3h indexes active_window[{tid, rs3[4:1], 1'b1}] and exposes
//     only bits [31:0] active-low;
//   - read outputs are active-low, all-X when ren is low, zero for r0.
//
// Intentional divergences from the behavioral core:
//   - PHASE ARTIFACT: behavioral read blocks are `always @(clk)` and
//     force all-X while clk is high.  This is a simulation artifact of
//     the clocked-read style; consumers sample at the next posedge when
//     the low-phase value is valid.  This model has continuously valid
//     (asynchronous) read outputs.  Mid-high-phase samples in the TB
//     (READ_HIGH_PHASE_X, RST_RCLK_HIGH_EDGE_X, RST_RISE_RCLK_HI_X)
//     are spec-excepted.
//   - COLLISION DON'T-CARE: same-thread same-register read vs write
//     collisions are reachable by design every dependent cycle and are
//     handled externally by the EXU bypass network; the array-level
//     outcome is architecturally don't-care.  This model returns the
//     natural pre-write array contents instead of injecting X; the TB
//     collision keys are spec-excepted with that justification.
//   - Two write ports to the same {tid,reg}: the behavioral staging
//     conflict branch injects X on port 1 and disables port 2 (sim
//     instrumentation of an unreachable controller violation).  This
//     model lets both ports stage and the commit order makes port 2
//     win (W1 then W2 blocking writes); spec-excepted.
//   - Back-to-back swaps to the same thread: behavioral X-injection is
//     sim instrumentation of a disallowed controller sequence.  This
//     model performs the natural save/restore; spec-excepted.
//   - CLOCK GATING: behavioral uses clk = rclk & reset_l so reset_l
//     edges while rclk is high synthesize extra clk edges.  This model
//     clocks directly on rclk and treats reset_l as a synchronous
//     enable on all posedge/negedge state updates.  In the TB, reset_l
//     low freezes state and output values (captured controls hold, so
//     the continuous read outputs also hold); staged writes survive and
//     land after release; requests during reset low are never captured.
//     The clk-edge side effects of reset_l toggling while rclk is high
//     are not reproduced; the only TB observations that depend on them
//     are the high-phase X keys above (already spec-excepted) and live
//     wen=0 reset edges with no state effect.
//   - Scan ports (si/se/so) are inert (wrapper comment); captured flops
//     initial-zero like RTL_ANY_POR_INIT, arrays are NEVER initialized
//     (they start X in simulation and are owned by the system scrub
//     engine in integration).
////////////////////////////////////////////////////////////////////////

module t1mem_irf_core(/*AUTOARG*/
   // Outputs
   so, irf_byp_rs1_data_d_l, irf_byp_rs2_data_d_l,
   irf_byp_rs3_data_d_l, irf_byp_rs3h_data_d_l,
   // Inputs
   rclk, reset_l, si, se, sehold, rst_tri_en, ifu_exu_tid_s2,
   ifu_exu_rs1_s, ifu_exu_rs2_s, ifu_exu_rs3_s, ifu_exu_ren1_s,
   ifu_exu_ren2_s, ifu_exu_ren3_s, ecl_irf_wen_w, ecl_irf_wen_w2,
   ecl_irf_rd_m, ecl_irf_rd_g, byp_irf_rd_data_w, byp_irf_rd_data_w2,
   ecl_irf_tid_m, ecl_irf_tid_g, rml_irf_old_lo_cwp_e,
   rml_irf_new_lo_cwp_e, rml_irf_old_e_cwp_e, rml_irf_new_e_cwp_e,
   rml_irf_swap_even_e, rml_irf_swap_odd_e, rml_irf_swap_local_e,
   rml_irf_kill_restore_w, rml_irf_cwpswap_tid_e, rml_irf_old_agp,
   rml_irf_new_agp, rml_irf_swap_global, rml_irf_global_tid
   );
   input rclk;
   input reset_l;
   input si;
   input se;
   input sehold;
   input rst_tri_en;
   input [1:0]  ifu_exu_tid_s2;
   input [4:0]  ifu_exu_rs1_s;
   input [4:0]  ifu_exu_rs2_s;
   input [4:0]  ifu_exu_rs3_s;
   input ifu_exu_ren1_s;
   input ifu_exu_ren2_s;
   input ifu_exu_ren3_s;
   input ecl_irf_wen_w;
   input ecl_irf_wen_w2;
   input [4:0]  ecl_irf_rd_m;
   input [4:0]  ecl_irf_rd_g;
   input [71:0] byp_irf_rd_data_w;
   input [71:0] byp_irf_rd_data_w2;
   input [1:0]  ecl_irf_tid_m;
   input [1:0]  ecl_irf_tid_g;

   input [2:0]  rml_irf_old_lo_cwp_e;
   input [2:0]  rml_irf_new_lo_cwp_e;
   input [2:1]  rml_irf_old_e_cwp_e;
   input [2:1]  rml_irf_new_e_cwp_e;
   input        rml_irf_swap_even_e;
   input        rml_irf_swap_odd_e;
   input        rml_irf_swap_local_e;
   input        rml_irf_kill_restore_w;
   input [1:0]  rml_irf_cwpswap_tid_e;

   input [1:0]  rml_irf_old_agp;
   input [1:0]  rml_irf_new_agp;
   input        rml_irf_swap_global;
   input [1:0]  rml_irf_global_tid;

   output       so;
   output [71:0] irf_byp_rs1_data_d_l;
   output [71:0] irf_byp_rs2_data_d_l;
   output [71:0] irf_byp_rs3_data_d_l;
   output [31:0] irf_byp_rs3h_data_d_l;

   // scan outputs inert (scan not implemented in the FPGA model)
   assign so = 1'b0;

   // ------------------------------------------------------------------
   // Storage arrays (never initial-initialized; X at time 0 in sim).
   // Names/indexing preserved for TB hierarchical probes.
   // ------------------------------------------------------------------
   reg [71:0]    active_window [127:0];
   reg [71:0]    locals        [255:0];
   reg [71:0]    odds          [127:0];
   reg [71:0]    evens         [127:0];
   reg [71:0]    globals       [127:0];

   // ------------------------------------------------------------------
   // Pipeline / control registers (initial-zero, legitimate FPGA
   // configuration-initialized state; NOT the arrays).
   // ------------------------------------------------------------------
   reg [1:0]  ifu_exu_thr_d;
   reg        ifu_exu_ren1_d, ifu_exu_ren2_d, ifu_exu_ren3_d;
   reg [4:0]  ifu_exu_rs1_d, ifu_exu_rs2_d, ifu_exu_rs3_d;
   reg [1:0]  ecl_irf_tid_w, ecl_irf_tid_w2;
   reg [4:0]  ecl_irf_rd_w, ecl_irf_rd_w2;

   reg [1:0]  cwpswap_tid_m, cwpswap_tid_w;
   reg [2:0]  old_lo_cwp_m, new_lo_cwp_m, new_lo_cwp_w;
   reg [1:0]  old_e_cwp_m, new_e_cwp_m, new_e_cwp_w;
   reg        swap_local_m, swap_local_w;
   reg        swap_even_m, swap_even_w;
   reg        swap_odd_m, swap_odd_w;
   reg        kill_restore_d1;
   reg        swap_global_d1, swap_global_d2;
   reg [1:0]  global_tid_d1, global_tid_d2;
   reg [1:0]  old_agp_d1, new_agp_d1, new_agp_d2;

   reg [71:0] active_win_thr_rd_w_neg;
   reg        active_win_thr_rd_w_neg_wr_en;
   reg [6:0]  thr_rd_w_neg;
   reg [71:0] active_win_thr_rd_w2_neg;
   reg        active_win_thr_rd_w2_neg_wr_en;
   reg [6:0]  thr_rd_w2_neg;
   reg        rst_tri_en_neg;

   initial begin
      ifu_exu_thr_d                    = 2'b0;
      ifu_exu_ren1_d                   = 1'b0;
      ifu_exu_ren2_d                   = 1'b0;
      ifu_exu_ren3_d                   = 1'b0;
      ifu_exu_rs1_d                    = 5'b0;
      ifu_exu_rs2_d                    = 5'b0;
      ifu_exu_rs3_d                    = 5'b0;
      ecl_irf_tid_w                    = 2'b0;
      ecl_irf_tid_w2                   = 2'b0;
      ecl_irf_rd_w                     = 5'b0;
      ecl_irf_rd_w2                    = 5'b0;
      cwpswap_tid_m                    = 2'b0;
      cwpswap_tid_w                    = 2'b0;
      old_lo_cwp_m                     = 3'b0;
      new_lo_cwp_m                     = 3'b0;
      new_lo_cwp_w                     = 3'b0;
      old_e_cwp_m                      = 2'b0;
      new_e_cwp_m                      = 2'b0;
      new_e_cwp_w                      = 2'b0;
      swap_local_m                     = 1'b0;
      swap_local_w                     = 1'b0;
      swap_even_m                      = 1'b0;
      swap_even_w                      = 1'b0;
      swap_odd_m                       = 1'b0;
      swap_odd_w                       = 1'b0;
      kill_restore_d1                  = 1'b0;
      swap_global_d1                   = 1'b0;
      swap_global_d2                   = 1'b0;
      global_tid_d1                    = 2'b0;
      global_tid_d2                    = 2'b0;
      old_agp_d1                       = 2'b0;
      new_agp_d1                       = 2'b0;
      new_agp_d2                       = 2'b0;
      active_win_thr_rd_w_neg          = 72'b0;
      active_win_thr_rd_w_neg_wr_en    = 1'b0;
      thr_rd_w_neg                     = 7'b0;
      active_win_thr_rd_w2_neg         = 72'b0;
      active_win_thr_rd_w2_neg_wr_en   = 1'b0;
      thr_rd_w2_neg                    = 7'b0;
      rst_tri_en_neg                   = 1'b0;
   end

   // ------------------------------------------------------------------
   // Combined thread/register read & write pointers (captured values).
   // ------------------------------------------------------------------
   wire [6:0] thr_rs1  = {ifu_exu_thr_d, ifu_exu_rs1_d};
   wire [6:0] thr_rs2  = {ifu_exu_thr_d, ifu_exu_rs2_d};
   wire [6:0] thr_rs3  = {ifu_exu_thr_d, ifu_exu_rs3_d[4:0]};
   wire [6:0] thr_rs3h = {ifu_exu_thr_d[1:0], ifu_exu_rs3_d[4:1], 1'b1};
   wire [6:0] thr_rd_w  = {ecl_irf_tid_w, ecl_irf_rd_w};
   wire [6:0] thr_rd_w2 = {ecl_irf_tid_w2, ecl_irf_rd_w2};

   wire       kill_restore_w     = (sehold) ? kill_restore_d1 : rml_irf_kill_restore_w;
   wire       swap_local_m_vld   = swap_local_m & ~rst_tri_en;
   wire       swap_odd_m_vld     = swap_odd_m & ~rst_tri_en;
   wire       swap_even_m_vld    = swap_even_m & ~rst_tri_en;
   wire       swap_global_d1_vld = swap_global_d1 & ~rst_tri_en;

   // ------------------------------------------------------------------
   // Read ports: asynchronous (continuously valid) from active_window.
   // Disabled output is all-X (sim instrumentation, matches behavioral);
   // r0 reads are forced zero; no read/write collision X is injected
   // (array collision outcome is architecturally don't-care).
   // ------------------------------------------------------------------
   reg [71:0] rs1_data;
   reg [71:0] rs2_data;
   reg [71:0] rs3_data;
   reg [71:0] rs3h_data;

   always @* begin
      if (!ifu_exu_ren1_d)
         rs1_data = {72{1'bx}};
      else if (thr_rs1[4:0] == 5'b0)
         rs1_data = 72'b0;
      else
         rs1_data = active_window[thr_rs1];

      if (!ifu_exu_ren2_d)
         rs2_data = {72{1'bx}};
      else if (thr_rs2[4:0] == 5'b0)
         rs2_data = 72'b0;
      else
         rs2_data = active_window[thr_rs2];

      if (!ifu_exu_ren3_d)
         rs3_data = {72{1'bx}};
      else if (thr_rs3[4:0] == 5'b0)
         rs3_data = 72'b0;
      else
         rs3_data = active_window[thr_rs3];

      if (!ifu_exu_ren3_d)
         rs3h_data = {72{1'bx}};
      else if (thr_rs3h[4:0] == 5'b0)
         rs3h_data = 72'b0;
      else
         rs3h_data = active_window[thr_rs3h];
   end

   assign irf_byp_rs1_data_d_l  = ~rs1_data;
   assign irf_byp_rs2_data_d_l  = ~rs2_data;
   assign irf_byp_rs3_data_d_l  = ~rs3_data;
   assign irf_byp_rs3h_data_d_l = ~rs3h_data[31:0];

   // ------------------------------------------------------------------
   // Posedge capture of read controls and write destinations
   // (sehold holds captured values; reset_l synchronously freezes).
   // ------------------------------------------------------------------
   always @(posedge rclk) begin
      if (reset_l) begin
         if (!sehold) begin
            ifu_exu_ren1_d <= ifu_exu_ren1_s;
            ifu_exu_ren2_d <= ifu_exu_ren2_s;
            ifu_exu_ren3_d <= ifu_exu_ren3_s;
            ifu_exu_rs1_d  <= ifu_exu_rs1_s;
            ifu_exu_rs2_d  <= ifu_exu_rs2_s;
            ifu_exu_rs3_d  <= ifu_exu_rs3_s;
            ifu_exu_thr_d  <= ifu_exu_tid_s2;
            ecl_irf_tid_w2 <= ecl_irf_tid_g;
            ecl_irf_tid_w  <= ecl_irf_tid_m;
            ecl_irf_rd_w   <= ecl_irf_rd_m;
            ecl_irf_rd_w2  <= ecl_irf_rd_g;
         end
      end
   end

   // ------------------------------------------------------------------
   // Negedge write staging (live wen/data, captured destination).
   // Natural two-port behavior: both ports stage independently; on the
   // same destination the posedge commit order makes port 2 win.
   // ------------------------------------------------------------------
   always @(negedge rclk) begin
      if (reset_l) begin
         rst_tri_en_neg <= rst_tri_en;

         if (ecl_irf_wen_w && (thr_rd_w[4:0] != 5'b0)) begin
            active_win_thr_rd_w_neg       <= byp_irf_rd_data_w;
            thr_rd_w_neg                  <= thr_rd_w;
            active_win_thr_rd_w_neg_wr_en <= 1'b1;
         end else begin
            active_win_thr_rd_w_neg_wr_en <= 1'b0;
         end

         if (ecl_irf_wen_w2 && (thr_rd_w2[4:0] != 5'b0)) begin
            active_win_thr_rd_w2_neg       <= byp_irf_rd_data_w2;
            thr_rd_w2_neg                  <= thr_rd_w2;
            active_win_thr_rd_w2_neg_wr_en <= 1'b1;
         end else begin
            active_win_thr_rd_w2_neg_wr_en <= 1'b0;
         end
      end
   end

   // ------------------------------------------------------------------
   // Window-management control pipeline (non-blocking, reads old state).
   // ------------------------------------------------------------------
   always @(posedge rclk) begin
      if (reset_l) begin
         cwpswap_tid_m  <= (sehold) ? cwpswap_tid_m : rml_irf_cwpswap_tid_e;
         cwpswap_tid_w  <= cwpswap_tid_m;
         old_lo_cwp_m   <= (sehold) ? old_lo_cwp_m : rml_irf_old_lo_cwp_e;
         new_lo_cwp_m   <= (sehold) ? new_lo_cwp_m : rml_irf_new_lo_cwp_e;
         new_lo_cwp_w   <= new_lo_cwp_m;
         old_e_cwp_m    <= (sehold) ? old_e_cwp_m : rml_irf_old_e_cwp_e;
         new_e_cwp_m    <= (sehold) ? new_e_cwp_m : rml_irf_new_e_cwp_e;
         new_e_cwp_w    <= new_e_cwp_m;
         swap_local_m   <= (sehold) ? (swap_local_m & rst_tri_en) : rml_irf_swap_local_e;
         swap_local_w   <= swap_local_m_vld;
         swap_odd_m     <= (sehold) ? (swap_odd_m & rst_tri_en) : rml_irf_swap_odd_e;
         swap_odd_w     <= swap_odd_m_vld;
         swap_even_m    <= (sehold) ? (swap_even_m & rst_tri_en) : rml_irf_swap_even_e;
         swap_even_w    <= swap_even_m_vld;
         kill_restore_d1 <= kill_restore_w;
      end
   end

   always @(posedge rclk) begin
      if (reset_l) begin
         swap_global_d1 <= (sehold) ? (swap_global_d1 & rst_tri_en) : rml_irf_swap_global;
         swap_global_d2 <= swap_global_d1_vld;
         global_tid_d1  <= (sehold) ? global_tid_d1 : rml_irf_global_tid;
         global_tid_d2  <= global_tid_d1;
         old_agp_d1     <= (sehold) ? old_agp_d1 : rml_irf_old_agp;
         new_agp_d1     <= (sehold) ? new_agp_d1 : rml_irf_new_agp;
         new_agp_d2     <= new_agp_d1;
      end
   end

   // ------------------------------------------------------------------
   // Posedge array commit + window save/restore (blocking transfers in
   // the behavioral order: commit writes, global save/load, local/odd/
   // even save, then restore).
   // ------------------------------------------------------------------
   integer j;
   always @(posedge rclk) begin
      if (reset_l) begin
         // Write-port commit (just-committed data visible to same-edge save)
         if (active_win_thr_rd_w_neg_wr_en & (~rst_tri_en | ~rst_tri_en_neg))
            active_window[thr_rd_w_neg] = active_win_thr_rd_w_neg;
         if (active_win_thr_rd_w2_neg_wr_en & (~rst_tri_en | ~rst_tri_en_neg))
            active_window[thr_rd_w2_neg] = active_win_thr_rd_w2_neg;

         // Globals save (P1) and load (P2)
         if (swap_global_d1_vld) begin
            for (j = 0; j < 8; j = j + 1) begin
               globals[{global_tid_d1[1:0], old_agp_d1[1:0], j[2:0]}] =
                  active_window[{global_tid_d1[1:0], j[4:0]}];
            end
         end
         if (swap_global_d2) begin
            for (j = 0; j < 8; j = j + 1) begin
               active_window[{global_tid_d2[1:0], j[4:0]}] =
                  globals[{global_tid_d2[1:0], new_agp_d2[1:0], j[2:0]}];
            end
         end

         // Locals save (active regs 16..23)
         if (swap_local_m_vld) begin
            for (j = 16; j < 24; j = j + 1) begin
               locals[{cwpswap_tid_m[1:0], old_lo_cwp_m[2:0], j[2:0]}] =
                  active_window[{cwpswap_tid_m[1:0], j[4:0]}];
            end
         end
         // Evens save (active regs 24..31)
         if (swap_even_m_vld) begin
            for (j = 24; j < 32; j = j + 1) begin
               evens[{cwpswap_tid_m[1:0], old_e_cwp_m[1:0], j[2:0]}] =
                  active_window[{cwpswap_tid_m[1:0], j[4:0]}];
            end
         end
         // Odds save (active regs 8..15)
         if (swap_odd_m_vld) begin
            for (j = 8; j < 16; j = j + 1) begin
               odds[{cwpswap_tid_m[1:0], old_lo_cwp_m[2:1], j[2:0]}] =
                  active_window[{cwpswap_tid_m[1:0], j[4:0]}];
            end
         end

         // Restore phase (skipped when kill_restore_w is high)
         if (~kill_restore_w) begin
            if (swap_local_w) begin
               for (j = 16; j < 24; j = j + 1) begin
                  active_window[{cwpswap_tid_w[1:0], j[4:0]}] =
                     locals[{cwpswap_tid_w[1:0], new_lo_cwp_w[2:0], j[2:0]}];
               end
            end
            if (swap_even_w) begin
               for (j = 24; j < 32; j = j + 1) begin
                  active_window[{cwpswap_tid_w[1:0], j[4:0]}] =
                     evens[{cwpswap_tid_w[1:0], new_e_cwp_w[1:0], j[2:0]}];
               end
            end
            if (swap_odd_w) begin
               for (j = 8; j < 16; j = j + 1) begin
                  active_window[{cwpswap_tid_w[1:0], j[4:0]}] =
                     odds[{cwpswap_tid_w[1:0], new_lo_cwp_w[2:1], j[2:0]}];
               end
            end
         end
      end
   end

endmodule // t1mem_irf_core_fpga
