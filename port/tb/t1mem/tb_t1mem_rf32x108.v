`timescale 1ns/1ps
// Golden behavior harness for bw_r_rf32x108 (unmodified RTL).
// Deterministic clocked stimulus; no $time in output, only a cycle counter.
module tb_t1mem_rf32x108;

  localparam [4:0] A   = 5'd3;
  localparam [4:0] B   = 5'd7;
  localparam [107:0] D1 = {3{36'h123456789}};
  localparam [107:0] D2 = {3{36'h23456789A}};
  localparam [107:0] D3 = {3{36'h3456789AB}};
  localparam [107:0] PB = {3{36'h456789ABC}};

  reg [107:0] din;
  reg [4:0]   rd_adr1, rd_adr2, wr_adr;
  reg         sel_rdaddr1, read_en, wr_en;
  reg [3:0]   word_wen;
  reg         rst_tri_en, rclk, se, si, reset_l, sehold;
  wire [107:0] dout;
  wire         so;

  integer cycle;
  integer k;
  integer coll_observed;
  reg [4:0] mi;

  bw_r_rf32x108 dut (
    .dout(dout), .so(so),
    .din(din), .rd_adr1(rd_adr1), .rd_adr2(rd_adr2),
    .sel_rdaddr1(sel_rdaddr1), .wr_adr(wr_adr),
    .read_en(read_en), .wr_en(wr_en), .word_wen(word_wen),
    .rst_tri_en(rst_tri_en), .rclk(rclk), .se(se), .si(si),
    .reset_l(reset_l), .sehold(sehold),
    .scrub_start(1'b0), .scrub_rst_l(1'b1), .scrub_done()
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
    input [8*24-1:0] tag;
    input [31:0]     extra;
    begin
      $display("@%0d %0s dout=%h extra=%h", cycle, tag, dout, extra);
    end
  endtask

  // 32 directed collision-matrix patterns.
  // idx[4] = rd_adr different (B) vs same (A)
  // idx[3] = wr_adr different (B) vs same (A)
  // idx[2] = wr_en on vs off
  // idx[1] = wr_data changed (D3) vs same (D2)
  // idx[0] = read_en on vs off
  task collision_case;
    input [4:0] idx;
    reg [4:0]   rda, wra;
    reg         wen, rdn;
    reg [107:0] di;
    begin
      // independent preload: A=D1, B=PB
      sel_rdaddr1 = 1'b1; rd_adr2 = A;
      read_en = 1'b0; wr_en = 1'b1; word_wen = 4'hF; rst_tri_en = 1'b0;
      wr_adr = A; din = D1; tick;
      wr_adr = B; din = PB; tick;
      // quiet cycle pointing at A, write off, D2 staged in din
      wr_en = 1'b0; wr_adr = A; din = D2; read_en = 1'b0; rd_adr1 = A; tick;
      // write cycle: write A=D2, read off
      wr_en = 1'b1; wr_adr = A; din = D2; read_en = 1'b0; rd_adr1 = A; tick;
      // read/collision cycle selected by idx
      rda = idx[4] ? B : A;
      wra = idx[3] ? B : A;
      wen = idx[2];
      di  = idx[1] ? D3 : D2;
      rdn = idx[0];
      rd_adr1 = rda; wr_adr = wra; wr_en = wen; din = di;
      read_en = rdn; word_wen = 4'hF;
      tick;
      $display("@%0d M%02d dout=%h extra=%b", cycle, idx, dout, idx);
      if (idx[4] == 1'b0 && idx[3] == 1'b0 &&
          idx[2] == 1'b1 && idx[0] == 1'b1)
        coll_observed = coll_observed + 1;
    end
  endtask

  initial begin
    cycle = 0;
    coll_observed = 0;
    din = 108'b0;
    rd_adr1 = A; rd_adr2 = A; wr_adr = A;
    sel_rdaddr1 = 1'b1;
    read_en = 1'b0; wr_en = 1'b0;
    word_wen = 4'hF;
    rst_tri_en = 1'b0;
    rclk = 1'b0;
    se = 1'b0; si = 1'b0; sehold = 1'b0;
    reset_l = 1'b1;
    tick;

    // ---- reset behavior
    reset_l = 1'b0;
    tick;
    show("RESET_LO", 0);
    reset_l = 1'b1;
    tick;
    show("RESET_HI", 0);

    // ---- 1. Basic baseline
    wr_en = 1'b1; read_en = 1'b0; word_wen = 4'hF;
    wr_adr = A; din = D1; tick;
    show("BASIC_WR_A", 0);
    wr_adr = B; din = PB; tick;
    show("BASIC_WR_B", 0);
    wr_en = 1'b0; read_en = 1'b1;
    sel_rdaddr1 = 1'b1; rd_adr1 = A; tick;
    show("BASIC_RD_A", 0);
    rd_adr1 = B; tick;
    show("BASIC_RD_B", 0);
    sel_rdaddr1 = 1'b0; rd_adr2 = A; tick;
    show("BASIC_RD_A_VIA_RD2", 0);
    sel_rdaddr1 = 1'b1; rd_adr1 = A; tick;
    show("BASIC_RD_A_RESTORE", 0);

    // ---- 2. Collision matrix at fixed address A
    for (k = 0; k < 32; k = k + 1) begin
      mi = k[4:0];
      collision_case(mi);
    end

    // F01: fresh-address collision; both pointers move B->A in the same cycle
    sel_rdaddr1 = 1'b1; rd_adr2 = A;
    read_en = 1'b0; wr_en = 1'b1; word_wen = 4'hF; rst_tri_en = 1'b0;
    wr_adr = A; din = D1; tick;
    wr_adr = B; din = PB; tick;
    wr_en = 1'b0; wr_adr = B; din = D2; rd_adr1 = B; read_en = 1'b0; tick;
    wr_adr = A; wr_en = 1'b1; din = D2; rd_adr1 = A; read_en = 1'b1; tick;
    show("F01_FRESH_BOTH", 0);
    coll_observed = coll_observed + 1;
    wr_en = 1'b0; read_en = 1'b1; rd_adr1 = A; tick;
    show("F01_ARRAY_A", 0);

    // F02: wrptr changes into A while read A already active
    wr_en = 1'b1; read_en = 1'b0; word_wen = 4'hF;
    wr_adr = A; din = D1; tick;
    wr_adr = B; din = PB; tick;
    wr_en = 1'b0; wr_adr = B; din = D2; rd_adr1 = A; read_en = 1'b1; tick;
    show("F02_PRE_READ_A", 0);
    wr_adr = A; wr_en = 1'b1; din = D2; rd_adr1 = A; read_en = 1'b1; tick;
    show("F02_WRPTR_INTO_A", 0);
    coll_observed = coll_observed + 1;

    // F03: write cycle lands A=D2; read cycle only moves rdptr to A (write inputs unchanged)
    wr_en = 1'b1; read_en = 1'b0; word_wen = 4'hF;
    wr_adr = A; din = D1; rd_adr1 = B; tick;
    wr_adr = A; din = D2; rd_adr1 = B; read_en = 1'b0; tick;
    // read cycle: only rd_adr1 changes B->A and read_en turns on
    rd_adr1 = A; read_en = 1'b1; wr_adr = A; wr_en = 1'b1; din = D2; tick;
    show("F03_RDPTR_ONLY", 0);
    coll_observed = coll_observed + 1;

    // ---- 3. wrdata-only-change hold test
    wr_en = 1'b1; read_en = 1'b0; word_wen = 4'hF;
    wr_adr = A; din = D1; tick;
    // establish read A active and write A active with D1
    read_en = 1'b1; rd_adr1 = A; wr_en = 1'b1; wr_adr = A; din = D1; tick;
    show("HOLD0_D1", 0);
    // ONLY din changes D1 -> D2
    din = D2; tick;
    show("HOLD1_WRDATA_ONLY", 0);
    coll_observed = coll_observed + 1;
    // verify the write did land: disable read, re-enable read A
    read_en = 1'b0; tick;
    show("HOLD1_READ_OFF", 0);
    read_en = 1'b1; tick;
    show("HOLD2_READ_BACK", 0);

    // ---- 4. Non-colliding simultaneous read+write different addresses
    wr_en = 1'b1; read_en = 1'b0; word_wen = 4'hF;
    wr_adr = A; din = D1; tick;
    wr_adr = B; din = PB; tick;
    wr_en = 1'b1; wr_adr = A; din = D2;
    read_en = 1'b1; rd_adr1 = B; tick;
    show("SIMUL_RD_B_WR_A", 0);
    wr_en = 1'b0; read_en = 1'b1; rd_adr1 = B; tick;
    show("SIMUL_RD_B_SETTLED", 0);
    rd_adr1 = A; tick;
    show("SIMUL_RD_A_NEW", 0);

    // ---- 5. reset_l low during read/write
    read_en = 1'b0; wr_en = 1'b1; word_wen = 4'hF;
    wr_adr = A; din = D1; tick;
    wr_adr = B; din = PB; tick;
    reset_l = 1'b0;
    wr_en = 1'b1; wr_adr = B; din = D3;
    read_en = 1'b1; rd_adr1 = A; tick;
    show("RST_LO_ACTIVE", 0);
    wr_en = 1'b0; read_en = 1'b1; rd_adr1 = B; tick;
    show("RST_LO_BEFORE_RELEASE", 0);
    reset_l = 1'b1;
    wr_en = 1'b0; read_en = 1'b1; rd_adr1 = B; tick;
    show("RST_REL_RD_B", 0);
    rd_adr1 = A; tick;
    show("RST_REL_RD_A", 0);

    // ---- 6. word_wen interleaved mod-4 lane masks
    reset_l = 1'b1; read_en = 1'b0; wr_en = 1'b1; word_wen = 4'hF;
    wr_adr = A; din = D1; tick;
    wr_en = 1'b1; wr_adr = A; din = D2; word_wen = 4'b0101; read_en = 1'b0; tick;
    wr_en = 1'b0; word_wen = 4'hF; read_en = 1'b1; rd_adr1 = A; tick;
    show("MASK_WEN_0101", 0);
    wr_en = 1'b1; wr_adr = A; din = D3; word_wen = 4'b1010; read_en = 1'b0; tick;
    wr_en = 1'b0; word_wen = 4'hF; read_en = 1'b1; rd_adr1 = A; tick;
    show("MASK_WEN_1010", 0);
    wr_en = 1'b1; wr_adr = A; din = D2; word_wen = 4'b0000; read_en = 1'b0; tick;
    wr_en = 1'b0; word_wen = 4'hF; read_en = 1'b1; rd_adr1 = A; tick;
    show("MASK_WEN_0000", 0);

    // ---- 8. idle / hold
    wr_en = 1'b0; word_wen = 4'hF; read_en = 1'b1; rd_adr1 = A; tick;
    show("IDLE_LAST_READ", 0);
    read_en = 1'b0; tick;
    show("IDLE_1", 0);
    tick;
    show("IDLE_2", 0);
    tick;
    show("IDLE_3", 0);

    $display("TB_DONE collisions_observed=%0d", coll_observed);
$finish(0);
  end

endmodule
