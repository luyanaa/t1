`timescale 1ns/1ps
// Scrub-behavior unit bench for bw_r_rf16x32 and bw_r_rf32x108.
// Section A: both wrappers with SCRUB_EN=1.  Array preloaded with all 1s,
//   then reset_l asserted low with rclk running; scrub must zero every
//   array bit in ~32-34 cycles, dout must stay 0, and after the drain
//   cycle the wrapper must be permanently transparent (normal reset gating
//   resumes while reset_l low; after release a normal write/read works).
// Section B: both wrappers with default SCRUB_EN=0.  Same shape must NOT
//   scrub the array (contents survive reset).
// Array contents are observed via XMR (dut.core.idcv_ary / inq_ary) and
// compressed deterministically with popcounts.  No $time in output.
module tb_t1mem_scrub;

  reg rclk;

  // ---- SCRUB_EN=1 instances
  reg         r16_reset_l, r16_se, r16_si, r16_sehold, r16_rst_tri_en;
  reg         r16_rd_en, r16_rd_adr1_sel;
  reg [6:0]   r16_rd_adr1, r16_rd_adr2;
  reg [6:2]   r16_wr_adr;
  reg         r16_wr_en;
  reg [15:0]  r16_bit_wen;
  reg         r16_din;
  wire [3:0]  dout16;
  wire        so16;

  reg [107:0] r32_din;
  reg [4:0]   r32_rd_adr1, r32_rd_adr2, r32_wr_adr;
  reg         r32_sel_rdaddr1, r32_read_en, r32_wr_en;
  reg [3:0]   r32_word_wen;
  reg         r32_rst_tri_en, r32_se, r32_si, r32_reset_l, r32_sehold;
  wire [107:0] dout32;
  wire        so32;

  // ---- SCRUB_EN=0 instances (parameter isolation check)
  reg         n16_reset_l, n16_se, n16_si, n16_sehold, n16_rst_tri_en;
  reg         n16_rd_en, n16_rd_adr1_sel;
  reg [6:0]   n16_rd_adr1, n16_rd_adr2;
  reg [6:2]   n16_wr_adr;
  reg         n16_wr_en;
  reg [15:0]  n16_bit_wen;
  reg         n16_din;
  wire [3:0]  dout16_ns;
  wire        so16_ns;

  reg [107:0] n32_din;
  reg [4:0]   n32_rd_adr1, n32_rd_adr2, n32_wr_adr;
  reg         n32_sel_rdaddr1, n32_read_en, n32_wr_en;
  reg [3:0]   n32_word_wen;
  reg         n32_rst_tri_en, n32_se, n32_si, n32_reset_l, n32_sehold;
  wire [107:0] dout32_ns;
  wire        so32_ns;

  integer cycle, t, i, j;
  integer bad_dout;
  integer ones16_pre, ones32_pre;
  integer zero16_tick, zero32_tick;
  integer done16, done32;
  integer ns16_pre, ns32_pre;
  integer ns16_post, ns32_post;
  reg [107:0] tmpw;
  reg [511:0] tmpv;

  bw_r_rf16x32 #(.SCRUB_EN(1)) dut16 (
    .dout(dout16), .so(so16),
    .rclk(rclk), .se(r16_se), .si(r16_si), .reset_l(r16_reset_l),
    .sehold(r16_sehold), .rst_tri_en(r16_rst_tri_en),
    .rd_adr1(r16_rd_adr1), .rd_adr2(r16_rd_adr2),
    .rd_adr1_sel(r16_rd_adr1_sel), .rd_en(r16_rd_en),
    .wr_adr(r16_wr_adr), .wr_en(r16_wr_en), .bit_wen(r16_bit_wen),
    .din(r16_din)
  );

  bw_r_rf32x108 #(.SCRUB_EN(1)) dut32 (
    .dout(dout32), .so(so32),
    .din(r32_din), .rd_adr1(r32_rd_adr1), .rd_adr2(r32_rd_adr2),
    .sel_rdaddr1(r32_sel_rdaddr1), .wr_adr(r32_wr_adr),
    .read_en(r32_read_en), .wr_en(r32_wr_en), .word_wen(r32_word_wen),
    .rst_tri_en(r32_rst_tri_en), .rclk(rclk), .se(r32_se), .si(r32_si),
    .reset_l(r32_reset_l), .sehold(r32_sehold)
  );

  bw_r_rf16x32 #(.SCRUB_EN(0)) dut16_ns (
    .dout(dout16_ns), .so(so16_ns),
    .rclk(rclk), .se(n16_se), .si(n16_si), .reset_l(n16_reset_l),
    .sehold(n16_sehold), .rst_tri_en(n16_rst_tri_en),
    .rd_adr1(n16_rd_adr1), .rd_adr2(n16_rd_adr2),
    .rd_adr1_sel(n16_rd_adr1_sel), .rd_en(n16_rd_en),
    .wr_adr(n16_wr_adr), .wr_en(n16_wr_en), .bit_wen(n16_bit_wen),
    .din(n16_din)
  );

  bw_r_rf32x108 #(.SCRUB_EN(0)) dut32_ns (
    .dout(dout32_ns), .so(so32_ns),
    .din(n32_din), .rd_adr1(n32_rd_adr1), .rd_adr2(n32_rd_adr2),
    .sel_rdaddr1(n32_sel_rdaddr1), .wr_adr(n32_wr_adr),
    .read_en(n32_read_en), .wr_en(n32_wr_en), .word_wen(n32_word_wen),
    .rst_tri_en(n32_rst_tri_en), .rclk(rclk), .se(n32_se), .si(n32_si),
    .reset_l(n32_reset_l), .sehold(n32_sehold)
  );

  task tick;
    begin
      #5 rclk = 1'b1;
      #5 rclk = 1'b0;
      cycle = cycle + 1;
      #1;
    end
  endtask

  function integer ones16;
    input dummy;
    integer k;
    begin
      tmpv = dut16.core.idcv_ary;
      ones16 = 0;
      for (k = 0; k < 512; k = k + 1)
        ones16 = ones16 + tmpv[k];
    end
  endfunction

  function integer ones32;
    input dummy;
    integer k, b;
    begin
      ones32 = 0;
      for (k = 0; k < 32; k = k + 1) begin
        tmpw = dut32.core.inq_ary[k];
        for (b = 0; b < 108; b = b + 1)
          ones32 = ones32 + tmpw[b];
      end
    end
  endfunction

  function integer ones16_ns;
    input dummy;
    integer k;
    begin
      tmpv = dut16_ns.core.idcv_ary;
      ones16_ns = 0;
      for (k = 0; k < 512; k = k + 1)
        ones16_ns = ones16_ns + tmpv[k];
    end
  endfunction

  function integer ones32_ns;
    input dummy;
    integer k, b;
    begin
      ones32_ns = 0;
      for (k = 0; k < 32; k = k + 1) begin
        tmpw = dut32_ns.core.inq_ary[k];
        for (b = 0; b < 108; b = b + 1)
          ones32_ns = ones32_ns + tmpw[b];
      end
    end
  endfunction

  initial begin
    cycle = 0;
    bad_dout = 0;
    zero16_tick = -1;
    zero32_tick = -1;
    rclk = 1'b0;

    // defaults: resets high, all write/read off
    r16_reset_l = 1'b1; r16_se = 1'b0; r16_si = 1'b0;
    r16_sehold = 1'b0; r16_rst_tri_en = 1'b0;
    r16_rd_en = 1'b0; r16_rd_adr1_sel = 1'b1;
    r16_rd_adr1 = 7'd0; r16_rd_adr2 = 7'd0;
    r16_wr_adr = 5'd0; r16_wr_en = 1'b0;
    r16_bit_wen = 16'hFFFF; r16_din = 1'b0;

    r32_reset_l = 1'b1; r32_se = 1'b0; r32_si = 1'b0;
    r32_sehold = 1'b0; r32_rst_tri_en = 1'b0;
    r32_rd_adr1 = 5'd0; r32_rd_adr2 = 5'd0;
    r32_sel_rdaddr1 = 1'b1; r32_read_en = 1'b0; r32_wr_en = 1'b0;
    r32_word_wen = 4'hF; r32_din = 108'b0; r32_wr_adr = 5'd0;

    n16_reset_l = 1'b1; n16_se = 1'b0; n16_si = 1'b0;
    n16_sehold = 1'b0; n16_rst_tri_en = 1'b0;
    n16_rd_en = 1'b0; n16_rd_adr1_sel = 1'b1;
    n16_rd_adr1 = 7'd0; n16_rd_adr2 = 7'd0;
    n16_wr_adr = 5'd0; n16_wr_en = 1'b0;
    n16_bit_wen = 16'hFFFF; n16_din = 1'b0;

    n32_reset_l = 1'b1; n32_se = 1'b0; n32_si = 1'b0;
    n32_sehold = 1'b0; n32_rst_tri_en = 1'b0;
    n32_rd_adr1 = 5'd0; n32_rd_adr2 = 5'd0;
    n32_sel_rdaddr1 = 1'b1; n32_read_en = 1'b0; n32_wr_en = 1'b0;
    n32_word_wen = 4'hF; n32_din = 108'b0; n32_wr_adr = 5'd0;

    tick;

    // ================================================================
    // Section A: SCRUB_EN=1
    // ================================================================
    // A1. Preload every bit with 1 using the normal (transparent) port.
    r16_wr_en = 1'b1; r16_din = 1'b1; r16_bit_wen = 16'hFFFF;
    r16_rd_en = 1'b0; r16_rst_tri_en = 1'b0; r16_sehold = 1'b0;
    r32_wr_en = 1'b1; r32_din = {108{1'b1}}; r32_word_wen = 4'hF;
    r32_read_en = 1'b0; r32_rst_tri_en = 1'b0; r32_sehold = 1'b0;
    for (i = 0; i < 32; i = i + 1) begin
      r16_wr_adr = i[4:0];
      r32_wr_adr = i[4:0];
      tick;
    end
    r16_wr_en = 1'b0;
    r32_wr_en = 1'b0;
    tick;

    ones16_pre = ones16(0);
    ones32_pre = ones32(0);
    $display("PRELOAD ones16=%0d ones32=%0d dout16=%b dout32=%h",
             ones16_pre, ones32_pre, dout16, dout32);

    // A2. Assert reset_l low with clock running; scrub must run.
    r16_reset_l = 1'b0;
    r32_reset_l = 1'b0;

    bad_dout = 0;
    zero16_tick = -1;
    zero32_tick = -1;
    for (t = 1; t <= 40; t = t + 1) begin
      tick;
      if (dout16 !== 4'b0000) bad_dout = bad_dout + 1;
      if (dout32 !== 108'b0)  bad_dout = bad_dout + 1;
      if (zero16_tick < 0 && ones16(0) == 0) zero16_tick = t;
      if (zero32_tick < 0 && ones32(0) == 0) zero32_tick = t;
    end

    $display("SCRUB16 zero_at_tick=%0d final_ones=%0d",
             zero16_tick, ones16(0));
    $display("SCRUB32 zero_at_tick=%0d final_ones=%0d",
             zero32_tick, ones32(0));
    $display("SCRUB_DOUT_NONZERO_SAMPLES=%0d", bad_dout);
    $display("SCRUB16_PASS=%0d", (zero16_tick >= 32 && zero16_tick <= 34) &&
                                  (ones16(0) == 0));
    $display("SCRUB32_PASS=%0d", (zero32_tick >= 32 && zero32_tick <= 34) &&
                                  (ones32(0) == 0));
    $display("DOUT_ZERO_PASS=%0d", (bad_dout == 0));

    // A3. While reset_l is still low (after done) the wrapper is
    // transparent and normal reset gating resumes: a write of 1 must be
    // suppressed, array stays zero.
    r16_wr_en = 1'b1; r16_din = 1'b1; r16_bit_wen = 16'hFFFF;
    r16_wr_adr = 5'd0;
    r32_wr_en = 1'b1; r32_din = {108{1'b1}}; r32_word_wen = 4'hF;
    r32_wr_adr = 5'd0;
    tick;
    r16_wr_en = 1'b0;
    r32_wr_en = 1'b0;
    tick;
    $display("POST_DONE_RST_LOW ones16=%0d ones32=%0d",
             ones16(0), ones32(0));
    $display("POST_DONE_RST_LOW_PASS=%0d",
             (ones16(0) == 0) && (ones32(0) == 0));

    // A4. Release reset_l; normal write/read must work (transparent).
    r16_reset_l = 1'b1;
    r32_reset_l = 1'b1;
    tick;

    r16_wr_en = 1'b1; r16_din = 1'b1; r16_bit_wen = 16'hFFFF;
    r16_wr_adr = 5'd0;
    r32_wr_en = 1'b1; r32_din = {108{1'b1}}; r32_word_wen = 4'hF;
    r32_wr_adr = 5'd0;
    tick;
    r16_wr_en = 1'b0;
    r32_wr_en = 1'b0;

    r16_rd_en = 1'b1; r16_rd_adr1 = 7'd0; r16_rd_adr2 = 7'd0;
    r16_rd_adr1_sel = 1'b1;
    r32_read_en = 1'b1; r32_rd_adr1 = 5'd0; r32_rd_adr2 = 5'd0;
    r32_sel_rdaddr1 = 1'b1;
    tick;
    $display("TRANSPARENT ones16=%0d dout16=%b ones32=%0d dout32=%h",
             ones16(0), dout16, ones32(0), dout32);
    $display("TRANSPARENT_PASS=%0d",
             (ones16(0) == 16) && (dout16 == 4'b1111) &&
             (ones32(0) == 108) && (dout32 == {108{1'b1}}));
    r16_rd_en = 1'b0;
    r32_read_en = 1'b0;

    // ================================================================
    // Section B: SCRUB_EN=0 (default) - no scrub on reset
    // ================================================================
    n16_wr_en = 1'b1; n16_din = 1'b1; n16_bit_wen = 16'hFFFF;
    n16_rd_en = 1'b0; n16_rst_tri_en = 1'b0; n16_sehold = 1'b0;
    n32_wr_en = 1'b1; n32_din = {108{1'b1}}; n32_word_wen = 4'hF;
    n32_read_en = 1'b0; n32_rst_tri_en = 1'b0; n32_sehold = 1'b0;
    for (i = 0; i < 32; i = i + 1) begin
      n16_wr_adr = i[4:0];
      n32_wr_adr = i[4:0];
      tick;
    end
    n16_wr_en = 1'b0;
    n32_wr_en = 1'b0;
    tick;

    ns16_pre = ones16_ns(0);
    ns32_pre = ones32_ns(0);
    $display("NOSCRUB_PRELOAD ones16=%0d ones32=%0d", ns16_pre, ns32_pre);

    n16_reset_l = 1'b0;
    n32_reset_l = 1'b0;
    bad_dout = 0;
    for (t = 1; t <= 40; t = t + 1) begin
      tick;
      if (dout16_ns !== 4'b0000) bad_dout = bad_dout + 1;
      if (dout32_ns !== 108'b0)  bad_dout = bad_dout + 1;
    end
    n16_reset_l = 1'b1;
    n32_reset_l = 1'b1;
    tick;

    ns16_post = ones16_ns(0);
    ns32_post = ones32_ns(0);
    $display("NOSCRUB_POSTRESET ones16=%0d ones32=%0d dout_bad=%0d",
             ns16_post, ns32_post, bad_dout);
    $display("NOSCRUB_SURVIVES_PASS=%0d",
             (ns16_post == ns16_pre) && (ns32_post == ns32_pre) &&
             (ns16_pre == 512) && (ns32_pre == 3456));

    $display("TB_DONE");
    $finish(0);
  end

endmodule
