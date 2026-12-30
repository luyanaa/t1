`timescale 1ns/1ps
// =====================================================================
// port/tb/tb_tsb_tlb_fill.v - TLB hardware TSB fill arbitration test.
//
// Compiled twice:
//   * behavioral 64-entry t1mem_tlb_core
//   * FPGA model with -DFPGA_SYN_16TLB (16-entry trim)
// Verifies T1 replacement (used/locked, lowest-unused priority, sweep),
// separate D/I instances, duplicate/overlap fill suppression, software
// priority, and concurrent CAM lookup pre-fill data semantics.
// =====================================================================
module tb_tsb_tlb_fill;

`ifdef FPGA_SYN_16TLB
   localparam integer NENT = 16;
   localparam [5:0]   LAST = 6'd15;
`else
   localparam integer NENT = 64;
   localparam [5:0]   LAST = 6'd63;
`endif

   reg rclk = 1'b0;
   integer errors = 0;
   integer cycle = 0;

   // ---------------- DTLB signal set ----------------
   reg         d_cam_vld, d_wr_vld, d_rd_tag, d_rd_data;
   reg  [40:0] d_cam_key, d_demap_key;
   reg  [2:0]  d_cam_pid;
   reg  [12:0] d_ctxt;
   reg  [58:0] d_wr_tag;
   reg  [42:0] d_wr_data;
   reg  [5:0]  d_rw_idx;
   reg         d_rw_idx_vld;
   reg         d_demap, d_demap_auto, d_demap_all;
   reg         d_hw_fill_vld;
   reg  [47:13] d_hw_fill_va;
   reg  [58:0] d_hw_fill_tag;
   reg  [42:0] d_hw_fill_data;
   reg         d_arst_l, d_rst_soft_l;
   wire [58:0] d_rd_tag_o;
   wire [42:0] d_rd_data_o;
   wire [39:10] d_pgnum, d_pgnum_crit;
   wire        d_cam_hit;
   wire [3:0]  d_way_hit;
   wire        d_cache_hit;
   wire        d_hw_fill_commit, d_hw_fill_reject;
   wire        d_so;

   bw_r_tlb dut_d (
      .tlb_rd_tte_tag(d_rd_tag_o), .tlb_rd_tte_data(d_rd_data_o),
      .tlb_pgnum(d_pgnum), .tlb_pgnum_crit(d_pgnum_crit),
      .tlb_cam_hit(d_cam_hit), .cache_way_hit(d_way_hit),
      .cache_hit(d_cache_hit),
      .hw_fill_commit(d_hw_fill_commit),
      .hw_fill_reject(d_hw_fill_reject), .so(d_so),
      .tlb_cam_vld(d_cam_vld), .tlb_cam_key(d_cam_key),
      .tlb_cam_pid(d_cam_pid), .tlb_demap_key(d_demap_key),
      .tlb_addr_mask_l(1'b1), .tlb_ctxt(d_ctxt),
      .tlb_wr_vld(d_wr_vld), .tlb_wr_tte_tag(d_wr_tag),
      .tlb_wr_tte_data(d_wr_data), .tlb_rd_tag_vld(d_rd_tag),
      .tlb_rd_data_vld(d_rd_data), .tlb_rw_index(d_rw_idx),
      .tlb_rw_index_vld(d_rw_idx_vld), .tlb_demap(d_demap),
      .tlb_demap_auto(d_demap_auto), .tlb_demap_all(d_demap_all),
      .hw_fill_vld(d_hw_fill_vld), .hw_fill_va(d_hw_fill_va),
      .hw_fill_tte_tag(d_hw_fill_tag), .hw_fill_tte_data(d_hw_fill_data),
      .cache_ptag_w0(30'd0), .cache_ptag_w1(30'd0),
      .cache_ptag_w2(30'd0), .cache_ptag_w3(30'd0),
      .cache_set_vld(4'd0), .tlb_bypass_va(3'd0), .tlb_bypass(1'b0),
      .se(1'b0), .si(1'b0), .hold(1'b0), .adj(8'd0),
      .arst_l(d_arst_l), .rst_soft_l(d_rst_soft_l),
      .rclk(rclk), .rst_tri_en(1'b0)
   );

   // ---------------- ITLB minimal signal set ----------------
   reg         i_hw_fill_vld;
   reg  [47:13] i_hw_fill_va;
   reg  [58:0] i_hw_fill_tag;
   reg  [42:0] i_hw_fill_data;
   reg         i_arst_l;
   wire [58:0] i_rd_tag_o;
   wire [42:0] i_rd_data_o;
   wire [39:10] i_pgnum, i_pgnum_crit;
   wire        i_cam_hit, i_cache_hit;
   wire        i_hw_fill_commit, i_hw_fill_reject;
   wire        i_so;
   wire [3:0]  i_way_hit;

   bw_r_tlb dut_i (
      .tlb_rd_tte_tag(i_rd_tag_o), .tlb_rd_tte_data(i_rd_data_o),
      .tlb_pgnum(i_pgnum), .tlb_pgnum_crit(i_pgnum_crit),
      .tlb_cam_hit(i_cam_hit), .cache_way_hit(i_way_hit),
      .cache_hit(i_cache_hit),
      .hw_fill_commit(i_hw_fill_commit),
      .hw_fill_reject(i_hw_fill_reject), .so(i_so),
      .tlb_cam_vld(1'b0), .tlb_cam_key(41'd0),
      .tlb_cam_pid(3'd0), .tlb_demap_key(41'd0),
      .tlb_addr_mask_l(1'b1), .tlb_ctxt(13'd0),
      .tlb_wr_vld(1'b0), .tlb_wr_tte_tag(59'd0),
      .tlb_wr_tte_data(43'd0), .tlb_rd_tag_vld(1'b0),
      .tlb_rd_data_vld(1'b0), .tlb_rw_index(6'd0),
      .tlb_rw_index_vld(1'b0), .tlb_demap(1'b0),
      .tlb_demap_auto(1'b0), .tlb_demap_all(1'b0),
      .hw_fill_vld(i_hw_fill_vld), .hw_fill_va(i_hw_fill_va),
      .hw_fill_tte_tag(i_hw_fill_tag), .hw_fill_tte_data(i_hw_fill_data),
      .cache_ptag_w0(30'd0), .cache_ptag_w1(30'd0),
      .cache_ptag_w2(30'd0), .cache_ptag_w3(30'd0),
      .cache_set_vld(4'd0), .tlb_bypass_va(3'd0), .tlb_bypass(1'b0),
      .se(1'b0), .si(1'b0), .hold(1'b0), .adj(8'd0),
      .arst_l(i_arst_l), .rst_soft_l(1'b1),
      .rclk(rclk), .rst_tri_en(1'b0)
   );

   task fail;
      input [8*100-1:0] msg;
      begin
         errors = errors + 1;
         $display("TSB TLB FILL FAIL: %0s (cycle %0d)", msg, cycle);
      end
   endtask

   task tick;
      begin
         #5 rclk = 1'b1;
         #5 rclk = 1'b0;
         cycle = cycle + 1;
         #1;
      end
   endtask

   task clr_d;
      begin
         d_cam_vld = 0; d_cam_key = 0; d_cam_pid = 0; d_demap_key = 0;
         d_ctxt = 0; d_wr_vld = 0; d_wr_tag = 0; d_wr_data = 0;
         d_rd_tag = 0; d_rd_data = 0; d_rw_idx = 0; d_rw_idx_vld = 0;
         d_demap = 0; d_demap_auto = 0; d_demap_all = 0;
         d_hw_fill_vld = 0; d_hw_fill_va = 0; d_hw_fill_tag = 0;
         d_hw_fill_data = 0;
      end
   endtask

   task clr_i;
      begin
         i_hw_fill_vld = 0; i_hw_fill_va = 0; i_hw_fill_tag = 0;
         i_hw_fill_data = 0;
      end
   endtask

   task reset_d;
      begin
         clr_d;
         d_arst_l = 0; d_rst_soft_l = 1;
         tick;
         d_arst_l = 1;
         tick;
         tick;
      end
   endtask

   task reset_i;
      begin
         clr_i;
         i_arst_l = 0;
         tick;
         i_arst_l = 1;
         tick; tick;
      end
   endtask

   // Page size input uses T1 TTE encoding: 000=8K,001=64K,011=4M,101=256M
   function [58:0] mk_tag;
      input [2:0]  pid;
      input        realb;
      input [47:13] va;
      input [12:0] ctxt;
      input [2:0]  pgsz;
      input        lockb;
      input        usedb;
      reg v27, v21, v15;
      begin
         v27 = (pgsz == 3'b000) || (pgsz == 3'b001) || (pgsz == 3'b011);
         v21 = (pgsz == 3'b000) || (pgsz == 3'b001);
         v15 = (pgsz == 3'b000);
         mk_tag = {pid, realb, 1'b0,
                   va[47:28], va[27:22], v27, 1'b1, lockb, usedb,
                   va[21:16], v21, va[15:13], v15, ctxt};
      end
   endfunction

   function [40:0] mk_key;
      input [47:13] va;
      input         realb;
      begin
         mk_key = {va[47:28], 1'b1, va[27:22], 1'b1,
                   va[21:16], 1'b1, va[15:13], 1'b1,
                   realb, realb};
      end
   endfunction

   task fill_d;
      input [47:13] va;
      input [12:0]  ctxt;
      input [2:0]   pid;
      input         realb;
      input [2:0]   pgsz;
      input         lockb;
      input         usedb;
      input [42:0]  dat;
      begin
         clr_d;
         d_hw_fill_vld = 1'b1;
         d_hw_fill_va = va;
         d_hw_fill_tag = mk_tag(pid, realb, va, ctxt, pgsz, lockb, usedb);
         d_hw_fill_data = dat;
         tick;
         clr_d;
      end
   endtask

   task fill_i;
      input [47:13] va;
      input [12:0]  ctxt;
      input [2:0]   pid;
      input         realb;
      input [2:0]   pgsz;
      input         lockb;
      input         usedb;
      input [42:0]  dat;
      begin
         clr_i;
         i_hw_fill_vld = 1'b1;
         i_hw_fill_va = va;
         i_hw_fill_tag = mk_tag(pid, realb, va, ctxt, pgsz, lockb, usedb);
         i_hw_fill_data = dat;
         tick;
         clr_i;
      end
   endtask

   task cam_lookup_d;
      input [47:13] va;
      input [12:0]  ctxt;
      input [2:0]   pid;
      input         realb;
      output        hit;
      begin
         clr_d;
         d_cam_vld = 1'b1;
         d_cam_key = mk_key(va, realb);
         d_cam_pid = pid;
         d_ctxt = ctxt;
         tick;
         hit = d_cam_hit;
         clr_d;
         tick;
      end
   endtask

   reg [47:13] va [0:127];
   reg [42:0]  dat;
   reg         hit;
   integer idx;

   initial begin
      clr_d; clr_i;
      d_arst_l = 1'b0; d_rst_soft_l = 1'b1; i_arst_l = 1'b0;
      #1;
      reset_d; reset_i;

      // ---------------- 1. separate D/I replacement states ----------------
      fill_d(35'h000010000, 13'd7, 3'd2, 1'b0, 3'b000, 1'b0, 1'b1, 43'h11111111111);
      fill_i(35'h000010000, 13'd7, 3'd2, 1'b0, 3'b000, 1'b0, 1'b1, 43'h22222222222);
      fill_d(35'h000020000, 13'd7, 3'd2, 1'b0, 3'b000, 1'b0, 1'b1, 43'h33333333333);
      fill_i(35'h000030000, 13'd7, 3'd2, 1'b0, 3'b000, 1'b0, 1'b1, 43'h44444444444);
      if (!dut_d.core.tlb_entry_vld[0] || !dut_d.core.tlb_entry_vld[1])
         fail("DTLB first two fills did not land in slots 0/1");
      if (dut_d.core.tlb_entry_vld[2])
         fail("DTLB third slot unexpectedly valid");
      if (dut_i.core.tte_data_ram[0] !== 43'h22222222222 ||
          dut_i.core.tte_data_ram[1] !== 43'h44444444444)
         fail("ITLB independent slots 0/1 not written");
      if (dut_i.core.tlb_entry_vld[2])
         fail("ITLB third slot unexpectedly valid");
      if (dut_d.core.tte_data_ram[0] !== 43'h11111111111 ||
          dut_d.core.tte_data_ram[1] !== 43'h33333333333)
         fail("DTLB slots disturbed by ITLB fills");

      // ---------------- 2. all-used unlocked fallback + locked survival ----------------
      reset_d;
      for (idx = 0; idx < NENT; idx = idx + 1) begin
         fill_d(35'h000100000 + (idx << 13), 13'd1, 3'd1, 1'b0, 3'b000,
                (idx == 2), 1'b1, {10'd0, idx[31:0]} + 43'h1000);
      end
      for (idx = 0; idx < NENT; idx = idx + 1) begin
         if (!dut_d.core.tlb_entry_vld[idx])
            fail("full TLB fill left an invalid slot");
      end
      if (!dut_d.core.tlb_entry_locked[2])
         fail("locked entry 2 did not retain L=1");
      // One more fill with all entries effectively used: choose the lowest
      // unlocked entry (slot 0); locked entry 2 must survive untouched.
      clr_d;
      d_hw_fill_vld = 1'b1; d_hw_fill_va = 35'h00f000000;
      d_hw_fill_tag = mk_tag(3'd1, 1'b0, 35'h00f000000, 13'd1, 3'b000, 1'b0, 1'b1);
      d_hw_fill_data = 43'h0deadbeef01;
      #1;
      if (d_hw_fill_commit !== 1'b1 || d_hw_fill_reject !== 1'b0)
         fail("all-used unlocked fallback did not commit");
      tick;
      clr_d;
      if (!dut_d.core.tlb_entry_vld[0] ||
          dut_d.core.tte_data_ram[0] !== 43'h0deadbeef01)
         fail("all-used fallback did not choose lowest unlocked slot 0");
      if (!dut_d.core.tlb_entry_vld[LAST] ||
          dut_d.core.tte_data_ram[LAST] !== (43'h1000 + LAST))
         fail("unlocked last slot unexpectedly lost during all-used fill");
      if (!dut_d.core.tlb_entry_vld[2] ||
          dut_d.core.tte_data_ram[2] !== (43'h1000 + 2))
         fail("locked entry 2 was evicted/corrupted by replacement");
      if (dut_d.core.tlb_entry_used[0] !== 1'b1)
         fail("new victim used bit not set");
      // Two idle ticks trigger the T1 used-bit sweep; unlocked used bits
      // clear, then the next fill chooses lowest unused slot 0 again.
      tick; tick;
      if (dut_d.core.tlb_entry_used[2] !== 1'b1)
         fail("T1 sweep cleared locked entry 2 used bit");
      if (dut_d.core.tlb_entry_used[1] !== 1'b0)
         fail("T1 idle sweep did not clear unlocked used bit 1");
      fill_d(35'h00f100000, 13'd1, 3'd1, 1'b0, 3'b000, 1'b0, 1'b1, 43'h0deadbeef02);
      if (dut_d.core.tte_data_ram[0] !== 43'h0deadbeef02)
         fail("post-sweep replacement did not choose slot 0");
      if (dut_d.core.tte_data_ram[2] !== (43'h1000 + 2))
         fail("locked slot 2 corrupted on post-sweep replacement");

      // ---------------- 3. duplicate/overlap fill suppression ----------------
      reset_d;
      fill_d(35'h000080000, 13'd5, 3'd3, 1'b0, 3'b000, 1'b0, 1'b1, 43'h0aaaa000001);
      fill_d(35'h000080000, 13'd5, 3'd3, 1'b0, 3'b000, 1'b0, 1'b1, 43'h0aaaa000002);
      if (!dut_d.core.tlb_entry_vld[0] ||
          dut_d.core.tte_data_ram[0] !== 43'h0aaaa000002)
         fail("duplicate fill did not update slot 0 in place");
      if (dut_d.core.tlb_entry_vld[1])
         fail("duplicate fill allocated a second slot");
      // Overlapping 4M mapping then 8K subpage: replace in place, no multi-hit.
      fill_d(35'h000002000, 13'd5, 3'd3, 1'b0, 3'b011, 1'b0, 1'b1, 43'h0bbbb000001);
      fill_d(35'h000002001, 13'd5, 3'd3, 1'b0, 3'b000, 1'b0, 1'b1, 43'h0cccc000001);
      if (!dut_d.core.tlb_entry_vld[1] && dut_d.core.tlb_entry_vld[2])
         fail("unexpected slot placement for overlap fill");
      if (dut_d.core.tte_data_ram[1] !== 43'h0cccc000001)
         fail("overlap fill did not replace old 4M entry in place");
      // 4M key must now miss; 8K key must hit unique.
      cam_lookup_d(35'h000002000, 13'd5, 3'd3, 1'b0, hit);
      if (hit) fail("old 4M overlap entry still CAM-hits");
      cam_lookup_d(35'h000002001, 13'd5, 3'd3, 1'b0, hit);
      if (!hit) fail("new 8K overlap entry does not CAM-hit");

      // ---------------- 4. software write priority over hardware fill ----------------
      reset_d;
      clr_d;
      d_hw_fill_vld = 1'b1;
      d_hw_fill_va = 35'h000200000;
      d_hw_fill_tag = mk_tag(3'd1, 1'b0, 35'h000200000, 13'd2, 3'b000, 1'b0, 1'b1);
      d_hw_fill_data = 43'h0ffffffffff;
      d_wr_vld = 1'b1; d_rw_idx_vld = 1'b1; d_rw_idx = 6'd5;
      d_wr_tag = mk_tag(3'd1, 1'b0, 35'h000300000, 13'd2, 3'b000, 1'b0, 1'b1);
      d_wr_data = 43'h0123456789a;
      tick;
      clr_d;
      if (!dut_d.core.tlb_entry_vld[5] ||
          dut_d.core.tte_data_ram[5] !== 43'h0123456789a)
         fail("software indexed write did not win over hw fill");
      if (dut_d.core.tlb_entry_vld[0])
         fail("hw fill wrote together with software indexed write");

      // ---------------- 5. concurrent CAM lookup + fill (different entry) ----------------
      reset_d;
      fill_d(35'h000400000, 13'd4, 3'd2, 1'b0, 3'b000, 1'b0, 1'b1, 43'h01111111111);
      clr_d;
      d_cam_vld = 1'b1; d_cam_key = mk_key(35'h000400000, 1'b0); d_cam_pid = 3'd2; d_ctxt = 13'd4;
      d_hw_fill_vld = 1'b1; d_hw_fill_va = 35'h000500000;
      d_hw_fill_tag = mk_tag(3'd2, 1'b0, 35'h000500000, 13'd4, 3'b000, 1'b0, 1'b1);
      d_hw_fill_data = 43'h02222222222;
      tick;
      if (!d_cam_hit) fail("concurrent lookup A lost hit during fill B");
      clr_d;
      tick;
      if (d_rd_data_o !== 43'h01111111111)
         fail("concurrent lookup A did not return pre-fill data");
      cam_lookup_d(35'h000500000, 13'd4, 3'd2, 1'b0, hit);
      if (!hit) fail("concurrent fill B not visible to next CAM lookup");

      // ---------------- 6. concurrent lookup of duplicate-updated entry ----------------
      reset_d;
      fill_d(35'h000600000, 13'd4, 3'd2, 1'b0, 3'b000, 1'b0, 1'b1, 43'h03333333333);
      clr_d;
      d_cam_vld = 1'b1; d_cam_key = mk_key(35'h000600000, 1'b0); d_cam_pid = 3'd2; d_ctxt = 13'd4;
      d_hw_fill_vld = 1'b1; d_hw_fill_va = 35'h000600000;
      d_hw_fill_tag = mk_tag(3'd2, 1'b0, 35'h000600000, 13'd4, 3'b000, 1'b0, 1'b1);
      d_hw_fill_data = 43'h04444444444;
      tick;
      if (!d_cam_hit) fail("concurrent duplicate lookup lost hit flag");
      clr_d;
      tick;
      if (d_rd_data_o !== 43'h03333333333)
         fail("concurrent duplicate lookup did not return old data");
      if (dut_d.core.tte_data_ram[0] !== 43'h04444444444)
         fail("duplicate fill did not land new data");
      cam_lookup_d(35'h000600000, 13'd4, 3'd2, 1'b0, hit);
      if (!hit) fail("updated duplicate entry no longer hits");

      // ---------------- 7. demap-all respects locked entries ----------------
      reset_d;
      fill_d(35'h000700000, 13'd9, 3'd4, 1'b0, 3'b000, 1'b1, 1'b1, 43'h05555555555);
      fill_d(35'h000800000, 13'd9, 3'd4, 1'b0, 3'b000, 1'b0, 1'b1, 43'h06666666666);
      clr_d;
      d_demap = 1'b1; d_demap_auto = 1'b0; d_demap_all = 1'b1;
      d_demap_key = {20'd0, 1'b0, 6'd0, 1'b0, 6'd0, 1'b0, 3'd0, 1'b0, 1'b1, 1'b0};
      d_cam_pid = 3'd4; d_ctxt = 13'd0;
      tick;
      clr_d;
      tick;
      if (!dut_d.core.tlb_entry_vld[0])
         fail("demap-all evicted locked entry");
      if (dut_d.core.tlb_entry_vld[1])
         fail("demap-all failed to clear unlocked entry");

      // ---------------- 8. all-used with LAST locked: never overwrite lock ----------------
      reset_d;
      for (idx = 0; idx < NENT; idx = idx + 1) begin
         fill_d(35'h000110000 + (idx << 13), 13'd1, 3'd1, 1'b0, 3'b000,
                (idx == LAST), 1'b1, {10'd0, idx[31:0]} + 43'h2000);
      end
      if (!dut_d.core.tlb_entry_vld[LAST] || !dut_d.core.tlb_entry_locked[LAST])
         fail("last entry was not filled/locked in all-used-last setup");
      clr_d;
      d_hw_fill_vld = 1'b1; d_hw_fill_va = 35'h00f200000;
      d_hw_fill_tag = mk_tag(3'd1, 1'b0, 35'h00f200000, 13'd1, 3'b000, 1'b0, 1'b1);
      d_hw_fill_data = 43'h0badb0b0001;
      #1;
      if (d_hw_fill_commit !== 1'b1 || d_hw_fill_reject !== 1'b0)
         fail("all-used with last locked should commit an unlocked fallback");
      tick;
      clr_d;
      if (dut_d.core.tte_data_ram[0] !== 43'h0badb0b0001)
         fail("all-used with last locked did not choose unlocked slot 0");
      if (!dut_d.core.tlb_entry_vld[LAST] ||
          !dut_d.core.tlb_entry_locked[LAST] ||
          dut_d.core.tte_data_ram[LAST] !== (43'h2000 + LAST))
         fail("all-used replacement overwrote locked last slot");

      // ---------------- 9. all entries locked: reject hardware fill ----------------
      reset_d;
      for (idx = 0; idx < NENT; idx = idx + 1) begin
         fill_d(35'h000120000 + (idx << 13), 13'd1, 3'd1, 1'b0, 3'b000,
                1'b1, 1'b1, {10'd0, idx[31:0]} + 43'h3000);
      end
      for (idx = 0; idx < NENT; idx = idx + 1) begin
         if (!dut_d.core.tlb_entry_locked[idx])
            fail("all-locked setup did not lock every entry");
      end
      clr_d;
      d_hw_fill_vld = 1'b1; d_hw_fill_va = 35'h00f300000;
      d_hw_fill_tag = mk_tag(3'd1, 1'b0, 35'h00f300000, 13'd1, 3'b000, 1'b0, 1'b1);
      d_hw_fill_data = 43'h0badb0b0002;
      #1;
      if (d_hw_fill_commit !== 1'b0 || d_hw_fill_reject !== 1'b1)
         fail("all-locked TLB did not reject hardware fill");
      tick;
      clr_d;
      if (!dut_d.core.tlb_entry_vld[0] || !dut_d.core.tlb_entry_locked[0] ||
          dut_d.core.tte_data_ram[0] !== 43'h3000)
         fail("rejected all-locked fill modified slot 0");
      if (!dut_d.core.tlb_entry_vld[LAST] || !dut_d.core.tlb_entry_locked[LAST] ||
          dut_d.core.tte_data_ram[LAST] !== (43'h3000 + LAST))
         fail("rejected all-locked fill modified last slot");

      // ---------------- 10. overlap against locked entry: reject, preserve lock ----------------
      reset_d;
      fill_d(35'h000080000, 13'd5, 3'd3, 1'b0, 3'b000, 1'b1, 1'b1, 43'h0aaaa000010);
      clr_d;
      d_hw_fill_vld = 1'b1; d_hw_fill_va = 35'h000080000;
      d_hw_fill_tag = mk_tag(3'd3, 1'b0, 35'h000080000, 13'd5, 3'b000, 1'b0, 1'b1);
      d_hw_fill_data = 43'h0cccc000020;
      #1;
      if (d_hw_fill_commit !== 1'b0 || d_hw_fill_reject !== 1'b1)
         fail("overlap fill against locked entry was not rejected");
      tick;
      clr_d;
      if (!dut_d.core.tlb_entry_vld[0] || !dut_d.core.tlb_entry_locked[0] ||
          dut_d.core.tte_data_ram[0] !== 43'h0aaaa000010)
         fail("overlap fill against locked entry modified locked entry");

      if (errors == 0)
         $display("TSB TLB FILL PASS: T1 replacement/locked/used + separate D/I + duplicate/overlap + software priority + concurrent lookup (%0d entries)",
                  NENT);
      else
         $display("TSB TLB FILL FAIL: errors=%0d", errors);
      $finish;
   end

   initial begin
      repeat (20000) @(posedge rclk);
      $display("TSB TLB FILL FAIL: timeout");
      $finish;
   end
endmodule
