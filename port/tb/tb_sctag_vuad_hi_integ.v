// =====================================================================
// port/tb/tb_sctag_vuad_hi_integ.v - integrated high-way VUAD bench.
//
// Instantiates sctag_ua_dp + sctag_vd_dp + sctag_vuad_hi together (target
// 16-way geometry) and exercises the real diagnostic write/read path:
//   bistordiag_*_data -> ua_dp/vd_dp high-bank slice -> sidecar -> read
//   back through ua_dp/vd_dp diag_rd_*_out with vuad_hi_bank_c2 asserted.
//
// This catches the wrong-slice class of bug: the internal 26-bit word is
// built with distinct used/alloc/valid/dirty patterns and parity bits so
// the correct high-bank slice [16:13] differs from the old [15:12] slice,
// and the full 26-bit read-back word is compared bit for bit.
//
// It also checks:
//  - supplied diagnostic parity round-trips (parity fault injection);
//  - functional writes store the legacy 16-way array parity (XOR over all
//    16 ways), not the high-nibble XOR;
//  - the high-bank diagnostic read honours the C6 write-data forwarding
//    bypass (sel_*_wr_data_byp).
//
// Standalone compile:
//   iverilog -g2005 -DRTL_ANY_POR_INIT \
//     -I port/build/sparc-smt4-fpu1/l2_16way \
//     -I design/sys/iop/sctag/rtl -I design/sys/iop/include \
//     -s tb_sctag_vuad_hi_integ -o .../tb_vuad_hi_integ.vvp \
//     design/sys/iop/sctag/rtl/sctag_ua_dp.v \
//     design/sys/iop/sctag/rtl/sctag_vd_dp.v \
//     design/sys/iop/sctag/rtl/sctag_vuad_hi.v \
//     design/sys/iop/common/rtl/swrvr_clib.v \
//     lib/m1/m1.behV port/tb/tb_sctag_vuad_hi_integ.v
// =====================================================================
`timescale 1ns/1ps

module tb_sctag_vuad_hi_integ;

   reg clk = 1'b0;
   always #5 clk = ~clk;

   reg arst_l = 1'b0;

   // ------------------------------------------------------------------
   // ua_dp inputs / outputs
   // ------------------------------------------------------------------
   reg  [15:0] ua_lru_way_sel_c3 = 16'd0;
   reg  [15:0] ua_fill_way_c3 = 16'd0;
   reg  [15:0] ua_hit_wayvld_c3 = 16'd0;
   reg  [25:0] ua_bistordiag_data = 26'd0;
   reg         ua_vuad_evict_c3 = 1'b0;
   reg         ua_wr64_inst_c3 = 1'b0;
   reg         ua_sel_c2 = 1'b0;
   reg         ua_sel_c2orc3 = 1'b0;
   reg         ua_sel_c4 = 1'b0;
   reg         ua_sel_rd = 1'b0;
   reg         ua_sel_c2_d1 = 1'b0;
   reg         ua_bistordiag_wr_c4 = 1'b0;
   reg         ua_sel_wr_data_byp = 1'b0;
   reg         ua_alloc_set_cond_c3 = 1'b0;
   reg         ua_alloc_rst_cond_c3 = 1'b0;
   reg         ua_fbctl_vuad_bypassed_c3 = 1'b0;
   reg  [51:26] ua_array_rd_data_c1 = 26'd0;
   reg         vuad_hi_bank_c2 = 1'b0;
   reg         vuad_hi_bank_c4 = 1'b0;

   wire [51:26] ua_array_wr_data_c4;
   wire [15:0]  ua_vuad_dp_used_c2, ua_vuad_dp_alloc_c2;
   wire         ua_used_rd_parity_c2, ua_alloc_rd_parity_c2;
   wire [25:0]  diag_rd_ua_out;
   wire [3:0]   ua_hi_used_wr_c4, ua_hi_alloc_wr_c4;
   wire         ua_hi_used_wr_par_c4, ua_hi_alloc_wr_par_c4;
   wire         ua_so;

   // ------------------------------------------------------------------
   // vd_dp inputs / outputs
   // ------------------------------------------------------------------
   reg  [15:0] vd_lru_way_c3 = 16'd0;
   reg  [15:0] vd_fill_way_c3 = 16'd0;
   reg  [15:0] vd_hit_wayvld_c3 = 16'd0;
   reg  [25:0] vd_bistordiag_data = 26'd0;
   reg         vd_vuad_evict_c3 = 1'b0;
   reg         vd_wr64_inst_c3 = 1'b0;
   reg         vd_st_to_data_array_c3 = 1'b0;
   reg         vd_sel_c2 = 1'b0;
   reg         vd_sel_c2orc3 = 1'b0;
   reg         vd_sel_c4 = 1'b0;
   reg         vd_sel_rd = 1'b0;
   reg         vd_sel_c2_d1 = 1'b0;
   reg         vd_bistordiag_wr_c4 = 1'b0;
   reg         vd_sel_wr_data_byp = 1'b0;
   reg  [25:0] vd_array_rd_data_c1 = 26'd0;

   wire [25:0] vd_array_wr_data_c4;
   wire        vd_dirty_evict_c3;
   wire [15:0] vd_vuad_dp_valid_c2;
   wire        vd_valid_rd_parity_c2, vd_dirty_rd_parity_c2;
   wire [25:0] diag_rd_vd_out;
   wire [3:0]  vd_hi_valid_wr_c4, vd_hi_dirty_wr_c4;
   wire        vd_hi_valid_wr_par_c4, vd_hi_dirty_wr_par_c4;
   wire        vd_so;

   // ------------------------------------------------------------------
   // sidecar
   // ------------------------------------------------------------------
   reg         sehold = 1'b0;
   reg  [9:0]  rd_addr1 = 10'd0;
   reg  [9:0]  rd_addr2 = 10'd0;
   reg         rd_addr_sel = 1'b0;
   reg         array_rd_en = 1'b0;
   reg  [9:0]  wr_addr = 10'd0;
   reg         wr_en_ua = 1'b0;
   reg         wr_en_vd = 1'b0;
   reg         hi_diag_wr_ua = 1'b0;
   reg         hi_diag_wr_vd = 1'b0;

   wire [3:0]  hi_used_c1, hi_alloc_c1, hi_valid_c1, hi_dirty_c1;
   wire        hi_used_par_c1, hi_alloc_par_c1;
   wire        hi_valid_par_c1, hi_dirty_par_c1;

   integer errors = 0;

   function [25:0] pack_internal;
      input [25:0] w;
      begin
         pack_internal = {w[25], w[23:12], w[24], w[11:0]};
      end
   endfunction

   function [25:0] hi_word;
      input       up;
      input       ap;
      input [3:0] unib;
      input [3:0] anib;
      begin
         hi_word = {up, ap, 8'd0, unib, 8'd0, anib};
      end
   endfunction

   function parity16;
      input [15:0] v;
      begin
         parity16 = ^v;
      end
   endfunction

   function [3:0] hi_nib;
      input [15:0] v;
      begin
         hi_nib = v[15:12];
      end
   endfunction

   task fail;
      input [8*80-1:0] msg;
      begin
         errors = errors + 1;
         $display("VUAD HI FAIL: %0s (t=%0t)", msg, $time);
      end
   endtask

   // ------------------------------------------------------------------
   // DUTs
   // ------------------------------------------------------------------
   sctag_ua_dp ua_dp (
      .rclk                  (clk),
      .si                    (1'b0),
      .se                    (1'b0),
      .so                    (ua_so),
      .lru_way_sel_c3        (ua_lru_way_sel_c3),
      .fill_way_c3           (ua_fill_way_c3),
      .hit_wayvld_c3         (ua_hit_wayvld_c3),
      .bistordiag_ua_data    (ua_bistordiag_data),
      .vuad_evict_c3         (ua_vuad_evict_c3),
      .wr64_inst_c3          (ua_wr64_inst_c3),
      .vuad_sel_c2           (ua_sel_c2),
      .vuad_sel_c2orc3       (ua_sel_c2orc3),
      .vuad_sel_c4           (ua_sel_c4),
      .vuad_sel_rd           (ua_sel_rd),
      .vuad_sel_c2_d1        (ua_sel_c2_d1),
      .bistordiag_wr_ua_c4   (ua_bistordiag_wr_c4),
      .sel_ua_wr_data_byp    (ua_sel_wr_data_byp),
      .alloc_set_cond_c3     (ua_alloc_set_cond_c3),
      .alloc_rst_cond_c3     (ua_alloc_rst_cond_c3),
      .fbctl_vuad_bypassed_c3(ua_fbctl_vuad_bypassed_c3),
      .vuad_array_rd_data_c1 (ua_array_rd_data_c1),
      .vuad_array_wr_data_c4 (ua_array_wr_data_c4),
      .vuad_dp_used_c2       (ua_vuad_dp_used_c2),
      .vuad_dp_alloc_c2      (ua_vuad_dp_alloc_c2),
      .used_rd_parity_c2     (ua_used_rd_parity_c2),
      .alloc_rd_parity_c2    (ua_alloc_rd_parity_c2),
      .diag_rd_ua_out        (diag_rd_ua_out),
      .hi_used_rd_c1         (hi_used_c1),
      .hi_alloc_rd_c1        (hi_alloc_c1),
      .vuad_hi_bank_c2       (vuad_hi_bank_c2),
      .vuad_hi_bank_c4       (vuad_hi_bank_c4),
      .hi_used_rd_par_c1     (hi_used_par_c1),
      .hi_alloc_rd_par_c1    (hi_alloc_par_c1),
      .hi_used_wr_c4         (ua_hi_used_wr_c4),
      .hi_alloc_wr_c4        (ua_hi_alloc_wr_c4),
      .hi_used_wr_par_c4     (ua_hi_used_wr_par_c4),
      .hi_alloc_wr_par_c4    (ua_hi_alloc_wr_par_c4)
   );

   sctag_vd_dp vd_dp (
      .rclk                  (clk),
      .si                    (1'b0),
      .se                    (1'b0),
      .so                    (vd_so),
      .lru_way_c3            (vd_lru_way_c3),
      .fill_way_c3           (vd_fill_way_c3),
      .hit_wayvld_c3         (vd_hit_wayvld_c3),
      .bistordiag_vd_data    (vd_bistordiag_data),
      .vuad_evict_c3         (vd_vuad_evict_c3),
      .wr64_inst_c3          (vd_wr64_inst_c3),
      .st_to_data_array_c3   (vd_st_to_data_array_c3),
      .vuad_sel_c2           (vd_sel_c2),
      .vuad_sel_c2orc3       (vd_sel_c2orc3),
      .vuad_sel_c4           (vd_sel_c4),
      .vuad_sel_rd           (vd_sel_rd),
      .vuad_sel_c2_d1        (vd_sel_c2_d1),
      .bistordiag_wr_vd_c4   (vd_bistordiag_wr_c4),
      .sel_vd_wr_data_byp    (vd_sel_wr_data_byp),
      .vuad_array_rd_data_c1 (vd_array_rd_data_c1),
      .vuad_array_wr_data_c4 (vd_array_wr_data_c4),
      .dirty_evict_c3        (vd_dirty_evict_c3),
      .vuad_dp_valid_c2      (vd_vuad_dp_valid_c2),
      .valid_rd_parity_c2    (vd_valid_rd_parity_c2),
      .dirty_rd_parity_c2    (vd_dirty_rd_parity_c2),
      .diag_rd_vd_out        (diag_rd_vd_out),
      .hi_valid_rd_c1        (hi_valid_c1),
      .hi_dirty_rd_c1        (hi_dirty_c1),
      .vuad_hi_bank_c2       (vuad_hi_bank_c2),
      .vuad_hi_bank_c4       (vuad_hi_bank_c4),
      .hi_valid_rd_par_c1    (hi_valid_par_c1),
      .hi_dirty_rd_par_c1    (hi_dirty_par_c1),
      .hi_valid_wr_c4        (vd_hi_valid_wr_c4),
      .hi_dirty_wr_c4        (vd_hi_dirty_wr_c4),
      .hi_valid_wr_par_c4    (vd_hi_valid_wr_par_c4),
      .hi_dirty_wr_par_c4    (vd_hi_dirty_wr_par_c4)
   );

   sctag_vuad_hi vuad_hi (
      .rclk              (clk),
      .arst_l            (arst_l),
      .sehold            (sehold),
      .rd_addr1          (rd_addr1),
      .rd_addr2          (rd_addr2),
      .rd_addr_sel       (rd_addr_sel),
      .array_rd_en       (array_rd_en),
      .wr_addr           (wr_addr),
      .wr_en_ua          (wr_en_ua),
      .wr_en_vd          (wr_en_vd),
      .used_hi_c4        (ua_hi_used_wr_c4),
      .alloc_hi_c4       (ua_hi_alloc_wr_c4),
      .valid_hi_c4       (vd_hi_valid_wr_c4),
      .dirty_hi_c4       (vd_hi_dirty_wr_c4),
      .used_par_hi_c4    (ua_hi_used_wr_par_c4),
      .alloc_par_hi_c4   (ua_hi_alloc_wr_par_c4),
      .valid_par_hi_c4   (vd_hi_valid_wr_par_c4),
      .dirty_par_hi_c4   (vd_hi_dirty_wr_par_c4),
      .hi_diag_wr_ua     (hi_diag_wr_ua),
      .hi_diag_wr_vd     (hi_diag_wr_vd),
      .diag_used_hi_c4   (ua_hi_used_wr_c4),
      .diag_alloc_hi_c4  (ua_hi_alloc_wr_c4),
      .diag_valid_hi_c4  (vd_hi_valid_wr_c4),
      .diag_dirty_hi_c4  (vd_hi_dirty_wr_c4),
      .diag_used_par_hi_c4 (ua_bistordiag_data[25]),
      .diag_alloc_par_hi_c4(ua_bistordiag_data[12]),
      .diag_valid_par_hi_c4(vd_bistordiag_data[25]),
      .diag_dirty_par_hi_c4(vd_bistordiag_data[12]),
      .used_hi_c1        (hi_used_c1),
      .alloc_hi_c1       (hi_alloc_c1),
      .valid_hi_c1       (hi_valid_c1),
      .dirty_hi_c1       (hi_dirty_c1),
      .used_par_hi_c1    (hi_used_par_c1),
      .alloc_par_hi_c1   (hi_alloc_par_c1),
      .valid_par_hi_c1   (hi_valid_par_c1),
      .dirty_par_hi_c1   (hi_dirty_par_c1)
   );

   // ------------------------------------------------------------------
   // Bench helpers
   // ------------------------------------------------------------------
   task set_func_path;
      input        en;
      input [15:0] fill_u, hit_u, fill_v, hit_v;
      begin
         ua_sel_rd = en;
         vd_sel_rd = en;
         ua_array_rd_data_c1 = 26'd0;
         vd_array_rd_data_c1 = 26'd0;
         ua_fill_way_c3 = fill_u;
         ua_hit_wayvld_c3 = hit_u;
         ua_alloc_set_cond_c3 = en;
         ua_alloc_rst_cond_c3 = 1'b0;
         ua_fbctl_vuad_bypassed_c3 = 1'b0;
         ua_lru_way_sel_c3 = 16'd0;
         ua_vuad_evict_c3 = 1'b0;
         ua_wr64_inst_c3 = 1'b0;
         ua_sel_c2 = 1'b0;
         ua_sel_c2orc3 = 1'b0;
         ua_sel_c4 = 1'b0;
         ua_sel_c2_d1 = 1'b0;
         vd_fill_way_c3 = fill_v;
         vd_hit_wayvld_c3 = hit_v;
         vd_lru_way_c3 = 16'd0;
         vd_vuad_evict_c3 = 1'b0;
         vd_wr64_inst_c3 = 1'b0;
         vd_st_to_data_array_c3 = en;
         vd_sel_c2 = 1'b0;
         vd_sel_c2orc3 = 1'b0;
         vd_sel_c4 = 1'b0;
         vd_sel_c2_d1 = 1'b0;
      end
   endtask

   task read_check_hi;
      input [9:0]  addr;
      input [25:0] exp_ua;
      input [25:0] exp_vd;
      begin
         @(negedge clk);
         rd_addr1 = addr;
         rd_addr2 = addr;
         rd_addr_sel = 1'b1;
         array_rd_en = 1'b1;
         vuad_hi_bank_c2 = 1'b1;
         ua_sel_wr_data_byp = 1'b0;
         vd_sel_wr_data_byp = 1'b0;
         @(posedge clk);
         @(posedge clk);
         #1;
         if (diag_rd_ua_out !== exp_ua) begin
            errors = errors + 1;
            $display("VUAD HI FAIL: UA diag read addr=%h got=%h exp=%h (t=%0t)",
                     addr, diag_rd_ua_out, exp_ua, $time);
         end
         if (diag_rd_vd_out !== exp_vd) begin
            errors = errors + 1;
            $display("VUAD HI FAIL: VD diag read addr=%h got=%h exp=%h (t=%0t)",
                     addr, diag_rd_vd_out, exp_vd, $time);
         end
      end
   endtask

   // Functional write through ua_dp/vd_dp into the sidecar.
   task func_write_sidecar;
      input [9:0]  addr;
      input [15:0] fill_u, hit_u, fill_v, hit_v;
      begin
         @(negedge clk);
         set_func_path(1'b1, fill_u, hit_u, fill_v, hit_v);
         @(posedge clk);            // E1: c4 / parity_wr_data_c4 capture
         @(negedge clk);
         wr_addr = addr;
         wr_en_ua = 1'b1;
         wr_en_vd = 1'b1;
         hi_diag_wr_ua = 1'b0;
         hi_diag_wr_vd = 1'b0;
         @(posedge clk);            // E2: sidecar stores functional data+par
         @(negedge clk);
         wr_en_ua = 1'b0;
         wr_en_vd = 1'b0;
         set_func_path(1'b0, 16'd0, 16'd0, 16'd0, 16'd0);
      end
   endtask

   // High-bank diagnostic write through ua_dp/vd_dp.
   task diag_write_sidecar;
      input [9:0]  addr;
      input [25:0] w_ua;
      input [25:0] w_vd;
      begin
         @(negedge clk);
         ua_bistordiag_data = pack_internal(w_ua);
         vd_bistordiag_data = pack_internal(w_vd);
         ua_bistordiag_wr_c4 = 1'b1;
         vd_bistordiag_wr_c4 = 1'b1;
         vuad_hi_bank_c4 = 1'b1;
         wr_addr = addr;
         wr_en_ua = 1'b0;
         wr_en_vd = 1'b0;
         hi_diag_wr_ua = 1'b1;
         hi_diag_wr_vd = 1'b1;
         @(posedge clk);
         @(negedge clk);
         ua_bistordiag_wr_c4 = 1'b0;
         vd_bistordiag_wr_c4 = 1'b0;
         vuad_hi_bank_c4 = 1'b0;
         hi_diag_wr_ua = 1'b0;
         hi_diag_wr_vd = 1'b0;
         ua_bistordiag_data = 26'd0;
         vd_bistordiag_data = 26'd0;
      end
   endtask

   reg [25:0] exp_ua_w, exp_vd_w;

   initial begin
      // Hold everything idle through a reset pulse.
      set_func_path(1'b0, 16'd0, 16'd0, 16'd0, 16'd0);
      repeat (2) @(posedge clk);
      @(negedge clk);
      arst_l = 1'b1;

      // -----------------------------------------------------------------
      // 1. FUNCTIONAL WRITE -> functional parity agreement.
      //    Legacy 16-way parity is the XOR over all 16 ways; the low 12
      //    bits are nonzero so it differs from the high-nibble XOR.
      //    fill=8001 (high nib 8, bit0=1 -> 16b parity 0, nib XOR 1)
      //    hit =4001 (high nib 4, bit0=1 -> 16b parity 0, nib XOR 1)
      // -----------------------------------------------------------------
      func_write_sidecar(10'h021, 16'h8001, 16'h4001, 16'h8001, 16'h4001);
      exp_ua_w = hi_word(parity16(16'h8001 | 16'h4001),
                         parity16(16'h4001),
                         hi_nib(16'h8001 | 16'h4001),
                         hi_nib(16'h4001));
      exp_vd_w = hi_word(parity16(16'h8001), parity16(16'h4001),
                         hi_nib(16'h8001), hi_nib(16'h4001));
      read_check_hi(10'h021, exp_ua_w, exp_vd_w);

      // -----------------------------------------------------------------
      // 2. HIGH-BANK DIAGNOSTIC WRITE -> correct slice + supplied parity.
      //    used=12'hABC (high nib C), alloc=12'h123 (nib 3),
      //    used_par=1, alloc_par=1.  Old slice [15:12] would give
      //    {used[2:0]=4, alloc_par=1} = 9 instead of C.
      //    valid=12'hDE7 (high nib 7), dirty=12'h456 (nib 6),
      //    valid_par=1, dirty_par=0.  Old slice would give E instead of 7.
      // -----------------------------------------------------------------
      diag_write_sidecar(10'h155,
                         {1'b1, 1'b1, 12'hABC, 12'h123},
                         {1'b1, 1'b0, 12'hDE7, 12'h456});
      exp_ua_w = hi_word(1'b1, 1'b1, 4'hC, 4'h3);
      exp_vd_w = hi_word(1'b1, 1'b0, 4'h7, 4'h6);
      read_check_hi(10'h155, exp_ua_w, exp_vd_w);

      // -----------------------------------------------------------------
      // 3. C6 WRITE-DATA BYPASS on the high-bank diagnostic read.
      //    Force the sidecar read output to zero (array_rd_en=0), run a
      //    functional pipeline so used/alloc/valid/dirty_wr_data_c6 hold
      //    fresh values, then assert the bypass and check the high-bank
      //    diag read returns the C6 data/parity rather than the sidecar.
      // -----------------------------------------------------------------
      @(negedge clk);
      array_rd_en = 1'b0;
      @(posedge clk);
      @(posedge clk);
      @(negedge clk);
      set_func_path(1'b1, 16'hA5A5, 16'h5A5A, 16'hC3C3, 16'h3C3C);
      vuad_hi_bank_c2 = 1'b1;
      @(posedge clk);               // E1: c4
      @(posedge clk);               // E2: c5
      @(posedge clk);               // E3: c6
      #1;
      if (diag_rd_ua_out !== 26'd0 || diag_rd_vd_out !== 26'd0)
         fail("high-bank diag read without bypass did not return sidecar zero");
      exp_ua_w = hi_word(parity16(16'hA5A5 | 16'h5A5A),
                         parity16(16'h5A5A),
                         hi_nib(16'hA5A5 | 16'h5A5A),
                         hi_nib(16'h5A5A));
      exp_vd_w = hi_word(parity16(16'hC3C3), parity16(16'h3C3C),
                         hi_nib(16'hC3C3), hi_nib(16'h3C3C));
      ua_sel_wr_data_byp = 1'b1;
      vd_sel_wr_data_byp = 1'b1;
      #1;
      if (diag_rd_ua_out !== exp_ua_w) begin
         errors = errors + 1;
         $display("VUAD HI FAIL: UA C6 bypass got=%h exp=%h (t=%0t)",
                  diag_rd_ua_out, exp_ua_w, $time);
      end
      if (diag_rd_vd_out !== exp_vd_w) begin
         errors = errors + 1;
         $display("VUAD HI FAIL: VD C6 bypass got=%h exp=%h (t=%0t)",
                  diag_rd_vd_out, exp_vd_w, $time);
      end
      @(negedge clk);
      ua_sel_wr_data_byp = 1'b0;
      vd_sel_wr_data_byp = 1'b0;
      set_func_path(1'b0, 16'd0, 16'd0, 16'd0, 16'd0);

      if (errors == 0)
         $display("VUAD HI PASS: integrated ua_dp/vd_dp/sidecar slice + supplied diag parity + functional 16-way parity + C6 bypass");
      else
         $display("VUAD HI FAIL: errors=%0d", errors);
      $finish;
   end

   initial begin
      repeat (5000) @(posedge clk);
      $display("VUAD HI FAIL: timeout");
      $finish;
   end
endmodule
