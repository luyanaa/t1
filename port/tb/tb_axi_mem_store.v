// ---------------------------------------------------------------------
// tb_axi_mem_store.v - P0 store-semantics unit test for the AXI main
// memory model (port/env/axi_sram_model.v).
//
// The AXI memory model simulates MAIN memory, not a cache.  It must
// therefore never drop a line and must never hand a freshly allocated
// line a dead line's bytes or ECC.  The pre-P0 model was a 1024-set x
// 8-way set-associative hash: a 9th distinct line mapping into one set
// silently overwrote the LRU way, and a recycled slot inherited the
// victim's data AND the victim's ECC.
//
// Checks:
//   A. retention - 64 distinct lines that ALL share the old model's set
//      index (PA[15:6]) are written and read back; every line keeps its
//      own data and its own ECC.  Under the old model at most 8 of the
//      64 survived.
//   B. bucket chain - several distinct lines that hash into the SAME
//      bucket are written and read back independently (the chained-hash
//      lookup path).
//   C. clean allocation - a line allocated after another line was
//      written reads back ZERO in every byte the caller did not write
//      and carries the ECC of zeros: never the previous line's bytes or
//      ECC.  The victim line must still be intact afterwards.
//   D. overflow - with +axi_max_lines=N the (N+1)-th line must trip the
//      model's FATAL overflow instead of being dropped silently (run as
//      a separate vvp invocation; the model kills the simulation).
//
// The ECC helpers below MUST stay bit-identical to the model's
// ecc28_of/ecc7_of (and to zzecc_sctag_ecc39), otherwise the RAS
// injection semantics break.
// ---------------------------------------------------------------------
`timescale 1ns/1ps

module tb_axi_mem_store;

   reg clk = 1'b0;
   reg rst_l = 1'b0;
   always #5 clk = ~clk;

   // ---- AXI4 (subset) pins --------------------------------------------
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
   reg          bready = 1'b0;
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
   reg          rready = 1'b0;

   integer errors = 0;
   integer max_lines = 0;

   task fail;
      input [255:0] msg;
      begin
         errors = errors + 1;
         $display("FAIL: %0s", msg);
      end
   endtask

   axi_sram_model mem (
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

   // ------------------------------------------------------------------
   // ECC helpers - identical to the model's ecc28_of/ecc7_of
   // ------------------------------------------------------------------
   function [27:0] ecc28_of;
      input [127:0] d;
      reg [6:0] c0, c1, c2, c3;
      begin
         c0 = ecc7_of(d[127:96]);
         c1 = ecc7_of(d[95:64]);
         c2 = ecc7_of(d[63:32]);
         c3 = ecc7_of(d[31:0]);
         ecc28_of = {c0, c1, c2, c3};
      end
   endfunction

   function [6:0] ecc7_of;
      input [31:0] d;
      reg [6:0] c;
      reg x;
      begin
         c[0] = d[0]^d[1]^d[3]^d[4]^d[6]^d[8]^d[10]^d[11]^d[13]^d[15]^d[17]^d[19]^d[21]^d[23]^d[25]^d[26]^d[28]^d[30];
         c[1] = d[0]^d[2]^d[3]^d[5]^d[6]^d[9]^d[10]^d[12]^d[13]^d[16]^d[17]^d[20]^d[21]^d[24]^d[25]^d[27]^d[28]^d[31];
         c[2] = d[1]^d[2]^d[3]^d[7]^d[8]^d[9]^d[10]^d[14]^d[15]^d[16]^d[17]^d[22]^d[23]^d[24]^d[25]^d[29]^d[30]^d[31];
         c[3] = d[4]^d[5]^d[6]^d[7]^d[8]^d[9]^d[10]^d[18]^d[19]^d[20]^d[21]^d[22]^d[23]^d[24]^d[25];
         c[4] = d[11]^d[12]^d[13]^d[14]^d[15]^d[16]^d[17]^d[18]^d[19]^d[20]^d[21]^d[22]^d[23]^d[24]^d[25];
         c[5] = d[26]^d[27]^d[28]^d[29]^d[30]^d[31];
         x    = d[2]^d[5]^d[7]^d[9]^d[12]^d[14]^d[16]^d[18]^d[20]^d[22]^d[24]^d[27]^d[29]^d[31];
         c[6] = c[1]^c[2]^c[3]^c[4]^c[5]^x;
         ecc7_of = c;
      end
   endfunction

   // ECC sideband of a full 64B line image (4 chunks x 28 bits)
   function [111:0] line_ecc;
      input [511:0] l;
      begin
         line_ecc = {ecc28_of(l[511:384]), ecc28_of(l[383:256]),
                     ecc28_of(l[255:128]), ecc28_of(l[127:0])};
      end
   endfunction

   // ------------------------------------------------------------------
   // AXI line write / read (hand driven, one 64B line per burst)
   // ------------------------------------------------------------------
   task ax_wr;
      input [39:0]  pa;
      input [511:0] data;
      input [111:0] ecc;
      integer b;
      begin
         @(negedge clk);
         awid    = 4'd0;
         awaddr  = pa;
         awlen   = 8'd3;
         awsize  = 3'd4;
         awburst = 2'b01;
         awvalid = 1'b1;
         while (!awready) @(negedge clk);
         @(posedge clk);                 // AW handshake
         @(negedge clk);
         awvalid = 1'b0;
         for (b = 0; b < 4; b = b + 1) begin
            case (b)
              0: begin wdata = data[511:384]; wuser = ecc[111:84]; end
              1: begin wdata = data[383:256]; wuser = ecc[83:56];  end
              2: begin wdata = data[255:128]; wuser = ecc[55:28];  end
              default: begin wdata = data[127:0]; wuser = ecc[27:0]; end
            endcase
            wstrb  = 16'hffff;
            wlast  = (b == 3);
            wvalid = 1'b1;
            while (!wready) @(negedge clk);
            @(posedge clk);               // W handshake
            @(negedge clk);
            wvalid = 1'b0;
            wlast  = 1'b0;
            wstrb  = 16'd0;
         end
         while (!bvalid) @(negedge clk);
         if (bresp !== 2'b00)
            fail("AXI write BRESP != OKAY");
         bready = 1'b1;
         @(posedge clk);
         @(negedge clk);
         bready = 1'b0;
      end
   endtask

   task ax_rd;
      input  [39:0]  pa;
      output [511:0] data;
      output [111:0] ecc;
      integer b;
      begin
         data = 512'd0;
         ecc  = 112'd0;
         @(negedge clk);
         arid    = 4'd0;
         araddr  = pa;
         arlen   = 8'd3;
         arsize  = 3'd4;
         arburst = 2'b01;
         arvalid = 1'b1;
         while (!arready) @(negedge clk);
         @(posedge clk);                 // AR handshake
         @(negedge clk);
         arvalid = 1'b0;
         for (b = 0; b < 4; b = b + 1) begin
            while (!rvalid) @(negedge clk);
            case (b)
              0: begin data[511:384] = rdata; ecc[111:84] = ruser; end
              1: begin data[383:256] = rdata; ecc[83:56]  = ruser; end
              2: begin data[255:128] = rdata; ecc[55:28]  = ruser; end
              default: begin data[127:0] = rdata; ecc[27:0] = ruser; end
            endcase
            if (rresp !== 2'b00)
               fail("AXI read RRESP != OKAY");
            if (rlast !== (b == 3))
               fail("AXI read RLAST position mismatch");
            rready = 1'b1;
            @(posedge clk);               // R handshake
            @(negedge clk);
            rready = 1'b0;
         end
      end
   endtask

   // ------------------------------------------------------------------
   // A. retention: 64 old-set aliases
   // ------------------------------------------------------------------
   task build_line;
      input  integer idx;
      output [511:0] data;
      integer bi;
      reg [511:0] l;
      begin
         l = 512'd0;
         for (bi = 0; bi < 64; bi = bi + 1)
            l[511 - bi*8 -: 8] = (idx * 8 + bi) & 8'hff;
         data = l;
      end
   endtask

   task run_retention;
      integer i;
      reg [39:0]  pa;
      reg [511:0] d, rd;
      reg [111:0] e, re;
      begin
         $display("-- check A: 64 old-set aliases (PA[15:6] identical) retained");
         for (i = 0; i < 64; i = i + 1) begin
            pa = 40'h0000000400 + (i << 16);
            build_line(i, d);
            e = line_ecc(d);
            ax_wr(pa, d, e);
         end
         for (i = 0; i < 64; i = i + 1) begin
            pa = 40'h0000000400 + (i << 16);
            build_line(i, d);
            e = line_ecc(d);
            ax_rd(pa, rd, re);
            if (rd !== d) begin
               $display("   line %0d (pa %h) data mismatch", i, pa);
               fail("A: aliased line lost its data");
            end
            if (re !== e) begin
               $display("   line %0d (pa %h) ECC mismatch", i, pa);
               fail("A: aliased line lost its ECC");
            end
         end
      end
   endtask

   // ------------------------------------------------------------------
   // B. bucket chain: distinct lines in one hash bucket
   // ------------------------------------------------------------------
   task run_chain;
      integer bcnt [0:16383];
      reg [33:0] bkey [0:16383];
      integer i, b, found;
      reg [33:0] kk;
      reg [33:0] k1, k2, k3;
      reg [511:0] d, rd;
      reg [111:0] e, re;
      reg [39:0]  pa;
      begin
         $display("-- check B: distinct lines sharing one hash bucket");
         for (i = 0; i < 16384; i = i + 1) begin
            bcnt[i] = 0;
            bkey[i] = 34'd0;
         end
         found = 0;
         k1 = 34'd0; k2 = 34'd0; k3 = 34'd0;
         for (i = 0; i < 400000 && found == 0; i = i + 1) begin
            kk = i[31:0];
            b = mem.bucket_of(kk);
            if (bcnt[b] == 0) begin
               bcnt[b] = 1;
               bkey[b] = kk;
            end else if (bcnt[b] == 1) begin
               bcnt[b] = 2;
               if (k1 == 34'd0) begin
                  k1 = bkey[b];
                  k2 = kk;
               end
            end else begin
               bcnt[b] = 3;
               k3 = kk;
               found = 1;
            end
         end
         if (!found) begin
            $display("FAIL: no 3-way hash bucket collision found (hash changed?)");
            errors = errors + 1;
         end else begin
         // write and read back the three same-bucket lines
         build_line(11, d);  e = line_ecc(d); pa = {k1, 6'b0}; ax_wr(pa, d, e);
         build_line(22, d);  e = line_ecc(d); pa = {k2, 6'b0}; ax_wr(pa, d, e);
         build_line(33, d);  e = line_ecc(d); pa = {k3, 6'b0}; ax_wr(pa, d, e);
         build_line(11, d);  e = line_ecc(d); pa = {k1, 6'b0}; ax_rd(pa, rd, re);
         if (rd !== d || re !== e) fail("B: same-bucket line 1 lost");
         build_line(22, d);  e = line_ecc(d); pa = {k2, 6'b0}; ax_rd(pa, rd, re);
         if (rd !== d || re !== e) fail("B: same-bucket line 2 lost");
         build_line(33, d);  e = line_ecc(d); pa = {k3, 6'b0}; ax_rd(pa, rd, re);
         if (rd !== d || re !== e) fail("B: same-bucket line 3 lost");
         end
      end
   endtask

   // ------------------------------------------------------------------
   // C. clean allocation: a new line never inherits bytes or ECC
   // ------------------------------------------------------------------
   task run_clean_alloc;
      reg [39:0]  pa_victim, pa_new;
      reg [511:0] d, rd;
      reg [111:0] e, re;
      reg [63:0]  q;
      reg [127:0] zero_chunk;
      integer bi;
      begin
         $display("-- check C: fresh line does not inherit bytes/ECC");
         // victim: a full line of 0xA5 (same old set as the new line, so
         // the pre-P0 model would recycle the victim's slot here)
         pa_victim = 40'h0000000800;
         pa_new    = 40'h0000001800;
         d = {512{8'ha5}};
         e = line_ecc(d);
         ax_wr(pa_victim, d, e);
         // allocate the new line with a single 8-byte backdoor write
         mem.mem_write64(pa_new, 64'h0123_4567_89ab_cdef);
         // read it back through the AXI path
         ax_rd(pa_new, rd, re);
         // byte 0..7 carry the written data
         q = {rd[511:504], rd[503:496], rd[495:488], rd[487:480],
              rd[479:472], rd[471:464], rd[463:456], rd[455:448]};
         if (q !== 64'h0123_4567_89ab_cdef)
            fail("C: backdoor-written bytes lost");
         // bytes 8..63 must be zero - never the victim's 0xA5
         for (bi = 8; bi < 64; bi = bi + 1)
            if (rd[511 - bi*8 -: 8] !== 8'h00) begin
               $display("   byte %0d = %h (expected 00)", bi, rd[511 - bi*8 -: 8]);
               fail("C: fresh line inherited stale bytes");
               bi = 64;
            end
         // ECC: chunk 0 = written 8 bytes + 8 zeros, chunks 1..3 = zeros
         zero_chunk = 128'd0;
         if (re[111:84] !== ecc28_of({64'h0123_4567_89ab_cdef, 64'd0}))
            fail("C: fresh line ECC of chunk 0 is stale");
         if (re[83:56]  !== ecc28_of(zero_chunk))
            fail("C: fresh line ECC of chunk 1 is stale");
         if (re[55:28]  !== ecc28_of(zero_chunk))
            fail("C: fresh line ECC of chunk 2 is stale");
         if (re[27:0]   !== ecc28_of(zero_chunk))
            fail("C: fresh line ECC of chunk 3 is stale");
         // the victim must still be intact
         ax_rd(pa_victim, rd, re);
         if (rd !== d)
            fail("C: victim line was corrupted by the new allocation");
      end
   endtask

   // ------------------------------------------------------------------
   // D. overflow must be FATAL, never a silent drop
   // ------------------------------------------------------------------
   task run_overflow;
      integer i;
      reg [511:0] d;
      reg [111:0] e;
      reg [39:0]  pa;
      begin
         $display("-- check D: overflow after %0d lines must be FATAL", max_lines);
         d = {512{8'h5a}};
         e = line_ecc(d);
         for (i = 0; i < max_lines + 2; i = i + 1) begin
            pa = 40'h0000002000 + (i << 6);
            ax_wr(pa, d, e);
         end
         // reaching this point means the model did NOT trip the overflow
         fail("D: model accepted more lines than the cap - no FATAL overflow");
         $display("TB_AXI_MEM_STORE FAIL errors=%0d", errors);
         $finish;
      end
   endtask

   // ------------------------------------------------------------------
   initial begin
      if (!$value$plusargs("axi_max_lines=%d", max_lines))
         max_lines = 0;
      rst_l = 1'b0;
      repeat (4) @(posedge clk);
      rst_l = 1'b1;
      repeat (2) @(posedge clk);

      if (max_lines > 0)
         run_overflow();
      else begin
         run_retention();
         run_chain();
         run_clean_alloc();
         if (errors == 0)
            $display("TB_AXI_MEM_STORE PASS");
         else
            $display("TB_AXI_MEM_STORE FAIL errors=%0d", errors);
      end
      $finish;
   end

endmodule
