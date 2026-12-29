// =====================================================================
// port/tb/tb_soc_fpga_top.v - full-SoC FPGA wrapper simulation.
// Exercises t1_soc_fpga_top (t1_soc_top with ECC_POLICY=ECC_NONE and
// the on-chip AXI line-RAM stub) through cold start, reset-phase
// variations, three during-boot reset pulses, and two hot resets after
// the firmware has fully booted (each followed by a fresh boot and
// init_done_all check).
// =====================================================================
`timescale 1ns/1ps

module tb_soc_fpga_top;
   reg clk = 1'b0;
   reg reset_l = 1'b0;
   always #5 clk = ~clk;

   reg        uart_rxd = 1'b1;
   wire       uart_txd;
   reg  [2:0] gpio_in = 3'b101;
   wire [2:0] gpio_out;
   wire [5:0] led;
   integer core_edges = 0;
   integer base_edges;
   integer ri;
   integer tmo;

   // Reset-focused bench: override UART bit clocks to 8 for simulation
   // speed (external UART console is covered by soc-fpga-board-io and
   // the board synthesis default is UART_BIT_CLKS=217).
   t1_soc_fpga_top #(.UART_BIT_CLKS(8)) dut (
      .clk      (clk),
      .reset_l  (reset_l),
      .uart_rxd (uart_rxd),
      .uart_txd (uart_txd),
      .gpio_in  (gpio_in),
      .gpio_out (gpio_out),
      .led      (led)
   );

   // Count generated core-clock edges to verify the divider keeps
   // running through cold and hot reset pulses (required by the
   // --sync-reset board synthesis flow).
   always @(posedge dut.core_clk)
      core_edges = core_edges + 1;

   task fail;
      input [8*120-1:0] msg;
      begin
         $display("SOC FPGA TOP FAIL: %0s", msg);
         $finish;
      end
   endtask

   // Wait (bounded) for the SoC reset-init barrier to release.
   task wait_init_done;
      input [8*80-1:0] tag;
      integer n;
      begin
         n = 0;
         while (dut.soc.init_done_all !== 1'b1 && n < 20000) begin
            @(posedge clk);
            n = n + 1;
         end
         if (dut.soc.init_done_all !== 1'b1)
            fail("init_done_all did not assert");
         if (dut.soc.cmp_arst_l !== 1'b1)
            fail("upstream reset synchronizer did not release");
         $display("SOC FPGA TOP: %0s init_done_all=1 core_edges=%0d at %0t",
                  tag, core_edges, $time);
      end
   endtask

   // Wait (bounded) for firmware boot PASS/FAIL LEDs.
   task wait_boot_pass;
      input [8*80-1:0] tag;
      integer n;
      begin
         n = 0;
         while (led[3] !== 1'b0 && led[4] !== 1'b0 && led[1] !== 1'b0 &&
                n < 150000) begin
            @(posedge clk);
            n = n + 1;
         end
         if (led[4] === 1'b0)
            fail("fail LED lit");
         if (led[1] === 1'b0)
            fail("soc_fatal LED lit");
         if (led[3] !== 1'b0) begin
            $display("SOC FPGA TOP FAIL: boot timeout led=%b", led);
            $finish;
         end
         if (dut.soc.init_done_all !== 1'b1)
            fail("boot PASS without init_done_all");
         $display("SOC FPGA TOP: %0s boot PASS led=%b core_edges=%0d at %0t",
                  tag, led, core_edges, $time);
      end
   endtask

   // Assert reset, verify core clock continuity through the hold window,
   // synchronous reset/init assertion, and LED clear.
   task hot_reset;
      input integer hold_clks;
      input integer phase_ns;
      input [8*80-1:0] tag;
      begin
         // asynchronous reset assertion at a controlled phase relative to clk
         if (phase_ns != 0) #(phase_ns);
         reset_l = 1'b0;
         base_edges = core_edges;
         // pass/fail latches clear on reset assertion; core_clk must run
         repeat (hold_clks) @(posedge clk);
         if (core_edges <= base_edges)
            fail("core_clk stopped during reset hold");
         if (dut.soc.cmp_arst_l !== 1'b0)
            fail("cmp_arst_l not asserted during reset hold");
         if (dut.soc.init_done_all !== 1'b0)
            fail("init_done_all not cleared during reset hold");
         if (dut.soc.arst_sync[1] !== 1'b0)
            fail("arst_sync[1] not asserted during reset hold");
         if (led[3] === 1'b0 || led[4] === 1'b0)
            fail("status LEDs not cleared by reset");
         // release at a controlled phase after the input clock edge
         @(posedge clk);
         if (phase_ns != 0) #(phase_ns);
         reset_l = 1'b1;
         $display("SOC FPGA TOP: %0s asserted/released (hold=%0d clk phase=%0d ns, core_edges=%0d)",
                  tag, hold_clks, phase_ns, core_edges);
         wait_init_done(tag);
      end
   endtask

   initial begin
      // Cold start: reset_l held low from time 0; core_clk must run and
      // reset/init state must remain asserted while reset is low.
      repeat (20) @(posedge clk);
      if (core_edges == 0)
         fail("core_clk stopped during cold reset");
      if (dut.soc.cmp_arst_l !== 1'b0)
         fail("SoC reset not asserted during cold reset");
      if (dut.soc.arst_sync[0] !== 1'b0 || dut.soc.arst_sync[1] !== 1'b0)
         fail("reset synchronizer not asserted during cold reset");
      if (dut.soc.init_done_all !== 1'b0)
         fail("init_done_all not cleared during cold reset");
      if (led[3] === 1'b0 || led[4] === 1'b0)
         fail("status LEDs lit during cold reset");
      if (uart_txd !== 1'b1)
         fail("external UART TX not idle-high during reset");
      if (gpio_out !== gpio_in)
         fail("gpio_out does not mirror gpio_in");
      gpio_in = 3'b010;
      #1;
      if (gpio_out !== 3'b010)
         fail("gpio_out mirror failed on toggle");
      gpio_in = 3'b101;
      #1;

      // Release reset and exercise three during-boot reset pulses with
      // different hold lengths/phases, requiring core_clk continuity and
      // synchronous reset assertion each time.
      reset_l = 1'b1;
      for (ri = 0; ri < 3; ri = ri + 1) begin
         repeat (150 + 17*ri) @(posedge clk);
         hot_reset(12 + ri, (ri == 0) ? 0 : (1 + ri), "during-boot reset");
      end

      // First complete firmware boot.
      wait_boot_pass("cold/first boot");

      // Hot reset AFTER firmware has fully booted: assert at a phase,
      // hold through multiple core clocks, then require a fresh init and
      // complete second boot PASS.
      @(posedge clk);
      hot_reset(12, 2, "post-boot reset A");
      wait_boot_pass("post-reset boot A");

      // Second post-boot hot reset with a different assertion/release
      // phase and longer hold, then a third complete boot.
      @(posedge clk);
      hot_reset(19, 5, "post-boot reset B");
      wait_boot_pass("post-reset boot B");

      $display("SOC FPGA TOP PASS: cold/hot/post-boot/repeated reset checks + GPIO/UART pin checks passed; final boot LED lit led=%b", led);
      $finish;
   end

   // Continuous safety checks while out of reset.
   always @(posedge clk) begin
      if (reset_l && led[4] === 1'b0)
         fail("fail LED lit (async)");
      if (reset_l && led[1] === 1'b0)
         fail("soc_fatal LED lit (async)");
   end

   initial begin
      repeat (2000000) @(posedge clk);
      fail("global timeout");
   end
endmodule
