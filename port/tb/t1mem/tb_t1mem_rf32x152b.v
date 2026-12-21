`timescale 1ns/1ps
// Golden behavior harness for bw_r_rf32x152b (unmodified RTL).
// Active branch: full-word posedge write/read, same-address collision
// BYPASSES NEW data, async ~reset_l drives local_dout to all-X.
module tb_t1mem_rf32x152b;

  localparam [4:0] A   = 5'd3;
  localparam [4:0] B   = 5'd7;
  localparam [151:0] D1 = {19{8'h12}};
  localparam [151:0] D2 = {19{8'h23}};
  localparam [151:0] D3 = {19{8'h34}};
  localparam [151:0] PB = {19{8'h45}};

  reg [151:0] din;
  reg [4:0]   rd_adr, wr_adr;
  reg         rd_en, wr_en;
  reg         rst_tri_en, rclk, se, si, reset_l, sehold;
  wire [151:0] dout;
  wire         so;

  integer cycle;
  integer k;
  integer coll_observed;
  reg [4:0] mi;

  bw_r_rf32x152b dut (
    .dout(dout), .so(so),
    .rd_adr(rd_adr), .rd_en(rd_en),
    .wr_en(wr_en), .wr_adr(wr_adr), .din(din),
    .rclk(rclk), .reset_l(reset_l),
    .rst_tri_en(rst_tri_en), .sehold(sehold), .si(si), .se(se)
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

  // idx[4] = rd_adr B vs A; idx[3] = wr_adr B vs A; idx[2] = wr_en on;
  // idx[1] = din D3 vs D2; idx[0] = rd_en on.
  task collision_case;
    input [4:0] idx;
    reg [4:0]   rda, wra;
    reg         wen, rdn;
    reg [151:0] di;
    begin
      rd_en = 1'b0; wr_en = 1'b1; rst_tri_en = 1'b0;
      wr_adr = A; din = D1; rd_adr = A; tick;
      wr_adr = B; din = PB; tick;
      wr_en = 1'b0; wr_adr = A; din = D2; rd_en = 1'b0; rd_adr = A; tick;
      wr_en = 1'b1; wr_adr = A; din = D2; rd_en = 1'b0; rd_adr = A; tick;
      rda = idx[4] ? B : A;
      wra = idx[3] ? B : A;
      wen = idx[2];
      di  = idx[1] ? D3 : D2;
      rdn = idx[0];
      rd_adr = rda; wr_adr = wra; wr_en = wen; din = di; rd_en = rdn;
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
    din = 152'b0;
    rd_adr = A; wr_adr = A;
    rd_en = 1'b0; wr_en = 1'b0;
    rst_tri_en = 1'b0;
    rclk = 1'b0;
    se = 1'b0; si = 1'b0; sehold = 1'b0;
    reset_l = 1'b1;
    tick;

    // ---- reset behavior: reset_l low drives dout all-X
    reset_l = 1'b0;
    #1;
    show("RESET_LOW_EDGE", 0);
    tick;
    show("RESET_LO", 0);
    reset_l = 1'b1;
    #1;
    show("RESET_HI_EDGE", 0);
    tick;
    show("RESET_HI", 0);

    // ---- 1. Basic baseline
    wr_en = 1'b1; rd_en = 1'b0;
    wr_adr = A; din = D1; tick;
    show("BASIC_WR_A", 0);
    wr_adr = B; din = PB; tick;
    show("BASIC_WR_B", 0);
    wr_en = 1'b0; rd_en = 1'b1;
    rd_adr = A; tick;
    show("BASIC_RD_A", 0);
    rd_adr = B; tick;
    show("BASIC_RD_B", 0);

    // ---- 2. Collision matrix at fixed address A
    for (k = 0; k < 32; k = k + 1) begin
      mi = k[4:0];
      collision_case(mi);
    end

    // F01: fresh-address collision, both pointers move B->A in same cycle
    rd_en = 1'b0; wr_en = 1'b1; rst_tri_en = 1'b0;
    wr_adr = A; din = D1; rd_adr = A; tick;
    wr_adr = B; din = PB; tick;
    wr_en = 1'b0; wr_adr = B; din = D2; rd_adr = B; rd_en = 1'b0; tick;
    wr_adr = A; wr_en = 1'b1; din = D2; rd_adr = A; rd_en = 1'b1; tick;
    show("F01_FRESH_BOTH", 0);
    coll_observed = coll_observed + 1;
    wr_en = 1'b0; rd_en = 1'b1; rd_adr = A; tick;
    show("F01_ARRAY_A", 0);

    // F02: wr_adr changes into A while read A already active
    wr_en = 1'b1; rd_en = 1'b0;
    wr_adr = A; din = D1; tick;
    wr_adr = B; din = PB; tick;
    wr_en = 1'b0; wr_adr = B; din = D2; rd_adr = A; rd_en = 1'b1; tick;
    show("F02_PRE_READ_A", 0);
    wr_adr = A; wr_en = 1'b1; din = D2; rd_adr = A; rd_en = 1'b1; tick;
    show("F02_WRPTR_INTO_A", 0);
    coll_observed = coll_observed + 1;

    // F03: write cycle lands A=D2; read cycle only moves rd_adr to A
    wr_en = 1'b1; rd_en = 1'b0;
    wr_adr = A; din = D1; rd_adr = B; tick;
    wr_adr = A; din = D2; rd_adr = B; rd_en = 1'b0; tick;
    rd_adr = A; rd_en = 1'b1; wr_adr = A; wr_en = 1'b1; din = D2; tick;
    show("F03_RDPTR_ONLY", 0);
    coll_observed = coll_observed + 1;

    // ---- 3. wrdata-only-change hold test (collision bypass follows new din)
    wr_en = 1'b1; rd_en = 1'b0;
    wr_adr = A; din = D1; tick;
    rd_en = 1'b1; rd_adr = A; wr_en = 1'b1; wr_adr = A; din = D1; tick;
    show("HOLD0_D1", 0);
    din = D2; tick;
    show("HOLD1_WRDATA_ONLY", 0);
    coll_observed = coll_observed + 1;
    rd_en = 1'b0; tick;
    show("HOLD1_READ_OFF", 0);
    wr_en = 1'b0; rd_en = 1'b1; tick;
    show("HOLD2_READ_BACK", 0);

    // ---- 4. Non-colliding simultaneous read+write different addresses
    wr_en = 1'b1; rd_en = 1'b0;
    wr_adr = A; din = D1; tick;
    wr_adr = B; din = PB; tick;
    wr_en = 1'b1; wr_adr = A; din = D2;
    rd_en = 1'b1; rd_adr = B; tick;
    show("SIMUL_RD_B_WR_A", 0);
    wr_en = 1'b0; rd_en = 1'b1; rd_adr = B; tick;
    show("SIMUL_RD_B_SETTLED", 0);
    rd_adr = A; tick;
    show("SIMUL_RD_A_NEW", 0);

    // ---- 5. reset_l low during read/write
    rd_en = 1'b0; wr_en = 1'b1;
    wr_adr = A; din = D1; tick;
    wr_adr = B; din = PB; tick;
    reset_l = 1'b0;
    #1;
    show("RST_LO_EDGE_X", 0);
    wr_en = 1'b1; wr_adr = B; din = D3; rd_en = 1'b0; tick;
    show("RST_LO_NO_READ", 0);
    // read is NOT gated by reset_l; write is (wr_vld includes reset_l)
    wr_en = 1'b1; wr_adr = A; din = D2;
    rd_en = 1'b1; rd_adr = B; tick;
    show("RST_LO_WITH_READ_B", 0);
    reset_l = 1'b1;
    #1;
    show("RST_REL_EDGE_X", 0);
    wr_en = 1'b0; rd_en = 1'b1; rd_adr = B; tick;
    show("RST_REL_RD_B", 0);
    rd_adr = A; tick;
    show("RST_REL_RD_A", 0);

    // ---- 6. rst_tri_en gates write
    wr_en = 1'b1; rd_en = 1'b0; rst_tri_en = 1'b0;
    wr_adr = A; din = D1; tick;
    rst_tri_en = 1'b1;
    wr_adr = A; din = D3; tick;
    wr_en = 1'b0; rd_en = 1'b1; rd_adr = A; rst_tri_en = 1'b0; tick;
    show("TRI_WR_SUPPRESSED_A", 0);

    // ---- 7. sehold recirculates captured controls/data
    wr_en = 1'b1; rd_en = 1'b0;
    wr_adr = A; din = D1; tick;
    wr_adr = B; din = PB; tick;
    wr_en = 1'b0; rd_en = 1'b1; rd_adr = A; tick;
    show("SEHOLD_PRE", 0);
    sehold = 1'b1;
    rd_adr = B;
    tick;
    show("SEHOLD_RD_HOLD", 0);
    sehold = 1'b0;
    tick;
    show("SEHOLD_RD_REL_B", 0);

    // ---- 8. idle / hold
    rd_en = 1'b1; rd_adr = A; tick;
    show("IDLE_LAST_READ", 0);
    rd_en = 1'b0; tick;
    show("IDLE_1", 0);
    tick;
    show("IDLE_2", 0);
    tick;
    show("IDLE_3", 0);

    $display("TB_DONE collisions_observed=%0d", coll_observed);
$finish(0);
  end

endmodule
