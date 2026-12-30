`include "t1_l2_geometry.vh"
`timescale 1ns/1ps
// Golden behavior harness for bw_r_l2d (unmodified RTL).
// Structural wrapper around two bw_r_l2d_32k instances (mem_0, mem_1) and
// rep_bot/rep_top polarity inverters.  Top-level ports are positive-polarity;
// mem_0 uses way_sel[9:8], mem_1 uses way_sel[11:10] (each 2-bit positive
// local way_sel: bit0=way0, bit1=way1 after rep_bot inversion).  Each mem is
// 65536 x 156b? No: 1024 sets x 2 ways x 156b = 4 x 39b words.  Inputs capture
// on posedge rclk; array read/RMW write is combinational from the d1 regs
// right after that posedge (no negedge access).  An active read cycle drives
// decc_out=all-X; the read result is presented on the following cycle through
// decc_out_d1/keep_rd_out ORed with decc_read_in (mem_0.decc_out feeds
// mem_1.decc_read_in).  No read/reset zeroes the output.  stop_1_cyc kills
// the next cycle's col_offset when col_offset&|way_sel; mem_write_disable
// forces col_offset=0.  sehold muxes wr_en/set/way_sel/word_en/col_offset but
// decc_in_d1 is captured unconditionally.  Data arrays are POR-cleared under
// RTL_L2_POR_INIT; pipeline regs are not.
module tb_t1mem_l2d;

  reg        arst_l;
  reg        col_offset;
  reg [155:0] decc_in;
  reg [155:0] decc_read_in;
  reg        efc_scdata_fuse_clk1, efc_scdata_fuse_clk2;
  reg        fuse_l2d_data_in;
  reg        fuse_l2d_rden;
  reg [2:0]  fuse_l2d_rid;
  reg [`L2_FUSE_WREN_BITS-1:0] fuse_l2d_wren;
  reg        fuse_read_data_in;
  reg        mem_write_disable;
  reg        rclk;
  reg [155:0] scbuf_scdata_fbdecc_bot, scbuf_scdata_fbdecc_top;
  reg [155:0] scdata_scbuf_decc_bot, scdata_scbuf_decc_top;
  reg        se, sehold, si;
  reg [9:0]  set;
  reg [`L2_WAY_HI:0] way_sel;
  reg [3:0]  word_en;
  reg        wr_en;

  wire [155:0] decc_out;
  wire         l2d_fuse_data_out;
  wire         so;

  integer cycle;
  integer s;
  reg [155:0] D1, D2, D3, D4, E, PAT, D30, D31, D32;

  localparam [9:0] S20 = 10'd20;
  localparam [9:0] S21 = 10'd21;
  localparam [9:0] S22 = 10'd22;
  localparam [9:0] S23 = 10'd23;
  localparam [9:0] S26 = 10'd26;
  // The 4-way l2d core consumes the high nibble of way_sel.  Keep the
  // logical way names identical across the 12-way and 16-way headers.
  localparam [`L2_WAY_HI:0] ONE_WAY = {{(`L2_WAY_HI){1'b0}}, 1'b1};
  localparam [`L2_WAY_HI:0] WS_W0   = ONE_WAY << (`L2_WAY_HI - 3);
  localparam [`L2_WAY_HI:0] WS_W1   = ONE_WAY << (`L2_WAY_HI - 2);
  localparam [`L2_WAY_HI:0] WS_W2   = ONE_WAY << (`L2_WAY_HI - 1);
  localparam [`L2_WAY_HI:0] WS_W3   = ONE_WAY << `L2_WAY_HI;
  localparam [`L2_WAY_HI:0] WS_ALL4 = WS_W0 | WS_W1 | WS_W2 | WS_W3;
  localparam [`L2_WAY_HI:0] WS_LOW  = WS_W0 - ONE_WAY;

  bw_r_l2d dut (
    .arst_l(arst_l),
    .col_offset(col_offset),
    .decc_in(decc_in),
    .decc_read_in(decc_read_in),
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
    .se(se), .sehold(sehold), .si(si),
    .set(set),
    .way_sel(way_sel),
    .word_en(word_en),
    .wr_en(wr_en),
    .decc_out(decc_out),
    .l2d_fuse_data_out(l2d_fuse_data_out),
    .so(so)
  );

  task tick;
    begin
      #5 rclk = 1'b1;
      #5 rclk = 1'b0;
      cycle = cycle + 1;
      #1;
    end
  endtask

  task show;
    input [8*36-1:0] tag;
    input [31:0]     extra;
    begin
      $display("@%0d %0s o3=%h o2=%h o1=%h o0=%h extra=%h",
               cycle, tag,
               decc_out[155:117], decc_out[116:78],
               decc_out[77:39], decc_out[38:0], extra);
    end
  endtask

  task digest_show;
    input [8*36-1:0] tag;
    input [31:0]     extra;
    integer i;
    reg [63:0] h;
    reg [155:0] v;
    begin
      h = 64'h0123456789abcdef;
      for (i = 0; i < 1024; i = i + 1) begin
        v = dut.core.mem_0.way0_decc[i];
        h = {h[58:0], h[63:59]} ^ v[63:0] ^ v[127:64] ^ {36'b0, v[155:128]};
        v = dut.core.mem_0.way1_decc[i];
        h = {h[58:0], h[63:59]} ^ v[63:0] ^ v[127:64] ^ {36'b0, v[155:128]};
        v = dut.core.mem_1.way0_decc[i];
        h = {h[58:0], h[63:59]} ^ v[63:0] ^ v[127:64] ^ {36'b0, v[155:128]};
        v = dut.core.mem_1.way1_decc[i];
        h = {h[58:0], h[63:59]} ^ v[63:0] ^ v[127:64] ^ {36'b0, v[155:128]};
      end
      $display("@%0d %0s digest=%h extra=%h", cycle, tag, h, extra);
    end
  endtask

  task clr;
    begin
      wr_en = 0;
      col_offset = 0;
      way_sel = 0;
      word_en = 0;
      set = 0;
      decc_in = 0;
    end
  endtask

  task setwr;
    input [9:0]   ad;
    input [`L2_WAY_HI:0] ws;
    input [3:0]   wen;
    input [155:0] dat;
    begin
      clr;
      wr_en = 1;
      col_offset = 1;
      set = ad;
      way_sel = ws;
      word_en = wen;
      decc_in = dat;
    end
  endtask

  task setrd;
    input [9:0]  ad;
    input [`L2_WAY_HI:0] ws;
    begin
      clr;
      wr_en = 0;
      col_offset = 1;
      set = ad;
      way_sel = ws;
    end
  endtask

  // Write one request then a no-access tick to clear stop_1_cyc.
  task wr_once;
    input [8*36-1:0] tag;
    input [9:0]      ad;
    input [`L2_WAY_HI:0] ws;
    input [3:0]      wen;
    input [155:0]    dat;
    begin
      setwr(ad, ws, wen, dat);
      tick;
      clr;
      tick;
      if (tag[8*36-1:8*36-1] == 1'b1) ; // no-op; tag not printed here
    end
  endtask

  // Read request, then a no-access tick holding keep_rd_out; show data.
  task rd_show;
    input [8*36-1:0] tag;
    input [9:0]      ad;
    input [`L2_WAY_HI:0] ws;
    input [31:0]     extra;
    begin
      setrd(ad, ws);
      tick;
      clr;
      tick;
      show(tag, extra);
    end
  endtask

  initial begin
    cycle = 0;
    rclk = 0;
    arst_l = 1;
    col_offset = 0;
    decc_in = 0;
    decc_read_in = 0;
    efc_scdata_fuse_clk1 = 0; efc_scdata_fuse_clk2 = 0;
    fuse_l2d_data_in = 0; fuse_l2d_rden = 0;
    fuse_l2d_rid = 0; fuse_l2d_wren = 0;
    fuse_read_data_in = 0;
    mem_write_disable = 0;
    scbuf_scdata_fbdecc_bot = 0; scbuf_scdata_fbdecc_top = 0;
    scdata_scbuf_decc_bot = 0; scdata_scbuf_decc_top = 0;
    se = 0; sehold = 0; si = 0;
    set = 0; way_sel = 0; word_en = 0; wr_en = 0;
    clr;

    D1 = {39'h400000004, 39'h300000003, 39'h200000002, 39'h100000001};
    D2 = {39'h800000008, 39'h700000007, 39'h600000006, 39'h500000005};
    D3 = {39'hc0000000c, 39'hb0000000b, 39'ha0000000a, 39'h900000009};
    D4 = {39'h000000000, 39'hf0000000f, 39'he0000000e, 39'hd0000000d};
    E  = {39'h123456789, 39'h23456789a, 39'h3456789ab, 39'h456789abc};
    D30 = {39'h030000003, 39'h030000002, 39'h030000001, 39'h030000000};
    D31 = {39'h031000003, 39'h031000002, 39'h031000001, 39'h031000000};
    D32 = {39'h032000003, 39'h032000002, 39'h032000001, 39'h032000000};

    #1;
    show("POR_INIT_RAW", 0);
    $display("@%0d POR_FUSE_OUT_INIT=%b", cycle, l2d_fuse_data_out);
    digest_show("POR_DIGEST_ARRAYS_ZERO", 0);

    // Clear fuse m_red regs with arst_l low then release.
    arst_l = 0; #1; arst_l = 1; #1;

    // Settle pipeline regs (keep_rd_out/decc_out_d1 are not POR-cleared)
    clr; tick; show("INIT_T1_SETTLE", 0);
    clr; tick; show("INIT_T2_SETTLED", 0);

    // ---- 1. POR zero readback of an unwritten set
    rd_show("POR_UNWRITTEN_SET100_ZERO", 10'd100, WS_W0, 0);

    // ---- 2. Bulk fill sets 0..15 in ALL 4 arrays via dual-way write
    // (way_sel=F00 sets both ways of both mems; arrays start zero).
    for (s = 0; s < 16; s = s + 1) begin
      PAT[38:0]    = 39'h010000000 + (s + 1);
      PAT[77:39]   = 39'h020000000 + (s + 1);
      PAT[116:78]  = 39'h030000000 + (s + 1);
      PAT[155:117] = 39'h040000000 + (s + 1);
      setwr(s, WS_ALL4, 4'b1111, PAT);
      tick;
      clr;
      tick;
    end
    digest_show("BULK_FILL_SETS0_15_ALLWAYS", 0);
    rd_show("BULK_RD_SET5_W0", 10'd5, WS_W0, 0);
    rd_show("BULK_RD_SET5_W2", 10'd5, WS_W2, 0);
    rd_show("BULK_RD_SET15_W1", 10'd15, WS_W1, 0);

    // lower way_sel bits [7:0] are ignored (no access)
    setwr(10'd3, WS_LOW, 4'b1111, D1);
    tick; clr; tick;
    // set3 should still hold its bulk pattern, not D1
    rd_show("WAYSEL_LOWBITS_IGNORED_SET3", 10'd3, WS_W0, 0);

    // ---- 3. Per-way independence: distinct data in the 4 arrays at S20
    setwr(S20, WS_W0, 4'b1111, D1); tick; clr; tick;
    setwr(S20, WS_W1, 4'b1111, D2); tick; clr; tick;
    setwr(S20, WS_W2, 4'b1111, D3); tick; clr; tick;
    setwr(S20, WS_W3, 4'b1111, D4); tick; clr; tick;
    digest_show("WAY_INDEP_S20_DIGEST", 0);
    rd_show("WAY_INDEP_M0W0", S20, WS_W0, 0);
    rd_show("WAY_INDEP_M0W1", S20, WS_W1, 0);
    rd_show("WAY_INDEP_M1W0", S20, WS_W2, 0);
    rd_show("WAY_INDEP_M1W1", S20, WS_W3, 0);

    // ---- 4. Word write masks on S20 mem0 way0 (currently D1)
    setwr(S20, WS_W0, 4'b0001, D2); tick; clr; tick;
    rd_show("MASK_WEN_0001_TO_M0W0", S20, WS_W0, 0);
    setwr(S20, WS_W0, 4'b1010, D3); tick; clr; tick;
    rd_show("MASK_WEN_1010_TO_M0W0", S20, WS_W0, 0);
    setwr(S20, WS_W0, 4'b0000, D2); tick; clr; tick;
    rd_show("MASK_WEN_0000_NOCHANGE", S20, WS_W0, 0);
    // word enable index check: word0=[38:0] ... word3=[155:117]

    // ---- 5. Dual-way (way_sel=bits0+1) RMW behavior on S21/S22
    // S21: w0=D1, w1=D2; dual-way full write D3 -> both become D3
    setwr(S21, WS_W0, 4'b1111, D1); tick; clr; tick;
    setwr(S21, WS_W1, 4'b1111, D2); tick; clr; tick;
    setwr(S21, WS_W0 | WS_W1, 4'b1111, D3); tick; clr; tick;
    rd_show("DUALWAY_FULL_W0", S21, WS_W0, 0);
    rd_show("DUALWAY_FULL_W1", S21, WS_W1, 0);
    // S22: w0=D1, w1=D2; dual-way word0-only write D3 -> tmp base is way0
    // (D1), merged word0=D3 word0, then BOTH ways get that merged word.
    setwr(S22, WS_W0, 4'b1111, D1); tick; clr; tick;
    setwr(S22, WS_W1, 4'b1111, D2); tick; clr; tick;
    setwr(S22, WS_W0 | WS_W1, 4'b0001, D3); tick; clr; tick;
    rd_show("DUALWAY_PARTIAL_W0", S22, WS_W0, 0);
    rd_show("DUALWAY_PARTIAL_W1", S22, WS_W1, 0);

    // ---- 6. Read pipeline: active read cycle X, next cycle data, then 0
    setwr(S23, WS_W0, 4'b1111, D1); tick; clr; tick;
    setrd(S23, WS_W0);
    #5 rclk = 1'b1; #1;
    show("RD_PIPE_HI_ACTIVE_READ_X", 0);
    #4 rclk = 1'b0; cycle = cycle + 1; #1;
    show("RD_PIPE_LO_ACTIVE_READ_X", 0);
    clr;
    tick;
    show("RD_PIPE_T2_KEEP_RD_DATA", 0);
    tick;
    show("RD_PIPE_T3_ZERO", 0);

    // ---- 7. Write data/control captured at posedge; live changes ignored
    setwr(S23, WS_W0, 4'b1111, D2);
    #5 rclk = 1'b1; #1;
    $display("@%0d WR_CAP_HI arr23w0_o0=%h o3=%h",
             cycle, dut.core.mem_0.way0_decc[S23][38:0],
             dut.core.mem_0.way0_decc[S23][155:117]);
    decc_in = D3;   // change live write data after posedge
    set = 10'd24;   // change live set after posedge
    #1;
    $display("@%0d WR_CAP_LIVE_CHANGED arr23w0_o0=%h set24_o0=%h",
             cycle, dut.core.mem_0.way0_decc[S23][38:0],
             dut.core.mem_0.way0_decc[10'd24][38:0]);
    #4 rclk = 1'b0; cycle = cycle + 1; #1;
    clr; tick;
    rd_show("WR_CAPTURED_D2_AT_S23", S23, WS_W0, 0);
    rd_show("WR_S24_UNCHANGED", 10'd24, WS_W0, 0);

    // ---- 8. stop_1_cyc also kills the next REQUEST (including reads):
    // back-to-back col_offset=1 read requests: first active (X), second killed
    // so its cycle shows the first read's keep_rd_out data.
    clr; tick; // settle stop_1_cyc=0
    setrd(S23, WS_W0); tick;
    show("RD_A_ACTIVE_CYCLE_X", 0);
    setrd(S20, WS_W0); tick;       // killed by stop_1_cyc from read A
    show("RD_B_KILLED_SHOWS_KEEP_A_DATA", 0);
    clr; tick;
    show("RD_B_KILLED_NEXT_ZERO", 0);
    // Now issue read S20 after stop cleared: active X, then data, then zero.
    setrd(S20, WS_W0); tick;
    show("RD_S20_ACTIVE_X", 0);
    clr; tick;
    show("RD_S20_DATA", 0);
    tick;
    show("RD_S20_ZERO", 0);

    // ---- 9. External decc_read_in OR and mem0->mem1 wired-OR chain
    clr; decc_read_in = E; tick;
    show("EXT_DECC_READ_IN_OR", 0);
    // simultaneous read mem0 way0 (S20=D1) and mem1 way0 (S20=D3)
    clr; decc_read_in = 0;
    setrd(S20, WS_W0 | WS_W2); tick;
    show("WIRED_RO_BOTH_ACTIVE_X", 0);
    clr; tick;
    show("WIRED_RO_BOTH_DATA_OR", 0);

    // ---- 10. mem_write_disable forces col_offset 0 (no access at all)
    setwr(10'd25, WS_W0, 4'b1111, D1); tick; clr; tick;
    mem_write_disable = 1;
    setwr(10'd25, WS_W0, 4'b1111, D2); tick; clr; tick;
    // read attempt also gated: output zero (not read data)
    setrd(10'd25, WS_W0); tick; clr; tick;
    show("MEM_WR_DISABLE_READ_ZERO", 0);
    mem_write_disable = 0;
    rd_show("MEM_WR_DISABLE_WR_SUPPRESSED_D1", 10'd25, WS_W0, 0);

    // ---- 11. stop_1_cyc: consecutive col_offset=1 writes kill second
    clr; tick;
    setwr(10'd30, WS_W0, 4'b1111, D30); tick;
    setwr(10'd31, WS_W0, 4'b1111, D31); tick;
    setwr(10'd32, WS_W0, 4'b1111, D32); tick;
    clr; tick;
    rd_show("STOP1CYC_SET30_WRITTEN", 10'd30, WS_W0, 0);
    rd_show("STOP1CYC_SET31_KILLED_ZERO", 10'd31, WS_W0, 0);
    rd_show("STOP1CYC_SET32_WRITTEN", 10'd32, WS_W0, 0);

    // ---- 12. sehold: controls held, live decc_in still captured
    setwr(S26, WS_W0, 4'b1111, D1); tick; clr; tick;
    setwr(S26, WS_W0, 4'b0001, D2); tick; // writes D2 word0 over D1
    // Now hold captured controls (wr_en=1,set=26,way=0x100,word_en=0001).
    // First held tick is the stop_1_cyc kill cycle (clears stop); second held
    // tick executes with held controls and live decc_in (captured each posedge).
    sehold = 1;
    wr_en = 1; col_offset = 1;
    set = 10'd27; way_sel = (WS_LOW & 8'hF0); word_en = 4'b1111;
    decc_in = D3;
    tick;
    show("SEHOLD_HELD_T1_STOP_KILL", 0);
    tick;
    show("SEHOLD_HELD_T2_EXEC_OUT_ZERO", 0);
    clr; sehold = 0; tick;
    rd_show("SEHOLD_HELD_SET26_WORD0_LIVE_D3", S26, WS_W0, 0);
    rd_show("SEHOLD_SET27_UNCHANGED", 10'd27, WS_W0, 0);

    // ---- 13. arst_l does not reset data arrays; fuse output path
    arst_l = 0; #1;
    rd_show("ARST_LOW_ARRAY_PRESERVED", S26, WS_W0, 0);
    // clear m_red_reg5 and transfer to s_red_reg5 via fuse_clk2 (mem_0 bit4)
    fuse_l2d_rid = 3'b000;
    fuse_l2d_wren = (1 << (`L2_FUSE_WREN_BITS - 2));
    efc_scdata_fuse_clk2 = 1; #1; efc_scdata_fuse_clk2 = 0; #1;
    fuse_l2d_wren = 0;
    $display("@%0d FUSE_CLK2_CLEARED_OUT=%b", cycle, l2d_fuse_data_out);
    arst_l = 1; #1;

    // ---- 14. POR array digest still deterministic; idle output zero
    digest_show("FINAL_DIGEST", 0);
    clr; tick; show("FINAL_IDLE_ZERO", 0);

    $display("TB_DONE collisions_observed=2");
    $finish(0);
  end

endmodule
