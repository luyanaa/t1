`timescale 1ns/1ps
// Golden behavior harness for bw_r_idct (unmodified RTL).
// Default (non-FPGA_SYN) active branch: ictag_ary[511:0] x 33b x 4 ways,
// no POR init.  Inputs (rdreq_x/wrreq_x/index mux/dec_wrway_x) capture on
// posedge clk under ~sehold.  Read is combinational into rdtag_bl_y:
//   rdreq_y & reset_l: wrreq_y ? all-X : array read per way
//   otherwise: all-X (not visible because latch gated by rdreq_y).
// SA latch transparent ONLY when ~clk, gated by rdreq_y & reset_l, so output
// holds the last read across idle/no-read cycles (NOT zeroed).
// ANY simultaneous rdreq_y & wrreq_y -> all 132 bits X (no address compare).
// Write happens on negedge clk when wrreq_y & reset_l & ~rst_tri_en, per way
// dec_wrway_y, using wrtag_wX_y directly (not flopped; same-cycle Y data).
module tb_t1mem_idct;

  localparam [6:0] A = 7'd3;
  localparam [6:0] B = 7'd7;
  localparam [6:0] C = 7'd5;
  localparam [32:0] D1 = 33'h123456789;
  localparam [32:0] D2 = 33'h023456789;
  localparam [32:0] D3 = 33'h03456789A;
  localparam [32:0] PB = 33'h0456789AB;

  reg [6:0]  index0_x, index1_x;
  reg        index_sel_x;
  reg [3:0]  dec_wrway_x;
  reg        rdreq_x, wrreq_x;
  reg [32:0] wrtag_w0_y, wrtag_w1_y, wrtag_w2_y, wrtag_w3_y;
  reg [3:0]  adj;
  reg        rclk, se, si, reset_l, sehold, rst_tri_en;
  wire [32:0] rdtag_w0_y, rdtag_w1_y, rdtag_w2_y, rdtag_w3_y;
  wire        so;

  integer cycle;
  integer k;
  integer coll_observed;
  reg [4:0] mi;

  bw_r_idct dut (
    .rdtag_w0_y(rdtag_w0_y), .rdtag_w1_y(rdtag_w1_y),
    .rdtag_w2_y(rdtag_w2_y), .rdtag_w3_y(rdtag_w3_y), .so(so),
    .rclk(rclk), .se(se), .si(si), .reset_l(reset_l), .sehold(sehold),
    .rst_tri_en(rst_tri_en),
    .index0_x(index0_x), .index1_x(index1_x), .index_sel_x(index_sel_x),
    .dec_wrway_x(dec_wrway_x), .rdreq_x(rdreq_x), .wrreq_x(wrreq_x),
    .wrtag_w0_y(wrtag_w0_y), .wrtag_w1_y(wrtag_w1_y),
    .wrtag_w2_y(wrtag_w2_y), .wrtag_w3_y(wrtag_w3_y), .adj(adj)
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
    input [8*28-1:0] tag;
    input [31:0]     extra;
    begin
      $display("@%0d %0s w0=%h w1=%h w2=%h w3=%h extra=%h",
               cycle, tag, rdtag_w0_y, rdtag_w1_y, rdtag_w2_y, rdtag_w3_y,
               extra);
    end
  endtask

  task write_tags;
    input [6:0] idx;
    input [3:0] dec;
    input [32:0] w0, w1, w2, w3;
    begin
      rdreq_x = 1'b0; wrreq_x = 1'b1;
      index0_x = idx; index1_x = idx; index_sel_x = 1'b0;
      dec_wrway_x = dec;
      wrtag_w0_y = w0; wrtag_w1_y = w1; wrtag_w2_y = w2; wrtag_w3_y = w3;
      tick;
      wrreq_x = 1'b0;
    end
  endtask

  task read_tags;
    input [6:0] idx;
    input [8*28-1:0] tag;
    begin
      rdreq_x = 1'b1; wrreq_x = 1'b0;
      index0_x = idx; index1_x = idx; index_sel_x = 1'b0;
      tick;
      show(tag, 0);
    end
  endtask

  // idx[4] = read addr B vs A; idx[3] = write addr B vs A; idx[2] = wrreq;
  // idx[1] = wrtag D3 vs D2; idx[0] = rdreq.
  task collision_case;
    input [4:0] idx;
    reg [6:0] rda, wra;
    reg       wen, rdn;
    reg [32:0] wt;
    begin
      write_tags(A, 4'b1111, D1, D1, D1, D1);
      write_tags(B, 4'b1111, PB, PB, PB, PB);
      // quiet
      rdreq_x = 1'b0; wrreq_x = 1'b0; index0_x = A; index1_x = A;
      index_sel_x = 1'b0; tick;
      // write cycle A=D2
      write_tags(A, 4'b1111, D2, D2, D2, D2);
      // collision/read cycle
      rda = idx[4] ? B : A;
      wra = idx[3] ? B : A;
      wen = idx[2];
      wt  = idx[1] ? D3 : D2;
      rdn = idx[0];
      rdreq_x = rdn; wrreq_x = wen;
      index0_x = rda; index1_x = rda; index_sel_x = 1'b0;
      dec_wrway_x = 4'b1111;
      wrtag_w0_y = wt; wrtag_w1_y = wt; wrtag_w2_y = wt; wrtag_w3_y = wt;
      tick;
      $display("@%0d M%02d w0=%h w1=%h w2=%h w3=%h extra=%b",
               cycle, idx, rdtag_w0_y, rdtag_w1_y, rdtag_w2_y, rdtag_w3_y,
               idx);
      if (idx[4] == 1'b0 && idx[3] == 1'b0 &&
          idx[2] == 1'b1 && idx[0] == 1'b1)
        coll_observed = coll_observed + 1;
    end
  endtask

  initial begin
    cycle = 0;
    coll_observed = 0;
    index0_x = A; index1_x = A; index_sel_x = 1'b0;
    dec_wrway_x = 4'b1111; rdreq_x = 1'b0; wrreq_x = 1'b0;
    wrtag_w0_y = 33'b0; wrtag_w1_y = 33'b0;
    wrtag_w2_y = 33'b0; wrtag_w3_y = 33'b0;
    adj = 4'b0; rclk = 1'b0; se = 1'b0; si = 1'b0;
    sehold = 1'b0; reset_l = 1'b1; rst_tri_en = 1'b0;
    tick;

    // ---- 1. Initialize/read basic per-way tags
    write_tags(A, 4'b1111, D1, D1, D1, D1);
    write_tags(B, 4'b1111, PB, PB, PB, PB);
    write_tags(C, 4'b1111, D2, D3, D1, PB);
    read_tags(A, "BASIC_RD_A");
    read_tags(B, "BASIC_RD_B");
    read_tags(C, "BASIC_RD_C_PERWAY");

    // ---- 2. index mux (index_sel_x): index0 vs index1
    rdreq_x = 1'b1; wrreq_x = 1'b0;
    index0_x = A; index1_x = B; index_sel_x = 1'b0;
    tick; show("INDEX_SEL0_A", 0);
    index_sel_x = 1'b1;
    tick; show("INDEX_SEL1_B", 0);
    index0_x = B; index1_x = A; index_sel_x = 1'b0;
    tick; show("INDEX_SEL0_B", 0);
    index_sel_x = 1'b1;
    tick; show("INDEX_SEL1_A", 0);

    // ---- 3. Collision matrix M00..M31
    for (k = 0; k < 32; k = k + 1) begin
      mi = k[4:0];
      collision_case(mi);
    end

    // ---- 4. Single shared index; any rdreq&wrreq -> all-X even when the
    // write only enables a subset of ways (all 4 read ways become X, only way0
    // is actually written).
    write_tags(A, 4'b1111, D1, D1, D1, D1);
    rdreq_x = 1'b0; wrreq_x = 1'b0; tick;
    rdreq_x = 1'b1; wrreq_x = 1'b1;
    index0_x = A; index1_x = A; index_sel_x = 1'b0;
    dec_wrway_x = 4'b0001;
    wrtag_w0_y = D2; wrtag_w1_y = D3; wrtag_w2_y = D3; wrtag_w3_y = D3;
    tick;
    show("COLL_SUBSET_WAY_READ_X", 0);
    coll_observed = coll_observed + 1;
    read_tags(A, "COLL_SUBSET_WAY_READBACK");

    // ---- 5. Fresh-pointer collisions F01/F02/F03
    // F01 both pointers move B->A, data D2
    write_tags(A, 4'b1111, D1, D1, D1, D1);
    write_tags(B, 4'b1111, PB, PB, PB, PB);
    rdreq_x = 1'b0; wrreq_x = 1'b0; index0_x = B; tick;
    rdreq_x = 1'b1; wrreq_x = 1'b1; index0_x = A; dec_wrway_x = 4'b1111;
    wrtag_w0_y = D2; wrtag_w1_y = D2; wrtag_w2_y = D2; wrtag_w3_y = D2;
    tick;
    show("F01_FRESH_BOTH", 0);
    coll_observed = coll_observed + 1;
    read_tags(A, "F01_ARRAY_A");
    // F02 write pointer moves into A while read A already active
    write_tags(A, 4'b1111, D1, D1, D1, D1);
    write_tags(B, 4'b1111, PB, PB, PB, PB);
    read_tags(A, "F02_PRE_READ_A");
    rdreq_x = 1'b1; wrreq_x = 1'b1; index0_x = A; dec_wrway_x = 4'b1111;
    wrtag_w0_y = D2; wrtag_w1_y = D2; wrtag_w2_y = D2; wrtag_w3_y = D2;
    tick;
    show("F02_WRPTR_INTO_A", 0);
    coll_observed = coll_observed + 1;
    // F03 read ptr only moves to A while write A still enabled
    write_tags(A, 4'b1111, D1, D1, D1, D1);
    write_tags(B, 4'b1111, PB, PB, PB, PB);
    rdreq_x = 1'b1; wrreq_x = 1'b0; index0_x = B; tick;
    show("F03_PRE_READ_B", 0);
    rdreq_x = 1'b1; wrreq_x = 1'b1; index0_x = A; dec_wrway_x = 4'b1111;
    wrtag_w0_y = D2; wrtag_w1_y = D2; wrtag_w2_y = D2; wrtag_w3_y = D2;
    tick;
    show("F03_RDPTR_ONLY", 0);
    coll_observed = coll_observed + 1;

    // ---- 6. wrdata-only change while colliding read+write active
    write_tags(A, 4'b1111, D1, D1, D1, D1);
    rdreq_x = 1'b1; wrreq_x = 1'b1; index0_x = A; dec_wrway_x = 4'b1111;
    wrtag_w0_y = D1; wrtag_w1_y = D1; wrtag_w2_y = D1; wrtag_w3_y = D1;
    tick; show("HOLD0_D1", 0);
    wrtag_w0_y = D2; wrtag_w1_y = D2; wrtag_w2_y = D2; wrtag_w3_y = D2;
    tick; show("HOLD1_WRDATA_ONLY", 0);
    coll_observed = coll_observed + 1;
    rdreq_x = 1'b0; tick;
    show("HOLD1_READ_OFF_HOLD_X", 0);
    wrreq_x = 1'b0; rdreq_x = 1'b1; tick;
    show("HOLD2_READ_BACK", 0);

    // ---- 7. Per-way masked writes (dec_wrway_y)
    write_tags(A, 4'b1111, D1, D1, D1, D1);
    write_tags(A, 4'b0101, D3, D3, D3, D3);
    read_tags(A, "WAYMASK_0101");
    write_tags(A, 4'b1010, PB, PB, PB, PB);
    read_tags(A, "WAYMASK_1010");
    write_tags(A, 4'b1000, D2, D2, D2, D2);
    read_tags(A, "WAYMASK_1000");
    write_tags(A, 4'b0000, D1, D1, D1, D1);
    read_tags(A, "WAYMASK_0000_UNCHANGED");

    // ---- 8. Write data is same-cycle Y (sampled at negedge write, not posedge)
    write_tags(A, 4'b1111, D1, D1, D1, D1);
    rdreq_x = 1'b0; wrreq_x = 1'b1; index0_x = A; index_sel_x = 1'b0;
    dec_wrway_x = 4'b1111;
    wrtag_w0_y = D1; wrtag_w1_y = D1; wrtag_w2_y = D1; wrtag_w3_y = D1;
    rclk = 1'b0; #5; rclk = 1'b1; #1;
    // inputs captured on posedge; now change Y write data before negedge
    wrtag_w0_y = D3; wrtag_w1_y = D3; wrtag_w2_y = D3; wrtag_w3_y = D3;
    #4; rclk = 1'b0; cycle = cycle + 1; #1;
    wrreq_x = 1'b0;
    read_tags(A, "WRDATA_SAMPLED_AT_NEGEDGE_D3");

    // ---- 9. SA latch timing: high phase holds old, low phase captures new
    write_tags(A, 4'b1111, D1, D1, D1, D1);
    write_tags(B, 4'b1111, PB, PB, PB, PB);
    read_tags(A, "LATCH_BASE_A");
    rdreq_x = 1'b1; wrreq_x = 1'b0;
    index0_x = B; index1_x = B; index_sel_x = 1'b0;
    rclk = 1'b0; #5; rclk = 1'b1; #1;
    show("LATCH_HIGH_POSEDGE_HOLDS_A", 0);
    #4; rclk = 1'b0; cycle = cycle + 1; #1;
    show("LATCH_LOW_NEGEDGE_CAPTURES_B", 0);
    // no-read leaves output unchanged (NOT zeroed)
    rdreq_x = 1'b0; tick;
    show("IDLE_NO_READ_HOLD_B", 0);
    tick;
    show("IDLE_NO_READ_HOLD_B_2", 0);

    // ---- 10. reset_l low: read latch gated (holds, not zero), write suppressed
    rdreq_x = 1'b1; wrreq_x = 1'b0; index0_x = A; index1_x = A;
    index_sel_x = 1'b0; tick;
    show("RESET_PRE_A", 0);
    reset_l = 1'b0;
    rdreq_x = 1'b1; wrreq_x = 1'b1; index0_x = B; index1_x = B;
    dec_wrway_x = 4'b1111;
    wrtag_w0_y = D3; wrtag_w1_y = D3; wrtag_w2_y = D3; wrtag_w3_y = D3;
    tick;
    show("RST_LO_HOLD_NOT_ZERO", 0);
    rdreq_x = 1'b1; wrreq_x = 1'b0; index0_x = B; tick;
    show("RST_LO_RD_STILL_HOLDS", 0);
    reset_l = 1'b1;
    wrreq_x = 1'b0; rdreq_x = 1'b1; index0_x = B; tick;
    show("RST_REL_RD_B_UNCHANGED", 0);
    rdreq_x = 1'b1; index0_x = A; tick;
    show("RST_REL_RD_A_UNCHANGED", 0);

    // ---- 11. rst_tri_en suppresses writes, collision still all-X on read
    write_tags(A, 4'b1111, D1, D1, D1, D1);
    rst_tri_en = 1'b1;
    rdreq_x = 1'b1; wrreq_x = 1'b1; index0_x = A; index1_x = A;
    dec_wrway_x = 4'b1111;
    wrtag_w0_y = D3; wrtag_w1_y = D3; wrtag_w2_y = D3; wrtag_w3_y = D3;
    tick;
    show("TRI_COLL_READ_X", 0);
    coll_observed = coll_observed + 1;
    wrreq_x = 1'b0; rdreq_x = 1'b1; tick;
    show("TRI_RD_NO_COLL_OLD_D1", 0);
    rst_tri_en = 1'b0;
    rdreq_x = 1'b1; wrreq_x = 1'b0; tick;
    show("TRI_REL_RD_A_UNCHANGED", 0);

    // ---- 12. sehold holds captured request controls
    write_tags(A, 4'b1111, D1, D1, D1, D1);
    write_tags(B, 4'b1111, PB, PB, PB, PB);
    read_tags(A, "SEHOLD_PRE_A");
    sehold = 1'b1;
    index0_x = B; index1_x = B;
    tick;
    show("SEHOLD_RD_HOLD_A", 0);
    sehold = 1'b0;
    tick;
    show("SEHOLD_RD_REL_B", 0);

    $display("TB_DONE collisions_observed=%0d", coll_observed);
$finish(0);
  end

endmodule
