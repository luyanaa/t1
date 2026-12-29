// =====================================================================
// port/tb/tb_tsb_tlu_bridge.v - unit test for first single-outstanding
// TLU descriptor wiring (software context-config + TSB base/size ->
// t1_tsb_walker).
// =====================================================================
`timescale 1ns/1ps

module tb_tsb_tlu_bridge;
   localparam integer IDX_W = 9;
   localparam [35:0] BASE_A = 36'h123456780;
   localparam [35:0] BASE_B = 36'h0abcdef00;

   reg clk = 1'b0;
   reg rst_l = 1'b0;
   always #5 clk = ~clk;

   reg [5:0]  tlu_ctxt_cfg_w2 = 6'b000_001; // [2:0]=001, [5:3]=000
   reg        tlu_tsb_rd_ps0_sel = 1'b1;
   reg [47:13] tlu_tsb_base_w2_d1 = 48'h0;
   reg [3:0]  tlu_dtsb_size_w2 = 4'd0;
   reg [3:0]  tlu_itsb_size_w2 = 4'd1;

   reg        req_valid = 1'b0;
   wire       req_ready;
   reg [47:0] req_va = 48'd0;
   reg [12:0] req_ctxt = 13'd0;
   reg [2:0]  req_pid = 3'd0;
   reg        req_real = 1'b0;

   wire       mem_req;
   reg        mem_gnt = 1'b0;
   wire [35:0] mem_addr16;
   reg        mem_rvalid = 1'b0;
   reg [63:0] mem_tag = 64'd0;
   reg [63:0] mem_data = 64'd0;

   wire       rsp_valid;
   reg        rsp_ready = 1'b0;
   wire       rsp_hit;
   wire [58:0] rsp_tte_tag;
   wire [42:0] rsp_tte_data;
   wire       desc_supported;
   wire       desc_ready;
   wire       fallback;

   t1_tsb_tlu_bridge #(.TSB_IDX_W(IDX_W)) dut (
      .clk(clk), .rst_l(rst_l),
      .tlu_ctxt_cfg_w2(tlu_ctxt_cfg_w2),
      .tlu_tsb_rd_ps0_sel(tlu_tsb_rd_ps0_sel),
      .tlu_tsb_base_w2_d1(tlu_tsb_base_w2_d1),
      .tlu_dtsb_size_w2(tlu_dtsb_size_w2),
      .tlu_itsb_size_w2(tlu_itsb_size_w2),
      .req_valid(req_valid), .req_ready(req_ready),
      .req_va(req_va), .req_ctxt(req_ctxt), .req_pid(req_pid),
      .req_real(req_real),
      .mem_req(mem_req), .mem_gnt(mem_gnt), .mem_addr16(mem_addr16),
      .mem_rvalid(mem_rvalid), .mem_tag(mem_tag), .mem_data(mem_data),
      .rsp_valid(rsp_valid), .rsp_ready(rsp_ready), .rsp_hit(rsp_hit),
      .rsp_tte_tag(rsp_tte_tag), .rsp_tte_data(rsp_tte_data),
      .desc_supported(desc_supported), .desc_ready(desc_ready),
      .fallback(fallback)
   );

   integer errors = 0;
   task fail;
      input [8*100-1:0] msg;
      begin
         errors = errors + 1;
         $display("TSB TLU BRIDGE FAIL: %0s (t=%0t)", msg, $time);
      end
   endtask

   function [IDX_W-1:0] ref_idx;
      input [47:0] va;
      input [12:0] ctxt;
      input [2:0]  pgsz;
      input [IDX_W-1:0] mask;
      reg [IDX_W-1:0] h;
      begin
         case (pgsz)
            3'b001: h = va[15+IDX_W:16] ^ ctxt[IDX_W-1:0];
            3'b011: h = va[21+IDX_W:22] ^ ctxt[IDX_W-1:0];
            3'b101: h = va[27+IDX_W:28] ^ ctxt[IDX_W-1:0];
            default: h = va[12+IDX_W:13] ^ ctxt[IDX_W-1:0];
         endcase
         ref_idx = h & mask;
      end
   endfunction

   function [58:0] mktag;
      input [47:0] va;
      input [12:0] ctxt;
      input [2:0] pid;
      input real_bit;
      input [2:0] pgsz;
      reg [58:0] t;
      begin
         t = 59'd0;
         t[58:56] = pid;
         t[55] = real_bit;
         t[53:34] = va[47:28];
         t[33:28] = va[27:22];
         t[27] = (pgsz != 3'b101);
         t[26] = 1'b1;
         t[23:18] = va[21:16];
         t[17] = (pgsz == 3'b000) || (pgsz == 3'b001);
         t[16:14] = va[15:13];
         t[13] = (pgsz == 3'b000);
         t[12:0] = ctxt;
         mktag = t;
      end
   endfunction

   integer t;
   reg [35:0] exp_addr;
   reg [58:0] exp_tag;

   task wait_desc_ready;
      begin
         #1;
         t = 0;
         while (!desc_ready && t < 100) begin @(posedge clk); #1; t = t + 1; end
         if (!desc_ready) fail("descriptor not ready");
      end
   endtask

   task do_walk;
      input [47:0] va;
      input [12:0] ctxt;
      input [2:0] pid;
      input real_bit;
      begin
         exp_addr = {tlu_tsb_base_w2_d1[39:13], 9'b0} +
                    ref_idx(va, ctxt,
                            tlu_tsb_rd_ps0_sel ? tlu_ctxt_cfg_w2[2:0] :
                                                 tlu_ctxt_cfg_w2[5:3],
                            {IDX_W{1'b1}});
         exp_tag = mktag(va, ctxt, pid, real_bit,
                         tlu_tsb_rd_ps0_sel ? tlu_ctxt_cfg_w2[2:0] :
                                              tlu_ctxt_cfg_w2[5:3]);
         @(negedge clk);
         req_va = va; req_ctxt = ctxt; req_pid = pid;
         req_real = real_bit; req_valid = 1'b1; rsp_ready = 1'b0;
         t = 0;
         while (!req_ready && t < 200) begin @(posedge clk); t = t + 1; end
         if (!req_ready) begin
            $display("DBG req_ready timeout desc_ready=%b diff=%b supported=%b walker_ready=%b",
                     desc_ready, dut.desc_diff, desc_supported, dut.walker_req_ready);
            fail("req_ready timeout");
         end
         @(posedge clk);
         @(negedge clk);
         req_valid = 1'b0;
         t = 0;
         while (!mem_req && t < 200) begin @(posedge clk); t = t + 1; end
         if (!mem_req) fail("mem_req timeout");
         if (mem_addr16 !== exp_addr) begin
            $display("TSB TLU BRIDGE FAIL: addr got=%h exp=%h", mem_addr16, exp_addr);
            errors = errors + 1;
         end
         @(negedge clk);
         mem_gnt = 1'b1;
         @(posedge clk);
         @(negedge clk);
         mem_gnt = 1'b0;
         @(negedge clk);
         mem_tag = {5'b0, exp_tag};
         mem_data = 64'h0123456789abcdef;
         mem_rvalid = 1'b1;
         @(posedge clk);
         @(negedge clk);
         mem_rvalid = 1'b0;
         t = 0;
         while (!rsp_valid && t < 200) begin @(posedge clk); t = t + 1; end
         if (!rsp_valid) fail("rsp_valid timeout");
         if (rsp_hit !== 1'b1) fail("expected hit");
         if (rsp_tte_tag !== exp_tag) fail("tag echo mismatch");
         if (rsp_tte_data !== 43'h56789abcdef)
            fail("data echo mismatch");
         @(negedge clk);
         rsp_ready = 1'b1;
         @(posedge clk);
         @(negedge clk);
         rsp_ready = 1'b0;
      end
   endtask

   task busy_change_test;
      reg [47:0] va1, va2;
      reg [12:0] ctxt1, ctxt2;
      integer tt;
      begin
         tlu_tsb_rd_ps0_sel = 1'b1;
         tlu_ctxt_cfg_w2 = 6'b000_001; // ps0=64K, ps1=8K
         tlu_tsb_base_w2_d1 = {8'b0, BASE_A[35:9]};
         tlu_dtsb_size_w2 = 4'd0;
         tlu_itsb_size_w2 = 4'd0;
         wait_desc_ready();
         va1 = 48'h0000_2345_0123; ctxt1 = 13'h0011;
         @(negedge clk);
         req_va = va1; req_ctxt = ctxt1; req_pid = 3'd2; req_real = 1'b0;
         req_valid = 1'b1; rsp_ready = 1'b0;
         tt = 0;
         while (!req_ready && tt < 200) begin @(posedge clk); tt = tt + 1; end
         if (!req_ready) fail("busy: first req timeout");
         @(posedge clk); @(negedge clk); req_valid = 1'b0;
         exp_addr = {tlu_tsb_base_w2_d1[39:13], 9'b0} +
                    ref_idx(va1, ctxt1, 3'b001, {IDX_W{1'b1}});
         exp_tag = mktag(va1, ctxt1, 3'd2, 1'b0, 3'b001);
         tt = 0;
         while (!mem_req && tt < 200) begin @(posedge clk); tt = tt + 1; end
         if (!mem_req) fail("busy: first mem_req timeout");
         if (mem_addr16 !== exp_addr) fail("busy: first address changed");

         // Change descriptor and offer a second request while first busy.
         @(negedge clk);
         tlu_tsb_base_w2_d1 = {8'b0, BASE_B[35:9]};
         tlu_tsb_rd_ps0_sel = 1'b0; // ps1=8K
         va2 = 48'h0000_4444_5678; ctxt2 = 13'h0022;
         req_va = va2; req_ctxt = ctxt2; req_pid = 3'd3; req_real = 1'b0;
         req_valid = 1'b1;
         #1;
         if (desc_ready !== 1'b0) fail("busy: desc_ready not cleared");
         if (req_ready !== 1'b0) fail("busy: second request accepted early");

         // Complete the first request using the old descriptor/tag.
         mem_gnt = 1'b1;
         @(posedge clk); @(negedge clk); mem_gnt = 1'b0;
         mem_tag = {5'b0, exp_tag}; mem_data = 64'h0123456789abcdef;
         mem_rvalid = 1'b1;
         @(posedge clk); @(negedge clk); mem_rvalid = 1'b0;
         tt = 0;
         while (!rsp_valid && tt < 200) begin @(posedge clk); tt = tt + 1; end
         if (!rsp_valid) fail("busy: first rsp timeout");
         if (rsp_hit !== 1'b1 || rsp_tte_tag !== exp_tag)
            fail("busy: first response mismatch");
         @(negedge clk); rsp_ready = 1'b1;
         @(posedge clk); @(negedge clk); rsp_ready = 1'b0;

         // Second request waits until the new descriptor reloads, then walks.
         tt = 0;
         while (!req_ready && tt < 200) begin @(posedge clk); tt = tt + 1; end
         if (!req_ready) fail("busy: second req timeout after reload");
         @(posedge clk); @(negedge clk); req_valid = 1'b0;
         exp_addr = {tlu_tsb_base_w2_d1[39:13], 9'b0} +
                    ref_idx(va2, ctxt2, 3'b000, {IDX_W{1'b1}});
         exp_tag = mktag(va2, ctxt2, 3'd3, 1'b0, 3'b000);
         tt = 0;
         while (!mem_req && tt < 200) begin @(posedge clk); tt = tt + 1; end
         if (!mem_req) fail("busy: second mem_req timeout");
         if (mem_addr16 !== exp_addr) fail("busy: second address mismatch");
         @(negedge clk);
         mem_gnt = 1'b1;
         @(posedge clk); @(negedge clk); mem_gnt = 1'b0;
         mem_tag = {5'b0, exp_tag}; mem_data = 64'h0123456789abcdef;
         mem_rvalid = 1'b1;
         @(posedge clk); @(negedge clk); mem_rvalid = 1'b0;
         tt = 0;
         while (!rsp_valid && tt < 200) begin @(posedge clk); tt = tt + 1; end
         if (!rsp_valid) fail("busy: second rsp timeout");
         if (rsp_hit !== 1'b1 || rsp_tte_tag !== exp_tag)
            fail("busy: second response mismatch");
         @(negedge clk); rsp_ready = 1'b1;
         @(posedge clk); @(negedge clk); rsp_ready = 1'b0;
      end
   endtask

   initial begin
      repeat (5) @(posedge clk);
      rst_l = 1'b1;
      // TSB base register supplies bits [47:13]; bridge maps [39:13] + zero.
      tlu_tsb_base_w2_d1 = {8'b0, BASE_A[35:9]};
      tlu_tsb_rd_ps0_sel = 1'b1;
      tlu_ctxt_cfg_w2 = 6'b000_001; // ps0=64K, ps1=8K
      wait_desc_ready();
      if (!desc_supported) fail("8KB TSB size should be supported");
      do_walk(48'h0000_2345_0123, 13'h0011, 3'd2, 1'b0);
      do_walk(48'h0000_2345_E456, 13'h0011, 3'd2, 1'b0);

      // Switch to ps1 context-config page size (8K) and alternate base.
      tlu_tsb_base_w2_d1 = {8'b0, BASE_B[35:9]};
      tlu_tsb_rd_ps0_sel = 1'b0;
      tlu_itsb_size_w2 = 4'd0;
      wait_desc_ready();
      do_walk(48'h0000_2345_0123, 13'h0011, 3'd2, 1'b0);

      // TSB size beyond 9-bit index width => unsupported/fallback, no req.
      tlu_itsb_size_w2 = 4'd1; // ps1 size 1 -> 1024 entries > 512
      #1;
      t = 0;
      while (desc_supported && t < 20) begin @(posedge clk); #1; t = t + 1; end
      if (desc_supported) fail("size=1 should be unsupported at IDX_W=9");
      @(negedge clk);
      req_valid = 1'b1;
      repeat (5) @(posedge clk);
      if (req_ready !== 1'b0) fail("req_ready high for unsupported descriptor");
      if (fallback !== 1'b1) fail("fallback not asserted for unsupported descriptor");
      @(negedge clk);
      req_valid = 1'b0;

      // Restore supported size and check recovery.
      tlu_itsb_size_w2 = 4'd0;
      wait_desc_ready();
      do_walk(48'h0000_2345_0123, 13'h0011, 3'd2, 1'b0);

      busy_change_test();

      if (errors == 0)
         $display("TSB TLU BRIDGE PASS: TLU context-config/TSB base-size descriptor wiring + single outstanding walk + fallback gating");
      else
         $display("TSB TLU BRIDGE FAIL: errors=%0d", errors);
      $finish;
   end
endmodule
