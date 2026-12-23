// ========== Copyright Header Begin ==========================================
//
// OpenSPARC T1 Processor File: t1mem_rf32x80_core_fpga.v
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
// FPGA inference model for the 32 x 80 nibble-masked R1W1 trap stack
// array register file (LSU STB data / TSA / scpd).
//
// Round 29 (TODO 7.3): alternative implementation of the
// t1mem_rf32x80_core module interface, written for FPGA
// memory-primitive inference (distributed RAM at this shallow depth).
//
// *** NEVER compile this file together with
// *** design/sys/iop/srams/rtl/t1mem_rf32x80_core.v - same module name,
// *** alternative implementation.  Simulation regression uses the
// *** behavioral core; FPGA synthesis flists substitute this file.
//
// Cycle-visible contract reproduced (see
// port/tb/t1mem/COLLISION_TRUTH.md and port/FPGA_MEM_MAP.md):
//   - controls/data are captured at posedge rclk into _d1 registers under
//     sehold freeze; the access logic uses the combinational sehold mux
//     (live inputs when sehold=0, recirculated _d1 when sehold=1);
//   - nib_wr_en[19:0] maps to 20 CONTIGUOUS 4-bit nibbles (bit k enables
//     data bits [4k+3:4k]); the storage is organised as 20 independent
//     32x4 async-read/sync-write slices so each nibble is a single
//     write-enable distributed-RAM primitive.  A masked write is the
//     natural per-slice write-enable (RMW equivalence for whole nibbles);
//   - normal write at posedge rclk when wr_en(sehold-muxed) & ~rst_tri_en
//     & reset_l; normal read at posedge rclk when rd_en(sehold-muxed) &
//     reset_l; read-off / idle holds the previous output (no zeroing);
//   - same-address read/write collision returns OLD data uniformly.  The
//     behavioral core injects 80'hx; the STB-data controller excludes
//     same-entry collisions (bug3610/bug4988 guards,
//     lsu_stb_rwctl.v:470-476,769-785) and for the TSA/scpd instances
//     reachability is unproven, so the silicon-consistent OLD outcome
//     (synchronous write landing after the pre-write read sample) is
//     used uniformly.  Every TB collision case where the golden records
//     X is accounted in spec_rf32x80.txt;
//   - reset_l low drives dout to 0 (behavioral negedge-reset clear),
//     reproduced synchronously with a posedge-rclk clear plus a
//     combinational low-reset output mask.
//   - legacy posedge reset_l blocks replayed the registered _d1 controls
//     as an extra clock edge when rclk was high.  This sim artifact is
//     modelled in synchronous form: a clock edge while reset_l is low
//     sets replay_pending; a following rclk low-phase negedge with
//     reset_l high arms replay_armed; the next posedge rclk executes the
//     captured write (using nib_wr_en_d1/wr_adr_d1/din_d1) with the same
//     nibble mask semantics, and the normal read in that cycle sees the
//     replayed write.  The replayed READ output that the behavioral core
//     produced asynchronously at the reset_l rising edge cannot occur
//     without a reset-as-clock element, so the two golden lines that
//     depend on it (REPLAY_RD_POSEDGE_RST, REPLAY_COLL_POSEDGE_RST) are
//     spec-excepted.
//
// Intentional divergences from the behavioral core:
//   - X-injection on same-address collision not implemented (uniform OLD);
//   - posedge-reset_l replay READ output not reproduced synchronously
//     (output remains 0 at the release instant);
//   - array is never initialized here (integration owns array init);
//   - _d1 pipeline/control/output registers use FPGA-style initial-zero.
////////////////////////////////////////////////////////////////////////

module t1mem_rf32x80_core(/*AUTOARG*/
   // Outputs
   dout,
   // Inputs
   rd_en, rd_adr, wr_en, nib_wr_en, wr_adr, din,
   se, sehold, rclk, rst_tri_en, reset_l
   );

   parameter NUM_TPL = 6 ;          // 6 supported trap levels
   parameter NUM_ENTRIES = 32 ;     // 8 entries per thread

   input [4:0]    rd_adr;      // read adr.
   input          rd_en;       // read pointer
   input          wr_en;       // write pointer vld
   input [19:0]   nib_wr_en;   // enable write of a byte in tsa.
   input [4:0]    wr_adr;      // write adr.
   input [79:0]   din;         // wr data for tsa.
   input          rclk;        // clock
   input          reset_l;     // active low reset
   input          rst_tri_en;  // reset and scan
   input          sehold;      // scan hold
   input          se;          // scan enable

   output [79:0]  dout;        // rd data for tsa.

   // capture pipeline (behavioral: posedge rclk, sehold freeze)
   reg [4:0]     rd_adr_d1;
   reg           rd_en_d1;
   reg [4:0]     wr_adr_d1;
   reg           wr_en_d1;
   reg [19:0]    nib_wr_en_d1;
   reg [79:0]    din_d1;

   // output register and synchronous reset-replay state
   reg [79:0]    local_dout;
   reg           replay_pending;   // set by posedge rclk while reset_l low
   reg           replay_armed;     // set at negedge rclk after reset release

   initial begin
      rd_adr_d1      = 5'b0;
      rd_en_d1       = 1'b0;
      wr_adr_d1      = 5'b0;
      wr_en_d1       = 1'b0;
      nib_wr_en_d1   = 20'b0;
      din_d1         = 80'b0;
      local_dout     = 80'b0;
      replay_pending = 1'b0;
      replay_armed   = 1'b0;
   end

   // capture pipeline at posedge rclk; sehold recirculates captured values
   always @(posedge rclk) begin
      rd_adr_d1    <= (sehold) ? rd_adr_d1    : rd_adr;
      rd_en_d1     <= (sehold) ? rd_en_d1     : rd_en;
      wr_adr_d1    <= (sehold) ? wr_adr_d1    : wr_adr;
      wr_en_d1     <= (sehold) ? wr_en_d1     : wr_en;
      nib_wr_en_d1 <= (sehold) ? nib_wr_en_d1 : nib_wr_en;
      din_d1       <= (sehold) ? din_d1       : din;
   end

   // ATPG/scan sehold muxes
   wire [4:0]   sehold_rd_adr    = (sehold) ? rd_adr_d1    : rd_adr;
   wire         sehold_rd_en     = (sehold) ? rd_en_d1     : rd_en;
   wire [4:0]   sehold_wr_adr    = (sehold) ? wr_adr_d1    : wr_adr;
   wire         sehold_wr_en     = (sehold) ? wr_en_d1     : wr_en;
   wire [19:0]  sehold_nib_wr_en = (sehold) ? nib_wr_en_d1 : nib_wr_en;
   wire [79:0]  sehold_din       = (sehold) ? din_d1       : din;

   // normal write qualification (reset_l gates write, matching behavioral)
   wire wr_fire = sehold_wr_en & ~rst_tri_en & reset_l;

   // replay execution: a clock edge while reset_l was low, followed by
   // reset_l rising while rclk still high (armed at the intervening
   // negedge).  Uses the captured _d1 controls exactly like the legacy
   // posedge reset_l blocks; write enable uses wr_en_d1 & ~rst_tri_en.
   wire replay_exec = replay_armed & replay_pending & reset_l;

   // 20 contiguous nibble slices (bit k <-> data[4k+3:4k]); each slice is
   // a single-write-port async-read 32x4 array for LUTRAM inference.
   wire [79:0] eff_rd_data;
   genvar gn;
   generate
      for (gn = 0; gn < 20; gn = gn + 1) begin : g_nib
         reg [3:0] mem [NUM_ENTRIES-1:0];
         wire live_we = wr_fire & sehold_nib_wr_en[gn];
         wire rep_we  = replay_exec & wr_en_d1 & ~rst_tri_en
                        & nib_wr_en_d1[gn];
         wire we      = live_we | rep_we;
         wire [4:0] waddr = (live_we) ? sehold_wr_adr : wr_adr_d1;
         wire [3:0] wdata = (live_we) ? sehold_din[4*gn +: 4]
                                      : din_d1[4*gn +: 4];
         always @(posedge rclk) begin
            if (we)
               mem[waddr] <= wdata;
         end
         // effective read sees an already-replayed write landing in the
         // same cycle as the read (replay << normal live write ordering)
         wire [3:0] rd_old = mem[sehold_rd_adr];
         wire rep_hit = rep_we & (wr_adr_d1 == sehold_rd_adr);
         assign eff_rd_data[4*gn +: 4] = (rep_hit) ? din_d1[4*gn +: 4]
                                                   : rd_old;
      end
   endgenerate

   // main posedge logic: output register, reset clear, replay_pending
   always @(posedge rclk) begin
      if (!reset_l)
         replay_pending <= 1'b1;
      else
         replay_pending <= 1'b0;

      if (!reset_l)
         local_dout <= 80'b0;              // sync reset clear
      else if (sehold_rd_en) begin
         // uniform OLD collision outcome: eff_rd_data is the pre-normal-
         // write array state (including any replayed write that already
         // landed); collision X-injection is spec-excepted.
         local_dout <= eff_rd_data;
      end
   end

   // arm replay only when reset_l rose during rclk high (i.e. at the
   // first rclk low phase after the reset-low clock edge reset_l is high)
   always @(negedge rclk) begin
      replay_armed <= replay_pending & reset_l;
   end

   // reset_l low immediately exposes 0 (behavioral negedge reset clear)
   assign dout = (reset_l) ? local_dout : 80'b0;

endmodule // t1mem_rf32x80_core
