// =====================================================================
// port/tb/tb_soc_top.v - bench for the round-32 minimal pre-FPGA SoC.
//
// Instantiates t1_soc_top and attaches the simulation-only AXI SRAM
// model OUTSIDE the exported AXI4 boundary on channel 0 (only).  Channel
// 1's AXI inputs are tied off.  UART TX is looped back to RX.  The
// verdict comes from the exported status monitor: thread 0 must report
// PASS (status word == 1) and the SRAM model must hold the merged DRAM
// test word 0x112233AA55667788 at PA 0x00f0000000.  No forces or
// hierarchical writes are used on the SoC; only the SRAM model's
// documented read-only backdoor check at the end.
// =====================================================================
`timescale 1ns/1ps

module tb_soc_top #(
   parameter integer ECC_POLICY = 0,
   parameter integer TSB_HW_EN = 0
);

   reg gclk = 1'b0;
   reg reset_l = 1'b0;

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

   t1_soc_top #(.ECC_POLICY(ECC_POLICY), .TSB_HW_EN(TSB_HW_EN)) dut (
      .gclk                (gclk),
      .reset_l             (reset_l),
      .uart_rxd            (uart_txd),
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
   integer cycles;
   integer ar_cnt, aw_cnt, w_beat_cnt, w_last_cnt;
   integer r_beat_cnt, r_last_cnt, b_cnt;
   reg pass_seen;
   reg fail_seen;
   reg [63:0] drain_val;
   integer drain_cycles;
   reg error_now;
   reg counts_ok;
   reg diag_mode;
   reg [39:0] preload_addr;
   reg [63:0] preload_data;
   reg [1023:0] preload_file;
   integer preload_fd, preload_rc, preload_n;
   reg allow_dram_read_err;
   reg [39:0] ras_flip_addr;
   reg [31:0] ras_flip_mask;
   reg [39:0] watch_aw_addr;
   reg watch_aw_en;
   integer watch_aw_expected;
   integer watch_aw_cnt;
   reg [39:0] watch_ar_addr;
   reg watch_ar_en;
   integer watch_ar_expected;
   integer watch_ar_cnt;
   reg [39:0] diag_dump_base;
   reg diag_dump_en;
   integer diag_i;
   reg [63:0] diag_dump_val;

   wire any_error = m0_wr_fatal || m0_addr_err || m0_proto_err || m0_wr_err ||
                    m1_wr_fatal || m1_addr_err || m1_proto_err || m1_wr_err ||
                    (dram_read_err && !allow_dram_read_err) || soc_fatal;

   initial begin
      cycles = 0;
      ar_cnt = 0; aw_cnt = 0; w_beat_cnt = 0; w_last_cnt = 0;
      r_beat_cnt = 0; r_last_cnt = 0; b_cnt = 0;
      pass_seen = 1'b0; fail_seen = 1'b0;
      diag_mode = $test$plusargs("diag_mode");
      allow_dram_read_err = $test$plusargs("allow_dram_read_err") ? 1'b1 : 1'b0;
      watch_aw_en = 1'b0; watch_aw_expected = 0; watch_aw_cnt = 0;
      watch_ar_en = 1'b0; watch_ar_expected = 0; watch_ar_cnt = 0;
      diag_dump_en = 1'b0; diag_dump_base = 40'd0; diag_dump_val = 64'd0;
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
      if (preload_n != 0)
         $display("TB: preloaded %0d DRAM words from %0s", preload_n,
                  preload_file);
      if ($value$plusargs("ras_flip_addr=%h", ras_flip_addr)) begin
         if (!$value$plusargs("ras_flip_mask=%h", ras_flip_mask))
            ras_flip_mask = 32'h0000_0001;
         l2mem_ch0.mem_flip(ras_flip_addr, ras_flip_mask);
         $display("TB: mem_flip addr=%h mask=%h", ras_flip_addr, ras_flip_mask);
      end
      if ($value$plusargs("watch_aw_addr=%h", watch_aw_addr)) begin
         watch_aw_en = 1'b1;
         if (!$value$plusargs("watch_aw_expected=%d", watch_aw_expected))
            watch_aw_expected = 1;
      end
      if ($value$plusargs("watch_ar_addr=%h", watch_ar_addr)) begin
         watch_ar_en = 1'b1;
         if (!$value$plusargs("watch_ar_expected=%d", watch_ar_expected))
            watch_ar_expected = 1;
      end
      if ($value$plusargs("diag_dump_base=%h", diag_dump_base))
         diag_dump_en = 1'b1;
      $display("TB: start");
      repeat (20) @(posedge gclk);
      reset_l = 1'b1;
      $display("TB: reset released at %0t", $time);
   end

   always @(posedge gclk) begin
      cycles <= cycles + 1;
      if (m0_arvalid && m0_arready) begin
         ar_cnt <= ar_cnt + 1;
         if (watch_ar_en &&
             (m0_araddr[39:6] == watch_ar_addr[39:6]))
            watch_ar_cnt <= watch_ar_cnt + 1;
      end
      if (m0_awvalid && m0_awready) begin
         aw_cnt <= aw_cnt + 1;
         if (watch_aw_en &&
             (m0_awaddr[39:6] == watch_aw_addr[39:6]))
            watch_aw_cnt <= watch_aw_cnt + 1;
      end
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
         $display("TB: status cyc=%0d tid=%0d word=%h", cycles,
                  status_tid, status_word);
         if (status_word[63:32] == 32'h0) begin
            if (status_word == 64'h1)
               pass_seen <= 1'b1;
            else
               fail_seen <= 1'b1;
         end else begin
            fail_seen <= 1'b1;
         end
      end

      if (any_error) begin
         $display("TB: ERROR fatal=%b addr=%b proto=%b wr=%.0d dram=%b",
                  m0_wr_fatal, m0_addr_err, m0_proto_err, m0_wr_err,
                  dram_read_err);
         fail_seen <= 1'b1;
      end
   end

   initial begin : verdict
      wait (pass_seen || fail_seen);
      if (fail_seen) begin
         $display("SOC FAIL: status monitor reported failure");
         $finish;
      end
      if (diag_mode) begin
         repeat (100) @(posedge gclk);
         #1;
         if (fail_seen || any_error) begin
            $display("SOC DIAG FAIL: status PASS then late error");
            $finish;
         end
         if (watch_aw_en) begin
            $display("TB: AW_WATCH addr=%h line=%h count=%0d expected=%0d",
                     watch_aw_addr, watch_aw_addr[39:6], watch_aw_cnt,
                     watch_aw_expected);
            if (watch_aw_cnt != watch_aw_expected) begin
               $display("SOC DIAG FAIL: watched AXI write count mismatch");
               $finish;
            end
         end
         if (watch_ar_en) begin
            $display("TB: AR_WATCH addr=%h line=%h count=%0d expected=%0d",
                     watch_ar_addr, watch_ar_addr[39:6], watch_ar_cnt,
                     watch_ar_expected);
            if (watch_ar_cnt != watch_ar_expected) begin
               $display("SOC DIAG FAIL: watched AXI read count mismatch");
               $finish;
            end
         end
         if (diag_dump_en) begin
            for (diag_i = 0; diag_i < 4; diag_i = diag_i + 1) begin
               l2mem_ch0.mem_read64(diag_dump_base + diag_i*8, diag_dump_val);
               $display("TB: DUMP addr=%h data=%h",
                        diag_dump_base + diag_i*8, diag_dump_val);
            end
         end
         $display("SOC DIAG PASS status cyc=%0d word=%h", cycles,
                  status_word);
         $finish;
      end
      // PASS status observed: wait for every accepted AXI request to
      // drain (all read beats + RLAST, write beats + WLAST, all B), then
      // re-check late errors and assert the exact expected transaction
      // census before declaring PASS.
      drain_cycles = 0;
      while (!((r_last_cnt == ar_cnt) && (w_last_cnt == aw_cnt) &&
               (b_cnt == aw_cnt) && (r_beat_cnt == 4*ar_cnt) &&
               (w_beat_cnt == 4*w_last_cnt)) &&
             drain_cycles < 10000) begin
         @(posedge gclk);
         drain_cycles = drain_cycles + 1;
      end
      repeat (20) @(posedge gclk);
      #1;
      error_now = fail_seen || any_error;
      counts_ok = (ar_cnt == 3) && (aw_cnt == 2) &&
                  (w_beat_cnt == 8) && (w_last_cnt == 2) &&
                  (r_beat_cnt == 12) && (r_last_cnt == 3) && (b_cnt == 2);
      l2mem_ch0.mem_read64(40'h00_f000_0000, drain_val);
      $display("TB: PASS status cyc=%0d ar=%0d aw=%0d wbeat=%0d wlast=%0d rbeat=%0d rlast=%0d b=%0d dram_word=%h",
               cycles, ar_cnt, aw_cnt, w_beat_cnt, w_last_cnt,
               r_beat_cnt, r_last_cnt, b_cnt, drain_val);
      if (error_now) begin
         $display("SOC FAIL: late error after drain (fail_seen=%b)", fail_seen);
         $finish;
      end
      if (!counts_ok) begin
         $display("SOC FAIL: AXI census mismatch (want ar=3 aw=2 wb=8 wl=2 rb=12 rl=3 b=2)");
         $finish;
      end
      if (drain_val !== 64'h112233aa55667788) begin
         $display("SOC FAIL: DRAM line mismatch got %h", drain_val);
         $finish;
      end
      $display("SOC PASS: boot + UART + timer + DRAM/AXI + IRQ verified");
      $finish;
   end

   initial begin : timeout
      repeat (200000) @(posedge gclk);
      $display("SOC FAIL: timeout cycles=%0d status_seen=%b", cycles, pass_seen);
      $finish;
   end

endmodule
