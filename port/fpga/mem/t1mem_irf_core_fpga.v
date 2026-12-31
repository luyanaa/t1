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
// t1mem_irf_core module interface, written for FPGA inference.
// Round 36 PPA: the active window is a compact fabric register-file
// cache (4 read ports + 2 write ports + same-cycle window swap), while
// the backing window arrays (locals/odds/evens/globals) are stored as
// wide 8x72-bit words in simple dual-port memories (one synchronous
// save-write port + one synchronous restore-prefetch read port) with
// same-slot bypass forwarding.  This removes 46,080 backing storage
// flip-flops and their 8-way register muxes; the active-window cache
// stays fabric because it needs four simultaneous reads and multiple
// same-cycle updates.  The model is sized by the configured SMT thread
// count (SPARC_1THREAD / SPARC_2THREAD / default 4 threads).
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
//   - Back-to-back swaps to the same thread: the behavioral X-injection
//     for the global-swap conflict is now reproduced exactly (the old
//     natural save/restore divergence/exception was removed in round
//     36).  Local/even/odd restore conflicts force the same active/backing
//     X outcome.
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

   // Real SMT-count sizing: only the configured thread count is
   // physically stored (SPARC_1THREAD / SPARC_2THREAD from the core
   // config; 4 threads when unset, which is also what the standalone
   // golden TB sees).  Unused thread address bits are masked to 0 so
   // the storage arrays shrink with SMT while the 2-bit TID interface
   // is unchanged.
`ifdef SPARC_1THREAD
   localparam integer IRF_NTHREADS = 1;
`elsif SPARC_2THREAD
   localparam integer IRF_NTHREADS = 2;
`else
   localparam integer IRF_NTHREADS = 4;
`endif
   localparam [1:0] IRF_TID_MASK = IRF_NTHREADS - 1;

   // ------------------------------------------------------------------
   // Storage (never initial-initialized; X at time 0 in sim).
   //
   // Round 36 PPA: the active window stays a fabric register file cache
   // (4 read ports + 2 write ports + same-cycle window swap), while the
   // backing window arrays (locals/odds/evens/globals) are stored as
   // wide 8-register words (8 x 72 = 576b) in simple dual-port
   // memories (one synchronous save write port + one synchronous
   // restore prefetch read port).  The window swap pipeline always
   // transfers a complete 8-register group in one edge, so the wide
   // word is the natural stored unit.  A 576b wide read/write pair
   // maps to FPGA memory primitives instead of 46,080 flip-flops plus
   // 8-way register muxes.
   //
   // Read-after-write forwarding for same-slot swap (old==new) is
   // handled by the bypass flag/data registers below; the behavioral
   // array result is reproduced without relying on the memory port's
   // read-during-write mode.
   //
   // Hierarchical view arrays with the original 72-bit element names
   // and {tid,cwp/agp,reg} indexing are provided for the golden TB
   // XMR probes; synthesis removes them when unused.
   // ------------------------------------------------------------------
   reg [71:0]    active_window [0:32*IRF_NTHREADS-1];
   (* ram_style = "block", no_rw_check = 1 *) reg [575:0]   locals_w      [0:8*IRF_NTHREADS-1]; // {tid, cwp[2:0]}, 8x72b
   (* ram_style = "block", no_rw_check = 1 *) reg [575:0]   odds_w        [0:4*IRF_NTHREADS-1]; // {tid, lo_cwp[2:1]}
   (* ram_style = "block", no_rw_check = 1 *) reg [575:0]   evens_w       [0:4*IRF_NTHREADS-1]; // {tid, e_cwp[1:0]}
   (* ram_style = "block", no_rw_check = 1 *) reg [575:0]   globals_w     [0:4*IRF_NTHREADS-1]; // {tid, agp[1:0]}

   reg [575:0]   locals_q, odds_q, evens_q, globals_q;
   reg           locals_byp, odds_byp, evens_byp, globals_byp;
   reg [575:0]   locals_byp_d, odds_byp_d, evens_byp_d, globals_byp_d;

   // Hierarchical views of the wide backing words (golden TB XMR names).
   wire [71:0]   locals  [0:64*IRF_NTHREADS-1];
   wire [71:0]   odds    [0:32*IRF_NTHREADS-1];
   wire [71:0]   evens   [0:32*IRF_NTHREADS-1];
   wire [71:0]   globals [0:32*IRF_NTHREADS-1];
   genvar gv;
   generate
      for (gv = 0; gv < 64*IRF_NTHREADS; gv = gv + 1) begin : g_locals_view
         assign locals[gv] = locals_w[gv >> 3][(gv & 7)*72 +: 72];
      end
      for (gv = 0; gv < 32*IRF_NTHREADS; gv = gv + 1) begin : g_win_view
         assign odds[gv]    = odds_w[gv >> 3][(gv & 7)*72 +: 72];
         assign evens[gv]   = evens_w[gv >> 3][(gv & 7)*72 +: 72];
         assign globals[gv] = globals_w[gv >> 3][(gv & 7)*72 +: 72];
      end
   endgenerate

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

   wire [71:0] active_win_thr_rd_w_neg;
   wire        active_win_thr_rd_w_neg_wr_en;
   wire [6:0]  thr_rd_w_neg;
   wire [71:0] active_win_thr_rd_w2_neg;
   wire        active_win_thr_rd_w2_neg_wr_en;
   wire [6:0]  thr_rd_w2_neg;
   wire        rst_tri_en_neg;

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
      locals_q                         = 576'b0;
      odds_q                           = 576'b0;
      evens_q                          = 576'b0;
      globals_q                        = 576'b0;
      locals_byp                       = 1'b0;
      odds_byp                         = 1'b0;
      evens_byp                        = 1'b0;
      globals_byp                      = 1'b0;
      locals_byp_d                     = 576'b0;
      odds_byp_d                       = 576'b0;
      evens_byp_d                      = 576'b0;
      globals_byp_d                    = 576'b0;
   end

   // ------------------------------------------------------------------
   // Combined thread/register read & write pointers (captured values).
   // ------------------------------------------------------------------
   wire [1:0] tid_s_eff  = ifu_exu_thr_d    & IRF_TID_MASK;
   wire [1:0] tid_w1_eff = ecl_irf_tid_w    & IRF_TID_MASK;
   wire [1:0] tid_w2_eff = ecl_irf_tid_w2   & IRF_TID_MASK;
   wire [1:0] tid_gd1_eff = global_tid_d1   & IRF_TID_MASK;
   wire [1:0] tid_gd2_eff = global_tid_d2   & IRF_TID_MASK;
   wire [1:0] tid_cm_eff = cwpswap_tid_m    & IRF_TID_MASK;
   wire [1:0] tid_cw_eff = cwpswap_tid_w    & IRF_TID_MASK;

   wire [6:0] thr_rs1  = {tid_s_eff,  ifu_exu_rs1_d};
   wire [6:0] thr_rs2  = {tid_s_eff,  ifu_exu_rs2_d};
   wire [6:0] thr_rs3  = {tid_s_eff,  ifu_exu_rs3_d[4:0]};
   wire [6:0] thr_rs3h = {tid_s_eff,  ifu_exu_rs3_d[4:1], 1'b1};
   wire [6:0] thr_rd_w  = {tid_w1_eff, ecl_irf_rd_w};
   wire [6:0] thr_rd_w2 = {tid_w2_eff, ecl_irf_rd_w2};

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
   wire wr1_stage_cond = ecl_irf_wen_w  & (thr_rd_w[4:0]  != 5'b0);
   wire wr2_stage_cond = ecl_irf_wen_w2 & (thr_rd_w2[4:0] != 5'b0);

   t1mem_irf_negff #(.WIDTH(1)) u_rst_tri_neg (
      .clk(rclk), .en(reset_l), .d(rst_tri_en), .q(rst_tri_en_neg));
   t1mem_irf_negff #(.WIDTH(72)) u_wr1_data_neg (
      .clk(rclk), .en(reset_l & wr1_stage_cond),
      .d(byp_irf_rd_data_w), .q(active_win_thr_rd_w_neg));
   t1mem_irf_negff #(.WIDTH(7)) u_wr1_idx_neg (
      .clk(rclk), .en(reset_l & wr1_stage_cond),
      .d(thr_rd_w), .q(thr_rd_w_neg));
   t1mem_irf_negff #(.WIDTH(1)) u_wr1_en_neg (
      .clk(rclk), .en(reset_l), .d(wr1_stage_cond),
      .q(active_win_thr_rd_w_neg_wr_en));
   t1mem_irf_negff #(.WIDTH(72)) u_wr2_data_neg (
      .clk(rclk), .en(reset_l & wr2_stage_cond),
      .d(byp_irf_rd_data_w2), .q(active_win_thr_rd_w2_neg));
   t1mem_irf_negff #(.WIDTH(7)) u_wr2_idx_neg (
      .clk(rclk), .en(reset_l & wr2_stage_cond),
      .d(thr_rd_w2), .q(thr_rd_w2_neg));
   t1mem_irf_negff #(.WIDTH(1)) u_wr2_en_neg (
      .clk(rclk), .en(reset_l), .d(wr2_stage_cond),
      .q(active_win_thr_rd_w2_neg_wr_en));

   // ------------------------------------------------------------------
   // Negedge one-hot pre-decode of the staged write destination's 5-bit
   // register field.  The 32 backing save slices have unique {tid,reg}
   // destinations, so the save-data mux can select on a registered
   // per-slice hit instead of a live 7-bit compare.  This removes the
   // shared partial compare (fanout 8 into the slice muxes) from the
   // half-cycle negedge->posedge path.  The hit flops use the SAME
   // enable as the staged index flops (reset_l & stage_cond) so hit and
   // staged index are always consistent, including the reset-replay
   // corner.  Stale hits are masked by wr*_en (the negedge-staged
   // enable flop), which is 0 whenever nothing was staged.  The tid
   // half of the original 7-bit compare is kept against the STAGED tid
   // (thr_rd_w*_neg[6:5]) and folds to constant true under
   // SPARC_1THREAD (IRF_NTHREADS==1).
   // ------------------------------------------------------------------
   wire [4:0]  wr1_rd_dec = thr_rd_w[4:0];
   wire [4:0]  wr2_rd_dec = thr_rd_w2[4:0];
   wire [31:0] wr1_oh_d, wr2_oh_d;
   wire [31:0] wr1_oh_q, wr2_oh_q;
   genvar gj;
   generate
      for (gj = 0; gj < 32; gj = gj + 1) begin : g_wr_oh
         localparam [4:0] JR = gj;
         assign wr1_oh_d[gj] = (wr1_rd_dec == JR);
         assign wr2_oh_d[gj] = (wr2_rd_dec == JR);
      end
   endgenerate
   t1mem_irf_negff #(.WIDTH(32)) u_wr1_hit_neg (
      .clk(rclk), .en(reset_l & wr1_stage_cond),
      .d(wr1_oh_d), .q(wr1_oh_q));
   t1mem_irf_negff #(.WIDTH(32)) u_wr2_hit_neg (
      .clk(rclk), .en(reset_l & wr2_stage_cond),
      .d(wr2_oh_d), .q(wr2_oh_q));

   // Tid compare for the staged write destination vs the live save
   // target tid.  Under SPARC_1THREAD all tid bits are masked to 0, so
   // the compare folds to a constant (generate, not a 2-bit compare of
   // constant flops).
   wire w1_g_tid, w2_g_tid, w1_c_tid, w2_c_tid;
   generate
      if (IRF_NTHREADS == 1) begin : g_tid_smt1
         assign w1_g_tid = 1'b1;
         assign w2_g_tid = 1'b1;
         assign w1_c_tid = 1'b1;
         assign w2_c_tid = 1'b1;
      end else begin : g_tid_smtn
         assign w1_g_tid = (thr_rd_w_neg[6:5]  == tid_gd1_eff);
         assign w2_g_tid = (thr_rd_w2_neg[6:5] == tid_gd1_eff);
         assign w1_c_tid = (thr_rd_w_neg[6:5]  == tid_cm_eff);
         assign w2_c_tid = (thr_rd_w2_neg[6:5] == tid_cm_eff);
      end
   endgenerate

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
   // Posedge active-window commit / load / restore and backing-memory
   // save / restore-prefetch.
   //
   // Port-commit and save-data equations are combinational from the
   // pre-edge state plus the write-port commit data, so the backing
   // write data matches the behavioral blocking order (port writes
   // happen first and are visible to a same-edge window save).
   // ------------------------------------------------------------------
   wire wr1_en = active_win_thr_rd_w_neg_wr_en &
                 (~rst_tri_en | ~rst_tri_en_neg);
   wire wr2_en = active_win_thr_rd_w2_neg_wr_en &
                 (~rst_tri_en | ~rst_tri_en_neg);
   wire [6:0] wr1_idx = thr_rd_w_neg;
   wire [6:0] wr2_idx = thr_rd_w2_neg;

   wire [6:0] thr_rd_w_neg_idx  = thr_rd_w_neg;
   wire [6:0] thr_rd_w2_neg_idx = thr_rd_w2_neg;

   // ---- save data from active_window post write-port commit ----
   wire [575:0] gsave_raw, lsave_raw, esave_raw, osave_raw;
   genvar gk;
   generate
      for (gk = 0; gk < 8; gk = gk + 1) begin : g_save_slice
         localparam [4:0] RG = gk;
         wire [6:0] gidx = {tid_gd1_eff, RG};
         wire g_w2_sel = wr2_oh_q[RG] & wr2_en & w2_g_tid;
         wire g_w1_sel = wr1_oh_q[RG] & wr1_en & w1_g_tid;
         assign gsave_raw[gk*72 +: 72] =
            g_w2_sel ? active_win_thr_rd_w2_neg :
            g_w1_sel ? active_win_thr_rd_w_neg :
            active_window[gidx];

         wire [6:0] lidx = {tid_cm_eff, 5'd16 + RG};
         wire l_w2_sel = wr2_oh_q[5'd16 + RG] & wr2_en & w2_c_tid;
         wire l_w1_sel = wr1_oh_q[5'd16 + RG] & wr1_en & w1_c_tid;
         assign lsave_raw[gk*72 +: 72] =
            l_w2_sel ? active_win_thr_rd_w2_neg :
            l_w1_sel ? active_win_thr_rd_w_neg :
            active_window[lidx];

         wire [6:0] eidx = {tid_cm_eff, 5'd24 + RG};
         wire e_w2_sel = wr2_oh_q[5'd24 + RG] & wr2_en & w2_c_tid;
         wire e_w1_sel = wr1_oh_q[5'd24 + RG] & wr1_en & w1_c_tid;
         assign esave_raw[gk*72 +: 72] =
            e_w2_sel ? active_win_thr_rd_w2_neg :
            e_w1_sel ? active_win_thr_rd_w_neg :
            active_window[eidx];

         wire [6:0] oidx = {tid_cm_eff, 5'd8 + RG};
         wire o_w2_sel = wr2_oh_q[5'd8 + RG] & wr2_en & w2_c_tid;
         wire o_w1_sel = wr1_oh_q[5'd8 + RG] & wr1_en & w1_c_tid;
         assign osave_raw[gk*72 +: 72] =
            o_w2_sel ? active_win_thr_rd_w2_neg :
            o_w1_sel ? active_win_thr_rd_w_neg :
            active_window[oidx];
      end
   endgenerate

   // ---- globals backing memory ----
   wire gload_conflict = swap_global_d2 & swap_global_d1_vld &
                         (global_tid_d1 == global_tid_d2);
   wire gsave_conflict = swap_global_d2 &
                         (global_tid_d1 == global_tid_d2);
   wire [575:0] gsave_data = gsave_conflict ? {576{1'bx}} : gsave_raw;
   wire [3:0] gsave_addr = {tid_gd1_eff, old_agp_d1};
   wire [3:0] gload_rest_addr = {tid_gd2_eff, new_agp_d2};
   wire gmem_we = swap_global_d1_vld | gload_conflict;
   wire [3:0] gmem_waddr = gload_conflict ? gload_rest_addr : gsave_addr;
   wire [575:0] gmem_wdata = gload_conflict ? {576{1'bx}} : gsave_data;
   wire gread_en = swap_global_d1_vld;
   wire [3:0] gread_raddr = {tid_gd1_eff, new_agp_d1};
   wire gread_byp = gread_en & gmem_we & (gmem_waddr == gread_raddr);
   wire [575:0] gaload_eff = globals_byp ? globals_byp_d : globals_q;

   // ---- locals backing memory ----
   wire lsave_conflict = swap_local_w & ~kill_restore_w &
                         (cwpswap_tid_m == cwpswap_tid_w);
   wire [575:0] lsave_data = lsave_conflict ? {576{1'bx}} : lsave_raw;
   wire lrest_conflict = ~kill_restore_w & swap_local_w &
                         swap_local_m_vld &
                         (cwpswap_tid_m == cwpswap_tid_w);
   wire [4:0] lsave_addr = {tid_cm_eff, old_lo_cwp_m};
   wire [4:0] lrest_addr = {tid_cw_eff, new_lo_cwp_w};
   wire lmem_we = swap_local_m_vld | lrest_conflict;
   wire [4:0] lmem_waddr = lrest_conflict ? lrest_addr : lsave_addr;
   wire [575:0] lmem_wdata = lrest_conflict ? {576{1'bx}} : lsave_data;
   wire lread_en = swap_local_m_vld;
   wire [4:0] lread_raddr = {tid_cm_eff, new_lo_cwp_m};
   wire lread_byp = lread_en & lmem_we & (lmem_waddr == lread_raddr);
   wire [575:0] lread_eff = locals_byp ? locals_byp_d : locals_q;

   // ---- evens backing memory ----
   wire esave_conflict = swap_even_w & ~kill_restore_w &
                         (cwpswap_tid_m == cwpswap_tid_w);
   wire [575:0] esave_data = esave_conflict ? {576{1'bx}} : esave_raw;
   wire erest_conflict = ~kill_restore_w & swap_even_w &
                         swap_even_m_vld &
                         (cwpswap_tid_m == cwpswap_tid_w);
   wire [3:0] esave_addr = {tid_cm_eff, old_e_cwp_m};
   wire [3:0] erest_addr = {tid_cw_eff, new_e_cwp_w};
   wire emem_we = swap_even_m_vld | erest_conflict;
   wire [3:0] emem_waddr = erest_conflict ? erest_addr : esave_addr;
   wire [575:0] emem_wdata = erest_conflict ? {576{1'bx}} : esave_data;
   wire eread_en = swap_even_m_vld;
   wire [3:0] eread_raddr = {tid_cm_eff, new_e_cwp_m};
   wire eread_byp = eread_en & emem_we & (emem_waddr == eread_raddr);
   wire [575:0] eread_eff = evens_byp ? evens_byp_d : evens_q;

   // ---- odds backing memory ----
   wire osave_conflict = swap_odd_w & ~kill_restore_w &
                         (cwpswap_tid_m == cwpswap_tid_w);
   wire [575:0] osave_data = osave_conflict ? {576{1'bx}} : osave_raw;
   wire orest_conflict = ~kill_restore_w & swap_odd_w &
                         swap_odd_m_vld &
                         (cwpswap_tid_m == cwpswap_tid_w);
   wire [3:0] osave_addr = {tid_cm_eff, old_lo_cwp_m[2:1]};
   wire [3:0] orest_addr = {tid_cw_eff, new_lo_cwp_w[2:1]};
   wire omem_we = swap_odd_m_vld | orest_conflict;
   wire [3:0] omem_waddr = orest_conflict ? orest_addr : osave_addr;
   wire [575:0] omem_wdata = orest_conflict ? {576{1'bx}} : osave_data;
   wire oread_en = swap_odd_m_vld;
   wire [3:0] oread_raddr = {tid_cm_eff, new_lo_cwp_m[2:1]};
   wire oread_byp = oread_en & omem_we & (omem_waddr == oread_raddr);
   wire [575:0] oread_eff = odds_byp ? odds_byp_d : odds_q;

   // ---- backing memory blocks (SDP: 1 write + 1 sync read) ----
   always @(posedge rclk) begin : gmem_blk
      if (reset_l) begin
         if (gmem_we)
            globals_w[gmem_waddr] <= gmem_wdata;
         if (gread_en)
            globals_q <= globals_w[gread_raddr];
         globals_byp <= gread_byp;
         if (gread_byp)
            globals_byp_d <= gmem_wdata;
      end
   end

   always @(posedge rclk) begin : lmem_blk
      if (reset_l) begin
         if (lmem_we)
            locals_w[lmem_waddr] <= lmem_wdata;
         if (lread_en)
            locals_q <= locals_w[lread_raddr];
         locals_byp <= lread_byp;
         if (lread_byp)
            locals_byp_d <= lmem_wdata;
      end
   end

   always @(posedge rclk) begin : emem_blk
      if (reset_l) begin
         if (emem_we)
            evens_w[emem_waddr] <= emem_wdata;
         if (eread_en)
            evens_q <= evens_w[eread_raddr];
         evens_byp <= eread_byp;
         if (eread_byp)
            evens_byp_d <= emem_wdata;
      end
   end

   always @(posedge rclk) begin : omem_blk
      if (reset_l) begin
         if (omem_we)
            odds_w[omem_waddr] <= omem_wdata;
         if (oread_en)
            odds_q <= odds_w[oread_raddr];
         odds_byp <= oread_byp;
         if (oread_byp)
            odds_byp_d <= omem_wdata;
      end
   end

   // ---- active-window posedge update (blocking order preserved) ----
   integer j;
   always @(posedge rclk) begin : active_blk
      if (reset_l) begin
         // Write-port commit
         if (wr1_en)
            active_window[wr1_idx] = active_win_thr_rd_w_neg;
         if (wr2_en)
            active_window[wr2_idx] = active_win_thr_rd_w2_neg;

         // Globals load (P2)
         if (swap_global_d2) begin
            if (gload_conflict) begin
               for (j = 0; j < 8; j = j + 1)
                  active_window[{tid_gd2_eff, j[4:0]}] = {72{1'bx}};
            end else begin
               for (j = 0; j < 8; j = j + 1)
                  active_window[{tid_gd2_eff, j[4:0]}] =
                     gaload_eff[j*72 +: 72];
            end
         end

         // Locals/evens/odds restore (P2, skipped when kill_restore_w)
         if (~kill_restore_w) begin
            if (swap_local_w) begin
               for (j = 0; j < 8; j = j + 1)
                  active_window[{tid_cw_eff, 5'd16 + j[4:0]}] =
                     lrest_conflict ? {72{1'bx}} :
                                      lread_eff[j*72 +: 72];
            end
            if (swap_even_w) begin
               for (j = 0; j < 8; j = j + 1)
                  active_window[{tid_cw_eff, 5'd24 + j[4:0]}] =
                     erest_conflict ? {72{1'bx}} :
                                      eread_eff[j*72 +: 72];
            end
            if (swap_odd_w) begin
               for (j = 0; j < 8; j = j + 1)
                  active_window[{tid_cw_eff, 5'd8 + j[4:0]}] =
                     orest_conflict ? {72{1'bx}} :
                                      oread_eff[j*72 +: 72];
            end
         end
      end
   end

endmodule // t1mem_irf_core_fpga


// Negative-edge register primitive for the IRF model (simulation uses a
// behavioural negedge FF; synthesis uses Gowin native DFFNE cells so no
// inverted global clock net/LUT is inferred).
module t1mem_irf_negff #(parameter WIDTH = 1) (
   input              clk,
   input              en,
   input  [WIDTH-1:0] d,
   output [WIDTH-1:0] q
);
`ifdef FPGA_SYN_GOWIN
   genvar i;
   generate
      for (i = 0; i < WIDTH; i = i + 1) begin : g_ff
         DFFNE u_ff (.D(d[i]), .CLK(clk), .CE(en), .Q(q[i]));
      end
   endgenerate
`else
   reg [WIDTH-1:0] q_r;
   initial q_r = {WIDTH{1'b0}};
   always @(negedge clk)
      if (en) q_r <= d;
   assign q = q_r;
`endif
endmodule
