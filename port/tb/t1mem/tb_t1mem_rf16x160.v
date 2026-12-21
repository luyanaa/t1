`timescale 1ns/1ps
// Golden behavior harness for bw_r_rf16x160 (unmodified RTL).
// rd_clk and wr_clk are separate nets driven from the same bench clock.
module tb_t1mem_rf16x160;

  localparam [3:0] A   = 4'd3;
  localparam [3:0] B   = 4'd7;
  localparam [159:0] D1 = {5{32'h12345678}};
  localparam [159:0] D2 = {5{32'h23456789}};
  localparam [159:0] D3 = {5{32'h3456789A}};
  localparam [159:0] PB = {5{32'h456789AB}};

  reg [159:0] din;
  reg [3:0]   rd_adr, wr_adr;
  reg         read_en, wr_en, rst_tri_en;
  reg [3:0]   word_wen;
  reg [19:0]  byte_wen;
  reg         clk;
  wire        rd_clk, wr_clk;
  reg         se, si_r, si_w, reset_l, sehold;
  wire [159:0] dout;
  wire         so_w, so_r;

  integer cycle;
  integer k;
  integer coll_observed;
  reg [4:0] mi;

  assign rd_clk = clk;
  assign wr_clk = clk;

  bw_r_rf16x160 dut (
    .dout(dout), .so_w(so_w), .so_r(so_r),
    .din(din), .rd_adr(rd_adr), .wr_adr(wr_adr),
    .read_en(read_en), .wr_en(wr_en), .rst_tri_en(rst_tri_en),
    .word_wen(word_wen), .byte_wen(byte_wen),
    .rd_clk(rd_clk), .wr_clk(wr_clk),
    .se(se), .si_r(si_r), .si_w(si_w),
    .reset_l(reset_l), .sehold(sehold)
  );

  task tick;
    begin
      #5 clk = 1'b1;
      #5 clk = 1'b0;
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

  // idx[4] = rd_adr B vs A
  // idx[3] = wr_adr B vs A
  // idx[2] = wr_en on vs off
  // idx[1] = din D3 vs D2
  // idx[0] = read_en on vs off
  task collision_case;
    input [4:0] idx;
    reg [3:0]   rda, wra;
    reg         wen, rdn;
    reg [159:0] di;
    begin
      read_en = 1'b0; wr_en = 1'b1;
      word_wen = 4'hF; byte_wen = 20'hFFFFF; rst_tri_en = 1'b0;
      wr_adr = A; din = D1; tick;
      wr_adr = B; din = PB; tick;
      wr_en = 1'b0; wr_adr = A; din = D2; read_en = 1'b0; rd_adr = A; tick;
      wr_en = 1'b1; wr_adr = A; din = D2; read_en = 1'b0; rd_adr = A; tick;
      rda = idx[4] ? B : A;
      wra = idx[3] ? B : A;
      wen = idx[2];
      di  = idx[1] ? D3 : D2;
      rdn = idx[0];
      rd_adr = rda; wr_adr = wra; wr_en = wen; din = di;
      read_en = rdn; word_wen = 4'hF; byte_wen = 20'hFFFFF;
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
    din = 160'b0;
    rd_adr = A; wr_adr = A;
    read_en = 1'b0; wr_en = 1'b0;
    word_wen = 4'hF; byte_wen = 20'hFFFFF;
    rst_tri_en = 1'b0;
    clk = 1'b0;
    se = 1'b0; si_r = 1'b0; si_w = 1'b0; sehold = 1'b0;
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
    wr_en = 1'b1; read_en = 1'b0;
    word_wen = 4'hF; byte_wen = 20'hFFFFF;
    wr_adr = A; din = D1; tick;
    show("BASIC_WR_A", 0);
    wr_adr = B; din = PB; tick;
    show("BASIC_WR_B", 0);
    wr_en = 1'b0; read_en = 1'b1; rd_adr = A; tick;
    show("BASIC_RD_A", 0);
    rd_adr = B; tick;
    show("BASIC_RD_B", 0);

    // ---- 2. Collision matrix at fixed address A
    for (k = 0; k < 32; k = k + 1) begin
      mi = k[4:0];
      collision_case(mi);
    end

    // F01: fresh-address collision; both pointers B->A in same cycle
    read_en = 1'b0; wr_en = 1'b1;
    word_wen = 4'hF; byte_wen = 20'hFFFFF; rst_tri_en = 1'b0;
    wr_adr = A; din = D1; tick;
    wr_adr = B; din = PB; tick;
    wr_en = 1'b0; wr_adr = B; din = D2; rd_adr = B; read_en = 1'b0; tick;
    wr_adr = A; wr_en = 1'b1; din = D2; rd_adr = A; read_en = 1'b1; tick;
    show("F01_FRESH_BOTH", 0);
    coll_observed = coll_observed + 1;
    wr_en = 1'b0; read_en = 1'b1; rd_adr = A; tick;
    show("F01_ARRAY_A", 0);

    // F02: wrptr changes into A while read A already active
    wr_en = 1'b1; read_en = 1'b0;
    wr_adr = A; din = D1; tick;
    wr_adr = B; din = PB; tick;
    wr_en = 1'b0; wr_adr = B; din = D2; rd_adr = A; read_en = 1'b1; tick;
    show("F02_PRE_READ_A", 0);
    wr_adr = A; wr_en = 1'b1; din = D2; rd_adr = A; read_en = 1'b1; tick;
    show("F02_WRPTR_INTO_A", 0);
    coll_observed = coll_observed + 1;

    // F03: write cycle lands A=D2; read cycle only moves rdptr to A (write inputs unchanged)
    wr_en = 1'b1; read_en = 1'b0;
    word_wen = 4'hF; byte_wen = 20'hFFFFF;
    wr_adr = A; din = D1; rd_adr = B; tick;
    wr_adr = A; din = D2; rd_adr = B; read_en = 1'b0; tick;
    rd_adr = A; read_en = 1'b1; wr_adr = A; wr_en = 1'b1; din = D2; tick;
    show("F03_RDPTR_ONLY", 0);
    coll_observed = coll_observed + 1;

    // ---- 3. wrdata-only-change hold test
    wr_en = 1'b1; read_en = 1'b0;
    word_wen = 4'hF; byte_wen = 20'hFFFFF;
    wr_adr = A; din = D1; tick;
    read_en = 1'b1; rd_adr = A; wr_en = 1'b1; wr_adr = A; din = D1; tick;
    show("HOLD0_D1", 0);
    din = D2; tick;
    show("HOLD1_WRDATA_ONLY", 0);
    coll_observed = coll_observed + 1;
    read_en = 1'b0; tick;
    show("HOLD1_READ_OFF", 0);
    read_en = 1'b1; tick;
    show("HOLD2_READ_BACK", 0);

    // ---- 4. Non-colliding simultaneous read+write different addresses
    wr_en = 1'b1; read_en = 1'b0;
    wr_adr = A; din = D1; tick;
    wr_adr = B; din = PB; tick;
    wr_en = 1'b1; wr_adr = A; din = D2;
    read_en = 1'b1; rd_adr = B; tick;
    show("SIMUL_RD_B_WR_A", 0);
    wr_en = 1'b0; read_en = 1'b1; rd_adr = B; tick;
    show("SIMUL_RD_B_SETTLED", 0);
    rd_adr = A; tick;
    show("SIMUL_RD_A_NEW", 0);

    // ---- 5. reset_l low during read/write
    read_en = 1'b0; wr_en = 1'b1;
    wr_adr = A; din = D1; tick;
    wr_adr = B; din = PB; tick;
    reset_l = 1'b0;
    wr_en = 1'b1; wr_adr = B; din = D3;
    read_en = 1'b1; rd_adr = A; tick;
    show("RST_LO_ACTIVE", 0);
    wr_en = 1'b0; read_en = 1'b1; rd_adr = B; tick;
    show("RST_LO_BEFORE_RELEASE", 0);
    reset_l = 1'b1;
    wr_en = 1'b0; read_en = 1'b1; rd_adr = B; tick;
    show("RST_REL_RD_B", 0);
    rd_adr = A; tick;
    show("RST_REL_RD_A", 0);

    // ---- 6. word_wen / byte_wen masks
    reset_l = 1'b1; read_en = 1'b0; wr_en = 1'b1;
    word_wen = 4'hF; byte_wen = 20'hFFFFF;
    wr_adr = A; din = D1; tick;
    // word mask only, all bytes
    wr_en = 1'b1; wr_adr = A; din = D2;
    word_wen = 4'b0101; byte_wen = 20'hFFFFF; read_en = 1'b0; tick;
    wr_en = 1'b0; word_wen = 4'hF; byte_wen = 20'hFFFFF;
    read_en = 1'b1; rd_adr = A; tick;
    show("MASK_W0101_FF", 0);
    // byte mask only: bytes 0 and 2
    wr_en = 1'b1; wr_adr = A; din = D3;
    word_wen = 4'hF; byte_wen = 20'h00005; read_en = 1'b0; tick;
    wr_en = 1'b0; word_wen = 4'hF; byte_wen = 20'hFFFFF;
    read_en = 1'b1; rd_adr = A; tick;
    show("MASK_B00005", 0);
    // combined word 1010 + bytes 0..3
    wr_en = 1'b1; wr_adr = A; din = D2;
    word_wen = 4'b1010; byte_wen = 20'h0000F; read_en = 1'b0; tick;
    wr_en = 1'b0; word_wen = 4'hF; byte_wen = 20'hFFFFF;
    read_en = 1'b1; rd_adr = A; tick;
    show("MASK_COMB_1010_0000F", 0);
    // zero word mask
    wr_en = 1'b1; wr_adr = A; din = D3;
    word_wen = 4'b0000; byte_wen = 20'hFFFFF; read_en = 1'b0; tick;
    wr_en = 1'b0; word_wen = 4'hF; byte_wen = 20'hFFFFF;
    read_en = 1'b1; rd_adr = A; tick;
    show("MASK_ZERO_WEN", 0);
    // zero byte mask
    wr_en = 1'b1; wr_adr = A; din = D2;
    word_wen = 4'hF; byte_wen = 20'h00000; read_en = 1'b0; tick;
    wr_en = 1'b0; word_wen = 4'hF; byte_wen = 20'hFFFFF;
    read_en = 1'b1; rd_adr = A; tick;
    show("MASK_ZERO_BYTE", 0);

    // ---- 8. idle / hold
    wr_en = 1'b0; word_wen = 4'hF; byte_wen = 20'hFFFFF;
    read_en = 1'b1; rd_adr = A; tick;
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
