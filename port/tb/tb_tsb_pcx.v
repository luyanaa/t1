// =====================================================================
// port/tb/tb_tsb_pcx.v - unit test for t1_tsb_pcx_requester +
// t1_tsb_l2_target PCX PQ/PA -> sctag read -> CPX RET_LOAD path.
// =====================================================================
`timescale 1ns/1ps
module tb_tsb_pcx;
   reg clk = 1'b0;
   reg rst_l = 1'b0;
   always #5 clk = ~clk;

   reg         mem_req = 1'b0;
   wire        mem_gnt;
   reg  [35:0] mem_addr16 = 36'd0;
   wire        mem_rvalid;
   wire [63:0] mem_tag, mem_data;

   wire [4:0]  pcx_req_pq, pcx_grant_px;
   wire        pcx_atom_pq;
   wire [123:0] pcx_data_pa;
   wire        cpx_rdy;
   wire [144:0] cpx_data;

   wire        l2_rd_req, l2_rd_gnt;
   reg         l2_rd_ack = 1'b0;
   wire [39:5] l2_rd_addr;
   reg         l2_data_vld = 1'b0;
   reg  [1:0]  l2_chunk_id = 2'd0;
   reg  [127:0] l2_data_corr = 128'd0;
   reg         l2_mecc = 1'b0, l2_secc = 1'b0;

   t1_tsb_pcx_requester u_req (
      .clk(clk), .rst_l(rst_l),
      .mem_req(mem_req), .mem_gnt(mem_gnt), .mem_addr16(mem_addr16),
      .mem_rvalid(mem_rvalid), .mem_tag(mem_tag), .mem_data(mem_data),
      .pcx_req_pq(pcx_req_pq), .pcx_atom_pq(pcx_atom_pq),
      .pcx_data_pa(pcx_data_pa), .pcx_grant_px(pcx_grant_px),
      .cpx_rdy(cpx_rdy), .cpx_data(cpx_data)
   );

   assign l2_rd_gnt = l2_rd_req; // immediate grant model

   t1_tsb_l2_target u_tgt (
      .clk(clk), .rst_l(rst_l),
      .pcx_req_pq(pcx_req_pq), .pcx_atom_pq(pcx_atom_pq),
      .pcx_data_pa(pcx_data_pa), .pcx_grant_px(pcx_grant_px),
      .cpx_rdy(cpx_rdy), .cpx_data(cpx_data),
      .l2_rd_req(l2_rd_req), .l2_rd_gnt(l2_rd_gnt), .l2_rd_addr(l2_rd_addr),
      .l2_rd_ack(l2_rd_ack), .l2_data_vld(l2_data_vld),
      .l2_chunk_id(l2_chunk_id), .l2_data_corr(l2_data_corr),
      .l2_mecc(l2_mecc), .l2_secc(l2_secc)
   );

   // 64B line for the requested address: byte k at line[511-8k -: 8].
   // TTE tag = 0x1122334455667788, data = 0x99aabbccddeeff00.
   reg [511:0] line;
   integer k;
   initial begin
      line = 512'd0;
      for (k = 0; k < 8; k = k + 1) begin
         line[511 - k*8 -: 8]       = (64'h1122334455667788 >> (8*(7-k))) & 8'hff;
         line[511 - (8+k)*8 -: 8]   = (64'h99aabbccddeeff00 >> (8*(7-k))) & 8'hff;
      end
   end

   integer errors = 0;
   task fail;
      input [8*80-1:0] msg;
      begin
         errors = errors + 1;
         $display("TSB PCX FAIL: %0s (t=%0t)", msg, $time);
      end
   endtask

   reg got_ack;
   integer t;
   reg [39:0] exp_line_pa;
   initial begin
      l2_rd_ack = 1'b0;
      got_ack = 1'b0;
      repeat (5) @(posedge clk);
      rst_l = 1'b1;
      repeat (2) @(posedge clk);

      @(negedge clk);
      mem_addr16 = 36'h0f000008; // PA 0x00f0000080 (line base 0xf0000080, chunk 0)
      mem_req = 1'b1;
      t = 0;
      while (!mem_gnt && t < 100) begin @(posedge clk); t = t + 1; end
      if (!mem_gnt) fail("mem_gnt timeout");
      @(posedge clk);
      @(negedge clk);
      mem_req = 1'b0;

      // wait for L2 request
      t = 0;
      while (!l2_rd_req && t < 100) begin @(posedge clk); t = t + 1; end
      if (!l2_rd_req) fail("l2_rd_req timeout");
      if (l2_rd_addr !== 35'h07800004) begin
         $display("TSB PCX FAIL: l2_rd_addr=%h exp=07800004", l2_rd_addr);
         errors = errors + 1;
      end
      // l2_rd_gnt is combinational, request accepted next edge
      @(posedge clk);
      // one-cycle ack
      @(negedge clk);
      l2_rd_ack = 1'b1;
      @(posedge clk);
      @(negedge clk);
      l2_rd_ack = 1'b0;
      // four beats, chunk 0..3
      for (k = 0; k < 4; k = k + 1) begin
         l2_data_vld = 1'b1;
         l2_chunk_id = k[1:0];
         case (k)
            0: l2_data_corr = line[511:384];
            1: l2_data_corr = line[383:256];
            2: l2_data_corr = line[255:128];
            default: l2_data_corr = line[127:0];
         endcase
         @(posedge clk);
         @(negedge clk);
      end
      l2_data_vld = 1'b0;
      t = 0;
      while (!mem_rvalid && t < 100) begin @(posedge clk); t = t + 1; end
      if (!mem_rvalid) fail("mem_rvalid timeout");
      if (mem_tag !== 64'h1122334455667788) begin
         $display("TSB PCX FAIL: tag=%h", mem_tag); errors = errors + 1;
      end
      if (mem_data !== 64'h99aabbccddeeff00) begin
         $display("TSB PCX FAIL: data=%h", mem_data); errors = errors + 1;
      end

      repeat (5) @(posedge clk);
      if (errors == 0)
         $display("TSB PCX PASS: PCX PQ/PA requester + L2 target + CPX RET_LOAD OK");
      else
         $display("TSB PCX FAIL: errors=%0d", errors);
      $finish;
   end

   initial begin
      repeat (2000) @(posedge clk);
      $display("TSB PCX FAIL: timeout");
      $finish;
   end
endmodule
