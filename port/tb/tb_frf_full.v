// =====================================================================
// port/tb/tb_frf_full.v - FRF full-address read/write coverage plus
// collision / freeze / output-zero contract checks.
//
// Port-level only (no hierarchical array probes), so the same bench can
// run against the behavioral RTL core, the FPGA inference model, and a
// post-synthesis tech-mapped netlist with a primitive simulation model.
// =====================================================================
`timescale 1ns/1ps

module tb_frf_full;
   reg         rclk = 1'b0;
   reg         si = 1'b0;
   reg         se = 1'b0;
   reg         sehold = 1'b0;
   reg         rst_tri_en = 1'b0;
   reg  [1:0]  ctl_frf_wen = 2'b00;
   reg         ctl_frf_ren = 1'b0;
   reg  [77:0] dp_frf_data = 78'b0;
   reg  [6:0]  ctl_frf_addr = 7'b0;

   wire        so;
   wire [77:0] frf_dp_data;

   t1mem_frf_core dut (
      .so            (so),
      .frf_dp_data   (frf_dp_data),
      .rclk          (rclk),
      .si            (si),
      .se            (se),
      .sehold        (sehold),
      .rst_tri_en    (rst_tri_en),
      .ctl_frf_wen   (ctl_frf_wen),
      .ctl_frf_ren   (ctl_frf_ren),
      .dp_frf_data   (dp_frf_data),
      .ctl_frf_addr  (ctl_frf_addr)
   );

   integer errors = 0;
   integer cycle = 0;
   integer addr;
   reg [38:0] exp_even, exp_odd, new_even, new_odd;
   reg [77:0] exp_pair;

   task fail;
      input [8*100-1:0] msg;
      begin
         errors = errors + 1;
         $display("FRF FULL FAIL: %0s (cycle=%0d)", msg, cycle);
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

   task clr;
      begin
         ctl_frf_wen   = 2'b00;
         ctl_frf_ren   = 1'b0;
         ctl_frf_addr  = 7'b0;
         dp_frf_data   = 78'b0;
      end
   endtask

   // Deterministic per-address 39-bit pattern with both 0/1 in every bit
   // position as addr sweeps 0..127; even/odd halves use different salts.
   function [38:0] pat39;
      input [6:0] a;
      input       salt;
      reg   [6:0] b;
      begin
         b = salt ? ~a : a;
         pat39 = {b[3:0] ^ 4'hA, b ^ 7'h55, ~b, b ^ 7'h2A, ~b, b};
      end
   endfunction

   function [38:0] pat39b;
      input [6:0] a;
      input       salt;
      reg   [6:0] b;
      begin
         b = salt ? ~a : a;
         pat39b = {~b[3:0], ~b ^ 7'h33, b ^ 7'h0F, ~b ^ 7'h66, b, ~b};
      end
   endfunction

   task write_one;
      input [6:0]  ad;
      input [1:0]  we;
      input [77:0] data;
      begin
         clr;
         ctl_frf_addr = ad;
         ctl_frf_wen  = we;
         dp_frf_data  = data;
         tick;              // capture input into d1
         clr;
         tick;              // d1 write lands in the array; output idle
      end
   endtask

   task read_check;
      input [6:0]  ad;
      input [77:0] exp;
      input [8*48-1:0] tag;
      begin
         clr;
         ctl_frf_addr = ad;
         ctl_frf_ren  = 1'b1;
         tick;              // capture read request
         clr;
         tick;              // output register captures read data
         if (frf_dp_data !== exp) begin
            $display("FRF FULL FAIL: %0s addr=%0d got=%h exp=%h (cycle=%0d)",
                     tag, ad, frf_dp_data, exp, cycle);
            errors = errors + 1;
         end
      end
   endtask

   initial begin
      // initial state
      clr;
      rst_tri_en = 1'b0;
      sehold = 1'b0;
      se = 1'b0; si = 1'b0;
      tick;
      if (frf_dp_data !== 78'b0)
         fail("output not zero after initial idle tick");
      if (so !== 1'b0)
         fail("scan output not tied zero");

      // ---- 1. Full 128-entry pair write, both halves, then read back ----
      for (addr = 0; addr < 128; addr = addr + 1) begin
         exp_even = pat39(addr[6:0], 1'b0);
         exp_odd  = pat39(addr[6:0], 1'b1);
         write_one(addr[6:0], 2'b11, {exp_odd, exp_even});
      end
      for (addr = 0; addr < 128; addr = addr + 1) begin
         exp_even = pat39(addr[6:0], 1'b0);
         exp_odd  = pat39(addr[6:0], 1'b1);
         read_check(addr[6:0], {exp_odd, exp_even}, "full_pair");
      end

      // ---- 2. Even-half-only overwrite on every address ----
      for (addr = 0; addr < 128; addr = addr + 1) begin
         new_even = pat39b(addr[6:0], 1'b0);
         write_one(addr[6:0], 2'b01, {39'd0, new_even});
      end
      for (addr = 0; addr < 128; addr = addr + 1) begin
         exp_even = pat39b(addr[6:0], 1'b0);
         exp_odd  = pat39(addr[6:0], 1'b1);
         read_check(addr[6:0], {exp_odd, exp_even}, "even_only");
      end

      // ---- 3. Odd-half-only overwrite on every address ----
      for (addr = 0; addr < 128; addr = addr + 1) begin
         new_odd = pat39b(addr[6:0], 1'b1);
         write_one(addr[6:0], 2'b10, {new_odd, 39'd0});
      end
      for (addr = 0; addr < 128; addr = addr + 1) begin
         exp_even = pat39b(addr[6:0], 1'b0);
         exp_odd  = pat39b(addr[6:0], 1'b1);
         read_check(addr[6:0], {exp_odd, exp_even}, "odd_only");
      end

      // ---- 4. ren&wen collision: output zero, write suppressed ----
      exp_even = pat39b(7'd5, 1'b0);
      exp_odd  = pat39b(7'd5, 1'b1);
      write_one(7'd5, 2'b11, {exp_odd, exp_even});
      // issue read+write to address 5; next posedge must suppress write and
      // resolve output to zero (FPGA model / RTL_FF_POR_INIT contract).
      clr;
      ctl_frf_addr = 7'd5;
      ctl_frf_wen  = 2'b11;
      ctl_frf_ren  = 1'b1;
      dp_frf_data  = {pat39(7'd5, 1'b1), pat39(7'd5, 1'b0)};
      tick;              // capture collision request
      clr;
      tick;              // collision cycle
      if (frf_dp_data !== 78'b0)
         fail("ren&wen collision output not zero");
      read_check(7'd5, {exp_odd, exp_even}, "collision_write_suppressed");

      // ---- 5. sehold freeze of captured read control/data ----
      write_one(7'd20, 2'b11, {pat39(7'd20, 1'b1), pat39(7'd20, 1'b0)});
      write_one(7'd21, 2'b11, {pat39(7'd21, 1'b1), pat39(7'd21, 1'b0)});
      clr;
      ctl_frf_addr = 7'd20; ctl_frf_ren = 1'b1;
      tick;              // capture read 20
      sehold = 1'b1;
      ctl_frf_addr = 7'd21; ctl_frf_ren = 1'b1; // live change ignored
      tick;              // output 20 (d1 held)
      if (frf_dp_data !== {pat39(7'd20, 1'b1), pat39(7'd20, 1'b0)})
         fail("sehold read did not hold address 20");
      tick;
      if (frf_dp_data !== {pat39(7'd20, 1'b1), pat39(7'd20, 1'b0)})
         fail("sehold read changed on second held cycle");
      sehold = 1'b0;
      clr;
      tick;              // capture idle, output still held d1=20
      tick;              // output zero from idle d1
      if (frf_dp_data !== 78'b0)
         fail("idle output not zero after sehold release");

      // sehold write freeze: captured C/data must land; live E change ignored
      exp_even = pat39(7'd30, 1'b0);
      exp_odd  = pat39(7'd30, 1'b1);
      write_one(7'd30, 2'b11, {exp_odd, exp_even});
      exp_even = pat39(7'd31, 1'b0);
      exp_odd  = pat39(7'd31, 1'b1);
      write_one(7'd31, 2'b11, {exp_odd, exp_even});
      clr;
      ctl_frf_addr = 7'd30; ctl_frf_wen = 2'b11;
      dp_frf_data = {pat39b(7'd30, 1'b1), pat39b(7'd30, 1'b0)};
      tick;              // capture write 30
      sehold = 1'b1;
      ctl_frf_addr = 7'd31; ctl_frf_wen = 2'b11;
      dp_frf_data = {pat39b(7'd31, 1'b1), pat39b(7'd31, 1'b0)};
      tick;              // write 30 lands, d1 recirculates 30
      clr;               // live clear ignored while sehold
      tick;              // write 30 again
      sehold = 1'b0;
      clr;
      tick; tick;
      read_check(7'd30, {pat39b(7'd30, 1'b1), pat39b(7'd30, 1'b0)},
                 "sehold_write_held_30");
      read_check(7'd31, {pat39(7'd31, 1'b1), pat39(7'd31, 1'b0)},
                 "sehold_write_31_unchanged");

      // ---- 6. rst_tri_en gates writes only, not reads ----
      exp_even = pat39(7'd40, 1'b0);
      exp_odd  = pat39(7'd40, 1'b1);
      write_one(7'd40, 2'b11, {exp_odd, exp_even});
      rst_tri_en = 1'b1;
      clr;
      ctl_frf_addr = 7'd40; ctl_frf_wen = 2'b11;
      dp_frf_data = {pat39b(7'd40, 1'b1), pat39b(7'd40, 1'b0)};
      tick;              // capture write with tri=1
      clr;
      tick;              // write suppressed
      // read still works while tri high
      read_check(7'd40, {exp_odd, exp_even}, "tri_high_read_old");
      rst_tri_en = 1'b0;
      clr; tick; tick;
      write_one(7'd40, 2'b11, {pat39b(7'd40, 1'b1), pat39b(7'd40, 1'b0)});
      read_check(7'd40, {pat39b(7'd40, 1'b1), pat39b(7'd40, 1'b0)},
                 "tri_low_write_allowed");

      // ---- 7. idle / write-only output is zero ----
      clr;
      ctl_frf_addr = 7'd40; ctl_frf_wen = 2'b11;
      dp_frf_data = {pat39(7'd40, 1'b1), pat39(7'd40, 1'b0)};
      tick;
      clr; tick;
      if (frf_dp_data !== 78'b0)
         fail("write-only output not zero");
      read_check(7'd40, {pat39(7'd40, 1'b1), pat39(7'd40, 1'b0)},
                 "post_write_only_readback");

      if (errors == 0)
         $display("FRF FULL PASS: 128-address pair/even/odd coverage + collision/sehold/rst_tri_en/hold zero/readback checks");
      else
         $display("FRF FULL FAIL: errors=%0d", errors);
      $finish;
   end
endmodule
