// ---------------------------------------------------------------------
// tb_l2mem.v - unit test for the rebuilt dram_l2mem_ch line adapter.
//
// Checks, without any full-chip run, the transaction semantics the T1 L2
// depends on:
//   1. rd_ack is a capture credit that arrives before any fill data
//   2. a read returns 4 beats whose chunk ids start at the critical chunk
//      (the one holding PA[5]) and wrap, each carrying its 16B slice
//   3. two outstanding reads keep their own rd_req_id
//   4. wr_ack reserves the line before any wr_data arrives; eight 64b beats
//      commit the whole 64B line and the read-back matches
//   5. rd_dummy_req is acked and produces the same 4 beats as a read,
//      with zero payload (dram_l2if counts dummy beats into l2_val)
//   6. an out-of-map address is acked, flagged addr_err, and returns zero
//   7. P0-3 pending-write RAW: a read queued behind a streaming writeback
//      of the same line waits for the commit and returns the new data
//   8. P0-3 commit edge: a read whose first pop window is the 8th-beat
//      commit posedge still returns the committed line
//   9. P0-3 independence: a writeback never holds a read of another line
//      (different index, or the same numeric index in the other region)
// ---------------------------------------------------------------------
`timescale 1ns/1ps

module tb_l2mem;

   reg clk = 1'b0;
   reg rst_l = 1'b0;
   always #5 clk = ~clk;

   reg  [34:0] pa;
   reg         rd_req, rd_dummy_req, wr_req, wr_data_vld;
   reg  [2:0]  rd_req_id;
   reg  [63:0] wr_data;
   wire        rd_ack, wr_ack, data_vld_r0, addr_err, proto_err;
   wire [1:0]  chunk_id_r0;
   wire [2:0]  rd_req_id_r0;
   wire [127:0] data_r2;
   wire [27:0]  ecc_r2;
   wire         mecc_err_r2, secc_err_r2;

   integer errors;
   // must match zzecc_sctag_ecc39 (lib/m1/m1.behV): with parity=0 the cflag/
   // pflag outputs are the check bits that make the L2 decoder read clean.
   function [6:0] ecc7;
      input [31:0] d;
      reg c0,c1,c2,c3,c4,c5,x,p6;
      begin
         c0 = (d[0]^d[1])^(d[3]^d[4])^(d[6]^d[8])^(d[10]^d[11])^(d[13]^d[15])
             ^(d[17]^d[19])^(d[21]^d[23])^(d[25]^d[26])^(d[28]^d[30]);
         c1 = (d[0]^d[2])^(d[3]^d[5])^(d[6]^d[9])^(d[10]^d[12])^(d[13]^d[16])
             ^(d[17]^d[20])^(d[21]^d[24])^(d[25]^d[27])^(d[28]^d[31]);
         c2 = (d[1]^d[2])^(d[3]^d[7])^(d[8]^d[9])^(d[10]^d[14])^(d[15]^d[16])
             ^(d[17]^d[22])^(d[23]^d[24])^(d[25]^d[29])^(d[30]^d[31]);
         c3 = (d[4]^d[5])^(d[6]^d[7])^(d[8]^d[9])^(d[10]^d[18])^(d[19]^d[20])
             ^(d[21]^d[22])^(d[23]^d[24])^d[25];
         c4 = (d[11]^d[12])^(d[13]^d[14])^(d[15]^d[16])^(d[17]^d[18])^(d[19]^d[20])
             ^(d[21]^d[22])^(d[23]^d[24])^d[25];
         c5 = (d[26]^d[27])^(d[28]^d[29])^(d[30]^d[31]);
         x  = (d[2]^d[5])^(d[7]^d[9])^(d[12]^d[14])^(d[16]^d[18])^(d[20]^d[22])
             ^(d[24]^d[27])^(d[29]^d[31]);
         p6 = c1^c2^c3^c4^c5^x;
         ecc7 = {p6, c5, c4, c3, c2, c1, c0};
      end
   endfunction

   function [27:0] ecc28;
      input [127:0] d;
      begin
         ecc28 = {ecc7(d[127:96]), ecc7(d[95:64]), ecc7(d[63:32]), ecc7(d[31:0])};
      end
   endfunction

   integer bad_ecc;

   // ---- independent ECC oracle: the real T1 decoder ---------------------
   // The encoder in the DUT was derived by hand, so the unit test must not
   // grade it with a copy of itself.  These four instances are the original
   // zzecc_sctag_ecc39 from lib/m1/m1.behV (the same cells sctag_deccdp uses).
   // Fed straight from the DUT outputs, so the check happens on the same
   // cycle the beat is captured.
   wire [31:0]  or_d0, or_d1, or_d2, or_d3;
   wire [5:0]   or_c0, or_c1, or_c2, or_c3;
   wire         or_p0, or_p1, or_p2, or_p3;
   integer      bad_oracle;

   // 0 = clean line, 1 = one data bit flipped (correctable), 2 = two bits
   // flipped in the same 32b word (uncorrectable).  err_beat says which
   // beat of the read carries the error; every other beat must stay clean.
   integer      err_mode, err_beat;
   integer      n_sec, n_ded;

   zzecc_sctag_ecc39 or_w0 (.din(data_r2[127:96]), .parity(ecc_r2[27:21]),
                            .dout(or_d0), .cflag(or_c0), .pflag(or_p0));
   zzecc_sctag_ecc39 or_w1 (.din(data_r2[95:64]),  .parity(ecc_r2[20:14]),
                            .dout(or_d1), .cflag(or_c1), .pflag(or_p1));
   zzecc_sctag_ecc39 or_w2 (.din(data_r2[63:32]),  .parity(ecc_r2[13:7]),
                            .dout(or_d2), .cflag(or_c2), .pflag(or_p2));
   zzecc_sctag_ecc39 or_w3 (.din(data_r2[31:0]),   .parity(ecc_r2[6:0]),
                            .dout(or_d3), .cflag(or_c3), .pflag(or_p3));

   task fail;
      input [255:0] msg;
      begin
         errors = errors + 1;
         $display("FAIL: %0s", msg);
      end
   endtask

   dram_l2mem_ch dut (
      .clk(clk), .rst_l(rst_l), .pa(pa),
      .rd_req(rd_req), .rd_req_id(rd_req_id), .rd_dummy_req(rd_dummy_req),
      .wr_req(wr_req), .wr_data_vld(wr_data_vld), .wr_data(wr_data),
      .rd_ack(rd_ack), .wr_ack(wr_ack), .data_vld_r0(data_vld_r0),
      .chunk_id_r0(chunk_id_r0), .rd_req_id_r0(rd_req_id_r0),
      .data_r2(data_r2), .ecc_r2(ecc_r2), .mecc_err_r2(mecc_err_r2),
      .secc_err_r2(secc_err_r2), .addr_err(addr_err), .proto_err(proto_err)
   );

   localparam [39:0] BOOT = 40'hff_f000_0000;
   localparam [39:0] RAM  = 40'h00_f000_0000;
   reg [63:0]  dbg_m64;
   reg [127:0] clean_c0;
   reg [39:0]  raw_base;      // P0-3: independent-line base for the RAW tests

   // expected line contents: byte b of the line holds value b
   function [63:0] pat_word;
      input integer k;              // 8B word index within the line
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

   function [127:0] inv_chunk;
      input integer c;
      begin
         inv_chunk = {pat_word(2*c) ^ 64'hffff_ffff_ffff_ffff,
                      pat_word(2*c+1) ^ 64'hffff_ffff_ffff_ffff};
      end
   endfunction

   task load_pattern;
      input [39:0] base;
      integer k;
      begin
         for (k = 0; k < 8; k = k + 1)
           dut.mem_write64(base + k * 8, pat_word(k));
      end
   endtask

   // ---- beat collectors --------------------------------------------
   reg        vld1, vld2, vld3;
   reg [3:0]  nbeats, dbeat;
   reg        seen_ack;
   reg [1:0]  got_chunk [0:7];
   reg [2:0]  got_id    [0:7];
   reg [127:0] got_data [0:7];

   // ---- P0-1 coverage: 8 outstanding FBIDs --------------------------
   // QD=8 must hold one entry per FBID.  With 2-bit pointers, pushes 5..8
   // wrap onto slots 0..3: some FBIDs are lost, others returned twice.
   // Verify every ACK'd read completes exactly one 4-beat line, carrying
   // its own critical-chunk word0 (no queue aliasing).
   integer q_ack;
   integer q_beats [0:7];
   integer qi;
   reg        q_run;
   reg [7:0]  q_seen;
   reg [2:0]  qid1, qid2, qid3;
   reg        qv1, qv2, qv3;
   reg [127:0] q_first [0:7];
   reg [63:0]  q_marker [0:7];

   always @(posedge clk) begin
      if (!rst_l) begin
         vld1 <= 1'b0; vld2 <= 1'b0; vld3 <= 1'b0;
      end else begin
         vld1 <= data_vld_r0;
         vld2 <= vld1;
         vld3 <= vld2;
         if (rd_ack) seen_ack <= 1'b1;
         if (data_vld_r0) begin
            got_chunk[nbeats[2:0]] <= chunk_id_r0;
            got_id   [nbeats[2:0]] <= rd_req_id_r0;
            nbeats <= nbeats + 4'd1;
         end
         if (vld3) begin
            got_data[dbeat[2:0]] <= data_r2;
            // classify this beat with the real T1 decoder
            // same classification as sctag_decc_ctl.v: correctable is the
            // overall parity flag, uncorrectable is syndrome & ~parity
            n_sec = or_p0 + or_p1 + or_p2 + or_p3;
            n_ded = ((or_c0 != 6'd0 && !or_p0) + (or_c1 != 6'd0 && !or_p1) +
                     (or_c2 != 6'd0 && !or_p2) + (or_c3 != 6'd0 && !or_p3));
            if (err_mode == 0) begin
               if (n_sec != 0 || n_ded != 0) begin
                  bad_oracle <= bad_oracle + 1;
                  if (bad_oracle < 3)
                    $display("FAIL: oracle rejected DUT ecc data=%h ecc=%h",
                             data_r2, ecc_r2);
               end
               if (ecc_r2 !== ecc28(data_r2)) begin
                  bad_ecc <= bad_ecc + 1;
                  if (bad_ecc < 3)
                    $display("FAIL: ecc mismatch data=%h ecc=%h exp=%h",
                             data_r2, ecc_r2, ecc28(data_r2));
               end
            end else if (dbeat == err_beat) begin
               if (err_mode == 1 && !(n_sec == 1 && n_ded == 0))
                 fail("single-bit error not reported as correctable");
               if (err_mode == 2 && !(n_ded == 1 && n_sec == 0))
                 fail("double-bit error not reported as uncorrectable");
               if (err_mode == 3 && !(n_sec >= 1 && n_ded >= 1))
                 fail("mixed CE+UE beat not classified");
               // the model must raise the same flags the real controller
               // drives to the sctag: SECC = correctable (single-bit) ->
               // fb_cerr, MECC = uncorrectable (multi-bit) -> fb_uerr.
               // They are mutually exclusive: a CE must NOT raise MECC.
               if (err_mode == 1 && (mecc_err_r2 || !secc_err_r2))
                 fail("correctable error must assert SECC only");
               if (err_mode == 2 && (secc_err_r2 || !mecc_err_r2))
                 fail("uncorrectable error must assert MECC only");
               // CE and UE in the same beat: uncorrectable wins, SECC stays
               // low (dram_l2if: l2if_secc_err = ~(mecc|pa_err) & single).
               if (err_mode == 3 && !(mecc_err_r2 && !secc_err_r2))
                 fail("mixed CE+UE beat must assert MECC only");
            end else if (n_sec != 0 || n_ded != 0)
               fail("clean beat reported an ecc error");
            dbeat <= dbeat + 4'd1;
         end
      end
   end

   always @(posedge clk) begin
      if (!rst_l) begin
         q_ack = 0; q_seen = 8'b0;
         qv1 = 1'b0; qv2 = 1'b0; qv3 = 1'b0;
         qid1 = 3'd0; qid2 = 3'd0; qid3 = 3'd0;
         for (qi = 0; qi < 8; qi = qi + 1) begin
            q_beats[qi] = 0;
            q_first[qi] = 128'b0;
         end
      end else if (q_run) begin
         if (rd_ack) q_ack = q_ack + 1;
         // data_r2 at T+3 belongs to the beat whose vld/id were sampled
         // at T; qv3/qid3 hold those old values here (before the NBA).
         if (qv3) begin
            if (q_beats[qid3] == 0) q_first[qid3] = data_r2;
            q_seen[qid3] = 1'b1;
            q_beats[qid3] = q_beats[qid3] + 1;
         end
         qv1  <= data_vld_r0; qv2 <= qv1; qv3 <= qv2;
         qid1 <= rd_req_id_r0; qid2 <= qid1; qid3 <= qid2;
      end
   end

   task clear_collect;
      begin
         nbeats = 4'd0; dbeat = 4'd0; seen_ack = 1'b0;
      end
   endtask

   task do_read;
      input [34:0] addr;
      input [2:0]  rid;
      input        dummy;
      input integer nexp;          // beats expected (0 for dummy)
      input [1:0]  first_chunk;
      input        exp_zero;       // out-of-map read must return zeros
      integer t;
      begin
         clear_collect;
         @(negedge clk);
         pa = addr; rd_req_id = rid; rd_dummy_req = dummy; rd_req = 1'b1;
         @(negedge clk);
         rd_req = 1'b0; rd_dummy_req = 1'b0;
         t = 0;
         while (seen_ack !== 1'b1 && t < 3) begin
            @(posedge clk); t = t + 1;
         end
         if (seen_ack !== 1'b1) fail("rd_ack missing");
         t = 0;
         while (dbeat < nexp && t < 60) begin
            @(posedge clk); t = t + 1;
         end
         if (dbeat < nexp) begin
            fail("wrong number of beats");
         end else if (nexp > 0) begin
            if (got_chunk[0] !== first_chunk)
              fail("first beat is not the critical chunk");
            if (got_id[0] !== rid) fail("rd_req_id not carried");
            if (exp_zero) begin
               if (got_data[0] !== 128'b0 || got_data[1] !== 128'b0 ||
                   got_data[2] !== 128'b0 || got_data[3] !== 128'b0)
                 fail("out-of-map read returned non-zero data");
            end else begin
            if (err_mode == 0 && got_data[0] !== exp_chunk(first_chunk))
              fail("chunk 0 data mismatch");
            if (err_mode == 0) begin
            if (got_data[1] !== exp_chunk(first_chunk + 2'd1))
              fail("chunk 1 data mismatch");
            if (got_data[2] !== exp_chunk(first_chunk + 2'd2))
              fail("chunk 2 data mismatch");
            if (got_data[3] !== exp_chunk(first_chunk + 2'd3))
              fail("chunk 3 data mismatch");
            end
            end
         end
      end
   endtask

   task do_write;
      input [34:0] addr;
      integer b;
      reg acked_before_data;
      begin
         acked_before_data = 1'b0;
         @(negedge clk);
         pa = addr; wr_req = 1'b1;
         @(negedge clk);                     // one clk after the ack edge
         acked_before_data = (wr_ack === 1'b1) && (wr_data_vld === 1'b0);
         wr_req = 1'b0;
         if (!acked_before_data) fail("wr_ack did not precede wr_data");
         for (b = 0; b < 8; b = b + 1) begin
            wr_data = pat_word(b) ^ 64'hffff_ffff_ffff_ffff;
            wr_data_vld = 1'b1;
            @(negedge clk);
         end
         wr_data_vld = 1'b0;
         @(negedge clk);
      end
   endtask

   integer i;

   initial begin
      errors = 0; bad_ecc = 0; bad_oracle = 0;
      err_mode = 0; err_beat = 0; q_run = 1'b0;
      pa = 35'b0; rd_req = 1'b0; rd_dummy_req = 1'b0; rd_req_id = 3'b0;
      wr_req = 1'b0; wr_data_vld = 1'b0; wr_data = 64'b0;
      clear_collect;

      dut.mem_clear();
      repeat (4) @(posedge clk);
      rst_l = 1'b1;
      repeat (3) @(posedge clk);

      load_pattern(BOOT);
      load_pattern(RAM);

      $display("-- 1. cold read, critical chunk 0");
      do_read(BOOT[39:5], 3'd1, 1'b0, 4, 2'd0, 1'b0);

      $display("-- 2. read at PA[5]=1, critical chunk must be 2");
      do_read(BOOT[39:5] + 35'd1, 3'd2, 1'b0, 4, 2'd2, 1'b0);

      $display("-- 3. two outstanding reads");
      clear_collect;
      @(negedge clk); pa = RAM[39:5]; rd_req_id = 3'd3; rd_req = 1'b1;
      @(negedge clk); rd_req = 1'b0; pa = BOOT[39:5]; rd_req_id = 3'd4; rd_req = 1'b1;
      @(negedge clk); rd_req = 1'b0;
      i = 0;
      while (dbeat < 8 && i < 60) begin
         @(posedge clk); i = i + 1;
      end
      if (dbeat < 8) fail("two outstanding reads lost a request");
      else begin
         if (got_id[0] !== 3'd3 || got_id[4] !== 3'd4)
           fail("outstanding reads swapped ids");
         if (got_data[0] !== exp_chunk(0) || got_data[4] !== exp_chunk(0))
           fail("outstanding reads returned wrong data");
      end

      $display("-- 4. dummy read: 4 beats, zero payload, no external read");
      do_read(BOOT[39:5], 3'd5, 1'b1, 4, 2'd0, 1'b1);

      $display("-- 5. write then read back");
      do_write(RAM[39:5]);
      clear_collect;
      @(negedge clk); pa = RAM[39:5]; rd_req_id = 3'd6; rd_req = 1'b1;
      @(negedge clk); rd_req = 1'b0;
      i = 0;
      while (dbeat < 4 && i < 60) begin
         @(posedge clk); i = i + 1;
      end
      if (dbeat < 4) fail("read-back produced no beats");
      else if (got_data[0] !== inv_chunk(0))
        fail("written line did not read back");
      else if (proto_err) fail("write path raised proto_err");

      // The commit must also land in the model's own storage - a read-back
      // that only echoes the line buffer would hide a broken commit.
      dut.mem_read64(RAM, dbg_m64);
      if (dbg_m64 !== got_data[0][127:64])
        fail("commit did not land in the model array");

      $display("-- 6. out-of-map read");
      do_read(35'h000_0040, 3'd7, 1'b0, 4, 2'd0, 1'b1);

      if (!addr_err) fail("out-of-map read was not flagged");

      $display("-- 7. one data bit flipped: correctable");
      load_pattern(RAM);
      do_read(RAM[39:5], 3'd0, 1'b0, 4, 2'd0, 1'b0);
      clean_c0 = got_data[0];
      dut.mem_flip(RAM, 32'h0000_0100);
      err_mode = 1; err_beat = 0;
      do_read(RAM[39:5], 3'd1, 1'b0, 4, 2'd0, 1'b0);
      err_mode = 0;
      if (got_data[0] !== (clean_c0 ^ {32'h0000_0100, 96'b0}))
        fail("single-bit flip did not reach the fill data");
      if (mecc_err_r2 || secc_err_r2)
        $display("--    mecc/secc latched after the error beat (expected)");

      $display("-- 8. two bits in one word: uncorrectable");
      load_pattern(RAM);
      dut.mem_flip(RAM, 32'h0000_0300);
      err_mode = 2; err_beat = 0;
      do_read(RAM[39:5], 3'd2, 1'b0, 4, 2'd0, 1'b0);
      err_mode = 0;
      if (got_data[0] !== (clean_c0 ^ {32'h0000_0300, 96'b0}))
        fail("double-bit flip did not reach the fill data");
      dut.mem_flip(RAM, 32'h0000_0300);   // restore for later tests

      $display("-- 9. eight outstanding FBIDs (queue depth coverage)");
      // distinct marker in word0 of 8 consecutive boot lines
      for (i = 0; i < 8; i = i + 1) begin
         q_marker[i] = 64'h0100_0000_0000_0000 + i;
         dut.mem_write64(BOOT + i * 64, q_marker[i]);
      end
      // reset the independent FBID scoreboard
      q_ack = 0; q_seen = 8'b0;
      qv1 = 1'b0; qv2 = 1'b0; qv3 = 1'b0;
      qid1 = 3'd0; qid2 = 3'd0; qid3 = 3'd0;
      for (i = 0; i < 8; i = i + 1) begin
         q_beats[i] = 0; q_first[i] = 128'b0;
      end
      q_run = 1'b1;
      @(negedge clk);
      // push 8 requests on consecutive cycles with distinct FBIDs
      for (i = 0; i < 8; i = i + 1) begin
         pa = BOOT[39:5] + 2 * i;
         rd_req_id = i;
         rd_req = 1'b1;
         @(negedge clk);
      end
      rd_req = 1'b0;
      // let the fill engine drain all 8 requests (~5 clks each)
      i = 0;
      while (i < 80) begin @(posedge clk); i = i + 1; end
      q_run = 1'b0;
      if (q_ack != 8) fail("rd_ack count != 8");
      if (q_seen !== 8'hff) fail("FBID never returned");
      for (i = 0; i < 8; i = i + 1) begin
         if (q_beats[i] != 4)
           fail("FBID beat count != 4");
         if (q_first[i][127:64] !== q_marker[i])
           fail("FBID data aliased");
      end

      $display("-- 10. mixed CE+UE in one beat: MECC wins");
      load_pattern(RAM);
      dut.mem_flip(RAM,     32'h0000_0100);   // 1 bit  -> CE in ECC word0
      dut.mem_flip(RAM + 4, 32'h0000_0300);   // 2 bits -> UE in ECC word1
      err_mode = 3; err_beat = 0;
      do_read(RAM[39:5], 3'd3, 1'b0, 4, 2'd0, 1'b0);
      err_mode = 0;
      dut.mem_flip(RAM,     32'h0000_0100);   // restore
      dut.mem_flip(RAM + 4, 32'h0000_0300);

      $display("-- 11. RAW: read of a line with a writeback in flight must wait");
      // P0-3: the pop-cycle array read must not race a streaming writeback.
      // Suspend the write after 3 of 8 beats, queue a read of the same line
      // and prove no fill beat starts before the commit; the fill must then
      // return the NEW line.  Without the hold the pop freezes the array
      // mid-writeback and the L2 gets a stale fill.
      load_pattern(RAM);
      @(negedge clk); pa = RAM[39:5]; wr_req = 1'b1;
      @(negedge clk); wr_req = 1'b0;
      for (i = 0; i < 3; i = i + 1) begin
         wr_data = pat_word(i) ^ 64'hffff_ffff_ffff_ffff;
         wr_data_vld = 1'b1;
         @(negedge clk);
      end
      wr_data_vld = 1'b0;
      // pa may move mid-writeback: the write side captured wline_idx at
      // wr_req and never re-reads pa
      clear_collect;
      @(negedge clk); pa = RAM[39:5]; rd_req_id = 3'd4; rd_req = 1'b1;
      @(negedge clk); rd_req = 1'b0;
      i = 0;
      while (seen_ack !== 1'b1 && i < 4) begin @(posedge clk); i = i + 1; end
      if (seen_ack !== 1'b1) fail("RAW pending: rd_ack missing");
      // writeback suspended, same line: the read must be HELD
      i = 0;
      while (i < 8) begin @(posedge clk); i = i + 1; end
      if (nbeats != 4'd0) fail("RAW: fill before commit");
      if (dut.wr_busy !== 1'b1) fail("RAW pending: writeback vanished");
      // finish the writeback; the read must release with the new data
      for (i = 3; i < 8; i = i + 1) begin
         wr_data = pat_word(i) ^ 64'hffff_ffff_ffff_ffff;
         wr_data_vld = 1'b1;
         @(negedge clk);
      end
      wr_data_vld = 1'b0;
      @(negedge clk);
      i = 0;
      while (dbeat < 4 && i < 60) begin @(posedge clk); i = i + 1; end
      if (dbeat < 4) fail("RAW: held read never filled");
      else if (got_data[0] !== inv_chunk(0))
        fail("RAW: fill not committed data");
      if (proto_err) fail("RAW pending: proto_err raised");

      $display("-- 12. RAW: read queued at the commit edge gets the new line");
      // Align the read so its FIRST pop window is the 8th-beat commit
      // posedge.  wr_busy clears via NBA, so wb_raw is still high in that
      // cycle: the pop must slip one cycle and read the committed array.
      // A gate that missed the commit edge would read the array in the
      // same cycle as the commit NBA and return the pre-commit line.
      load_pattern(RAM);
      @(negedge clk); pa = RAM[39:5]; wr_req = 1'b1;
      @(negedge clk); wr_req = 1'b0;
      for (i = 0; i < 6; i = i + 1) begin
         wr_data = pat_word(i) ^ 64'hffff_ffff_ffff_ffff;
         wr_data_vld = 1'b1;
         @(negedge clk);
      end
      // the negedge that drives beat 6 also queues the read: captured at
      // the next posedge, so the pop window opens on the commit posedge
      clear_collect;
      wr_data = pat_word(6) ^ 64'hffff_ffff_ffff_ffff;
      pa = RAM[39:5]; rd_req_id = 3'd5; rd_req = 1'b1;
      @(negedge clk);
      wr_data = pat_word(7) ^ 64'hffff_ffff_ffff_ffff;
      rd_req = 1'b0;
      @(negedge clk);                      // commit posedge was just sampled
      wr_data_vld = 1'b0;
      @(negedge clk);
      i = 0;
      while (dbeat < 4 && i < 60) begin @(posedge clk); i = i + 1; end
      if (dbeat < 4) fail("RAW edge: read never filled");
      else if (got_data[0] !== inv_chunk(0))
        fail("RAW edge: pre-commit line");
      if (proto_err) fail("RAW commit-edge: proto_err raised");

      $display("-- 13. RAW: a writeback never holds an independent read");
      // (a) boot writeback vs RAM read with the SAME numeric index: only
      //     the region bit tells them apart
      load_pattern(BOOT);
      load_pattern(RAM);
      @(negedge clk); pa = BOOT[39:5]; wr_req = 1'b1;
      @(negedge clk); wr_req = 1'b0;
      wr_data = pat_word(0) ^ 64'hffff_ffff_ffff_ffff;
      wr_data_vld = 1'b1;
      @(negedge clk);
      wr_data_vld = 1'b0;
      clear_collect;
      @(negedge clk); pa = RAM[39:5]; rd_req_id = 3'd6; rd_req = 1'b1;
      @(negedge clk); rd_req = 1'b0;
      i = 0;
      while (dbeat < 4 && i < 60) begin @(posedge clk); i = i + 1; end
      if (dbeat < 4)
        fail("RAW ind: RAM read held");
      else if (got_data[0] !== exp_chunk(0))
        fail("RAW ind: RAM read bad data");
      if (dut.wr_busy !== 1'b1)
        fail("RAW ind: boot wb ended early");
      for (i = 1; i < 8; i = i + 1) begin
         wr_data = pat_word(i) ^ 64'hffff_ffff_ffff_ffff;
         wr_data_vld = 1'b1;
         @(negedge clk);
      end
      wr_data_vld = 1'b0;
      @(negedge clk);
      dut.mem_read64(BOOT, dbg_m64);
      if (dbg_m64 !== (pat_word(0) ^ 64'hffff_ffff_ffff_ffff))
        fail("RAW ind: boot commit lost");
      // (b) RAM writeback vs RAM read, same region, different index
      raw_base = RAM + 64 * 64;            // line index 64, same 4 MB window
      load_pattern(raw_base);
      @(negedge clk); pa = RAM[39:5]; wr_req = 1'b1;
      @(negedge clk); wr_req = 1'b0;
      wr_data = pat_word(0) ^ 64'hffff_ffff_ffff_ffff;
      wr_data_vld = 1'b1;
      @(negedge clk);
      wr_data_vld = 1'b0;
      clear_collect;
      @(negedge clk); pa = raw_base[39:5]; rd_req_id = 3'd7; rd_req = 1'b1;
      @(negedge clk); rd_req = 1'b0;
      i = 0;
      while (dbeat < 4 && i < 60) begin @(posedge clk); i = i + 1; end
      if (dbeat < 4)
        fail("RAW ind: read B held");
      else if (got_data[0] !== exp_chunk(0))
        fail("RAW ind: read B bad data");
      if (dut.wr_busy !== 1'b1)
        fail("RAW ind: wb A ended early");
      for (i = 1; i < 8; i = i + 1) begin
         wr_data = pat_word(i) ^ 64'hffff_ffff_ffff_ffff;
         wr_data_vld = 1'b1;
         @(negedge clk);
      end
      wr_data_vld = 1'b0;
      @(negedge clk);
      dut.mem_read64(RAM, dbg_m64);
      if (dbg_m64 !== (pat_word(0) ^ 64'hffff_ffff_ffff_ffff))
        fail("RAW ind: A commit lost");
      if (proto_err) fail("RAW independent: proto_err raised");

      repeat (4) @(posedge clk);
      if (bad_ecc != 0) fail("fill data did not carry a self-consistent ecc");
      if (bad_oracle != 0) fail("DUT ecc rejected by the RTL decoder");
      if (errors == 0) $display("L2MEM TB PASS");
      else             $display("L2MEM TB FAIL (%0d errors)", errors);
      $finish;
   end

   initial begin
      #100000;
      $display("L2MEM TB TIMEOUT");
      $finish;
   end

endmodule
