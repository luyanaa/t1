`timescale 1ns/1ps
// Post-synthesis mapped-netlist reset/initialization check.
// Verifies the free-running divider keeps core_clk alive through reset,
// that the actual downstream reset synchronizer stage arst_sync[1] and
// init_done_all assert and release correctly, and that the shared
// reset/init sequence survives repeated hot reset pulses at different
// input phases.  This complements the full-boot post-boot reset test in
// the RTL wrapper bench (mapped boot is intentionally out of scope for
// this quick netlist smoke test).
module tb_soc_fpga_gl_reset;
   reg clk = 1'b0;
   reg reset_l = 1'b0;
   wire [5:0] led;
   wire       uart_txd;
   wire [2:0] gpio_out;
   integer core_edges = 0;
   integer base_edges;
   integer ri;
   integer tmo;

   always #5 clk = ~clk;
   t1_soc_fpga_top dut (
      .clk(clk), .reset_l(reset_l),
      .uart_rxd(1'b1), .uart_txd(uart_txd),
      .gpio_in(3'b101), .gpio_out(gpio_out),
      .led(led)
   );
   always @(posedge dut.core_clk) core_edges = core_edges + 1;

   task fail;
      input [8*120-1:0] msg;
      begin
         $display("GL RESET FAIL: %0s", msg);
         $finish;
      end
   endtask

   task wait_init_done;
      input [8*80-1:0] tag;
      integer n;
      begin
         n = 0;
         while (dut.\soc.init_done_all  !== 1'b1 && n < 4000) begin
            @(posedge clk);
            n = n + 1;
         end
         if (dut.\soc.init_done_all  !== 1'b1)
            fail("mapped init_done_all did not assert");
         if (dut.\soc.arst_sync [1] !== 1'b1)
            fail("mapped arst_sync[1] did not release");
         $display("GL RESET: %0s init_done_all=1 arst_sync1=1 core_edges=%0d time=%0t",
                  tag, core_edges, $time);
      end
   endtask

   task pulse_reset;
      input integer hold_clks;
      input integer phase_ns;
      input [8*80-1:0] tag;
      begin
         if (phase_ns != 0) #(phase_ns);
         reset_l = 1'b0;
         base_edges = core_edges;
         repeat (hold_clks) @(posedge clk);
         if (core_edges <= base_edges)
            fail("mapped core_clk stopped during reset hold");
         if (dut.\soc.arst_sync [1] !== 1'b0)
            fail("mapped arst_sync[1] not asserted during reset hold");
         if (dut.\soc.init_done_all  !== 1'b0)
            fail("mapped init_done_all not cleared during reset hold");
         @(posedge clk);
         if (phase_ns != 0) #(phase_ns);
         reset_l = 1'b1;
         $display("GL RESET: %0s hold=%0d clk phase=%0d ns core_edges=%0d",
                  tag, hold_clks, phase_ns, core_edges);
         wait_init_done(tag);
      end
   endtask

   initial begin
      // Cold reset: both synchronizer stages and init_done_all must be low
      // while core_clk continues toggling.
      repeat (20) @(posedge clk);
      if (core_edges == 0)
         fail("mapped core_clk stopped during cold reset");
      if (dut.\soc.arst_sync [0] !== 1'b0)
         fail("mapped arst_sync[0] not asserted cold");
      if (dut.\soc.arst_sync [1] !== 1'b0)
         fail("mapped arst_sync[1] not asserted cold");
      if (dut.\soc.init_done_all  !== 1'b0)
         fail("mapped init_done_all not cleared cold");
      if (gpio_out !== 3'b101)
         fail("mapped gpio_out mirror mismatch cold");
      if (uart_txd !== 1'b1)
         fail("mapped external UART TX not idle-high cold");

      reset_l = 1'b1;
      wait_init_done("cold release");

      // Repeated hot resets at different phases; each must clear the
      // complete reset/init chain and re-reach init_done_all.
      for (ri = 0; ri < 3; ri = ri + 1) begin
         pulse_reset(12 + ri, (ri == 0) ? 0 : (2 + ri), "hot");
      end

      $display("GL RESET PASS: mapped netlist cold/hot/repeated reset arst_sync0/1+init_done edges=%0d", core_edges);
      $finish;
   end
endmodule
