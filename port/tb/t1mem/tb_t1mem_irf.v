`timescale 1ns/1ps
// Golden behavior harness for bw_r_irf (unmodified RTL, active non-FPGA branch).
// 3 read ports + rs3h, 2 write ports, 4 threads x 32 architectural regs
// implemented as active_window[{tid[1:0],reg[4:0]}] (128 x 72b) plus window
// backing arrays locals[256], odds[128], evens[128], globals[128].
//
// Key active-branch timing (clk = rclk & reset_l):
//   - s-stage read controls and w-stage write {tid,reg} capture on posedge clk.
//   - byp_irf_rd_data_w/w2 (write data) and ecl_irf_wen_w/w2 are LIVE inputs
//     used at negedge clk when the write is staged into active_win_*_neg.
//   - active_window writes happen on posedge clk from the negedge staging regs
//     (one cycle after the write request captured its destination).
//   - read outputs are clocked on both clk edges: clk=1 forces all-X, clk=0
//     computes the read (latch-like, active-low outputs).  Read collision check
//     uses live ecl_irf_wen_w/w2 against the captured thr_rd_w/w2 peer
//     {tid,reg}; same address -> X.  r0 reads are forced 0.
//   - two write ports to the same {tid,reg} in one cycle stage X on port 1,
//     disable port 2, and write X to the destination (port 1 wins).
//   - reset_l gates the clock (no clk edges while reset_l=0); arrays have no
//     POR init.  rst_tri_en gates writes/swaps via wr_en/swap_*_m_vld.
//   - window swap save/restore pipeline: input captured P0; save at P1; restore
//     at P2.  Back-to-back swaps on the same thread write X to active+backing.
module tb_t1mem_irf;

  localparam [71:0] D1 = 72'h112233445566778899;
  localparam [71:0] D2 = 72'h2233445566778899AA;
  localparam [71:0] D3 = 72'h33445566778899AABB;
  localparam [71:0] D4 = 72'h445566778899AABBCC;
  localparam [71:0] D5 = 72'h5566778899AABBCCDD;
  localparam [71:0] D6 = 72'h66778899AABBCCDDEE;
  localparam [71:0] D7 = 72'h778899AABBCCDDEEFF;
  localparam [71:0] D8 = 72'h8899AABBCCDDEEFF00;
  localparam [71:0] D9 = 72'h99AABBCCDDEEFF0011;
  localparam [71:0] PB = 72'hAABBCCDDEEFF001122;
  localparam [71:0] PC = 72'hBBCCDDEEFF00112233;
  localparam [71:0] PD = 72'hCCDDEEFF0011223344;

  reg rclk, reset_l, si, se, sehold, rst_tri_en;
  reg [1:0]  ifu_exu_tid_s2;
  reg [4:0]  ifu_exu_rs1_s, ifu_exu_rs2_s, ifu_exu_rs3_s;
  reg        ifu_exu_ren1_s, ifu_exu_ren2_s, ifu_exu_ren3_s;
  reg        ecl_irf_wen_w, ecl_irf_wen_w2;
  reg [4:0]  ecl_irf_rd_m, ecl_irf_rd_g;
  reg [71:0] byp_irf_rd_data_w, byp_irf_rd_data_w2;
  reg [1:0]  ecl_irf_tid_m, ecl_irf_tid_g;
  reg [2:0]  rml_irf_old_lo_cwp_e, rml_irf_new_lo_cwp_e;
  reg [2:1]  rml_irf_old_e_cwp_e, rml_irf_new_e_cwp_e;
  reg        rml_irf_swap_even_e, rml_irf_swap_odd_e, rml_irf_swap_local_e;
  reg        rml_irf_kill_restore_w;
  reg [1:0]  rml_irf_cwpswap_tid_e;
  reg [1:0]  rml_irf_old_agp, rml_irf_new_agp;
  reg        rml_irf_swap_global;
  reg [1:0]  rml_irf_global_tid;

  wire       so;
  wire [71:0] irf_byp_rs1_data_d_l, irf_byp_rs2_data_d_l;
  wire [71:0] irf_byp_rs3_data_d_l;
  wire [31:0] irf_byp_rs3h_data_d_l;

  wire [71:0] rs1_d = ~irf_byp_rs1_data_d_l;
  wire [71:0] rs2_d = ~irf_byp_rs2_data_d_l;
  wire [71:0] rs3_d = ~irf_byp_rs3_data_d_l;
  wire [31:0] rs3h_d = ~irf_byp_rs3h_data_d_l;

  integer cycle;
  integer k;
  integer coll_observed;

  bw_r_irf dut (
    .so(so),
    .irf_byp_rs1_data_d_l(irf_byp_rs1_data_d_l),
    .irf_byp_rs2_data_d_l(irf_byp_rs2_data_d_l),
    .irf_byp_rs3_data_d_l(irf_byp_rs3_data_d_l),
    .irf_byp_rs3h_data_d_l(irf_byp_rs3h_data_d_l),
    .rclk(rclk), .reset_l(reset_l), .si(si), .se(se), .sehold(sehold),
    .rst_tri_en(rst_tri_en),
    .ifu_exu_tid_s2(ifu_exu_tid_s2),
    .ifu_exu_rs1_s(ifu_exu_rs1_s),
    .ifu_exu_rs2_s(ifu_exu_rs2_s),
    .ifu_exu_rs3_s(ifu_exu_rs3_s),
    .ifu_exu_ren1_s(ifu_exu_ren1_s),
    .ifu_exu_ren2_s(ifu_exu_ren2_s),
    .ifu_exu_ren3_s(ifu_exu_ren3_s),
    .ecl_irf_wen_w(ecl_irf_wen_w),
    .ecl_irf_wen_w2(ecl_irf_wen_w2),
    .ecl_irf_rd_m(ecl_irf_rd_m),
    .ecl_irf_rd_g(ecl_irf_rd_g),
    .byp_irf_rd_data_w(byp_irf_rd_data_w),
    .byp_irf_rd_data_w2(byp_irf_rd_data_w2),
    .ecl_irf_tid_m(ecl_irf_tid_m),
    .ecl_irf_tid_g(ecl_irf_tid_g),
    .rml_irf_old_lo_cwp_e(rml_irf_old_lo_cwp_e),
    .rml_irf_new_lo_cwp_e(rml_irf_new_lo_cwp_e),
    .rml_irf_old_e_cwp_e(rml_irf_old_e_cwp_e),
    .rml_irf_new_e_cwp_e(rml_irf_new_e_cwp_e),
    .rml_irf_swap_even_e(rml_irf_swap_even_e),
    .rml_irf_swap_odd_e(rml_irf_swap_odd_e),
    .rml_irf_swap_local_e(rml_irf_swap_local_e),
    .rml_irf_kill_restore_w(rml_irf_kill_restore_w),
    .rml_irf_cwpswap_tid_e(rml_irf_cwpswap_tid_e),
    .rml_irf_old_agp(rml_irf_old_agp),
    .rml_irf_new_agp(rml_irf_new_agp),
    .rml_irf_swap_global(rml_irf_swap_global),
    .rml_irf_global_tid(rml_irf_global_tid)
  );

  function [71:0] mk;
    input [7:0] b;
    begin
      mk = {40'h0123456789, b, 24'hABCDEF};
    end
  endfunction

  task tick;
    begin
      #5 rclk = 1'b1;
      #5 rclk = 1'b0;
      cycle = cycle + 1;
      #1;
    end
  endtask

  task clr;
    begin
      ifu_exu_tid_s2 = 2'b0;
      ifu_exu_rs1_s = 5'b0; ifu_exu_rs2_s = 5'b0; ifu_exu_rs3_s = 5'b0;
      ifu_exu_ren1_s = 1'b0; ifu_exu_ren2_s = 1'b0; ifu_exu_ren3_s = 1'b0;
      ecl_irf_wen_w = 1'b0; ecl_irf_wen_w2 = 1'b0;
      ecl_irf_rd_m = 5'b0; ecl_irf_rd_g = 5'b0;
      byp_irf_rd_data_w = 72'b0; byp_irf_rd_data_w2 = 72'b0;
      ecl_irf_tid_m = 2'b0; ecl_irf_tid_g = 2'b0;
      rml_irf_old_lo_cwp_e = 3'b0; rml_irf_new_lo_cwp_e = 3'b0;
      rml_irf_old_e_cwp_e = 2'b0; rml_irf_new_e_cwp_e = 2'b0;
      rml_irf_swap_even_e = 1'b0; rml_irf_swap_odd_e = 1'b0;
      rml_irf_swap_local_e = 1'b0;
      rml_irf_kill_restore_w = 1'b0;
      rml_irf_cwpswap_tid_e = 2'b0;
      rml_irf_old_agp = 2'b0; rml_irf_new_agp = 2'b0;
      rml_irf_swap_global = 1'b0; rml_irf_global_tid = 2'b0;
    end
  endtask

  task show;
    input [8*48-1:0] tag;
    input [31:0] extra;
    begin
      $display("@%0d %0s rs1=%h rs2=%h rs3=%h rs3h=%h raw1=%h raw3h=%h extra=%h",
               cycle, tag, rs1_d, rs2_d, rs3_d, rs3h_d, irf_byp_rs1_data_d_l,
               irf_byp_rs3h_data_d_l, extra);
    end
  endtask

  // Single-port write request (port 1).  The request captures its dest at the
  // tick posedge and stages data at the tick negedge; the array write lands at
  // the next posedge (i.e. the next tick).
  task wr1;
    input [1:0]  tid;
    input [4:0]  rd;
    input [71:0] data;
    begin
      clr;
      ecl_irf_wen_w = 1'b1;
      ecl_irf_tid_m = tid;
      ecl_irf_rd_m  = rd;
      byp_irf_rd_data_w = data;
      tick;
      ecl_irf_wen_w = 1'b0;
    end
  endtask

  task wr2;
    input [1:0]  tid;
    input [4:0]  rd;
    input [71:0] data;
    begin
      clr;
      ecl_irf_wen_w2 = 1'b1;
      ecl_irf_tid_g  = tid;
      ecl_irf_rd_g   = rd;
      byp_irf_rd_data_w2 = data;
      tick;
      ecl_irf_wen_w2 = 1'b0;
    end
  endtask

  // Read request for one thread on all three ports + rs3h.
  task rd_req;
    input [1:0] tid;
    input [4:0] a1, a2, a3;
    input       e1, e2, e3;
    begin
      clr;
      ifu_exu_tid_s2 = tid;
      ifu_exu_rs1_s = a1; ifu_exu_rs2_s = a2; ifu_exu_rs3_s = a3;
      ifu_exu_ren1_s = e1; ifu_exu_ren2_s = e2; ifu_exu_ren3_s = e3;
      tick;
    end
  endtask

  task rd_t;
    input [1:0] tid;
    input [4:0] a1, a2, a3;
    begin
      rd_req(tid, a1, a2, a3, 1'b1, 1'b1, 1'b1);
    end
  endtask

  // Write port 1 and read in the same request cycle (collision harness).
  task wr1_rd;
    input [1:0]  wtid;
    input [4:0]  wrd;
    input [71:0] wdata;
    input [1:0]  rtid;
    input [4:0]  a1, a2, a3;
    begin
      clr;
      ecl_irf_wen_w = 1'b1;
      ecl_irf_tid_m = wtid;
      ecl_irf_rd_m  = wrd;
      byp_irf_rd_data_w = wdata;
      ifu_exu_tid_s2 = rtid;
      ifu_exu_rs1_s = a1; ifu_exu_rs2_s = a2; ifu_exu_rs3_s = a3;
      ifu_exu_ren1_s = 1'b1; ifu_exu_ren2_s = 1'b1; ifu_exu_ren3_s = 1'b1;
      tick;
      ecl_irf_wen_w = 1'b0;
    end
  endtask

  task wr2_rd;
    input [1:0]  wtid;
    input [4:0]  wrd;
    input [71:0] wdata;
    input [1:0]  rtid;
    input [4:0]  a1, a2, a3;
    begin
      clr;
      ecl_irf_wen_w2 = 1'b1;
      ecl_irf_tid_g  = wtid;
      ecl_irf_rd_g   = wrd;
      byp_irf_rd_data_w2 = wdata;
      ifu_exu_tid_s2 = rtid;
      ifu_exu_rs1_s = a1; ifu_exu_rs2_s = a2; ifu_exu_rs3_s = a3;
      ifu_exu_ren1_s = 1'b1; ifu_exu_ren2_s = 1'b1; ifu_exu_ren3_s = 1'b1;
      tick;
      ecl_irf_wen_w2 = 1'b0;
    end
  endtask

  // Global save/restore swap request: P0 captures, P1 saves, P2 restores.
  task do_gswap;
    input [1:0] tid;
    input [1:0] oldagp;
    input [1:0] newagp;
    begin
      clr;
      rml_irf_global_tid = tid;
      rml_irf_old_agp = oldagp;
      rml_irf_new_agp = newagp;
      rml_irf_swap_global = 1'b1;
      tick;
      clr;
      tick;
      tick;
    end
  endtask

  // Locals/odds/evens swap request: P0 captures, P1 saves, P2 restores.
  task do_lswap;
    input [1:0] tid;
    input [2:0] oldlo, newlo;
    input [1:0] olde, newe;
    input       sw_local, sw_odd, sw_even;
    input       kill;
    begin
      clr;
      rml_irf_cwpswap_tid_e = tid;
      rml_irf_old_lo_cwp_e = oldlo;
      rml_irf_new_lo_cwp_e = newlo;
      rml_irf_old_e_cwp_e = olde;
      rml_irf_new_e_cwp_e = newe;
      rml_irf_swap_local_e = sw_local;
      rml_irf_swap_odd_e = sw_odd;
      rml_irf_swap_even_e = sw_even;
      rml_irf_kill_restore_w = kill;
      tick;
      clr;
      rml_irf_kill_restore_w = kill;
      tick;
      rml_irf_kill_restore_w = kill;
      tick;
      rml_irf_kill_restore_w = 1'b0;
    end
  endtask

  // Same-cycle swap + write variants (P0b IRF timing coverage).  Both the
  // swap controls and the write controls are set before the P0 tick: P0
  // captures the write destination and stages the write at the negedge,
  // while P1 commits the write AND performs the window save, and P2
  // performs the restore/load.
  task do_gswap_wr1;
    input [1:0]  tid;
    input [1:0]  oldagp, newagp;
    input [1:0]  wtid;
    input [4:0]  wrd;
    input [71:0] wdata;
    begin
      clr;
      rml_irf_global_tid = tid;
      rml_irf_old_agp = oldagp;
      rml_irf_new_agp = newagp;
      rml_irf_swap_global = 1'b1;
      ecl_irf_wen_w = 1'b1;
      ecl_irf_tid_m = wtid;
      ecl_irf_rd_m  = wrd;
      byp_irf_rd_data_w = wdata;
      tick;
      clr;
      tick;
      tick;
    end
  endtask

  task do_gswap_wr2;
    input [1:0]  tid;
    input [1:0]  oldagp, newagp;
    input [1:0]  wtid;
    input [4:0]  wrd;
    input [71:0] wdata;
    begin
      clr;
      rml_irf_global_tid = tid;
      rml_irf_old_agp = oldagp;
      rml_irf_new_agp = newagp;
      rml_irf_swap_global = 1'b1;
      ecl_irf_wen_w2 = 1'b1;
      ecl_irf_tid_g  = wtid;
      ecl_irf_rd_g   = wrd;
      byp_irf_rd_data_w2 = wdata;
      tick;
      clr;
      tick;
      tick;
    end
  endtask

  task do_lswap_wr1;
    input [1:0]  tid;
    input [2:0]  oldlo, newlo;
    input [1:0]  olde, newe;
    input        sw_local, sw_odd, sw_even;
    input        kill;
    input [1:0]  wtid;
    input [4:0]  wrd;
    input [71:0] wdata;
    begin
      clr;
      rml_irf_cwpswap_tid_e = tid;
      rml_irf_old_lo_cwp_e = oldlo;
      rml_irf_new_lo_cwp_e = newlo;
      rml_irf_old_e_cwp_e = olde;
      rml_irf_new_e_cwp_e = newe;
      rml_irf_swap_local_e = sw_local;
      rml_irf_swap_odd_e = sw_odd;
      rml_irf_swap_even_e = sw_even;
      rml_irf_kill_restore_w = kill;
      ecl_irf_wen_w = 1'b1;
      ecl_irf_tid_m = wtid;
      ecl_irf_rd_m  = wrd;
      byp_irf_rd_data_w = wdata;
      tick;
      clr;
      rml_irf_kill_restore_w = kill;
      tick;
      rml_irf_kill_restore_w = kill;
      tick;
      rml_irf_kill_restore_w = 1'b0;
    end
  endtask

  task do_lswap_wr2;
    input [1:0]  tid;
    input [2:0]  oldlo, newlo;
    input [1:0]  olde, newe;
    input        sw_local, sw_odd, sw_even;
    input        kill;
    input [1:0]  wtid;
    input [4:0]  wrd;
    input [71:0] wdata;
    begin
      clr;
      rml_irf_cwpswap_tid_e = tid;
      rml_irf_old_lo_cwp_e = oldlo;
      rml_irf_new_lo_cwp_e = newlo;
      rml_irf_old_e_cwp_e = olde;
      rml_irf_new_e_cwp_e = newe;
      rml_irf_swap_local_e = sw_local;
      rml_irf_swap_odd_e = sw_odd;
      rml_irf_swap_even_e = sw_even;
      rml_irf_kill_restore_w = kill;
      ecl_irf_wen_w2 = 1'b1;
      ecl_irf_tid_g  = wtid;
      ecl_irf_rd_g   = wrd;
      byp_irf_rd_data_w2 = wdata;
      tick;
      clr;
      rml_irf_kill_restore_w = kill;
      tick;
      rml_irf_kill_restore_w = kill;
      tick;
      rml_irf_kill_restore_w = 1'b0;
    end
  endtask

  initial begin
    cycle = 0;
    coll_observed = 0;
    clr;
    reset_l = 1'b1;
    rst_tri_en = 1'b0;
    sehold = 1'b0;
    se = 1'b0; si = 1'b0;
    rclk = 1'b0;
    tick;
    show("INIT_IDLE_REN0", 0);

    // ---- 1. Basic per-thread writes and 3-port reads
    wr1(0, 1, D1); wr1(0, 2, D2); wr1(0, 3, D3); wr1(0, 5, D5);
    wr1(1, 1, D4); wr1(1, 2, D5); wr1(1, 3, D6);
    // (last t1 r3 write lands on the posedge of this read tick)
    rd_t(0, 1, 2, 3);
    show("BASIC_T0_R1_R2_R3", 0);
    rd_t(1, 1, 2, 3);
    show("BASIC_T1_R1_R2_R3", 0);

    // ---- 2. Thread address mapping: same reg number, four threads
    wr1(0, 7, D1); wr1(1, 7, D2); wr1(2, 7, D3); wr1(3, 7, D4);
    rd_t(0, 7, 7, 7); show("THREAD_T0_R7", 0);
    rd_t(1, 7, 7, 7); show("THREAD_T1_R7", 0);
    rd_t(2, 7, 7, 7); show("THREAD_T2_R7", 0);
    rd_t(3, 7, 7, 7); show("THREAD_T3_R7", 0);

    // ---- 3. r0: writes dropped, read forced 0 (active-low all ones)
    wr1(0, 0, D2);
    rd_t(0, 0, 0, 0);
    show("R0_READ_ZERO_RAW_ALL1", 0);

    // ---- 4. rs3h maps {tid, rs3[4:1], 1'b1} (odd partner)
    rd_t(0, 1, 2, 2); show("RS3H_RS3_2_IS_R3", 0); // rs3h reads reg3
    rd_t(0, 1, 3, 3); show("RS3H_RS3_3_IS_R3", 0);
    rd_t(0, 1, 4, 4); show("RS3H_RS3_4_IS_R5", 0);

    // ---- 5. Read latch/timing: high phase X, low phase data, live hold
    clr;
    ifu_exu_tid_s2 = 0; ifu_exu_rs1_s = 1; ifu_exu_rs2_s = 2;
    ifu_exu_rs3_s = 3; ifu_exu_ren1_s = 1; ifu_exu_ren2_s = 1;
    ifu_exu_ren3_s = 1;
    #5 rclk = 1'b1; #1;
    show("READ_HIGH_PHASE_X", 0);
    #4 rclk = 1'b0; cycle = cycle + 1; #1;
    show("READ_LOW_PHASE_VALID", 0);
    // change live rs addresses while clk stays low: no clk event, outputs hold
    ifu_exu_rs1_s = 2; ifu_exu_rs2_s = 3; ifu_exu_rs3_s = 1;
    #1;
    show("READ_LIVE_CHANGE_LOW_HOLDS", 0);
    tick; // next posedge/negedge captures and reads new addresses
    show("READ_NEXT_CYCLE_NEW_ADDR", 0);
    rd_req(0, 1, 2, 3, 1'b0, 1'b0, 1'b0);
    show("REN_OFF_ALL_X", 0);

    // ---- 6. Read/write same-cycle collision (port 1 and port 2)
    wr1(0, 2, D2); wr1(0, 3, D3); wr1(0, 4, D4);
    // Re-preload r2=D2 after earlier basic writes may have changed it
    wr1(0, 2, D2);
    wr1_rd(0, 2, D5, 0, 2, 3, 4); // rs1 same addr as write -> X
    coll_observed = coll_observed + 1;
    show("COLL_W1_SAME_RS1_X", 0);
    rd_t(0, 2, 3, 4);
    show("COLL_W1_LANDED_R2_D5", 0);

    // Write port 2 collision on r4
    wr1(0, 4, D4);
    wr2_rd(0, 4, D6, 0, 4, 3, 2);
    coll_observed = coll_observed + 1;
    show("COLL_W2_SAME_RS1_X", 0);
    rd_t(0, 4, 3, 2);
    show("COLL_W2_LANDED_R4_D6", 0);

    // Write different reg while reading others: read unaffected, write lands
    wr1(0, 6, D7);
    wr1_rd(0, 8, D8, 0, 1, 2, 3);
    show("COLL_DIFF_ADDR_READ_VALID", 0);
    rd_t(0, 8, 1, 2);
    show("COLL_DIFF_ADDR_LANDED_R8", 0);

    // Different thread, same reg: comparison includes thread so no collision
    wr1_rd(1, 1, D9, 0, 1, 2, 3);
    show("COLL_DIFF_THREAD_NO_X", 0);
    rd_t(1, 1, 1, 1);
    show("COLL_DIFF_THREAD_LANDED_T1R1", 0);

    // Read port 3h collision: write r3, read rs3=2 (rs3h -> r3)
    wr1_rd(0, 3, D8, 0, 2, 3, 2);
    coll_observed = coll_observed + 1;
    show("COLL_W1_RS3H_X_RS3_VALID", 0);
    rd_t(0, 2, 3, 2);
    show("COLL_W1_R3_LANDED_D8", 0);

    // Live wen asserted after the posedge still collides at negedge and lands
    wr1(0, 2, D3); // r2 = D3
    clr;
    ifu_exu_tid_s2 = 0; ifu_exu_rs1_s = 2; ifu_exu_rs2_s = 3;
    ifu_exu_rs3_s = 4; ifu_exu_ren1_s = 1; ifu_exu_ren2_s = 1;
    ifu_exu_ren3_s = 1;
    ecl_irf_tid_m = 0; ecl_irf_rd_m = 2; ecl_irf_wen_w = 0;
    #5 rclk = 1'b1; #1;
    ecl_irf_wen_w = 1'b1; byp_irf_rd_data_w = D9;
    #4 rclk = 1'b0; cycle = cycle + 1; #1;
    show("WREN_LATE_COLL_X_AT_NEGEDGE", 0);
    coll_observed = coll_observed + 1;
    ecl_irf_wen_w = 1'b0;
    rd_t(0, 2, 3, 4);
    show("WREN_LATE_WRITE_LANDED_D9", 0);

    // ---- 7. Two write ports
    // Same {tid,reg}: staging conflict writes X to dest (port 1 wins/port2 off)
    wr1(0, 5, D1);
    clr;
    ecl_irf_wen_w = 1'b1; ecl_irf_wen_w2 = 1'b1;
    ecl_irf_tid_m = 0; ecl_irf_tid_g = 0;
    ecl_irf_rd_m = 5; ecl_irf_rd_g = 5;
    byp_irf_rd_data_w = D2; byp_irf_rd_data_w2 = D3;
    tick;
    ecl_irf_wen_w = 1'b0; ecl_irf_wen_w2 = 1'b0;
    coll_observed = coll_observed + 1;
    rd_t(0, 5, 5, 5);
    show("WCOLL_SAME_ADDR_R5_X", 0);

    // Same reg, different threads: both land independently
    clr;
    ecl_irf_wen_w = 1'b1; ecl_irf_wen_w2 = 1'b1;
    ecl_irf_tid_m = 0; ecl_irf_tid_g = 1;
    ecl_irf_rd_m = 5; ecl_irf_rd_g = 5;
    byp_irf_rd_data_w = D4; byp_irf_rd_data_w2 = D5;
    tick;
    ecl_irf_wen_w = 1'b0; ecl_irf_wen_w2 = 1'b0;
    rd_t(0, 5, 5, 5); show("WCOLL_DIFF_TID_T0_D4", 0);
    rd_t(1, 5, 5, 5); show("WCOLL_DIFF_TID_T1_D5", 0);

    // Same thread, different regs: both land
    clr;
    ecl_irf_wen_w = 1'b1; ecl_irf_wen_w2 = 1'b1;
    ecl_irf_tid_m = 2; ecl_irf_tid_g = 2;
    ecl_irf_rd_m = 5; ecl_irf_rd_g = 6;
    byp_irf_rd_data_w = D6; byp_irf_rd_data_w2 = D7;
    tick;
    ecl_irf_wen_w = 1'b0; ecl_irf_wen_w2 = 1'b0;
    rd_t(2, 5, 6, 5); show("WCOLL_DIFF_REG_T2_R5D6_R6D7", 0);

    // Port 2 alone
    wr2(0, 8, D8);
    rd_t(0, 8, 8, 8); show("W2_ALONE_R8_D8", 0);

    // ---- 8. rst_tri_en gates writes (and late-assert timing quirk)
    wr1(0, 10, D1);
    rd_t(0, 10, 10, 10); show("TRI_PRE_R10_D1", 0);
    // tri high through the write request negedge -> suppressed at posedge
    clr;
    ecl_irf_wen_w = 1; ecl_irf_tid_m = 0; ecl_irf_rd_m = 10;
    byp_irf_rd_data_w = D2; rst_tri_en = 1'b1;
    tick;
    ecl_irf_wen_w = 0;
    tick;
    rd_t(0, 10, 10, 10); show("TRI_HIGH_WR_SUPPRESSED_R10_D1", 0);
    // reads still work with tri high
    rd_t(0, 1, 2, 3); show("TRI_HIGH_READ_WORKS", 0);
    // Late tri assertion after the write request negedge still allows write:
    // wr_en = stage_en & (~rst_tri_en | ~rst_tri_en_neg) with tri_neg still 0.
    rst_tri_en = 1'b0;
    tick; // let tri_neg sample 0 at negedge
    clr;
    ecl_irf_wen_w = 1; ecl_irf_tid_m = 0; ecl_irf_rd_m = 10;
    byp_irf_rd_data_w = D3; rst_tri_en = 1'b0;
    tick; // stage write, tri_neg=0
    ecl_irf_wen_w = 0;
    rst_tri_en = 1'b1; // asserted after negedge, before landing posedge
    tick; // write lands despite live tri=1
    rd_t(0, 10, 10, 10); show("TRI_LATE_ASSERT_STILL_WRITES_D3", 0);
    rst_tri_en = 1'b0;
    tick;
    tick; // let tri_neg sample 0

    // ---- 9. sehold holds captured read controls and write destination
    wr1(0, 11, D1); wr1(0, 12, D2);
    rd_t(0, 11, 11, 11); show("SEHOLD_PRE_R11_D1", 0);
    sehold = 1'b1;
    ifu_exu_rs1_s = 12; ifu_exu_rs2_s = 12; ifu_exu_rs3_s = 12;
    ifu_exu_ren1_s = 1; ifu_exu_ren2_s = 1; ifu_exu_ren3_s = 1;
    ifu_exu_tid_s2 = 0;
    tick;
    show("SEHOLD_RD_HOLD_R11", 0);
    sehold = 1'b0;
    tick;
    show("SEHOLD_RD_RELEASE_R12", 0);

    // sehold holds write dest/thread, but live wen/data still feed staging
    wr1(0, 13, D1); wr1(0, 14, D2);
    tick; // land r14
    clr;
    ecl_irf_wen_w = 1; ecl_irf_tid_m = 0; ecl_irf_rd_m = 13;
    byp_irf_rd_data_w = D3; tick;      // captures dest r13, stages D3
    ecl_irf_wen_w = 0;
    tick;                              // r13 = D3 lands
    // Now keep sehold=1 with old captured dest still r13, live write to r15
    sehold = 1'b1;
    ecl_irf_wen_w = 1; ecl_irf_tid_m = 1; ecl_irf_rd_m = 15;
    byp_irf_rd_data_w = D4;
    tick;                              // dest held r13, live data D4 staged
    ecl_irf_wen_w = 0;
    sehold = 1'b0;
    tick;                              // r13 = D4 lands
    rd_t(0, 13, 14, 13); show("SEHOLD_WR_DEST_HELD_LIVE_DATA_R13D4", 0);

    // ---- 10. Window swaps: globals mapping (tid, agp, i)
    wr1(1, 1, D1); wr1(1, 2, D2); wr1(1, 3, D3);
    do_gswap(2'd1, 2'd1, 2'd1); // save active regs 0..7 into globals[t1,agp1] and restore same
    rd_t(1, 1, 2, 3); show("GSWAP_SAME_SLOT_R1R2R3", 0);
    $display("@%0d GSWAP_BACKING_G1_AGP1 i1=%h i2=%h",
             cycle, dut.core.globals[{2'd1, 2'd1, 3'd1}], dut.core.globals[{2'd1, 2'd1, 3'd2}]);
    // overwrite active regs 1..3, then save to agp2 / restore old from agp1
    wr1(1, 1, D4); wr1(1, 2, D5); wr1(1, 3, D6);
    do_gswap(2'd1, 2'd2, 2'd1);
    rd_t(1, 1, 2, 3); show("GSWAP_RESTORE_AGP1_OLD_D1D2D3", 0);
    $display("@%0d GSWAP_BACKING_G1_AGP2 i1=%h i2=%h i3=%h",
             cycle, dut.core.globals[{2'd1, 2'd2, 3'd1}], dut.core.globals[{2'd1, 2'd2, 3'd2}],
             dut.core.globals[{2'd1, 2'd2, 3'd3}]);
    // save current old to agp1, restore new from agp2
    do_gswap(2'd1, 2'd1, 2'd2);
    rd_t(1, 1, 2, 3); show("GSWAP_RESTORE_AGP2_NEW_D4D5D6", 0);

    // Back-to-back swaps on same thread write X to active and backing
    wr1(3, 1, D1); wr1(3, 2, D2);
    tick;
    clr;
    rml_irf_global_tid = 3; rml_irf_old_agp = 3; rml_irf_new_agp = 3;
    rml_irf_swap_global = 1'b1;
    tick; // P0
    tick; // P1 (still high: back-to-back second swap)
    clr;  // drop live swap
    tick; // P2
    tick; // P3
    coll_observed = coll_observed + 1;
    rd_t(3, 1, 2, 1); show("GSWAP_BACK_TO_BACK_SAME_TID_X", 0);

    // ---- 11. Window swaps: locals/odds/evens mapping
    // Preload thread2 regs 8..31 with mk(k)
    for (k = 8; k < 32; k = k + 1) begin
      wr1(2, k[4:0], mk(k[7:0]));
    end
    // Swap save+restore same slots (oldlo=5, olde=1)
    do_lswap(2'd2, 3'd5, 3'd5, 2'd1, 2'd1, 1'b1, 1'b1, 1'b1, 1'b0);
    rd_t(2, 8, 16, 24); show("LSWAP_SAME_SLOT_R8_R16_R24", 0);
    rd_t(2, 15, 23, 31); show("LSWAP_SAME_SLOT_R15_R23_R31", 0);
    $display("@%0d LSWAP_BACKING locals[2,5,0]=%h odds[2,10,0]=%h evens[2,1,0]=%h",
             cycle, dut.core.locals[{2'd2, 3'd5, 3'd0}],
             dut.core.odds[{2'd2, 2'b10, 3'd0}], dut.core.evens[{2'd2, 2'b01, 3'd0}]);
    // Overwrite active regs 8..31 with mk(k+80), then swap old->new mapping
    for (k = 8; k < 32; k = k + 1) begin
      wr1(2, k[4:0], mk(k[7:0] + 8'h80));
    end
    do_lswap(2'd2, 3'd3, 3'd5, 2'd2, 2'd1, 1'b1, 1'b1, 1'b1, 1'b0);
    rd_t(2, 8, 16, 24); show("LSWAP_RESTORE_OLD_R8_R16_R24", 0);
    rd_t(2, 15, 23, 31); show("LSWAP_RESTORE_OLD_R15_R23_R31", 0);
    // Swap back: save old to slots 5/(10)/1, restore new from 3/(01)/2
    do_lswap(2'd2, 3'd5, 3'd3, 2'd1, 2'd2, 1'b1, 1'b1, 1'b1, 1'b0);
    rd_t(2, 8, 16, 24); show("LSWAP_RESTORE_NEW_R8_R16_R24", 0);
    // kill_restore suppresses restore (save still happens)
    do_lswap(2'd2, 3'd3, 3'd5, 2'd2, 2'd1, 1'b1, 1'b1, 1'b1, 1'b1);
    rd_t(2, 8, 16, 24); show("KILL_RESTORE_ACTIVE_UNCHANGED", 0);

    // rst_tri_en blocks swaps: save into slot 5 suppressed, restore from slot5
    // skipped; active stays mk+80 and backing slot5 keeps original mk.
    rst_tri_en = 1'b1;
    do_lswap(2'd2, 3'd5, 3'd5, 2'd1, 2'd1, 1'b1, 1'b1, 1'b1, 1'b0);
    rd_t(2, 8, 16, 24); show("TRI_SWAP_BLOCKED_ACTIVE_MK80", 0);
    $display("@%0d TRI_SWAP_BLOCKED_BACKING locals[2,5,0]=%h odds[2,10,0]=%h evens[2,1,0]=%h",
             cycle, dut.core.locals[{2'd2, 3'd5, 3'd0}],
             dut.core.odds[{2'd2, 2'b10, 3'd0}], dut.core.evens[{2'd2, 2'b01, 3'd0}]);
    rst_tri_en = 1'b0;
    tick; tick;

    // ---- 12. reset_l gates clk (rclk & reset_l)
    // Preload known t0 regs 20..22
    wr1(0, 20, D1); wr1(0, 21, D2); wr1(0, 22, D3);
    rd_t(0, 20, 21, 22); show("RST_PRE_READ_R20_R21_R22", 0);
    // reset low while rclk low: no clk edges, outputs/controls hold
    reset_l = 1'b0; #1;
    show("RST_LOW_RCLK0_HOLDS", 0);
    ifu_exu_rs1_s = 21; ifu_exu_rs2_s = 22; ifu_exu_rs3_s = 20;
    ifu_exu_ren1_s = 1; ifu_exu_ren2_s = 1; ifu_exu_ren3_s = 1;
    #1;
    show("RST_LOW_LIVE_CHANGE_HOLDS", 0);
    tick; // rclk toggles but clk=rclk&0 stays 0: no capture, no read event
    show("RST_LOW_TICK_NO_CAPTURE_HOLDS", 0);
    reset_l = 1'b1;
    tick; // release then normal clock captures new addresses
    show("RST_RELEASE_CAPTURES_NEW_R21R22R20", 0);

    // reset falling while rclk high causes a clk falling edge -> immediate read
    #4 rclk = 1'b1; #1;
    show("RST_RCLK_HIGH_EDGE_X", 0);
    reset_l = 1'b0; #1; // clk 1->0 while rclk=1
    show("RST_FALL_RCLK_HI_READS", 0);
    reset_l = 1'b1; #1; // clk 0->1 while rclk=1
    show("RST_RISE_RCLK_HI_X", 0);
    #1 rclk = 1'b0; cycle = cycle + 1; #1;
    show("RST_FINAL_LOW_READS", 0);

    // Staged write before reset low survives and lands on release posedge;
    // a new write request applied while reset_l=0 is never captured.
    wr1(0, 23, D1);
    rd_t(0, 23, 23, 23); show("RST_STAGE_PRE_R23_D1", 0);
    clr;
    ecl_irf_wen_w = 1; ecl_irf_tid_m = 0; ecl_irf_rd_m = 23;
    byp_irf_rd_data_w = D2;
    tick;                       // P captures dest, negedge stages data
    ecl_irf_wen_w = 0;
    reset_l = 1'b0;
    // apply a new write to r24 while reset is low (must not be captured)
    clr;
    ecl_irf_wen_w = 1; ecl_irf_tid_m = 0; ecl_irf_rd_m = 24;
    byp_irf_rd_data_w = D3;
    tick;                       // no clk edges while reset_l=0
    $display("@%0d RST_LOW_ARRAY_PENDING_R23=%h R24=%h",
             cycle, dut.core.active_window[7'd23], dut.core.active_window[7'd24]);
    clr;
    reset_l = 1'b1;
    tick;                       // release posedge: staged r23=D2 lands
    rd_t(0, 23, 24, 23); show("RST_RELEASE_STAGED_R23_D2_R24_UNTOUCHED", 0);
    $display("@%0d RST_RELEASE_ARRAY_R23=%h R24=%h",
             cycle, dut.core.active_window[7'd23], dut.core.active_window[7'd24]);

    // ================================================================
    // P0b same-cycle window-save + write coverage
    // (exercises the negedge-registered one-hot hit selection path;
    // P0 stages both the swap and the write, P1 commits + saves).
    // ================================================================

    // ---- 1. globals same-cycle save + wr1 to the saved destination
    wr1(0, 1, PC);
    do_gswap_wr1(0, 2'd2, 2'd2, 0, 1, D1);
    $display("@%0d GSWAP_WR1_SAME_BACKING=%h",
             cycle, dut.core.globals[{2'd0, 2'd2, 3'd1}]);
    rd_t(0, 1, 1, 1); show("GSWAP_WR1_SAME_R1_D1", 0);

    // ---- 2a. globals same-cycle save + wr2 to the saved destination
    wr1(0, 2, PB);
    do_gswap_wr2(0, 2'd2, 2'd2, 0, 2, D2);
    $display("@%0d GSWAP_WR2_SAME_BACKING=%h",
             cycle, dut.core.globals[{2'd0, 2'd2, 3'd2}]);
    rd_t(0, 2, 2, 2); show("GSWAP_WR2_SAME_R2_D2", 0);

    // ---- 2b. both write ports hit the same saved slot: wr2 must win.
    // Port 2's data is all-X: the behavioral staging conflict branch
    // injects X on a same-destination two-port write (the existing
    // documented divergence), and the FPGA save mux must still pick wr2
    // over wr1 (a reversed priority would save wr1's D1).
    wr1(0, 3, PB);
    clr;
    rml_irf_global_tid = 0;
    rml_irf_old_agp = 3;
    rml_irf_new_agp = 3;
    rml_irf_swap_global = 1'b1;
    ecl_irf_wen_w = 1'b1; ecl_irf_tid_m = 0; ecl_irf_rd_m = 3;
    byp_irf_rd_data_w = D1;
    ecl_irf_wen_w2 = 1'b1; ecl_irf_tid_g = 0; ecl_irf_rd_g = 3;
    byp_irf_rd_data_w2 = {72{1'bx}};
    tick;
    clr;
    tick;
    tick;
    $display("@%0d GSWAP_WR2_PRIO_OVER_WR1_BACKING=%h ACTIVE=%h",
             cycle, dut.core.globals[{2'd0, 2'd3, 3'd3}],
             dut.core.active_window[7'd3]);

    // ---- 3. cross-thread negative: swap t2 while writing t0 same reg
    wr1(2, 1, PC);
    do_gswap_wr1(2, 2'd1, 2'd1, 0, 1, D4);
    $display("@%0d GSWAP_XTID_BACKING_T2=%h",
             cycle, dut.core.globals[{2'd2, 2'd1, 3'd1}]);
    rd_t(2, 1, 1, 1); show("GSWAP_XTID_T2_R1_PC", 0);
    rd_t(0, 1, 1, 1); show("GSWAP_XTID_T0_R1_D4", 0);

    // ---- 4. different-register negative: write must not disturb saved slot
    wr1(0, 1, PB);
    do_gswap_wr1(0, 2'd2, 2'd2, 0, 2, D7);
    $display("@%0d GSWAP_DIFFREG_BACKING_R1=%h R2=%h",
             cycle, dut.core.globals[{2'd0, 2'd2, 3'd1}],
             dut.core.globals[{2'd0, 2'd2, 3'd2}]);
    rd_t(0, 1, 2, 1); show("GSWAP_DIFFREG_R1_PB_R2_D7", 0);

    // ---- 5. locals / odds / evens same-cycle save + write
    // locals (16+RG base)
    wr1(1, 17, PB);
    do_lswap_wr1(1, 3'd3, 3'd3, 2'd0, 2'd0, 1'b1, 1'b0, 1'b0, 1'b0,
                 1, 17, D1);
    $display("@%0d LSWAP_WR1_SAME_BACKING=%h",
             cycle, dut.core.locals[{2'd1, 3'd3, 3'd1}]);
    rd_t(1, 17, 17, 17); show("LSWAP_WR1_SAME_R17_D1", 0);
    // odds (8+RG base)
    wr1(1, 10, PC);
    do_lswap_wr2(1, 3'd5, 3'd5, 2'd0, 2'd0, 1'b0, 1'b1, 1'b0, 1'b0,
                 1, 10, D2);
    $display("@%0d LSWAP_WR2_SAME_ODDS_BACKING=%h",
             cycle, dut.core.odds[{2'd1, 2'b10, 3'd2}]);
    rd_t(1, 10, 10, 10); show("LSWAP_WR2_SAME_R10_D2", 0);
    // evens (24+RG base)
    wr1(1, 27, PD);
    do_lswap_wr1(1, 3'd0, 3'd0, 2'd2, 2'd2, 1'b0, 1'b0, 1'b1, 1'b0,
                 1, 27, D3);
    $display("@%0d LSWAP_WR1_SAME_EVENS_BACKING=%h",
             cycle, dut.core.evens[{2'd1, 2'b10, 3'd3}]);
    rd_t(1, 27, 27, 27); show("LSWAP_WR1_SAME_R27_D3", 0);

    // ---- 6. kill_restore + same-cycle write: save with bypass, restore skipped
    wr1(3, 17, PC);
    do_lswap(3, 3'd7, 3'd7, 2'd0, 2'd0, 1'b1, 1'b0, 1'b0, 1'b0);
    wr1(3, 17, PB);
    do_lswap_wr1(3, 3'd3, 3'd7, 2'd0, 2'd0, 1'b1, 1'b0, 1'b0, 1'b1,
                 3, 17, D1);
    $display("@%0d KILL_WR1_SAVE_LOCALS=%h",
             cycle, dut.core.locals[{2'd3, 3'd3, 3'd1}]);
    rd_t(3, 17, 17, 17); show("KILL_WR1_ACTIVE_R17_D1", 0);

    // ---- 7a. rst_tri_en high at save negedge and commit edge:
    // write and swap save/restore both suppressed
    wr1(3, 17, PC);
    do_lswap(3, 3'd5, 3'd5, 2'd0, 2'd0, 1'b1, 1'b0, 1'b0, 1'b0);
    wr1(3, 17, PB);
    rst_tri_en = 1'b1;
    do_lswap_wr1(3, 3'd5, 3'd6, 2'd0, 2'd0, 1'b1, 1'b0, 1'b0, 1'b0,
                 3, 17, D1);
    rst_tri_en = 1'b0;
    tick; tick;
    $display("@%0d TRI_HI_SAVE_LOCALS=%h",
             cycle, dut.core.locals[{2'd3, 3'd5, 3'd1}]);
    rd_t(3, 17, 17, 17); show("TRI_HI_SAVE_R17_PB", 0);

    // ---- 7b. rst_tri_en low at staging negedge, asserted after P0:
    // staged write still lands at commit; swap save/restore suppressed
    wr1(3, 17, PD);
    do_lswap(3, 3'd6, 3'd6, 2'd0, 2'd0, 1'b1, 1'b0, 1'b0, 1'b0);
    wr1(3, 17, PB);
    clr;
    rml_irf_cwpswap_tid_e = 3;
    rml_irf_old_lo_cwp_e = 3'd5;
    rml_irf_new_lo_cwp_e = 3'd6;
    rml_irf_swap_local_e = 1'b1;
    ecl_irf_wen_w = 1'b1; ecl_irf_tid_m = 3; ecl_irf_rd_m = 17;
    byp_irf_rd_data_w = D1;
    rst_tri_en = 1'b0;
    tick;                     // P0: preload commits; write staged tri_neg=0
    clr;
    rst_tri_en = 1'b1;        // late assert after staging negedge
    tick;                     // P1: write lands; save suppressed
    tick;                     // P2: restore suppressed
    rst_tri_en = 1'b0;
    tick; tick;
    $display("@%0d TRI_LATE_SAVE_LOCALS=%h",
             cycle, dut.core.locals[{2'd3, 3'd5, 3'd1}]);
    rd_t(3, 17, 17, 17); show("TRI_LATE_SAVE_R17_D1", 0);

    // ---- 8. r0 write dropped on the save edge
    do_gswap_wr1(0, 2'd1, 2'd1, 0, 0, D1);
    $display("@%0d GSWAP_R0_DROPPED_BACKING=%h ACTIVE=%h",
             cycle, dut.core.globals[{2'd0, 2'd1, 3'd0}],
             dut.core.active_window[7'd0]);

    // ---- 9. back-to-back same-thread swap + write on the conflict edge
    wr1(3, 1, PB);
    clr;
    rml_irf_global_tid = 3;
    rml_irf_old_agp = 3;
    rml_irf_new_agp = 3;
    rml_irf_swap_global = 1'b1;
    tick;                     // T0: preload commits; first swap P0
    ecl_irf_wen_w = 1'b1;
    ecl_irf_tid_m = 3;
    ecl_irf_rd_m = 1;
    byp_irf_rd_data_w = D1;
    tick;                     // T1: first save; second swap P0; write staged
    clr;
    tick;                     // T2: conflict edge: write D1 commits then X load
    $display("@%0d B2B_SWAP_WR_CONFLICT_ACTIVE=%h G=%h",
             cycle, dut.core.active_window[7'd97],
             dut.core.globals[{2'd3, 2'd3, 3'd1}]);
    tick;                     // T3: second load settles X
    $display("@%0d B2B_SWAP_WR_CONFLICT_AFTER=%h G=%h",
             cycle, dut.core.active_window[7'd97],
             dut.core.globals[{2'd3, 2'd3, 3'd1}]);

    // ----------------
    $display("TB_DONE collisions_observed=%0d", coll_observed);
    $finish(0);
  end

endmodule
