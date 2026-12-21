`timescale 1ns/1ps
// Golden behavior harness for bw_r_dcd (unmodified RTL), active default branch.
// 4 ways x 128 sets x 144b (128b data + 16b parity, one parity per byte).
// Inputs capture on posedge clk under sehold.  One shared rw address (rd_addr_e
// or alt_addr_e via alt_mx_sel_e) drives a one-hot wordline rw_wdline generated
// while clk is high.  Read (temp_wXa_reg, nonblocking, all 4 ways) and write
// (blocking RMW, selected way) are separate always @(negedge clk) blocks.
// There is no separate read/write address port, so same-set read+write is the
// only possible simultaneous collision; the outcome is a scheduler race.
// way_mask: byte_wr_enable[k] covers data byte k (8 bits) and parity bit k.
// bit3 of the address selects upper (0) or lower (1) 64b+8par half.
// Output registers to WB on posedge; dcache_rdata_wb muxed by rsel_way_wb.
// Output zero when dcache_rvld_m=0.  rst_tri_en gates write only.
// arst_l and fuse ports are inert in this file.
module tb_t1mem_dcd;

  // Address is [10:3]: {set[6:0], half_select}.
  localparam [10:3] A    = {7'd3, 1'b0};
  localparam [10:3] A_LO = {7'd3, 1'b1};
  localparam [10:3] B    = {7'd7, 1'b0};
  localparam [10:3] B_LO = {7'd7, 1'b1};

  localparam [143:0] D1 = {128'h0f1e2d3c4b5a69788796a5b4c3d2e1f0, 16'hA1B2};
  localparam [143:0] D2 = {128'h1e2d3c4b5a69788796a5b4c3d2e1f00f, 16'hC3D4};
  localparam [143:0] D3 = {128'h2d3c4b5a69788796a5b4c3d2e1f00110, 16'hE5F6};
  localparam [143:0] PB = {128'h3c4b5a69788796a5b4c3d2e1f0011022, 16'h0718};
  localparam [63:0]  ALT = 64'hA5A5_5A5A_F0F0_0F0F;

  reg [10:3] dcache_rd_addr_e, dcache_alt_addr_e;
  reg        dcache_rvld_e, dcache_wvld_e;
  reg [143:0] dcache_wdata_e;
  reg [3:0]  dcache_wr_rway_e;
  reg [15:0] dcache_byte_wr_en_e;
  reg [3:0]  dcache_alt_rsel_way_e, dcache_rsel_way_wb;
  reg        dcache_alt_mx_sel_e;
  reg        si, se, sehold, rst_tri_en, arst_l, rclk;
  reg [63:0] dcache_alt_data_w0_m;
  reg        dcache_arry_data_sel_m;
  reg        efc_spc_fuse_clk1;
  reg        fuse_dcd_wren;
  reg [2:0]  fuse_dcd_rid;
  reg [7:0]  fuse_dcd_repair_value;
  reg [1:0]  fuse_dcd_repair_en;

  wire        so;
  wire [63:0] dcache_rdata_wb;
  wire [7:0]  dcache_rparity_wb;
  wire        dcache_rparity_err_wb;
  wire [7:0]  dcache_rdata_msb_w0_m, dcache_rdata_msb_w1_m,
              dcache_rdata_msb_w2_m, dcache_rdata_msb_w3_m;
  wire [7:0]  dcd_fuse_repair_value;
  wire [1:0]  dcd_fuse_repair_en;

  integer cycle;
  integer k;
  reg [3:0] wsel;

  bw_r_dcd dut (
    .so(so),
    .dcache_rdata_wb(dcache_rdata_wb),
    .dcache_rparity_wb(dcache_rparity_wb),
    .dcache_rparity_err_wb(dcache_rparity_err_wb),
    .dcache_rdata_msb_w0_m(dcache_rdata_msb_w0_m),
    .dcache_rdata_msb_w1_m(dcache_rdata_msb_w1_m),
    .dcache_rdata_msb_w2_m(dcache_rdata_msb_w2_m),
    .dcache_rdata_msb_w3_m(dcache_rdata_msb_w3_m),
    .dcd_fuse_repair_value(dcd_fuse_repair_value),
    .dcd_fuse_repair_en(dcd_fuse_repair_en),
    .dcache_rd_addr_e(dcache_rd_addr_e),
    .dcache_alt_addr_e(dcache_alt_addr_e),
    .dcache_rvld_e(dcache_rvld_e),
    .dcache_wvld_e(dcache_wvld_e),
    .dcache_wdata_e(dcache_wdata_e),
    .dcache_wr_rway_e(dcache_wr_rway_e),
    .dcache_byte_wr_en_e(dcache_byte_wr_en_e),
    .dcache_alt_rsel_way_e(dcache_alt_rsel_way_e),
    .dcache_rsel_way_wb(dcache_rsel_way_wb),
    .dcache_alt_mx_sel_e(dcache_alt_mx_sel_e),
    .si(si), .se(se), .sehold(sehold),
    .rst_tri_en(rst_tri_en), .arst_l(arst_l), .rclk(rclk),
    .dcache_alt_data_w0_m(dcache_alt_data_w0_m),
    .dcache_arry_data_sel_m(dcache_arry_data_sel_m),
    .efc_spc_fuse_clk1(efc_spc_fuse_clk1),
    .fuse_dcd_wren(fuse_dcd_wren),
    .fuse_dcd_rid(fuse_dcd_rid),
    .fuse_dcd_repair_value(fuse_dcd_repair_value),
    .fuse_dcd_repair_en(fuse_dcd_repair_en)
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
    input [8*32-1:0] tag;
    input [31:0]     extra;
    begin
      $display("@%0d %0s data=%h par=%h err=%b extra=%h",
               cycle, tag, dcache_rdata_wb, dcache_rparity_wb,
               dcache_rparity_err_wb, extra);
    end
  endtask

  task idle_inputs;
    begin
      dcache_rvld_e = 1'b0;
      dcache_wvld_e = 1'b0;
      dcache_alt_mx_sel_e = 1'b0;
    end
  endtask

  // One full write cycle (captured at posedge, RMW at following negedge).
  task do_write;
    input [10:3]  ad;
    input [143:0] wd;
    input [3:0]   way;
    input [15:0]  be;
    begin
      dcache_rd_addr_e = ad;
      dcache_rvld_e = 1'b0;
      dcache_wvld_e = 1'b1;
      dcache_wdata_e = wd;
      dcache_wr_rway_e = way;
      dcache_byte_wr_en_e = be;
      tick;
    end
  endtask

  // Issue a read (two ticks: capture+negedge read, then WB posedge).
  task do_read;
    input [10:3] ad;
    input [3:0]  way;
    begin
      dcache_rsel_way_wb = way;
      dcache_rd_addr_e = ad;
      dcache_rvld_e = 1'b1;
      dcache_wvld_e = 1'b0;
      dcache_alt_mx_sel_e = 1'b0;
      tick;
      dcache_rvld_e = 1'b0;
      dcache_wvld_e = 1'b0;
      tick;
    end
  endtask

  // Same-set read+write collision cycle, then quiet cycle to move result to WB.
  task do_collision;
    input [10:3]  ad;
    input [143:0] wd;
    input [3:0]   way;
    input [15:0]  be;
    begin
      dcache_rsel_way_wb = way;
      dcache_rd_addr_e = ad;
      dcache_rvld_e = 1'b1;
      dcache_wvld_e = 1'b1;
      dcache_wdata_e = wd;
      dcache_wr_rway_e = way; // way argument is both write way and read-out way
      dcache_byte_wr_en_e = be;
      dcache_alt_mx_sel_e = 1'b0;
      tick;
      dcache_rvld_e = 1'b0;
      dcache_wvld_e = 1'b0;
      tick;
    end
  endtask

  task do_collision_rw;
    input [10:3]  ad;
    input [143:0] wd;
    input [3:0]   wway;
    input [3:0]   rway;
    input [15:0]  be;
    begin
      dcache_rsel_way_wb = rway;
      dcache_rd_addr_e = ad;
      dcache_rvld_e = 1'b1;
      dcache_wvld_e = 1'b1;
      dcache_wdata_e = wd;
      dcache_wr_rway_e = wway;
      dcache_byte_wr_en_e = be;
      dcache_alt_mx_sel_e = 1'b0;
      tick;
      dcache_rvld_e = 1'b0;
      dcache_wvld_e = 1'b0;
      tick;
    end
  endtask

  initial begin
    cycle = 0;
    dcache_rd_addr_e = A; dcache_alt_addr_e = B;
    dcache_rvld_e = 1'b0; dcache_wvld_e = 1'b0;
    dcache_wdata_e = 144'b0; dcache_wr_rway_e = 4'b0001;
    dcache_byte_wr_en_e = 16'b0;
    dcache_alt_rsel_way_e = 4'b0001; dcache_rsel_way_wb = 4'b0001;
    dcache_alt_mx_sel_e = 1'b0;
    si = 1'b0; se = 1'b0; sehold = 1'b0;
    rst_tri_en = 1'b0; arst_l = 1'b1; rclk = 1'b0;
    dcache_alt_data_w0_m = 64'b0; dcache_arry_data_sel_m = 1'b1;
    efc_spc_fuse_clk1 = 1'b0; fuse_dcd_wren = 1'b0;
    fuse_dcd_rid = 3'b0; fuse_dcd_repair_value = 8'b0;
    fuse_dcd_repair_en = 2'b0;
    tick;

    // ---- 1. Basic write/read and column (bit3) selection
    do_write(A, D1, 4'b0001, 16'hFFFF);
    do_read(A, 4'b0001);
    show("BASIC_WAY0_A_HI", 0);          // bit3=0 -> bytes 15..8 (upper)
    do_read(A_LO, 4'b0001);
    show("BASIC_WAY0_A_LO", 0);          // bit3=1 -> bytes 7..0 (lower)

    // ---- 2. Way write selection and output way mux
    do_write(A, D2, 4'b0010, 16'hFFFF);
    do_write(A, D3, 4'b0100, 16'hFFFF);
    do_write(A, PB, 4'b1000, 16'hFFFF);
    do_read(A, 4'b0001); show("WAY0_AFTER_OTHERS", 0);
    // Capture once then switch live rsel_way_wb across all 4 ways (same cycle)
    do_read(A, 4'b0001);                 // capture A all ways into WB regs
    // (the quiet tick above has WB=D2.. depending on rsel; do one capture read)
    #1 dcache_rsel_way_wb = 4'b0001; #1 show("WAYMUX_W0", 0);
    dcache_rsel_way_wb = 4'b0010; #1 show("WAYMUX_W1", 0);
    dcache_rsel_way_wb = 4'b0100; #1 show("WAYMUX_W2", 0);
    dcache_rsel_way_wb = 4'b1000; #1 show("WAYMUX_W3", 0);
    dcache_rsel_way_wb = 4'b0011; #1 show("WAYMUX_MULTI_OR", 0);

    // ---- 3. Byte enables (16 bytes x (8 data + 1 parity))
    do_write(A, D1, 4'b0001, 16'hFFFF);
    do_write(A, D2, 4'b0001, 16'h0101);  // bytes 0 and 8 only
    do_read(A, 4'b0001);    show("BYTEMASK_0101_HI", 0);
    do_read(A_LO, 4'b0001); show("BYTEMASK_0101_LO", 0);
    do_write(A, D3, 4'b0001, 16'h8001);  // bytes 0 and 15 only
    do_read(A, 4'b0001);    show("BYTEMASK_8001_HI", 0);
    do_read(A_LO, 4'b0001); show("BYTEMASK_8001_LO", 0);
    do_write(A, PB, 4'b0001, 16'h0000);  // zero mask: unchanged
    do_read(A, 4'b0001);    show("BYTEMASK_ZERO_HI", 0);
    do_read(A_LO, 4'b0001); show("BYTEMASK_ZERO_LO", 0);
    do_write(A, D1, 4'b0001, 16'hFFFF);  // restore
    do_write(A, D2, 4'b0010, 16'hFFFF);  // way1
    do_write(A_LO, D3, 4'b0010, 16'h00FF); // same way1, lower bytes only
    do_read(A, 4'b0001);    show("MASK_INDEP_WAY0_HI", 0);
    do_read(A_LO, 4'b0001); show("MASK_INDEP_WAY0_LO", 0);
    do_read(A, 4'b0010);    show("MASK_INDEP_WAY1_HI", 0);
    do_read(A_LO, 4'b0010); show("MASK_INDEP_WAY1_LO", 0);

    // ---- 4. alt address mux and way0 alternate-data bypass mux
    do_write(A, D1, 4'b0001, 16'hFFFF);
    do_write(B, PB, 4'b0001, 16'hFFFF);
    dcache_alt_addr_e = B;
    dcache_alt_mx_sel_e = 1'b1;
    dcache_rvld_e = 1'b0; dcache_wvld_e = 1'b1;
    dcache_wdata_e = D2; dcache_wr_rway_e = 4'b0001;
    dcache_byte_wr_en_e = 16'hFFFF;
    tick; // writes B through alt addr
    dcache_wvld_e = 1'b0; dcache_alt_mx_sel_e = 1'b0;
    do_read(B, 4'b0001); show("ALT_WR_B_READ_B", 0);
    do_read(A, 4'b0001); show("ALT_WR_B_READ_A_UNCHG", 0);
    // alt read data path for way0: arry_data_sel_m=0 substitutes alt_data w0
    dcache_alt_data_w0_m = ALT;
    dcache_arry_data_sel_m = 1'b0;
    do_read(A, 4'b0001); show("ALT_DATA_SEL_W0", 0);
    dcache_arry_data_sel_m = 1'b1;
    do_read(A, 4'b0001); show("ALT_DATA_SEL_ARRAY", 0);

    // ---- 5. rst_tri_en gates write only; arst_l/fuse ports inert
    do_write(A, D1, 4'b0001, 16'hFFFF);
    rst_tri_en = 1'b1;
    do_write(A, D3, 4'b0001, 16'hFFFF);  // suppressed
    do_read(A, 4'b0001); show("TRI_WR_SUPPRESSED_RD", 0);
    rst_tri_en = 1'b0;
    do_read(A, 4'b0001); show("TRI_REL_RD_OLD", 0);
    // arst_l low and fuse toggles must not affect array
    arst_l = 1'b0;
    fuse_dcd_wren = 1'b1; fuse_dcd_rid = 3'b101;
    fuse_dcd_repair_value = 8'h5A; fuse_dcd_repair_en = 2'b11;
    efc_spc_fuse_clk1 = 1'b1;
    tick; tick;
    do_write(A, D2, 4'b0001, 16'hFFFF);
    do_read(A, 4'b0001); show("ARST_FUSE_WR_RD", 0);
    arst_l = 1'b1; fuse_dcd_wren = 1'b0; fuse_dcd_rid = 3'b0;
    fuse_dcd_repair_value = 8'b0; fuse_dcd_repair_en = 2'b0;
    efc_spc_fuse_clk1 = 1'b0;

    // ---- 6. Same-set read+write collision (Icarus scheduler outcome)
    do_write(A, D1, 4'b0001, 16'hFFFF);
    do_collision(A, D3, 4'b0001, 16'hFFFF);
    show("COLL_SAME_D1_WR_D3_HI", 0);
    do_read(A, 4'b0001); show("COLL_SAME_D1_WR_D3_READBACK", 0);
    // lower half column for collision
    do_write(A, D1, 4'b0001, 16'hFFFF);
    do_collision(A_LO, D3, 4'b0001, 16'hFFFF);
    show("COLL_SAME_LO_D1_WR_D3", 0);
    do_read(A_LO, 4'b0001); show("COLL_SAME_LO_READBACK", 0);
    // collision with same data
    do_write(A, D2, 4'b0001, 16'hFFFF);
    do_collision(A, D2, 4'b0001, 16'hFFFF);
    show("COLL_SAME_D2_WR_D2", 0);
    // collision with partial byte mask
    do_write(A, D1, 4'b0001, 16'hFFFF);
    do_collision(A_LO, D3, 4'b0001, 16'h0001);
    show("COLL_PARTIAL_BE0001_LO", 0);
    do_read(A_LO, 4'b0001); show("COLL_PARTIAL_READBACK_LO", 0);
    // collision writing a different way than the read-out way
    do_write(A, D1, 4'b0001, 16'hFFFF);
    do_write(A, D1, 4'b0010, 16'hFFFF);
    // write way1 while reading all ways; inspect way0 and way1
    do_collision_rw(A, D3, 4'b0010, 4'b0001, 16'hFFFF);
    show("COLL_WR_WAY1_RD_WAY0", 0);
    dcache_rsel_way_wb = 4'b0010; #1 show("COLL_WR_WAY1_RD_WAY1", 0);
    do_read(A, 4'b0001); show("COLL_WAY0_UNTOUCHED", 0);
    do_read(A, 4'b0010); show("COLL_WAY1_READBACK", 0);
    // collision with rst_tri_en=1: write suppressed, read old
    do_write(A, D1, 4'b0001, 16'hFFFF);
    rst_tri_en = 1'b1;
    do_collision(A, D3, 4'b0001, 16'hFFFF);
    show("COLL_TRI_READ_OLD_HI", 0);
    do_read(A, 4'b0001); show("COLL_TRI_READBACK_HI", 0);
    rst_tri_en = 1'b0;
    // second collision with tri low to confirm read unaffected
    do_write(A, D1, 4'b0001, 16'hFFFF);
    do_collision(A, D3, 4'b0001, 16'hFFFF);
    show("COLL_NORMAL_AGAIN_HI", 0);

    // ---- 7. Pipeline timing (negedge read capture, posedge WB stage) & idle zero
    do_write(A, D1, 4'b0001, 16'hFFFF);
    do_write(B, PB, 4'b0001, 16'hFFFF);
    dcache_rsel_way_wb = 4'b0001;
    dcache_rd_addr_e = A;
    dcache_rvld_e = 1'b1; dcache_wvld_e = 1'b0; dcache_alt_mx_sel_e = 1'b0;
    tick;                               // capture A, negedge read A
    tick;                               // WB becomes A (rvld stays high)
    show("PIPE_HOLD_A", 0);
    dcache_rd_addr_e = B;               // keep rvld high, request B
    tick;                               // WB still A (M captures B at negedge)
    show("PIPE_T0_WB_STILL_A", 0);
    dcache_rvld_e = 1'b0;
    tick;                               // WB becomes B; rvld_m drops
    show("PIPE_T1_WB_B", 0);
    tick;                               // WB becomes 0
    show("PIPE_T2_WB_ZERO_NO_RVLD", 0);
    tick;
    show("PIPE_T3_WB_ZERO_NO_RVLD", 0);

    // ---- 8. sehold holds input flops
    dcache_rd_addr_e = A; dcache_rvld_e = 1'b1; dcache_wvld_e = 1'b0;
    dcache_alt_mx_sel_e = 1'b0; dcache_rsel_way_wb = 4'b0001;
    tick; // captures rvld=1, addr=A, negedge reads A
    sehold = 1'b1;
    dcache_rd_addr_e = B; // live address changes, held flops keep A
    tick;
    dcache_rvld_e = 1'b0; // live rvld changes, held flop keeps 1
    tick;
    sehold = 1'b0;
    show("SEHOLD_HELD_A_IN_WB", 0);
    dcache_rvld_e = 1'b1; dcache_rd_addr_e = B;
    tick;
    dcache_rvld_e = 1'b0;
    tick;
    show("SEHOLD_REL_B_IN_WB", 0);

    // ---- 8b. Same-set collision phase parity: add one idle negedge to flip
    // the Icarus ordering of the two negedge always blocks (read vs write).
    do_write(A, D1, 4'b0001, 16'hFFFF);
    do_collision(A, D3, 4'b0001, 16'hFFFF);
    show("RACE_PHASE_1", 0);
    do_write(A, D1, 4'b0001, 16'hFFFF);
    // no idle tick here: do_write+collision is an odd negedge stride, so the
    // negedge block order flips relative to RACE_PHASE_1.
    do_collision(A, D3, 4'b0001, 16'hFFFF);
    show("RACE_PHASE_2", 0);

    // ---- 9. Different-set simultaneity is impossible: single shared address
    // (documented structurally by alternating read/write; read/write always
    // target the same set via the shared rw_wdline).
    do_write(A, D1, 4'b0001, 16'hFFFF);
    do_read(A, 4'b0001); show("SHARED_ADDR_RD_A", 0);
    do_read(B, 4'b0001); show("SHARED_ADDR_RD_B", 0);

    $display("TB_DONE collisions_observed=9");
    $finish(0);
  end

endmodule
