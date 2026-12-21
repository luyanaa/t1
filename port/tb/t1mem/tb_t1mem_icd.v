`timescale 1ns/1ps
// Golden behavior harness for bw_r_icd (unmodified RTL).
// Default (non-FPGA_SYN) active branch: icdata_ary[4095:0] x 34b, no POR init.
// Single shared 10-bit index (fcl_icd_index_sel_ifq_bf selects fdp/ifq index).
// Inputs rdreq_f/wrreq_f/index_f/wrway_f/worden_f capture on posedge clk under
// ~sehold; wrdata_f is a dffe_s_por0 (RTL_ANY_POR_INIT -> 0) fed by mux3ds
// (harness selects ifq_icd_wrdata_i2 via fill=1).
// Read block combinational into fetdata_f/topdata_f:
//   rdreq_f: wrreq_f ? BOTH 136b buses all-X (no address compare) : array read
//   no rdreq_f: BOTH buses 0 (zeroed, NOT held).
// SA latch transparent ONLY when ~clk (fetdata_sa/topdata_sa).
// Output regs fetdata_s1/topdata_s1 update EVERY posedge clk (not gated by
// sehold): one extra pipeline stage over the SA latch.
// Read fetches all 4 ways at word offset index_f; topdata fetches all 4 ways
// at top_index = {index_f[11:3],1'b1} (forces word-offset bit2=1).
// Write at negedge clk if wrreq_f & ~rst_tri_en, 4 words at wrway_f, with
// reversed packing: word0=wrdata[135:102], word1=[101:68], word2=[67:34],
// word3=[33:0].  reset_l is not used by the data array/control path (only
// async resets redundancy registers).  BIST/fuse ports are tied inactive here.
module tb_t1mem_icd;

  // 12-bit addresses; ports use [11:2].  line [11:4], word [3:2], way [1:0].
  localparam [11:0] A    = 12'h120; // line 0x12, word offset 00 (bit2=0)
  localparam [11:0] A_W1 = 12'h124; // line 0x12, word offset 01 (bit2=1)
  localparam [11:0] A_W2 = 12'h128; // line 0x12, word offset 10 (bit2=0)
  localparam [11:0] A_W3 = 12'h12C; // line 0x12, word offset 11 (bit2=1)
  localparam [11:0] B    = 12'h340; // line 0x34, word offset 00

  // 34-bit word values.  Word packing in 136b bus: {w0,w1,w2,w3}.
  localparam [135:0] D1 = {34'h012345678, 34'h023456789,
                           34'h03456789A, 34'h01456789B};
  localparam [135:0] D2 = {34'h021234567, 34'h032345678,
                           34'h043456789, 34'h02456789A};
  localparam [135:0] D3 = {34'h031122334, 34'h012233445,
                           34'h023344556, 34'h014455667};
  localparam [135:0] PB = {34'h032211445, 34'h023322556,
                           34'h014433667, 34'h024544778};
  localparam [135:0] PAT0 = {34'h001000001, 34'h001000002,
                             34'h001000003, 34'h001000004};
  localparam [135:0] PAT1 = {34'h002000001, 34'h002000002,
                             34'h002000003, 34'h002000004};
  localparam [135:0] PAT2 = {34'h003000001, 34'h003000002,
                             34'h003000003, 34'h003000004};
  localparam [135:0] PAT3 = {34'h033000001, 34'h033000002,
                             34'h033000003, 34'h033000004};

  reg [11:2] fdp_icd_index_bf, ifq_icd_index_bf;
  reg        fcl_icd_index_sel_ifq_bf;
  reg [1:0]  ifq_icd_wrway_bf;
  reg [3:0]  ifq_icd_worden_bf;
  reg [135:0] ifq_icd_wrdata_i2;
  reg        fcl_icd_rdreq_bf, fcl_icd_wrreq_bf;
  reg [7:0]  bist_ic_data;
  reg        rst_tri_en, reset_l;
  reg        ifq_icd_data_sel_old_i2, ifq_icd_data_sel_fill_i2,
             ifq_icd_data_sel_bist_i2;
  reg        fuse_icd_wren;
  reg [3:0]  fuse_icd_rid;
  reg [7:0]  fuse_icd_repair_value;
  reg [1:0]  fuse_icd_repair_en;
  reg        efc_spc_fuse_clk1;
  reg        rclk, se, si, sehold;
  wire [135:0] fetdata_s1, topdata_s1;
  wire [7:0]  icd_fuse_repair_value;
  wire [1:0]  icd_fuse_repair_en;
  wire        so;

  integer cycle;
  integer k;
  integer coll_observed;
  reg [4:0] mi;

  bw_r_icd dut (
    .icd_wsel_fetdata_s1(fetdata_s1),
    .icd_wsel_topdata_s1(topdata_s1),
    .icd_fuse_repair_value(icd_fuse_repair_value),
    .icd_fuse_repair_en(icd_fuse_repair_en),
    .so(so),
    .rclk(rclk), .se(se), .si(si), .reset_l(reset_l), .sehold(sehold),
    .fdp_icd_index_bf(fdp_icd_index_bf),
    .ifq_icd_index_bf(ifq_icd_index_bf),
    .fcl_icd_index_sel_ifq_bf(fcl_icd_index_sel_ifq_bf),
    .ifq_icd_wrway_bf(ifq_icd_wrway_bf),
    .ifq_icd_worden_bf(ifq_icd_worden_bf),
    .ifq_icd_wrdata_i2(ifq_icd_wrdata_i2),
    .fcl_icd_rdreq_bf(fcl_icd_rdreq_bf),
    .fcl_icd_wrreq_bf(fcl_icd_wrreq_bf),
    .bist_ic_data(bist_ic_data),
    .rst_tri_en(rst_tri_en),
    .ifq_icd_data_sel_old_i2(ifq_icd_data_sel_old_i2),
    .ifq_icd_data_sel_fill_i2(ifq_icd_data_sel_fill_i2),
    .ifq_icd_data_sel_bist_i2(ifq_icd_data_sel_bist_i2),
    .fuse_icd_wren(fuse_icd_wren),
    .fuse_icd_rid(fuse_icd_rid),
    .fuse_icd_repair_value(fuse_icd_repair_value),
    .fuse_icd_repair_en(fuse_icd_repair_en),
    .efc_spc_fuse_clk1(efc_spc_fuse_clk1)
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
    input [8*30-1:0] tag;
    input [31:0]     extra;
    begin
      $display("@%0d %0s fet=%h top=%h extra=%h",
               cycle, tag, fetdata_s1, topdata_s1, extra);
    end
  endtask

  task set_index_ifq;
    input [11:0] addr;
    begin
      fcl_icd_index_sel_ifq_bf = 1'b1;
      ifq_icd_index_bf = addr[11:2];
      fdp_icd_index_bf = 10'b0;
    end
  endtask

  task write_way;
    input [11:0] addr;
    input [1:0]  way;
    input [3:0]  worden;
    input [135:0] wdata;
    begin
      set_index_ifq(addr);
      ifq_icd_wrway_bf = way;
      ifq_icd_worden_bf = worden;
      ifq_icd_wrdata_i2 = wdata;
      ifq_icd_data_sel_old_i2 = 1'b0;
      ifq_icd_data_sel_fill_i2 = 1'b1;
      ifq_icd_data_sel_bist_i2 = 1'b0;
      fcl_icd_rdreq_bf = 1'b0;
      fcl_icd_wrreq_bf = 1'b1;
      tick;
      fcl_icd_wrreq_bf = 1'b0;
    end
  endtask

  task write_allways;
    input [11:0] addr;
    input [135:0] wdata;
    begin
      write_way(addr, 2'd0, 4'b1111, wdata);
      write_way(addr, 2'd1, 4'b1111, wdata);
      write_way(addr, 2'd2, 4'b1111, wdata);
      write_way(addr, 2'd3, 4'b1111, wdata);
    end
  endtask

  // Issue a read, then a quiet capture cycle so fetdata_s1 shows the result.
  task read_piped;
    input [11:0] addr;
    input [8*30-1:0] tag;
    begin
      set_index_ifq(addr);
      ifq_icd_worden_bf = 4'b0000;
      ifq_icd_wrdata_i2 = 136'b0;
      fcl_icd_rdreq_bf = 1'b1;
      fcl_icd_wrreq_bf = 1'b0;
      tick;
      fcl_icd_rdreq_bf = 1'b0;
      tick;
      show(tag, 0);
    end
  endtask

  // idx[4] = index B vs A (shared by read/write; bit3 aliases it since there
  // is one index port); idx[2] = wrreq; idx[1] = wrdata D3 vs D2; idx[0] = rdreq.
  task collision_case;
    input [4:0] idx;
    reg [11:0] ad;
    reg        wen, rdn;
    reg [135:0] wd;
    begin
      write_allways(A, D1);
      write_allways(B, PB);
      // quiet
      set_index_ifq(A); fcl_icd_rdreq_bf = 1'b0; fcl_icd_wrreq_bf = 1'b0;
      ifq_icd_worden_bf = 4'b0000; tick;
      // write cycle A=D2 (all ways)
      write_allways(A, D2);
      // collision/read cycle
      ad  = (idx[4] | idx[3]) ? B : A;
      wen = idx[2];
      wd  = idx[1] ? D3 : D2;
      rdn = idx[0];
      set_index_ifq(ad);
      ifq_icd_wrway_bf = 2'd0;
      ifq_icd_worden_bf = 4'b1111;
      ifq_icd_wrdata_i2 = wd;
      ifq_icd_data_sel_old_i2 = 1'b0;
      ifq_icd_data_sel_fill_i2 = 1'b1;
      ifq_icd_data_sel_bist_i2 = 1'b0;
      fcl_icd_rdreq_bf = rdn;
      fcl_icd_wrreq_bf = wen;
      tick;
      // quiet capture cycle: output register presents the R-cycle fetch
      fcl_icd_rdreq_bf = 1'b0;
      fcl_icd_wrreq_bf = 1'b0;
      ifq_icd_worden_bf = 4'b0000;
      tick;
      $display("@%0d M%02d fet=%h top=%h extra=%b",
               cycle, idx, fetdata_s1, topdata_s1, idx);
      if (idx[4] == 1'b0 && idx[3] == 1'b0 &&
          idx[2] == 1'b1 && idx[0] == 1'b1)
        coll_observed = coll_observed + 1;
    end
  endtask

  initial begin
    cycle = 0;
    coll_observed = 0;
    fdp_icd_index_bf = 10'b0; ifq_icd_index_bf = 10'b0;
    fcl_icd_index_sel_ifq_bf = 1'b1;
    ifq_icd_wrway_bf = 2'd0; ifq_icd_worden_bf = 4'b0;
    ifq_icd_wrdata_i2 = 136'b0;
    fcl_icd_rdreq_bf = 1'b0; fcl_icd_wrreq_bf = 1'b0;
    bist_ic_data = 8'b0; rst_tri_en = 1'b0; reset_l = 1'b1;
    ifq_icd_data_sel_old_i2 = 1'b0;
    ifq_icd_data_sel_fill_i2 = 1'b1;
    ifq_icd_data_sel_bist_i2 = 1'b0;
    // Fuse/BIST ports tied inactive.
    fuse_icd_wren = 1'b0; fuse_icd_rid = 4'b0;
    fuse_icd_repair_value = 8'b0; fuse_icd_repair_en = 2'b0;
    efc_spc_fuse_clk1 = 1'b0;
    rclk = 1'b0; se = 1'b0; si = 1'b0; sehold = 1'b0;
    tick;

    // ---- 1. Initialize line 0x12 all 4 ways x 4 words, and line 0x34 way0
    write_way(A, 2'd0, 4'b1111, PAT0);
    write_way(A, 2'd1, 4'b1111, PAT1);
    write_way(A, 2'd2, 4'b1111, PAT2);
    write_way(A, 2'd3, 4'b1111, PAT3);
    write_allways(B, PB);

    // ---- 2. Dual-bus address relationship and word/way layout
    read_piped(A,    "RD_A_W0_FET_W0_TOP_W1");
    read_piped(A_W1, "RD_A_W1_FET_W1_TOP_W1");
    read_piped(A_W2, "RD_A_W2_FET_W2_TOP_W3");
    read_piped(A_W3, "RD_A_W3_FET_W3_TOP_W3");
    read_piped(B,    "RD_B_W0");

    // ---- 3. index mux (fdp vs ifq)
    fcl_icd_index_sel_ifq_bf = 1'b0;
    fdp_icd_index_bf = B[11:2]; ifq_icd_index_bf = A[11:2];
    fcl_icd_rdreq_bf = 1'b1; fcl_icd_wrreq_bf = 1'b0;
    ifq_icd_worden_bf = 4'b0; tick;
    fcl_icd_rdreq_bf = 1'b0; tick;
    show("INDEX_SEL_FDP_B", 0);
    fcl_icd_index_sel_ifq_bf = 1'b1;
    fcl_icd_rdreq_bf = 1'b1; tick;
    fcl_icd_rdreq_bf = 1'b0; tick;
    show("INDEX_SEL_IFQ_A", 0);

    // ---- 4. Collision matrix M00..M31
    for (k = 0; k < 32; k = k + 1) begin
      mi = k[4:0];
      collision_case(mi);
    end

    // ---- 5. Output register timing / no-read zeroing
    // Settle an A read across two consecutive request cycles so output=A.
    set_index_ifq(A);
    ifq_icd_worden_bf = 4'b0; fcl_icd_wrreq_bf = 1'b0;
    fcl_icd_rdreq_bf = 1'b1;
    tick;
    tick; // output now A data, both SA and s1 = A
    show("PIPE_SETTLED_A", 0);
    // Change request to B; inspect phases manually.
    set_index_ifq(B);
    rclk = 1'b0; #5; rclk = 1'b1; #1;
    show("PIPE_HIGH_POSEDGE_STILL_A", 0); // s1 samples old sa
    #4; rclk = 1'b0; cycle = cycle + 1; #1;
    show("PIPE_LOW_NEGEDGE_SA_B_S1_A", 0); // sa=B, s1 still A
    #5; rclk = 1'b1; #1;
    show("PIPE_NEXT_POSEDGE_S1_B", 0); // s1 now B
    #4; rclk = 1'b0; cycle = cycle + 1; #1;
    // Deassert read: first tick s1 keeps old data, second tick zeroes.
    fcl_icd_rdreq_bf = 1'b0;
    tick;
    show("NO_READ_T1_HOLDS_DATA", 0);
    tick;
    show("NO_READ_T2_ZEROES", 0);
    tick;
    show("NO_READ_T3_ZEROES", 0);

    // ---- 6. Collision X pipeline + write still succeeds at negedge
    write_way(A, 2'd0, 4'b1111, D1);
    set_index_ifq(A);
    ifq_icd_worden_bf = 4'b0; fcl_icd_wrreq_bf = 1'b0;
    fcl_icd_rdreq_bf = 1'b1;
    tick; tick; // sa=A and s1=A
    show("COLL_PRE_READ_A", 0);
    set_index_ifq(A);
    ifq_icd_wrway_bf = 2'd0; ifq_icd_worden_bf = 4'b1111;
    ifq_icd_wrdata_i2 = D3;
    fcl_icd_rdreq_bf = 1'b1; fcl_icd_wrreq_bf = 1'b1;
    tick;
    show("COLL_T0_OUT_STILL_OLD", 0);
    coll_observed = coll_observed + 1;
    fcl_icd_rdreq_bf = 1'b0; fcl_icd_wrreq_bf = 1'b0;
    ifq_icd_worden_bf = 4'b0000;
    tick;
    show("COLL_T1_OUT_X", 0);
    read_piped(A, "COLL_WRITE_LANDED_WAY0_D3");

    // ---- 7. Per-word (worden) and per-way (wrway) write patterns
    write_allways(A, D1);
    // Write only word2 of way0 with D3.
    write_way(A, 2'd0, 4'b0100, D3);
    read_piped(A_W2, "WORDEN_W2_WAY0_ONLY");
    read_piped(A,    "WORDEN_W2_W1_WAY0_UNCHANGED");
    read_piped(A_W3, "WORDEN_W2_W3_WAY0_UNCHANGED");
    // Write only way2 full words with D3.
    write_way(A, 2'd2, 4'b1111, D3);
    read_piped(A, "WRWAY2_FULL_W0");
    read_piped(A_W2, "WRWAY2_WORD2_MASK_PERSISTS");
    // worden zero leaves array unchanged.
    write_way(A, 2'd1, 4'b0000, PB);
    read_piped(A_W1, "WORDEN_ZERO_UNCHANGED");

    // ---- 8. rst_tri_en: write suppressed, read ok, collision X still
    write_allways(A, D1);
    rst_tri_en = 1'b1;
    write_way(A, 2'd0, 4'b1111, D3);
    rst_tri_en = 1'b0;
    read_piped(A, "TRI_WR_SUPPRESSED");
    rst_tri_en = 1'b1;
    set_index_ifq(A);
    ifq_icd_worden_bf = 4'b1111; ifq_icd_wrdata_i2 = D3;
    fcl_icd_rdreq_bf = 1'b1; fcl_icd_wrreq_bf = 1'b1;
    tick;
    fcl_icd_rdreq_bf = 1'b0; fcl_icd_wrreq_bf = 1'b0;
    ifq_icd_worden_bf = 4'b0000;
    tick;
    show("TRI_COLL_READ_X", 0);
    coll_observed = coll_observed + 1;
    rst_tri_en = 1'b0;
    read_piped(A, "TRI_COLL_WRITE_SUPPRESSED");

    // ---- 9. reset_l is not used by data array/control path
    reset_l = 1'b0;
    read_piped(A, "RST_LO_READ_STILL_WORKS");
    write_way(A, 2'd1, 4'b1111, D3);
    read_piped(A, "RST_LO_WRITE_LANDS_WAY1");
    reset_l = 1'b1;

    // ---- 10. sehold holds controls; s1 still updates every posedge
    write_allways(A, D1);
    write_allways(B, PB);
    // Establish read A across two consecutive request cycles (sa=A, s1=A).
    set_index_ifq(A);
    ifq_icd_worden_bf = 4'b0; fcl_icd_wrreq_bf = 1'b0;
    fcl_icd_rdreq_bf = 1'b1;
    tick; tick;
    show("SEHOLD_PRE_A", 0);
    // One request tick for B: captures B at negedge (sa=B), s1 still A.
    set_index_ifq(B);
    tick;
    show("SEHOLD_CAPTURED_B_S1_A", 0);
    // Assert sehold and change live index to A: held index_f stays B, but s1
    // loads at EVERY posedge even during sehold -> output becomes B.
    set_index_ifq(A);
    sehold = 1'b1;
    tick;
    show("SEHOLD_S1_LOADS_HELD_B", 0);
    sehold = 1'b0;
    tick;
    show("SEHOLD_REL1_STILL_B", 0);
    tick;
    show("SEHOLD_REL2_A", 0);
    // sehold also holds wrdata_f/worden/wrreq
    fcl_icd_rdreq_bf = 1'b0;
    write_way(B, 2'd0, 4'b1111, D2);
    sehold = 1'b1;
    ifq_icd_wrdata_i2 = D3; fcl_icd_wrreq_bf = 1'b1; ifq_icd_worden_bf = 4'b1111;
    tick; tick;
    sehold = 1'b0; fcl_icd_wrreq_bf = 1'b0; ifq_icd_worden_bf = 4'b0;
    read_piped(B, "SEHOLD_WRITE_HELD_D2");

    $display("TB_DONE collisions_observed=%0d", coll_observed);
$finish(0);
  end

endmodule
