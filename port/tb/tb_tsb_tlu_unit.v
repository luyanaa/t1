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
   wire [5:0]  dtlb_fill_idx, itlb_fill_idx;
   wire [58:0] dtlb_fill_tag, itlb_fill_tag;
   wire [42:0] dtlb_fill_data, itlb_fill_data;
   reg         dtlb_fill_ready = 1'b0;
   reg         itlb_fill_ready = 1'b0;
   wire [31:0] tsb_status;

   t1_tsb_tlu_unit #(.TSB_IDX_W(IDX_W)) dut (
      .clk(clk), .rst_l(rst_l),
      .mra_wr_vld(mra_wr_vld), .mra_wr_ptr(mra_wr_ptr),
      .mra_ps0_we(mra_ps0_we), .mra_ps1_we(mra_ps1_we),
      .mra_cfg_we(mra_cfg_we),
      .mra_ps0_data(mra_ps0_data), .mra_ps1_data(mra_ps1_data),
      .mra_cfg_data(mra_cfg_data),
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
      .dtlb_fill_vld(dtlb_fill_vld), .dtlb_fill_idx(dtlb_fill_idx),
      .dtlb_fill_tag(dtlb_fill_tag), .dtlb_fill_data(dtlb_fill_data),
      .dtlb_fill_ready(dtlb_fill_ready),
      .itlb_fill_vld(itlb_fill_vld), .itlb_fill_idx(itlb_fill_idx),
      .itlb_fill_tag(itlb_fill_tag), .itlb_fill_data(itlb_fill_data),
      .itlb_fill_ready(itlb_fill_ready),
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
         mem_gnt = 1'b0; mem_rvalid = 1'b0;
         dtlb_fill_ready = 1'b0; itlb_fill_ready = 1'b0;
         repeat (3) @(posedge clk);
         @(negedge clk);
         rst_l = 1'b1;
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
      @(negedge clk);
      dtlb_fill_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      dtlb_fill_ready = 1'b0;
      repeat (2) @(posedge clk);
      if (tsb_status[0] !== 1'b0) fail("status busy did not clear after hit");
      if (tsb_status[1] !== 1'b1) fail("status hit bit not set");
      if (tsb_status[2] !== 1'b0) fail("status fallback bit wrongly set");
      if (tsb_status[7:5] !== 3'd0) fail("unexpected status encode");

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
      @(posedge clk);
      @(negedge clk);
      dtlb_fill_ready = 1'b0;
      repeat (2) @(posedge clk);
      if (tsb_status[1] !== 1'b1 || tsb_status[2] !== 1'b0)
         fail("split ps0: ps1 did not complete as hit");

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
      @(posedge clk);
      @(negedge clk);
      itlb_fill_ready = 1'b0;
      repeat (2) @(posedge clk);
      if (tsb_status[1] !== 1'b1) fail("I-side hit status not set");
      if (tsb_status[3] !== 1'b1) fail("I-side status side bit not set");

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

      if (errors == 0)
         $display("TSB TLU UNIT PASS: MRA shadow + D/I miss + split/ps1 + pgsz fallback + fill/status handshake");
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
