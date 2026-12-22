`timescale 1ns/1ps
// Golden behavior harness for bw_r_rf16x32 (unmodified RTL).
// Active branch: default reg [511:0] idcv_ary (no POR init, no FPGA split).
// 128 sets x 4 lines x 4 ways x 1b.  Inputs capture on posedge clk; read is
// combinational into vbit, and vbit_sa is a HIGH-PHASE latch (if (clk)).
// Write happens on negedge clk, gated by wrreq_d1 & ~(rst_tri_en|~reset_l).
// Collision merge (same SET only, rd_index[6:2]==wr_index[6:2]):
//   old0/new0 -> 0, old0/new1 -> X, old1/new0 -> 0, old1/new1 -> 1.
// Write always succeeds.  dout = (~reset_l | ~rdreq_d1) ? 0 : vbit_sa.
module tb_t1mem_rf16x32;

  localparam [4:0] SA = 5'd3;   // set A
  localparam [4:0] SB = 5'd7;   // set B
  localparam [6:0] RA    = {SA, 2'b00}; // set A, line 0
  localparam [6:0] RA_L1 = {SA, 2'b01}; // set A, line 1
  localparam [6:0] RB    = {SB, 2'b00}; // set B, line 0

  // Collision matrix patterns: A line0 old = 0101, B line0 old = 1010.
  // Matrix bit1 = 0 -> incoming din=1; bit1 = 1 -> incoming din=0.
  localparam [3:0] PA = 4'b0101;
  localparam [3:0] PB = 4'b1010;

  reg [6:0] rd_adr1, rd_adr2;
  reg       rd_adr1_sel;
  reg       rd_en;
  reg [6:2] wr_adr;
  reg       wr_en;
  reg [15:0] bit_wen;
  reg       din;
  reg       rclk, se, si, reset_l, sehold, rst_tri_en;
  wire [3:0] dout;
  wire      so;

  integer cycle;
  integer k;
  integer coll_observed;
  reg [4:0] mi;
  integer w, o, n;
  reg [3:0] pat;

  bw_r_rf16x32 dut (
    .dout(dout), .so(so),
    .rclk(rclk), .se(se), .si(si), .reset_l(reset_l), .sehold(sehold),
    .rst_tri_en(rst_tri_en),
    .rd_adr1(rd_adr1), .rd_adr2(rd_adr2), .rd_adr1_sel(rd_adr1_sel),
    .rd_en(rd_en), .wr_adr(wr_adr), .wr_en(wr_en), .bit_wen(bit_wen),
    .din(din),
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
    input [8*28-1:0] tag;
    input [31:0]     extra;
    begin
      $display("@%0d %0s dout=%b extra=%h", cycle, tag, dout, extra);
    end
  endtask

  // Force one line's four way bits to pattern: clear then set selected ways.
  task set_line;
    input [4:0] setv;
    input [1:0] line;
    input [3:0] pattern;
    reg [15:0] line_mask;
    begin
      line_mask = (16'h000F << (line * 4));
      wr_adr = setv; wr_en = 1'b1; rd_en = 1'b0;
      din = 1'b0; bit_wen = line_mask; tick;
      din = 1'b1; bit_wen = (pattern << (line * 4)) & line_mask; tick;
      wr_en = 1'b0;
    end
  endtask

  task read_line;
    input [6:0] raddr;
    input [8*28-1:0] tag;
    begin
      rd_en = 1'b1; rd_adr1 = raddr; rd_adr2 = raddr; rd_adr1_sel = 1'b1;
      wr_en = 1'b0; tick;
      show(tag, 0);
    end
  endtask

  // idx[4] = read set B vs A; idx[3] = write set B vs A; idx[2] = wr_en on;
  // idx[1] = din 0 vs 1; idx[0] = rd_en on.  Bit_wen = full line 0 mask.
  task collision_case;
    input [4:0] idx;
    reg [6:0] rda;
    reg [4:0] wra;
    reg       wen, rdn, di;
    begin
      set_line(SA, 2'b00, PA);
      set_line(SB, 2'b00, PB);
      // quiet cycle
      rd_en = 1'b0; wr_en = 1'b0; rd_adr1 = RA; rd_adr2 = RA;
      rd_adr1_sel = 1'b1; wr_adr = SA; din = 1'b0; bit_wen = 16'h000F;
      tick;
      // write cycle: A remains PA (write 1 to the PA=1 ways; zero ways stay 0)
      wr_adr = SA; wr_en = 1'b1; din = 1'b1; bit_wen = 16'h0005; tick;
      // collision/read cycle
      rda = idx[4] ? RB : RA;
      wra = idx[3] ? SB : SA;
      wen = idx[2];
      di  = idx[1] ? 1'b0 : 1'b1;
      rdn = idx[0];
      rd_adr1 = rda; rd_adr2 = rda; rd_adr1_sel = 1'b1;
      wr_adr = wra; wr_en = wen; din = di; bit_wen = 16'h000F;
      rd_en = rdn;
      tick;
      $display("@%0d M%02d dout=%b extra=%b", cycle, idx, dout, idx);
      if (idx[4] == 1'b0 && idx[3] == 1'b0 &&
          idx[2] == 1'b1 && idx[0] == 1'b1)
        coll_observed = coll_observed + 1;
    end
  endtask

  initial begin
    cycle = 0;
    coll_observed = 0;
    rd_adr1 = RA; rd_adr2 = RA; rd_adr1_sel = 1'b1;
    rd_en = 1'b0; wr_adr = SA; wr_en = 1'b0;
    bit_wen = 16'hFFFF; din = 1'b0; rst_tri_en = 1'b0;
    rclk = 1'b0; se = 1'b0; si = 1'b0; sehold = 1'b0; reset_l = 1'b1;
    tick;

    // ---- 1. Reset low clears dout, suppresses writes
    set_line(SA, 2'b00, PA);
    read_line(RA, "BASIC_RD_A_L0");
    set_line(SB, 2'b00, PB);
    read_line(RB, "BASIC_RD_B_L0");
    reset_l = 1'b0;
    rd_en = 1'b1; rd_adr1 = RA; rd_adr2 = RA; rd_adr1_sel = 1'b1;
    wr_en = 1'b1; wr_adr = SB; bit_wen = 16'h000F; din = 1'b0;
    tick;
    show("RST_LO_ACTIVE_DOUT0", 0);
    rd_en = 1'b1; rd_adr1 = RB; rd_adr2 = RB; wr_en = 1'b0; tick;
    show("RST_LO_RD_STILL0", 0);
    reset_l = 1'b1;
    wr_en = 1'b0; rd_en = 1'b1; rd_adr1 = RB; rd_adr2 = RB; tick;
    show("RST_REL_RD_B", 0);
    rd_adr1 = RA; rd_adr2 = RA; tick;
    show("RST_REL_RD_A", 0);

    // ---- 2. Collision matrix M00..M31
    for (k = 0; k < 32; k = k + 1) begin
      mi = k[4:0];
      collision_case(mi);
    end

    // ---- 3. Explicit truth table per way bit: old x new
    // Preload only the tested way=1 (others 0); enable only that way mask so
    // unselected bits read old 0.  Reads out the merged bit while write lands.
    for (w = 0; w < 4; w = w + 1) begin
      for (o = 0; o < 2; o = o + 1) begin
        for (n = 0; n < 2; n = n + 1) begin
          pat = (o != 0) ? (4'b0001 << w) : 4'b0000;
          set_line(SA, 2'b00, pat);
          wr_en = 1'b1; wr_adr = SA; din = (n != 0);
          bit_wen = 16'h0000 | (16'h0001 << w);
          rd_en = 1'b1; rd_adr1 = RA; rd_adr2 = RA; rd_adr1_sel = 1'b1;
          tick;
          $display("@%0d TRUTH w=%0d old=%0d new=%0d dout=%b",
                   cycle, w, o, n, dout);
          if (o == 0 && n == 1) coll_observed = coll_observed + 1;
          // read back array to prove write always succeeds
          wr_en = 1'b0; rd_en = 1'b1; tick;
          $display("@%0d TRUTH_ARRAY w=%0d old=%0d new=%0d dout=%b",
                   cycle, w, o, n, dout);
        end
      end
    end

    // ---- 4. Same-set vs different-set/different-line merge behavior
    // Same SET, read line1, write enables only line0 ways (bit_wen=000F).
    // Merge mask is indexed by read line slice [7:4]=0 -> no merge; read
    // returns line1 old 1100, write lands in line0.
    set_line(SA, 2'b00, 4'b0011);
    set_line(SA, 2'b01, 4'b1100);
    wr_en = 1'b1; wr_adr = SA; din = 1'b1; bit_wen = 16'h000F;
    rd_en = 1'b1; rd_adr1 = RA_L1; rd_adr2 = RA_L1; rd_adr1_sel = 1'b1;
    tick;
    show("SAMESET_DIFFLINE_RD_L1", 0);
    read_line(RA, "SAMESET_DIFFLINE_RD_L0");
    // Same SET, read line1, bit_wen also enables line1 ways -> read-line1
    // mask is active, so merge applies to line1 (old 0101, din=1 -> X1X1).
    set_line(SA, 2'b00, 4'b0000);
    set_line(SA, 2'b01, 4'b0101);
    wr_en = 1'b1; wr_adr = SA; din = 1'b1; bit_wen = 16'h00FF;
    rd_en = 1'b1; rd_adr1 = RA_L1; rd_adr2 = RA_L1; rd_adr1_sel = 1'b1;
    tick;
    show("SAMESET_DIFFLINE_MASKED_L1", 0);
    coll_observed = coll_observed + 1;
    read_line(RA_L1, "SAMESET_DIFFLINE_READBACK_L1");
    // Different SET: read A line0 old 0011, write B line0 full mask din=1.
    set_line(SA, 2'b00, 4'b0011);
    set_line(SB, 2'b00, 4'b1010);
    wr_en = 1'b1; wr_adr = SB; din = 1'b1; bit_wen = 16'h000F;
    rd_en = 1'b1; rd_adr1 = RA; rd_adr2 = RA; rd_adr1_sel = 1'b1;
    tick;
    show("DIFFSET_RD_A", 0);
    read_line(RB, "DIFFSET_READBACK_B");

    // ---- 5. rd_adr1_sel dual read address mux
    set_line(SA, 2'b00, 4'b0101);
    set_line(SB, 2'b00, 4'b1010);
    rd_en = 1'b1; wr_en = 1'b0;
    rd_adr1 = RA; rd_adr2 = RB; rd_adr1_sel = 1'b1;
    tick; show("SEL1_RD_ADR1_A", 0);
    rd_adr1_sel = 1'b0;
    tick; show("SEL0_RD_ADR2_B", 0);
    rd_adr1 = RB; rd_adr2 = RA; rd_adr1_sel = 1'b1;
    tick; show("SEL1_RD_ADR1_B", 0);
    rd_adr1_sel = 1'b0;
    tick; show("SEL0_RD_ADR2_A", 0);

    // ---- 6. bit_wen 4 lines x 4 ways structure
    // Clear set SA all 4 lines.
    set_line(SA, 2'b00, 4'b0000);
    set_line(SA, 2'b01, 4'b0000);
    set_line(SA, 2'b10, 4'b0000);
    set_line(SA, 2'b11, 4'b0000);
    // Write line0 way0 (bit0) and line3 way3 (bit15).
    wr_en = 1'b1; wr_adr = SA; din = 1'b1; bit_wen = 16'h8001;
    rd_en = 1'b0; tick;
    wr_en = 1'b0;
    read_line(RA, "WEN_LINE0_WAY0");
    read_line({SA, 2'b01}, "WEN_LINE1_NONE");
    read_line({SA, 2'b10}, "WEN_LINE2_NONE");
    read_line({SA, 2'b11}, "WEN_LINE3_WAY3");
    // bit_wen zero leaves array unchanged.
    wr_en = 1'b1; wr_adr = SA; din = 1'b0; bit_wen = 16'h0000; tick;
    wr_en = 1'b0;
    read_line({SA, 2'b11}, "WEN_ZERO_UNCHANGED");

    // ---- 7. no-read zeroing (NOT hold) and reset zeroing
    read_line(RA, "NO_READ_PRE");
    rd_en = 1'b0; wr_en = 1'b0; tick;
    show("NO_READ_DOUT0", 0);
    rd_en = 1'b1; rd_adr1 = RA; rd_adr2 = RA; rd_adr1_sel = 1'b1; tick;
    show("NO_READ_REREAD", 0);
    reset_l = 1'b0; tick;
    show("RESET_LOW_DOUT0", 0);
    reset_l = 1'b1; tick;
    show("RESET_REL_RD_AGAIN", 0);

    // ---- 8. rst_tri_en: write suppressed, read of old values (no merge X)
    set_line(SA, 2'b00, 4'b0000);
    rst_tri_en = 1'b1;
    wr_en = 1'b1; wr_adr = SA; din = 1'b1; bit_wen = 16'h000F;
    rd_en = 1'b1; rd_adr1 = RA; rd_adr2 = RA; rd_adr1_sel = 1'b1;
    tick;
    show("TRI_RD_AND_WR", 0);
    wr_en = 1'b0; tick;
    show("TRI_RD_STILL_OLD", 0);
    rst_tri_en = 1'b0; tick;
    show("TRI_REL_RD_OLD", 0);
    read_line(RA, "TRI_REL_ARRAY_UNCHANGED");

    // ---- 9. High-phase vbit_sa latch transparency / low-phase hold
    // Prepare array set SA line0 = 0000.  Collide read A + write A way0 0->1.
    set_line(SA, 2'b00, 4'b0000);
    rd_en = 1'b1; rd_adr1 = RA; rd_adr2 = RA; rd_adr1_sel = 1'b1;
    wr_en = 1'b1; wr_adr = SA; din = 1'b1; bit_wen = 16'h0001;
    rclk = 1'b0; #5; rclk = 1'b1; #1;
    show("LATCH_HIGH_POSEDGE_MERGE_X", 0); // high phase: xxx0 captured
    #4; rclk = 1'b0; cycle = cycle + 1; #1;
    show("LATCH_LOW_AFTER_NEGEDGE", 0);   // low phase: latch holds xxx0,
                                          // although array way0 now 1
    // Next posedge with write off, read A still active: latch transparent.
    wr_en = 1'b0;
    #5; rclk = 1'b1; #1;
    show("LATCH_HIGH_NEXT_POSEDGE", 0);   // now 0001
    #4; rclk = 1'b0; cycle = cycle + 1; #1;
    show("LATCH_LOW_NEXT_HOLD", 0);       // holds 0001

    // ---- 10. sehold holds captured inputs
    set_line(SA, 2'b00, 4'b0101);
    set_line(SB, 2'b00, 4'b1010);
    read_line(RA, "SEHOLD_PRE_A");
    sehold = 1'b1;
    rd_adr1 = RB; rd_adr2 = RB;
    tick;
    show("SEHOLD_RD_HOLD_A", 0);
    sehold = 1'b0;
    tick;
    show("SEHOLD_RD_REL_B", 0);
    sehold = 1'b1;
    wr_en = 1'b1; wr_adr = SB; din = 1'b0; bit_wen = 16'h000F;
    rd_en = 1'b0;
    tick; // inputs held: previous rd_en/index captured, write control held too
    sehold = 1'b0;
    wr_en = 1'b0; rd_en = 1'b1; rd_adr1 = RA; rd_adr2 = RA; rd_adr1_sel = 1'b1;
    tick;
    show("SEHOLD_POST_A", 0);

    // ---- 11. Idle after read zeroes dout
    rd_en = 1'b1; rd_adr1 = RA; rd_adr2 = RA; rd_adr1_sel = 1'b1; tick;
    show("IDLE_LAST_READ", 0);
    rd_en = 1'b0; tick;
    show("IDLE_1", 0);
    tick;
    show("IDLE_2", 0);

    $display("TB_DONE collisions_observed=%0d", coll_observed);
$finish(0);
  end

endmodule
