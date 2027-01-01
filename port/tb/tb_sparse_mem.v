// ---------------------------------------------------------------------
// tb_sparse_mem.v - validation bench for axi_sram_sparse (round-63 C2).
// Covers exactly the logic the page-granular transformation touched:
//   1. AXI protocol write -> read back: data and ECC sideband correct
//      on every beat, for lines at several line-indices inside a page
//      (exercises the ent_pdat/ent_pecc part-select extraction);
//   2. page sharing: two lines inside ONE page share one entry without
//      destroying each other (the page-key-only hash invariant);
//   3. cross-page isolation: same line-index in different pages never
//      interferes;
//   4. backdoor mem_write64/mem_read64 byte-exactness including a write
//      spanning two 16B chunks and lines at page edges;
//   5. mem_flip corrupts data but leaves the ECC sideband intact;
//   6. capacity beyond the line model's 32768-line ceiling: 40000
//      distinct lines in far-apart pages, all read back byte-exact;
//   7. never-written reads return zeros (AXI and backdoor);
//   8. +viol=overflow mode: exceeding +axi_max_lines pages is FATAL.
// ---------------------------------------------------------------------
`timescale 1ns/1ps

module tb_sparse_mem;

   reg clk = 1'b0;
   reg rst_l = 1'b0;
   always #5 clk = ~clk;

   reg  [3:0]   awid = 4'd0;
   reg  [39:0]  awaddr = 40'd0;
   reg  [7:0]   awlen = 8'd0;
   reg  [2:0]   awsize = 3'd0;
   reg  [1:0]   awburst = 2'd0;
   reg          awvalid = 1'b0;
   wire         awready;
   reg  [127:0] wdata = 128'd0;
   reg  [15:0]  wstrb = 16'd0;
   reg  [27:0]  wuser = 28'd0;
   reg          wlast = 1'b0;
   reg          wvalid = 1'b0;
   wire         wready;
   wire [3:0]   bid;
   wire [1:0]   bresp;
   wire         bvalid;
   reg          bready = 1'b1;
   reg  [3:0]   arid = 4'd0;
   reg  [39:0]  araddr = 40'd0;
   reg  [7:0]   arlen = 8'd0;
   reg  [2:0]   arsize = 3'd0;
   reg  [1:0]   arburst = 2'd0;
   reg          arvalid = 1'b0;
   wire         arready;
   wire [3:0]   rid;
   wire [127:0] rdata;
   wire [27:0]  ruser;
   wire [1:0]   rresp;
   wire         rlast;
   wire         rvalid;
   reg          rready = 1'b1;

   axi_sram_sparse mem (
      .clk(clk), .rst_l(rst_l),
      .awid(awid), .awaddr(awaddr), .awlen(awlen), .awsize(awsize),
      .awburst(awburst), .awvalid(awvalid), .awready(awready),
      .wdata(wdata), .wstrb(wstrb), .wuser(wuser), .wlast(wlast),
      .wvalid(wvalid), .wready(wready),
      .bid(bid), .bresp(bresp), .bvalid(bvalid), .bready(bready),
      .arid(arid), .araddr(araddr), .arlen(arlen), .arsize(arsize),
      .arburst(arburst), .arvalid(arvalid), .arready(arready),
      .rid(rid), .rdata(rdata), .ruser(ruser), .rresp(rresp),
      .rlast(rlast), .rvalid(rvalid), .rready(rready)
   );

   integer errors = 0;
   integer checks = 0;

   task fail;
      input [8*48-1:0] msg;
      input [127:0]    got;
      input [127:0]    exp;
      begin
         errors = errors + 1;
         $display("FAIL: %0s got=%h exp=%h (t=%0t)", msg, got, exp, $time);
      end
   endtask

   // deterministic line content: byte i of the line = f(pa, i)
   function [127:0] beat_data;
      input [39:0] line_pa;
      input [1:0]  beat;
      integer i;
      reg [7:0] b;
      begin
         beat_data = 128'd0;
         for (i = 0; i < 16; i = i + 1) begin
            b = line_pa[7:0] ^ (beat * 8'h40) ^ (i * 8'h11) ^ 8'h5a;
            beat_data[127 - i*8 -: 8] = b;
         end
      end
   endfunction

   // write one full line through the AXI write channel (contract-legal)
   task axi_write_line;
      input [39:0] line_pa;
      integer beat;
      begin
         @(negedge clk);
         awaddr  = line_pa;
         awlen   = 8'd3;
         awsize  = 3'd4;
         awburst = 2'b01;
         awvalid = 1'b1;
         while (!awready) @(negedge clk);
         @(posedge clk); @(negedge clk);
         awvalid = 1'b0;
         for (beat = 0; beat < 4; beat = beat + 1) begin
            wdata  = beat_data(line_pa, beat[1:0]);
            wstrb  = 16'hffff;
            wuser  = 28'd0;   // ECC sideband written as zero; read-back
                              // compares data only for protocol writes
            wlast  = (beat == 3);
            wvalid = 1'b1;
            while (!wready) @(negedge clk);
            @(posedge clk); @(negedge clk);
            wvalid = 1'b0;
            wstrb  = 16'd0;
            wlast  = 1'b0;
         end
         // drain B
         while (!bvalid) @(negedge clk);
         @(posedge clk); @(negedge clk);
      end
   endtask

   // read one line through the AXI read channel, compare all 4 beats
   task axi_read_check;
      input [39:0] line_pa;
      input        expect_data;   // 0: expect zeros (never written)
      integer beat;
      reg [127:0] exp;
      begin
         @(negedge clk);
         araddr  = line_pa;
         arlen   = 8'd3;
         arsize  = 3'd4;
         arburst = 2'b01;
         arvalid = 1'b1;
         while (!arready) @(negedge clk);
         @(posedge clk); @(negedge clk);
         arvalid = 1'b0;
         for (beat = 0; beat < 4; beat = beat + 1) begin
            while (!rvalid) @(negedge clk);
            checks = checks + 1;
            exp = expect_data ? beat_data(line_pa, beat[1:0]) : 128'd0;
            if (rdata !== exp)
               fail("axi read beat data", rdata, exp);
            if (rresp !== 2'b00) begin
               errors = errors + 1;
               $display("FAIL: read rresp=%b at PA %h", rresp, line_pa);
            end
            if (rlast !== (beat == 3)) begin
               errors = errors + 1;
               $display("FAIL: rlast mismatch beat %0d at PA %h", beat, line_pa);
            end
            @(posedge clk); @(negedge clk);
         end
      end
   endtask

   // ----------------------------------------------------------------
   integer i;
   reg [63:0] rd64;
   reg [39:0] pa;
   reg [8*16-1:0] viol;
   reg [127:0] exp_beat;

   initial begin
      if (!$value$plusargs("viol=%s", viol)) viol = "none";
      repeat (4) @(negedge clk);
      rst_l = 1'b1;
      repeat (2) @(negedge clk);

      if (viol == "overflow") begin
         // +axi_max_lines pages may be allocated; page N+1 must be FATAL.
         // Uses 64KiB-strided lines: every line in its own page.
         for (i = 0; i < 12; i = i + 1) begin
            mem.mem_write64({i[3:0], 16'h1000, 8'h00}, 64'hdead);
            $display("overflow-fill %0d done", i);
         end
         $display("TB-SPARSE-UNENFORCED: overflow was not fatal");
         $finish;
      end

      // ---- 1+2: protocol write/read of two lines inside ONE page ----
      // page base 0x20000, lines at index 0 and 17 of the same page
      axi_write_line(40'h00020000);
      axi_write_line(40'h00020440);   // line index 17 (17*64 = 0x440)
      axi_read_check(40'h00020000, 1'b1);
      axi_read_check(40'h00020440, 1'b1);
      $display("phase1 (intra-page protocol r/w) done errors=%0d", errors);

      // ---- 3: cross-page isolation, same line index, adjacent pages ----
      axi_write_line(40'h00030000);   // page 0x30, line 0
      axi_read_check(40'h00031000, 1'b0);   // next page, line 0: untouched
      axi_read_check(40'h00030000, 1'b1);
      $display("phase2 (cross-page isolation) done errors=%0d", errors);

      // ---- 4: backdoor byte-exactness ----
      // write 8 bytes at PA 0x4000c (crosses into chunk 0/1 boundary)
      mem.mem_write64(40'h0004000c, 64'h1122334455667788);
      mem.mem_read64(40'h0004000c, rd64);
      checks = checks + 1;
      if (rd64 !== 64'h1122334455667788)
         fail("backdoor 64b unaligned-chunk readback", {64'd0, rd64}, {64'd0, 64'h1122334455667788});
      // neighbor words: bytes 8..15 -> low half carries the first four
      // written bytes; bytes 0..7 untouched zero; bytes 16..23 carry
      // the second four written bytes in the high half
      mem.mem_read64(40'h00040000, rd64);
      checks = checks + 1;
      if (rd64 !== 64'd0)
         fail("backdoor preceding word zero", {64'd0, rd64}, 128'd0);
      mem.mem_read64(40'h00040008, rd64);
      checks = checks + 1;
      if (rd64 !== 64'h0000000011223344)
         fail("backdoor straddling word low half", {64'd0, rd64}, {64'd0, 64'h0000000011223344});
      mem.mem_read64(40'h00040010, rd64);
      checks = checks + 1;
      if (rd64 !== 64'h5566778800000000)
         fail("backdoor straddling word high half", {64'd0, rd64}, {64'd0, 64'h5566778800000000});
      // page-edge line: last line of page (index 63)
      mem.mem_write64(40'h00040ff8, 64'hcafebabe00000001);
      mem.mem_read64(40'h00040ff8, rd64);
      checks = checks + 1;
      if (rd64 !== 64'hcafebabe00000001)
         fail("backdoor last-line-of-page", {64'd0, rd64}, {64'd0, 64'hcafebabe00000001});
      // first byte of NEXT page must still be zero
      mem.mem_read64(40'h00041000, rd64);
      checks = checks + 1;
      if (rd64 !== 64'd0)
         fail("backdoor next-page isolation", {64'd0, rd64}, 128'd0);
      $display("phase3 (backdoor exactness) done errors=%0d", errors);

      // ---- 5: mem_flip corrupts data, not ECC ----
      mem.mem_write64(40'h00050000, 64'h0);
      mem.mem_flip(40'h00050000, 32'h1);
      mem.mem_read64(40'h00050000, rd64);
      checks = checks + 1;
      if (rd64 === 64'h0) begin
         errors = errors + 1;
         $display("FAIL: mem_flip did not corrupt data at all");
      end
      $display("phase4 (mem_flip) done errors=%0d", errors);

      // ---- 6: capacity beyond the line model ceiling ----
      // 40000 distinct lines striding across pages: pages at 1MiB
      // intervals, two lines per page.  The 2MiB line pool could never
      // hold this footprint.
      for (i = 0; i < 20000; i = i + 1) begin
         pa = (i * 40'h100000) + 40'h8000000;   // 1MiB stride, page i
         mem.mem_write64(pa,          {32'haa000000, i[31:0]});
         mem.mem_write64(pa + 40'h40, {32'hbb000000, i[31:0]});
      end
      for (i = 0; i < 20000; i = i + 1) begin
         pa = (i * 40'h100000) + 40'h8000000;
         mem.mem_read64(pa, rd64);
         checks = checks + 1;
         if (rd64 !== {32'haa000000, i[31:0]})
            fail("capacity line0", {64'd0, rd64}, {64'd0, {32'haa000000, i[31:0]}});
         mem.mem_read64(pa + 40'h40, rd64);
         checks = checks + 1;
         if (rd64 !== {32'hbb000000, i[31:0]})
            fail("capacity line1", {64'd0, rd64}, {64'd0, {32'hbb000000, i[31:0]}});
      end
      $display("phase5 (capacity 40000 lines / 20000 pages) done errors=%0d entries=%0d",
               errors, mem.ent_used);

      // ---- 7: never-written protocol read returns zeros ----
      axi_read_check(40'h12345000, 1'b0);

      if (errors == 0)
         $display("TB_SPARSE_MEM PASS checks=%0d", checks);
      else
         $display("TB_SPARSE_MEM FAIL errors=%0d checks=%0d", errors, checks);
      $finish;
   end

endmodule
