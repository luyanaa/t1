// ========== Copyright Header Begin ==========================================
// 
// OpenSPARC T1 Processor File: bw_r_rf32x108.v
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
// 32 X 108 R1 W1 RF macro
// REad/Write ports can be accessed in PH1 only.
////////////////////////////////////////////////////////////////////////
//
// Round 18 SRAM/CAM logical-type conversion (TODO 7.2).
// Thin wrapper: protocol core lives in t1mem_rf32x108_core (F1 family,
// posedge-capture combinational-access RF).  Port list, widths and
// directions are unchanged from the pre-conversion wrapper.
//
// t1_cache_init scrub engine (SCRUB_EN parameter, default 0 = OFF):
//   When SCRUB_EN != 0, a one-shot behavioral scrub FSM in this wrapper
//   zeroes the core's 32 x 108-bit array on a raw POR (reset_l assertion).
//   Trigger: the first posedge of rclk with reset_l low while se == 0
//   (scan guard).  If se == 1 at that point the scrub is skipped entirely.
//   Once triggered the FSM runs to completion regardless of reset_l (a
//   subsequent reset_l rise does not abort an in-flight scrub; writes are
//   harmless zeros).  During scrub the wrapper overrides the core inputs:
//   reset_l=1, rst_tri_en=0, sehold=0, read_en=0, read addresses 0, and
//   the write port is driven with wr_en=1, din=108'b0, word_wen=4'hF and
//   wr_adr walking 0..31 (one address per cycle).  The core captures inputs
//   on posedge rclk and its write is combinational from the captured d1
//   registers, so the same posedge-present / advance cadence is used as in
//   bw_r_rf16x32: address N is presented before its capture posedge and
//   advanced after the cycle in which it lands.  After address 31's write
//   lands, one extra DRAIN cycle forces wr_en=0 so wr_en_d1 clears on the
//   next posedge; the wrapper dout is then released and the wrapper
//   becomes permanently transparent (even if reset_l is still low: normal
//   reset gating resumes and the array is already zeroed).  The FSM is
//   one-shot; it never re-triggers.  dout is masked to 0 while the scrub
//   override or drain is active.  Clock dependency: the FSM clocks on the
//   wrapper rclk, so rclk must be toggling during the POR window for the
//   scrub to advance (in the integration netlist rclk is running during
//   POR; the bench forces cluster cken).
////////////////////////////////////////////////////////////////////////

module bw_r_rf32x108(/*AUTOARG*/
   // Outputs
   dout, so, 
   // Inputs
   din, rd_adr1, rd_adr2, sel_rdaddr1, wr_adr, read_en, wr_en, 
   word_wen, rst_tri_en, rclk, se, si, reset_l, sehold
   );

   parameter SCRUB_EN = 0;

   input [107:0]  din; // data input
   input [4:0]    rd_adr1;   // read addr1 
   input [4:0]    rd_adr2;   // read addr2 
   input	  sel_rdaddr1; // sel read addr1
   input [4:0]	  wr_adr;  // write addr
   input          read_en;  
   input	  wr_en ;	//   used in conjunction with
				//  word_wen and byte_wen 
   input [3:0]    word_wen; // word enables ( if you don't use these
			    // tie them to Vdd )
   input	  rst_tri_en ; // used to gate off write during scan.
   input          rclk;
   input          se, si ;
   input	  reset_l;
   input	  sehold; // hold scan in data.

   output [107:0] dout;
   output         so;

   // wrapper <-> core interconnect (so the scrub engine can override)
   wire [107:0] core_dout;
   wire         core_reset_l;
   wire         core_sehold;
   wire         core_rst_tri_en;
   wire [4:0]   core_rd_adr1;
   wire [4:0]   core_rd_adr2;
   wire         core_sel_rdaddr1;
   wire         core_read_en;
   wire [4:0]   core_wr_adr;
   wire         core_wr_en;
   wire [3:0]   core_word_wen;
   wire [107:0] core_din;

   generate
      if (SCRUB_EN != 0) begin : g_scrub
         localparam [1:0] S_IDLE  = 2'd0;
         localparam [1:0] S_RUN   = 2'd1;
         localparam [1:0] S_DRAIN = 2'd2;
         localparam [1:0] S_DONE  = 2'd3;

         reg [1:0] scrub_state;
         reg [4:0] scrub_cnt;

         initial begin
            scrub_state = S_IDLE;
            scrub_cnt   = 5'd0;
         end

         wire scrub_override = (scrub_state == S_RUN) ||
                               (scrub_state == S_DRAIN);
         wire scrub_wr_run   = (scrub_state == S_RUN);

         // One cycle per address: present cnt before posedge capture,
         // advance at posedge (capture sees old value), write lands from
         // the captured d1 registers in the same cycle.
         always @(posedge rclk) begin
            case (scrub_state)
              S_IDLE: begin
                 if (!reset_l) begin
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

         assign core_reset_l     = scrub_override ? 1'b1        : reset_l;
         assign core_sehold      = scrub_override ? 1'b0        : sehold;
         assign core_rst_tri_en  = scrub_override ? 1'b0        : rst_tri_en;
         assign core_read_en     = scrub_override ? 1'b0        : read_en;
         assign core_rd_adr1     = scrub_override ? 5'd0        : rd_adr1;
         assign core_rd_adr2     = scrub_override ? 5'd0        : rd_adr2;
         assign core_sel_rdaddr1 = scrub_override ? 1'b0        : sel_rdaddr1;
         assign core_wr_adr      = scrub_override ? scrub_cnt   : wr_adr;
         assign core_wr_en       = scrub_override ? scrub_wr_run: wr_en;
         assign core_word_wen    = scrub_override ? 4'hF        : word_wen;
         assign core_din         = scrub_override ? 108'b0      : din;

         assign dout = scrub_override ? 108'b0 : core_dout;
      end else begin : g_noscrub
         assign core_reset_l     = reset_l;
         assign core_sehold      = sehold;
         assign core_rst_tri_en  = rst_tri_en;
         assign core_rd_adr1     = rd_adr1;
         assign core_rd_adr2     = rd_adr2;
         assign core_sel_rdaddr1 = sel_rdaddr1;
         assign core_read_en     = read_en;
         assign core_wr_adr      = wr_adr;
         assign core_wr_en       = wr_en;
         assign core_word_wen    = word_wen;
         assign core_din         = din;
         assign dout             = core_dout;
      end
   endgenerate

   t1mem_rf32x108_core core (
      .dout        (core_dout),
      .din         (core_din),
      .rd_adr1     (core_rd_adr1),
      .rd_adr2     (core_rd_adr2),
      .sel_rdaddr1 (core_sel_rdaddr1),
      .wr_adr      (core_wr_adr),
      .read_en     (core_read_en),
      .wr_en       (core_wr_en),
      .word_wen    (core_word_wen),
      .rst_tri_en  (core_rst_tri_en),
      .rclk        (rclk),
      .reset_l     (core_reset_l),
      .sehold      (core_sehold)
   );

endmodule // bw_r_rf32x108
