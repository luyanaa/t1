`timescale 1ns/1ps
// Golden behavior harness for bw_r_l2t (unmodified RTL).
// 6 subbanks x 2 ways x 1024 entries x 28b tag.  Subbank/way/wrdata bus map:
//   01: way[1:0],  tag_way0/1,   wrdata0      45: way[5:4],  tag_way4/5,   wrdata0
//   89: way[9:8],  tag_way8/9,   wrdata0      23: way[3:2],  tag_way2/3,   wrdata1
//   67: way[7:6],  tag_way6/7,   wrdata1      ab: way[11:10],tag_way10/11, wrdata1
// Inputs capture on posedge rclk; read data (way0/1[index_d1]) and the
// lkup_tag_d1 compare are combinational into temp_tag_way*/temp_wayselect and
// registered on the next posedge into tag_way*/way_sel.  Array writes happen on
// negedge rclk (write data itself is captured inverted on posedge).  Read with
// wren_d1 asserted sets temp_tag_way*=X for BOTH ways of every subbank; the
// negedge write block then clears temp to 0 (unless rst_tri_en suppresses the
// block).  There is only one shared index address, so simultaneous read+write
// always targets the same index.
module tb_t1mem_l2t;

  reg [9:0]  index, bist_index;
  reg        rd_en, bist_rd_en, wr_en, bist_wr_en;
  reg [11:0] way, bist_way;
  reg [27:0] wrdata0, wrdata1;
  reg [7:0]  bist_wrdata0, bist_wrdata1;
  reg [27:1] lkup_tag_d1;
  reg        rclk, rst_tri_en;
  reg        fuse_l2t_wren;
  reg [5:0]  fuse_l2t_rid;
  reg [6:0]  fuse_l2t_repair_value;
  reg [1:0]  fuse_l2t_repair_en;
  reg        efc_sctag_fuse_clk1;
  reg        si, se, arst_l, sehold;

  wire       so;
  wire [6:0] l2t_fuse_repair_value;
  wire [1:0] l2t_fuse_repair_en;
  wire [11:0] way_sel, way_sel_1;
  wire [27:0] tag_way0, tag_way1, tag_way2, tag_way3, tag_way4, tag_way5;
  wire [27:0] tag_way6, tag_way7, tag_way8, tag_way9, tag_way10, tag_way11;

  integer cycle;
  integer k;
  reg [27:0] TW [0:11];
  reg [27:0] BOG, D1, D2, D3, PB0, PB2, PB11, COLD, COLD2, CNEW, CNEW2, BT;
  reg [27:0] W1, W2, FBOG, PBWE;

  localparam [9:0] A = 10'd3;
  localparam [9:0] B = 10'd7;
  localparam [9:0] C = 10'd9;

  bw_r_l2t dut (
    .so(so),
    .l2t_fuse_repair_value(l2t_fuse_repair_value),
    .l2t_fuse_repair_en(l2t_fuse_repair_en),
    .way_sel(way_sel),
    .way_sel_1(way_sel_1),
    .tag_way0(tag_way0), .tag_way1(tag_way1),
    .tag_way2(tag_way2), .tag_way3(tag_way3),
    .tag_way4(tag_way4), .tag_way5(tag_way5),
    .tag_way6(tag_way6), .tag_way7(tag_way7),
    .tag_way8(tag_way8), .tag_way9(tag_way9),
    .tag_way10(tag_way10), .tag_way11(tag_way11),
    .index(index),
    .bist_index(bist_index),
    .rd_en(rd_en),
    .bist_rd_en(bist_rd_en),
    .way(way),
    .bist_way(bist_way),
    .wr_en(wr_en),
    .bist_wr_en(bist_wr_en),
    .wrdata0(wrdata0),
    .bist_wrdata0(bist_wrdata0),
    .wrdata1(wrdata1),
    .bist_wrdata1(bist_wrdata1),
    .lkup_tag_d1(lkup_tag_d1),
    .rclk(rclk),
    .fuse_l2t_wren(fuse_l2t_wren),
    .fuse_l2t_rid(fuse_l2t_rid),
    .fuse_l2t_repair_value(fuse_l2t_repair_value),
    .fuse_l2t_repair_en(fuse_l2t_repair_en),
    .efc_sctag_fuse_clk1(efc_sctag_fuse_clk1),
    .rst_tri_en(rst_tri_en),
    .si(si), .se(se), .arst_l(arst_l), .sehold(sehold)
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
      $display("@%0d %0s ws=%h ws1=%h t0=%h t1=%h t2=%h t3=%h t4=%h t5=%h t6=%h t7=%h t8=%h t9=%h t10=%h t11=%h extra=%h",
               cycle, tag, way_sel, way_sel_1,
               tag_way0, tag_way1, tag_way2, tag_way3,
               tag_way4, tag_way5, tag_way6, tag_way7,
               tag_way8, tag_way9, tag_way10, tag_way11, extra);
    end
  endtask

  task clr;
    begin
      rd_en = 0; wr_en = 0;
      bist_rd_en = 0; bist_wr_en = 0;
      way = 12'b0; bist_way = 12'b0;
    end
  endtask

  task setw;
    input [9:0]  ad;
    input [11:0] wm;
    input [27:0] d0;
    input [27:0] d1;
    begin
      clr;
      wr_en = 1;
      index = ad;
      way = wm;
      wrdata0 = d0;
      wrdata1 = d1;
    end
  endtask

  task setrd;
    input [9:0]  ad;
    input [27:1] key;
    begin
      clr;
      rd_en = 1;
      index = ad;
      lkup_tag_d1 = key;
    end
  endtask

  // Read request held two ticks: tick1 captures, tick2 registers output.
  task rd_show;
    input [8*36-1:0] tag;
    input [9:0]      ad;
    input [27:1]     key;
    input [31:0]     extra;
    begin
      setrd(ad, key);
      tick;
      tick;
      show(tag, extra);
    end
  endtask

  initial begin
    cycle = 0;
    rclk = 0;
    clr;
    index = 0; bist_index = 0;
    wrdata0 = 0; wrdata1 = 0;
    bist_wrdata0 = 0; bist_wrdata1 = 0;
    lkup_tag_d1 = 0;
    rst_tri_en = 0;
    sehold = 0;
    si = 0; se = 0; arst_l = 1;
    fuse_l2t_wren = 0; fuse_l2t_rid = 0;
    fuse_l2t_repair_value = 0; fuse_l2t_repair_en = 0;
    efc_sctag_fuse_clk1 = 0;

    BOG = 28'h0DEAD00;
    D1  = 28'h0123456;
    D2  = 28'h0234567;
    D3  = 28'h0345678;
    PB0 = 28'h0B10001;
    PB2 = 28'h0B20002;
    PB11= 28'h0B3000B;
    COLD  = 28'h0A00001;
    COLD2 = 28'h0A00002;
    CNEW  = 28'h0C00001;
    CNEW2 = 28'h0C00002;
    BT    = 28'h5A5A5A5;
    W1    = 28'h0D10001;
    W2    = 28'h0D20002;
    FBOG  = 28'h0F0000F;
    PBWE  = 28'h0E0000E;
    for (k = 0; k < 12; k = k + 1)
      TW[k] = 28'h0A00000 + ((k + 1) * 28'h0001117);

    #1;
    show("POR_INIT_STATE", 0);

    // Clear redundancy registers via arst_l level event.
    arst_l = 0; #1; arst_l = 1; #1;

    // ---- 1. POR: zeroed tag arrays/registered outputs
    setrd(10'd0, 27'd0);
    tick;
    show("POR_RD_T1_CAPTURE_OUT_PREV", 0);
    tick;
    show("POR_RD_T2_ZEROTAG_ALLHIT", 0);
    clr;
    tick;
    show("POR_RD_T3_OUT_PREV_CAPTURE_NOREAD", 0);
    tick;
    show("POR_RD_T4_OUT_ZERO", 0);

    // ---- 2. Basic writes all 12 ways at A (way/data-bus map)
    for (k = 0; k < 12; k = k + 1) begin
      if (k==0 || k==1 || k==4 || k==5 || k==8 || k==9)
        setw(A, (12'b1 << k), TW[k], BOG);
      else
        setw(A, (12'b1 << k), BOG, TW[k]);
      tick;
    end
    clr;
    show("BASIC_WR_ALL12_DONE", 0);

    // Read A, key matches way4 tag [27:1]
    rd_show("BASIC_RD_A_KEY_W4", A, TW[4][27:1], 0);
    // flip key -> way_sel first cleared, then miss
    rd_show("BASIC_RD_A_KEY_W4_BITFLIP", A, TW[4][27:1] ^ 27'h1, 0);

    // Write B ways 0,2,11 with distinct values (tests all 3 used subbanks
    // and both wrdata buses again)
    setw(B, 12'h001, PB0, BOG);  tick;
    setw(B, 12'h004, BOG, PB2);  tick;
    setw(B, 12'h800, BOG, PB11); tick;
    clr;
    rd_show("BASIC_RD_B_KEY_W0", B, PB0[27:1], 0);
    rd_show("BASIC_RD_B_KEY_W2", B, PB2[27:1], 0);
    rd_show("BASIC_RD_B_KEY_W11", B, PB11[27:1], 0);

    // ---- 3. Read pipeline latency and live lkup_tag sampling
    // Outputs currently hold response to B/key=PB11.  Request B/key=PB0.
    setrd(B, PB0[27:1]);
    #5 rclk = 1'b1; #1;
    show("RD_LAT_HI_AFTER_CAPTURE_OUT_PREV", 0);
    #4 rclk = 1'b0; cycle = cycle + 1; #1;
    show("RD_LAT_LO_AFTER_NEGEDGE_OUT_PREV", 0);
    // Before next posedge change live lookup key to PB2[27:1]; tag output
    // should become B tags while way_sel is computed with the LIVE key.
    lkup_tag_d1 = PB2[27:1];
    tick;
    show("RD_LAT_T2_OUT_B_LIVE_KEY_PB2", 0);
    lkup_tag_d1 = PB0[27:1];
    tick;
    show("RD_LAT_T3_OUT_B_KEY_PB0", 0);

    // ---- 4. Write timing: array write occurs at negedge
    clr;
    setw(C, 12'h001, CNEW, BOG);
    #5 rclk = 1'b1; #1;
    $display("@%0d WR_HI_BEFORE_NEG arr01w0=%h arr01w1=%h t0=%h",
             cycle, dut.core.subbank01.way0[C], dut.core.subbank01.way1[C], tag_way0);
    #4 rclk = 1'b0; cycle = cycle + 1; #1;
    $display("@%0d WR_LOW_AFTER_NEG arr01w0=%h arr01w1=%h",
             cycle, dut.core.subbank01.way0[C], dut.core.subbank01.way1[C]);
    clr;
    rd_show("WR_READBACK_C", C, CNEW[27:1], 0);

    // ---- 5. Same-index read+write collision (normal rst_tri_en=0)
    // Preload D way0=COLD, then collide with write CNEW at D.
    setw(10'd11, 12'h001, COLD, BOG); tick;
    clr;
    rd_en = 1; wr_en = 1; index = 10'd11; way = 12'h001;
    wrdata0 = CNEW; wrdata1 = BOG; lkup_tag_d1 = COLD[27:1];
    #5 rclk = 1'b1; #1;
    $display("@%0d COLL_HI_TEMP temp0=%h temp1=%h t0=%h arr=%h",
             cycle, dut.core.subbank01.temp_tag_way0, dut.core.subbank01.temp_tag_way1,
             tag_way0, dut.core.subbank01.way0[10'd11]);
    #4 rclk = 1'b0; cycle = cycle + 1; #1;
    $display("@%0d COLL_LO_AFTER_NEG temp0=%h temp1=%h arr=%h",
             cycle, dut.core.subbank01.temp_tag_way0, dut.core.subbank01.temp_tag_way1,
             dut.core.subbank01.way0[10'd11]);
    clr;
    tick;
    show("COLL_RESPONSE_NEXT_POSEDGE_ZERO", 0);
    rd_show("COLL_READBACK_D_NEW", 10'd11, CNEW[27:1], 0);

    // Same collision but rst_tri_en=1: write suppressed, temp stays X
    setw(10'd12, 12'h001, COLD2, BOG); tick;
    clr;
    rd_en = 1; wr_en = 1; rst_tri_en = 1;
    index = 10'd12; way = 12'h001; wrdata0 = CNEW2; wrdata1 = BOG;
    lkup_tag_d1 = COLD2[27:1];
    tick;
    show("TRI_COLL_T1_OUT_PREV", 0);
    $display("@%0d TRI_COLL_T1_TEMP=%h ARR=%h",
             cycle, dut.core.subbank01.temp_tag_way0, dut.core.subbank01.way0[10'd12]);
    tick;
    show("TRI_COLL_T2_OUT_X", 0);
    $display("@%0d TRI_COLL_T2_TEMP=%h ARR=%h",
             cycle, dut.core.subbank01.temp_tag_way0, dut.core.subbank01.way0[10'd12]);
    clr; rst_tri_en = 0;
    tick; show("TRI_COLL_T3_STILL_X", 0);
    tick; show("TRI_COLL_T4_RECOVER_ZERO", 0);
    rd_show("TRI_COLL_READBACK_OLD", 10'd12, COLD2[27:1], 0);

    // ---- 6. rst_tri_en write-only suppression (no read)
    setw(10'd13, 12'h002, PBWE, BOG); tick; // way1 of subbank01 (wrdata0)
    clr;
    rst_tri_en = 1;
    setw(10'd13, 12'h002, W1, BOG); tick;
    clr; rst_tri_en = 0;
    rd_show("TRI_WR_SUPPRESSED_READBACK_OLD", 10'd13, PBWE[27:1], 0);

    // ---- 7. Invalid way encodings: zero way and two-bit way
    setw(10'd14, 12'h000, D1, BOG); tick;
    clr;
    // top-level check only triggers on wr_en and prints error
    setw(10'd14, 12'h003, D2, D2); tick;
    clr;
    rd_show("BADWAY_NO_WRITE_READBACK_OLD", 14, D1[27:1], 0);

    // ---- 8. BIST write and read (index/way/wdata override)
    clr;
    bist_index = 10'd7; bist_way = 12'h004; bist_wrdata1 = 8'hA5;
    bist_wrdata0 = 8'h3C;
    bist_wr_en = 1;
    tick;
    clr;
    rd_show("BIST_WR_WAY2_READBACK", 10'd7, BT[27:1], 0);
    // BIST read of index 7 while live index points elsewhere
    clr;
    index = A; bist_index = B; bist_rd_en = 1; lkup_tag_d1 = BT[27:1];
    tick; tick;
    show("BIST_RD_INDEX_OVERRIDE_7", 0);

    // ---- 9. sehold holds captured read address and write data
    clr;
    setrd(B, PB0[27:1]);
    tick;                 // capture read B
    sehold = 1;
    clr; rd_en = 1; index = A; lkup_tag_d1 = PB0[27:1]; // live changes to A
    tick;
    show("SEHOLD_RD_HOLD_B", 0);
    sehold = 0;
    setrd(A, PB0[27:1]);
    tick; tick;
    show("SEHOLD_RD_REL_A", 0);

    // sehold write data/index hold: preload set 14 way0 W1
    setw(10'd14, 12'h001, W1, BOG); tick;
    clr;
    setw(10'd14, 12'h001, W2, BOG);
    tick;                 // captures W2/index14, writes W2
    sehold = 1;
    setw(10'd15, 12'h001, FBOG, BOG); // live changes; held keeps 14/W2/wr
    tick;
    clr;
    sehold = 0;
    rd_show("SEHOLD_WR_HELD_14_READBACK", 14, W2[27:1], 0);
    rd_show("SEHOLD_WR_SET15_UNCHANGED", 15, W2[27:1], 0);

    // ---- 10. Fuse/redundancy register write and arst_l clear
    // subbank01 rid_subbank0_reg2 (rid[5:2]=0, rid[1:0]=10)
    fuse_l2t_rid = 6'b0000_10;
    fuse_l2t_repair_value = 7'h5A;
    fuse_l2t_repair_en = 2'b11;
    fuse_l2t_wren = 1;
    efc_sctag_fuse_clk1 = 1; #1; efc_sctag_fuse_clk1 = 0; #1;
    fuse_l2t_wren = 0;
    $display("@%0d FUSE_WR_REG2 val=%h en=%b arst_l=%b",
             cycle, l2t_fuse_repair_value, l2t_fuse_repair_en, arst_l);
    arst_l = 0; #1;
    $display("@%0d FUSE_ARST_LOW val=%h en=%b",
             cycle, l2t_fuse_repair_value, l2t_fuse_repair_en);
    arst_l = 1; #1;
    $display("@%0d FUSE_ARST_REL val=%h en=%b",
             cycle, l2t_fuse_repair_value, l2t_fuse_repair_en);

    // ---- 11. No-read output zeroing after pipeline delay
    rd_show("IDLE_LAST_RD_B", B, PB0[27:1], 0);
    clr;
    tick; show("IDLE_T1_HOLD", 0);
    tick; show("IDLE_T2_ZERO", 0);
    tick; show("IDLE_T3_ZERO", 0);

    $display("TB_DONE collisions_observed=2");
    $finish(0);
  end

endmodule
