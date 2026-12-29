// =====================================================================
// port/tb/tb_soc_fpga_top.v - round-38 full-SoC FPGA wrapper simulation.
// Exercises t1_soc_fpga_top (t1_soc_top with ECC_POLICY=ECC_NONE and
// the on-chip AXI line-RAM stub) through the complete boot image:
// LEDs report pass (led[3]=0 active-low) or fail (led[4]=0), or fatal.
// =====================================================================
`timescale 1ns/1ps

module tb_soc_fpga_top;
   reg clk = 1'b0;
   reg reset_l = 1'b0;
   always #5 clk = ~clk;

   wire [5:0] led;
   integer core_edges = 0;
   integer base_edges;
   integer ri;

   t1_soc_fpga_top dut (
      .clk     (clk),
      .reset_l (reset_l),
      .led     (led)
   );

   // Count generated core-clock edges to verify the divider keeps
   // running through cold and hot reset pulses (required by the
   // --sync-reset board synthesis flow).
   always @(posedge dut.core_clk)
      core_edges = core_edges + 1;

   initial begin
      // Cold start: reset_l held low from time 0; core_clk must run and
      // reset the SoC even while reset is asserted.
      repeat (20) @(posedge clk);
      if (core_edges == 0) begin
         $display("SOC FPGA TOP FAIL: core_clk stopped during cold reset");
         $finish;
      end
      if (dut.soc.cmp_arst_l !== 1'b0) begin
         $display("SOC FPGA TOP FAIL: SoC reset not asserted during cold reset");
         $finish;
      end

      // Repeated hot resets: let the SoC run briefly, then assert reset
      // low for >2 core_clk edges and verify core_clk continues toggling
      // so synchronous reset can capture/release.
      for (ri = 0; ri < 3; ri = ri + 1) begin
         reset_l = 1'b1;
         repeat (200) @(posedge clk);
         reset_l = 1'b0;
         base_edges = core_edges;
         repeat (12) @(posedge clk);
         if (core_edges <= base_edges) begin
            $display("SOC FPGA TOP FAIL: core_clk stopped during hot reset %0d", ri);
            $finish;
         end
         if (dut.soc.cmp_arst_l !== 1'b0) begin
            $display("SOC FPGA TOP FAIL: SoC reset not asserted during hot reset %0d", ri);
            $finish;
         end
      end

      reset_l = 1'b1;
      $display("SOC FPGA TOP: cold/hot/repeated reset clock checks passed; reset released at %0t", $time);
   end

   always @(posedge clk) begin
      if (reset_l && led[4] === 1'b0) begin
         $display("SOC FPGA TOP FAIL: fail LED lit led=%b", led);
         $finish;
      end
      if (reset_l && led[3] === 1'b0) begin
         $display("SOC FPGA TOP PASS: boot status LED lit led=%b", led);
         $finish;
      end
      if (reset_l && led[1] === 1'b0) begin
         $display("SOC FPGA TOP FAIL: soc_fatal LED lit led=%b", led);
         $finish;
      end
   end

   initial begin
      repeat (200000) @(posedge clk);
      $display("SOC FPGA TOP FAIL: timeout led=%b", led);
      $finish;
   end
endmodule
