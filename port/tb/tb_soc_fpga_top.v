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

   t1_soc_fpga_top dut (
      .clk     (clk),
      .reset_l (reset_l),
      .led     (led)
   );

   initial begin
      repeat (20) @(posedge clk);
      reset_l = 1'b1;
      $display("SOC FPGA TOP: reset released at %0t", $time);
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
