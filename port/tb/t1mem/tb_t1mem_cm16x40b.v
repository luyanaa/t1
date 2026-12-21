`timescale 1ns/1ps
// Golden behavior harness for bw_r_cm16x40b (unmodified RTL).
// Dual-ported CAM: lookup runs on negedge rclk, match/match_idx outputs are
// REGISTERED (update at next posedge); no write-conflict X masking in match;
// read collisions same nonzero addr -> X; addr 0 read -> all 1s; rst_l -> 0.
module tb_t1mem_cm16x40b;

  localparam [15:0] A  = 16'h0008; // entry 3
  localparam [15:0] B  = 16'h0020; // entry 5
  localparam [39:0] D1 = 40'h123456789A;
  localparam [39:0] D2 = 40'h23456789AB;
  localparam [39:0] D3 = 40'h3456789ABC;
  localparam [39:0] PB = 40'h456789ABCD;

  localparam [31:0] K1  = 32'h11223344;
  localparam [31:0] K2  = 32'h55667788;
  localparam [31:0] K3  = 32'h11223355;
  localparam [31:0] K1X = 32'hDEAD0344;
  localparam [31:0] KNO   = 32'hCAFEBABE;
  localparam [31:0] KZERO = 32'h00000000;
  localparam [39:0] E0  = {K1, 8'h11};
  localparam [39:0] E0B = {K2, 8'h99};
  localparam [39:0] E3  = {K2, 8'h22};
  localparam [39:0] E5  = {K1, 8'h33};
  localparam [39:0] E15 = {K3, 8'h44};

  reg [15:0] adr_w, adr_r;
  reg [39:0] din;
  reg        write_en, rst_tri_en, read_en, lookup_en;
  reg [39:8] key;
  reg        rclk, sehold, se, si, rst_l;
  wire [39:0] dout;
  wire [15:0] match, match_idx;
  wire        so;

  integer cycle;
  integer k;
  integer coll_observed;
  reg [4:0] mi;

  bw_r_cm16x40b dut (
    .dout(dout), .match(match), .match_idx(match_idx), .so(so),
    .adr_w(adr_w), .din(din), .write_en(write_en), .rst_tri_en(rst_tri_en),
    .adr_r(adr_r), .read_en(read_en), .lookup_en(lookup_en), .key(key),
    .rclk(rclk), .sehold(sehold), .se(se), .si(si), .rst_l(rst_l)
  );

  task tick;
    begin
      #5 rclk = 1'b1;
      #5 rclk = 1'b0;
      cycle = cycle + 1;
      #1;
    end
  endtask

  task show_cam;
    input [8*24-1:0] tag;
    input [31:0]     extra;
    begin
      $display("@%0d %0s dout=%h match=%h midx=%h extra=%h",
               cycle, tag, dout, match, match_idx, extra);
    end
  endtask

  task write_entry;
    input [15:0] wl;
    input [39:0] data;
    begin
      adr_w = wl; din = data; write_en = 1'b1;
      adr_r = A; read_en = 1'b0; lookup_en = 1'b0; rst_tri_en = 1'b0;
      tick;
    end
  endtask

  // registered-match timing: extra=0 is the first tick after lookup_en/key
  // change (match still previous), extra=1 is the next tick (updated).
  task lookup;
    input [31:0] kval;
    input [8*24-1:0] tag;
    begin
      write_en = 1'b0; lookup_en = 1'b1; key = kval;
      tick;
      show_cam(tag, 32'h0);
      tick;
      show_cam(tag, 32'h1);
    end
  endtask

  // idx[4] = rd_adr B vs A; idx[3] = wr_adr B vs A; idx[2] = write_en on;
  // idx[1] = din D3 vs D2; idx[0] = read_en on.
  task collision_case;
    input [4:0] idx;
    reg [15:0]  rda, wra;
    reg         wen, rdn;
    reg [39:0]  di;
    begin
      read_en = 1'b0; write_en = 1'b1; rst_tri_en = 1'b0; lookup_en = 1'b0;
      adr_w = A; din = D1; adr_r = A; tick;
      adr_w = B; din = PB; tick;
      write_en = 1'b0; adr_w = A; din = D2; read_en = 1'b0; adr_r = A; tick;
      write_en = 1'b1; adr_w = A; din = D2; read_en = 1'b0; adr_r = A; tick;
      rda = idx[4] ? B : A;
      wra = idx[3] ? B : A;
      wen = idx[2];
      di  = idx[1] ? D3 : D2;
      rdn = idx[0];
      adr_r = rda; adr_w = wra; write_en = wen; din = di; read_en = rdn;
      tick;
      $display("@%0d M%02d dout=%h match=%h midx=%h extra=%b",
               cycle, idx, dout, match, match_idx, idx);
      if (idx[4] == 1'b0 && idx[3] == 1'b0 &&
          idx[2] == 1'b1 && idx[0] == 1'b1)
        coll_observed = coll_observed + 1;
    end
  endtask

  initial begin
    cycle = 0;
    coll_observed = 0;
    adr_w = 16'h0; adr_r = 16'h0; din = 40'b0;
    write_en = 1'b0; read_en = 1'b0; lookup_en = 1'b0;
    key = 32'h0;
    rst_tri_en = 1'b0;
    rclk = 1'b0;
    sehold = 1'b0; se = 1'b0; si = 1'b0;
    rst_l = 1'b0;
    tick;
    show_cam("RESET_LO", 0);
    rst_l = 1'b1;
    tick;
    show_cam("RESET_HI", 0);

    // ---- 1. Basic CAM writes and reads
    write_entry(16'h0001, E0);
    show_cam("BASIC_WR_E0", 0);
    write_entry(16'h0008, E3);
    show_cam("BASIC_WR_E3", 0);
    write_entry(16'h0020, E5);
    show_cam("BASIC_WR_E5", 0);
    write_entry(16'h8000, E15);
    show_cam("BASIC_WR_E15", 0);
    write_en = 1'b0; read_en = 1'b1; adr_r = 16'h0001; tick;
    show_cam("BASIC_RD_E0", 0);
    adr_r = 16'h0008; tick;
    show_cam("BASIC_RD_E3", 0);
    adr_r = 16'h0020; tick;
    show_cam("BASIC_RD_E5", 0);
    adr_r = 16'h8000; tick;
    show_cam("BASIC_RD_E15", 0);
    adr_r = 16'h0000; tick;
    show_cam("ZERO_ADDR_READ", 0);
    write_en = 1'b1; adr_w = 16'h0000; din = D1; read_en = 1'b1; adr_r = 16'h0000;
    tick;
    show_cam("ZERO_ADDR_RW_ALLONES", 0);

    // ---- 2. Collision matrix at fixed non-zero entries A=3, B=5
    for (k = 0; k < 32; k = k + 1) begin
      mi = k[4:0];
      collision_case(mi);
    end

    // F01
    read_en = 1'b0; write_en = 1'b1; rst_tri_en = 1'b0; lookup_en = 1'b0;
    adr_w = A; din = D1; adr_r = A; tick;
    adr_w = B; din = PB; tick;
    write_en = 1'b0; adr_w = B; din = D2; adr_r = B; read_en = 1'b0; tick;
    adr_w = A; write_en = 1'b1; din = D2; adr_r = A; read_en = 1'b1; tick;
    show_cam("F01_FRESH_BOTH", 0);
    coll_observed = coll_observed + 1;
    write_en = 1'b0; read_en = 1'b1; adr_r = A; tick;
    show_cam("F01_ARRAY_A", 0);

    // F02
    write_en = 1'b1; read_en = 1'b0;
    adr_w = A; din = D1; tick;
    adr_w = B; din = PB; tick;
    write_en = 1'b0; adr_w = B; din = D2; adr_r = A; read_en = 1'b1; tick;
    show_cam("F02_PRE_READ_A", 0);
    adr_w = A; write_en = 1'b1; din = D2; adr_r = A; read_en = 1'b1; tick;
    show_cam("F02_WRPTR_INTO_A", 0);
    coll_observed = coll_observed + 1;

    // F03
    write_en = 1'b1; read_en = 1'b0;
    adr_w = A; din = D1; adr_r = B; tick;
    adr_w = A; din = D2; adr_r = B; read_en = 1'b0; tick;
    adr_r = A; read_en = 1'b1; adr_w = A; write_en = 1'b1; din = D2; tick;
    show_cam("F03_RDPTR_ONLY", 0);
    coll_observed = coll_observed + 1;

    // ---- 3. wrdata-only-change hold test
    write_en = 1'b1; read_en = 1'b0;
    adr_w = A; din = D1; tick;
    read_en = 1'b1; adr_r = A; write_en = 1'b1; adr_w = A; din = D1; tick;
    show_cam("HOLD0_D1", 0);
    din = D2; tick;
    show_cam("HOLD1_WRDATA_ONLY", 0);
    coll_observed = coll_observed + 1;
    read_en = 1'b0; tick;
    show_cam("HOLD1_READ_OFF", 0);
    write_en = 1'b0; read_en = 1'b1; tick;
    show_cam("HOLD2_READ_BACK", 0);

    // ---- 4. Non-colliding simultaneous read+write different addresses
    write_en = 1'b1; read_en = 1'b0;
    adr_w = A; din = D1; tick;
    adr_w = B; din = PB; tick;
    write_en = 1'b1; adr_w = A; din = D2;
    read_en = 1'b1; adr_r = B; tick;
    show_cam("SIMUL_RD_B_WR_A", 0);
    write_en = 1'b0; read_en = 1'b1; adr_r = B; tick;
    show_cam("SIMUL_RD_B_SETTLED", 0);
    adr_r = A; tick;
    show_cam("SIMUL_RD_A_NEW", 0);

    // ---- 5. rst_l low during read/write
    read_en = 1'b0; write_en = 1'b1;
    adr_w = A; din = D1; tick;
    adr_w = B; din = PB; tick;
    rst_l = 1'b0;
    #1;
    show_cam("RST_LO_EDGE", 0);
    write_en = 1'b1; adr_w = B; din = D3;
    read_en = 1'b1; adr_r = A; tick;
    show_cam("RST_LO_ACTIVE", 0);
    write_en = 1'b0; read_en = 1'b1; adr_r = B; tick;
    show_cam("RST_LO_BEFORE_RELEASE", 0);
    rst_l = 1'b1;
    tick;
    show_cam("RST_REL_RD_B", 0);
    adr_r = A; tick;
    show_cam("RST_REL_RD_A", 0);

    // ---- 6. rst_tri_en read returns all-ones; write suppressed
    write_en = 1'b0; read_en = 1'b1; adr_r = A; rst_tri_en = 1'b0; tick;
    show_cam("TRI_BASE_RD_A", 0);
    rst_tri_en = 1'b1; read_en = 1'b1; adr_r = A;
    write_en = 1'b1; adr_w = B; din = D3; tick;
    show_cam("TRI_RD_AND_WR", 0);
    rst_tri_en = 1'b1; read_en = 1'b1; adr_r = A; write_en = 1'b0; tick;
    show_cam("TRI_STAY_HIGH", 0);
    rst_tri_en = 1'b0; write_en = 1'b0; read_en = 1'b1; adr_r = B; tick;
    show_cam("TRI_REL_RD_B", 0);

    // ---- 7. CAM re-populate + lookup sweep (registered match timing)
    write_entry(16'h0001, E0);
    write_entry(16'h0008, E3);
    write_entry(16'h0020, E5);
    write_entry(16'h8000, E15);
    // force match_p/match to known 0
    adr_w = 16'h0; adr_r = 16'h0; read_en = 1'b0; write_en = 1'b0;
    lookup_en = 1'b0; key = KNO; tick; tick;
    show_cam("LOOKUP_IDLE_ZERO", 0);
    lookup(K1,  "LOOKUP_K1");
    lookup(K2,  "LOOKUP_K2");
    lookup(K3,  "LOOKUP_K3");
    lookup(KNO, "LOOKUP_NOHIT");
    lookup(K1X, "LOOKUP_K1X_PARTIAL");
    lookup(KZERO, "LOOKUP_ZERO_KEY_POR");
    lookup_en = 1'b0; key = K1; tick; tick;
    show_cam("LOOKUP_OFF", 0);

    // ---- 8. concurrent write during lookup: NO X masking (array is updated
    //        before the negedge lookup, so entry0 matches its NEW value)
    key = K1; lookup_en = 1'b1;
    write_en = 1'b1; adr_w = 16'h0001; din = E0B;
    tick;
    show_cam("COLL_LOOKUP_WR_E0_C0", 0);
    tick;
    show_cam("COLL_LOOKUP_WR_E0_C1", 1);
    write_en = 1'b0; lookup_en = 1'b1; key = K1;
    tick;
    show_cam("LOOKUP_K1_AFTER_WR", 0);

    // restore entry 0 = K1 and verify clean lookup
    write_entry(16'h0001, E0);
    lookup(K1, "LOOKUP_K1_RESTORED");

    // ---- 9. reset low clears match_p at rst edge, registered match next clk
    rst_l = 1'b0;
    #1;
    show_cam("RST_LO_ASSERT_MATCH", 0);
    tick;
    show_cam("RST_LO_CLOCKED", 0);
    lookup_en = 1'b0; key = K1;
    rst_l = 1'b1;
    tick;
    show_cam("RST_REL_CLOCKED", 0);

    // ---- 10. sehold holds captured controls
    write_entry(16'h0008, D1);
    write_entry(16'h0020, PB);
    write_en = 1'b0; adr_w = 16'h0; lookup_en = 1'b0;
    read_en = 1'b1; adr_r = A; tick;
    show_cam("SEHOLD_PRE", 0);
    sehold = 1'b1;
    adr_r = B;
    tick;
    show_cam("SEHOLD_RD_HOLD", 0);
    sehold = 1'b0;
    tick;
    show_cam("SEHOLD_RD_REL_B", 0);

    // ---- 11. idle / hold
    read_en = 1'b1; adr_r = A; tick;
    show_cam("IDLE_LAST_READ", 0);
    read_en = 1'b0; tick;
    show_cam("IDLE_1", 0);
    tick;
    show_cam("IDLE_2", 0);
    tick;
    show_cam("IDLE_3", 0);

    $display("TB_DONE collisions_observed=%0d", coll_observed);
$finish(0);
  end

endmodule
