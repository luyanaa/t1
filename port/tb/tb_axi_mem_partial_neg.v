// ---------------------------------------------------------------------
// tb_axi_mem_partial_neg.v - round-62 NEGATIVE unit test matrix for the
// axi_sram_model full-line write contract.  One plusarg selects the
// violation to inject; the expected outcome of every run is the model's
// own named $fatal killing the simulation.  If the bench reaches its
// final $display the contract is unenforced.
//
//   +viol=wstrb    partial WSTRB on a W beat            (default)
//   +viol=awlen    AWLEN != 3
//   +viol=awsize   AWSIZE != 4
//   +viol=awburst  AWBURST != INCR
//   +viol=wlast    WLAST on the wrong beat (early)
//   +viol=align    64B-unaligned AWADDR
//
// Round-62 review coverage requirement: AWLEN, AWSIZE, AWBURST, WSTRB,
// WLAST and 64-byte address alignment all negative-tested.
// ---------------------------------------------------------------------
`timescale 1ns/1ps

module tb_axi_mem_partial_neg;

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

   reg [8*16-1:0] viol;
   integer b;

   // one W beat with the test-controlled strobe/last
   task wbeat;
      input [15:0] strobe;
      input        last;
      begin
         wdata  = 128'hdeadbeef;
         wstrb  = strobe;
         wlast  = last;
         wvalid = 1'b1;
         while (!wready) @(negedge clk);
         @(posedge clk);
         @(negedge clk);
         wvalid = 1'b0;
         wstrb  = 16'd0;
         wlast  = 1'b0;
      end
   endtask

   initial begin
      if (!$value$plusargs("viol=%s", viol)) viol = "wstrb";
      repeat (4) @(negedge clk);
      rst_l = 1'b1;
      repeat (2) @(negedge clk);

      // AW phase: legal full-line values except for the injected violation.
      awaddr  = 40'h0000010000;
      awlen   = 8'd3;
      awsize  = 3'd4;
      awburst = 2'b01;
      if (viol == "awlen")   awlen   = 8'd2;
      if (viol == "awsize")  awsize  = 3'd3;
      if (viol == "awburst") awburst = 2'b10;
      if (viol == "align")   awaddr  = 40'h0000010008;   // 64B-unaligned
      awvalid = 1'b1;
      while (!awready) @(negedge clk);
      @(posedge clk);
      @(negedge clk);
      awvalid = 1'b0;
      // AWLEN/AWSIZE/AWBURST/ALIGN violations die at the AW accept above;
      // anything below only executes for the W-phase violations.

      if (viol == "wstrb") begin
         wbeat(16'h00ff, 1'b0);      // partial strobe: must fatal here
      end else if (viol == "wlast") begin
         wbeat(16'hffff, 1'b1);      // WLAST on beat 0: must fatal here
      end else begin
         // unreachable for a correct run of an AW-phase violation
         wbeat(16'hffff, 1'b0);
      end

      // if we ever get here the contract is unenforced:
      repeat (10) @(negedge clk);
      $display("TB-NEG-UNENFORCED: violation '%0s' was accepted silently", viol);
      $finish;
   end

endmodule
