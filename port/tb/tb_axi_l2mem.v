// ---------------------------------------------------------------------
// tb_axi_l2mem.v - unit test for the 7.1 AXI memory adapter stack:
// t1_l2mem_axi_ch + t1_axi_line_master + axi_sram_model.
//
// The sctag-facing contract checks mirror tb_l2mem's essentials, plus
// the AXI-specific hard requirements:
//   1. read: 4 beats, critical-chunk-first wrap order, data/ecc correct
//   2. two outstanding FBIDs keep their ids, strict acceptance order
//   3. write: wr_ack BEFORE any data; 8x64b beats commit; read-back
//      matches incl. ecc (write beats arrive with 20-cycle gaps - the
//      no-timeout requirement)
//   4. rd_dummy_req: 4 zero beats, no errors
//   5. RAW: a read to a line whose write is mid-collection or in-flight
//      returns the NEW data (waits for BRESP)
//   6. wr_req while busy: the pulse is captured (pending latch), acked
//      after the first write completes, and commits independently
//   7. WAR: write issue waits for an in-flight same-line read burst
//   8. 8-FBID storm: exactly-once completion per accepted id
//   9. RRESP error: affected beats raise mecc, never masquerade clean
//  10. BRESP error (permanent): bounded retry then fatal escalation.
//      RETRY_BOUND+1 errors -> sticky wr_fatal/wr_err, exactly
//      RETRY_BOUND wr_retry_event pulses, wedge (no rd_accept/awvalid/
//      wvalid/wr_done ever again)
//  11. BRESP error (transient): one retry succeeds, wr_done pulses,
//      no wr_fatal, readback correct, exactly 1 wr_retry_event
//  12. WAR (header item 7, numbered after 11): write issue waits for an
//      in-flight same-line read burst; no AW/lm_wr_accept until the
//      read's last beat; read returns OLD data, write then commits,
//      post-write readback returns NEW data
// ---------------------------------------------------------------------
`timescale 1ns/1ps

module tb_axi_l2mem;
   reg clk = 1'b0;
   reg rst_l = 1'b0;
   always #5 clk = ~clk;

   reg  [34:0] pa;
   reg         rd_req, rd_dummy_req, wr_req, wr_data_vld;
   reg  [2:0]  rd_req_id;
   reg  [63:0] wr_data;
   wire        rd_ack, wr_ack, data_vld_r0, addr_err, proto_err, wr_err;
   wire [1:0]  chunk_id_r0;
   wire [2:0]  rd_req_id_r0;
   wire [127:0] data_r2;
   wire [27:0]  ecc_r2;
   wire         mecc_err_r2, secc_err_r2;

   // adapter <-> master
   wire        lm_rd_req, lm_rd_accept;
   wire [33:0] lm_rd_pa;
   wire [2:0]  lm_rd_id;
   wire        lm_rd_beat_vld, lm_rd_beat_err, lm_rd_beat_last;
   wire [2:0]  lm_rd_beat_id;
   wire [127:0] lm_rd_beat_data;
   wire [27:0]  lm_rd_beat_ecc;
   wire        lm_wr_req, lm_wr_accept, lm_wr_done, lm_wr_done_err;
   wire        lm_wr_fatal, lm_wr_retry_event;
   wire [33:0] lm_wr_pa;
   wire [511:0] lm_wr_data;
   wire [111:0] lm_wr_ecc;

   // master <-> sram AXI
   wire [3:0]  awid, bid, arid, rid;
   wire [39:0] awaddr, araddr;
   wire [7:0]  awlen, arlen;
   wire [2:0]  awsize, arsize;
   wire [1:0]  awburst, arburst;
   wire        awvalid, awready, wvalid, wready, wlast;
   wire [127:0] wdata, rdata;
   wire [15:0] wstrb;
   wire [27:0] wuser, ruser;
   wire [1:0]  bresp, rresp;
   wire        bvalid, bready, arvalid, arready, rvalid, rready, rlast;

   integer errors;
   initial errors = 0;

   task fail;
      input [255:0] msg;
      begin
         errors = errors + 1;
         $display("FAIL: %0s", msg);
      end
   endtask

   t1_l2mem_axi_ch dut (
      .clk(clk), .rst_l(rst_l), .pa(pa),
      .rd_req(rd_req), .rd_req_id(rd_req_id), .rd_dummy_req(rd_dummy_req),
      .wr_req(wr_req), .wr_data_vld(wr_data_vld), .wr_data(wr_data),
      .rd_ack(rd_ack), .wr_ack(wr_ack), .data_vld_r0(data_vld_r0),
      .chunk_id_r0(chunk_id_r0), .rd_req_id_r0(rd_req_id_r0),
      .data_r2(data_r2), .ecc_r2(ecc_r2), .mecc_err_r2(mecc_err_r2),
      .secc_err_r2(secc_err_r2), .addr_err(addr_err), .proto_err(proto_err),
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

   t1_axi_line_master mst (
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

   // ---- helpers ------------------------------------------------------
   function [6:0] ecc7;
      input [31:0] d;
      reg [6:0] c;
      reg x;
      begin
         c[0] = d[0]^d[1]^d[3]^d[4]^d[6]^d[8]^d[10]^d[11]^d[13]^d[15]^d[17]^d[19]^d[21]^d[23]^d[25]^d[26]^d[28]^d[30];
         c[1] = d[0]^d[2]^d[3]^d[5]^d[6]^d[9]^d[10]^d[12]^d[13]^d[16]^d[17]^d[20]^d[21]^d[24]^d[25]^d[27]^d[28]^d[31];
         c[2] = d[1]^d[2]^d[3]^d[7]^d[8]^d[9]^d[10]^d[14]^d[15]^d[16]^d[17]^d[22]^d[23]^d[24]^d[25]^d[29]^d[30]^d[31];
         // canonical SECDED: c3 has NO d[31]; c[6] is p6 overall parity,
         // not 0.  This tb is the oracle - the golden-vector checks
         // below (G0..G8) pin it to values computed independently from
         // zzecc_sctag_ecc39 so a copy-paste of a broken DUT encoder
         // cannot pass again (round-13 escape: tb and both DUT copies
         // shared the same two bugs, encode/decode self-consistent but
         // bit-inexact against the sctag decoder).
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
         ecc28 = {ecc7(d[127:96]), ecc7(d[95:64]), ecc7(d[63:32]), ecc7(d[31:0])};
      end
   endfunction

   // test data pattern: byte b of the line holds b
   function [63:0] pat_word;
      input integer k;
      integer j;
      reg [63:0] w;
      begin
         w = 64'b0;
         for (j = 0; j < 8; j = j + 1)
           w = (w << 8) | ((k * 8 + j) & 63);
         pat_word = w;
      end
   endfunction
   function [127:0] exp_chunk;
      input integer c;
      begin
         exp_chunk = {pat_word(2*c), pat_word(2*c+1)};
      end
   endfunction

   task load_pattern;
      input [39:0] base;
      integer k;
      begin
         for (k = 0; k < 8; k = k + 1)
           mem.mem_write64(base + k * 8, pat_word(k));
      end
   endtask

   // beat collectors: capture one 4-beat group
   integer nbeats;
   reg [1:0] got_chunk [0:31];
   reg [2:0] got_id    [0:31];
   reg [127:0] got_data [0:31];
   reg [27:0]  got_ecc  [0:31];
   reg         got_mecc [0:31];
   always @(posedge clk) begin
      if (data_vld_r0) begin
         got_chunk[nbeats] <= chunk_id_r0;
         got_id   [nbeats] <= rd_req_id_r0;
         nbeats <= nbeats + 1;
      end
   end
   // data staging: data_r2 is 3 cycles after data_vld_r0
   reg v1, v2, v3;
   integer dbeat;
   always @(posedge clk) begin
      v1 <= data_vld_r0; v2 <= v1; v3 <= v2;
      if (v3) begin   // data_r2 is valid exactly 3 cycles after vld
         got_data[dbeat] <= data_r2;
         got_ecc [dbeat] <= ecc_r2;
         got_mecc[dbeat] <= mecc_err_r2;
         dbeat <= dbeat + 1;
      end
   end

   task reset_collect;
      begin nbeats = 0; dbeat = 0; end
   endtask

   // write-error observability monitors (checks 10/11)
   integer nretry, nberr, wdone_cnt;
   always @(posedge clk) begin
      if (lm_wr_retry_event) nretry <= nretry + 1;
      if (bvalid && bready && (bresp != 2'b00)) nberr <= nberr + 1;
      if (lm_wr_done) wdone_cnt <= wdone_cnt + 1;
   end

   // wait for N fill beats then check the group
   task wait_beats;
      input integer n;
      input integer timeout;
      integer t;
      begin
         t = 0;
         while (dbeat < n && t < timeout) begin
            @(posedge clk); t = t + 1;
         end
         if (dbeat < n) fail("timeout waiting for fill beats");
      end
   endtask

   // drive one read request
   task do_read;
      input [39:0] byte_pa;
      input [2:0]  id;
      input        dum;
      begin
         @(negedge clk);
         pa = byte_pa[39:5];
         rd_req_id = id;
         rd_dummy_req = dum;
         rd_req = 1'b1;
         @(negedge clk);
         rd_req = 1'b0;
         rd_dummy_req = 1'b0;
      end
   endtask

   task do_write;
      input [39:0] byte_pa;
      input integer gap;     // cycles between data beats
      integer k;
      begin
         @(negedge clk);
         pa = byte_pa[39:5];
         wr_req = 1'b1;
         @(negedge clk);
         wr_req = 1'b0;
         // wait for ack
         while (!wr_ack) @(negedge clk);
         // now the 8 data beats, big-endian word order, with gaps
         for (k = 0; k < 8; k = k + 1) begin
            wr_data = pat_word(k);
            wr_data_vld = 1'b1;
            @(negedge clk);
            wr_data_vld = 1'b0;
            repeat (gap) @(negedge clk);
         end
      end
   endtask

   // -------------------------------------------------------------------
   integer bi;
   reg [39:0] BASE1, BASE2, BASE3;
   initial begin
      BASE1 = 40'h00_0100_0000;
      BASE2 = 40'h00_0200_0000;
      BASE3 = 40'h00_0300_0000;
      pa = 0; rd_req = 0; rd_dummy_req = 0; wr_req = 0;
      wr_data_vld = 0; rd_req_id = 0; wr_data = 0;
      nbeats = 0; dbeat = 0; v1 = 0; v2 = 0; v3 = 0;
      nretry = 0; nberr = 0; wdone_cnt = 0;
      repeat (4) @(negedge clk);
      rst_l = 1'b1;
      repeat (2) @(negedge clk);

      // ===== check 0: golden SECDED vectors ===========================
      // Independently computed from zzecc_sctag_ecc39 (canonical, the
      // same equations dram_l2mem carries) - pins the tb oracle so the
      // DUT copies cannot drift as a set.  The round-13 ras_ceue escape
      // (d[31] in c3, c[6]=0 instead of p6) passed this suite precisely
      // because tb and both DUT copies shared the bugs.
      if (ecc7(32'hC0DE0003) !== 7'h48) fail("c0: golden C0DE0003");
      if (ecc7(32'hC0DE0001) !== 7'h0D) fail("c0: golden C0DE0001");
      if (ecc7(32'hC0DE0000) !== 7'h4E) fail("c0: golden C0DE0000");
      if (ecc7(32'h00000000) !== 7'h00) fail("c0: golden 00000000");
      if (ecc7(32'hFFFFFFFF) !== 7'h18) fail("c0: golden FFFFFFFF");
      if (ecc7(32'h80000000) !== 7'h26) fail("c0: golden 80000000");
      if (ecc7(32'h00000001) !== 7'h43) fail("c0: golden 00000001");
      if (ecc7(32'hDEADBEEF) !== 7'h63) fail("c0: golden DEADBEEF");
      if (ecc7(32'h12345678) !== 7'h6D) fail("c0: golden 12345678");
      $display("check0 golden-ecc done errors=%0d", errors);

      // ===== check 1: basic read, critical chunk first, PA[5]=0 ======
      load_pattern(BASE1);
      reset_collect;
      do_read(BASE1, 3'd2, 1'b0);
      wait_beats(4, 200);
      if (got_id[0] !== 3'd2) fail("c1: id mismatch");
      if (got_chunk[0] !== 2'd0 || got_chunk[1] !== 2'd1 ||
          got_chunk[2] !== 2'd2 || got_chunk[3] !== 2'd3)
         fail("c1: chunk order wrong for PA5=0");
      if (got_data[0] !== exp_chunk(0) || got_data[3] !== exp_chunk(3))
         fail("c1: data mismatch");
      if (got_ecc[0] !== ecc28(exp_chunk(0)))
         fail("c1: ecc mismatch");
      $display("check1 done errors=%0d", errors);

      // ===== check 1b: PA[5]=1 wrap order =====
      reset_collect;
      do_read(BASE1 + 40'h20, 3'd3, 1'b0);
      wait_beats(4, 200);
      if (got_chunk[0] !== 2'd2 || got_chunk[1] !== 2'd3 ||
          got_chunk[2] !== 2'd0 || got_chunk[3] !== 2'd1)
         fail("c1b: wrap order wrong for PA5=1");
      if (got_data[0] !== exp_chunk(2))
         fail("c1b: critical chunk data wrong");
      $display("check1b done errors=%0d", errors);

      // ===== check 2: two outstanding FBIDs, acceptance order ========
      reset_collect;
      @(negedge clk);
      pa = BASE1[39:5]; rd_req_id = 3'd1; rd_req = 1'b1;
      @(negedge clk);
      rd_req_id = 3'd4;   // back-to-back second request, different line
      pa = BASE2[39:5];
      @(negedge clk);
      rd_req = 1'b0;
      load_pattern(BASE2);
      wait_beats(8, 400);
      if (got_id[0] !== 3'd1 || got_id[4] !== 3'd4)
         fail("c2: FBID ordering wrong");
      $display("check2 done errors=%0d", errors);

      // ===== check 3: write with 20-cycle gaps, read-back matches ====
      do_write(BASE2, 20);
      repeat (40) @(negedge clk);   // let the AXI write retire
      reset_collect;
      do_read(BASE2, 3'd5, 1'b0);
      wait_beats(4, 300);
      if (got_data[0] !== exp_chunk(0) || got_data[1] !== exp_chunk(1) ||
          got_data[2] !== exp_chunk(2) || got_data[3] !== exp_chunk(3))
         fail("c3: write read-back mismatch");
      if (got_ecc[2] !== ecc28(exp_chunk(2)))
         fail("c3: ecc mismatch after write");
      if (proto_err) fail("c3: proto_err raised");
      $display("check3 done errors=%0d", errors);

      // ===== check 4: dummy read = 4 zero beats, no errors ===========
      reset_collect;
      do_read(BASE1, 3'd6, 1'b1);
      wait_beats(4, 200);
      if (got_data[0] !== 128'd0 || got_data[3] !== 128'd0)
         fail("c4: dummy payload nonzero");
      if (got_mecc[0] || got_mecc[1] || got_mecc[2] || got_mecc[3])
         fail("c4: dummy raised errors");
      $display("check4 done errors=%0d", errors);

      // ===== check 5: RAW - read during write collection =============
      // start a slow write to BASE3, then immediately read BASE3:
      // the read must wait for the write and return NEW data.
      load_pattern(BASE3);
      @(negedge clk);
      pa = BASE3[39:5];
      wr_req = 1'b1;
      @(negedge clk);
      wr_req = 1'b0;
      while (!wr_ack) @(negedge clk);
      // drip 4 beats slowly
      for (bi = 0; bi < 4; bi = bi + 1) begin
         wr_data = pat_word(bi) ^ 64'hffff_ffff_ffff_ffff;
         wr_data_vld = 1'b1;
         @(negedge clk);
         wr_data_vld = 1'b0;
         repeat (10) @(negedge clk);
      end
      // read the same line NOW - mid-collection
      reset_collect;
      do_read(BASE3, 3'd0, 1'b0);
      // finish the write
      for (bi = 4; bi < 8; bi = bi + 1) begin
         wr_data = pat_word(bi) ^ 64'hffff_ffff_ffff_ffff;
         wr_data_vld = 1'b1;
         @(negedge clk);
         wr_data_vld = 1'b0;
         repeat (4) @(negedge clk);
      end
      wait_beats(4, 600);
      if (got_data[0] !== {pat_word(0) ^ 64'hffff_ffff_ffff_ffff,
                           pat_word(1) ^ 64'hffff_ffff_ffff_ffff})
         fail("c5: RAW read did not return the new data");
      $display("check5 done errors=%0d", errors);

      // ===== check 6: wr_req while busy - pending latch ==============
      // write BASE3 (inverted), and mid-collection request a write of
      // BASE1; the second pulse must be captured, acked after the first
      // completes, and both must commit.
      @(negedge clk);
      pa = BASE3[39:5];
      wr_req = 1'b1;
      @(negedge clk);
      wr_req = 1'b0;
      while (!wr_ack) @(negedge clk);
      wr_data = 64'hdead_beef_0000_0000; wr_data_vld = 1'b1;
      @(negedge clk);
      wr_data_vld = 1'b0;
      // fire the second wr_req NOW (slot busy collecting)
      pa = BASE1[39:5];
      wr_req = 1'b1;
      @(negedge clk);
      wr_req = 1'b0;
      pa = BASE3[39:5];
      // complete the first write quickly
      for (bi = 1; bi < 8; bi = bi + 1) begin
         wr_data = 64'hdead_beef_0000_0000 + bi;
         wr_data_vld = 1'b1;
         @(negedge clk);
         wr_data_vld = 1'b0;
      end
      // wait for the second ack
      begin : wait_ack2
         integer t;
         t = 0;
         while (!wr_ack && t < 500) begin
            @(negedge clk); t = t + 1;
         end
         if (!wr_ack) fail("c6: pending write never acked");
      end
      // service the second write's data beats
      for (bi = 0; bi < 8; bi = bi + 1) begin
         wr_data = 64'hcafe_f000_0000_0000 + bi;
         wr_data_vld = 1'b1;
         @(negedge clk);
         wr_data_vld = 1'b0;
      end
      repeat (60) @(negedge clk);
      // verify both lines in memory
      begin : verify6
         reg [63:0] r0, r1;
         mem.mem_read64(BASE3, r0);
         mem.mem_read64(BASE1, r1);
         if (r0 !== 64'hdead_beef_0000_0000)
            fail("c6: first write not committed");
         if (r1 !== 64'hcafe_f000_0000_0000)
            fail("c6: second (pending) write not committed");
      end
      $display("check6 done errors=%0d", errors);

      // ===== check 8: 8-FBID storm, exactly-once =====================
      begin : storm
         integer f;
         reg [2:0] ids [0:7];
         ids[0]=0; ids[1]=1; ids[2]=2; ids[3]=3;
         ids[4]=4; ids[5]=5; ids[6]=6; ids[7]=7;
         reset_collect;
         for (f = 0; f < 8; f = f + 1) begin
            @(negedge clk);
            pa = (BASE1 + f*64) >> 5;
            rd_req_id = ids[f];
            rd_req = 1'b1;
         end
         @(negedge clk);
         rd_req = 1'b0;
         // preload those lines so data is meaningful
         for (f = 0; f < 8; f = f + 1)
            load_pattern(BASE1 + f*64);
         wait_beats(32, 2000);
         // strict acceptance order: beats 0-3 id0, 4-7 id1, ...
         for (f = 0; f < 8; f = f + 1) begin
            if (got_id[f*4] !== ids[f])
               fail("c8: storm ordering violation");
         end
      end
      $display("check8 done errors=%0d", errors);

      // ===== check 9: RRESP error forces mecc =========================
      mem.set_err(BASE2[39:6], 2'd0);
      reset_collect;
      do_read(BASE2, 3'd7, 1'b0);
      wait_beats(4, 300);
      if (!(got_mecc[0] && got_mecc[1] && got_mecc[2] && got_mecc[3]))
         fail("c9: RRESP error did not raise mecc on all beats");
      mem.clear_err(2'd0);
      $display("check9 done errors=%0d", errors);

      // ===== check 10: permanent BRESP error -> retries -> WFATAL =====
      // Error slot 1 stays armed for write line BASE3.  Every attempt
      // gets SLVERR: RETRY_BOUND retries (4 wr_retry_event pulses) then
      // the 5th non-OKAY response escalates to WFATAL.  wr_done never
      // pulses, wr_fatal/wr_err go high, and the machine wedges.
      mem.set_err(BASE3[39:6], 2'd1);
      if (wr_err) fail("c10: wr_err raised before any error");
      nretry = 0; nberr = 0; wdone_cnt = 0;
      do_write(BASE3, 0);
      begin : c10_wait_fatal
         integer t;
         t = 0;
         while (!lm_wr_fatal && t < 2000) begin
            @(negedge clk); t = t + 1;
         end
         if (!lm_wr_fatal) fail("c10: wr_fatal never asserted");
      end
      repeat (10) @(negedge clk);
      if (lm_wr_fatal !== 1'b1) fail("c10: wr_fatal not high");
      if (wr_err      !== 1'b1) fail("c10: wr_err not high after fatal");
      if (nberr       !== 5)    fail("c10: expected RETRY_BOUND+1=5 BRESP errors");
      if (nretry      !== 4)    fail("c10: expected RETRY_BOUND=4 wr_retry_event");
      if (wdone_cnt   !== 0)    fail("c10: wr_done pulsed during retries/fatal");
      // observable wedge: reads are never accepted, no write AXI activity,
      // no further wr_done.
      reset_collect;
      do_read(BASE1, 3'd2, 1'b0);
      begin : c10_wedge
         integer t;
         reg bad;
         bad = 1'b0;
         for (t = 0; t < 150; t = t + 1) begin
            @(negedge clk);
            if (lm_rd_accept) bad = 1'b1;
            if (awvalid || wvalid) bad = 1'b1;
            if (lm_wr_done) bad = 1'b1;
         end
         if (bad) fail("c10: wedge violated (activity after fatal)");
      end
      if (dbeat !== 0)     fail("c10: read beats returned after fatal");
      if (wdone_cnt !== 0) fail("c10: wr_done pulsed after fatal");
      $display("check10 done errors=%0d", errors);

      // reset clears the fatal wedge so the transient check can run.
      mem.clear_err(2'd1);
      @(negedge clk); rst_l = 1'b0;
      repeat (4) @(negedge clk);
      rst_l = 1'b1;
      repeat (2) @(negedge clk);
      if (lm_wr_fatal) fail("c10: wr_fatal survived reset");
      if (wr_err)      fail("c10: wr_err survived reset");

      // ===== check 11: transient BRESP error -> one retry succeeds =====
      // Slot 2 is armed before the write, so the first BRESP is SLVERR.
      // The master re-issues from its retained wline/wecc/wpa.  The tb
      // clears the slot as soon as that first error response is visible
      // on B (bvalid&&bready&&bresp!=OKAY), many cycles before the retry
      // reaches AW/WDATA/commit, so the retry's BRESP is OKAY.
      nretry = 0; nberr = 0; wdone_cnt = 0;
      mem.set_err(BASE3[39:6], 2'd2);
      do_write(BASE3, 0);
      begin : c11_first_err
         integer t;
         reg seen;
         seen = 1'b0;
         t = 0;
         while (!seen && t < 500) begin
            @(negedge clk);
            if (bvalid && bready && (bresp != 2'b00)) seen = 1'b1;
            else t = t + 1;
         end
         if (!seen) fail("c11: first BRESP error never observed");
      end
      mem.clear_err(2'd2);
      begin : c11_wait_done
         integer t;
         t = 0;
         while (!lm_wr_done && t < 500) begin
            @(negedge clk); t = t + 1;
         end
         if (!lm_wr_done) fail("c11: write did not complete after transient");
      end
      repeat (10) @(negedge clk);
      if (nretry    !== 1) fail("c11: expected exactly 1 wr_retry_event");
      if (lm_wr_fatal)     fail("c11: wr_fatal asserted on transient");
      if (wr_err)          fail("c11: wr_err asserted on transient");
      if (wdone_cnt !== 1) fail("c11: wr_done did not pulse exactly once");
      // readback: both attempts wrote the same full line (idempotent)
      reset_collect;
      do_read(BASE3, 3'd4, 1'b0);
      wait_beats(4, 400);
      if (got_data[0] !== exp_chunk(0) || got_data[1] !== exp_chunk(1) ||
          got_data[2] !== exp_chunk(2) || got_data[3] !== exp_chunk(3))
         fail("c11: readback mismatch after transient retry");
      $display("check11 done errors=%0d", errors);

      // ===== check 12 (WAR): write issue waits for in-flight read ====
      // Header item 7, implemented as check12 after 11 to keep all
      // existing check numbers/outputs unchanged.  Contract from the
      // adapter: war_hazard holds a read line in ST_FILLING from blocking
      // write issue (wstate==WS_READY && !war_hazard).  A same-line read
      // is accepted first; while its R burst streams we pulse wr_req for
      // the same line and drive all 8 write data beats with no gaps, so
      // the write reaches WS_READY while the read is still ST_FILLING.
      // Expectation: no lm_wr_accept/AW until the read's last beat has
      // been captured (then the write proceeds and commits), the read
      // returns OLD data (it was accepted first), and a post-write
      // readback returns NEW data.
      begin : c12_war
         reg [39:0] L;
         integer k;
         integer t;
         reg saw_last;
         reg aw_early;
         reg accept_early;
         reg war_stall_seen;
         L = 40'h00_0400_0000;
         // old contents via backdoor
         for (k = 0; k < 8; k = k + 1)
           mem.mem_write64(L + k*8, pat_word(k));
         reset_collect;
         nretry = 0; nberr = 0; wdone_cnt = 0;
         // issue read of L (accepted first)
         @(negedge clk);
         pa = L[39:5]; rd_req_id = 3'd1; rd_dummy_req = 1'b0; rd_req = 1'b1;
         @(negedge clk);
         rd_req = 1'b0;
         // immediately pulse wr_req for the same line
         wr_req = 1'b1;
         @(negedge clk);
         wr_req = 1'b0;
         while (!wr_ack) @(negedge clk);
         // stream all 8 write beats back-to-back, monitoring WAR
         saw_last = 1'b0;
         aw_early = 1'b0;
         accept_early = 1'b0;
         war_stall_seen = 1'b0;
         for (k = 0; k < 8; k = k + 1) begin
            wr_data = ~pat_word(k);
            wr_data_vld = 1'b1;
            @(negedge clk);
            wr_data_vld = 1'b0;
            if (dut.wstate == 2'd2 && dut.war_hazard) war_stall_seen = 1'b1;
            if (lm_rd_beat_vld && lm_rd_beat_last) saw_last = 1'b1;
            if (!saw_last && awvalid) aw_early = 1'b1;
            if (!saw_last && lm_wr_accept) accept_early = 1'b1;
         end
         t = 0;
         while (!lm_wr_accept && t < 400) begin
            @(negedge clk); t = t + 1;
            if (dut.wstate == 2'd2 && dut.war_hazard) war_stall_seen = 1'b1;
            if (lm_rd_beat_vld && lm_rd_beat_last) saw_last = 1'b1;
            if (!saw_last && awvalid) aw_early = 1'b1;
            if (!saw_last && lm_wr_accept) accept_early = 1'b1;
         end
         if (!lm_wr_accept) fail("c12: write never accepted after read");
         if (!saw_last) fail("c12: read last beat not observed");
         if (!war_stall_seen)
            fail("c12: write never stalled on war_hazard (setup missed overlap)");
         if (aw_early) fail("c12: AW asserted during in-flight read (WAR violated)");
         if (accept_early) fail("c12: lm_wr_accept during in-flight read (WAR violated)");
         // read was accepted first -> OLD data
         wait_beats(4, 500);
         if (got_data[0] !== exp_chunk(0) || got_data[1] !== exp_chunk(1) ||
             got_data[2] !== exp_chunk(2) || got_data[3] !== exp_chunk(3))
            fail("c12: read did not return OLD pre-write data");
         // write now completes
         t = 0;
         while (!lm_wr_done && t < 400) begin
            @(negedge clk); t = t + 1;
         end
         if (!lm_wr_done) fail("c12: write did not complete after WAR wait");
         repeat (5) @(negedge clk);
         if (wdone_cnt !== 1) fail("c12: wr_done did not pulse exactly once");
         if (nretry !== 0) fail("c12: unexpected retry during WAR check");
         if (lm_wr_fatal) fail("c12: fatal asserted during WAR check");
         // post-write readback -> NEW data
         reset_collect;
         do_read(L, 3'd2, 1'b0);
         wait_beats(4, 500);
         if (got_data[0] !== {~pat_word(0), ~pat_word(1)} ||
             got_data[1] !== {~pat_word(2), ~pat_word(3)} ||
             got_data[2] !== {~pat_word(4), ~pat_word(5)} ||
             got_data[3] !== {~pat_word(6), ~pat_word(7)})
            fail("c12: readback did not return NEW post-write data");
      end
      $display("check12 done errors=%0d", errors);

      // ===============================================================
      if (errors == 0)
         $display("TB_AXI_L2MEM PASS");
      else
         $display("TB_AXI_L2MEM FAIL errors=%0d", errors);
      $finish;
   end

   // global watchdog
   initial begin
      #200000;
      $display("TB_AXI_L2MEM TIMEOUT");
      $finish;
   end

endmodule
