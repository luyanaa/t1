`timescale 1ns/1ps
// Golden behavior harness for bw_r_frf (unmodified RTL, active non-FPGA branch
// with -DRTL_L2_POR_INIT -DRTL_ANY_POR_INIT; RTL_FF_POR_INIT is NOT defined).
// 128 pairs x 39b even/odd halves stored in regfile[255:0] of 39b:
//   low/even  half index = {ctl_frf_addr[6:0], 1'b0}, enable wen[0],
//     data bits [38:0]   of dp_frf_data.
//   high/odd  half index = {ctl_frf_addr[6:0], 1'b1}, enable wen[1],
//     data bits [77:39]  of dp_frf_data.
// Read returns {regfile[{addr,1}], regfile[{addr,0}]}.
//
// Timing / behavior:
//   - All inputs (dp_frf_data and {addr,wen,ren}) capture in dff_s_por0 on
//     posedge rclk (sehold muxes the inputs back onto themselves).
//   - Write executes on the next posedge rclk from the captured d1 controls and
//     data (one-cycle latency, same posedge that registers read_data into
//     frf_dp_data).  Write is gated by ~ren_d1 and ~rst_tri_en_negedge.
//   - Read data is combinational from d1: ren_d1=0 -> 0; ren_d1=1 and any
//     wen_d1 -> all-X; else pair.  So a read+write request returns X and the
//     write is suppressed globally (including the other half).  With no
//     RTL_FF_POR_INIT the array has no POR clear (unwritten entries are X).
//   - rst_tri_en is sampled on negedge rclk (rst_tri_en_negedge) and gates
//     writes only, not reads.  There is no reset_l port.
module tb_t1mem_frf;

  localparam [38:0] H1 = 39'h123456789;
  localparam [38:0] L1 = 39'h23456789A;
  localparam [38:0] H2 = 39'h3456789AB;
  localparam [38:0] L2 = 39'h456789ABC;
  localparam [38:0] H3 = 39'h56789ABCD;
  localparam [38:0] L3 = 39'h6789ABCDE;
  localparam [38:0] H4 = 39'h789ABCDEF;
  localparam [38:0] L4 = 39'h09ABCDEF0;
  localparam [38:0] H5 = 39'h1ABCDEF01;
  localparam [38:0] L5 = 39'h2BCDEF012;

  localparam [77:0] D1 = {H1, L1};
  localparam [77:0] D2 = {H2, L2};
  localparam [77:0] D3 = {H3, L3};
  localparam [77:0] D4 = {H5, L5};
  localparam [77:0] PB = {H4, L4};

  localparam [6:0] A = 7'd3;
  localparam [6:0] B = 7'd7;
  localparam [6:0] C = 7'd10;
  localparam [6:0] E = 7'd12;
  localparam [6:0] F = 7'd20;

  reg rclk, si, se, sehold, rst_tri_en;
  reg [1:0]  ctl_frf_wen;
  reg        ctl_frf_ren;
  reg [77:0] dp_frf_data;
  reg [6:0]  ctl_frf_addr;

  wire       so;
  wire [77:0] frf_dp_data;

  integer cycle;
  integer coll_observed;

  bw_r_frf dut (
    .so(so),
    .frf_dp_data(frf_dp_data),
    .rclk(rclk), .si(si), .se(se), .sehold(sehold), .rst_tri_en(rst_tri_en),
    .ctl_frf_wen(ctl_frf_wen), .ctl_frf_ren(ctl_frf_ren),
    .dp_frf_data(dp_frf_data), .ctl_frf_addr(ctl_frf_addr)
  );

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
      ctl_frf_wen = 2'b00;
      ctl_frf_ren = 1'b0;
      ctl_frf_addr = 7'b0;
      dp_frf_data = 78'b0;
    end
  endtask

  task show;
    input [8*48-1:0] tag;
    input [31:0] extra;
    begin
      $display("@%0d %0s data=%h extra=%h", cycle, tag, frf_dp_data, extra);
    end
  endtask

  // Write request: captures at this tick's posedge; actual array write lands
  // on the next posedge (i.e. the next tick).
  task wr;
    input [6:0]  ad;
    input [1:0]  we;
    input [77:0] data;
    begin
      clr;
      ctl_frf_addr = ad;
      ctl_frf_wen = we;
      ctl_frf_ren = 1'b0;
      dp_frf_data = data;
      tick;
      ctl_frf_wen = 2'b00;
    end
  endtask

  // Read request + one extra tick to latch the registered response.
  task rd_show;
    input [6:0]  ad;
    input [8*48-1:0] tag;
    input [31:0] extra;
    begin
      clr;
      ctl_frf_addr = ad;
      ctl_frf_ren = 1'b1;
      tick;  // capture request at posedge
      clr;
      tick;  // output register captures combinational read_data from request
      show(tag, extra);
    end
  endtask

  // Read+write collision request (ren=1 and wen nonzero in same cycle).
  task coll_req_show;
    input [6:0]  ad;
    input [1:0]  we;
    input [77:0] data;
    input [8*48-1:0] tag;
    begin
      clr;
      ctl_frf_addr = ad;
      ctl_frf_wen = we;
      ctl_frf_ren = 1'b1;
      dp_frf_data = data;
      tick;  // capture request
      clr;
      tick;  // output captures X; write suppressed
      show(tag, 32'h0);
      coll_observed = coll_observed + 1;
    end
  endtask

  initial begin
    cycle = 0;
    coll_observed = 0;
    clr;
    rst_tri_en = 1'b0;
    sehold = 1'b0;
    se = 1'b0; si = 1'b0;
    rclk = 1'b0;
    tick;
    show("INIT_OUT_ZERO", 0);

    // ---- 1. Unwritten entry reads X, write/readback full pair
    rd_show(A, "UNWRITTEN_RD_X", 0);
    wr(A, 2'b11, D1);
    rd_show(A, "BASIC_WR_RD_A_D1", 0);
    wr(B, 2'b11, PB);
    rd_show(B, "BASIC_WR_RD_B_PB", 0);

    // ---- 2. Even/odd half structure and pair index mapping
    // low-only write to C: low half written, high remains X
    wr(C, 2'b01, D1);
    tick;                       // write lands on this posedge
    $display("@%0d HALF_LOW_ONLY lo[%0d]=%h hi[%0d]=%h",
             cycle, {C,1'b0}, dut.core.regfile[{C,1'b0}],
             {C,1'b1}, dut.core.regfile[{C,1'b1}]);
    // high-only write to C with D2: high H2 overwrites, low L1 preserved
    wr(C, 2'b10, D2);
    rd_show(C, "MASK_LOW_THEN_HIGH_PAIR", 0);
    $display("@%0d PAIR_INDEX_C lo[%0d]=%h hi[%0d]=%h",
             cycle, {C,1'b0}, dut.core.regfile[{C,1'b0}],
             {C,1'b1}, dut.core.regfile[{C,1'b1}]);
    // high-only first on F, then low-only
    wr(F, 2'b10, D3);
    tick;                       // write lands on this posedge
    $display("@%0d HALF_HIGH_ONLY_lo[%0d]=%h hi[%0d]=%h",
             cycle, {F,1'b0}, dut.core.regfile[{F,1'b0}],
             {F,1'b1}, dut.core.regfile[{F,1'b1}]);
    wr(F, 2'b01, PB);
    rd_show(F, "MASK_HIGH_THEN_LOW_PAIR", 0);
    // wen=00 writes nothing
    wr(C, 2'b00, D3);
    rd_show(C, "MASK_ZERO_UNCHANGED", 0);

    // ---- 3. Timing: request capture vs 1-cycle registered response and
    //         write landing on the next posedge
    // preload E=D1 and land
    wr(E, 2'b11, D1);
    tick;
    clr;
    ctl_frf_addr = B; ctl_frf_ren = 1'b1;
    tick;                       // posedge captures request B
    show("RD_REQ_CAPTURED_OUT_HOLDS_OLD", 0);
    clr;
    tick;                       // output captures read_data for B
    show("RD_RESPONSE_ONE_CYCLE_LATER_PB", 0);
    // write timing: capture write request, array still old after capture posedge
    clr;
    ctl_frf_addr = E; ctl_frf_wen = 2'b11; dp_frf_data = D2;
    tick;                       // posedge captures W into d1
    $display("@%0d WR_CAPTURE_ARRAY_STILL_OLD lo=%h hi=%h",
             cycle, dut.core.regfile[{E,1'b0}], dut.core.regfile[{E,1'b1}]);
    clr;
    tick;                       // next posedge write block lands D2; out=0
    $display("@%0d WR_LANDS_NEXT_POSEDGE lo=%h hi=%h out=%h",
             cycle, dut.core.regfile[{E,1'b0}], dut.core.regfile[{E,1'b1}], frf_dp_data);
    rd_show(E, "WR_TIMING_READBACK_D2", 0);

    // ---- 4. Write data captured at posedge (live change after capture ignored)
    wr(E, 2'b11, D1);
    rd_show(E, "WRDATA_PRE_D1", 0);
    clr;
    ctl_frf_addr = E; ctl_frf_wen = 2'b11; dp_frf_data = D3;
    tick;                       // capture D3
    dp_frf_data = D2;           // change live data after posedge
    clr;                        // also clear live controls after capture
    tick;                       // captured D3 lands
    $display("@%0d WRDATA_CAPTURED_LANDS_D3 lo=%h hi=%h",
             cycle, dut.core.regfile[{E,1'b0}], dut.core.regfile[{E,1'b1}]);
    rd_show(E, "WRDATA_LIVE_D2_IGNORED", 0);

    // ---- 5. Read+write collision: any ren&wen returns X, write suppressed
    wr(A, 2'b11, D1);
    wr(B, 2'b11, PB);
    rd_show(A, "COLL_PRE_A_D1", 0);
    coll_req_show(A, 2'b11, D2, "COLL_SAME_ADDR_BOTH_X");
    rd_show(A, "COLL_SAME_ADDR_READBACK_OLD_D1", 0);
    coll_req_show(A, 2'b01, D2, "COLL_LOW_HALF_REN_X");
    rd_show(A, "COLL_LOW_HALF_READBACK_OLD_D1", 0);
    coll_req_show(A, 2'b10, D3, "COLL_HIGH_HALF_REN_X");
    rd_show(A, "COLL_HIGH_HALF_READBACK_OLD_D1", 0);
    $display("@%0d COLL_BOTH_HALVES_UNCHANGED lo=%h hi=%h",
             cycle, dut.core.regfile[{A,1'b0}], dut.core.regfile[{A,1'b1}]);

    // Write-only request: read path returns 0 (not X, not write data), write
    // still lands on next posedge.
    clr;
    ctl_frf_addr = A; ctl_frf_wen = 2'b11; dp_frf_data = D3;
    tick;
    clr;
    tick;
    show("WR_ONLY_OUT_ZERO", 0);
    rd_show(A, "WR_ONLY_READBACK_D3", 0);

    // No read / no write: output 0 (not stale hold)
    clr;
    tick;
    show("IDLE_OUT_ZERO", 0);

    // ---- 6. rst_tri_en gates writes only (sampled on negedge rclk)
    wr(A, 2'b11, D1);
    rd_show(A, "TRI_PRE_A_D1", 0);
    rst_tri_en = 1'b1;
    clr;
    ctl_frf_addr = A; ctl_frf_wen = 2'b11; dp_frf_data = D2;
    tick;                       // capture; negedge samples tri=1
    clr;
    tick;                       // next posedge write suppressed
    rd_show(A, "TRI_HIGH_WR_SUPPRESSED_READBACK_D1", 0);
    // late assert after negedge: tri_neg still 0 so write is allowed
    rst_tri_en = 1'b0;
    clr; tick;                  // negedge samples tri_neg=0
    clr;
    ctl_frf_addr = A; ctl_frf_wen = 2'b11; dp_frf_data = D3;
    tick;                       // capture; negedge samples tri_neg=0
    clr;
    rst_tri_en = 1'b1;          // asserted after negedge, before posedge
    tick;                       // write allowed because ~rst_tri_en_negedge
    rd_show(A, "TRI_LATE_ASSERT_STILL_WRITES_D3", 0);
    rst_tri_en = 1'b0;
    tick; tick;                 // let tri_neg sample 0

    // ---- 7. sehold recirculates captured read/write controls and data
    wr(A, 2'b11, D1);
    wr(B, 2'b11, PB);
    tick;
    clr;
    ctl_frf_addr = A; ctl_frf_ren = 1'b1;
    tick;                       // capture read A into d1
    sehold = 1'b1;
    ctl_frf_addr = B; ctl_frf_ren = 1'b1; // live change to B ignored
    tick;
    show("SEHOLD_RD_HOLD_A_D1", 0);
    tick;
    show("SEHOLD_RD_HOLD_A_D1_2", 0);
    sehold = 1'b0;
    tick;                       // d1 still takes live B; output still A
    tick;                       // output now B
    show("SEHOLD_RD_RELEASE_B_PB", 0);
    clr;

    // sehold write: holds captured dest/data; live changes ignored
    wr(C, 2'b11, D1);
    wr(E, 2'b11, D2);
    rd_show(C, "SEHOLD_WR_PRE_C_D1", 0);
    clr;
    ctl_frf_addr = C; ctl_frf_wen = 2'b11; dp_frf_data = D3;
    tick;                       // capture C/D3
    sehold = 1'b1;
    ctl_frf_addr = E; ctl_frf_wen = 2'b11; dp_frf_data = D4; // ignored
    tick;                       // writes C=D3, recirculates C/D3
    $display("@%0d SEHOLD_WR_HELD_C_D3 E_UNCHANGED loC=%h loE=%h",
             cycle, dut.core.regfile[{C,1'b0}], dut.core.regfile[{E,1'b0}]);
    clr;                        // live clear ignored while sehold=1
    tick;                       // writes C=D3 again, recirculates
    sehold = 1'b0;
    clr;
    tick;                       // d1 captures idle; write old C/D3 idempotent
    tick;
    rd_show(C, "SEHOLD_WR_READBACK_C_D3", 0);
    rd_show(E, "SEHOLD_WR_E_KEPT_D2", 0);

    // ---- 8. No reset port; array has no POR clear and survives tri toggles
    rd_show(7'd30, "POR_UNWRITTEN_ADDR30_X", 0);
    rst_tri_en = 1'b1;
    tick;
    rd_show(A, "TRI_HIGH_READ_STILL_WORKS_A_D1", 0);
    rst_tri_en = 1'b0;
    tick; tick;
    rd_show(A, "TRI_RELEASE_STATE_PERSISTS_A_D1", 0);

    $display("TB_DONE collisions_observed=%0d", coll_observed);
    $finish(0);
  end

endmodule
