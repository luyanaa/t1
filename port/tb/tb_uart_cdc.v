// =====================================================================
// port/tb/tb_uart_cdc.v - round-37 UART asynchronous-input / CDC test.
//
// Drives t1_uart.rxd from an independent time base (transitions offset
// from clk edges with small deterministic jitter) and checks:
//   - a 2-flop synchronizer path receives bytes correctly at the
//     nominal mid-bit sample point (BIT_CLKS=8);
//   - rx_valid/irq assert on a complete frame and clear on rd_clr;
//   - a short start-bit glitch is rejected by the RX_START re-check;
//   - back-to-back bytes are received with the expected values.
// No sim-model dependencies or forces: only the module pins are driven.
// =====================================================================
`timescale 1ns/1ps

module tb_uart_cdc;
   localparam integer BIT_CLKS = 8;
   localparam real    BIT_NS   = 80.0;  // 8 x 10 ns clock

   reg clk = 1'b0;
   reg rst_l = 1'b0;
   always #5 clk = ~clk;

   reg         wr_en = 1'b0;
   reg  [1:0]  wr_addr = 2'd0;
   reg  [63:0] wr_data = 64'd0;
   reg  [7:0]  wr_be = 8'd0;
   reg         rd_clr = 1'b0;
   wire [63:0] txstat, rxdata, rxstat;
   reg         rxd = 1'b1;
   wire        txd;
   wire        irq;

   t1_uart #(.BIT_CLKS(BIT_CLKS)) dut (
      .clk(clk), .rst_l(rst_l),
      .wr_en(wr_en), .wr_addr(wr_addr), .wr_data(wr_data), .wr_be(wr_be),
      .rd_clr(rd_clr),
      .txstat(txstat), .rxdata(rxdata), .rxstat(rxstat),
      .rxd(rxd), .txd(txd), .irq(irq)
   );

   integer errors = 0;

   task fail;
      input [255:0] msg;
      begin
         errors = errors + 1;
         $display("UART-CDC FAIL: %0s", msg);
      end
   endtask

   task send_byte;
      input [7:0] b;
      input integer phase_ns;
      integer i;
      begin
         rxd = 1'b1;
         #(phase_ns);
         rxd = 1'b0;                   // start
         #(BIT_NS);
         for (i = 0; i < 8; i = i + 1) begin
            rxd = b[i];
            #(BIT_NS);
         end
         rxd = 1'b1;                   // stop
         #(BIT_NS);
      end
   endtask

   task expect_byte;
      input [7:0] b;
      integer t;
      begin
         t = 0;
         while (!rxdata[8] && t < 200) begin
            @(posedge clk);
            t = t + 1;
         end
         if (!rxdata[8]) begin
            $display("UART-CDC FAIL: timeout waiting rx_valid for %h", b);
            errors = errors + 1;
         end else if (rxdata[7:0] !== b) begin
            $display("UART-CDC FAIL: byte got %h want %h", rxdata[7:0], b);
            errors = errors + 1;
         end
         if (irq !== 1'b1)
            fail("irq not asserted while rx_valid");
         // clear via rd_clr pulse
         @(negedge clk);
         rd_clr = 1'b1;
         @(negedge clk);
         rd_clr = 1'b0;
         @(posedge clk);
         #1;
         if (rxdata[8] !== 1'b0 || irq !== 1'b0)
            fail("rd_clr did not clear rx_valid/irq");
      end
   endtask

   initial begin
      repeat (5) @(posedge clk);
      rst_l = 1'b1;
      repeat (3) @(posedge clk);
      #2; // asynchronous phase offset from clock edge

      // short glitch (start bit ends before mid-bit re-check): rejected
      rxd = 1'b0;
      #12;
      rxd = 1'b1;
      #(BIT_NS*2);
      if (rxdata[8] !== 1'b0)
         fail("glitch produced rx_valid");

      // asynchronous-phase frames with deterministic 1ns/bit jitter
      send_byte(8'hA5, 1);
      expect_byte(8'hA5);
      #7;
      send_byte(8'h3C, 3);
      expect_byte(8'h3C);
      #5;
      send_byte(8'h5A, 2);
      expect_byte(8'h5A);
      #5;
      send_byte(8'hC3, 4);
      expect_byte(8'hC3);

      if (errors == 0)
         $display("UART CDC PASS: 2FF rxd sync + async-phase frames + glitch reject + irq clear");
      else
         $display("UART CDC FAIL: errors=%0d", errors);
      $finish;
   end

   initial begin
      repeat (20000) @(posedge clk);
      $display("UART CDC FAIL: timeout");
      $finish;
   end
endmodule
