`include "t1_l2_geometry.vh"
`timescale 1ns/1ps
// Self-checking 16-way data subbank test (Stage D2b): exercises the
// 4-slice bw_r_l2d chain in scdata_subbank with the target geometry
// header (L2_WAYS=16, L2_FUSE_WREN_BITS=8).  Writes and reads one line
// per one-hot way across all four 4-way slices.
module tb_scdata_subbank_16way;

  reg arst_l, col_offset;
  reg [155:0] decc_in;
  reg efc_scdata_fuse_clk1, efc_scdata_fuse_clk2;
  reg fuse_l2d_data_in, fuse_l2d_rden, fuse_read_data_in, mem_write_disable;
  reg [2:0] fuse_l2d_rid;
  reg [7:0] fuse_l2d_wren;
  reg rclk, se, sehold, si;
  reg [9:0] set;
  reg [15:0] way_sel;
  reg [3:0] word_en;
  reg wr_en;
  reg [155:0] scbuf_scdata_fbdecc_bot, scbuf_scdata_fbdecc_top;
  reg [155:0] scdata_scbuf_decc_bot, scdata_scbuf_decc_top;

  wire [155:0] decc_out;
  wire l2d_fuse_data_out;
  wire se_buf, so;
  wire [155:0] scbuf_scdata_fbdecc_bot_buf, scbuf_scdata_fbdecc_top_buf;
  wire [155:0] scdata_scbuf_decc_c6_bot_buf, scdata_scbuf_decc_c6_top_buf;

  integer k, errors, waitc;
  reg [155:0] DAT [0:15];
  reg [155:0] want;

  localparam [9:0] A = 10'd17;

  scdata_subbank dut (
    .scdata_scbuf_decc_c6_top_buf(scdata_scbuf_decc_c6_top_buf),
    .scdata_scbuf_decc_c6_bot_buf(scdata_scbuf_decc_c6_bot_buf),
    .scbuf_scdata_fbdecc_top_buf(scbuf_scdata_fbdecc_top_buf),
    .scbuf_scdata_fbdecc_bot_buf(scbuf_scdata_fbdecc_bot_buf),
    .l2d_fuse_data_out(l2d_fuse_data_out),
    .decc_out(decc_out),
    .se_buf(se_buf),
    .so(so),
    .way_sel(way_sel),
    .si(si),
    .arst_l(arst_l),
    .col_offset(col_offset),
    .decc_in(decc_in),
    .efc_scdata_fuse_clk1(efc_scdata_fuse_clk1),
    .efc_scdata_fuse_clk2(efc_scdata_fuse_clk2),
    .fuse_l2d_data_in(fuse_l2d_data_in),
    .fuse_l2d_rden(fuse_l2d_rden),
    .fuse_l2d_rid(fuse_l2d_rid),
    .fuse_l2d_wren(fuse_l2d_wren),
    .fuse_read_data_in(fuse_read_data_in),
    .mem_write_disable(mem_write_disable),
    .rclk(rclk),
    .scbuf_scdata_fbdecc_bot(scbuf_scdata_fbdecc_bot),
    .scbuf_scdata_fbdecc_top(scbuf_scdata_fbdecc_top),
    .scdata_scbuf_decc_bot(scdata_scbuf_decc_bot),
    .scdata_scbuf_decc_top(scdata_scbuf_decc_top),
    .se(se),
    .sehold(sehold),
    .set(set),
    .word_en(word_en),
    .wr_en(wr_en)
  );

  task tick;
    begin
      #5 rclk = 1'b1;
      #5 rclk = 1'b0;
      #1;
    end
  endtask

  task clr;
    begin
      wr_en = 0;
      col_offset = 0;
      set = 0;
      way_sel = 16'b0;
      word_en = 4'b0;
      decc_in = 156'b0;
    end
  endtask

  initial begin
    errors = 0;
    if (`L2_FUSE_WREN_BITS != 8) begin
      errors = errors + 1;
      $display("FAIL fuse wren width %0d", `L2_FUSE_WREN_BITS);
    end
    rclk = 0;
    arst_l = 1;
    col_offset = 0;
    decc_in = 156'b0;
    efc_scdata_fuse_clk1 = 0; efc_scdata_fuse_clk2 = 0;
    fuse_l2d_data_in = 0; fuse_l2d_rden = 0;
    fuse_l2d_rid = 0; fuse_l2d_wren = 0;
    fuse_read_data_in = 0; mem_write_disable = 0;
    se = 0; sehold = 0; si = 0;
    set = 0; way_sel = 16'b0; word_en = 0; wr_en = 0;
    scbuf_scdata_fbdecc_bot = 0; scbuf_scdata_fbdecc_top = 0;
    scdata_scbuf_decc_bot = 0; scdata_scbuf_decc_top = 0;
    clr;
    for (k = 0; k < 16; k = k + 1)
      DAT[k] = {39'h010000000 + k, 39'h020000000 + k,
                39'h030000000 + k, 39'h040000000 + k};
    tick; tick;

    // Write every way at set A with a distinct 156-bit line.
    for (k = 0; k < 16; k = k + 1) begin
      clr;
      wr_en = 1;
      col_offset = 1;
      set = A;
      way_sel = (16'b1 << k);
      word_en = 4'b1111;
      decc_in = DAT[k];
      tick;
      clr;
      tick; // clear stop_1_cyc in the active slice
    end

    // Read every way back.  The chain may add a cycle per slice for the
    // data to surface; wait until it matches or 8 cycles fail.
    for (k = 0; k < 16; k = k + 1) begin
      clr;
      wr_en = 0;
      col_offset = 1;
      set = A;
      way_sel = (16'b1 << k);
      tick;
      clr;
      want = DAT[k];
      waitc = 0;
      while (decc_out !== want && waitc < 8) begin
        tick;
        waitc = waitc + 1;
      end
      if (decc_out !== want) begin
        errors = errors + 1;
        $display("FAIL way%0d got=%h exp=%h", k, decc_out, want);
      end
      tick; // let idle state settle
    end

    if (errors == 0)
      $display("SCDATA SUBBANK 16WAY PASS: 16 one-hot ways across 4 data slices");
    else
      $display("SCDATA SUBBANK 16WAY FAIL errors=%0d", errors);
    $finish(0);
  end

endmodule
