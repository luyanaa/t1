`timescale 1ns/1ps
// Golden behavior harness for bw_r_tlb (unmodified RTL, non-FPGA branch).
// 64-entry TLB: 59b tag RAM + 43b data RAM per entry, valid/locked/used
// vectors, CAM/demap compare, replacement encoder.  Inputs (cam key/pid/ctxt,
// wr/rd valids, index, demap controls) capture on posedge rclk (hold mux).
// Tag/data RAM writes, read data, valid-bit updates, CAM hit data read and
// multi-hit destruction happen on negedge rclk.  tlb_wr_tte_tag/data are live
// (flow-through) and sampled at the negedge write.  Read data is registered
// into tlb_rd_tte_tag/data on the next posedge; tag reads compose
// {tag[58:27], vld, locked, used, tag[23:0]}.  CAM multi/zero hit returns X
// data and multi-hit writes X into each hit entry's data RAM.  rst_tri_en_lat
// is sampled in an always @(clk) (changes only when clk changes).  arst_l
// clears valid vector asynchronously on both reset edges; rst_soft_l clears
// valid at negedge when rst_tri_en is low.  No POR init exists for this RTL.
module tb_t1mem_tlb;

  reg         tlb_cam_vld;
  reg [40:0]  tlb_cam_key;
  reg [2:0]   tlb_cam_pid;
  reg [40:0]  tlb_demap_key;
  reg         tlb_addr_mask_l;
  reg [12:0]  tlb_ctxt;
  reg         tlb_wr_vld;
  reg [58:0]  tlb_wr_tte_tag;
  reg [42:0]  tlb_wr_tte_data;
  reg         tlb_rd_tag_vld, tlb_rd_data_vld;
  reg [5:0]   tlb_rw_index;
  reg         tlb_rw_index_vld;
  reg         tlb_demap, tlb_demap_auto, tlb_demap_all;
  reg         hw_fill_vld;
  reg [47:13] hw_fill_va;
  reg [58:0]  hw_fill_tte_tag;
  reg [42:0]  hw_fill_tte_data;
  reg [29:0]  cache_ptag_w0, cache_ptag_w1, cache_ptag_w2, cache_ptag_w3;
  reg [3:0]   cache_set_vld;
  reg [12:10] tlb_bypass_va;
  reg         tlb_bypass;
  reg         se, si, hold;
  reg [7:0]   adj;
  reg         arst_l, rst_soft_l, rst_tri_en;
  reg         rclk;

  wire [58:0] tlb_rd_tte_tag;
  wire [42:0] tlb_rd_tte_data;
  wire [39:10] tlb_pgnum, tlb_pgnum_crit;
  wire        tlb_cam_hit;
  wire [3:0]  cache_way_hit;
  wire        cache_hit;
  wire        so;

  integer cycle;
  integer k;
  reg [40:0] K1_KA, K1_KB, K1_KC, K1_KD, K1_KE, K1_KF, K1_KG;
  reg [40:0] KX, KAG, KAR, KAV, KALL;
  reg [58:0] TA, TB, TC, TD, TE, TF, TG, T1, T2, T10, T20, T24, T25;
  reg [42:0] DA, DB, DC, DD, DE, DF, DG, D1, D2, D10, D20, DT, DT1;
  reg [42:0] DB2, D24, D25, TMPD;
  reg [29:0] EXP_V, EXP_P;

  // pid=3'b001 tags for early read/write/collision tests
  function [58:0] mktag1;
    input [19:0] v47;
    input [5:0]  v27;
    input [5:0]  v21;
    input [2:0]  v15;
    input [12:0] ct;
    input        vld, lck, usd;
    begin
      mktag1 = {3'b001, 1'b0, 1'b0, v47, v27, 1'b1, vld, lck, usd,
                v21, 1'b1, v15, 1'b1, ct};
    end
  endfunction

  function [40:0] mkk1;
    input [19:0] v47;
    input [5:0]  v27;
    input [5:0]  v21;
    input [2:0]  v15;
    input        gk, rb;
    begin
      mkk1 = {v47, 1'b1, v27, 1'b1, v21, 1'b1, v15, 1'b1, gk, rb};
    end
  endfunction

  // pid=3'b010 tags/keys for CAM/demap tests
  function [58:0] mktag2;
    input [19:0] v47;
    input [5:0]  v27;
    input [5:0]  v21;
    input [2:0]  v15;
    input [12:0] ct;
    input        vld, lck, usd;
    begin
      mktag2 = {3'b010, 1'b0, 1'b0, v47, v27, 1'b1, vld, lck, usd,
                v21, 1'b1, v15, 1'b1, ct};
    end
  endfunction

  function [40:0] mkk2;
    input [19:0] v47;
    input [5:0]  v27;
    input [5:0]  v21;
    input [2:0]  v15;
    input        gk, rb;
    begin
      mkk2 = {v47, 1'b1, v27, 1'b1, v21, 1'b1, v15, 1'b1, gk, rb};
    end
  endfunction

  bw_r_tlb dut (
    .tlb_rd_tte_tag(tlb_rd_tte_tag),
    .tlb_rd_tte_data(tlb_rd_tte_data),
    .tlb_pgnum(tlb_pgnum),
    .tlb_pgnum_crit(tlb_pgnum_crit),
    .tlb_cam_hit(tlb_cam_hit),
    .cache_way_hit(cache_way_hit),
    .cache_hit(cache_hit),
    .so(so),
    .tlb_cam_vld(tlb_cam_vld),
    .tlb_cam_key(tlb_cam_key),
    .tlb_cam_pid(tlb_cam_pid),
    .tlb_demap_key(tlb_demap_key),
    .tlb_addr_mask_l(tlb_addr_mask_l),
    .tlb_ctxt(tlb_ctxt),
    .tlb_wr_vld(tlb_wr_vld),
    .tlb_wr_tte_tag(tlb_wr_tte_tag),
    .tlb_wr_tte_data(tlb_wr_tte_data),
    .tlb_rd_tag_vld(tlb_rd_tag_vld),
    .tlb_rd_data_vld(tlb_rd_data_vld),
    .tlb_rw_index(tlb_rw_index),
    .tlb_rw_index_vld(tlb_rw_index_vld),
    .tlb_demap(tlb_demap),
    .tlb_demap_auto(tlb_demap_auto),
    .tlb_demap_all(tlb_demap_all),
    .hw_fill_vld(hw_fill_vld),
    .hw_fill_va(hw_fill_va),
    .hw_fill_tte_tag(hw_fill_tte_tag),
    .hw_fill_tte_data(hw_fill_tte_data),
    .cache_ptag_w0(cache_ptag_w0),
    .cache_ptag_w1(cache_ptag_w1),
    .cache_ptag_w2(cache_ptag_w2),
    .cache_ptag_w3(cache_ptag_w3),
    .cache_set_vld(cache_set_vld),
    .tlb_bypass_va(tlb_bypass_va),
    .tlb_bypass(tlb_bypass),
    .se(se), .si(si), .hold(hold), .adj(adj),
    .arst_l(arst_l), .rst_soft_l(rst_soft_l),
    .rclk(rclk), .rst_tri_en(rst_tri_en)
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
    input [8*36-1:0] tag;
    input [31:0]     extra;
    begin
      $display("@%0d %0s rdtag=%h rddata=%h hit=%b pgn=%h pgnc=%h chit=%b way=%h extra=%h",
               cycle, tag, tlb_rd_tte_tag, tlb_rd_tte_data, tlb_cam_hit,
               tlb_pgnum, tlb_pgnum_crit, cache_hit, cache_way_hit, extra);
    end
  endtask

  task clr_req;
    begin
      tlb_cam_vld = 0;
      tlb_wr_vld = 0;
      tlb_rd_tag_vld = 0;
      tlb_rd_data_vld = 0;
      tlb_rw_index = 0;
      tlb_rw_index_vld = 0;
      tlb_demap = 0;
      tlb_demap_auto = 0;
      tlb_demap_all = 0;
      hw_fill_vld = 0;
      hw_fill_va = 0;
      hw_fill_tte_tag = 0;
      hw_fill_tte_data = 0;
    end
  endtask

  task idx_write;
    input [5:0]  idx;
    input [58:0] tg;
    input [42:0] dt;
    begin
      clr_req;
      tlb_wr_vld = 1;
      tlb_rw_index_vld = 1;
      tlb_rw_index = idx;
      tlb_wr_tte_tag = tg;
      tlb_wr_tte_data = dt;
      tick;
      clr_req;
    end
  endtask

  task rd_idx_show;
    input [8*36-1:0] tag;
    input [5:0]      idx;
    input            rt;
    input            rd;
    input [31:0]     extra;
    begin
      clr_req;
      tlb_rd_tag_vld = rt;
      tlb_rd_data_vld = rd;
      tlb_rw_index = idx;
      tick;
      tick;
      show(tag, extra);
      clr_req;
    end
  endtask

  task cam_setup;
    input [40:0] key;
    input [2:0]  pid;
    input [12:0] ct;
    input        mask;
    begin
      clr_req;
      tlb_cam_vld = 1;
      tlb_cam_key = key;
      tlb_cam_pid = pid;
      tlb_ctxt = ct;
      tlb_addr_mask_l = mask;
    end
  endtask

  initial begin
    cycle = 0;
    rclk = 0;
    tlb_cam_vld = 0;
    tlb_cam_key = 0;
    tlb_cam_pid = 0;
    tlb_demap_key = 0;
    tlb_addr_mask_l = 1;
    tlb_ctxt = 0;
    tlb_wr_vld = 0;
    tlb_wr_tte_tag = 0;
    tlb_wr_tte_data = 0;
    tlb_rd_tag_vld = 0;
    tlb_rd_data_vld = 0;
    tlb_rw_index = 0;
    tlb_rw_index_vld = 0;
    tlb_demap = 0;
    tlb_demap_auto = 0;
    tlb_demap_all = 0;
    hw_fill_vld = 0;
    hw_fill_va = 0;
    hw_fill_tte_tag = 0;
    hw_fill_tte_data = 0;
    cache_ptag_w0 = 0; cache_ptag_w1 = 0;
    cache_ptag_w2 = 0; cache_ptag_w3 = 0;
    cache_set_vld = 0;
    tlb_bypass_va = 0;
    tlb_bypass = 0;
    se = 0; si = 0; hold = 0; adj = 0;
    arst_l = 1; rst_soft_l = 1; rst_tri_en = 0;

    // Early tags (pid=001)
    T1 = mktag1(20'h12345, 6'h15, 6'h2A, 3'h5, 13'h0ABC, 1'b1, 1'b0, 1'b1);
    T2 = mktag1(20'h12346, 6'h16, 6'h2B, 3'h6, 13'h0ABD, 1'b1, 1'b1, 1'b0);
    K1_KA = mkk1(20'h12345, 6'h15, 6'h2A, 3'h5, 1'b0, 1'b0);
    K1_KB = mkk1(20'h12346, 6'h16, 6'h2B, 3'h6, 1'b0, 1'b0);

    // CAM-section tags (pid=010)
    TA = mktag2(20'h45678, 6'h11, 6'h22, 3'h3, 13'h1111, 1'b1, 1'b0, 1'b0);
    TB = mktag2(20'h45679, 6'h12, 6'h23, 3'h4, 13'h1112, 1'b1, 1'b0, 1'b0);
    TC = mktag2(20'h4567A, 6'h13, 6'h24, 3'h5, 13'h1113, 1'b1, 1'b0, 1'b0);
    TD = mktag2(20'h4567B, 6'h14, 6'h25, 3'h6, 13'h1114, 1'b1, 1'b0, 1'b0);
    TE = mktag2(20'h4567C, 6'h15, 6'h26, 3'h7, 13'h1115, 1'b1, 1'b0, 1'b0);
    TF = mktag2(20'h4567D, 6'h16, 6'h27, 3'h1, 13'h1116, 1'b1, 1'b1, 1'b0);
    TG = mktag2(20'h4567E, 6'h17, 6'h28, 3'h2, 13'h1117, 1'b1, 1'b0, 1'b0);
    K1_KB = mkk2(20'h45679, 6'h12, 6'h23, 3'h4, 1'b0, 1'b0);
    K1_KC = mkk2(20'h4567A, 6'h13, 6'h24, 3'h5, 1'b0, 1'b0);
    K1_KD = mkk2(20'h4567B, 6'h14, 6'h25, 3'h6, 1'b0, 1'b0);
    K1_KE = mkk2(20'h4567C, 6'h15, 6'h26, 3'h7, 1'b0, 1'b0);
    K1_KF = mkk2(20'h4567D, 6'h16, 6'h27, 3'h1, 1'b0, 1'b0);
    K1_KG = mkk2(20'h4567E, 6'h17, 6'h28, 3'h2, 1'b0, 1'b0);
    K1_KA = mkk2(20'h45678, 6'h11, 6'h22, 3'h3, 1'b0, 1'b0);
    K1_KB = mkk2(20'h45679, 6'h12, 6'h23, 3'h4, 1'b0, 1'b0);
    KX = mkk2(20'h99999, 6'h3F, 6'h3F, 3'h7, 1'b0, 1'b0);

    DA = 43'h11111111111;
    DB = 43'h22222222222;
    DC = 43'h33333333333;
    DD = 43'h44444444444;
    DE = 43'h55555555555;
    DF = 43'h66666666666;
    DG = 43'h77777777777;
    DB2 = 43'h2B2B2B2B2B2;
    D1 = 43'h123456789AB;
    D2 = 43'h23456789ABC;
    D10 = 43'h0A0A0A0A0A0;
    D20 = 43'h1C1C1C1C1C1;
    T10 = mktag2(20'h55678, 6'h21, 6'h32, 3'h3, 13'h2222, 1'b1, 1'b0, 1'b0);
    T20 = mktag2(20'h65678, 6'h31, 6'h42, 3'h3, 13'h3333, 1'b1, 1'b0, 1'b0);

    TMPD = 43'b0;
    TMPD[41:30] = 12'hABC;
    TMPD[29:24] = 6'h2A;
    TMPD[22:17] = 6'h15;
    TMPD[15:13] = 3'h2;  // PA_15_13=2, differs from key va15=3
    DT = TMPD;
    DT1 = TMPD;
    DT1[12] = 1'b1;      // SEL_15_13=1

    #1;
    show("INIT_RAW", 0);

    // Clear valid vector via async reset (both arst_l edges trigger block).
    arst_l = 0; #1; arst_l = 1; #1;

    // Settle posedge-captured pipeline regs (no POR init in this wrapper).
    clr_req; tick; tick; tick;
    show("INIT_SETTLED", 0);

    // ---- 1. Basic indexed write, write-through output, read
    idx_write(6'd3, T1, D1);
    tick;
    show("WR3_WRITETHRU_OUT", 0);
    rd_idx_show("RD3_IDX_BOTH", 6'd3, 1, 1, 0);

    idx_write(6'd4, T2, D2);
    tick;
    show("WR4_WRITETHRU_OUT", 0);
    rd_idx_show("RD3_TAG_ONLY_DATA_HOLDS_WR4", 6'd3, 1, 0, 0);
    rd_idx_show("RD3_DATA_ONLY_TAG_HOLDS", 6'd3, 0, 1, 0);
    rd_idx_show("RD4_BOTH", 6'd4, 1, 1, 0);

    // Idle holds last read output (no zeroing)
    clr_req; tick;
    show("IDLE_HOLD_1", 0);
    tick;
    show("IDLE_HOLD_2", 0);

    // ---- 2. Read pipeline timing: negedge rd_tte, next posedge output
    clr_req;
    tlb_rd_tag_vld = 1; tlb_rd_data_vld = 1; tlb_rw_index = 6'd3;
    #5 rclk = 1'b1; #1;
    show("RD_LAT_HI_AFTER_CAPTURE_OUT_PREV", 0);
    $display("@%0d RD_LAT_HI_INT rd_tte_tag=%h rd_tte_data=%h",
             cycle, dut.core.rd_tte_tag, dut.core.rd_tte_data);
    #4 rclk = 1'b0; cycle = cycle + 1; #1;
    show("RD_LAT_LO_AFTER_NEGEDGE_OUT_PREV", 0);
    $display("@%0d RD_LAT_LO_INT rd_tte_tag=%h rd_tte_data=%h",
             cycle, dut.core.rd_tte_tag, dut.core.rd_tte_data);
    tick;
    show("RD_LAT_T2_OUT_T1D1", 0);

    // ---- 3. hold holds captured read request (index/valids)
    hold = 0;
    clr_req; tlb_rd_tag_vld = 1; tlb_rd_data_vld = 1; tlb_rw_index = 6'd3;
    tick;                        // capture idx3, negedge rd_tte=T1/D1
    hold = 1; tlb_rw_index = 6'd4; // live index changes to 4, held keeps 3
    tick;
    show("HOLD_KEEPS_IDX3", 0);
    tick;
    show("HOLD_STILL_IDX3", 0);
    hold = 0;                    // live index still 4
    tick;
    tick;
    show("HOLD_REL_IDX4_T2D2", 0);
    clr_req;

    // ---- 4. Write data/index sampling: data live at negedge, index captured
    idx_write(6'd22, T1, D1);
    tick; clr_req; tick;
    clr_req;
    tlb_wr_vld = 1; tlb_rw_index_vld = 1; tlb_rw_index = 6'd22;
    tlb_wr_tte_tag = T2; tlb_wr_tte_data = D2;
    #5 rclk = 1'b1; #1;
    $display("@%0d WR_LIVE_HI_ARR22 tag=%h data=%h",
             cycle, dut.core.tte_tag_ram[22], dut.core.tte_data_ram[22]);
    tlb_wr_tte_tag = T10;      // live tag changed before negedge
    tlb_wr_tte_data = D20;     // live data changed before negedge
    tlb_rw_index = 6'd23;      // live index change (captured index 22)
    #4 rclk = 1'b0; cycle = cycle + 1; #1;
    $display("@%0d WR_LIVE_LO_ARR22 tag=%h data=%h",
             cycle, dut.core.tte_tag_ram[22], dut.core.tte_data_ram[22]);
    clr_req;
    rd_idx_show("WR_LIVE_READBACK_22_T10D20", 6'd22, 1, 1, 0);

    // ---- 5. Same-index read+write collision
    idx_write(6'd6, T1, D1);
    tick; clr_req; tick;
    rd_idx_show("COLL6_PRE", 6'd6, 1, 1, 0);
    clr_req;
    tlb_wr_vld = 1; tlb_rw_index_vld = 1; tlb_rw_index = 6'd6;
    tlb_wr_tte_tag = T2; tlb_wr_tte_data = D2;
    tlb_rd_tag_vld = 1; tlb_rd_data_vld = 1;
    tick;
    $display("@%0d COLL6_AFTER_NEG arr_tag=%h arr_data=%h rd_tte_tag=%h rd_tte_data=%h vld=%b lck=%b usd=%b",
             cycle, dut.core.tte_tag_ram[6], dut.core.tte_data_ram[6],
             dut.core.rd_tte_tag, dut.core.rd_tte_data,
             dut.core.tlb_entry_vld[6], dut.core.tlb_entry_locked[6], dut.core.tlb_entry_used[6]);
    clr_req;
    tick;
    show("COLL6_RD_OUT_OLD_TAG_L_U_MIX", 0);
    rd_idx_show("COLL6_READBACK_NEW_T2D2", 6'd6, 1, 1, 0);

    // ---- 6. rst_tri_en collision: both write and read loops gated by rw_disable
    idx_write(6'd7, T1, D1);
    tick; clr_req; tick;
    rd_idx_show("TRI_COLL7_PRE", 6'd7, 1, 1, 0);
    clr_req; rst_tri_en = 1;
    tlb_wr_vld = 1; tlb_rw_index_vld = 1; tlb_rw_index = 6'd7;
    tlb_wr_tte_tag = T2; tlb_wr_tte_data = D2;
    tlb_rd_tag_vld = 1; tlb_rd_data_vld = 1;
    tick;
    show("TRI_COLL7_T1_OUT_HOLD", 0);
    $display("@%0d TRI_COLL7_ARR arr_tag=%h arr_data=%h rd_tte_tag=%h rd_tte_data=%h vld7=%b",
             cycle, dut.core.tte_tag_ram[7], dut.core.tte_data_ram[7],
             dut.core.rd_tte_tag, dut.core.rd_tte_data, dut.core.tlb_entry_vld[7]);
    tick;
    show("TRI_COLL7_T2_OUT_HOLD", 0);
    clr_req; rst_tri_en = 0;
    tick;
    rd_idx_show("TRI_COLL7_READBACK_OLD_T1D1", 6'd7, 1, 1, 0);

    // ---- 7. CAM section: reset valid vector, install fresh entries
    rst_soft_l = 0; tick; rst_soft_l = 1; tick;
    clr_req; tick;
    idx_write(6'd0, TA, DA);
    idx_write(6'd1, TB, DB);
    idx_write(6'd2, TC, DC);
    idx_write(6'd4, TD, DD);
    tick; clr_req; tick;

    // Unique CAM hit TA -> entry0
    cam_setup(K1_KA, 3'b010, 13'h1111, 1'b1);
    tick;
    show("CAM_TA_HIT_CYCLE", 0);
    $display("@%0d CAM_TA_HITMASK=%h used0=%b", cycle, dut.core.cam_hit, dut.core.tlb_entry_used[0]);
    tick;
    show("CAM_TA_DATA_DA", 0);
    // Read tag entry0: tag composed with used=1 set by CAM hit
    clr_req;
    rd_idx_show("CAM_TA_TAG_USED1", 6'd0, 1, 0, 0);
    $display("@%0d CAM_TA_RAW_ARR_TAG=%h", cycle, dut.core.tte_tag_ram[0]);

    // CAM field mismatch checks (hit combinational after capture tick)
    cam_setup(K1_KA, 3'b011, 13'h1111, 1'b1); tick;
    show("CAM_WRONG_PID_MISS", 0);
    cam_setup(K1_KA, 3'b010, 13'h1112, 1'b1); tick;
    show("CAM_WRONG_CTXT_GK0_MISS", 0);
    KAG = K1_KA; KAG[1] = 1'b1;
    cam_setup(KAG, 3'b010, 13'h1112, 1'b1); tick;
    show("CAM_GK1_IGNORE_CTXT_HIT", 0);
    KAR = K1_KA; KAR[0] = 1'b1;
    cam_setup(KAR, 3'b010, 13'h1111, 1'b1); tick;
    show("CAM_WRONG_REAL_BIT_MISS", 0);
    cam_setup(K1_KA, 3'b010, 13'h1111, 1'b0); tick;
    show("CAM_MASK0_UPPER_VA_MISS", 0);
    KAV = K1_KA; KAV[20] = 1'b0; KAV[40:21] = 20'h0ABCD;
    cam_setup(KAV, 3'b010, 13'h1111, 1'b1); tick;
    show("CAM_V4_0_IGNORES_VA47_HIT", 0);

    // CAM miss -> data X (zero hits is also non-unique branch)
    cam_setup(KX, 3'b010, 13'h1111, 1'b1);
    tick;
    show("CAM_MISS_HIT0", 0);
    tick;
    show("CAM_MISS_DATA_X", 0);

    // CAM hit + same-entry write: old data read wins, array data becomes new
    cam_setup(K1_KB, 3'b010, 13'h1112, 1'b1);
    tlb_wr_vld = 1; tlb_rw_index_vld = 1; tlb_rw_index = 6'd1;
    tlb_wr_tte_tag = TB; tlb_wr_tte_data = DB2;
    tick;
    show("CAM_WR_COLL_T1_HIT_OLD_DATA_OUT_PREV", 0);
    $display("@%0d CAM_WR_COLL_ARR1_data=%h rd_tte_data=%h",
             cycle, dut.core.tte_data_ram[1], dut.core.rd_tte_data);
    tick;
    show("CAM_WR_COLL_T2_OLD_DATA_DB", 0);
    clr_req;
    rd_idx_show("CAM_WR_COLL_READBACK_DATA_DB2", 6'd1, 0, 1, 0);
    cam_setup(K1_KB, 3'b010, 13'h1112, 1'b1);
    tick; tick;
    show("CAM_AFTER_WR_SEES_NEW_DB2", 0);

    // Multi-hit: duplicate TA in entry2 (data DC2)
    idx_write(6'd2, TA, DB2);
    tick; clr_req; tick;
    cam_setup(K1_KA, 3'b010, 13'h1111, 1'b1);
    tick;
    $display("@%0d CAM_MULTIHIT_HITMASK=%h", cycle, dut.core.cam_hit);
    show("CAM_MULTIHIT_CYCLE", 0);
    tick;
    show("CAM_MULTIHIT_DATA_X", 0);
    clr_req;
    rd_idx_show("CAM_MULTIHIT_ENTRY0_DATA_X", 6'd0, 0, 1, 0);
    rd_idx_show("CAM_MULTIHIT_ENTRY2_DATA_X", 6'd2, 0, 1, 0);
    rd_idx_show("CAM_MULTIHIT_ENTRY0_TAG_INTACT", 6'd0, 1, 0, 0);

    // ---- 8. Non-auto demap by page on entry5 (fresh TE)
    idx_write(6'd5, TE, DE);
    tick; clr_req; tick;
    clr_req;
    tlb_demap = 1; tlb_demap_auto = 0; tlb_demap_all = 0;
    tlb_demap_key = K1_KE; tlb_cam_pid = 3'b010;
    tlb_ctxt = 13'h1115; tlb_addr_mask_l = 1;
    #5 rclk = 1'b1; #1;
    $display("@%0d DEMAP_TE_HI hitmask=%h vld5=%b",
             cycle, dut.core.demap_hit, dut.core.tlb_entry_vld[5]);
    #4 rclk = 1'b0; cycle = cycle + 1; #1;
    $display("@%0d DEMAP_TE_LO hitmask=%h vld5=%b raw_tag5=%h",
             cycle, dut.core.demap_hit, dut.core.tlb_entry_vld[5], dut.core.tte_tag_ram[5]);
    clr_req;
    tick;
    rd_idx_show("DEMAP_TE_READ_TAG_V0", 6'd5, 1, 0, 0);
    rd_idx_show("DEMAP_OTHER_ENTRY1_VALID_KEPT", 6'd1, 1, 0, 0);

    // ---- 9. Auto demap: no wr_vld keeps valid; wr_vld clears hit entry
    idx_write(6'd4, TD, DD);
    tick; clr_req; tick;
    clr_req;
    tlb_demap = 1; tlb_demap_auto = 1; tlb_demap_all = 0;
    tlb_demap_key = K1_KD; tlb_cam_pid = 3'b010;
    tlb_ctxt = 13'h1114; tlb_addr_mask_l = 1;
    tlb_wr_vld = 0;
    tick;
    $display("@%0d AUTODEMAP_NOWR vld4=%b ademap4=%b raw_tag4=%h",
             cycle, dut.core.tlb_entry_vld[4], dut.core.ademap_hit[4], dut.core.tte_tag_ram[4]);
    clr_req; tick;
    rd_idx_show("AUTODEMAP_NO_WRVLD_VALID_KEPT", 6'd4, 1, 0, 0);

    clr_req;
    tlb_demap = 1; tlb_demap_auto = 1; tlb_demap_all = 0;
    tlb_demap_key = K1_KD; tlb_cam_pid = 3'b010;
    tlb_ctxt = 13'h1114; tlb_addr_mask_l = 1;
    tlb_wr_vld = 1; tlb_rw_index_vld = 1; tlb_rw_index = 6'd10;
    tlb_wr_tte_tag = T10; tlb_wr_tte_data = D10;
    tick;
    $display("@%0d AUTODEMAP_WR vld4=%b ademap4=%b vld10=%b raw_tag4=%h",
             cycle, dut.core.tlb_entry_vld[4], dut.core.ademap_hit[4],
             dut.core.tlb_entry_vld[10], dut.core.tte_tag_ram[4]);
    clr_req;
    tick;
    rd_idx_show("AUTODEMAP_WITH_WRVLD_VLD4_CLEARED", 6'd4, 1, 0, 0);
    rd_idx_show("AUTODEMAP_WITH_WRVLD_ENTRY10_WRITTEN", 6'd10, 1, 1, 0);

    // ---- 10. Demap-all: locked entry survives, unlocked cleared
    idx_write(6'd12, TF, DF);   // L=1
    idx_write(6'd13, TG, DG);   // L=0
    tick; clr_req; tick;
    KALL = 41'b0;
    KALL[1] = 1'b1;             // Gk=1 ignores ctxt; valid bits 0 mask VA
    clr_req;
    tlb_demap = 1; tlb_demap_auto = 0; tlb_demap_all = 1;
    tlb_demap_key = KALL; tlb_cam_pid = 3'b010;
    tlb_addr_mask_l = 1;
    #5 rclk = 1'b1; #1;
    $display("@%0d DEMAP_ALL_HI hitmask=%h vld12=%b vld13=%b vld1=%b vld5=%b",
             cycle, dut.core.demap_hit, dut.core.tlb_entry_vld[12],
             dut.core.tlb_entry_vld[13], dut.core.tlb_entry_vld[1],
             dut.core.tlb_entry_vld[5]);
    #4 rclk = 1'b0; cycle = cycle + 1; #1;
    $display("@%0d DEMAP_ALL_LO hitmask=%h vld12=%b vld13=%b vld1=%b vld5=%b",
             cycle, dut.core.demap_hit, dut.core.tlb_entry_vld[12],
             dut.core.tlb_entry_vld[13], dut.core.tlb_entry_vld[1],
             dut.core.tlb_entry_vld[5]);
    clr_req;
    tick;
    rd_idx_show("DEMAP_ALL_LOCKED12_VALID_KEPT", 6'd12, 1, 0, 0);
    rd_idx_show("DEMAP_ALL_UNLOCKED13_VALID0", 6'd13, 1, 0, 0);

    // ---- 11. rst_soft_l sync reset, blocked by rst_tri_en
    rst_soft_l = 0; rst_tri_en = 0;
    tick;
    $display("@%0d SOFT_RESET_TICK vld12=%b vld13=%b vld1=%b",
             cycle, dut.core.tlb_entry_vld[12], dut.core.tlb_entry_vld[13],
             dut.core.tlb_entry_vld[1]);
    clr_req; tick;
    rd_idx_show("SOFT_RESET_LOCKED12_VALID0", 6'd12, 1, 0, 0);
    rst_soft_l = 1; tick;
    // re-arm entry13 valid, then hold rst_soft_l low with rst_tri_en high
    idx_write(6'd13, TG, DG);
    tick; clr_req; tick;
    rst_soft_l = 0; rst_tri_en = 1;
    tick; tick;
    $display("@%0d SOFT_RESET_BLOCKED_TICK vld13=%b",
             cycle, dut.core.tlb_entry_vld[13]);
    rst_soft_l = 1; rst_tri_en = 0;
    tick; clr_req; tick;
    rd_idx_show("SOFT_RESET_BLOCKED_BY_TRI_VALID1", 6'd13, 1, 0, 0);

    // ---- 12. arst_l async valid clear and write suppression while low
    idx_write(6'd14, TF, DF);
    tick; clr_req; tick;
    arst_l = 0; #1;
    $display("@%0d ARST_LOW vld14=%b", cycle, dut.core.tlb_entry_vld[14]);
    clr_req; tlb_wr_vld = 1; tlb_rw_index_vld = 1; tlb_rw_index = 6'd14;
    tlb_wr_tte_tag = TG; tlb_wr_tte_data = DG;
    tick; clr_req;
    arst_l = 1; #1;
    $display("@%0d ARST_REL vld14=%b", cycle, dut.core.tlb_entry_vld[14]);
    tick;
    rd_idx_show("ARST_CLEARED_VALID14_OLD_TAG_DATA", 6'd14, 1, 1, 0);

    // ---- 13. rst_tri_en_lat sampled only on clk changes (always @(clk))
    idx_write(6'd1, TB, DB);
    tick; clr_req; tick;
    cam_setup(K1_KB, 3'b010, 13'h1112, 1'b1);
    tick;
    show("TRI_LAT_PRE_HIT1", 0);
    rst_tri_en = 1; #1;  // change between clocks; rst_tri_en_lat stale
    show("TRI_LAT_STALE_BEFORE_CLK_HIT1", 0);
    tick;
    show("TRI_LAT_AFTER_CLK_HIT0", 0);
    rst_tri_en = 0; #1;
    show("TRI_LAT_STALE_LOW_BEFORE_CLK_HIT0", 0);
    tick;
    show("TRI_LAT_RECOVER_HIT1", 0);
    clr_req; tick;

    // ---- 14. Replacement write path (rw_index_vld=0), used/locked
    rst_soft_l = 0; tick; rst_soft_l = 1; tick;
    clr_req; tick;
    // write entries 0..3 valid, used=1 (U=1) with fresh unique tags
    T20 = mktag2(20'h65678, 6'h31, 6'h42, 3'h3, 13'h3333, 1'b1, 1'b0, 1'b1);
    idx_write(6'd0, T20, D20);
    T24 = mktag2(20'h65679, 6'h32, 6'h43, 3'h4, 13'h3334, 1'b1, 1'b0, 1'b1);
    idx_write(6'd1, T24, D20);
    T25 = mktag2(20'h6567A, 6'h33, 6'h44, 3'h5, 13'h3335, 1'b1, 1'b0, 1'b1);
    idx_write(6'd2, T25, D20);
    idx_write(6'd3, mktag2(20'h6567B, 6'h34, 6'h45, 3'h6, 13'h3336, 1'b1, 1'b0, 1'b1), D20);
    tick; clr_req; tick; tick;
    $display("@%0d REPL_D2_BITS d2[4]=%b d2[5]=%b",
             cycle, dut.core.tlb_entry_replace_d2[4], dut.core.tlb_entry_replace_d2[5]);
    clr_req;
    tlb_wr_vld = 1; tlb_rw_index_vld = 0;
    tlb_wr_tte_tag = mktag2(20'h6567C, 6'h35, 6'h46, 3'h7, 13'h0737, 1'b1, 1'b0, 1'b1);
    tlb_wr_tte_data = D10;
    tick;
    clr_req;
    tick;
    rd_idx_show("REPL_WRITE_LANDED_ENTRY4", 6'd4, 1, 1, 0);
    tick; clr_req; tick; tick;
    $display("@%0d REPL_D2_BITS2 d2[5]=%b",
             cycle, dut.core.tlb_entry_replace_d2[5]);
    clr_req;
    tlb_wr_vld = 1; tlb_rw_index_vld = 0;
    tlb_wr_tte_tag = TB; tlb_wr_tte_data = DB;
    tick;
    clr_req;
    tick;
    rd_idx_show("REPL_WRITE_2_LANDED_ENTRY5", 6'd5, 1, 1, 0);

    // ---- 15. Bypass/physical pgnum and cache tag compare
    // bypass=1: vrtl pgnum = {key comp[26:0], bypass_va}
    clr_req; tick;
    tlb_bypass = 1;
    tlb_bypass_va = 3'b101;
    tlb_cam_key = K1_KA;
    tlb_demap = 0;
    EXP_V = {12'h678, 6'h11, 6'h22, 3'h3, 3'b101};
    tick;
    show("PGN_BYPASS_HI_CRIT", 0);
    $display("@%0d PGN_BYPASS_EXPECT=%h crit=%h", cycle, EXP_V, tlb_pgnum_crit);
    tick;
    show("PGN_BYPASS_T2_G", 0);

    // cache tag compare (non-FPGA branch has no cam-hit gating)
    cache_ptag_w1 = EXP_V;
    cache_set_vld = 4'b0010;
    tick;
    show("CACHE_WAY1_HIT", 0);
    cache_ptag_w1 = EXP_V ^ 30'h1;
    tick;
    show("CACHE_WAY1_MISMATCH_0", 0);
    cache_ptag_w1 = EXP_V;
    cache_set_vld = 4'b0000;
    tick;
    show("CACHE_SET_VLD0_MASKS", 0);
    cache_ptag_w0 = EXP_V;
    cache_ptag_w1 = EXP_V;
    cache_set_vld = 4'b0011;
    tick;
    show("CACHE_WAY0_WAY1_BOTH", 0);
    cache_set_vld = 4'b0000;

    // bypass=0: load TTE data DT into rd_tte_data via indexed data read
    clr_req; tick;
    idx_write(6'd20, T20, DT);
    tick; clr_req; tick;
    rd_idx_show("LOAD_RD_TTE_DATA_DT", 6'd20, 0, 1, 0);
    tlb_bypass = 0;
    tlb_bypass_va = 3'b101;
    tlb_cam_key = K1_KA;
    tlb_demap = 0;
    EXP_P = {12'hABC, 6'h2A, 6'h15, 3'h2, 3'b101};
    tick;
    show("PGN_PHYS_CRIT", 0);
    $display("@%0d PGN_PHYS_EXPECT=%h crit=%h", cycle, EXP_P, tlb_pgnum_crit);
    tick;
    show("PGN_PHYS_T2_G", 0);

    // selector bit12=1 -> pgnum_m[5:3] uses virtual va15_13=3
    idx_write(6'd20, T20, DT1);
    tick; clr_req; tick;
    rd_idx_show("LOAD_RD_TTE_DATA_DT1", 6'd20, 0, 1, 0);
    tick;
    show("PGN_PHYS_SEL12_CRIT", 0);
    $display("@%0d PGN_PHYS_SEL12_EXPECT=%h crit=%h",
             cycle, {12'hABC, 6'h2A, 6'h15, 3'h3, 3'b101}, tlb_pgnum_crit);

    $display("TB_DONE collisions_observed=4");
    $finish(0);
  end

endmodule
