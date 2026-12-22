`timescale 1ns/1ps
// Scrub-behavior unit bench for bw_r_rf16x32 and bw_r_rf32x108.
// Rounds 27/28 controller-triggered scrub:
// Section A: SCRUB_EN=1 with an informal t1_reset_ctl model.  scrub_rst_l
//   starts asserted low (POR), async-reset holding the FSM in IDLE; array
//   preloaded with all 1s.  scrub_done must be 0 (fail-closed) during reset.
//   After scrub_rst_l release, scrub_start=0 gates scrub off (ones survive);
//   then scrub_start=1 launches the post-POR scrub, zeroing every array bit
//   in ~32-34 cycles with dout masked to 0 and scrub_done rising at completion.
// Section B: re-POR mid-scrub aborts (scrub_done drops, writes stop), then the
//   post-release scrub_start restarts and completes; scrub_done is fail-closed
//   again when scrub_rst_l re-asserts after DONE.
// Section C: both wrappers with default SCRUB_EN=0.  scrub inputs ignored;
//   scrub_done tied to 1; the array must NOT be scrubbed (contents survive).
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
  reg         r16_scrub_start, r16_scrub_rst_l;
  wire        r16_scrub_done;

  reg [107:0] r32_din;
  reg [4:0]   r32_rd_adr1, r32_rd_adr2, r32_wr_adr;
  reg         r32_sel_rdaddr1, r32_read_en, r32_wr_en;
  reg [3:0]   r32_word_wen;
  reg         r32_rst_tri_en, r32_se, r32_si, r32_reset_l, r32_sehold;
  wire [107:0] dout32;
  wire        so32;
  reg         r32_scrub_start, r32_scrub_rst_l;
  wire        r32_scrub_done;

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
  wire        scrub_done16_ns;

  reg [107:0] n32_din;
  reg [4:0]   n32_rd_adr1, n32_rd_adr2, n32_wr_adr;
  reg         n32_sel_rdaddr1, n32_read_en, n32_wr_en;
  reg [3:0]   n32_word_wen;
  reg         n32_rst_tri_en, n32_se, n32_si, n32_reset_l, n32_sehold;
  wire [107:0] dout32_ns;
  wire        so32_ns;
  wire        scrub_done32_ns;

  integer cycle, t, i, j;
  integer bad_dout;
  integer ones16_pre, ones32_pre;
  integer zero16_tick, zero32_tick;
  integer done16_tick, done32_tick;
  integer done16, done32;
  integer ns16_pre, ns32_pre;
  integer ns16_post, ns32_post;
  integer partial16, partial32;
  integer restart16_tick, restart32_tick;
  integer restart_done16, restart_done32;
  reg [107:0] tmpw;
  reg [511:0] tmpv;

  bw_r_rf16x32 #(.SCRUB_EN(1)) dut16 (
    .dout(dout16), .so(so16),
    .rclk(rclk), .se(r16_se), .si(r16_si), .reset_l(r16_reset_l),
    .sehold(r16_sehold), .rst_tri_en(r16_rst_tri_en),
    .rd_adr1(r16_rd_adr1), .rd_adr2(r16_rd_adr2),
    .rd_adr1_sel(r16_rd_adr1_sel), .rd_en(r16_rd_en),
    .wr_adr(r16_wr_adr), .wr_en(r16_wr_en), .bit_wen(r16_bit_wen),
    .din(r16_din),
    .scrub_start(r16_scrub_start), .scrub_rst_l(r16_scrub_rst_l),
    .scrub_done(r16_scrub_done)
  );

  bw_r_rf32x108 #(.SCRUB_EN(1)) dut32 (
    .dout(dout32), .so(so32),
    .din(r32_din), .rd_adr1(r32_rd_adr1), .rd_adr2(r32_rd_adr2),
    .sel_rdaddr1(r32_sel_rdaddr1), .wr_adr(r32_wr_adr),
    .read_en(r32_read_en), .wr_en(r32_wr_en), .word_wen(r32_word_wen),
    .rst_tri_en(r32_rst_tri_en), .rclk(rclk), .se(r32_se), .si(r32_si),
    .reset_l(r32_reset_l), .sehold(r32_sehold),
    .scrub_start(r32_scrub_start), .scrub_rst_l(r32_scrub_rst_l),
    .scrub_done(r32_scrub_done)
  );

  bw_r_rf16x32 #(.SCRUB_EN(0)) dut16_ns (
    .dout(dout16_ns), .so(so16_ns),
    .rclk(rclk), .se(n16_se), .si(n16_si), .reset_l(n16_reset_l),
    .sehold(n16_sehold), .rst_tri_en(n16_rst_tri_en),
    .rd_adr1(n16_rd_adr1), .rd_adr2(n16_rd_adr2),
    .rd_adr1_sel(n16_rd_adr1_sel), .rd_en(n16_rd_en),
    .wr_adr(n16_wr_adr), .wr_en(n16_wr_en), .bit_wen(n16_bit_wen),
    .din(n16_din),
    .scrub_start(1'b0), .scrub_rst_l(1'b1), .scrub_done(scrub_done16_ns)
  );

  bw_r_rf32x108 #(.SCRUB_EN(0)) dut32_ns (
    .dout(dout32_ns), .so(so32_ns),
    .din(n32_din), .rd_adr1(n32_rd_adr1), .rd_adr2(n32_rd_adr2),
    .sel_rdaddr1(n32_sel_rdaddr1), .wr_adr(n32_wr_adr),
    .read_en(n32_read_en), .wr_en(n32_wr_en), .word_wen(n32_word_wen),
    .rst_tri_en(n32_rst_tri_en), .rclk(rclk), .se(n32_se), .si(n32_si),
    .reset_l(n32_reset_l), .sehold(n32_sehold),
    .scrub_start(1'b0), .scrub_rst_l(1'b1), .scrub_done(scrub_done32_ns)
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
    rclk = 1'b0;

    // defaults: resets high, all write/read off, scrub idle
    r16_reset_l = 1'b1; r16_se = 1'b0; r16_si = 1'b0;
    r16_sehold = 1'b0; r16_rst_tri_en = 1'b0;
    r16_rd_en = 1'b0; r16_rd_adr1_sel = 1'b1;
    r16_rd_adr1 = 7'd0; r16_rd_adr2 = 7'd0;
    r16_wr_adr = 5'd0; r16_wr_en = 1'b0;
    r16_bit_wen = 16'hFFFF; r16_din = 1'b0;
    r16_scrub_start = 1'b0; r16_scrub_rst_l = 1'b1;

    r32_reset_l = 1'b1; r32_se = 1'b0; r32_si = 1'b0;
    r32_sehold = 1'b0; r32_rst_tri_en = 1'b0;
    r32_rd_adr1 = 5'd0; r32_rd_adr2 = 5'd0;
    r32_sel_rdaddr1 = 1'b1; r32_read_en = 1'b0; r32_wr_en = 1'b0;
    r32_word_wen = 4'hF; r32_din = 108'b0; r32_wr_adr = 5'd0;
    r32_scrub_start = 1'b0; r32_scrub_rst_l = 1'b1;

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

    // Assert controller POR reset (scrub_rst_l) low just before first clock.
    #1;
    r16_scrub_rst_l = 1'b0;
    r32_scrub_rst_l = 1'b0;
    tick;

    // ================================================================
    // Section A: SCRUB_EN=1, post-POR controller-triggered scrub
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

    // A2. Fail-closed during controller POR reset: scrub_done must be 0.
    $display("RESET_DONE done16=%b done32=%b",
             r16_scrub_done, r32_scrub_done);
    $display("RESET_DONE_FAILCLOSED_PASS=%0d",
             (r16_scrub_done === 1'b0) && (r32_scrub_done === 1'b0));

    // A3. Release scrub_rst_l first; with scrub_start still 0 the scrub
    // must NOT run (ones survive release).  Then raise scrub_start.
    r16_scrub_rst_l = 1'b1;
    r32_scrub_rst_l = 1'b1;
    tick;
    tick;
    $display("PRE_START ones16=%0d ones32=%0d done16=%b done32=%b",
             ones16(0), ones32(0), r16_scrub_done, r32_scrub_done);
    $display("PRE_START_GATED_PASS=%0d",
             (ones16(0) == 512) && (ones32(0) == 3456) &&
             (r16_scrub_done === 1'b0) && (r32_scrub_done === 1'b0));

    r16_scrub_start = 1'b1;
    r32_scrub_start = 1'b1;

    bad_dout = 0;
    zero16_tick = -1;
    zero32_tick = -1;
    done16_tick = -1;
    done32_tick = -1;
    for (t = 1; t <= 40; t = t + 1) begin
      tick;
      if (dout16 !== 4'b0000) bad_dout = bad_dout + 1;
      if (dout32 !== 108'b0)  bad_dout = bad_dout + 1;
      if (zero16_tick < 0 && ones16(0) == 0) zero16_tick = t;
      if (zero32_tick < 0 && ones32(0) == 0) zero32_tick = t;
      if (done16_tick < 0 && r16_scrub_done === 1'b1) done16_tick = t;
      if (done32_tick < 0 && r32_scrub_done === 1'b1) done32_tick = t;
    end

    $display("SCRUB16 zero_at_tick=%0d done_at_tick=%0d final_ones=%0d",
             zero16_tick, done16_tick, ones16(0));
    $display("SCRUB32 zero_at_tick=%0d done_at_tick=%0d final_ones=%0d",
             zero32_tick, done32_tick, ones32(0));
    $display("SCRUB_DOUT_NONZERO_SAMPLES=%0d", bad_dout);
    $display("SCRUB16_PASS=%0d", (zero16_tick >= 32 && zero16_tick <= 34) &&
                                  (ones16(0) == 0) && (done16_tick > 0));
    $display("SCRUB32_PASS=%0d", (zero32_tick >= 32 && zero32_tick <= 34) &&
                                  (ones32(0) == 0) && (done32_tick > 0));
    $display("DOUT_ZERO_PASS=%0d", (bad_dout == 0));

    // A4. While reset_l is low (after done) the wrapper is transparent and
    // normal reset gating resumes: a write of 1 must be suppressed, array
    // stays zero.
    r16_reset_l = 1'b0;
    r32_reset_l = 1'b0;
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

    // A5. Release reset_l; normal write/read must work (transparent).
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
    r16_scrub_start = 1'b0;
    r32_scrub_start = 1'b0;

    // ================================================================
    // Section B: re-POR mid-scrub abort + restart
    // ================================================================
    // B1. Preload all 1s again while scrub_rst_l high, scrub_start low.
    r16_wr_en = 1'b1; r16_din = 1'b1; r16_bit_wen = 16'hFFFF;
    r32_wr_en = 1'b1; r32_din = {108{1'b1}}; r32_word_wen = 4'hF;
    for (i = 0; i < 32; i = i + 1) begin
      r16_wr_adr = i[4:0];
      r32_wr_adr = i[4:0];
      tick;
    end
    r16_wr_en = 1'b0;
    r32_wr_en = 1'b0;
    tick;
    $display("REPOR_PRELOAD ones16=%0d ones32=%0d", ones16(0), ones32(0));

    // B2. Re-POR the controller: scrub_rst_l low returns the completed FSM
    // to IDLE, then release.  Start scrub, run 4 cycles (partial progress),
    // then re-assert POR (scrub_rst_l low, scrub_start low) mid-scrub.
    r16_scrub_rst_l = 1'b0;
    r32_scrub_rst_l = 1'b0;
    #1;
    r16_scrub_rst_l = 1'b1;
    r32_scrub_rst_l = 1'b1;
    tick;
    r16_scrub_start = 1'b1;
    r32_scrub_start = 1'b1;
    for (t = 0; t < 5; t = t + 1)
      tick;
    r16_scrub_rst_l = 1'b0;
    r32_scrub_rst_l = 1'b0;
    r16_scrub_start = 1'b0;
    r32_scrub_start = 1'b0;
    #1;
    partial16 = ones16(0);
    partial32 = ones32(0);
    $display("REPOR_ABORT partial16=%0d partial32=%0d done16=%b done32=%b",
             partial16, partial32, r16_scrub_done, r32_scrub_done);
    $display("REPOR_ABORT_PASS=%0d",
             (partial16 < 512) && (partial16 > 0) &&
             (partial32 < 3456) && (partial32 > 0) &&
             (r16_scrub_done === 1'b0) && (r32_scrub_done === 1'b0));

    // B3. Hold POR low for 3 clocks: no further writes, done stays low.
    for (t = 0; t < 3; t = t + 1)
      tick;
    $display("REPOR_HOLD ones16=%0d ones32=%0d done16=%b done32=%b",
             ones16(0), ones32(0), r16_scrub_done, r32_scrub_done);
    $display("REPOR_HOLD_PASS=%0d",
             (ones16(0) == partial16) && (ones32(0) == partial32) &&
             (r16_scrub_done === 1'b0) && (r32_scrub_done === 1'b0));

    // B4. Release POR and restart scrub via scrub_start; it must run cleanly
    // from address 0 and zero all bits, raising scrub_done.
    r16_scrub_rst_l = 1'b1;
    r32_scrub_rst_l = 1'b1;
    tick;
    r16_scrub_start = 1'b1;
    r32_scrub_start = 1'b1;
    restart16_tick = -1;
    restart32_tick = -1;
    restart_done16 = -1;
    restart_done32 = -1;
    for (t = 1; t <= 40; t = t + 1) begin
      tick;
      if (restart16_tick < 0 && ones16(0) == 0) restart16_tick = t;
      if (restart32_tick < 0 && ones32(0) == 0) restart32_tick = t;
      if (restart_done16 < 0 && r16_scrub_done === 1'b1) restart_done16 = t;
      if (restart_done32 < 0 && r32_scrub_done === 1'b1) restart_done32 = t;
    end
    $display("REPOR_RESTART zero16_tick=%0d done16_tick=%0d ones16=%0d zero32_tick=%0d done32_tick=%0d ones32=%0d",
             restart16_tick, restart_done16, ones16(0),
             restart32_tick, restart_done32, ones32(0));
    $display("REPOR_RESTART_PASS=%0d",
             (restart16_tick >= 32 && restart16_tick <= 34) &&
             (restart32_tick >= 32 && restart32_tick <= 34) &&
             (restart_done16 > 0) && (restart_done32 > 0) &&
             (ones16(0) == 0) && (ones32(0) == 0));

    // B5. After DONE, re-asserting scrub_rst_l drops scrub_done fail-closed;
    // releasing without scrub_start leaves it low (needs fresh trigger).
    r16_scrub_start = 1'b0;
    r32_scrub_start = 1'b0;
    r16_scrub_rst_l = 1'b0;
    r32_scrub_rst_l = 1'b0;
    #1;
    $display("REPOR_DONE_DROP done16=%b done32=%b",
             r16_scrub_done, r32_scrub_done);
    r16_scrub_rst_l = 1'b1;
    r32_scrub_rst_l = 1'b1;
    tick;
    $display("REPOR_DONE_REL done16=%b done32=%b",
             r16_scrub_done, r32_scrub_done);
    $display("REPOR_DONE_FAILCLOSED_PASS=%0d",
             (r16_scrub_done === 1'b0) && (r32_scrub_done === 1'b0));

    // ================================================================
    // Section C: SCRUB_EN=0 (default) - no scrub, done tied 1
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
    $display("NOSCRUB_PRELOAD ones16=%0d ones32=%0d done16=%b done32=%b",
             ns16_pre, ns32_pre, scrub_done16_ns, scrub_done32_ns);
    $display("NOSCRUB_DONE_TIED_PASS=%0d",
             (scrub_done16_ns === 1'b1) && (scrub_done32_ns === 1'b1));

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
