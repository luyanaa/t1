// =====================================================================
// port/tb/tb_sctag_vuad_hi.v - focused unit test for sctag_vuad_hi
// (target-only VUAD high-way sidecar: ways 12..15 used/alloc/valid/dirty).
//
// Standalone compile (only sctag_vuad_hi.v + this bench):
//   iverilog -g2005 -I port/build/sparc-smt4-fpu1/l2_16way \
//     -I design/sys/iop/include -s tb_sctag_vuad_hi \
//     -o .../tb_vuad_hi.vvp design/sys/iop/sctag/rtl/sctag_vuad_hi.v \
//     port/tb/tb_sctag_vuad_hi.v
//
// Parity convention (computed at write time in the RTL):
//   used_par  = ^used[3:0]     alloc_par = ^alloc[3:0]
//   valid_par = ^valid[3:0]    dirty_par = ^dirty[3:0]
// i.e. a plain XOR reduction over the 4-bit vector, stored with the data.
//
// The bench models the sctag.v sidecar write strobes exactly:
//   normal UA write  = vuad_array_wr_en0_c4 & ~(bistordiag_wr_ua_c4 & ~bank)
//   normal VD write  = vuad_array_wr_en1_c4 & ~(bistordiag_wr_vd_c4 & ~bank)
//   hi-bank UA diag  = bistordiag_wr_ua_c4 & bank
//   hi-bank VD diag  = bistordiag_wr_vd_c4 & bank
// =====================================================================
`timescale 1ns/1ps

module tb_sctag_vuad_hi;

   reg clk = 1'b0;
   reg arst_l = 1'b0;
   always #5 clk = ~clk;

   reg         sehold = 1'b0;
   reg  [9:0]  rd_addr1 = 10'd0;
   reg  [9:0]  rd_addr2 = 10'd0;
   reg         rd_addr_sel = 1'b0;
   reg         array_rd_en = 1'b0;
   reg  [9:0]  wr_addr = 10'd0;

   // Raw sctag.v write controls and the derived sidecar strobes.
   reg         raw_wr_en0 = 1'b0;
   reg         raw_wr_en1 = 1'b0;
   reg         raw_bist_ua = 1'b0;
   reg         raw_bist_vd = 1'b0;
   reg         raw_bank = 1'b0;

   wire        dut_wr_en_ua   = raw_wr_en0 & ~(raw_bist_ua & ~raw_bank);
   wire        dut_wr_en_vd   = raw_wr_en1 & ~(raw_bist_vd & ~raw_bank);
   wire        dut_hi_diag_ua = raw_bist_ua & raw_bank;
   wire        dut_hi_diag_vd = raw_bist_vd & raw_bank;

   reg  [3:0]  used_hi_c4 = 4'd0;
   reg  [3:0]  alloc_hi_c4 = 4'd0;
   reg  [3:0]  valid_hi_c4 = 4'd0;
   reg  [3:0]  dirty_hi_c4 = 4'd0;
   reg  [3:0]  diag_used_hi_c4 = 4'd0;
   reg  [3:0]  diag_alloc_hi_c4 = 4'd0;
   reg  [3:0]  diag_valid_hi_c4 = 4'd0;
   reg  [3:0]  diag_dirty_hi_c4 = 4'd0;

   wire [3:0]  used_hi_c1, alloc_hi_c1, valid_hi_c1, dirty_hi_c1;
   wire        used_par_hi_c1, alloc_par_hi_c1;
   wire        valid_par_hi_c1, dirty_par_hi_c1;

   integer errors = 0;

   function [3:0] par4;
      input [3:0] v;
      begin
         par4 = {3'b0, ^v};
      end
   endfunction

   task fail;
      input [8*80-1:0] msg;
      begin
         errors = errors + 1;
         $display("VUAD HI FAIL: %0s (t=%0t)", msg, $time);
      end
   endtask

   sctag_vuad_hi dut (
      .rclk           (clk),
      .arst_l         (arst_l),
      .sehold         (sehold),
      .rd_addr1       (rd_addr1),
      .rd_addr2       (rd_addr2),
      .rd_addr_sel    (rd_addr_sel),
      .array_rd_en    (array_rd_en),
      .wr_addr        (wr_addr),
      .wr_en_ua       (dut_wr_en_ua),
      .wr_en_vd       (dut_wr_en_vd),
      .used_hi_c4     (used_hi_c4),
      .alloc_hi_c4    (alloc_hi_c4),
      .valid_hi_c4    (valid_hi_c4),
      .dirty_hi_c4    (dirty_hi_c4),
      .hi_diag_wr_ua  (dut_hi_diag_ua),
      .hi_diag_wr_vd  (dut_hi_diag_vd),
      .diag_used_hi_c4(diag_used_hi_c4),
      .diag_alloc_hi_c4(diag_alloc_hi_c4),
      .diag_valid_hi_c4(diag_valid_hi_c4),
      .diag_dirty_hi_c4(diag_dirty_hi_c4),
      .used_hi_c1     (used_hi_c1),
      .alloc_hi_c1    (alloc_hi_c1),
      .valid_hi_c1    (valid_hi_c1),
      .dirty_hi_c1    (dirty_hi_c1),
      .used_par_hi_c1 (used_par_hi_c1),
      .alloc_par_hi_c1(alloc_par_hi_c1),
      .valid_par_hi_c1(valid_par_hi_c1),
      .dirty_par_hi_c1(dirty_par_hi_c1)
   );

   task wr_idle;
      begin
         raw_wr_en0 = 1'b0;
         raw_wr_en1 = 1'b0;
         raw_bist_ua = 1'b0;
         raw_bist_vd = 1'b0;
         raw_bank = 1'b0;
         used_hi_c4 = 4'd0;
         alloc_hi_c4 = 4'd0;
         valid_hi_c4 = 4'd0;
         dirty_hi_c4 = 4'd0;
         diag_used_hi_c4 = 4'd0;
         diag_alloc_hi_c4 = 4'd0;
         diag_valid_hi_c4 = 4'd0;
         diag_dirty_hi_c4 = 4'd0;
      end
   endtask

   task write_normal_ua;
      input [9:0] addr;
      input [3:0] u;
      input [3:0] a;
      begin
         @(negedge clk);
         wr_idle;
         wr_addr = addr;
         raw_wr_en0 = 1'b1;
         used_hi_c4 = u;
         alloc_hi_c4 = a;
         @(posedge clk);
         @(negedge clk);
         wr_idle;
      end
   endtask

   task write_normal_vd;
      input [9:0] addr;
      input [3:0] v;
      input [3:0] d;
      begin
         @(negedge clk);
         wr_idle;
         wr_addr = addr;
         raw_wr_en1 = 1'b1;
         valid_hi_c4 = v;
         dirty_hi_c4 = d;
         @(posedge clk);
         @(negedge clk);
         wr_idle;
      end
   endtask

   // Legacy diagnostic/BIST write: array write enabled and bistordiag
   // asserted, but bank=LEGACY (0), so the sctag.v model must inhibit the
   // sidecar strobes for that half.  Data fields carry garbage to prove
   // nothing is written.
   task legacy_diag_write;
      input [9:0] addr;
      input       ua_half;
      input       vd_half;
      begin
         @(negedge clk);
         wr_idle;
         wr_addr = addr;
         raw_wr_en0 = ua_half;
         raw_wr_en1 = vd_half;
         raw_bist_ua = ua_half;
         raw_bist_vd = vd_half;
         raw_bank = 1'b0;
         used_hi_c4 = 4'hF;
         alloc_hi_c4 = 4'hF;
         valid_hi_c4 = 4'hF;
         dirty_hi_c4 = 4'hF;
         diag_used_hi_c4 = 4'hF;
         diag_alloc_hi_c4 = 4'hF;
         diag_valid_hi_c4 = 4'hF;
         diag_dirty_hi_c4 = 4'hF;
         @(posedge clk);
         @(negedge clk);
         if (ua_half && (dut_wr_en_ua !== 1'b0 || dut_hi_diag_ua !== 1'b0))
            fail("legacy write model leaked a strobe to the UA sidecar half");
         if (vd_half && (dut_wr_en_vd !== 1'b0 || dut_hi_diag_vd !== 1'b0))
            fail("legacy write model leaked a strobe to the VD sidecar half");
         wr_idle;
      end
   endtask

   // High-bank diagnostic write that also leaves a normal write pending
   // for the same half; the sidecar must let the diagnostic write win.
   task hi_diag_override_write;
      input [9:0] addr;
      input       ua_half;
      input       vd_half;
      input [3:0] nu, na, nv, nd;
      input [3:0] du, da, dv, dd;
      begin
         @(negedge clk);
         wr_idle;
         wr_addr = addr;
         raw_wr_en0 = ua_half;
         raw_wr_en1 = vd_half;
         raw_bist_ua = ua_half;
         raw_bist_vd = vd_half;
         raw_bank = 1'b1;
         used_hi_c4 = nu;
         alloc_hi_c4 = na;
         valid_hi_c4 = nv;
         dirty_hi_c4 = nd;
         diag_used_hi_c4 = du;
         diag_alloc_hi_c4 = da;
         diag_valid_hi_c4 = dv;
         diag_dirty_hi_c4 = dd;
         @(posedge clk);
         @(negedge clk);
         if (ua_half && (dut_hi_diag_ua !== 1'b1 || dut_wr_en_ua !== 1'b1))
            fail("high-bank override case did not assert both UA strobes");
         if (vd_half && (dut_hi_diag_vd !== 1'b1 || dut_wr_en_vd !== 1'b1))
            fail("high-bank override case did not assert both VD strobes");
         wr_idle;
      end
   endtask

   task read_check;
      input [9:0] a1;
      input [9:0] a2;
      input       sel;
      input       en;
      input [3:0] eu, ea, ev, ed;
      begin
         @(negedge clk);
         rd_addr1 = a1;
         rd_addr2 = a2;
         rd_addr_sel = sel;
         array_rd_en = en;
         @(posedge clk);
         #1;
         if (used_hi_c1 !== eu || alloc_hi_c1 !== ea ||
             valid_hi_c1 !== ev || dirty_hi_c1 !== ed ||
             used_par_hi_c1 !== (par4(eu) != 4'd0) ||
             alloc_par_hi_c1 !== (par4(ea) != 4'd0) ||
             valid_par_hi_c1 !== (par4(ev) != 4'd0) ||
             dirty_par_hi_c1 !== (par4(ed) != 4'd0)) begin
            errors = errors + 1;
            $display("VUAD HI FAIL: read a1=%h a2=%h sel=%b en=%b got u=%b a=%b v=%b d=%b pu=%b pa=%b pv=%b pd=%b exp u=%b a=%b v=%b d=%b (t=%0t)",
                     a1, a2, sel, en,
                     used_hi_c1, alloc_hi_c1, valid_hi_c1, dirty_hi_c1,
                     used_par_hi_c1, alloc_par_hi_c1, valid_par_hi_c1, dirty_par_hi_c1,
                     eu, ea, ev, ed, $time);
         end
      end
   endtask

   initial begin
      wr_idle;
      repeat (2) @(posedge clk);
      @(negedge clk);
      arst_l = 1'b1;

      // -----------------------------------------------------------------
      // 1. NORMAL WRITE: UA used/alloc round-trip with recomputed parity.
      // -----------------------------------------------------------------
      write_normal_ua(10'h012, 4'b1011, 4'b0110);
      read_check(10'h012, 10'h000, 1'b1, 1'b1,
                 4'b1011, 4'b0110, 4'b0000, 4'b0000);

      // -----------------------------------------------------------------
      // 2. NO-CLOBBER: legacy diagnostic/BIST write must leave the high
      //    ways (data AND parity) completely unchanged.
      // -----------------------------------------------------------------
      write_normal_vd(10'h012, 4'b1101, 4'b0010);
      legacy_diag_write(10'h012, 1'b1, 1'b1);
      read_check(10'h012, 10'h000, 1'b1, 1'b1,
                 4'b1011, 4'b0110, 4'b1101, 4'b0010);

      // -----------------------------------------------------------------
      // 3. HIGH-BANK DIAGNOSTIC WRITE: fault injection overrides a pending
      //    normal write and stores exactly the injected vectors + parity.
      // -----------------------------------------------------------------
      hi_diag_override_write(10'h012, 1'b1, 1'b1,
                             4'b0001, 4'b0010, 4'b0100, 4'b1000,
                             4'b1101, 4'b0011, 4'b1010, 4'b0101);
      read_check(10'h012, 10'h000, 1'b1, 1'b1,
                 4'b1101, 4'b0011, 4'b1010, 4'b0101);

      // -----------------------------------------------------------------
      // 4. UA and VD halves are independent.
      // -----------------------------------------------------------------
      write_normal_ua(10'h101, 4'b1001, 4'b0111);
      write_normal_vd(10'h101, 4'b1100, 4'b0001);
      read_check(10'h101, 10'h000, 1'b1, 1'b1,
                 4'b1001, 4'b0111, 4'b1100, 4'b0001);

      write_normal_ua(10'h101, 4'b0010, 4'b0100);
      read_check(10'h101, 10'h000, 1'b1, 1'b1,
                 4'b0010, 4'b0100, 4'b1100, 4'b0001);

      write_normal_vd(10'h101, 4'b1000, 4'b0011);
      read_check(10'h101, 10'h000, 1'b1, 1'b1,
                 4'b0010, 4'b0100, 4'b1000, 4'b0011);

      // -----------------------------------------------------------------
      // 5. arst_l low gates the read data to zero, but the stored state
      //    survives the warm reset (D5 contract).
      // -----------------------------------------------------------------
      @(negedge clk);
      arst_l = 1'b0;
      read_check(10'h101, 10'h000, 1'b1, 1'b1,
                 4'b0000, 4'b0000, 4'b0000, 4'b0000);
      @(negedge clk);
      arst_l = 1'b1;
      read_check(10'h101, 10'h000, 1'b1, 1'b1,
                 4'b0010, 4'b0100, 4'b1000, 4'b0011);

      // -----------------------------------------------------------------
      // 6. Read address selection: rd_addr_sel picks rd_addr1 vs rd_addr2;
      //    array_rd_en gates the read data.
      // -----------------------------------------------------------------
      write_normal_ua(10'h200, 4'b0111, 4'b0001);
      write_normal_vd(10'h200, 4'b1011, 4'b0100);
      write_normal_ua(10'h201, 4'b1110, 4'b1010);
      write_normal_vd(10'h201, 4'b0011, 4'b1101);

      read_check(10'h200, 10'h201, 1'b1, 1'b1,
                 4'b0111, 4'b0001, 4'b1011, 4'b0100);
      read_check(10'h200, 10'h201, 1'b0, 1'b1,
                 4'b1110, 4'b1010, 4'b0011, 4'b1101);
      read_check(10'h200, 10'h201, 1'b1, 1'b0,
                 4'b0000, 4'b0000, 4'b0000, 4'b0000);
      read_check(10'h200, 10'h201, 1'b0, 1'b1,
                 4'b1110, 4'b1010, 4'b0011, 4'b1101);

      if (errors == 0)
         $display("VUAD HI PASS: normal write/parity + legacy no-clobber + hi-bank diag override + UA/VD independence + arst_l warm reset + read mux/gating");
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
