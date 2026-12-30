// ========== Copyright Header Begin ==========================================
//
// OpenSPARC T1 Processor File: t1mem_tlb_core_fpga.v
// Copyright (c) 2006 Sun Microsystems, Inc.  All Rights Reserved.
// DO NOT ALTER OR REMOVE COPYRIGHT NOTICES.
//
// The above named program is free software; you can redistribute it and/or
// modify it under the terms of the GNU General Public
// License version 2 as published by the Free Software Foundation.
//
// ========== Copyright Header End ============================================
////////////////////////////////////////////////////////////////////////
// FPGA inference model for the 64-entry TLB / CAM (bw_r_tlb core).
//
// Alternative implementation of t1mem_tlb_core for FPGA fabric:
//   - 64 x 59 tag RAM and 64 x 43 data RAM are FF arrays (fabric).
//   - Tag compare is a 64-entry parallel CAM compare fabric.
//   - valid/locked/used vectors, replacement priority encoder, demap
//     compare and CAM hit logic are parallel LUT logic.
//   - Round 36 PPA: one shared 64-entry CAM compare network (the
//     post-edge cam/demap output reuses the pre-edge compare result and
//     recomputes only the one written tag entry), direct indexed tag/data
//     read instead of a 64-step priority loop, one-hot OR data select,
//     and a bit-clear single-hit detector instead of a 64-entry popcount
//     chain.  CAM remains fabric; LUT count cut ~46% vs round 29.
//
// *** NEVER compile this file together with
// *** design/sys/iop/srams/rtl/t1mem_tlb_core.v - same module name,
// *** alternative implementation.
//
// Cycle-visible contract: see port/tb/t1mem/COLLISION_TRUTH.md bw_r_tlb.
//
// Dual-edge restructure:
//   The behavioral core captures all request inputs on posedge rclk and
//   executes writes/reads/valid/used/CAM updates on negedge rclk.  Since
//   every controller-driven input is a posedge-launched flop (quasi-static
//   during the cycle), the capture and execute halves merge into a single
//   posedge-synchronous operation: at the posedge the effective (hold-muxed)
//   request and current array/vector state produce the next state, and the
//   output pipeline registers (tlb_rd_tte_*, pgnum_g, cache_*_g, replacement
//   stages) capture the pre-edge values, preserving the exact cycle-by-cycle
//   pipeline timing.  State visible after each clock cycle therefore matches
//   the behavioral negedge update.
//
//   The testbench also drives a few probes mid-cycle (between posedge and
//   negedge) and changes live wr_tte_tag/data after posedge to verify the
//   behavioral negedge sampling; those few keys are documented as expected
//   auto-diff exceptions in spec_tlb.txt because they depend on TB
//   mid-cycle driving that cannot happen with posedge-launched controller
//   outputs in hardware.  Lookup-vs-write / indexed-collision TB cases that
//   are unreachable under controller arbitration are either reproduced
//   naturally (indexed read/write collision old-data read, CAM-hit + write
//   old-data read) or listed in the spec.
//
// State initialisation:
//   - tag/data RAM arrays, locked/used vectors and datapath pipeline regs
//     are left uninitialised (X in simulation), matching the behavioral
//     core's "no POR init" contract.
//   - tlb_entry_vld is control state: the behavioral core's async_reset block
//     fires at t=0 when arst_l initialises from X to 1, clearing all valid
//     bits.  We reproduce that with an initial-zero of the valid vector and
//     implement asynchronous reset (negedge arst_l) on those flops.
////////////////////////////////////////////////////////////////////////

module t1mem_tlb_core ( /*AUTOARG*/
   // Outputs
   tlb_rd_tte_tag, tlb_rd_tte_data, tlb_pgnum, tlb_pgnum_crit,
   tlb_cam_hit, cache_way_hit, cache_hit, so,
   hw_fill_commit, hw_fill_reject,
   // Inputs
   tlb_cam_vld, tlb_cam_key, tlb_cam_pid,
   tlb_demap_key, tlb_addr_mask_l, tlb_ctxt,
   tlb_wr_vld, tlb_wr_tte_tag, tlb_wr_tte_data, tlb_rd_tag_vld,
   tlb_rd_data_vld, tlb_rw_index, tlb_rw_index_vld, tlb_demap,
   tlb_demap_auto, tlb_demap_all, hw_fill_vld, hw_fill_va,
   hw_fill_tte_tag, hw_fill_tte_data,
   cache_ptag_w0, cache_ptag_w1,
   cache_ptag_w2, cache_ptag_w3, cache_set_vld, tlb_bypass_va,
   tlb_bypass, se, si, hold, adj, arst_l, rst_soft_l, rclk,
   rst_tri_en
   ) ;

input           tlb_cam_vld ;
input   [40:0]  tlb_cam_key ;
input   [2:0]   tlb_cam_pid ;
input   [40:0]  tlb_demap_key ;
input           tlb_addr_mask_l ;
input   [12:0]  tlb_ctxt ;
input           tlb_wr_vld;
input   [58:0]  tlb_wr_tte_tag;
input   [42:0]  tlb_wr_tte_data;
input           tlb_rd_tag_vld ;
input           tlb_rd_data_vld ;
input   [5:0]   tlb_rw_index ;
input           tlb_rw_index_vld ;
input           tlb_demap ;
input           tlb_demap_auto ;
input           tlb_demap_all;
// Hardware TSB fill sideband: atomic T1 replacement write plus
// page-size/context/real/PID-aware overlap auto-demap.
input           hw_fill_vld;
input   [47:13] hw_fill_va;
input   [58:0]  hw_fill_tte_tag;
input   [42:0]  hw_fill_tte_data;
input   [29:0]  cache_ptag_w0;
input   [29:0]  cache_ptag_w1;
input   [29:0]  cache_ptag_w2;
input   [29:0]  cache_ptag_w3;
input   [3:0]   cache_set_vld;
input   [12:10] tlb_bypass_va;
input           tlb_bypass;

input           se ;
input           si ;
input           hold ;
input   [7:0]   adj ;
input           arst_l ;
input           rst_soft_l ;
input           rclk;
input           rst_tri_en ;

output  [58:0]  tlb_rd_tte_tag;
output  [42:0]  tlb_rd_tte_data;
output  [39:10] tlb_pgnum ;
output  [39:10] tlb_pgnum_crit ;
output          tlb_cam_hit ;
output  [3:0]   cache_way_hit ;
output          cache_hit ;
output          hw_fill_commit;
output          hw_fill_reject;
output          so ;

// ---------------------------------------------------------------------
// Constants matching lsu.h STLB_TAG_*/STLB_DATA_* macros
// ---------------------------------------------------------------------
localparam TAG_V = 26;
localparam TAG_L = 25;
localparam TAG_U = 24;

// Round 38 PPA: compile-time depth parameterization.  The architectural
// default remains the full 64-entry TLB; the Sun FPGA synthesis define
// FPGA_SYN_16TLB selects the 16-entry low-area board configuration
// (upper tlb_rw_index bits are ignored in that configuration; software
// TLB capacity is correspondingly 16 entries).  Auto-diff and the
// default simulation memory implementation build without the define
// and keep the full 64-entry contract.
`ifdef FPGA_SYN_16TLB
localparam integer TLB_ENTRIES = 16;
localparam integer TLB_IDX_W   = 4;
`else
localparam integer TLB_ENTRIES = 64;
localparam integer TLB_IDX_W   = 6;
`endif

// ---------------------------------------------------------------------
// Storage arrays (uninitialised, fabric FF arrays)
// ---------------------------------------------------------------------
reg [58:0] tte_tag_ram  [TLB_ENTRIES-1:0];
reg [42:0] tte_data_ram [TLB_ENTRIES-1:0];

// Control state vectors
reg [TLB_ENTRIES-1:0] tlb_entry_vld;
reg [TLB_ENTRIES-1:0] tlb_entry_locked;
reg [TLB_ENTRIES-1:0] tlb_entry_used;

// Negedge-domain behavioral regs reproduced as posedge state
reg [58:0] rd_tte_tag;
reg [42:0] rd_tte_data;
reg [TLB_ENTRIES-1:0] ademap_hit;

// Output pipeline registers (posedge)
reg [58:0] tlb_rd_tte_tag;
reg [42:0] tlb_rd_tte_data;

// Request capture registers (posedge, hold-muxed)
reg [2:0]  cam_pid;
reg        cam_vld_tmp;
reg [53:0] cam_data;
reg        demap_other_tmp;
reg        demap_auto;
reg        demap_all;
reg        wr_vld_tmp;
reg        rd_tag;
reg        rd_data;
reg        rw_index_vld;
reg [TLB_IDX_W-1:0] rw_index;

// rst_tri_en_lat (sampled on clk in behavioral; posedge sampling is
// equivalent for the cycle-static tri-enable contract)
reg rst_tri_en_lat;

// Address/PNUM pipeline
reg [30:0] va_tag_plus;
reg [29:0] pgnum_g;
reg [3:0]  cache_set_vld_g;
reg [29:0] cache_ptag_w0_g, cache_ptag_w1_g;
reg [29:0] cache_ptag_w2_g, cache_ptag_w3_g;

// Replacement pipeline / writeable detection
reg [TLB_ENTRIES-1:0] tlb_entry_replace;
reg [TLB_ENTRIES-1:0] tlb_entry_replace_d2;
reg        tlb_not_writeable_d1;
reg        tlb_writeable;
reg [TLB_ENTRIES-1:0] tlb_entry_replace_d1;
reg [TLB_IDX_W-1:0] tlb_entry_replace_idx_d1;
reg [TLB_IDX_W-1:0] tlb_entry_replace_idx;

// ---------------------------------------------------------------------
// Combinational CAM/demap compare
// ---------------------------------------------------------------------
function mismatch_bit;
   input [58:0] tag;
   input [53:0] cdata;
   input [2:0]  cpid;
   input        demap_all_i;
   reg m47, m27, m21, m15, mct, mpid, mreal;
   begin
      m47  = (tag[53:34] != cdata[53:34]);
      m27  = (tag[33:28] != cdata[32:27]);
      m21  = (tag[23:18] != cdata[25:20]);
      m15  = (tag[16:14] != cdata[18:16]);
      mct  = (tag[12:0]  != cdata[12:0]);
      mpid = (tag[58:56] != cpid[2:0]);
      mreal = (tag[55] ^ cdata[13]) & ~demap_all_i;
      mismatch_bit =
        (m47 & cdata[33]) |
        (m27 & tag[27] & cdata[26]) |
        (m21 & tag[17] & cdata[19]) |
        (m15 & tag[13] & cdata[15]) |
        (mct & ~cdata[14]) |
        mreal |
        mpid;
   end
endfunction

// Hardware TSB fill overlap key: same T1 auto-demap comparison used by a
// software DATA_IN write.  Page-size valids come from the fill tag itself
// (STLB_TAG_VA_*_V); real mappings ignore context.
function fill_overlap_bit;
   input [58:0] tag;
   input [47:13] fva;
   input [58:0] ftag;
   reg m47, m27, m21, m15, mct, mpid, mreal;
   begin
      m47  = (tag[53:34] != fva[47:28]);
      m27  = (tag[33:28] != fva[27:22]);
      m21  = (tag[23:18] != fva[21:16]);
      m15  = (tag[16:14] != fva[15:13]);
      mct  = (tag[12:0]  != ftag[12:0]);
      mpid = (tag[58:56] != ftag[58:56]);
      mreal = (tag[55] ^ ftag[55]);
      fill_overlap_bit =
        m47 |
        (m27 & tag[27] & ftag[27]) |
        (m21 & tag[17] & ftag[17]) |
        (m15 & tag[13] & ftag[13]) |
        (mct & ~ftag[55]) |
        mreal |
        mpid;
   end
endfunction

// Live input-derived values (quasi-static within cycle)
wire [40:25] cam_key_masked_hi;
assign cam_key_masked_hi = {16{tlb_addr_mask_l}} & tlb_cam_key[40:25];
wire [53:0] cam_data_in;
assign cam_data_in[53:13] = tlb_demap ?
        tlb_demap_key[40:0] :
        {cam_key_masked_hi[40:25], tlb_cam_key[24:0]};
assign cam_data_in[12:0] = tlb_ctxt[12:0];

wire [26:0] cam_comp_key_in = tlb_demap ?
        {tlb_demap_key[32:21], tlb_demap_key[19:14],
         tlb_demap_key[12:7], tlb_demap_key[5:3]} :
        {cam_key_masked_hi[32:25], tlb_cam_key[24:21],
         tlb_cam_key[19:14], tlb_cam_key[12:7], tlb_cam_key[5:3]};

// Effective request (hold mux): capture-and-execute merged at posedge
wire [2:0]  eff_cam_pid        = hold ? cam_pid        : tlb_cam_pid;
wire        eff_cam_vld        = hold ? cam_vld_tmp    : tlb_cam_vld;
wire [53:0] eff_cam_data       = hold ? cam_data       : cam_data_in;
wire        eff_demap_other    = hold ? demap_other_tmp: tlb_demap;
wire        eff_demap_auto     = hold ? demap_auto     : tlb_demap_auto;
wire        eff_demap_all      = hold ? demap_all      : tlb_demap_all;
wire        eff_wr_vld         = hold ? wr_vld_tmp     : tlb_wr_vld;
wire        eff_rd_tag         = hold ? rd_tag         : tlb_rd_tag_vld;
wire        eff_rd_data        = hold ? rd_data        : tlb_rd_data_vld;
wire        eff_rw_index_vld   = hold ? rw_index_vld   : tlb_rw_index_vld;
wire [TLB_IDX_W-1:0] eff_rw_index = hold ? rw_index :
                                      tlb_rw_index[TLB_IDX_W-1:0];

// ---------------------------------------------------------------------
// Priority encoder for replacement (combinational from current state)
// ---------------------------------------------------------------------
wire [TLB_ENTRIES-1:0] used = tlb_entry_used & tlb_entry_vld;
wire        tlb_not_writeable = &used;

// priority encoder declared above
reg        replace_flag;
integer    u;
always @* begin
   replace_flag = 1'b0;
   tlb_entry_replace_d1 = {TLB_ENTRIES{1'b0}};
   tlb_entry_replace_idx_d1 = {TLB_IDX_W{1'b0}};
   for (u = 0; u < TLB_ENTRIES; u = u + 1) begin
      if (~replace_flag & ~used[u]) begin
         tlb_entry_replace_d1[u] = ~used[u];
         tlb_entry_replace_idx_d1 = u[TLB_IDX_W-1:0];
         replace_flag = 1'b1;
      end
   end
   if (~replace_flag) begin
      tlb_entry_replace_d1[TLB_ENTRIES-1] = 1'b1;
      tlb_entry_replace_idx_d1 = TLB_ENTRIES - 1;
   end
end

// ---------------------------------------------------------------------
// Effective (pre-edge) execution control signals
// ---------------------------------------------------------------------
wire rw_disable_eff = ~arst_l | rst_tri_en;
wire wr_vld_x       = eff_wr_vld & ~rst_tri_en;
wire demap_other_x  = eff_demap_other & ~rst_tri_en;
wire cam_vld_x      = eff_cam_vld & ~rst_tri_en;
wire sync_reset     = ~rst_soft_l & ~rst_tri_en;

// Hardware TSB fill: yields to any software write/demap, scan hold,
// tri-state disable, or software invalidation in the same cycle.
wire fill_do = hw_fill_vld & arst_l & ~rst_tri_en & ~hold &
               ~eff_wr_vld & ~eff_demap_other & ~sync_reset;

wire [TLB_ENTRIES-1:0] used_fill = (tlb_entry_used | tlb_entry_locked) &
                                   tlb_entry_vld;
wire fill_all_used_x = &used_fill;
reg  [TLB_ENTRIES-1:0] fill_match_x, fill_victim_x, fill_clear_x;
reg  [TLB_IDX_W-1:0]   fill_victim_idx_x;
reg                    fill_any_match_x, fill_found_x;
reg                    fill_locked_overlap_x, fill_reject_x;
integer fx;
always @* begin
   fill_match_x = {TLB_ENTRIES{1'b0}};
   if (fill_do) begin
      for (fx = 0; fx < TLB_ENTRIES; fx = fx + 1)
         fill_match_x[fx] = tlb_entry_vld[fx] &
            ~fill_overlap_bit(tte_tag_ram[fx], hw_fill_va, hw_fill_tte_tag);
   end
   fill_any_match_x = |fill_match_x;
   fill_locked_overlap_x = |(fill_match_x & tlb_entry_locked);
   fill_victim_idx_x = TLB_ENTRIES - 1;
   fill_found_x = 1'b0;
   fill_reject_x = 1'b0;
   if (fill_do) begin
      if (fill_any_match_x) begin
         if (fill_locked_overlap_x) begin
            // Never overwrite/auto-demap a locked overlapping entry.
            fill_reject_x = 1'b1;
         end else begin
            for (fx = 0; fx < TLB_ENTRIES; fx = fx + 1)
               if (!fill_found_x && fill_match_x[fx]) begin
                  fill_victim_idx_x = fx[TLB_IDX_W-1:0];
                  fill_found_x = 1'b1;
               end
         end
      end else begin
         // T1 replacement priority: lowest entry whose effective used
         // bit is clear; locked entries appear used.
         for (fx = 0; fx < TLB_ENTRIES; fx = fx + 1)
            if (!fill_found_x && !used_fill[fx]) begin
               fill_victim_idx_x = fx[TLB_IDX_W-1:0];
               fill_found_x = 1'b1;
            end
         if (!fill_found_x) begin
            // All effective-used: prefer the lowest unlocked entry.  Only
            // reject when every entry is locked.
            for (fx = 0; fx < TLB_ENTRIES; fx = fx + 1)
               if (!fill_found_x && !tlb_entry_locked[fx]) begin
                  fill_victim_idx_x = fx[TLB_IDX_W-1:0];
                  fill_found_x = 1'b1;
               end
            if (!fill_found_x)
               fill_reject_x = 1'b1;
         end
      end
   end
   fill_victim_x = {TLB_ENTRIES{1'b0}};
   if (fill_do && !fill_reject_x)
      fill_victim_x[fill_victim_idx_x] = 1'b1;
   fill_clear_x = (fill_do && !fill_reject_x) ?
                  (fill_match_x & ~fill_victim_x) : {TLB_ENTRIES{1'b0}};
end

assign hw_fill_commit = fill_do && !fill_reject_x;
assign hw_fill_reject = fill_do && fill_reject_x;

wire       rw_wdline_any = (eff_wr_vld & eff_rw_index_vld) |
                           eff_rd_tag | eff_rd_data;
wire [TLB_ENTRIES-1:0] rw_wdline_x = rw_wdline_any ?
        ({{(TLB_ENTRIES-1){1'b0}}, 1'b1} << eff_rw_index) :
        {TLB_ENTRIES{1'b0}};

// Write entry selection for this edge.  Behavioral negedge write uses
// tlb_entry_replace_d2 which, after the same-edge posedge update, equals
// the pre-edge value of tlb_entry_replace.  Using tlb_entry_replace here
// reproduces that exact pipeline stage.
wire [TLB_ENTRIES-1:0] write_sel_x =
   ((({TLB_ENTRIES{eff_rw_index_vld}} & rw_wdline_x) |
     ({TLB_ENTRIES{~eff_rw_index_vld}} & tlb_entry_replace)) &
    {TLB_ENTRIES{eff_wr_vld & ~rw_disable_eff}});

// Pre-edge mismatches / hits for execution (uses effective request and
// current state before this edge's updates).
reg [TLB_ENTRIES-1:0] mismatch_x, cam_hit_x, demap_hit_x, demap_all_but_locked_x;
integer nx;
always @* begin
   for (nx = 0; nx < TLB_ENTRIES; nx = nx + 1) begin
      mismatch_x[nx] = mismatch_bit(tte_tag_ram[nx], eff_cam_data,
                                    eff_cam_pid, eff_demap_all);
      demap_all_but_locked_x[nx] = ~tte_tag_ram[nx][TAG_L] & eff_demap_all;
      cam_hit_x[nx] = ~mismatch_x[nx] & cam_vld_x & tlb_entry_vld[nx];
      if (eff_demap_all)
         demap_hit_x[nx] = ~mismatch_x[nx] & ~tte_tag_ram[nx][TAG_L] &
                           eff_demap_all & demap_other_x & tlb_entry_vld[nx];
      else
         demap_hit_x[nx] = ~mismatch_x[nx] & demap_other_x & tlb_entry_vld[nx];
   end
end

// Post-edge CAM/demap comparison result.  The effective key captured at
// this edge is exactly the key mismatch_x just evaluated; tags change
// only at write_idx (one entry).  Reuse the pre-edge 64-entry compare
// result and recompute only the written entry, eliminating a second
// parallel 64-entry comparator network.
wire        wmismatch = mismatch_bit(tlb_wr_tte_tag, eff_cam_data,
                                     eff_cam_pid, eff_demap_all);
wire        wmismatch_fill = mismatch_bit(hw_fill_tte_tag, eff_cam_data,
                                          eff_cam_pid, eff_demap_all);
wire [TLB_ENTRIES-1:0] mismatch_post =
    (write_sel_x & {TLB_ENTRIES{wmismatch}}) |
    (fill_victim_x & {TLB_ENTRIES{wmismatch_fill}}) |
    (~write_sel_x & ~fill_victim_x & mismatch_x);
reg  [TLB_ENTRIES-1:0] mismatch_q;

// Exactly-one-hit detection and one-hot data select (replaces a 64-entry
// sequential popcount/priority chain with a bit-clear test + OR tree).
wire        cam_hit_x_any = |cam_hit_x;
wire        cam_hit_x_one = cam_hit_x_any &
                            ~|(cam_hit_x & (cam_hit_x - 1));
reg  [42:0] cam_hit_x_data;
integer     cd;
always @* begin
   cam_hit_x_data = 43'b0;
   for (cd = 0; cd < TLB_ENTRIES; cd = cd + 1)
      if (cam_hit_x[cd])
         cam_hit_x_data = cam_hit_x_data | tte_data_ram[cd];
end

// ademap_hit enable/value for this edge (holds when not auto-demap)
wire        ademap_en_x = eff_demap_auto & eff_demap_other & ~rst_tri_en;
wire [TLB_ENTRIES-1:0] ademap_val_x =
    ~mismatch_x & {TLB_ENTRIES{demap_other_x}} & tlb_entry_vld;
wire [TLB_ENTRIES-1:0] ademap_hit_new =
    ademap_en_x ? ademap_val_x : ademap_hit;

// ---------------------------------------------------------------------
// Request capture (posedge, hold mux)
// ---------------------------------------------------------------------
always @(posedge rclk) begin
   cam_pid         <= eff_cam_pid;
   cam_vld_tmp     <= eff_cam_vld;
   cam_data        <= eff_cam_data;
   demap_other_tmp <= eff_demap_other;
   demap_auto      <= eff_demap_auto;
   demap_all       <= eff_demap_all;
   wr_vld_tmp      <= eff_wr_vld;
   rd_tag          <= eff_rd_tag;
   rd_data         <= eff_rd_data;
   rw_index_vld    <= eff_rw_index_vld;
   rw_index        <= eff_rw_index;
   rst_tri_en_lat  <= rst_tri_en;
   mismatch_q      <= mismatch_post;
end

// ---------------------------------------------------------------------
// Execution (merged posedge of behavioral negedge block)
// ---------------------------------------------------------------------
wire        rd_go_now = (eff_rd_tag | eff_rd_data) & ~rw_disable_eff;
wire [58:0] rd_tag_ram_val = tte_tag_ram[eff_rw_index];
wire [42:0] rd_data_ram_val = tte_data_ram[eff_rw_index];
wire        rd_locked_mix = fill_victim_x[eff_rw_index] ?
                            hw_fill_tte_tag[TAG_L] :
                            write_sel_x[eff_rw_index] ?
                            tlb_wr_tte_tag[TAG_L] :
                            tlb_entry_locked[eff_rw_index];
wire [TLB_IDX_W-1:0] write_idx =
    eff_rw_index_vld ? eff_rw_index : tlb_entry_replace_idx;
wire        write_any = |write_sel_x;

always @(posedge rclk) begin : exec_blk
   integer kk, pp, ss, tt, ff;
   reg [58:0] tag_r;
   reg [42:0] data_r;

   // ---- indexed write: single write port for tag/data/state ----
   if (write_any) begin
      tte_tag_ram[write_idx]  <= tlb_wr_tte_tag[58:0];
      tte_data_ram[write_idx] <= tlb_wr_tte_data[42:0];
      tlb_entry_used[write_idx]   <= tlb_wr_tte_tag[TAG_U];
      tlb_entry_locked[write_idx] <= tlb_wr_tte_tag[TAG_L];
      rd_tte_tag  <= tlb_wr_tte_tag[58:0];
      rd_tte_data <= tlb_wr_tte_data[42:0];
   end

   // ---- indexed read (old array value; locked mixed from write) ----
   if (rd_go_now) begin
      if (eff_rd_tag)
         rd_tte_tag <= {rd_tag_ram_val[58:27], tlb_entry_vld[eff_rw_index],
                        rd_locked_mix, tlb_entry_used[eff_rw_index],
                        rd_tag_ram_val[23:0]};
      if (eff_rd_data)
         rd_tte_data <= rd_data_ram_val;
   end

   // ---- CAM data hit read / multi-hit destruction ----
   if (cam_vld_x & ~rw_disable_eff) begin
      if (cam_hit_x_one) begin
         rd_tte_data <= cam_hit_x_data;
      end else begin
         for (kk = 0; kk < TLB_ENTRIES; kk = kk + 1)
            if (cam_hit_x[kk])
               tte_data_ram[kk] <= 43'bx;
         rd_tte_data <= 43'bx;
      end
   end

   // ---- set used on CAM hit ----
   for (ss = 0; ss < TLB_ENTRIES; ss = ss + 1)
      if (cam_hit_x[ss])
         tlb_entry_used[ss] <= 1'b1;

   // ---- clear used when all writeable/used and idle ----
   if (tlb_not_writeable_d1 & ~cam_vld_x & ~wr_vld_x &
       ~eff_rd_tag & ~rst_tri_en & ~fill_do) begin
      for (tt = 0; tt < TLB_ENTRIES; tt = tt + 1)
         if (~tlb_entry_locked[tt] & ~cam_vld_x & ~wr_vld_x)
            tlb_entry_used[tt] <= 1'b0;
   end

   // ---- hardware TSB fill: T1 replacement + overlap auto-demap ----
   if (fill_do && !fill_reject_x) begin
      tte_tag_ram[fill_victim_idx_x]  <= hw_fill_tte_tag;
      tte_data_ram[fill_victim_idx_x] <= hw_fill_tte_data;
      for (ff = 0; ff < TLB_ENTRIES; ff = ff + 1)
         if (fill_victim_x[ff])
            tlb_entry_used[ff] <= hw_fill_tte_tag[TAG_U];
      tlb_entry_locked[fill_victim_idx_x] <= hw_fill_tte_tag[TAG_L];
   end

   // ---- auto-demap latch ----
   ademap_hit <= ademap_hit_new;
end

// ---------------------------------------------------------------------
// Valid vector (async reset on negedge arst_l, plus initial power-up 0
// matching behavioral async_reset event at t=0)
// ---------------------------------------------------------------------
initial tlb_entry_vld = {TLB_ENTRIES{1'b0}};

always @(posedge rclk or negedge arst_l) begin : vld_blk
   integer rr;
   if (!arst_l) begin
      tlb_entry_vld <= {TLB_ENTRIES{1'b0}};
   end else begin
      for (rr = 0; rr < TLB_ENTRIES; rr = rr + 1) begin
         if (fill_victim_x[rr])
            tlb_entry_vld[rr] <= hw_fill_tte_tag[TAG_V];
         else if (fill_clear_x[rr])
            tlb_entry_vld[rr] <= 1'b0;
         else if (write_sel_x[rr])
            tlb_entry_vld[rr] <= tlb_wr_tte_tag[TAG_V];
         else if (ademap_hit_new[rr] & wr_vld_x)
            tlb_entry_vld[rr] <= 1'b0;
         if ((demap_hit_x[rr] & ~eff_demap_auto) | sync_reset)
            tlb_entry_vld[rr] <= 1'b0;
      end
   end
end

// ---------------------------------------------------------------------
// Output / pipeline stage (posedge): captures PRE-edge rd_tte and
// pgnum_m etc, preserving one-cycle output latency.
// ---------------------------------------------------------------------
always @(posedge rclk) begin
   tlb_rd_tte_tag  <= rd_tte_tag[58:0];
   tlb_rd_tte_data <= rd_tte_data[42:0];

   if (hold)
      va_tag_plus <= va_tag_plus;
   else
      va_tag_plus <= {cam_comp_key_in[26:0], tlb_bypass_va[12:10], tlb_bypass};

   pgnum_g <= pgnum_m;
   cache_set_vld_g  <= cache_set_vld[3:0];
   cache_ptag_w0_g  <= cache_ptag_w0[29:0];
   cache_ptag_w1_g  <= cache_ptag_w1[29:0];
   cache_ptag_w2_g  <= cache_ptag_w2[29:0];
   cache_ptag_w3_g  <= cache_ptag_w3[29:0];

   // Two-stage replacement pipeline and 2-cycle writeable detection
   tlb_entry_replace    <= tlb_entry_replace_d1;
   tlb_entry_replace_idx <= tlb_entry_replace_idx_d1;
   tlb_entry_replace_d2 <= tlb_entry_replace;
   tlb_not_writeable_d1 <= tlb_not_writeable;
   tlb_writeable        <= ~tlb_not_writeable_d1;
end

// ---------------------------------------------------------------------
// Combinational CAM/demap hit outputs from captured request + current state
// ---------------------------------------------------------------------
wire cam_vld_comb = cam_vld_tmp & ~rst_tri_en_lat;
wire demap_other_comb = demap_other_tmp & ~rst_tri_en;

reg [TLB_ENTRIES-1:0] cam_hit;
reg [TLB_ENTRIES-1:0] demap_hit;
reg [TLB_ENTRIES-1:0] demap_all_but_locked_hit;
integer nc;
always @* begin
   for (nc = 0; nc < TLB_ENTRIES; nc = nc + 1) begin
      demap_all_but_locked_hit[nc] = ~tte_tag_ram[nc][TAG_L] & demap_all;
      cam_hit[nc] = ~mismatch_q[nc] & cam_vld_comb & tlb_entry_vld[nc];
      if (demap_all)
         demap_hit[nc] = ~mismatch_q[nc] & demap_all_but_locked_hit[nc] &
                         demap_other_comb & tlb_entry_vld[nc];
      else
         demap_hit[nc] = ~mismatch_q[nc] & demap_other_comb & tlb_entry_vld[nc];
   end
end

assign tlb_cam_hit = |cam_hit;

// ---------------------------------------------------------------------
// PNGNUM / cache tag compare
// ---------------------------------------------------------------------
wire [29:0] vrtl_pgnum_m = va_tag_plus[30:1];
wire        bypass = va_tag_plus[0];
wire [29:3] phy_pgnum_m =
   {rd_tte_data[41:30], rd_tte_data[29:24],
    rd_tte_data[22:17], rd_tte_data[15:13]};
wire [29:0] pgnum_m;
assign pgnum_m[2:0]   = vrtl_pgnum_m[2:0];
assign pgnum_m[5:3]   = (~rd_tte_data[12] & ~bypass) ?
                        phy_pgnum_m[5:3] : vrtl_pgnum_m[5:3];
assign pgnum_m[11:6]  = (~rd_tte_data[16] & ~bypass) ?
                        phy_pgnum_m[11:6] : vrtl_pgnum_m[11:6];
assign pgnum_m[17:12] = (~rd_tte_data[23] & ~bypass) ?
                        phy_pgnum_m[17:12] : vrtl_pgnum_m[17:12];
assign pgnum_m[29:18] = ~bypass ? phy_pgnum_m[29:18] : vrtl_pgnum_m[29:18];

assign tlb_pgnum[39:10]      = pgnum_g[29:0];
assign tlb_pgnum_crit[39:10] = pgnum_m[29:0];

assign cache_way_hit[0] = (cache_ptag_w0_g == pgnum_g) & cache_set_vld_g[0];
assign cache_way_hit[1] = (cache_ptag_w1_g == pgnum_g) & cache_set_vld_g[1];
assign cache_way_hit[2] = (cache_ptag_w2_g == pgnum_g) & cache_set_vld_g[2];
assign cache_way_hit[3] = (cache_ptag_w3_g == pgnum_g) & cache_set_vld_g[3];
assign cache_hit = |cache_way_hit[3:0];

assign so = 1'b0;

endmodule
