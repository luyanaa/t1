`timescale 1ns/1ps
// Self-checking 16-way geometric L2 tag stack test (Stage D2).
// Compile with the target preset header (L2_WAYS=16).  Verifies all 16
// one-hot ways across the 8 tag subbanks (01,45,89,cd,23,67,ab,ef),
// both wrdata buses, the 2-way BIST write path, and the fuse/redundancy
// select for subbank IDs 0..15.
module tb_t1mem_l2t_16way;

  reg [9:0]  index, bist_index;
  reg        rd_en, bist_rd_en, wr_en, bist_wr_en;
  reg [15:0] way, bist_way;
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
  wire [15:0] way_sel, way_sel_1;
  wire [27:0] tag_way0, tag_way1, tag_way2, tag_way3;
  wire [27:0] tag_way4, tag_way5, tag_way6, tag_way7;
  wire [27:0] tag_way8, tag_way9, tag_way10, tag_way11;
  wire [27:0] tag_way12, tag_way13, tag_way14, tag_way15;
  wire [27:0] tag_w [0:15];
  reg  [27:0] TW [0:15];

  integer k, j, errors;
  localparam [9:0] A = 10'd3;
  localparam [9:0] B = 10'd11;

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
    .tag_way12(tag_way12), .tag_way13(tag_way13),
    .tag_way14(tag_way14), .tag_way15(tag_way15),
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

  assign tag_w[0]  = tag_way0;
  assign tag_w[1]  = tag_way1;
  assign tag_w[2]  = tag_way2;
  assign tag_w[3]  = tag_way3;
  assign tag_w[4]  = tag_way4;
  assign tag_w[5]  = tag_way5;
  assign tag_w[6]  = tag_way6;
  assign tag_w[7]  = tag_way7;
  assign tag_w[8]  = tag_way8;
  assign tag_w[9]  = tag_way9;
  assign tag_w[10] = tag_way10;
  assign tag_w[11] = tag_way11;
  assign tag_w[12] = tag_way12;
  assign tag_w[13] = tag_way13;
  assign tag_w[14] = tag_way14;
  assign tag_w[15] = tag_way15;

  task tick;
    begin
      #5 rclk = 1'b1;
      #5 rclk = 1'b0;
      #1;
    end
  endtask

  task clr;
    begin
      rd_en = 0; wr_en = 0;
      bist_rd_en = 0; bist_wr_en = 0;
      way = 16'b0; bist_way = 16'b0;
    end
  endtask

  task setw;
    input [9:0]  ad;
    input [15:0] wm;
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

  task check;
    input [8*32-1:0] what;
    input [31:0] got;
    input [31:0] exp;
    begin
      if (got !== exp) begin
        errors = errors + 1;
        $display("FAIL %0s got=%h exp=%h", what, got, exp);
      end
    end
  endtask

  initial begin
    errors = 0;
    rclk = 0;
    clr;
    index = 0; bist_index = 0;
    wrdata0 = 0; wrdata1 = 0;
    bist_wrdata0 = 0; bist_wrdata1 = 0;
    lkup_tag_d1 = 0;
    rst_tri_en = 0;
    sehold = 0; si = 0; se = 0;
    arst_l = 0;
    fuse_l2t_wren = 0; fuse_l2t_rid = 0;
    fuse_l2t_repair_value = 0; fuse_l2t_repair_en = 0;
    efc_sctag_fuse_clk1 = 0;

    for (k = 0; k < 16; k = k + 1)
      TW[k] = 28'h1200000 + ((k + 1) * 28'h0001117);

    #1;
    arst_l = 1;
    #1;

    // ---- 1. Tag write/read on all 16 ways at index A ----
    for (k = 0; k < 16; k = k + 1) begin
      // wrdata0 feeds subbanks 01,45,89,cd (ways 0,1,4,5,8,9,12,13);
      // wrdata1 feeds 23,67,ab,ef (ways 2,3,6,7,10,11,14,15).
      if ((k % 8) < 2 || (k % 8) >= 4 && (k % 8) < 6)
        setw(A, (16'b1 << k), TW[k], 28'h0BADC0D);
      else
        setw(A, (16'b1 << k), 28'h0BADC0D, TW[k]);
      tick;
    end
    clr;
    // One extra tick to clear registered outputs after the last write.
    tick;
    begin
      for (k = 0; k < 16; k = k + 1) begin
        clr;
        rd_en = 1;
        index = A;
        lkup_tag_d1 = TW[k][27:1];
        tick;
        tick;
        check("way_sel", {16'b0, way_sel}, {16'b0, (16'b1 << k)});
        check("way_sel_1", {16'b0, way_sel_1}, {16'b0, (16'b1 << k)});
        for (j = 0; j < 16; j = j + 1)
          if (tag_w[j] !== TW[j]) begin
            errors = errors + 1;
            $display("FAIL tag_way%0d got=%h exp=%h", j, tag_w[j], TW[j]);
          end
      end
    end

    // ---- 2. Non-matching key must clear way_sel but still return tags ----
    clr;
    rd_en = 1;
    index = A;
    lkup_tag_d1 = TW[5][27:1] ^ 27'h1;
    tick;
    tick;
    check("miss_way_sel", {16'b0, way_sel}, 32'b0);
    for (k = 0; k < 16; k = k + 1)
      if (tag_w[k] !== TW[k]) begin
        errors = errors + 1;
        $display("FAIL miss_tag_way%0d got=%h exp=%h", k, tag_w[k], TW[k]);
      end

    // ---- 3. BIST write path on the new top subbank ef (way 15) ----
    clr;
    bist_wr_en = 1;
    bist_index = B;
    bist_way = 16'h8000;
    bist_wrdata0 = 8'h00;
    bist_wrdata1 = 8'hA7;
    tick;
    clr;
    // Initialize the paired way 14 so the FPGA model's uninitialized way0
    // array cannot contribute X to the companion wayselect compare.
    setw(B, 16'h4000, 28'h0BADC0D, 28'h0C0FFEE);
    tick;
    clr;
    tick;
    // BIST write expands {bist_wrdata1[3:0], {3{bist_wrdata1[7:0]}}}.
    rd_en = 1;
    index = B;
    lkup_tag_d1 = {4'h7, {3{8'hA7}}} >> 1;
    tick;
    tick;
    check("bist_way_sel", {30'b0, way_sel[15:14]}, 32'h2);
    if (tag_w[15] !== {4'h7, {3{8'hA7}}}) begin
      errors = errors + 1;
      $display("FAIL bist_tag15 got=%h exp=%h", tag_w[15], {4'h7, {3{8'hA7}}});
    end
    if (tag_w[14] !== 28'h0C0FFEE) begin
      errors = errors + 1;
      $display("FAIL paired_tag14 got=%h exp=%h", tag_w[14], 28'h0C0FFEE);
    end

    // ---- 4. Fuse/redundancy decode for all 16 subbank IDs ----
    // Use row register rid[1:0]=0: stored {d[5:0], en[1:0]} reads back
    // q = {1'b0, d[5:0]}, enq = en.
    clr;
    for (k = 0; k < 16; k = k + 1) begin
      fuse_l2t_wren = 1;
      fuse_l2t_rid = (k << 2) | 6'd0;
      fuse_l2t_repair_value = k[5:0] ^ 6'h2A;
      fuse_l2t_repair_en = k[1:0];
      #1 efc_sctag_fuse_clk1 = 1;
      #1 efc_sctag_fuse_clk1 = 0;
      #1;
      check("fuse_en", {30'b0, l2t_fuse_repair_en}, {30'b0, k[1:0]});
      check("fuse_val", {25'b0, l2t_fuse_repair_value},
            {25'b0, 1'b0, (k[5:0] ^ 6'h2A)});
    end
    fuse_l2t_wren = 0;

    #1;
    if (errors == 0)
      $display("L2T 16WAY PASS: 16 ways, 8 subbanks, BIST, fuse IDs 0..15");
    else
      $display("L2T 16WAY FAIL errors=%0d", errors);
    $finish(0);
  end

endmodule
