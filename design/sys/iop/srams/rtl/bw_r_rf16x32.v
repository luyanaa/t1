// ========== Copyright Header Begin ==========================================
// 
// OpenSPARC T1 Processor File: bw_r_rf16x32.v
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
// 128 sets x 4 lines x 4 ways valid-bit register file (icache/dcache
// valid bits).
//
// Round 20 SRAM/CAM logical-type conversion (TODO 7.2).
// Thin wrapper: protocol core lives in t1mem_rf16x32_core (F8 family,
// posedge-capture valid-bit RF with high-phase SA latch and negedge
// write).  Port list, widths and directions are unchanged from the
// pre-conversion wrapper; scan ports se/si/so remain inert (si/so
// unconnected, se unused) exactly as before conversion.  The storage
// array name idcv_ary is preserved inside the core for bench XMR
// (cmp_top_env.v) compatibility via the added .core level.
//
// t1_cache_init scrub engine (SCRUB_EN parameter, default 0 = OFF):
//   When SCRUB_EN != 0, a slave scrub FSM in this wrapper zeroes the core's
//   512 valid bits after POR release, under the t1_reset_ctl init-done
//   barrier.  Timing-inversion rationale (rounds 27/28): a synthesizable
//   state machine cannot be initialized or count during raw POR (the old
//   initial-block bootstrap was an ASIC P0 bug), so scrub no longer runs
//   during the reset_l-low window.  Instead t1_reset_ctl holds scrub_rst_l
//   low through POR (async resetting this FSM to IDLE/IDLE-count 0) and,
//   after synchronizing POR release in the clock domain, raises scrub_rst_l
//   and then scrub_start.  Functional reset release is gated by the
//   controller's init_done_all barrier, so scrub completes before any
//   functional access.  Trigger: in IDLE on a posedge of rclk when
//   scrub_start == 1 && scrub_rst_l == 1, provided se == 0 (scan guard; if
//   se == 1 the FSM skips directly to DONE).
//   scrub_rst_l is POR-only: asserting it returns the FSM to IDLE, drops
//   scrub_done (fail-closed: scrub_done = scrub_rst_l & state==DONE), and
//   the scrub re-runs after release (re-POR restart).  Warm reset does NOT
//   assert scrub_rst_l and never retriggers scrub; once DONE the FSM stays
//   DONE until POR.  During scrub the wrapper overrides the core inputs:
//   reset_l=1, rst_tri_en=0, sehold=0, rd_en=0, read addresses 0, and the
//   write port is driven with wr_en=1, din=0, bit_wen=16'hFFFF and
//   wr_adr[6:2] walking 0..31 (one 32-bit line-group per cycle = all 512
//   bits).  (Post-POR reset_l is already 1, so the reset_l->1 override is
//   harmless; the override structure is retained for rst_tri_en/sehold/
//   rd_en/dout masking.)  The core captures inputs on posedge rclk and
//   lands the write on negedge rclk, so address N is presented before its
//   capture posedge and advanced after its write negedge.  After the write
//   for address 31 lands, one extra DRAIN cycle forces wr_en=0 so wr_en_d1
//   clears on the next posedge; the wrapper dout is then released and the
//   wrapper becomes transparent (normal reset gating resumes; the array is
//   already zeroed).  dout is masked to 0 while the scrub override or
//   drain is active.  Clock dependency: the FSM clocks on the wrapper rclk;
//   if rclk is stopped the FSM stays in its current state and scrub_start
//   is never consumed, so scrub does not complete and the controller holds
//   the system in reset (no timeout).  In the SCRUB_EN==0 branch the scrub
//   inputs are ignored and scrub_done is tied to 1'b1.
////////////////////////////////////////////////////////////////////////

module bw_r_rf16x32 (/*AUTOARG*/
   // Outputs
   dout, so, scrub_done,
   // Inputs
   rclk, se, si, reset_l, sehold, rst_tri_en, rd_adr1, rd_adr2,
   rd_adr1_sel, rd_en, wr_adr, wr_en, bit_wen, din,
   scrub_start, scrub_rst_l
   );

   parameter SCRUB_EN = 0;

   input        rclk;
   input        se;
   input        si;
   input        reset_l;
   input        sehold;	      // scan enable hold
   input        rst_tri_en;
   
   // 11:5(I);10:4(D)
   input [6:0] 	rd_adr1 ;     // rd address-1
   input [6:0] 	rd_adr2 ;     // rd address-2

   input        rd_adr1_sel ;	// sel rd addr 1 
   input        rd_en ;		    // rd enable 

   // 11:7(I);10:6(D)
   input [6:2] 	wr_adr ;  // wr address 

   input        wr_en ;		// wr enable
   input [15:0] bit_wen ;	// write enable with bit select
   input        din ;		  // write data

   output [3:0]	dout ;    // valid bits for tag compare

   output       so;

   // t1_reset_ctl scrub handshake (ports exist regardless of SCRUB_EN)
   input        scrub_start;
   input        scrub_rst_l;
   output       scrub_done;

   // wrapper <-> core interconnect (so the scrub engine can override)
   wire [3:0]  core_dout;
   wire        core_reset_l;
   wire        core_sehold;
   wire        core_rst_tri_en;
   wire [6:0]  core_rd_adr1;
   wire [6:0]  core_rd_adr2;
   wire        core_rd_adr1_sel;
   wire        core_rd_en;
   wire [6:2]  core_wr_adr;
   wire        core_wr_en;
   wire [15:0] core_bit_wen;
   wire        core_din;

   generate
      if (SCRUB_EN != 0) begin : g_scrub
         localparam [1:0] S_IDLE  = 2'd0;
         localparam [1:0] S_RUN   = 2'd1;
         localparam [1:0] S_DRAIN = 2'd2;
         localparam [1:0] S_DONE  = 2'd3;

         reg [1:0] scrub_state;
         reg [4:0] scrub_cnt;

         wire scrub_override = (scrub_state == S_RUN) ||
                               (scrub_state == S_DRAIN);
         wire scrub_wr_run   = (scrub_state == S_RUN);

         // One cycle per address: present cnt before posedge capture,
         // advance at posedge (capture sees old value), write lands negedge.
         // Async assert / synchronous release reset via scrub_rst_l
         // (POR-only, already synchronized in t1_reset_ctl).
         always @(posedge rclk or negedge scrub_rst_l) begin
            if (!scrub_rst_l) begin
               scrub_state <= S_IDLE;
               scrub_cnt   <= 5'd0;
            end else begin
               case (scrub_state)
                 S_IDLE: begin
                    if (scrub_start && scrub_rst_l) begin
                       if (!se) begin
                          scrub_state <= S_RUN;
                          scrub_cnt   <= 5'd0;
                       end else begin
                          scrub_state <= S_DONE; // scan guard: skip scrub
                       end
                    end
                 end
                 S_RUN: begin
                    if (scrub_cnt == 5'd31)
                      scrub_state <= S_DRAIN;
                    else
                      scrub_cnt <= scrub_cnt + 5'd1;
                 end
                 S_DRAIN: begin
                    scrub_state <= S_DONE;
                 end
                 default: begin
                    scrub_state <= S_DONE;
                 end
               endcase
            end
         end

         assign scrub_done = scrub_rst_l && (scrub_state == S_DONE);

         assign core_reset_l    = scrub_override ? 1'b1        : reset_l;
         assign core_sehold     = scrub_override ? 1'b0        : sehold;
         assign core_rst_tri_en = scrub_override ? 1'b0        : rst_tri_en;
         assign core_rd_en      = scrub_override ? 1'b0        : rd_en;
         assign core_rd_adr1    = scrub_override ? 7'd0        : rd_adr1;
         assign core_rd_adr2    = scrub_override ? 7'd0        : rd_adr2;
         assign core_rd_adr1_sel= scrub_override ? 1'b0        : rd_adr1_sel;
         assign core_wr_adr     = scrub_override ? scrub_cnt   : wr_adr;
         assign core_wr_en      = scrub_override ? scrub_wr_run: wr_en;
         assign core_bit_wen    = scrub_override ? 16'hFFFF    : bit_wen;
         assign core_din        = scrub_override ? 1'b0        : din;

         assign dout = scrub_override ? 4'b0000 : core_dout;
      end else begin : g_noscrub
         assign scrub_done      = 1'b1;
         assign core_reset_l    = reset_l;
         assign core_sehold     = sehold;
         assign core_rst_tri_en = rst_tri_en;
         assign core_rd_adr1    = rd_adr1;
         assign core_rd_adr2    = rd_adr2;
         assign core_rd_adr1_sel= rd_adr1_sel;
         assign core_rd_en      = rd_en;
         assign core_wr_adr     = wr_adr;
         assign core_wr_en      = wr_en;
         assign core_bit_wen    = bit_wen;
         assign core_din        = din;
         assign dout            = core_dout;
      end
   endgenerate

   t1mem_rf16x32_core core (
      .dout       (core_dout),
      .rclk       (rclk),
      .reset_l    (core_reset_l),
      .sehold     (core_sehold),
      .rst_tri_en (core_rst_tri_en),
      .rd_adr1    (core_rd_adr1),
      .rd_adr2    (core_rd_adr2),
      .rd_adr1_sel(core_rd_adr1_sel),
      .rd_en      (core_rd_en),
      .wr_adr     (core_wr_adr),
      .wr_en      (core_wr_en),
      .bit_wen    (core_bit_wen),
      .din        (core_din)
   );

endmodule // bw_r_rf16x32
