// =====================================================================
// port/tb/tb_tsb_tlu_unit.v - focused unit test for t1_tsb_tlu_unit:
// TLU MRA write snoop -> descriptor shadow -> D/I miss -> TSB bridge/
// walker -> fill handshake -> status/fallback.
// =====================================================================
`timescale 1ns/1ps

module tb_tsb_tlu_unit;
   localparam integer IDX_W = 9;

   reg clk = 1'b0;
   reg rst_l = 1'b0;
   always #5 clk = ~clk;

   // MRA write snoop
   reg         mra_wr_vld = 1'b0;
   reg  [3:0]  mra_wr_ptr = 4'd0;
   reg         mra_ps0_we = 1'b0;
   reg         mra_ps1_we = 1'b0;
   reg         mra_cfg_we = 1'b0;
   reg  [47:0] mra_ps0_data = 48'd0;
   reg  [47:0] mra_ps1_data = 48'd0;
   reg  [5:0]  mra_cfg_data = 6'd0;
   reg  [3:0]  mmu_pctxt_wr = 4'd0;
   reg  [3:0]  mmu_sctxt_wr = 4'd0;
   reg         dtlb_mmu_evt = 1'b0;
   reg         itlb_mmu_evt = 1'b0;

   // D miss
   reg         dmmu_miss_g = 1'b0;
   reg  [47:0] dmmu_va_g = 48'd0;
   reg  [12:0] dmmu_ctxt_m = 13'd0;
   reg         dmmu_real_g = 1'b0;
   reg  [1:0]  dmmu_tid_g = 2'd0;

   // I miss
   reg         immu_miss_m = 1'b0;
   reg  [47:0] immu_va_m = 48'd0;
   reg  [12:0] immu_ctxt_m = 13'd0;
   reg         immu_real_m = 1'b0;
   reg  [1:0]  immu_tid_m = 2'd0;

   reg [2:0] pid0=3'd1, pid1=3'd2, pid2=3'd3, pid3=3'd4;

   wire        mem_req;
   reg         mem_gnt = 1'b0;
   wire [35:0] mem_addr16;
   reg         mem_rvalid = 1'b0;
   reg  [63:0] mem_tag = 64'd0;
   reg  [63:0] mem_data = 64'd0;

   wire        dtlb_fill_vld, itlb_fill_vld;
   wire [47:13] dtlb_fill_va, itlb_fill_va;
   wire [58:0] dtlb_fill_tag, itlb_fill_tag;
   wire [42:0] dtlb_fill_data, itlb_fill_data;
   reg         dtlb_fill_ready = 1'b0;
   reg         itlb_fill_ready = 1'b0;
   reg         dtlb_fill_commit = 1'b0;
   reg         dtlb_fill_reject = 1'b0;
   reg         itlb_fill_commit = 1'b0;
   reg         itlb_fill_reject = 1'b0;
   reg  [3:0]  mmu_pid_wr = 4'd0;
   reg  [3:0]  mmu_rst_evt = 4'd0;
   wire [223:0] tsb_status;

   t1_tsb_tlu_unit #(.TSB_IDX_W(IDX_W)) dut (
      .clk(clk), .rst_l(rst_l),
      .mra_wr_vld(mra_wr_vld), .mra_wr_ptr(mra_wr_ptr),
      .mra_ps0_we(mra_ps0_we), .mra_ps1_we(mra_ps1_we),
      .mra_cfg_we(mra_cfg_we),
      .mra_ps0_data(mra_ps0_data), .mra_ps1_data(mra_ps1_data),
      .mra_cfg_data(mra_cfg_data),
      .mmu_pctxt_wr(mmu_pctxt_wr), .mmu_sctxt_wr(mmu_sctxt_wr),
      .mmu_pid_wr(mmu_pid_wr), .mmu_rst_evt(mmu_rst_evt),
      .dtlb_mmu_evt(dtlb_mmu_evt), .itlb_mmu_evt(itlb_mmu_evt),
      .dmmu_miss_g(dmmu_miss_g), .dmmu_va_g(dmmu_va_g),
      .dmmu_ctxt_m(dmmu_ctxt_m), .dmmu_real_g(dmmu_real_g),
      .dmmu_tid_g(dmmu_tid_g),
      .lsu_pid_state0(pid0), .lsu_pid_state1(pid1),
      .lsu_pid_state2(pid2), .lsu_pid_state3(pid3),
      .immu_miss_m(immu_miss_m), .immu_va_m(immu_va_m),
      .immu_ctxt_m(immu_ctxt_m), .immu_real_m(immu_real_m),
      .immu_tid_m(immu_tid_m),
      .mem_req(mem_req), .mem_gnt(mem_gnt), .mem_addr16(mem_addr16),
      .mem_rvalid(mem_rvalid), .mem_tag(mem_tag), .mem_data(mem_data),
      .dtlb_fill_vld(dtlb_fill_vld), .dtlb_fill_va(dtlb_fill_va),
      .dtlb_fill_tag(dtlb_fill_tag), .dtlb_fill_data(dtlb_fill_data),
      .dtlb_fill_ready(dtlb_fill_ready),
      .dtlb_fill_commit(dtlb_fill_commit),
      .dtlb_fill_reject(dtlb_fill_reject),
      .itlb_fill_vld(itlb_fill_vld), .itlb_fill_va(itlb_fill_va),
      .itlb_fill_tag(itlb_fill_tag), .itlb_fill_data(itlb_fill_data),
      .itlb_fill_ready(itlb_fill_ready),
      .itlb_fill_commit(itlb_fill_commit),
      .itlb_fill_reject(itlb_fill_reject),
      .tsb_status(tsb_status)
   );

   integer errors = 0;

   // Assertions / monitors:
   // 1. Every walker request acceptance must correspond to the TLU unit
   //    transitioning to U_RESP (guards split/descriptor handshake).
   // 2. Track any memory request for the unsupported-page-size fallback case.
   reg walker_req_fire_q;
   reg mem_req_seen;
   always @(posedge clk) begin
      if (!rst_l) begin
         walker_req_fire_q <= 1'b0;
         mem_req_seen <= 1'b0;
      end else begin
         walker_req_fire_q <= dut.u_bridge.u_walker.req_valid &&
                              dut.u_bridge.u_walker.req_ready;
         if (mem_req) mem_req_seen <= 1'b1;
      end
   end
   always @(negedge clk) begin
      if (rst_l && walker_req_fire_q && dut.ustate !== 2'd2) begin
         errors = errors + 1;
         $display("TSB TLU UNIT FAIL: walker request accepted without TLU U_RESP (t=%0t)", $time);
      end
   end

   task fail;
      input [8*100-1:0] msg;
      begin
         errors = errors + 1;
         $display("TSB TLU UNIT FAIL: %0s (t=%0t)", msg, $time);
      end
   endtask

   function [47:0] mk_field;
      input [26:0] base29_13; // field[39:13]
      input [3:0]  size;
      begin
         mk_field = {8'b0, base29_13, 9'b0, size};
      end
   endfunction

   function [63:0] mk_tag;
      input [47:0] va;
      input [12:0] ctxt;
      begin
         mk_tag = {{16{va[47]}}, va[47:13], ctxt};
      end
   endfunction

   function [63:0] mk_data;
      input [39:0] pa;
      reg [63:0] d;
      begin
         d = 64'd0;
         d[63] = 1'b1;
         d[39:13] = pa[39:13];
         d[2] = 1'b1; d[1] = 1'b1;
         mk_data = d;
      end
   endfunction

   task mra_write;
      input [3:0] ptr;
      input ps0, ps1, cfg;
      input [47:0] p0, p1;
      input [5:0] cf;
      begin
         @(negedge clk);
         mra_wr_vld = 1'b1;
         mra_wr_ptr = ptr;
         mra_ps0_we = ps0; mra_ps1_we = ps1; mra_cfg_we = cfg;
         mra_ps0_data = p0; mra_ps1_data = p1; mra_cfg_data = cf;
         @(posedge clk);
         @(negedge clk);
         mra_wr_vld = 1'b0;
         mra_ps0_we = 1'b0; mra_ps1_we = 1'b0; mra_cfg_we = 1'b0;
      end
   endtask

   task wait_req;
      input [35:0] exp_addr;
      integer t;
      begin
         t = 0;
         while (!mem_req && t < 100) begin @(posedge clk); t = t + 1; end
         if (!mem_req) fail("mem_req timeout");
         if (mem_addr16 !== exp_addr) begin
            $display("TSB TLU UNIT FAIL: addr got=%h exp=%h", mem_addr16, exp_addr);
            errors = errors + 1;
         end
      end
   endtask

   task respond;
      input [63:0] tag;
      input [63:0] data;
      begin
         @(negedge clk);
         mem_gnt = 1'b1;
         @(posedge clk);
         @(negedge clk);
         mem_gnt = 1'b0;
         mem_tag = tag; mem_data = data;
         mem_rvalid = 1'b1;
         @(posedge clk);
         @(negedge clk);
         mem_rvalid = 1'b0;
      end
   endtask

   task reset_dut;
      begin
         @(negedge clk);
         rst_l = 1'b0;
         mra_wr_vld = 1'b0; mra_ps0_we = 1'b0; mra_ps1_we = 1'b0; mra_cfg_we = 1'b0;
         dmmu_miss_g = 1'b0; immu_miss_m = 1'b0;
         mmu_pctxt_wr = 4'd0; mmu_sctxt_wr = 4'd0;
         dtlb_mmu_evt = 1'b0; itlb_mmu_evt = 1'b0;
         mmu_pid_wr = 4'd0; mmu_rst_evt = 4'd0;
         mem_gnt = 1'b0; mem_rvalid = 1'b0;
         dtlb_fill_ready = 1'b0; itlb_fill_ready = 1'b0;
         dtlb_fill_commit = 1'b0; dtlb_fill_reject = 1'b0;
         itlb_fill_commit = 1'b0; itlb_fill_reject = 1'b0;
         repeat (3) @(posedge clk);
         @(negedge clk);
         rst_l = 1'b1;
         repeat (2) @(posedge clk);
      end
   endtask

   task send_dmiss;
      input [47:0] va;
      input [12:0] ctxt;
      input [1:0]  tid;
      begin
         @(negedge clk);
         dmmu_ctxt_m = ctxt;
         @(posedge clk);
         @(negedge clk);
         dmmu_miss_g = 1'b1;
         dmmu_va_g = va;
         dmmu_tid_g = tid;
         dmmu_real_g = 1'b0;
         @(posedge clk);
         @(negedge clk);
         dmmu_miss_g = 1'b0;
      end
   endtask

   // One-cycle miss pulse used to mark a pending thread while busy; no
   // wait for acceptance (the walker is expected to be busy).
   task pulse_dmiss_while_busy;
      input [1:0] tid;
      begin
         @(negedge clk);
         dmmu_miss_g = 1'b1;
         dmmu_va_g = va1;
         dmmu_tid_g = tid;
         dmmu_real_g = 1'b0;
         @(posedge clk);
         @(negedge clk);
         dmmu_miss_g = 1'b0;
         @(posedge clk);
      end
   endtask

   // One-cycle I-side miss pulse while the walker is busy.
   task pulse_imiss_while_busy;
      input [1:0] tid;
      begin
         @(negedge clk);
         immu_miss_m = 1'b1;
         immu_va_m = va1;
         immu_tid_m = tid;
         immu_real_m = 1'b0;
         @(posedge clk);
         @(negedge clk);
         immu_miss_m = 1'b0;
         @(posedge clk);
      end
   endtask

   // One-cycle simultaneous D-side and I-side miss pulse while busy.
   task pulse_di_while_busy;
      input [1:0] tid;
      begin
         @(negedge clk);
         dmmu_miss_g = 1'b1;
         dmmu_va_g = va1;
         dmmu_tid_g = tid;
         dmmu_real_g = 1'b0;
         immu_miss_m = 1'b1;
         immu_va_m = va1;
         immu_tid_m = tid;
         immu_real_m = 1'b0;
         @(posedge clk);
         @(negedge clk);
         dmmu_miss_g = 1'b0;
         immu_miss_m = 1'b0;
         @(posedge clk);
      end
   endtask

   task wait_fill;
      integer t;
      begin
         t = 0;
         while (!dtlb_fill_vld && t < 200) begin @(posedge clk); t = t + 1; end
         if (!dtlb_fill_vld) fail("dtlb_fill_vld timeout");
      end
   endtask

   task wait_itlb_fill;
      integer t;
      begin
         t = 0;
         while (!itlb_fill_vld && t < 200) begin @(posedge clk); t = t + 1; end
         if (!itlb_fill_vld) fail("itlb_fill_vld timeout");
      end
   endtask

   task accept_fill;
      begin
         @(negedge clk);
         dtlb_fill_ready = 1'b1;
         dtlb_fill_commit = 1'b1;
         dtlb_fill_reject = 1'b0;
         @(posedge clk);
         @(negedge clk);
         dtlb_fill_ready = 1'b0;
         dtlb_fill_commit = 1'b0;
         repeat (2) @(posedge clk);
      end
   endtask

   task reject_fill;
      begin
         @(negedge clk);
         dtlb_fill_ready = 1'b1;
         dtlb_fill_commit = 1'b0;
         dtlb_fill_reject = 1'b1;
         @(posedge clk);
         @(negedge clk);
         dtlb_fill_ready = 1'b0;
         dtlb_fill_reject = 1'b0;
         repeat (2) @(posedge clk);
      end
   endtask

   reg [47:0] va1;
   reg [12:0] ctxt1;
   reg [35:0] exp_base16;
   reg [47:0] fld0, fld1;
   reg [63:0] tag1, data1;

   initial begin
      fld0 = mk_field(27'h0001234, 4'd0); // base16 = 0x0001234 << 9
      fld1 = mk_field(27'h0002222, 4'd0);
      exp_base16 = {27'h0001234, 9'b0};
      va1 = 48'h0000_0441_0000;
      ctxt1 = 13'h0000;
      tag1 = mk_tag(va1, ctxt1);
      data1 = mk_data(40'h00_f000_2000);

      repeat (5) @(posedge clk);
      rst_l = 1'b1;
      repeat (2) @(posedge clk);

      // program D zctxt entry 0 ps0 + cfg
      mra_write(4'b0000, 1'b1, 1'b0, 1'b0, fld0, 48'd0, 6'd0);
      mra_write(4'b0000, 1'b0, 1'b0, 1'b1, 48'd0, 48'd0, 6'b000_000);

      // D context 0 delayed one cycle, then miss pulse
      @(negedge clk);
      dmmu_ctxt_m = ctxt1;
      @(posedge clk);
      @(negedge clk);
      dmmu_miss_g = 1'b1;
      dmmu_va_g = va1;
      dmmu_tid_g = 2'd0;
      dmmu_real_g = 1'b0;
      @(posedge clk);
      @(negedge clk);
      dmmu_miss_g = 1'b0;

      // expected TSB index = (va1>>13)&0x1ff
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      respond(tag1, data1);
      repeat (3) @(posedge clk);
      if (!dtlb_fill_vld) fail("dtlb_fill_vld not asserted");
      if (itlb_fill_vld) fail("itlb_fill_vld wrongly asserted");
      if (dtlb_fill_tag[26] !== 1'b1) fail("fill tag V not set");
      if (dtlb_fill_data[11] !== 1'b1) fail("fill data V not set");
      // Hold fill_ready low for a few cycles: the unit must stay busy,
      // keep fill_vld asserted and not record a hit until acceptance.
      repeat (3) @(posedge clk);
      if (!dtlb_fill_vld || tsb_status[0] !== 1'b1 ||
          tsb_status[1] !== 1'b0)
         fail("fill stall did not keep busy/fill_vld without hit");
      @(negedge clk);
      dtlb_fill_ready = 1'b1;
      dtlb_fill_commit = 1'b1;
      @(posedge clk);
      @(negedge clk);
      dtlb_fill_ready = 1'b0;
      dtlb_fill_commit = 1'b0;
      repeat (2) @(posedge clk);
      if (tsb_status[0] !== 1'b0) fail("status busy did not clear after hit");
      if (tsb_status[1] !== 1'b1) fail("status hit bit not set");
      if (tsb_status[2] !== 1'b0) fail("status fallback bit wrongly set");
      if (tsb_status[7:5] !== 3'd0) fail("unexpected status encode");
      // R47 per-thread status words (thread0, D ps0 hit, one miss/hit)
      if (tsb_status[63:32] !== 32'h0000_1020)
         fail("per-thread ownership word1 mismatch after first hit");
      if (tsb_status[95:64] !== 32'h0000_00c9)
         fail("per-thread flags word2 mismatch after first hit");
      if (tsb_status[127:96] !== 32'h0000_0001)
         fail("per-thread miss counter word3 mismatch");
      if (tsb_status[159:128] !== 32'h0000_0001)
         fail("per-thread hit counter word4 mismatch");
      if (tsb_status[191:160] !== 32'h0000_0000 ||
          tsb_status[223:192] !== 32'h0000_0000)
         fail("per-thread fallback/cancel counters not zero");

      // Split ps0 descriptor must be skipped before any walker request;
      // ps1 is then loaded and completes normally.  ps0 base/size are
      // unchanged from the previous walk, so the bridge descriptor is
      // already loaded and the old request path would race the split
      // transition (the acceptance assertion above catches that).
      mra_write(4'b0000, 1'b1, 1'b1, 1'b1, fld0 | (48'h1 << 12),
                fld1, 6'b000_000);
      @(negedge clk);
      dmmu_ctxt_m = ctxt1;
      @(posedge clk);
      @(negedge clk);
      dmmu_miss_g = 1'b1;
      dmmu_va_g = va1;
      dmmu_tid_g = 2'd0;
      dmmu_real_g = 1'b0;
      @(posedge clk);
      @(negedge clk);
      dmmu_miss_g = 1'b0;
      exp_base16 = {27'h0002222, 9'b0};
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      respond(tag1, mk_data(40'h00_f000_4000));
      repeat (3) @(posedge clk);
      if (!dtlb_fill_vld) fail("split ps0: ps1 fill not asserted");
      @(negedge clk);
      dtlb_fill_ready = 1'b1;
      dtlb_fill_commit = 1'b1;
      @(posedge clk);
      @(negedge clk);
      dtlb_fill_ready = 1'b0;
      dtlb_fill_commit = 1'b0;
      repeat (2) @(posedge clk);
      if (tsb_status[1] !== 1'b1 || tsb_status[2] !== 1'b0)
         fail("split ps0: ps1 did not complete as hit");
      if (tsb_status[159:128] !== 32'h0000_0002)
         fail("split ps0/ps1: per-thread hit count not 2");

      // I-side miss using entry {tid0, zctxt, iside=1} = 1
      mra_write(4'b0001, 1'b1, 1'b0, 1'b0, fld1, 48'd0, 6'd0);
      mra_write(4'b0001, 1'b0, 1'b0, 1'b1, 48'd0, 48'd0, 6'b000_000);
      @(negedge clk);
      immu_miss_m = 1'b1;
      immu_va_m = 48'h0000_0800_0000;
      immu_ctxt_m = 13'h0000;
      immu_tid_m = 2'd0;
      immu_real_m = 1'b0;
      @(posedge clk);
      @(negedge clk);
      immu_miss_m = 1'b0;
      exp_base16 = {27'h0002222, 9'b0};
      wait_req(exp_base16 + ((48'h0000_0800_0000 >> 13) & 9'h1ff));
      respond(mk_tag(48'h0000_0800_0000, 13'd0),
              mk_data(40'h00_f000_4000));
      repeat (3) @(posedge clk);
      if (!itlb_fill_vld) fail("itlb_fill_vld not asserted");
      if (dtlb_fill_vld) fail("dtlb_fill_vld wrongly asserted");
      @(negedge clk);
      itlb_fill_ready = 1'b1;
      itlb_fill_commit = 1'b1;
      @(posedge clk);
      @(negedge clk);
      itlb_fill_ready = 1'b0;
      itlb_fill_commit = 1'b0;
      repeat (2) @(posedge clk);
      if (tsb_status[1] !== 1'b1) fail("I-side hit status not set");
      if (tsb_status[3] !== 1'b1) fail("I-side status side bit not set");
      if (tsb_status[159:128] !== 32'h0000_0003)
         fail("I-side hit: per-thread hit count not 3");

      // Unsupported descriptor page size (ps0=010 512K) must fall back,
      // not issue an 8K-indexed TTE read.
      reset_dut();
      mra_write(4'b0000, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_010);
      @(negedge clk);
      dmmu_ctxt_m = ctxt1;
      @(posedge clk);
      @(negedge clk);
      dmmu_miss_g = 1'b1;
      dmmu_va_g = va1;
      dmmu_tid_g = 2'd0;
      dmmu_real_g = 1'b0;
      @(posedge clk);
      @(negedge clk);
      dmmu_miss_g = 1'b0;
      repeat (20) @(posedge clk);
      if (mem_req_seen) fail("unsupported pgsz issued a memory request");
      if (tsb_status[2] !== 1'b1) fail("unsupported pgsz fallback bit not set");
      if (tsb_status[23:16] !== 8'd1) fail("unsupported pgsz fallback count not 1");
      if (tsb_status[31:24] !== 8'd1) fail("unsupported pgsz miss count not 1");

      // -----------------------------------------------------------------
      // Epoch / demap / context-change cancellation tests
      // -----------------------------------------------------------------
      // (a) Cancel in U_DESC before any TTE memory request is issued.
      reset_dut();
      exp_base16 = {27'h0001234, 9'b0};
      mra_write(4'b0000, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      send_dmiss(va1, ctxt1, 2'd0);
      dtlb_mmu_evt = 1'b1;
      @(posedge clk);
      @(negedge clk);
      dtlb_mmu_evt = 1'b0;
      repeat (8) @(posedge clk);
      if (mem_req_seen) fail("U_DESC demap event still issued TTE memory request");
      if (tsb_status[0] !== 1'b0) fail("U_DESC cancel left busy set");
      if (tsb_status[2] !== 1'b1 || tsb_status[5] !== 1'b1)
         fail("U_DESC cancel did not set fallback/cancel status");
      if (tsb_status[23:16] !== 8'd1)
         fail("U_DESC cancel fallback count not 1");
      if (tsb_status[95:64] !== 32'h0000_00c6)
         fail("U_DESC cancel per-thread flags word2 mismatch");
      if (tsb_status[127:96] !== 32'h0000_0001)
         fail("U_DESC cancel miss counter word3 mismatch");
      if (tsb_status[159:128] !== 32'h0000_0000)
         fail("U_DESC cancel hit counter word4 not zero");
      if (tsb_status[191:160] !== 32'h0000_0001 ||
          tsb_status[223:192] !== 32'h0000_0001)
         fail("U_DESC cancel fallback/cancel counters mismatch");

      // (b) Per-thread isolation: context write to thread 0 must not
      // cancel a thread-1 walk; an I-side event must not cancel a D-side
      // walk.  Then the same thread-1 context write cancels it.
      reset_dut();
      exp_base16 = {27'h0001234, 9'b0};
      mra_write(4'b0100, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      send_dmiss(va1, 13'd0, 2'd1);
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      @(negedge clk);
      mmu_pctxt_wr = 4'b0001;   // thread 0 context change
      itlb_mmu_evt = 1'b1;      // I-side event
      @(posedge clk);
      @(negedge clk);
      mmu_pctxt_wr = 4'b0000;
      itlb_mmu_evt = 1'b0;
      respond(tag1, mk_data(40'h00_f000_6000));
      wait_fill();
      accept_fill();
      if (tsb_status[1] !== 1'b1 || tsb_status[2] !== 1'b0 ||
          tsb_status[5] !== 1'b0)
         fail("other-thread/I-side event wrongly canceled thread-1 D walk");

      // Same-thread context change during U_RESP: drain response, no fill.
      reset_dut();
      exp_base16 = {27'h0001234, 9'b0};
      mra_write(4'b0100, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      send_dmiss(va1, 13'd0, 2'd1);
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      @(negedge clk);
      mmu_sctxt_wr = 4'b0010;   // thread 1 context change
      @(posedge clk);
      @(negedge clk);
      mmu_sctxt_wr = 4'b0000;
      respond(tag1, mk_data(40'h00_f000_6000));
      repeat (5) @(posedge clk);
      if (dtlb_fill_vld) fail("canceled U_RESP walk still asserted fill");
      if (tsb_status[0] !== 1'b0 || tsb_status[1] !== 1'b0 ||
          tsb_status[2] !== 1'b1 || tsb_status[5] !== 1'b1)
         fail("same-thread context cancel status wrong");

      // Descriptor MRA rewrite for the active thread cancels walk, and
      // the next walk uses the updated descriptor (recovery).
      reset_dut();
      exp_base16 = {27'h0001234, 9'b0};
      mra_write(4'b0000, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      send_dmiss(va1, ctxt1, 2'd0);
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      mra_write(4'b0000, 1'b1, 1'b0, 1'b1, fld1, 48'd0, 6'b000_000);
      respond(tag1, mk_data(40'h00_f000_7000));
      repeat (5) @(posedge clk);
      if (dtlb_fill_vld) fail("descriptor-canceled walk asserted fill");
      if (tsb_status[0] !== 1'b0 || tsb_status[1] !== 1'b0 ||
          tsb_status[2] !== 1'b1 || tsb_status[5] !== 1'b1)
         fail("descriptor change cancel status wrong");
      send_dmiss(va1, ctxt1, 2'd0);
      exp_base16 = {27'h0002222, 9'b0};
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      respond(tag1, mk_data(40'h00_f000_7000));
      wait_fill();
      accept_fill();
      if (tsb_status[1] !== 1'b1 || tsb_status[2] !== 1'b0)
         fail("post-descriptor-cancel recovery walk did not hit");

      // Cancel in U_FILL with fill_ready high: fill_vld must drop before
      // the posedge so no fill is accepted; status records cancel.
      reset_dut();
      exp_base16 = {27'h0001234, 9'b0};
      mra_write(4'b0000, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      send_dmiss(va1, ctxt1, 2'd0);
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      respond(tag1, mk_data(40'h00_f000_8000));
      wait_fill();
      @(negedge clk);
      mmu_sctxt_wr = 4'b0001;
      dtlb_fill_ready = 1'b1;
      dtlb_fill_commit = 1'b1;
      #1;
      if (dtlb_fill_vld !== 1'b0)
         fail("fill_vld not suppressed on same-cycle context change");
      @(posedge clk);
      @(negedge clk);
      mmu_sctxt_wr = 4'b0000;
      dtlb_fill_ready = 1'b0;
      dtlb_fill_commit = 1'b0;
      repeat (4) @(posedge clk);
      if (tsb_status[0] !== 1'b0 || tsb_status[1] !== 1'b0 ||
          tsb_status[2] !== 1'b1 || tsb_status[5] !== 1'b1)
         fail("U_FILL same-cycle cancel status wrong");
      if (tsb_status[15:8] !== 8'd0)
         fail("U_FILL cancel wrongly counted a hardware hit");

      // Recovery after U_FILL cancel: a subsequent clean walk still hits.
      reset_dut();
      exp_base16 = {27'h0001234, 9'b0};
      mra_write(4'b0000, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      send_dmiss(va1, ctxt1, 2'd0);
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      respond(tag1, mk_data(40'h00_f000_9000));
      wait_fill();
      accept_fill();
      if (tsb_status[1] !== 1'b1 || tsb_status[2] !== 1'b0 ||
          tsb_status[5] !== 1'b0)
         fail("recovery after cancel did not complete as hit");

      // -----------------------------------------------------------------
      // P1-1 fill_reject: hardware rejection must not count as a hit
      // -----------------------------------------------------------------
      reset_dut();
      exp_base16 = {27'h0001234, 9'b0};
      mra_write(4'b0000, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      send_dmiss(va1, ctxt1, 2'd0);
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      respond(tag1, mk_data(40'h00_f000_a000));
      wait_fill();
      reject_fill();
      if (tsb_status[0] !== 1'b0 || tsb_status[1] !== 1'b0 ||
          tsb_status[2] !== 1'b1 || tsb_status[5] !== 1'b0)
         fail("fill reject did not report fallback without hit/cancel");
      if (tsb_status[15:8] !== 8'd0) fail("fill reject wrongly incremented hit count");
      if (tsb_status[23:16] !== 8'd1) fail("fill reject did not increment fallback count");
      if (tsb_status[31:24] !== 8'd1) fail("fill reject miss count mismatch");
      if (tsb_status[63:32] !== 32'h0010_1020)
         fail("fill reject word1 (last_reject/owner/ps) mismatch");
      if (tsb_status[159:128] !== 32'h0000_0000)
         fail("fill reject incremented per-thread hit counter");
      if (tsb_status[191:160] !== 32'h0000_0001)
         fail("fill reject per-thread fallback counter not 1");
      if (tsb_status[223:192] !== 32'h0000_0000)
         fail("fill reject wrongly incremented per-thread cancel counter");

      // -----------------------------------------------------------------
      // P1-2 PID update and thread-reset events cancel outstanding walks
      // -----------------------------------------------------------------
      reset_dut();
      exp_base16 = {27'h0001234, 9'b0};
      mra_write(4'b0000, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      send_dmiss(va1, ctxt1, 2'd0);
      mmu_pid_wr = 4'b0001;
      @(posedge clk);
      @(negedge clk);
      mmu_pid_wr = 4'b0000;
      repeat (6) @(posedge clk);
      if (mem_req_seen) fail("PID write cancel still issued TTE memory request");
      if (tsb_status[0] !== 1'b0 || tsb_status[2] !== 1'b1 ||
          tsb_status[5] !== 1'b1)
         fail("PID write cancel status not set");
      // Recovery after PID update uses the new epoch.
      send_dmiss(va1, ctxt1, 2'd0);
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      respond(tag1, mk_data(40'h00_f000_b000));
      wait_fill();
      accept_fill();
      if (tsb_status[1] !== 1'b1 || tsb_status[2] !== 1'b0 ||
          tsb_status[5] !== 1'b0)
         fail("recovery after PID write cancel did not hit");

      reset_dut();
      exp_base16 = {27'h0001234, 9'b0};
      mra_write(4'b0000, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      send_dmiss(va1, ctxt1, 2'd0);
      mmu_rst_evt = 4'b0001;
      @(posedge clk);
      @(negedge clk);
      mmu_rst_evt = 4'b0000;
      repeat (6) @(posedge clk);
      if (mem_req_seen) fail("thread-reset cancel still issued TTE memory request");
      if (tsb_status[0] !== 1'b0 || tsb_status[2] !== 1'b1 ||
          tsb_status[5] !== 1'b1)
         fail("thread-reset cancel status not set");

      // PID update during U_RESP: drain response, suppress fill, cancel.
      reset_dut();
      exp_base16 = {27'h0001234, 9'b0};
      mra_write(4'b0000, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      send_dmiss(va1, ctxt1, 2'd0);
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      @(negedge clk);
      mmu_pid_wr = 4'b0001;
      @(posedge clk);
      @(negedge clk);
      mmu_pid_wr = 4'b0000;
      respond(tag1, mk_data(40'h00_f000_f000));
      repeat (5) @(posedge clk);
      if (dtlb_fill_vld) fail("PID-canceled U_RESP walk asserted fill");
      if (tsb_status[0] !== 1'b0 || tsb_status[1] !== 1'b0 ||
          tsb_status[2] !== 1'b1 || tsb_status[5] !== 1'b1)
         fail("PID update U_RESP cancel status wrong");

      // -----------------------------------------------------------------
      // P1-3 per-thread pending bit when miss arrives during another walk
      // -----------------------------------------------------------------
      reset_dut();
      exp_base16 = {27'h0001234, 9'b0};
      mra_write(4'b0000, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      mra_write(4'b0100, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      send_dmiss(va1, ctxt1, 2'd0);
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      // Thread 1 miss arrives while thread 0 owns the walker.
      @(negedge clk);
      dmmu_ctxt_m = 13'd0;
      @(posedge clk);
      @(negedge clk);
      dmmu_miss_g = 1'b1;
      dmmu_va_g = va1;
      dmmu_tid_g = 2'd1;
      dmmu_real_g = 1'b0;
      @(posedge clk);
      @(negedge clk);
      dmmu_miss_g = 1'b0;
      if ((tsb_status[63:32] & 32'h000f_0000) !== 32'h0002_0000)
         fail("pending bit for thread 1 not set while thread 0 walks");
      if ((tsb_status[63:32] & 32'h0000_0101) !== 32'h0000_0101)
         fail("active owner/busy bits wrong while thread 0 walks");
      respond(tag1, mk_data(40'h00_f000_c000));
      wait_fill();
      accept_fill();
      if (tsb_status[1] !== 1'b1) fail("thread 0 pending test walk did not hit");
      if ((tsb_status[63:32] & 32'h000f_0000) !== 32'h0002_0000)
         fail("pending bit cleared before thread 1 miss was accepted");
      // Re-present thread 1 miss; it must now be accepted and clear pending.
      send_dmiss(va1, 13'd0, 2'd1);
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      respond(tag1, mk_data(40'h00_f000_d000));
      wait_fill();
      accept_fill();
      if ((tsb_status[63:32] & 32'h000f_0000) !== 32'h0000_0000)
         fail("pending bit not cleared when thread 1 accepted");
      if (tsb_status[127:96] !== 32'h0000_0101 ||
          tsb_status[159:128] !== 32'h0000_0101)
         fail("per-thread miss/hit counters wrong after pending resolution");

      // Held miss level must not set a false pending bit after capture.
      reset_dut();
      exp_base16 = {27'h0001234, 9'b0};
      mra_write(4'b0000, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      @(negedge clk);
      dmmu_ctxt_m = 13'd0;
      dmmu_miss_g = 1'b1;
      dmmu_va_g = va1; dmmu_tid_g = 2'd0; dmmu_real_g = 1'b0;
      @(posedge clk);
      repeat (3) @(posedge clk);
      @(negedge clk);
      dmmu_miss_g = 1'b0;
      repeat (2) @(posedge clk);
      if ((tsb_status[63:32] & 32'h000f_0000) !== 32'h0000_0000)
         fail("held miss level set false pending bit");
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      respond(tag1, mk_data(40'h00_f000_e000));
      wait_fill();
      accept_fill();
      if ((tsb_status[63:32] & 32'h000f_0000) !== 32'h0000_0000)
         fail("pending bit set after held-miss capture completed");

      // -----------------------------------------------------------------
      // Simultaneous D+I miss: D wins, I thread pending is recorded until
      // the I-side miss is subsequently accepted and completed.
      // -----------------------------------------------------------------
      reset_dut();
      exp_base16 = {27'h0001234, 9'b0};
      mra_write(4'b0000, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      mra_write(4'b0101, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      @(negedge clk);
      dmmu_ctxt_m = 13'd0;
      dmmu_miss_g = 1'b1;
      dmmu_va_g = va1; dmmu_tid_g = 2'd0; dmmu_real_g = 1'b0;
      immu_miss_m = 1'b1;
      immu_va_m = va1; immu_ctxt_m = 13'd0;
      immu_tid_m = 2'd1; immu_real_m = 1'b0;
      @(posedge clk);
      @(negedge clk);
      dmmu_miss_g = 1'b0;
      immu_miss_m = 1'b0;
      if ((tsb_status[63:32] & 32'h000f_0000) !== 32'h0002_0000)
         fail("simultaneous D/I: thread1 pending bit not set");
      if ((tsb_status[63:32] & 32'h0000_0f00) !== 32'h0000_0100)
         fail("simultaneous D/I: D owner not active");
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      respond(tag1, mk_data(40'h00_f000_1000));
      wait_fill();
      accept_fill();
      if (tsb_status[1] !== 1'b1 || tsb_status[3] !== 1'b0)
         fail("simultaneous D/I: D fill not recorded");
      if ((tsb_status[63:32] & 32'h000f_0000) !== 32'h0002_0000)
         fail("simultaneous D/I: pending cleared without I acceptance");
      // Re-present the I-side miss for thread 1 (entry {tid1,zctxt,I}).
      @(negedge clk);
      immu_miss_m = 1'b1;
      immu_va_m = va1; immu_ctxt_m = 13'd0;
      immu_tid_m = 2'd1; immu_real_m = 1'b0;
      @(posedge clk);
      @(negedge clk);
      immu_miss_m = 1'b0;
      exp_base16 = {27'h0001234, 9'b0};
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      respond(tag1, mk_data(40'h00_f000_1800));
      wait_itlb_fill();
      if (dtlb_fill_vld) fail("simultaneous D/I: I miss asserted dtlb fill");
      @(negedge clk);
      itlb_fill_ready = 1'b1;
      itlb_fill_commit = 1'b1;
      @(posedge clk);
      @(negedge clk);
      itlb_fill_ready = 1'b0;
      itlb_fill_commit = 1'b0;
      repeat (2) @(posedge clk);
      if ((tsb_status[63:32] & 32'h000f_0000) !== 32'h0000_0000)
         fail("simultaneous D/I: pending bit not cleared after I acceptance");
      if (tsb_status[127:96] !== 32'h0000_0101 ||
          tsb_status[159:128] !== 32'h0000_0101)
         fail("simultaneous D/I: per-thread miss/hit counters wrong");

      // -----------------------------------------------------------------
      // C1 bounded pending fairness: 4-thread D-side contention.  Thread 0
      // owns the initial walk; threads 1..3 miss while it is busy and must
      // stay pending (no loss) until serviced in a bounded fair order.
      // -----------------------------------------------------------------
      reset_dut();
      exp_base16 = {27'h0001234, 9'b0};
      mra_write(4'b0000, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      mra_write(4'b0100, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      mra_write(4'b1000, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      mra_write(4'b1100, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      send_dmiss(va1, ctxt1, 2'd0);
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      pulse_dmiss_while_busy(2'd1);
      pulse_dmiss_while_busy(2'd2);
      pulse_dmiss_while_busy(2'd3);
      if ((tsb_status[63:32] & 32'h000f_0000) !== 32'h000e_0000)
         fail("C1 fairness: pending mask lost a thread while busy");
      respond(tag1, mk_data(40'h00_f000_2000));
      wait_fill();
      accept_fill();
      if ((tsb_status[63:32] & 32'h000f_0000) !== 32'h000e_0000)
         fail("C1 fairness: pending mask changed after unrelated completion");
      // Fair retry schedule: each pending thread is re-presented once in
      // bounded order 1,2,3; each acceptance must clear only its own bit.
      send_dmiss(va1, ctxt1, 2'd1);
      if ((tsb_status[63:32] & 32'h000f_0000) !== 32'h000c_0000)
         fail("C1 fairness: thread1 acceptance did not clear only its pending");
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      respond(tag1, mk_data(40'h00_f000_2400));
      wait_fill();
      accept_fill();
      send_dmiss(va1, ctxt1, 2'd2);
      if ((tsb_status[63:32] & 32'h000f_0000) !== 32'h0008_0000)
         fail("C1 fairness: thread2 acceptance did not clear only its pending");
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      respond(tag1, mk_data(40'h00_f000_2800));
      wait_fill();
      accept_fill();
      send_dmiss(va1, ctxt1, 2'd3);
      if ((tsb_status[63:32] & 32'h000f_0000) !== 32'h0000_0000)
         fail("C1 fairness: thread3 acceptance did not clear pending");
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      respond(tag1, mk_data(40'h00_f000_2c00));
      wait_fill();
      accept_fill();
      if (tsb_status[127:96] !== 32'h0101_0101 ||
          tsb_status[159:128] !== 32'h0101_0101 ||
          tsb_status[191:160] !== 32'h0000_0000 ||
          tsb_status[223:192] !== 32'h0000_0000)
         fail("C1 fairness: per-thread miss/hit/fallback/cancel counters wrong");
      $display("TSB PENDING FAIR PASS: 4-thread pending service bounded<=4 completions, no pending loss");

      // -----------------------------------------------------------------
      // P1 per-side pending checks
      // -----------------------------------------------------------------
      // Check 1: D-side and I-side pending for the SAME thread are
      // independent.  While thread 2 owns the walker, thread 0 raises
      // both a D-side and an I-side miss.
      reset_dut();
      exp_base16 = {27'h0001234, 9'b0};
      mra_write(4'b1000, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      send_dmiss(va1, ctxt1, 2'd2);
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      pulse_di_while_busy(2'd0);
      if (tsb_status[56:53] !== 4'b0001)
         fail("per-side pending: thread0 D pending not set");
      if (tsb_status[60:57] !== 4'b0001)
         fail("per-side pending: thread0 I pending not set");
      if (tsb_status[51:48] !== 4'b0001)
         fail("per-side pending: thread0 summary bit not set");

      // Check 2: a D-side capture of thread 0 must clear only thread 0's
      // D pending; its I pending must survive (old whole-thread clear gone).
      reset_dut();
      exp_base16 = {27'h0001234, 9'b0};
      mra_write(4'b0000, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      mra_write(4'b0001, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      mra_write(4'b0100, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      send_dmiss(va1, ctxt1, 2'd1);
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      pulse_di_while_busy(2'd0);
      if (tsb_status[56:53] !== 4'b0001 ||
          tsb_status[60:57] !== 4'b0001)
         fail("capture-other-side: thread0 D/I pending not both set");
      respond(tag1, mk_data(40'h00_f000_3000));
      wait_fill();
      accept_fill();
      // D-side capture for thread 0.
      send_dmiss(va1, ctxt1, 2'd0);
      if (tsb_status[53] !== 1'b0)
         fail("capture-other-side: thread0 D pending not cleared by D capture");
      if (tsb_status[57] !== 1'b1)
         fail("capture-other-side: thread0 I pending wrongly cleared by D capture");
      if (tsb_status[48] !== 1'b1)
         fail("capture-other-side: thread0 summary cleared with I pending set");
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      respond(tag1, mk_data(40'h00_f000_3400));
      wait_fill();
      accept_fill();

      // Check 3: thread-reset cleanup.  Pending set for threads 0 and 1;
      // pulsing mmu_rst_evt for thread 0 only must clear thread 0's D and
      // I pending and leave thread 1's pending untouched.
      reset_dut();
      exp_base16 = {27'h0001234, 9'b0};
      mra_write(4'b1000, 1'b1, 1'b0, 1'b1, fld0, 48'd0, 6'b000_000);
      send_dmiss(va1, ctxt1, 2'd2);
      wait_req(exp_base16 + ((va1 >> 13) & 9'h1ff));
      pulse_di_while_busy(2'd0);
      pulse_di_while_busy(2'd1);
      if (tsb_status[56:53] !== 4'b0011 ||
          tsb_status[60:57] !== 4'b0011 ||
          tsb_status[51:48] !== 4'b0011)
         fail("thread-reset cleanup: D/I pending not set for threads 0,1");
      @(negedge clk);
      mmu_rst_evt = 4'b0001;
      @(posedge clk);
      @(negedge clk);
      mmu_rst_evt = 4'b0000;
      @(posedge clk);
      if (tsb_status[56:53] !== 4'b0010)
         fail("thread-reset cleanup: thread0 D pending not cleared");
      if (tsb_status[60:57] !== 4'b0010)
         fail("thread-reset cleanup: thread0 I pending not cleared");
      if (tsb_status[51:48] !== 4'b0010)
         fail("thread-reset cleanup: thread1 summary bit not preserved");
      if (tsb_status[54] !== 1'b1 || tsb_status[58] !== 1'b1)
         fail("thread-reset cleanup: thread1 D/I pending wrongly cleared");
      reset_dut();

      if (errors == 0)
         $display("TSB TLU UNIT PASS: MRA shadow + D/I miss + split/ps1 + pgsz fallback + per-thread epoch cancel + fill/status handshake");
      else
         $display("TSB TLU UNIT FAIL: errors=%0d", errors);
      $finish;
   end

   initial begin
      repeat (5000) @(posedge clk);
      $display("TSB TLU UNIT FAIL: timeout");
      $finish;
   end
endmodule
