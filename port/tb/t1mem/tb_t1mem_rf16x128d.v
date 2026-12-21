`timescale 1ns/1ps
// Golden behavior harness for bw_r_rf16x128d (unmodified RTL).
// Decoded one-hot wordlines: rd_wl / wr_wl.
module tb_t1mem_rf16x128d;

  localparam [15:0] A   = 16'h0008; // wordline for word 3
  localparam [15:0] B   = 16'h0020; // wordline for word 5
  localparam [127:0] D1 = {4{32'h12345678}};
  localparam [127:0] D2 = {4{32'h23456789}};
  localparam [127:0] D3 = {4{32'h3456789A}};
  localparam [127:0] PB = {4{32'h456789AB}};

  reg [127:0] din;
  reg [15:0]  rd_wl, wr_wl;
  reg         read_en, wr_en, rst_tri_en;
  reg         rclk, se, si, reset_l, sehold;
  wire [127:0] dout;
  wire         so;

  integer cycle;
  integer k;
  integer coll_observed;
  reg [4:0] mi;

  bw_r_rf16x128d dut (
    .dout(dout), .so(so),
    .din(din), .rd_wl(rd_wl), .wr_wl(wr_wl),
    .read_en(read_en), .wr_en(wr_en), .rst_tri_en(rst_tri_en),
    .rclk(rclk), .se(se), .si(si),
    .reset_l(reset_l), .sehold(sehold)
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

  // idx[4] = rd_wl B vs A
  // idx[3] = wr_wl B vs A
  // idx[2] = wr_en on vs off
  // idx[1] = din D3 vs D2
  // idx[0] = read_en on vs off
  task collision_case;
    input [4:0] idx;
    reg [15:0]  rda, wra;
    reg         wen, rdn;
    reg [127:0] di;
    begin
      read_en = 1'b0; wr_en = 1'b1; rst_tri_en = 1'b0;
      wr_wl = A; din = D1; tick;
      wr_wl = B; din = PB; tick;
      wr_en = 1'b0; wr_wl = A; din = D2; read_en = 1'b0; rd_wl = A; tick;
      wr_en = 1'b1; wr_wl = A; din = D2; read_en = 1'b0; rd_wl = A; tick;
      rda = idx[4] ? B : A;
      wra = idx[3] ? B : A;
      wen = idx[2];
      di  = idx[1] ? D3 : D2;
      rdn = idx[0];
      rd_wl = rda; wr_wl = wra; wr_en = wen; din = di; read_en = rdn;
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
    din = 128'b0;
    rd_wl = A; wr_wl = A;
    read_en = 1'b0; wr_en = 1'b0;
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
    wr_en = 1'b1; read_en = 1'b0;
    wr_wl = A; din = D1; tick;
    show("BASIC_WR_A", 0);
    wr_wl = B; din = PB; tick;
    show("BASIC_WR_B", 0);
    wr_en = 1'b0; read_en = 1'b1; rd_wl = A; tick;
    show("BASIC_RD_A", 0);
    rd_wl = B; tick;
    show("BASIC_RD_B", 0);

    // ---- 2. Collision matrix at fixed address A
    for (k = 0; k < 32; k = k + 1) begin
      mi = k[4:0];
      collision_case(mi);
    end

    // F01: fresh-address collision; both wordlines B->A in same cycle
    read_en = 1'b0; wr_en = 1'b1; rst_tri_en = 1'b0;
    wr_wl = A; din = D1; tick;
    wr_wl = B; din = PB; tick;
    wr_en = 1'b0; wr_wl = B; din = D2; rd_wl = B; read_en = 1'b0; tick;
    wr_wl = A; wr_en = 1'b1; din = D2; rd_wl = A; read_en = 1'b1; tick;
    show("F01_FRESH_BOTH", 0);
    coll_observed = coll_observed + 1;
    wr_en = 1'b0; read_en = 1'b1; rd_wl = A; tick;
    show("F01_ARRAY_A", 0);

    // F02: wr_wl changes into A while read A already active
    wr_en = 1'b1; read_en = 1'b0;
    wr_wl = A; din = D1; tick;
    wr_wl = B; din = PB; tick;
    wr_en = 1'b0; wr_wl = B; din = D2; rd_wl = A; read_en = 1'b1; tick;
    show("F02_PRE_READ_A", 0);
    wr_wl = A; wr_en = 1'b1; din = D2; rd_wl = A; read_en = 1'b1; tick;
    show("F02_WRPTR_INTO_A", 0);
    coll_observed = coll_observed + 1;

    // F03: write cycle lands A=D2; read cycle only moves rd_wl to A (write inputs unchanged)
    wr_en = 1'b1; read_en = 1'b0;
    wr_wl = A; din = D1; rd_wl = B; tick;
    wr_wl = A; din = D2; rd_wl = B; read_en = 1'b0; tick;
    rd_wl = A; read_en = 1'b1; wr_wl = A; wr_en = 1'b1; din = D2; tick;
    show("F03_RDPTR_ONLY", 0);
    coll_observed = coll_observed + 1;

    // ---- 3. wrdata-only-change hold test
    wr_en = 1'b1; read_en = 1'b0;
    wr_wl = A; din = D1; tick;
    read_en = 1'b1; rd_wl = A; wr_en = 1'b1; wr_wl = A; din = D1; tick;
    show("HOLD0_D1", 0);
    din = D2; tick;
    show("HOLD1_WRDATA_ONLY", 0);
    coll_observed = coll_observed + 1;
    read_en = 1'b0; tick;
    show("HOLD1_READ_OFF", 0);
    wr_en = 1'b0; read_en = 1'b1; tick;
    show("HOLD2_READ_BACK", 0);

    // ---- 4. Non-colliding simultaneous read+write different addresses
    wr_en = 1'b1; read_en = 1'b0;
    wr_wl = A; din = D1; tick;
    wr_wl = B; din = PB; tick;
    wr_en = 1'b1; wr_wl = A; din = D2;
    read_en = 1'b1; rd_wl = B; tick;
    show("SIMUL_RD_B_WR_A", 0);
    wr_en = 1'b0; read_en = 1'b1; rd_wl = B; tick;
    show("SIMUL_RD_B_SETTLED", 0);
    rd_wl = A; tick;
    show("SIMUL_RD_A_NEW", 0);

    // ---- 5. reset_l low during read/write
    read_en = 1'b0; wr_en = 1'b1;
    wr_wl = A; din = D1; tick;
    wr_wl = B; din = PB; tick;
    reset_l = 1'b0;
    wr_en = 1'b1; wr_wl = B; din = D3;
    read_en = 1'b1; rd_wl = A; tick;
    show("RST_LO_ACTIVE", 0);
    wr_en = 1'b0; read_en = 1'b1; rd_wl = B; tick;
    show("RST_LO_BEFORE_RELEASE", 0);
    reset_l = 1'b1;
    wr_en = 1'b0; read_en = 1'b1; rd_wl = B; tick;
    show("RST_REL_RD_B", 0);
    rd_wl = A; tick;
    show("RST_REL_RD_A", 0);

    // ---- 7. rf16x128d specials
    // read with zero wordline -> X
    read_en = 1'b0; wr_en = 1'b0; rst_tri_en = 1'b0;
    read_en = 1'b1; rd_wl = A; tick;
    show("SPEC_PRE_RD_A", 0);
    rd_wl = 16'h0000; tick;
    show("ZERO_RD_WL", 0);
    // collision read+write same wordline -> X
    wr_en = 1'b1; wr_wl = A; din = D1; read_en = 1'b0; rd_wl = A; tick;
    wr_en = 1'b1; wr_wl = A; din = D2; read_en = 1'b1; rd_wl = A; tick;
    show("COLL_READ_WRITE", 0);
    coll_observed = coll_observed + 1;
    // rst_tri_en: read returns all-ones when rst_tri_en_d1 set, write suppressed
    wr_en = 1'b0; read_en = 1'b1; rd_wl = A; rst_tri_en = 1'b0; tick;
    show("TRI_BASE_RD_A", 0);
    // assert rst_tri_en with read A and write B in flight
    rst_tri_en = 1'b1; read_en = 1'b1; rd_wl = A;
    wr_en = 1'b1; wr_wl = B; din = D3; tick;
    show("TRI_RD_AND_WR", 0);
    // keep rst_tri_en high, drop write request one cycle so d1 wr_en clears
    rst_tri_en = 1'b1; read_en = 1'b1; rd_wl = A; wr_en = 1'b0; tick;
    show("TRI_STAY_HIGH", 0);
    // release rst_tri_en, read B -> should still be PB (write suppressed)
    rst_tri_en = 1'b0; wr_en = 1'b0; read_en = 1'b1; rd_wl = B; tick;
    show("TRI_REL_RD_B", 0);
    // zero write wordline does nothing
    wr_en = 1'b1; wr_wl = A; din = D2; read_en = 1'b0; rd_wl = A; tick;
    wr_wl = 16'h0000; wr_en = 1'b1; din = D3; read_en = 1'b0; tick;
    wr_en = 1'b0; read_en = 1'b1; rd_wl = A; tick;
    show("ZERO_WR_WL_RD_A", 0);

    // ---- 8. idle / hold
    wr_en = 1'b0; read_en = 1'b1; rd_wl = A; tick;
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
