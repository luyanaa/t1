`timescale 1ns/1ps
// Golden behavior harness for bw_r_rf32x80 (unmodified RTL).
// Active branch: nibble-masked RMW, X on same-address read/write collision,
// negedge reset_l clears local_dout, posedge reset_l replays registered d1
// controls if clk is high (legacy reset-as-clock blocks).
module tb_t1mem_rf32x80;

  localparam [4:0] A   = 5'd3;
  localparam [4:0] B   = 5'd7;
  localparam [79:0] D1 = {10{8'h12}};
  localparam [79:0] D2 = {10{8'h23}};
  localparam [79:0] D3 = {10{8'h34}};
  localparam [79:0] PB = {10{8'h45}};

  reg [79:0] din;
  reg [4:0]  rd_adr, wr_adr;
  reg        rd_en, wr_en;
  reg [19:0] nib_wr_en;
  reg        rst_tri_en, rclk, se, si, reset_l, sehold;
  wire [79:0] dout;
  wire        so;

  integer cycle;
  integer k;
  integer coll_observed;
  reg [4:0] mi;

  bw_r_rf32x80 dut (
    .dout(dout), .so(so),
    .rd_adr(rd_adr), .rd_en(rd_en),
    .wr_en(wr_en), .nib_wr_en(nib_wr_en), .wr_adr(wr_adr),
    .din(din), .rclk(rclk), .reset_l(reset_l),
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
    reg [79:0]  di;
    begin
      // independent preload A=D1, B=PB
      rd_en = 1'b0; wr_en = 1'b1; nib_wr_en = 20'hFFFFF; rst_tri_en = 1'b0;
      wr_adr = A; din = D1; rd_adr = A; tick;
      wr_adr = B; din = PB; tick;
      // quiet cycle pointing at A, write off, D2 staged
      wr_en = 1'b0; wr_adr = A; din = D2; rd_en = 1'b0; rd_adr = A; tick;
      // write cycle: A=D2, read off
      wr_en = 1'b1; wr_adr = A; din = D2; rd_en = 1'b0; rd_adr = A; tick;
      // collision/read cycle
      rda = idx[4] ? B : A;
      wra = idx[3] ? B : A;
      wen = idx[2];
      di  = idx[1] ? D3 : D2;
      rdn = idx[0];
      rd_adr = rda; wr_adr = wra; wr_en = wen; din = di; rd_en = rdn;
      nib_wr_en = 20'hFFFFF;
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
    din = 80'b0;
    rd_adr = A; wr_adr = A;
    rd_en = 1'b0; wr_en = 1'b0;
    nib_wr_en = 20'hFFFFF;
    rst_tri_en = 1'b0;
    rclk = 1'b0;
    se = 1'b0; si = 1'b0; sehold = 1'b0;
    reset_l = 1'b1;
    tick;

    // ---- reset behavior: negedge reset_l clears local_dout to 0
    reset_l = 1'b0;
    #1;
    show("RESET_LOW_EDGE", 0);
    tick;
    show("RESET_LO", 0);
    reset_l = 1'b1;
    tick;
    show("RESET_HI", 0);

    // ---- 1. Basic baseline
    wr_en = 1'b1; rd_en = 1'b0; nib_wr_en = 20'hFFFFF;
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
    rd_en = 1'b0; wr_en = 1'b1; nib_wr_en = 20'hFFFFF; rst_tri_en = 1'b0;
    wr_adr = A; din = D1; rd_adr = A; tick;
    wr_adr = B; din = PB; tick;
    wr_en = 1'b0; wr_adr = B; din = D2; rd_adr = B; rd_en = 1'b0; tick;
    wr_adr = A; wr_en = 1'b1; din = D2; rd_adr = A; rd_en = 1'b1; tick;
    show("F01_FRESH_BOTH", 0);
    coll_observed = coll_observed + 1;
    wr_en = 1'b0; rd_en = 1'b1; rd_adr = A; tick;
    show("F01_ARRAY_A", 0);

    // F02: wr_adr changes into A while read A already active
    wr_en = 1'b1; rd_en = 1'b0; nib_wr_en = 20'hFFFFF;
    wr_adr = A; din = D1; tick;
    wr_adr = B; din = PB; tick;
    wr_en = 1'b0; wr_adr = B; din = D2; rd_adr = A; rd_en = 1'b1; tick;
    show("F02_PRE_READ_A", 0);
    wr_adr = A; wr_en = 1'b1; din = D2; rd_adr = A; rd_en = 1'b1; tick;
    show("F02_WRPTR_INTO_A", 0);
    coll_observed = coll_observed + 1;

    // F03: write cycle lands A=D2; read cycle only moves rd_adr to A
    wr_en = 1'b1; rd_en = 1'b0; nib_wr_en = 20'hFFFFF;
    wr_adr = A; din = D1; rd_adr = B; tick;
    wr_adr = A; din = D2; rd_adr = B; rd_en = 1'b0; tick;
    rd_adr = A; rd_en = 1'b1; wr_adr = A; wr_en = 1'b1; din = D2; tick;
    show("F03_RDPTR_ONLY", 0);
    coll_observed = coll_observed + 1;

    // ---- 3. wrdata-only-change hold test
    wr_en = 1'b1; rd_en = 1'b0; nib_wr_en = 20'hFFFFF;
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
    wr_en = 1'b1; rd_en = 1'b0; nib_wr_en = 20'hFFFFF;
    wr_adr = A; din = D1; tick;
    wr_adr = B; din = PB; tick;
    wr_en = 1'b1; wr_adr = A; din = D2;
    rd_en = 1'b1; rd_adr = B; tick;
    show("SIMUL_RD_B_WR_A", 0);
    wr_en = 1'b0; rd_en = 1'b1; rd_adr = B; tick;
    show("SIMUL_RD_B_SETTLED", 0);
    rd_adr = A; tick;
    show("SIMUL_RD_A_NEW", 0);

    // ---- 5. reset_l low during read/write (clears dout, suppresses write)
    rd_en = 1'b0; wr_en = 1'b1; nib_wr_en = 20'hFFFFF;
    wr_adr = A; din = D1; tick;
    wr_adr = B; din = PB; tick;
    reset_l = 1'b0;
    wr_en = 1'b1; wr_adr = B; din = D3;
    rd_en = 1'b1; rd_adr = A; tick;
    show("RST_LO_ACTIVE", 0);
    wr_en = 1'b0; rd_en = 1'b1; rd_adr = B; tick;
    show("RST_LO_BEFORE_RELEASE", 0);
    reset_l = 1'b1;
    wr_en = 1'b0; rd_en = 1'b1; rd_adr = B; tick;
    show("RST_REL_RD_B", 0);
    rd_adr = A; tick;
    show("RST_REL_RD_A", 0);

    // ---- 6. nibble write masks (bit k = 4 data bits)
    reset_l = 1'b1; rd_en = 1'b0; wr_en = 1'b1;
    nib_wr_en = 20'hFFFFF; wr_adr = A; din = D1; tick;
    din = D2; nib_wr_en = 20'h55555; tick;
    wr_en = 1'b0; rd_en = 1'b1; rd_adr = A; tick;
    show("MASK_55555", 0);
    wr_en = 1'b1; din = D3; nib_wr_en = 20'hAAAAA; tick;
    wr_en = 1'b0; rd_en = 1'b1; rd_adr = A; tick;
    show("MASK_AAAAA", 0);
    wr_en = 1'b1; din = D2; nib_wr_en = 20'h80000; tick;
    wr_en = 1'b0; rd_en = 1'b1; rd_adr = A; tick;
    show("MASK_BIT19", 0);
    wr_en = 1'b1; din = D1; nib_wr_en = 20'h00001; tick;
    wr_en = 1'b0; rd_en = 1'b1; rd_adr = A; tick;
    show("MASK_BIT0", 0);
    wr_en = 1'b1; din = D3; nib_wr_en = 20'h00000; tick;
    wr_en = 1'b0; rd_en = 1'b1; rd_adr = A; tick;
    show("MASK_ZERO", 0);
    nib_wr_en = 20'hFFFFF;

    // ---- 7. sehold holds captured read controls
    wr_en = 1'b1; rd_en = 1'b0; wr_adr = A; din = D1; nib_wr_en = 20'hFFFFF; tick;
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
    rd_adr = A; tick;
    show("SEHOLD_RD_A", 0);

    // ---- 8. posedge reset_l replay of registered d1 controls (clk high)
    // preload A=D1, B=PB
    wr_en = 1'b1; rd_en = 1'b0; wr_adr = A; din = D1; nib_wr_en = 20'hFFFFF; tick;
    wr_adr = B; din = PB; tick;
    // pure read replay: capture d1 rd_en=1 rd_adr=A, wr_en=0
    rd_en = 1'b1; rd_adr = A; wr_en = 1'b0; wr_adr = A; din = D2;
    tick;
    show("REPLAY_RD_PRE", 0);
    // assert reset low with clk low -> clears local_dout, then clk high, then
    // raise reset_l while clk is high -> posedge reset_l replays d1 read
    reset_l = 1'b0;
    #1;
    show("REPLAY_RST_LOW_CLEAR", 0);
    rclk = 1'b1;
    #1;
    show("REPLAY_RST_LOW_CLK_HI", 0);
    reset_l = 1'b1;
    #1;
    show("REPLAY_RD_POSEDGE_RST", 0);
    rclk = 1'b0;
    #1;
    cycle = cycle + 1;
    // normalize: reset_l=1, do a normal tick read A
    rd_en = 1'b1; rd_adr = A; tick;
    show("REPLAY_POST_RD_A", 0);

    // replay write: capture d1 wr_en=1 wr_adr=A din=D2 while reset low
    reset_l = 1'b0;
    #1;
    rd_en = 1'b0; wr_en = 1'b1; wr_adr = A; din = D2; nib_wr_en = 20'hFFFFF;
    #1;
    rclk = 1'b1;
    #1;
    reset_l = 1'b1;
    #1;
    show("REPLAY_WR_POSEDGE_RST", 0);
    rclk = 1'b0;
    #1;
    cycle = cycle + 1;
    wr_en = 1'b0; rd_en = 1'b1; rd_adr = A; tick;
    show("REPLAY_WR_READBACK_A", 0);

    // replay read collision: capture d1 rd_en=1 wr_en=1 both at A while reset low
    reset_l = 1'b0;
    #1;
    rd_en = 1'b1; rd_adr = A; wr_en = 1'b1; wr_adr = A; din = D3;
    nib_wr_en = 20'hFFFFF;
    #1;
    rclk = 1'b1;
    #1;
    reset_l = 1'b1;
    #1;
    show("REPLAY_COLL_POSEDGE_RST", 0);
    coll_observed = coll_observed + 1;
    rclk = 1'b0;
    #1;
    cycle = cycle + 1;
    wr_en = 1'b0; rd_en = 1'b1; rd_adr = A; tick;
    show("REPLAY_COLL_ARRAY_A", 0);

    // ---- 9. idle / hold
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
