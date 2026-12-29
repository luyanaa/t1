`timescale 1ns/1ps
module tb_soc_fpga_gl_reset;
   reg clk = 1'b0;
   reg reset_l = 1'b0;
   wire [5:0] led;
   integer core_edges = 0;
   integer base_edges;
   integer ri;

   always #5 clk = ~clk;
   t1_soc_fpga_top dut (.clk(clk), .reset_l(reset_l), .led(led));
   always @(posedge dut.core_clk) core_edges = core_edges + 1;

   initial begin
      repeat (20) @(posedge clk);
      if (core_edges == 0) begin
         $display("GL RESET FAIL: mapped core_clk stopped during cold reset");
         $finish;
      end
      if (dut.\soc.arst_sync [0] !== 1'b0) begin
         $display("GL RESET FAIL: mapped reset synchronizer not asserted cold");
         $finish;
      end
      for (ri = 0; ri < 3; ri = ri + 1) begin
         reset_l = 1'b1;
         repeat (200) @(posedge clk);
         if (dut.\soc.arst_sync [0] !== 1'b1) begin
            $display("GL RESET FAIL: mapped reset not released hot %0d", ri);
            $finish;
         end
         reset_l = 1'b0;
         base_edges = core_edges;
         repeat (12) @(posedge clk);
         if (core_edges <= base_edges) begin
            $display("GL RESET FAIL: mapped core_clk stopped during hot reset %0d", ri);
            $finish;
         end
         if (dut.\soc.arst_sync [0] !== 1'b0) begin
            $display("GL RESET FAIL: mapped reset not asserted hot %0d", ri);
            $finish;
         end
      end
      reset_l = 1'b1;
      repeat (10) @(posedge clk);
      if (dut.\soc.arst_sync [0] !== 1'b1) begin
         $display("GL RESET FAIL: mapped reset not released after final reset");
         $finish;
      end
      $display("GL RESET PASS: mapped netlist cold/hot/repeated reset core_clk+sync edges=%0d", core_edges);
      $finish;
   end
endmodule
