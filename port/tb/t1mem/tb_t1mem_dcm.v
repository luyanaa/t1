`timescale 1ns/1ps
// Golden behavior harness for bw_r_dcm (unmodified RTL).
// 4 directory panels (dcm_panel), grouped into 2 pairs (dcm_panel_pair): each
// panel is 64 entries x (30b addr + 1b parity + 1b valid), plus a 64-entry
// valid bit array maintained as a latch-style combinational always block.
// Inputs rd_en/wr_en/rw_addr/cam_en/inv_mask capture on posedge rclk (sehold
// holds); rst_warm is registered in the pair (rst_warm_d).  wr_data is NOT
// registered: CAM compare and the negedge write use the live wr_data bus.
// Read/write access happens on negedge rclk: read returns
// {addr_array,parity,valid_bit}; write is unconditional write-through so
// simultaneous read+write of the same entry returns the NEW write word.
// CAM compare uses live wr_data[32:3] and wr_data[2] (even entries require
// bit2=0, odd entries bit2=1), gated by cam_en_d and ~(rst_tri_en|
// rst_tri_en_d1), comparing against valid_bit.  inv_mask_d groups of 8 entries
// invalidate matching valid bits.  rst_l (per pair) and registered rst_warm
// (gated by ~rst_tri_en/d1) clear the valid latch only, not addr/parity.
// row_hit is the OR of all four panels' lkup_hit[31:0] (each bit ORs the
// even/odd entry pair).
module tb_t1mem_dcm;

  reg [3:0]  cam_en;
  reg [7:0]  inv_mask [0:3];
  reg        si_0, se_0, si_1, se_1;
  reg        sehold_0, sehold_1;
  reg        rclk;
  reg [3:0]  rd_en, wr_en;
  reg [5:0]  rw_addr [0:3];
  reg        rst_l_0, rst_l_1, rst_warm_0, rst_warm_1;
  reg        rst_tri_en_0, rst_tri_en_1;
  reg [32:0] wr_data [0:3];

  wire [31:0] row_hit;
  wire [31:0] rd_data0, rd_data1, rd_data2, rd_data3;
  wire so_0, so_1;

  integer cycle;
  integer p;
  reg [29:0] T0, T1, T2, T3, PA, PB, PC, PD;
  reg [32:0] wtmp;
  integer q;

  function [32:0] mkword;
    input [29:0] line;
    input        bit2;
    input        par;
    input        vld;
    begin
      mkword = {line, bit2, par, vld};
    end
  endfunction

  bw_r_dcm dut (
    .row_hit(row_hit),
    .rd_data0(rd_data0),
    .rd_data1(rd_data1),
    .rd_data2(rd_data2),
    .rd_data3(rd_data3),
    .so_0(so_0), .so_1(so_1),
    .cam_en(cam_en),
    .inv_mask0(inv_mask[0]),
    .inv_mask1(inv_mask[1]),
    .inv_mask2(inv_mask[2]),
    .inv_mask3(inv_mask[3]),
    .si_0(si_0), .se_0(se_0), .si_1(si_1), .se_1(se_1),
    .sehold_0(sehold_0), .sehold_1(sehold_1),
    .rclk(rclk),
    .rd_en(rd_en),
    .rw_addr0(rw_addr[0]), .rw_addr1(rw_addr[1]),
    .rw_addr2(rw_addr[2]), .rw_addr3(rw_addr[3]),
    .rst_l_0(rst_l_0), .rst_l_1(rst_l_1),
    .rst_warm_0(rst_warm_0), .rst_warm_1(rst_warm_1),
    .wr_en(wr_en),
    .rst_tri_en_0(rst_tri_en_0), .rst_tri_en_1(rst_tri_en_1),
    .wr_data0(wr_data[0]), .wr_data1(wr_data[1]),
    .wr_data2(wr_data[2]), .wr_data3(wr_data[3])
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
      $display("@%0d %0s hit=%h d0=%h d1=%h d2=%h d3=%h extra=%h",
               cycle, tag, row_hit, rd_data0, rd_data1, rd_data2, rd_data3,
               extra);
    end
  endtask

  task clear_ops;
    begin
      rd_en = 4'b0000;
      wr_en = 4'b0000;
      cam_en = 4'b0000;
    end
  endtask

  task do_write;
    input integer pp;
    input [5:0]   ad;
    input [32:0]  wd;
    begin
      clear_ops;
      wr_en[pp] = 1'b1;
      rw_addr[pp] = ad;
      wr_data[pp] = wd;
      tick;
    end
  endtask

  task do_read;
    input integer pp;
    input [5:0]   ad;
    begin
      clear_ops;
      rd_en[pp] = 1'b1;
      rw_addr[pp] = ad;
      tick;
    end
  endtask

  task do_rw;
    input integer pp;
    input [5:0]   ad;
    input [32:0]  wd;
    begin
      clear_ops;
      rd_en[pp] = 1'b1;
      wr_en[pp] = 1'b1;
      rw_addr[pp] = ad;
      wr_data[pp] = wd;
      tick;
    end
  endtask

  task do_cam;
    input integer pp;
    input [29:0]  line;
    input         bit2;
    input [7:0]   imask;
    input         en;
    begin
      clear_ops;
      cam_en[pp] = en;
      inv_mask[pp] = imask;
      wr_data[pp] = {line, bit2, 1'b0, 1'b0};
      tick;
    end
  endtask

  task clear_pair_reset;
    begin
      rst_l_0 = 1'b0; rst_l_1 = 1'b0;
      rst_warm_0 = 1'b0; rst_warm_1 = 1'b0;
      rst_tri_en_0 = 1'b0; rst_tri_en_1 = 1'b0;
    end
  endtask

  initial begin
    cycle = 0;
    T0 = 30'h00000123;
    T1 = 30'h00000456;
    T2 = 30'h00000789;
    T3 = 30'h00000ABC;
    PA = 30'h12345678;
    PB = 30'h23456789;
    PC = 30'h3456789A;
    PD = 30'h056789AB;
    cam_en = 4'b0;
    rd_en = 4'b0; wr_en = 4'b0;
    for (p = 0; p < 4; p = p + 1) begin
      inv_mask[p] = 8'b0;
      rw_addr[p] = 6'b0;
      wr_data[p] = 33'b0;
    end
    si_0 = 0; se_0 = 0; si_1 = 0; se_1 = 0;
    sehold_0 = 0; sehold_1 = 0;
    rclk = 1'b0;
    rst_l_0 = 1'b1; rst_l_1 = 1'b1;
    rst_warm_0 = 1'b0; rst_warm_1 = 1'b0;
    rst_tri_en_0 = 1'b0; rst_tri_en_1 = 1'b0;
    tick;

    // Clear all valid latches via rst_l (assert + clock to load valid_bit).
    clear_pair_reset;
    tick;
    tick;
    rst_l_0 = 1'b1; rst_l_1 = 1'b1;
    tick;

    // ---- 1. Basic per-panel write/read, layout, negedge access
    do_write(0, 6'd5, mkword(T0, 1'b0, 1'b1, 1'b1));
    do_read(0, 6'd5);
    show("BASIC_P0_WR_RD", 0);
    if (rd_data0 !== {T0, 1'b1, 1'b1}) $display("MISMATCH BASIC_P0");
    do_write(1, 6'd6, mkword(T1, 1'b1, 1'b0, 1'b1));
    do_read(1, 6'd6);
    show("BASIC_P1_WR_RD", 0);
    do_write(2, 6'd7, mkword(T2, 1'b0, 1'b1, 1'b0));
    do_read(2, 6'd7);
    show("BASIC_P2_VALID0", 0);
    do_write(3, 6'd8, mkword(T3, 1'b1, 1'b1, 1'b1));
    do_read(3, 6'd8);
    show("BASIC_P3_WR_RD", 0);

    // ---- 2. Write-through collision: simultaneous read+write same entry
    do_write(0, 6'd9, mkword(PA, 1'b0, 1'b0, 1'b1));
    do_read(0, 6'd9);
    show("WT_PRE_RD9_OLD", 0);
    do_rw(0, 6'd9, mkword(PB, 1'b1, 1'b1, 1'b0));
    show("WT_P0_NEW_NO_X", 0);
    do_read(0, 6'd9);
    show("WT_P0_READBACK_NEW", 0);
    // same for panel2
    do_write(2, 6'd10, mkword(PC, 1'b0, 1'b0, 1'b1));
    do_rw(2, 6'd10, mkword(PD, 1'b1, 1'b1, 1'b1));
    show("WT_P2_NEW_NO_X", 0);
    do_read(2, 6'd10);
    show("WT_P2_READBACK_NEW", 0);
    // write alone does not update rd_data; read alone updates rd_data

    // ---- 3. Negedge access / posedge capture / live wr_data quirk
    // 3a. Read address/control captured at posedge, array access at negedge;
    // change live address after posedge has no effect on current negedge read.
    clear_ops; rd_en = 4'b0001; rw_addr[0] = 6'd5;
    #5 rclk = 1'b1; #1;
    show("NEG_AFTER_POSEDGE_HOLDS_OLD", 0); // rd_data still previous
    rw_addr[0] = 6'd9; // live address changed after capture (held flop keeps 5)
    #4 rclk = 1'b0; cycle = cycle + 1; #1;
    show("NEG_NEGEDGE_USES_CAPTURED_ADDR5", 0);
    // 3b. wr_data is live at negedge (not captured): change between posedge/negedge
    clear_ops; wr_en = 4'b0001; rw_addr[0] = 6'd11;
    wr_data[0] = mkword(PC, 1'b0, 1'b1, 1'b0);
    #5 rclk = 1'b1; #1;
    wr_data[0] = mkword(PD, 1'b1, 1'b0, 1'b1);
    #4 rclk = 1'b0; cycle = cycle + 1; #1;
    clear_ops;
    do_read(0, 6'd11);
    show("NEG_WRDATA_LIVE_AT_NEGEDGE_PD", 0);

    // ---- 4. rst_tri_en gating per pair (panels 0/1 vs 2/3)
    do_write(0, 6'd12, mkword(PA, 1'b0, 1'b0, 1'b1));
    rst_tri_en_0 = 1'b1;
    do_write(0, 6'd12, mkword(PB, 1'b0, 1'b1, 1'b1)); // suppressed
    do_read(0, 6'd12);
    show("TRI_P0_RD_HOLDS_OLD_DATA", 0);
    // panel2 in other pair still works while rst_tri_en_0=1
    do_write(2, 6'd12, mkword(PC, 1'b0, 1'b1, 1'b1));
    do_read(2, 6'd12);
    show("TRI_P2_UNAFFECTED_BY_PAIR0", 0);
    // clear tri, read panel0 still old PA
    rst_tri_en_0 = 1'b0;
    do_read(0, 6'd12);
    show("TRI_P0_RELEASE_RD_OLD_PA", 0);

    // ---- 5. rst_l per pair clears valid only (addr/parity intact)
    do_write(0, 6'd13, mkword(T0, 1'b0, 1'b1, 1'b1));
    do_write(1, 6'd13, mkword(T1, 1'b0, 1'b1, 1'b1));
    do_read(0, 6'd13);
    show("RST_L_PRE_P0_VALID1", 0);
    rst_l_0 = 1'b0;
    tick; // posedge loads valid_bit=0, negedge captures read
    do_read(0, 6'd13);
    show("RST_L_P0_VALID0_ADDR_PAR_KEPT", 0);
    do_read(1, 6'd13);
    show("RST_L_P1_VALID0_ADDR_PAR_KEPT", 0);
    do_read(2, 6'd12);
    show("RST_L_P2_UNAFFECTED_VALID1", 0);
    do_read(3, 6'd8);
    show("RST_L_P3_UNAFFECTED_VALID1", 0);
    rst_l_0 = 1'b1;
    tick;
    do_read(0, 6'd13);
    show("RST_L_REL_P0_VALID_STAYS0", 0);
    // rst_l_1 affects panels 2/3 only
    do_write(0, 6'd6, mkword(PA, 1'b0, 1'b1, 1'b1));
    do_read(0, 6'd6);
    show("RST_L1_PRE_P0_VALID1", 0);
    rst_l_1 = 1'b0;
    tick;
    do_read(3, 6'd8);
    show("RST_L1_P3_VALID0_ADDR_PAR", 0);
    do_read(0, 6'd6);
    show("RST_L1_P0_UNAFFECTED_VALID1", 0);
    rst_l_1 = 1'b1;
    tick;

    // ---- 6. rst_warm per pair clears valid (registered in pair), blocked by tri
    do_write(0, 6'd14, mkword(T2, 1'b0, 1'b1, 1'b1));
    do_write(3, 6'd14, mkword(T3, 1'b0, 1'b1, 1'b1));
    do_read(0, 6'd14);
    show("WARM_PRE_P0_VALID1", 0);
    rst_warm_0 = 1'b1;
    tick; // pair captures rst_warm_d=1 (panel block clears valid)
    tick; // valid_bit loads 0
    do_read(0, 6'd14);
    show("WARM_P0_VALID0_ADDR_PAR", 0);
    do_read(3, 6'd14);
    show("WARM_P3_VALID_STILL1", 0);
    rst_warm_0 = 1'b0;
    tick;
    // warm + rst_tri_en does NOT clear valid
    do_write(0, 6'd15, mkword(T2, 1'b0, 1'b1, 1'b1));
    do_read(0, 6'd15);
    show("WARM_TRI_PRE_VALID1", 0);
    rst_tri_en_0 = 1'b1;
    rst_warm_0 = 1'b1;
    tick;
    tick;
    // drop warm first while tri still high, wait for rst_warm_d=0, then drop tri
    rst_warm_0 = 1'b0;
    tick;
    rst_tri_en_0 = 1'b0;
    do_read(0, 6'd15);
    show("WARM_BLOCKED_BY_TRI_VALID1", 0);
    // restore valid clear by warm now
    rst_warm_0 = 1'b1;
    tick;
    tick;
    do_read(0, 6'd15);
    show("WARM_NOW_CLEARS_VALID0", 0);
    rst_warm_0 = 1'b0;
    tick;

    // ---- 7. CAM hit / row_hit / valid-bit pairing
    // Reset all valid via rst_l to have a clean CAM setup.
    rst_l_0 = 1'b0; rst_l_1 = 1'b0;
    tick; tick;
    rst_l_0 = 1'b1; rst_l_1 = 1'b1;
    tick;
    // Panel0: entry0 even line T0 valid1; entry1 odd same line T0 valid1;
    // entry8 even line T1 valid1; entry9 odd T1 valid0; entry2 even T0 valid1.
    do_write(0, 6'd0, mkword(T0, 1'b0, 1'b1, 1'b1));
    do_write(0, 6'd1, mkword(T0, 1'b1, 1'b0, 1'b1));
    do_write(0, 6'd2, mkword(T0, 1'b0, 1'b0, 1'b1));
    do_write(0, 6'd8, mkword(T1, 1'b0, 1'b1, 1'b1));
    do_write(0, 6'd9, mkword(T1, 1'b1, 1'b1, 1'b0)); // valid=0
    tick; // ensure valid_bit loaded with latest valid writes
    // Lookup T0 bit2=0 hits entries 0 and 2 -> lkup_hit bits 0 and 1 (0x3)
    do_cam(0, T0, 1'b0, 8'h00, 1'b1);
    show("CAM_T0_SUBLINE0_HIT_BITS01", 0);
    // Lookup T0 bit2=1 hits entry1 -> lkup_hit bit0 (0x1)
    do_cam(0, T0, 1'b1, 8'h00, 1'b1);
    show("CAM_T0_SUBLINE1_HIT_BIT0", 0);
    // Lookup T2 (line not stored) -> miss
    do_cam(0, T2, 1'b0, 8'h00, 1'b1);
    show("CAM_T2_MISS", 0);
    // cam_en=0 -> no hit
    do_cam(0, T0, 1'b0, 8'h00, 1'b0);
    show("CAM_EN0_NO_HIT", 0);
    // T1 bit2=1 hits only entry9 which has valid=0 -> miss
    do_cam(0, T1, 1'b1, 8'h00, 1'b1);
    show("CAM_T1_SUBLINE1_VALID0_MISS", 0);
    // T1 bit2=0 hits entry8 valid1 -> bit1 (pair entry8/9 -> lkup_hit[4]=0x10)
    do_cam(0, T1, 1'b0, 8'h00, 1'b1);
    show("CAM_T1_SUBLINE0_HIT_BIT4", 0);
    // panel1 matching same line also contributes to row_hit OR
    do_write(1, 6'd0, mkword(T0, 1'b0, 1'b1, 1'b1));
    tick;
    do_cam(0, T0, 1'b0, 8'h00, 1'b1);
    show("CAM_P0_HIT", 0);
    // Now CAM lookup on panel1 only via cam_en[1] (wr_data bus per panel)
    clear_ops; cam_en = 4'b0010; inv_mask[1] = 8'h00;
    wr_data[1] = {T0, 1'b0, 1'b0, 1'b0};
    tick;
    show("CAM_P1_HIT_ROW_HIT_SAME_BITS", 0);

    // ---- 8. CAM hit with inv_mask invalidation cycle
    // clear cam first on all
    clear_ops; tick;
    do_read(0, 6'd0);
    show("INV_PRE_ENTRY0_VALID1", 0);
    // cam hit T0 bit2=0 with inv_mask0 bit0=1 (covers entries 0..7):
    // entries 0 and 2 are both cleared.
    do_cam(0, T0, 1'b0, 8'h01, 1'b1);
    show("INV_CAM_HIT_CYCLE", 0);
    // first read after cam cycle: valid_bit still old at this posedge? check
    do_read(0, 6'd0);
    show("INV_RD_ENTRY0_CYCLE1", 0);
    do_read(0, 6'd0);
    show("INV_RD_ENTRY0_CYCLE2", 0);
    do_read(0, 6'd2);
    show("INV_RD_ENTRY2_CLEARED", 0);
    // entry8 (group inv_mask[1]) not cleared by inv_mask[0]
    do_read(0, 6'd8);
    show("INV_ENTRY8_GROUP1_KEEPS_VALID", 0);
    // inv_mask bit1 clears group entries 8..15 when T1 hit
    do_cam(0, T1, 1'b0, 8'h02, 1'b1);
    show("INV_CAM_HIT_T1_GROUP1", 0);
    do_read(0, 6'd8);
    show("INV_RD_ENTRY8_CYCLE1", 0);
    do_read(0, 6'd8);
    show("INV_RD_ENTRY8_CYCLE2_CLEARED", 0);
    // hit with inv_mask=0 leaves remaining valid entry1 intact
    do_write(0, 6'd3, mkword(T3, 1'b0, 1'b1, 1'b1));
    tick;
    do_cam(0, T3, 1'b1, 8'h00, 1'b1);
    show("CAM_HIT_NO_INVMASK", 0);
    do_read(0, 6'd3);
    show("INV_NOMASK_ENTRY3_VALID1", 0);
    // rst_tri_en blocks CAM hit and invalidation
    do_cam(0, T3, 1'b1, 8'h01, 1'b1);
    show("CAM_HIT_T3_AGAIN", 0);
    do_read(0, 6'd3);
    show("INV_T3_CLEARED_PRE", 0);
    do_write(0, 6'd4, mkword(T2, 1'b0, 1'b1, 1'b1));
    tick;
    do_read(0, 6'd4);
    show("INV_TRI_PRE_VALID1", 0);
    rst_tri_en_0 = 1'b1;
    do_cam(0, T2, 1'b0, 8'h01, 1'b1);
    show("CAM_TRI_BLOCKS_HIT", 0);
    do_read(0, 6'd4);
    show("INV_TRI_NO_CLEAR_VALID1", 0);
    rst_tri_en_0 = 1'b0;
    tick;

    // ---- 9. Multi-panel independence (same timing, different data/addresses)
    rst_l_0 = 1'b0; rst_l_1 = 1'b0; tick; tick;
    rst_l_0 = 1'b1; rst_l_1 = 1'b1; tick;
    // simultaneous writes to all four panels at different entries
    clear_ops; wr_en = 4'b1111;
    rw_addr[0] = 6'd20; wr_data[0] = mkword(PA, 1'b0, 1'b1, 1'b1);
    rw_addr[1] = 6'd21; wr_data[1] = mkword(PB, 1'b1, 1'b0, 1'b1);
    rw_addr[2] = 6'd22; wr_data[2] = mkword(PC, 1'b0, 1'b1, 1'b0);
    rw_addr[3] = 6'd23; wr_data[3] = mkword(PD, 1'b1, 1'b1, 1'b1);
    tick;
    clear_ops; rd_en = 4'b1111;
    rw_addr[0] = 6'd20; rw_addr[1] = 6'd21;
    rw_addr[2] = 6'd22; rw_addr[3] = 6'd23;
    tick;
    show("MULTI_PANEL_SIMUL_RD", 0);
    // carry distinct data at the SAME entry address 20 on all four panels
    clear_ops; wr_en = 4'b1111;
    rw_addr[0] = 6'd20; wr_data[0] = mkword(PA, 1'b0, 1'b1, 1'b1);
    rw_addr[1] = 6'd20; wr_data[1] = mkword(PB, 1'b1, 1'b0, 1'b1);
    rw_addr[2] = 6'd20; wr_data[2] = mkword(PC, 1'b0, 1'b1, 1'b0);
    rw_addr[3] = 6'd20; wr_data[3] = mkword(PD, 1'b1, 1'b1, 1'b1);
    tick;
    clear_ops; rd_en = 4'b1111;
    rw_addr[0] = 6'd20; rw_addr[1] = 6'd20;
    rw_addr[2] = 6'd20; rw_addr[3] = 6'd20;
    tick;
    show("MULTI_PANEL_SAME_ADDR", 0);
    // pair write-through collision in both panels 0/1 only
    clear_ops; rd_en = 4'b0011; wr_en = 4'b0011;
    rw_addr[0] = 6'd20; wr_data[0] = mkword(PC, 1'b1, 1'b0, 1'b1);
    rw_addr[1] = 6'd20; wr_data[1] = mkword(PD, 1'b0, 1'b1, 1'b0);
    tick;
    show("MULTI_PAIR01_RW_WT", 0);
    clear_ops;

    // ---- 10. sehold holds input flops in pair 0 (read addr/rst_warm)
    do_write(0, 6'd21, mkword(PB, 1'b0, 1'b1, 1'b1));
    clear_ops; rd_en = 4'b0001;
    rw_addr[0] = 6'd20;
    tick;
    show("SEHOLD_PRE_RD20", 0);
    sehold_0 = 1'b1;
    clear_ops; rd_en = 4'b0001;
    rw_addr[0] = 6'd21; // live changes, held flop keeps 20
    tick;
    show("SEHOLD_HOLD_RD20", 0);
    sehold_0 = 1'b0;
    tick;
    show("SEHOLD_REL_RD21", 0);
    clear_ops;

    $display("TB_DONE collisions_observed=4");
    $finish(0);
  end

endmodule
