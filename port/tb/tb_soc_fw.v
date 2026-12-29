// =====================================================================
// port/tb/tb_soc_fw.v - round-39 firmware console / boot-handoff test.
//
// Instantiates t1_soc_top with an external AXI SRAM model on channel 0
// and drives the UART pins individually (TX decoded, RX driven by the
// bench).  After the round-32 boot self-test the firmware enters the
// round-39 polling console.  The testbench checks the banner/prompt,
// help/version/unknown commands, bad boot-descriptor rejection, and
// then installs a valid descriptor (backdoor) and issues `boot`; the
// preloaded DRAM payload must receive the handoff registers and write
// status word 2 to the SoC status sink.  Firmware reset entry is the
// committed t1_boot_rom.v generated from port/scripts/soc_boot.s.
// =====================================================================
`timescale 1ns/1ps

module tb_soc_fw #(
   parameter integer ECC_POLICY = 0
);

   reg gclk = 1'b0;
   reg reset_l = 1'b0;
   reg uart_rxd = 1'b1;
   reg loopback_en = 1'b1;
   wire soc_rxd = loopback_en ? uart_txd : uart_rxd;

   always #5 gclk = ~gclk;

   // ---------------- SoC nets ----------------
   wire         uart_txd;
   wire         status_we;
   wire [63:0]  status_word;
   wire [1:0]   status_tid;
   wire         dram_read_err;
   wire         soc_fatal;

   // m0 AXI4 master -> external SRAM model
   wire [3:0]   m0_awid;
   wire [39:0]  m0_awaddr;
   wire [7:0]   m0_awlen;
   wire [2:0]   m0_awsize;
   wire [1:0]   m0_awburst;
   wire         m0_awvalid;
   wire         m0_awready;
   wire [127:0] m0_wdata;
   wire [15:0]  m0_wstrb;
   wire [27:0]  m0_wuser;
   wire         m0_wlast;
   wire         m0_wvalid;
   wire         m0_wready;
   wire [3:0]   m0_bid;
   wire [1:0]   m0_bresp;
   wire         m0_bvalid;
   wire         m0_bready;
   wire [3:0]   m0_arid;
   wire [39:0]  m0_araddr;
   wire [7:0]   m0_arlen;
   wire [2:0]   m0_arsize;
   wire [1:0]   m0_arburst;
   wire         m0_arvalid;
   wire         m0_arready;
   wire [3:0]   m0_rid;
   wire [127:0] m0_rdata;
   wire [27:0]  m0_ruser;
   wire [1:0]   m0_rresp;
   wire         m0_rlast;
   wire         m0_rvalid;
   wire         m0_rready;
   wire         m0_wr_fatal;
   wire         m0_wr_retry_event;
   wire         m0_addr_err;
   wire         m0_proto_err;
   wire         m0_wr_err;

   // m1 error outputs (no slave needed; master stays idle)
   wire         m1_wr_fatal;
   wire         m1_wr_retry_event;
   wire         m1_addr_err;
   wire         m1_proto_err;
   wire         m1_wr_err;

   t1_soc_top #(.ECC_POLICY(ECC_POLICY)) dut (
      .gclk                (gclk),
      .reset_l             (reset_l),
      .uart_rxd            (soc_rxd),
      .uart_txd            (uart_txd),
      .status_we           (status_we),
      .status_word         (status_word),
      .status_tid          (status_tid),
      .dram_read_err       (dram_read_err),
      .soc_fatal           (soc_fatal),

      .m0_awid             (m0_awid),
      .m0_awaddr           (m0_awaddr),
      .m0_awlen            (m0_awlen),
      .m0_awsize           (m0_awsize),
      .m0_awburst          (m0_awburst),
      .m0_awvalid          (m0_awvalid),
      .m0_awready          (m0_awready),
      .m0_wdata            (m0_wdata),
      .m0_wstrb            (m0_wstrb),
      .m0_wuser            (m0_wuser),
      .m0_wlast            (m0_wlast),
      .m0_wvalid           (m0_wvalid),
      .m0_wready           (m0_wready),
      .m0_bid              (m0_bid),
      .m0_bresp            (m0_bresp),
      .m0_bvalid           (m0_bvalid),
      .m0_bready           (m0_bready),
      .m0_arid             (m0_arid),
      .m0_araddr           (m0_araddr),
      .m0_arlen            (m0_arlen),
      .m0_arsize           (m0_arsize),
      .m0_arburst          (m0_arburst),
      .m0_arvalid          (m0_arvalid),
      .m0_arready          (m0_arready),
      .m0_rid              (m0_rid),
      .m0_rdata            (m0_rdata),
      .m0_ruser            (m0_ruser),
      .m0_rresp            (m0_rresp),
      .m0_rlast            (m0_rlast),
      .m0_rvalid           (m0_rvalid),
      .m0_rready           (m0_rready),
      .m0_wr_fatal         (m0_wr_fatal),
      .m0_wr_retry_event   (m0_wr_retry_event),
      .m0_addr_err         (m0_addr_err),
      .m0_proto_err        (m0_proto_err),
      .m0_wr_err           (m0_wr_err),

      .m1_awready          (1'b0),
      .m1_wready           (1'b0),
      .m1_bid              (4'b0),
      .m1_bresp            (2'b0),
      .m1_bvalid           (1'b0),
      .m1_arready          (1'b0),
      .m1_rid              (4'b0),
      .m1_rdata            (128'b0),
      .m1_ruser            (28'b0),
      .m1_rresp            (2'b0),
      .m1_rlast            (1'b0),
      .m1_rvalid           (1'b0),
      .m1_wr_fatal         (m1_wr_fatal),
      .m1_wr_retry_event   (m1_wr_retry_event),
      .m1_addr_err         (m1_addr_err),
      .m1_proto_err        (m1_proto_err),
      .m1_wr_err           (m1_wr_err)
   );

   // external simulation-only AXI slave on channel 0
   axi_sram_model l2mem_ch0 (
      .clk      (gclk),
      .rst_l    (reset_l),
      .awid     (m0_awid),
      .awaddr   (m0_awaddr),
      .awlen    (m0_awlen),
      .awsize   (m0_awsize),
      .awburst  (m0_awburst),
      .awvalid  (m0_awvalid),
      .awready  (m0_awready),
      .wdata    (m0_wdata),
      .wstrb    (m0_wstrb),
      .wuser    (m0_wuser),
      .wlast    (m0_wlast),
      .wvalid   (m0_wvalid),
      .wready   (m0_wready),
      .bid      (m0_bid),
      .bresp    (m0_bresp),
      .bvalid   (m0_bvalid),
      .bready   (m0_bready),
      .arid     (m0_arid),
      .araddr   (m0_araddr),
      .arlen    (m0_arlen),
      .arsize   (m0_arsize),
      .arburst  (m0_arburst),
      .arvalid  (m0_arvalid),
      .arready  (m0_arready),
      .rid      (m0_rid),
      .rdata    (m0_rdata),
      .ruser    (m0_ruser),
      .rresp    (m0_rresp),
      .rlast    (m0_rlast),
      .rvalid   (m0_rvalid),
      .rready   (m0_rready)
   );


   // ---------------- bench state ----------------
   localparam integer BIT_NS = 80;          // 8 x 10 ns gclk
   localparam [39:0] DESC_PA = 40'h00_f000_0000;
   localparam [39:0] MEM_BASE = 40'h00_f000_0000;
   localparam [39:0] MEM_SIZE = 40'h00_0001_0000;
   localparam [63:0] MAGIC   = 64'h5431534f43310000; // "T1SOC1\0\0"
   localparam [39:0] CONSOLE_PA = 40'hff_f002_1000;

   integer cycles;
   integer errors;
   integer ar_cnt, aw_cnt, w_beat_cnt, w_last_cnt;
   integer r_beat_cnt, r_last_cnt, b_cnt;
   reg self_pass_seen;
   reg payload_seen;
   reg fail_seen;
   reg [63:0] last_status;
   reg error_now;
   reg [39:0] preload_addr;
   reg [63:0] preload_data;
   reg [1023:0] preload_file;
   integer preload_fd, preload_rc, preload_n;

   // ---------------- UART TX capture (bit-level) ----------------
   integer tx_n;
   reg [7:0] tx_log [0:2047];
   reg [7:0] tx_byte;
   integer tx_i;
   reg tx_sampling;

   initial begin
      tx_n = 0;
      tx_sampling = 1'b0;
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
            #(BIT_NS); // stop-bit center
            if (uart_txd === 1'b1) begin
               if (tx_n < 2048) begin
                  tx_log[tx_n] = tx_byte;
                  tx_n = tx_n + 1;
               end
               $write("%c", tx_byte);
            end
         end
         tx_sampling = 1'b0;
      end
   end

   task uart_send_byte;
      input [7:0] b;
      integer k;
      begin
         // Start on a falling clock edge so the async input transition is
         // phase-offset from the sampling posedge (avoids sim races).
         @(negedge gclk);
         uart_rxd = 1'b0; #(BIT_NS);
         for (k = 0; k < 8; k = k + 1) begin
            uart_rxd = b[k];
            #(BIT_NS);
         end
         uart_rxd = 1'b1; #(BIT_NS);
      end
   endtask

   // Send one non-newline command byte and wait until the firmware has
   // polled it and echoed it back on TX.  The UART has only a one-byte
   // receive holding register, so this handshake matches a real terminal
   // whose inter-character time is much longer than the polled echo path.
   task send_byte_wait_echo;
      input [7:0] c;
      integer base_n, t;
      begin
         base_n = tx_n;
         uart_send_byte(c);
         t = 0;
         while ((tx_n <= base_n) && t < 100000) begin
            @(posedge gclk);
            t = t + 1;
         end
         if (tx_n <= base_n) begin
            $display("SOC FW FAIL: timeout waiting echo for byte %02x", c);
            $finish;
         end
         if (tx_log[base_n] !== c) begin
            $display("SOC FW FAIL: echo mismatch sent=%02x got=%02x",
                     c, tx_log[base_n]);
            $finish;
         end
      end
   endtask

   task send_cr;
      begin
         uart_send_byte(8'h0d);
      end
   endtask

   task send_cmd_help;
      begin
         send_byte_wait_echo(8'h68); // h
         send_byte_wait_echo(8'h65); // e
         send_byte_wait_echo(8'h6c); // l
         send_byte_wait_echo(8'h70); // p
         send_cr();
      end
   endtask

   task send_cmd_version;
      begin
         send_byte_wait_echo(8'h76); // v
         send_byte_wait_echo(8'h65); // e
         send_byte_wait_echo(8'h72); // r
         send_byte_wait_echo(8'h73); // s
         send_byte_wait_echo(8'h69); // i
         send_byte_wait_echo(8'h6f); // o
         send_byte_wait_echo(8'h6e); // n
         send_cr();
      end
   endtask

   task send_cmd_nope;
      begin
         send_byte_wait_echo(8'h6e); // n
         send_byte_wait_echo(8'h6f); // o
         send_byte_wait_echo(8'h70); // p
         send_byte_wait_echo(8'h65); // e
         send_cr();
      end
   endtask

   task send_cmd_boot;
      begin
         send_byte_wait_echo(8'h62); // b
         send_byte_wait_echo(8'h6f); // o
         send_byte_wait_echo(8'h6f); // o
         send_byte_wait_echo(8'h74); // t
         send_cr();
      end
   endtask

   task wait_prompt;
      input integer base_n;
      integer t;
      reg found;
      begin
         t = 0;
         found = 1'b0;
         while (!found && t < 200000) begin
            @(posedge gclk);
            t = t + 1;
            if ((tx_n > base_n) && (tx_n >= 2) &&
                (tx_log[tx_n-2] == 8'h3e) && (tx_log[tx_n-1] == 8'h20))
               found = 1'b1;
         end
         if (!found) begin
            $display("\nSOC FW FAIL: timeout waiting for console prompt tx_n=%0d base=%0d",
                     tx_n, base_n);
            $finish;
         end
      end
   endtask

   task write_valid_descriptor;
      reg [63:0] w0, w1, w2, w3, w4, w5, w6, w7;
      begin
         w0 = MAGIC;
         w1 = 64'h0000000000000001;           // version
         w2 = 64'h00000000f0000400;           // entry
         w3 = 64'h00000000f0000000;           // memory base
         w4 = 64'h0000000000010000;           // memory size
         w5 = 64'h000000fff0021000;           // console PA
         w6 = 64'h0000000000000001;           // flags: console
         w7 = w0 ^ w1 ^ w2 ^ w3 ^ w4 ^ w5 ^ w6;
         l2mem_ch0.mem_write64(DESC_PA + 0,  w0);
         l2mem_ch0.mem_write64(DESC_PA + 8,  w1);
         l2mem_ch0.mem_write64(DESC_PA + 16, w2);
         l2mem_ch0.mem_write64(DESC_PA + 24, w3);
         l2mem_ch0.mem_write64(DESC_PA + 32, w4);
         l2mem_ch0.mem_write64(DESC_PA + 40, w5);
         l2mem_ch0.mem_write64(DESC_PA + 48, w6);
         l2mem_ch0.mem_write64(DESC_PA + 56, w7);
      end
   endtask

   initial begin
      cycles = 0;
      errors = 0;
      ar_cnt = 0; aw_cnt = 0; w_beat_cnt = 0; w_last_cnt = 0;
      r_beat_cnt = 0; r_last_cnt = 0; b_cnt = 0;
      self_pass_seen = 1'b0;
      payload_seen = 1'b0;
      fail_seen = 1'b0;
      last_status = 64'd0;
      preload_n = 0;
      if ($value$plusargs("preload=%s", preload_file)) begin
         preload_fd = $fopen(preload_file, "r");
         if (preload_fd != 0) begin
            while (!$feof(preload_fd)) begin
               preload_rc = $fscanf(preload_fd, "%h %h\n",
                                    preload_addr, preload_data);
               if (preload_rc == 2) begin
                  l2mem_ch0.mem_write64(preload_addr, preload_data);
                  preload_n = preload_n + 1;
               end
            end
            $fclose(preload_fd);
         end
      end
      if (preload_n == 0) begin
         $display("SOC FW FAIL: no preload payload loaded");
         $finish;
      end
      $display("SOC FW: preloaded %0d payload words", preload_n);
      repeat (20) @(posedge gclk);
      reset_l = 1'b1;
      $display("SOC FW: reset released at %0t", $time);
   end

   always @(posedge gclk) begin
      cycles <= cycles + 1;
      if (m0_arvalid && m0_arready) ar_cnt <= ar_cnt + 1;
      if (m0_awvalid && m0_awready) aw_cnt <= aw_cnt + 1;
      if (m0_wvalid  && m0_wready ) begin
         w_beat_cnt <= w_beat_cnt + 1;
         if (m0_wlast) w_last_cnt <= w_last_cnt + 1;
      end
      if (m0_rvalid  && m0_rready ) begin
         r_beat_cnt <= r_beat_cnt + 1;
         if (m0_rlast) r_last_cnt <= r_last_cnt + 1;
      end
      if (m0_bvalid  && m0_bready ) b_cnt <= b_cnt + 1;

      if (status_we) begin
         $display("\nSOC FW: status cyc=%0d tid=%0d word=%h\n",
                  cycles, status_tid, status_word);
         last_status <= status_word;
         if (status_word == 64'h1) begin
            self_pass_seen <= 1'b1;
            loopback_en <= 1'b0;   // hand UART RX to the console bench
         end
         if (status_word == 64'h2)
            payload_seen <= 1'b1;
         if (status_word[63:32] != 32'h0 && status_word != 64'h1 &&
             status_word != 64'h2)
            fail_seen <= 1'b1;
      end
      if (soc_fatal || m0_wr_fatal || m0_addr_err || m0_proto_err ||
          m0_wr_err || dram_read_err) begin
         $display("\nSOC FW: ERROR fatal=%b addr=%b proto=%b wr=%.0d dram=%b",
                  soc_fatal, m0_addr_err, m0_proto_err, m0_wr_err,
                  dram_read_err);
         fail_seen <= 1'b1;
      end
   end

   initial begin : fw_test
      integer base_n;
      // 1. wait for boot self-test PASS + banner/prompt
      wait_prompt(0);
      if (!self_pass_seen) begin
         $display("\nSOC FW FAIL: self-test status 1 not observed");
         $finish;
      end
      $display("\nSOC FW: banner/prompt observed (tx_n=%0d)", tx_n);

      // 2. help
      base_n = tx_n;
      send_cmd_help();
      wait_prompt(base_n);
      $display("\nSOC FW: help command complete");

      // 3. version
      base_n = tx_n;
      send_cmd_version();
      wait_prompt(base_n);
      $display("\nSOC FW: version command complete");

      // 4. unknown command
      base_n = tx_n;
      send_cmd_nope();
      wait_prompt(base_n);
      $display("\nSOC FW: unknown command handled");

      // 5. boot with stale DRAM content (self-test left the line at
      // 0xf0000000 over-written) -> firmware must reject bad descriptor
      base_n = tx_n;
      send_cmd_boot();
      wait_prompt(base_n);
      if (payload_seen) begin
         $display("\nSOC FW FAIL: jumped on invalid descriptor");
         $finish;
      end
      $display("\nSOC FW: bad descriptor rejected");

      // 6. install a valid descriptor and boot the preloaded payload
      write_valid_descriptor();
      base_n = tx_n;
      send_cmd_boot();
      begin : wait_payload
         integer t;
         t = 0;
         while (!payload_seen && t < 200000) begin
            @(posedge gclk);
            t = t + 1;
         end
      end
      if (!payload_seen || fail_seen) begin
         $display("\nSOC FW FAIL: payload boot did not complete (seen=%b fail=%b last=%h)",
                  payload_seen, fail_seen, last_status);
         $finish;
      end
      $display("\nSOC FW BOOT PASS: descriptor handoff + console (tx=%0d)\nSOC FW PASS",
               tx_n);
      $finish;
   end

   initial begin : timeout
      repeat (1200000) @(posedge gclk);
      $display("\nSOC FW FAIL: timeout cycles=%0d tx_n=%0d", cycles, tx_n);
      $finish;
   end
endmodule
