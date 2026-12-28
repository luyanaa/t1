// =====================================================================
// port/tb/tb_axi_ecc_policy.v - round-37 AXI ECC backend policy test.
//
// Instantiates the adapter + line master three times with
// ECC_POLICY = ECC_STORED_SIDEBAND (0), ECC_CONTROLLER (1), ECC_NONE (2)
// against small AXI slave stubs:
//   * stored: WUSER carries per-beat ECC; RUSER is decoded (clean / CE /
//     UE); RRESP error forces mecc; ecc_r2 forwards RUSER.
//   * controller & none: WUSER is driven 0; RUSER (garbage) is ignored
//     (no local CE/UE); ecc_r2 is locally computed from returned data;
//     RRESP error still forces mecc (never clean).
// =====================================================================
`timescale 1ns/1ps

module ecc_case #(
   parameter integer ECC_POLICY = 0
) (
   input  wire       clk,
   input  wire       rst_l,
   output reg        done,
   output reg  [7:0] errors
);
   localparam integer STORED = (ECC_POLICY == 0);

   // adapter sctag side
   reg  [34:0] pa = 35'd0;
   reg         rd_req = 1'b0, rd_dummy_req = 1'b0, wr_req = 1'b0;
   reg  [2:0]  rd_req_id = 3'd0;
   reg         wr_data_vld = 1'b0;
   reg  [63:0] wr_data = 64'd0;
   wire        rd_ack, wr_ack, data_vld_r0;
   wire [1:0]  chunk_id_r0;
   wire [2:0]  rd_req_id_r0;
   wire [127:0] data_r2;
   wire [27:0]  ecc_r2;
   wire        mecc_r2, secc_r2, addr_err, proto_err, wr_err;

   // line-master read/write seam
   wire        lm_rd_req, lm_rd_accept, lm_rd_beat_vld, lm_rd_beat_err;
   wire        lm_rd_beat_last;
   wire [33:0] lm_rd_pa;
   wire [2:0]  lm_rd_id, lm_rd_beat_id;
   wire [127:0] lm_rd_beat_data;
   wire [27:0]  lm_rd_beat_ecc;
   wire        lm_wr_req, lm_wr_accept, lm_wr_done, lm_wr_done_err;
   wire        lm_wr_fatal, lm_wr_retry_event;
   wire [33:0] lm_wr_pa;
   wire [511:0] lm_wr_data;
   wire [111:0] lm_wr_ecc;

   // AXI4 master <-> slave stub
   wire [3:0]  awid, arid, bid, rid;
   wire [39:0] awaddr, araddr;
   wire [7:0]  awlen, arlen;
   wire [2:0]  awsize, arsize;
   wire [1:0]  awburst, arburst, bresp, rresp;
   wire        awvalid, awready, wlast, wvalid, wready;
   wire        bvalid, bready, arvalid, arready, rlast, rvalid, rready;
   wire [127:0] wdata, rdata;
   wire [15:0] wstrb;
   wire [27:0] wuser, ruser;

   t1_l2mem_axi_ch #(.ECC_POLICY(ECC_POLICY)) dut (
      .clk(clk), .rst_l(rst_l), .pa(pa),
      .rd_req(rd_req), .rd_req_id(rd_req_id), .rd_dummy_req(rd_dummy_req),
      .wr_req(wr_req), .wr_data_vld(wr_data_vld), .wr_data(wr_data),
      .rd_ack(rd_ack), .wr_ack(wr_ack), .data_vld_r0(data_vld_r0),
      .chunk_id_r0(chunk_id_r0), .rd_req_id_r0(rd_req_id_r0),
      .data_r2(data_r2), .ecc_r2(ecc_r2), .mecc_err_r2(mecc_r2),
      .secc_err_r2(secc_r2), .addr_err(addr_err), .proto_err(proto_err),
      .wr_err(wr_err),
      .lm_rd_req(lm_rd_req), .lm_rd_pa(lm_rd_pa), .lm_rd_id(lm_rd_id),
      .lm_rd_accept(lm_rd_accept),
      .lm_rd_beat_vld(lm_rd_beat_vld), .lm_rd_beat_id(lm_rd_beat_id),
      .lm_rd_beat_data(lm_rd_beat_data), .lm_rd_beat_ecc(lm_rd_beat_ecc),
      .lm_rd_beat_err(lm_rd_beat_err), .lm_rd_beat_last(lm_rd_beat_last),
      .lm_wr_req(lm_wr_req), .lm_wr_pa(lm_wr_pa), .lm_wr_data(lm_wr_data),
      .lm_wr_ecc(lm_wr_ecc), .lm_wr_accept(lm_wr_accept),
      .lm_wr_done(lm_wr_done), .lm_wr_done_err(lm_wr_done_err),
      .lm_wr_fatal(lm_wr_fatal)
   );

   t1_axi_line_master #(.ECC_POLICY(ECC_POLICY)) mst (
      .clk(clk), .rst_l(rst_l),
      .rd_req(lm_rd_req), .rd_pa(lm_rd_pa), .rd_id(lm_rd_id),
      .rd_accept(lm_rd_accept),
      .rd_beat_vld(lm_rd_beat_vld), .rd_beat_id(lm_rd_beat_id),
      .rd_beat_data(lm_rd_beat_data), .rd_beat_ecc(lm_rd_beat_ecc),
      .rd_beat_err(lm_rd_beat_err), .rd_beat_last(lm_rd_beat_last),
      .wr_req(lm_wr_req), .wr_pa(lm_wr_pa), .wr_data(lm_wr_data),
      .wr_ecc(lm_wr_ecc), .wr_accept(lm_wr_accept),
      .wr_done(lm_wr_done), .wr_done_err(lm_wr_done_err),
      .wr_fatal(lm_wr_fatal), .wr_retry_event(lm_wr_retry_event),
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

   // ---------------- ECC helper functions (oracle copy) ----------------
   function [6:0] ecc7;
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
         ecc7 = c;
      end
   endfunction
   function [27:0] ecc28;
      input [127:0] d;
      begin
         ecc28 = {ecc7(d[127:96]), ecc7(d[95:64]),
                  ecc7(d[63:32]),  ecc7(d[31:0])};
      end
   endfunction

   // ---------------- AXI slave stub ----------------
   reg  [127:0] sl_rdata = 128'd0;
   reg  [27:0]  sl_ruser = 28'd0;
   reg  [1:0]   sl_rresp = 2'b00;

   reg          rstate = 1'b0;
   reg  [1:0]   rbeat = 2'd0;
   reg          arready_r = 1'b0;
   reg          rvalid_r = 1'b0;
   reg  [3:0]   rid_r = 4'd0;
   reg  [127:0] rdata_r = 128'd0;
   reg  [27:0]  ruser_r = 28'd0;
   reg  [1:0]   rresp_r = 2'b00;
   reg          rlast_r = 1'b0;

   assign arready = arready_r;
   assign rid = rid_r;
   assign rdata = rdata_r;
   assign ruser = ruser_r;
   assign rresp = rresp_r;
   assign rlast = rlast_r;
   assign rvalid = rvalid_r;

   reg  [1:0]   wstate = 2'd0;
   reg  [1:0]   wbeat = 2'd0;
   reg          awready_r = 1'b0;
   reg          wready_r = 1'b0;
   reg          bvalid_r = 1'b0;
   reg  [1:0]   bresp_r = 2'b00;
   reg  [3:0]   bid_r = 4'd0;
   reg  [27:0]  wuser_cap [0:3];
   reg  [127:0] wdata_cap [0:3];
   integer      w_done_cnt = 0;

   assign awready = awready_r;
   assign wready = wready_r;
   assign bvalid = bvalid_r;
   assign bresp = bresp_r;
   assign bid = bid_r;

   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         rstate <= 1'b0; rbeat <= 2'd0; arready_r <= 1'b0;
         rvalid_r <= 1'b0; rid_r <= 4'd0; rdata_r <= 128'd0;
         ruser_r <= 28'd0; rresp_r <= 2'b00; rlast_r <= 1'b0;
      end else begin
         if (!rstate) begin
            arready_r <= 1'b1;
            if (arvalid && arready_r) begin
               arready_r <= 1'b0;
               rstate    <= 1'b1;
               rbeat     <= 2'd0;
               rid_r     <= arid;
               rdata_r   <= sl_rdata;
               ruser_r   <= sl_ruser;
               rresp_r   <= sl_rresp;
               rvalid_r  <= 1'b1;
               rlast_r   <= 1'b0;
            end
         end else if (rvalid_r && rready) begin
            if (rbeat == 2'd3) begin
               rvalid_r  <= 1'b0;
               rlast_r   <= 1'b0;
               rstate    <= 1'b0;
               arready_r <= 1'b1;
            end else begin
               rbeat     <= rbeat + 2'd1;
               rdata_r   <= sl_rdata;
               ruser_r   <= sl_ruser;
               rresp_r   <= sl_rresp;
               rlast_r   <= (rbeat == 2'd2);
            end
         end
      end
   end

   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         wstate <= 2'd0; wbeat <= 2'd0; awready_r <= 1'b0;
         wready_r <= 1'b0; bvalid_r <= 1'b0; bresp_r <= 2'b00;
         bid_r <= 4'd0; w_done_cnt <= 0;
      end else begin
         case (wstate)
           2'd0: begin
              awready_r <= 1'b1;
              wready_r  <= 1'b0;
              if (awvalid && awready_r) begin
                 awready_r <= 1'b0;
                 wready_r  <= 1'b1;
                 wbeat     <= 2'd0;
                 wstate    <= 2'd1;
              end
           end
           2'd1: begin
              if (wvalid && wready_r) begin
                 wuser_cap[wbeat] <= wuser;
                 wdata_cap[wbeat] <= wdata;
                 if (wlast) begin
                    wready_r  <= 1'b0;
                    bvalid_r  <= 1'b1;
                    bresp_r   <= 2'b00;
                    bid_r     <= 4'd0;
                    wstate    <= 2'd2;
                 end else begin
                    wbeat <= wbeat + 2'd1;
                 end
              end
           end
           default: begin // wait B handshake
              if (bvalid_r && bready) begin
                 bvalid_r   <= 1'b0;
                 wstate     <= 2'd0;
                 w_done_cnt <= w_done_cnt + 1;
              end
           end
         endcase
      end
   end

   // ---------------- read beat collector ----------------
   reg [127:0] got_data [0:3];
   reg [27:0]  got_ecc  [0:3];
   reg         got_mecc [0:3];
   reg         got_secc [0:3];
   integer     nbeats = 0, dbeat = 0;
   reg         v1 = 0, v2 = 0, v3 = 0;
   always @(posedge clk) begin
      v1 <= data_vld_r0; v2 <= v1; v3 <= v2;
      if (data_vld_r0) nbeats <= nbeats + 1;
      if (v3) begin
         got_data[dbeat] <= data_r2;
         got_ecc [dbeat] <= ecc_r2;
         got_mecc[dbeat] <= mecc_r2;
         got_secc[dbeat] <= secc_r2;
         dbeat <= dbeat + 1;
      end
   end

   task fail;
      input [255:0] msg;
      begin
         errors = errors + 1;
         $display("ECC-POLICY[%0d] FAIL: %0s", ECC_POLICY, msg);
      end
   endtask

   task do_read;
      input [39:0] addr;
      input [2:0]  id;
      begin
         nbeats = 0; dbeat = 0;
         @(negedge clk);
         pa = addr[39:5]; rd_req_id = id; rd_req = 1'b1;
         @(negedge clk);
         rd_req = 1'b0;
         while (dbeat < 4) @(posedge clk);
         repeat (2) @(posedge clk);
      end
   endtask

   task do_write;
      input [39:0] addr;
      integer k;
      begin
         w_done_cnt = 0;
         @(negedge clk);
         pa = addr[39:5]; wr_req = 1'b1;
         @(negedge clk);
         wr_req = 1'b0;
         while (!wr_ack) @(negedge clk);
         for (k = 0; k < 8; k = k + 1) begin
            wr_data = 64'h0102030405060700 + k;
            wr_data_vld = 1'b1;
            @(negedge clk);
            wr_data_vld = 1'b0;
            @(negedge clk);
         end
         while (w_done_cnt == 0) @(negedge clk);
         repeat (4) @(negedge clk);
      end
   endtask

   localparam [127:0] RD = 128'h112233445566778899AABBCCDDEEFF00;
   integer k;
   reg fail_any;

   initial begin
      done = 1'b0;
      errors = 8'd0;
      wait (rst_l === 1'b1);
      repeat (5) @(negedge clk);

      // ---- read: clean data, stored/garbage ruser ----
      sl_rdata = RD;
      sl_ruser = STORED ? ecc28(RD) : 28'hA5A5A5A;
      sl_rresp = 2'b00;
      do_read(40'h00_0010_0000, 3'd1);
      for (k = 0; k < 4; k = k + 1) begin
         if (got_data[k] !== RD)       fail("clean read data mismatch");
         if (got_mecc[k] !== 1'b0)     fail("clean read raised mecc");
         if (got_secc[k] !== 1'b0)     fail("clean read raised secc");
         if (STORED) begin
            if (got_ecc[k] !== ecc28(RD))
               fail("stored mode did not forward RUSER ecc");
         end else begin
            if (got_ecc[k] !== ecc28(RD))
               fail("non-stored mode ecc_r2 not computed from data");
         end
      end

      if (STORED) begin
         // single-bit data error vs stored ECC -> secc, raw data out
         sl_rdata = RD ^ 128'h1;
         sl_ruser = ecc28(RD);
         do_read(40'h00_0010_0040, 3'd2);
         for (k = 0; k < 4; k = k + 1) begin
            if (got_mecc[k] !== 1'b0) fail("stored CE misclassified mecc");
            if (got_secc[k] !== 1'b1) fail("stored CE secc missing");
            if (got_data[k] !== (RD ^ 128'h1))
               fail("stored CE altered raw data path");
            if (got_ecc[k] !== ecc28(RD))
               fail("stored CE did not return stored ecc");
         end
         // double-bit data error vs stored ECC -> mecc, secc=0
         sl_rdata = RD ^ 128'h3;
         sl_ruser = ecc28(RD);
         do_read(40'h00_0010_0080, 3'd3);
         for (k = 0; k < 4; k = k + 1) begin
            if (got_mecc[k] !== 1'b1) fail("stored UE mecc missing");
            if (got_secc[k] !== 1'b0) fail("stored UE secc overlap");
         end
      end else begin
         // controller/none: garbage RUSER with a bit-flipped data must
         // NOT raise local CE/UE (local DRAM ECC decode disabled)
         sl_rdata = RD ^ 128'h3;
         sl_ruser = 28'h5A5A5A5;
         do_read(40'h00_0010_0040, 3'd2);
         for (k = 0; k < 4; k = k + 1) begin
            if (got_mecc[k] !== 1'b0) fail("non-stored local mecc asserted");
            if (got_secc[k] !== 1'b0) fail("non-stored local secc asserted");
            if (got_ecc[k] !== ecc28(RD ^ 128'h3))
               fail("non-stored ecc_r2 wrong");
         end
      end

      // ---- RRESP error forces mecc in every policy ----
      sl_rdata = RD;
      sl_ruser = STORED ? ecc28(RD) : 28'hFFFFFFF;
      sl_rresp = 2'b10;
      do_read(40'h00_0010_00C0, 3'd4);
      for (k = 0; k < 4; k = k + 1) begin
         if (got_mecc[k] !== 1'b1) fail("RRESP error did not force mecc");
         if (got_secc[k] !== 1'b0) fail("RRESP error secc overlap");
      end
      sl_rresp = 2'b00;

      // ---- write: WUSER sideband policy ----
      do_write(40'h00_0020_0000);
      for (k = 0; k < 4; k = k + 1) begin
         if (STORED) begin
            if (wuser_cap[k] !== ecc28(wdata_cap[k]))
               fail("stored write WUSER != per-beat ECC");
         end else begin
            if (wuser_cap[k] !== 28'd0)
               fail("non-stored write WUSER not zero");
         end
      end
      if (proto_err)  fail("proto_err raised");
      if (addr_err)   fail("addr_err raised");
      if (wr_err)     fail("wr_err raised");
      if (wr_fatal_lm) fail("wr_fatal raised");

      if (STORED)
         $display("ECC-POLICY[%0d] STORED_SIDEBAND: done errors=%0d",
                  ECC_POLICY, errors);
      else if (ECC_POLICY == 1)
         $display("ECC-POLICY[%0d] CONTROLLER: done errors=%0d",
                  ECC_POLICY, errors);
      else
         $display("ECC-POLICY[%0d] NONE: done errors=%0d",
                  ECC_POLICY, errors);
      done = 1'b1;
   end

   wire wr_fatal_lm = lm_wr_fatal;
endmodule

module tb_axi_ecc_policy;
   reg clk = 1'b0;
   reg rst_l = 1'b0;
   always #5 clk = ~clk;

   wire d0, d1, d2;
   wire [7:0] e0, e1, e2;

   ecc_case #(.ECC_POLICY(0)) c_stored (.clk(clk), .rst_l(rst_l),
                                         .done(d0), .errors(e0));
   ecc_case #(.ECC_POLICY(1)) c_ctrl   (.clk(clk), .rst_l(rst_l),
                                         .done(d1), .errors(e1));
   ecc_case #(.ECC_POLICY(2)) c_none   (.clk(clk), .rst_l(rst_l),
                                         .done(d2), .errors(e2));

   initial begin
      repeat (10) @(posedge clk);
      rst_l = 1'b1;
      wait (d0 === 1'b1 && d1 === 1'b1 && d2 === 1'b1);
      #1;
      if (e0 != 0 || e1 != 0 || e2 != 0)
         $display("AXI ECC POLICY FAIL: errors stored=%0d ctrl=%0d none=%0d",
                  e0, e1, e2);
      else
         $display("AXI ECC POLICY PASS: stored-sideband / controller / none");
      $finish;
   end

   initial begin
      repeat (50000) @(posedge clk);
      $display("AXI ECC POLICY FAIL: timeout done=%b%b%b", d0, d1, d2);
      $finish;
   end
endmodule
