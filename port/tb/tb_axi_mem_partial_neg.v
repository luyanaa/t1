// ---------------------------------------------------------------------
// tb_axi_mem_partial_neg.v - round-62 NEGATIVE unit test: a partial-
// strobe write burst against axi_sram_model MUST die with the named
// write-contract $fatal.  A silent acceptance here means the round-62
// full-line write contract is unenforced and partial writes would
// silently zero unstrobed bytes of the committed line (the exact
// data-loss path the review flagged).
//
// This bench never prints PASS: the expected outcome is the model's
// own $fatal killing the simulation.  If the bench reaches its final
// $display the contract is broken.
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

   integer b;
   initial begin
      repeat (4) @(negedge clk);
      rst_l = 1'b1;
      repeat (2) @(negedge clk);

      // legal AW for one full line...
      awaddr  = 40'h0000010000;
      awlen   = 8'd3;
      awsize  = 3'd4;
      awburst = 2'b01;
      awvalid = 1'b1;
      while (!awready) @(negedge clk);
      @(posedge clk);
      @(negedge clk);
      awvalid = 1'b0;

      // ...but the FIRST W beat carries a PARTIAL strobe: the model
      // must $fatal right here.
      wdata  = 128'hdeadbeef;
      wstrb  = 16'h00ff;          // PARTIAL - contract violation
      wlast  = 1'b0;
      wvalid = 1'b1;
      while (!wready) @(negedge clk);
      @(posedge clk);
      @(negedge clk);
      wvalid = 1'b0;

      // if we ever get here the contract is unenforced:
      repeat (10) @(negedge clk);
      $display("TB-NEG-UNENFORCED: partial WSTRB write was accepted silently");
      $finish;
   end

endmodule
