// =====================================================================
// port/tb/tb_soc_fpga_board_io.v - board wrapper external UART/GPIO
// simulation (one cold boot, UART_BIT_CLKS overridden to 8 for RTL sim
// speed; the synthesized board default is 217 -> 115207 baud at 25MHz).
// Checks external UART banner/prompt and an external-RX `status`
// command returning `selftest=PASS`, plus GPIO input->PMOD mirror.
// =====================================================================
`timescale 1ns/1ps

module tb_soc_fpga_board_io;
   reg clk = 1'b0;
   reg reset_l = 1'b0;
   always #5 clk = ~clk;

   reg        uart_rxd = 1'b1;
   wire       uart_txd;
   reg  [2:0] gpio_in = 3'b101;
   wire [2:0] gpio_out;
   wire [5:0] led;

   localparam integer BIT_NS = 8 * 20; // BIT_CLKS=8 * 20ns sim core period
   localparam integer TXLOG_N = 1024;
   integer tx_n;
   reg [7:0] tx_log [0:TXLOG_N-1];
   reg [7:0] tx_byte;
   integer tx_i;
   reg tx_sampling;

   t1_soc_fpga_top #(.UART_BIT_CLKS(8)) dut (
      .clk      (clk),
      .reset_l  (reset_l),
      .uart_rxd (uart_rxd),
      .uart_txd (uart_txd),
      .gpio_in  (gpio_in),
      .gpio_out (gpio_out),
      .led      (led)
   );

   task fail;
      input [8*120-1:0] msg;
      begin
         $display("SOC FPGA BOARD IO FAIL: %0s", msg);
         $finish;
      end
   endtask

   initial begin
      tx_n = 0;
      tx_sampling = 1'b0;
      tx_byte = 8'd0;
   end

   always begin
      @(negedge uart_txd);
      if (!tx_sampling) begin
         tx_sampling = 1'b1;
         #(BIT_NS/2);
         if (uart_txd === 1'b0) begin
            for (tx_i = 0; tx_i < 8; tx_i = tx_i + 1) begin
               #(BIT_NS);
               tx_byte[tx_i] = uart_txd;
            end
            #(BIT_NS);
            if (uart_txd === 1'b1) begin
               if (tx_n < TXLOG_N) begin
                  tx_log[tx_n] = tx_byte;
                  tx_n = tx_n + 1;
               end
            end
         end
         tx_sampling = 1'b0;
      end
   end

   task ext_send_byte;
      input [7:0] b;
      integer k;
      begin
         @(negedge clk);
         uart_rxd = 1'b0;
         #(BIT_NS);
         for (k = 0; k < 8; k = k + 1) begin
            uart_rxd = b[k];
            #(BIT_NS);
         end
         uart_rxd = 1'b1;
         #(BIT_NS);
      end
   endtask

   task ext_send_byte_wait_echo;
      input [7:0] c;
      integer base_n, t;
      begin
         base_n = tx_n;
         ext_send_byte(c);
         t = 0;
         while ((tx_n <= base_n) && t < 50000) begin
            @(posedge clk);
            t = t + 1;
         end
         if (tx_n <= base_n)
            fail("external UART echo timeout");
         if (tx_log[base_n] !== c) begin
            $display("SOC FPGA BOARD IO FAIL: echo sent=%02x got=%02x",
                     c, tx_log[base_n]);
            $finish;
         end
      end
   endtask

   task wait_prompt;
      integer t;
      reg found;
      begin
         found = 1'b0;
         t = 0;
         while (!found && t < 100000) begin
            @(posedge clk);
            t = t + 1;
            if ((tx_n >= 2) && (tx_log[tx_n-2] == 8'h3e) &&
                (tx_log[tx_n-1] == 8'h20))
               found = 1'b1;
         end
         if (!found)
            fail("external UART console prompt timeout");
      end
   endtask

   task wait_status_response;
      integer base, t;
      begin
         base = tx_n;
         t = 0;
         while ((tx_n < base + 17) && t < 200000) begin
            @(posedge clk);
            t = t + 1;
         end
         if (tx_n < base + 17)
            fail("external UART status response timeout");
         if (tx_log[base+0]  !== 8'h73 || tx_log[base+1]  !== 8'h65 ||
             tx_log[base+2]  !== 8'h6c || tx_log[base+3]  !== 8'h66 ||
             tx_log[base+4]  !== 8'h74 || tx_log[base+5]  !== 8'h65 ||
             tx_log[base+6]  !== 8'h73 || tx_log[base+7]  !== 8'h74 ||
             tx_log[base+8]  !== 8'h3d || tx_log[base+9]  !== 8'h50 ||
             tx_log[base+10] !== 8'h41 || tx_log[base+11] !== 8'h53 ||
             tx_log[base+12] !== 8'h53 || tx_log[base+13] !== 8'h0d ||
             tx_log[base+14] !== 8'h0a || tx_log[base+15] !== 8'h3e ||
             tx_log[base+16] !== 8'h20)
            fail("external UART status response mismatch");
      end
   endtask

   task ext_console_status;
      integer base_n, t;
      begin
         ext_send_byte_wait_echo(8'h73); // s
         ext_send_byte_wait_echo(8'h74); // t
         ext_send_byte_wait_echo(8'h61); // a
         ext_send_byte_wait_echo(8'h74); // t
         ext_send_byte_wait_echo(8'h75); // u
         ext_send_byte_wait_echo(8'h73); // s
         base_n = tx_n;
         ext_send_byte(8'h0d);
         t = 0;
         while ((tx_n < base_n + 2) && t < 50000) begin
            @(posedge clk);
            t = t + 1;
         end
         if (tx_n < base_n + 2 || tx_log[base_n] !== 8'h0d ||
             tx_log[base_n+1] !== 8'h0a)
            fail("external UART CRLF echo mismatch");
         wait_status_response();
      end
   endtask

   integer t;
   initial begin
      repeat (20) @(posedge clk);
      if (led[3] === 1'b0 || led[4] === 1'b0)
         fail("status LEDs lit during cold reset");
      if (uart_txd !== 1'b1)
         fail("external UART TX not idle-high during reset");
      if (gpio_out !== gpio_in)
         fail("gpio_out mirror mismatch");
      gpio_in = 3'b010;
      #1;
      if (gpio_out !== 3'b010)
         fail("gpio_out mirror mismatch on toggle");
      gpio_in = 3'b101;
      #1;

      reset_l = 1'b1;
      t = 0;
      while (led[3] !== 1'b0 && led[4] !== 1'b0 && led[1] !== 1'b0 &&
             t < 50000) begin
         @(posedge clk);
         t = t + 1;
      end
      if (led[4] === 1'b0) fail("fail LED lit");
      if (led[1] === 1'b0) fail("soc_fatal LED lit");
      if (led[3] !== 1'b0) fail("boot timeout");
      $display("SOC FPGA BOARD IO: boot PASS led=%b at %0t", led, $time);

      wait_prompt();
      $display("SOC FPGA BOARD IO: external UART banner/prompt observed tx_n=%0d", tx_n);
      ext_console_status();
      $display("SOC FPGA BOARD IO: external UART status response observed tx_n=%0d", tx_n);
      $display("SOC FPGA BOARD IO PASS: GPIO mirror + external UART banner/prompt/status console");
      $finish;
   end

   initial begin
      repeat (1000000) @(posedge clk);
      fail("global timeout");
   end
endmodule
