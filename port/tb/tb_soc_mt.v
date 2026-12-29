// =====================================================================
// port/tb/tb_soc_mt.v - round-39 multithread reset/wake + IRQ target.
//
// Runs port/scripts/soc_mt_boot.s as the Boot ROM on a real SMT4 core:
// thread 0 queues reset/wake CPX packets for threads 1 and 2 through
// the t1_iob THREAD_CTL MMIO page, targets the timer interrupt at thread
// 1 via IRQ_TARGET, then writes status 1.  The bench observes the status
// sink and requires:
//   tid1 alive 0x101, tid2 alive 0x102 (after reset)
//   tid1 wake  0x201, tid2 wake  0x202 (after resume)
//   tid1 irq   0x301 (targeted timer interrupt handler)
//   tid0 done  0x001 (thread0 completion)
// with alive-before-wake and wake-before-irq ordering.  No DRAM/AXI
// traffic is generated; the attached AXI SRAM model stays idle.
// =====================================================================
`timescale 1ns/1ps

module tb_soc_mt #(
   parameter integer ECC_POLICY = 0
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

   t1_soc_top #(.ECC_POLICY(ECC_POLICY)) dut (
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
   integer errors;
   reg seen_a1, seen_a2, seen_w1, seen_w2, seen_irq1, seen_t0;
   reg [63:0] log_word;

   initial begin
      cycles = 0;
      errors = 0;
      seen_a1 = 1'b0; seen_a2 = 1'b0;
      seen_w1 = 1'b0; seen_w2 = 1'b0;
      seen_irq1 = 1'b0; seen_t0 = 1'b0;
      repeat (20) @(posedge gclk);
      reset_l = 1'b1;
      $display("MT: reset released at %0t", $time);
   end

   always @(posedge gclk) begin
      cycles <= cycles + 1;
      if (status_we) begin
         $display("MT: status cyc=%0d tid=%0d word=%h",
                  cycles, status_tid, status_word);
         if (soc_fatal || m0_wr_fatal || m0_addr_err || m0_proto_err ||
             m0_wr_err || dram_read_err) begin
            $display("MT: ERROR rail asserted at status");
            errors = errors + 1;
         end
         case (status_word)
            64'h001: if (status_tid == 2'd0) seen_t0 = 1'b1;
            64'h101: if (status_tid == 2'd1) seen_a1 = 1'b1;
                     else errors = errors + 1;
            64'h102: if (status_tid == 2'd2) seen_a2 = 1'b1;
                     else errors = errors + 1;
            64'h201: begin
                       if (status_tid == 2'd1) seen_w1 = 1'b1;
                       else errors = errors + 1;
                       if (!seen_a1) errors = errors + 1;
                     end
            64'h202: begin
                       if (status_tid == 2'd2) seen_w2 = 1'b1;
                       else errors = errors + 1;
                       if (!seen_a2) errors = errors + 1;
                     end
            64'h301: begin
                       if (status_tid == 2'd1) seen_irq1 = 1'b1;
                       else errors = errors + 1;
                       if (!seen_w1) errors = errors + 1;
                     end
            default: begin
                       $display("MT: unexpected status word %h tid=%0d",
                                status_word, status_tid);
                       errors = errors + 1;
                     end
         endcase
      end
   end

   initial begin : verdict
      integer t;
      t = 0;
      while (!(seen_a1 && seen_a2 && seen_w1 && seen_w2 &&
               seen_irq1 && seen_t0) && t < 500000) begin
         @(posedge gclk);
         t = t + 1;
      end
      repeat (50) @(posedge gclk);
      if (soc_fatal || m0_wr_fatal || m0_addr_err || m0_proto_err ||
          m0_wr_err || dram_read_err)
         errors = errors + 1;
      if (!(seen_a1 && seen_a2 && seen_w1 && seen_w2 && seen_irq1 && seen_t0) ||
          errors != 0) begin
         $display("MT FAIL: a1=%b a2=%b w1=%b w2=%b irq1=%b t0=%b errors=%0d cycles=%0d",
                  seen_a1, seen_a2, seen_w1, seen_w2, seen_irq1,
                  seen_t0, errors, cycles);
         $finish;
      end
      $display("MT PASS: reset/wake tids 1+2, targeted timer IRQ tid1, tid0 done (cycles=%0d)",
               cycles);
      $finish;
   end
endmodule
