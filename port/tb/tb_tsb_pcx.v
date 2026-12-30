// =====================================================================
// port/tb/tb_tsb_pcx.v - unit test for t1_tsb_pcx_requester +
// t1_tsb_l2_target PCX PQ/PA -> sctag read -> CPX RET_LOAD path,
// including per-transaction ECC-state isolation (UE/CE/RRESP-error
// followed by clean requests).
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
   integer k, j;
   initial begin
      line = 512'd0;
      for (k = 0; k < 8; k = k + 1) begin
         line[511 - k*8 -: 8]       = (64'h1122334455667788 >> (8*(7-k))) & 8'hff;
         line[511 - (8+k)*8 -: 8]   = (64'h99aabbccddeeff00 >> (8*(7-k))) & 8'hff;
      end
   end

   localparam [63:0] EXPECT_TAG  = 64'h1122334455667788;
   localparam [63:0] EXPECT_DATA = 64'h99aabbccddeeff00;
   localparam [39:0] TEST_PA     = 40'h00_f000_0080;

   integer errors = 0;
   task fail;
      input [8*100-1:0] msg;
      begin
         errors = errors + 1;
         $display("TSB PCX FAIL: %0s (t=%0t)", msg, $time);
      end
   endtask

   // Capture the CPX error field on each CPX response pulse.
   reg [1:0] cpx_err_seen;
   always @(negedge clk)
      if (cpx_rdy) cpx_err_seen <= cpx_data[138:137];

   reg [63:0] cap_tag, cap_data;
   reg [1:0]  cap_err;
   integer t;

   task do_txn;
      input [39:0] pa;
      input [1:0]  err_bits;  // {mecc, secc} injected on err_beat
      input integer err_beat;
      begin
         @(negedge clk);
         mem_addr16 = pa[39:4];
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
         if (l2_rd_addr !== pa[39:5]) begin
            $display("TSB PCX FAIL: l2_rd_addr=%h exp=%h", l2_rd_addr, pa[39:5]);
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
         for (j = 0; j < 4; j = j + 1) begin
            l2_data_vld = 1'b1;
            l2_chunk_id = j[1:0];
            case (j)
               0: l2_data_corr = line[511:384];
               1: l2_data_corr = line[383:256];
               2: l2_data_corr = line[255:128];
               default: l2_data_corr = line[127:0];
            endcase
            l2_mecc = (j == err_beat) && err_bits[1];
            l2_secc = (j == err_beat) && err_bits[0];
            @(posedge clk);
            @(negedge clk);
         end
         l2_data_vld = 1'b0;
         l2_mecc = 1'b0;
         l2_secc = 1'b0;

         t = 0;
         while (!mem_rvalid && t < 100) begin @(posedge clk); t = t + 1; end
         if (!mem_rvalid) fail("mem_rvalid timeout");
         cap_tag  = mem_tag;
         cap_data = mem_data;
         cap_err  = cpx_err_seen;
         repeat (5) @(posedge clk);
      end
   endtask

   initial begin
      l2_rd_ack = 1'b0;
      cpx_err_seen = 2'b00;
      repeat (5) @(posedge clk);
      rst_l = 1'b1;
      repeat (2) @(posedge clk);

      // 1. A UE -> B clean must return normal data (no stuck UE).
      do_txn(TEST_PA, 2'b10, 0);
      if (cap_err !== 2'b10) fail("A UE cpx error field not 10");
      if (cap_tag !== 64'd0 || cap_data !== 64'd0)
         fail("A UE requester did not zero response");
      do_txn(TEST_PA, 2'b00, 0);
      if (cap_err !== 2'b00) fail("B after UE inherited CPX error");
      if (cap_tag !== EXPECT_TAG || cap_data !== EXPECT_DATA)
         fail("B after UE data mismatch");

      // 2. A CE -> B clean must not carry CE on B.
      do_txn(TEST_PA, 2'b01, 0);
      if (cap_err !== 2'b01) fail("A CE cpx error field not 01");
      if (cap_tag !== EXPECT_TAG || cap_data !== EXPECT_DATA)
         fail("A CE corrected data mismatch");
      do_txn(TEST_PA, 2'b00, 0);
      if (cap_err !== 2'b00) fail("B after CE inherited CE flag");
      if (cap_tag !== EXPECT_TAG || cap_data !== EXPECT_DATA)
         fail("B after CE data mismatch");

      // 3. AXI RRESP error forced-mecc on a middle beat -> B clean.
      do_txn(TEST_PA, 2'b10, 2);
      if (cap_err !== 2'b10) fail("A RRESP-error cpx error field not 10");
      if (cap_tag !== 64'd0 || cap_data !== 64'd0)
         fail("A RRESP-error requester did not zero response");
      do_txn(TEST_PA, 2'b00, 0);
      if (cap_err !== 2'b00) fail("B after RRESP-error inherited error");
      if (cap_tag !== EXPECT_TAG || cap_data !== EXPECT_DATA)
         fail("B after RRESP-error data mismatch");

      if (errors == 0)
         $display("TSB PCX PASS: PCX PQ/PA requester + L2 target + CPX RET_LOAD + ECC txn isolation OK");
      else
         $display("TSB PCX FAIL: errors=%0d", errors);
      $finish;
   end

   initial begin
      repeat (5000) @(posedge clk);
      $display("TSB PCX FAIL: timeout");
      $finish;
   end
endmodule
