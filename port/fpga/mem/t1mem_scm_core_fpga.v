// ========== Copyright Header Begin ==========================================
//
// OpenSPARC T1 Processor File: t1mem_scm_core_fpga.v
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
// FPGA inference model for the LSU store-buffer CAM side (32 x 45).
//
// *** NEVER compile this file together with
// *** design/sys/iop/srams/rtl/t1mem_scm_core.v - same module name,
// *** alternative implementation.
//
// 32 entries x 45b stored in FF array + parallel compare fabric (all
// entries compared every cycle, not a RAM inference).
//
// Cycle-visible contract reproduced single-edge at posedge rclk:
//   - port controls/address/data capture at posedge; the shared single
//     port write/read (which the behavioral core performs on negedge)
//     uses those just-captured controls and lands at the capture edge;
//   - write-through to stb_rdata_ramc (including with rptr_vld=0),
//     rst_tri_en suppressing the array write and forcing the old array
//     value onto rdata, and both enables off holding rdata;
//   - CAM compare is computed at the posedge from the array snapshot
//     BEFORE that cycle's port write (old-array lookup semantics for the
//     coincident write+lookup case), against the live shared key bus;
//   - thread mux (cam_tid registered at posedge), squash mask, OR-encoded
//     hit pointer and multihit detection are pure logic, copied exactly;
//   - same-entry port read+write (write-through) and same-entry CAM+write
//     are the only reachable coincidences (per macro contract).
//
// Arrays are never initial-initialized.
////////////////////////////////////////////////////////////////////////

module t1mem_scm_core (/*AUTOARG*/
   // Outputs
   stb_rdata_ramc, stb_ld_full_raw, stb_ld_partial_raw,
   stb_cam_hit_ptr, stb_cam_hit, stb_cam_mhit,
   // Inputs
   stb_cam_data, stb_alt_wr_data, stb_camwr_data, stb_alt_wsel,
   stb_cam_vld, stb_cam_cm_tid, stb_cam_sqsh_msk, stb_cam_rw_ptr,
   stb_cam_wptr_vld, stb_cam_rptr_vld, stb_cam_rw_tid,
   stb_quad_ld_cam, rclk, rst_tri_en
   ) ;

parameter NUMENTRIES = 32 ;

input	[44:15]		stb_cam_data ;
input	[44:15]		stb_alt_wr_data ;
input	[14:0]		stb_camwr_data ;
input			stb_alt_wsel ;
input			stb_cam_vld ;
input	[1:0]		stb_cam_cm_tid ;
input	[7:0]		stb_cam_sqsh_msk;
input 	[2:0]		stb_cam_rw_ptr ;
input 	     		stb_cam_wptr_vld ;
input 	     		stb_cam_rptr_vld ;
input	[1:0]		stb_cam_rw_tid ;
input 			stb_quad_ld_cam ;
input			rclk ;
input			rst_tri_en ;

output	[44:0]		stb_rdata_ramc ;
output	[7:0]		stb_ld_full_raw ;
output	[7:0]		stb_ld_partial_raw ;
output	[2:0]		stb_cam_hit_ptr ;
output			stb_cam_hit ;
output			stb_cam_mhit ;

reg     [31:0]          rw_wdline ;
reg     [44:0]          stb_ramc [NUMENTRIES-1:0] ;
reg     [44:15]         pipe_wr_data ;
reg     [44:15]         alt_wr_data ;
reg     [14:0]          camwr_data ;
reg                     wptr_vld ;
reg                     rptr_vld_tmp ;
reg     [1:0]           cam_tid ;
reg                     alt_wsel ;
reg     [44:0]          stb_rdata_ramc ;

reg     [31:0]          ptag_hit ;
reg     [31:0]          byte_match ;
reg     [31:0]          byte_overlap ;

reg     [31:0]          ptag_hit_c ;
reg     [31:0]          byte_match_c ;
reg     [31:0]          byte_overlap_c ;

integer i, j, k, l;

initial begin
   rw_wdline       = 32'b0;
   pipe_wr_data    = 30'b0;
   alt_wr_data     = 30'b0;
   camwr_data      = 15'b0;
   wptr_vld        = 1'b0;
   rptr_vld_tmp    = 1'b0;
   cam_tid         = 2'b0;
   alt_wsel        = 1'b0;
   stb_rdata_ramc  = 45'b0;
   ptag_hit        = 32'b0;
   byte_match      = 32'b0;
   byte_overlap    = 32'b0;
end

// new captured values at this edge
wire [31:0] wdline_n = (32'b1 << {stb_cam_rw_tid[1:0], stb_cam_rw_ptr[2:0]});
wire        rptr_vld_n = stb_cam_rptr_vld | rst_tri_en;
wire [44:0] wdata_n = { stb_alt_wsel ? stb_alt_wr_data[44:15]
                                     : stb_cam_data[44:15],
                        stb_camwr_data[14:0] };

// CAM compare against the pre-write array snapshot, live shared key bus.
always @* begin
   ptag_hit_c     = 32'b0;
   byte_match_c   = 32'b0;
   byte_overlap_c = 32'b0;
   for (l = 0; l < NUMENTRIES; l = l + 1) begin
      ptag_hit_c[l] =
         (stb_ramc[l][44:9] == {stb_cam_data[44:15], stb_camwr_data[14:9]}) &
         (((stb_ramc[l][8] == stb_camwr_data[8]) & ~stb_quad_ld_cam) |
          stb_quad_ld_cam) &
         stb_cam_vld;
      byte_match_c[l] =
         |(stb_ramc[l][7:0] & stb_camwr_data[7:0]) & stb_cam_vld;
      byte_overlap_c[l] =
         |(~stb_ramc[l][7:0] & stb_camwr_data[7:0]) & stb_cam_vld;
   end
end

always @(posedge rclk) begin
   // capture block
   rw_wdline    <= wdline_n;
   pipe_wr_data <= stb_cam_data[44:15];
   alt_wr_data  <= stb_alt_wr_data[44:15];
   camwr_data   <= stb_camwr_data[14:0];
   wptr_vld     <= stb_cam_wptr_vld;
   rptr_vld_tmp <= stb_cam_rptr_vld;
   cam_tid      <= stb_cam_cm_tid[1:0];
   alt_wsel     <= stb_alt_wsel;

   // CAM compare result registers (sampled from pre-write array before
   // the nonblocking array writes below take effect)
   ptag_hit     <= ptag_hit_c;
   byte_match   <= byte_match_c;
   byte_overlap <= byte_overlap_c;

   // port write loop (behavioral negedge write, single-edge equivalent)
   for (j = 0; j < NUMENTRIES; j = j + 1) begin
      if (wdline_n[j] & stb_cam_wptr_vld) begin
         if (~rst_tri_en) begin
            stb_ramc[j] <= wdata_n;
            stb_rdata_ramc <= wdata_n;
         end else begin
            stb_rdata_ramc <= stb_ramc[j];
         end
      end
   end

   // port read loop (write-through when rptr&wptr; same decoded entry)
   for (k = 0; k < NUMENTRIES; k = k + 1) begin
      if (wdline_n[k] & rptr_vld_n) begin
         if (rptr_vld_n & stb_cam_wptr_vld & ~rst_tri_en)
            stb_rdata_ramc <= wdata_n;
         else
            stb_rdata_ramc <= stb_ramc[k];
      end
   end
end

wire [7:0] sqsh_msk = stb_cam_sqsh_msk[7:0];

wire [7:0] byte_overlap_mx =
   (cam_tid[1:0] == 2'b00) ? byte_overlap[7:0] :
   (cam_tid[1:0] == 2'b01) ? byte_overlap[15:8] :
   (cam_tid[1:0] == 2'b10) ? byte_overlap[23:16] :
   (cam_tid[1:0] == 2'b11) ? byte_overlap[31:24] : 8'bxxxx_xxxx ;
wire [7:0] byte_match_mx =
   (cam_tid[1:0] == 2'b00) ? byte_match[7:0] :
   (cam_tid[1:0] == 2'b01) ? byte_match[15:8] :
   (cam_tid[1:0] == 2'b10) ? byte_match[23:16] :
   (cam_tid[1:0] == 2'b11) ? byte_match[31:24] : 8'bxxxx_xxxx ;
wire [7:0] ptag_hit_mx =
   (cam_tid[1:0] == 2'b00) ? ptag_hit[7:0] :
   (cam_tid[1:0] == 2'b01) ? ptag_hit[15:8] :
   (cam_tid[1:0] == 2'b10) ? ptag_hit[23:16] :
   (cam_tid[1:0] == 2'b11) ? ptag_hit[31:24] : 8'bxxxx_xxxx ;

assign stb_ld_full_raw[7:0] =
   ptag_hit_mx[7:0] & byte_match_mx[7:0] & ~byte_overlap_mx[7:0] & ~sqsh_msk[7:0] ;
assign stb_ld_partial_raw[7:0] =
   ptag_hit_mx[7:0] & byte_match_mx[7:0] &  byte_overlap_mx[7:0] & ~sqsh_msk[7:0] ;

wire [7:0] cam_hit =
   ptag_hit_mx[7:0] & byte_match_mx[7:0] & ~sqsh_msk[7:0] ;
assign stb_cam_hit = |(cam_hit[7:0]);

assign stb_cam_hit_ptr[0] = cam_hit[1] | cam_hit[3] | cam_hit[5] | cam_hit[7] ;
assign stb_cam_hit_ptr[1] = cam_hit[2] | cam_hit[3] | cam_hit[6] | cam_hit[7] ;
assign stb_cam_hit_ptr[2] = cam_hit[4] | cam_hit[5] | cam_hit[6] | cam_hit[7] ;

assign stb_cam_mhit =
   (cam_hit[0] & cam_hit[1]) | (cam_hit[2] & cam_hit[3]) |
   (cam_hit[4] & cam_hit[5]) | (cam_hit[6] & cam_hit[7]) |
   ((cam_hit[0] | cam_hit[1]) & (cam_hit[2] | cam_hit[3])) |
   ((cam_hit[4] | cam_hit[5]) & (cam_hit[6] | cam_hit[7])) |
   ((|cam_hit[3:0]) & (|cam_hit[7:4]));

endmodule // t1mem_scm_core
