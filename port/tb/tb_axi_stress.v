// ---------------------------------------------------------------------
// tb_axi_stress.v - constrained-random stress validation harness for
// the 7.1 AXI memory adapter stack:
//   t1_l2mem_axi_ch + t1_axi_line_master + axi_sram_model
//
// Own TB plusargs:
//   +seed=<n>        TB traffic RNG seed (default fixed)
//   +expect_fatal    require a wr_fatal wedge (PASS-FATAL)
//   +allow_fatal     a wr_fatal wedge is an accepted end state
// Slave/model plusargs (see axi_sram_model.v):
//   +axi_seed +axi_ar_stall +axi_r_stall +axi_aw_stall +axi_w_stall
//   +axi_b_stall +axi_rerr_pct +axi_werr_pct +axi_interleave
//
// Oracle timing model (documented decision):
//   The sctag-facing read data for FBID i is snapshotted from the
//   behavioral per-line oracle at the cycle the adapter's line-master
//   request is accepted (lm_rd_req && lm_rd_accept).  This is the exact
//   point at which the adapter commits the read to the AXI master:
//   RAW is honoured at AXI-issue time (the adapter withholds the request
//   while a same-line write is outstanding) and WAR is honoured after
//   this point (a same-line write cannot issue while the read slot is
//   ST_FILLING until all 4 beats have returned).  Therefore no same-line
//   write can commit between that snapshot and the read's AXI beats.
//   The oracle itself is updated when the 8th write data beat is
//   collected on the sctag interface (the line master retains/retries
//   the same full line on BRESP errors; a fatal write has already
//   committed in the slave model, matching the update).
//
// Error-aware checking:
//   * data mismatches are allowed ONLY on beats flagged mecc_err_r2
//     (RRESP error -> forced mecc).  A mismatch on a clean beat is a
//     silent-corruption FAIL.  secc_err_r2 must never assert.
//   * ecc_r2 is checked against the TB-encoded oracle chunk on every
//     beat (RRESP error does not alter data or stored ECC).
//   * wr_fatal: unless +expect_fatal/+allow_fatal, fatal is FAIL.
//     On fatal the correct end-state is a wedge: lm_rd_accept,
//     awvalid, wvalid and lm_wr_done must stay low; this is verified.
//
// Negative control: corrupt the oracle comparison in a temporary copy
// and observe FAIL (not part of the committed file).
// ---------------------------------------------------------------------
`timescale 1ns/1ps

module tb_axi_stress;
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

   // ----------------------------------------------------------------
   // oracle helpers
   // ----------------------------------------------------------------
   localparam [39:0] BASE_BYTE = 40'h00_1000_0000;
   localparam [33:0] BASE_TAG  = 34'd4194304;   // BASE_BYTE >> 6
   localparam integer NLINE    = 24;
   localparam integer RD_TARGET = 260;
   localparam integer WR_TARGET = 120;

   function integer lidx;
      input [33:0] tag;
      begin lidx = tag - BASE_TAG; end
   endfunction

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
         ecc28 = {ecc7(d[127:96]), ecc7(d[95:64]), ecc7(d[63:32]), ecc7(d[31:0])};
      end
   endfunction
   function [127:0] lchunk;
      input [511:0] l;
      input [1:0] c;
      begin
         case (c)
           2'd0:    lchunk = l[511:384];
           2'd1:    lchunk = l[383:256];
           2'd2:    lchunk = l[255:128];
           default: lchunk = l[127:0];
         endcase
      end
   endfunction

   integer errors;
   initial errors = 0;
   task fail;
      input [8*96-1:0] msg;
      begin
         errors = errors + 1;
         $display("FAIL: %0s", msg);
      end
   endtask

   // ----------------------------------------------------------------
   // scoreboard state (single posedge monitor owns these)
   // ----------------------------------------------------------------
   reg [511:0] oracle [0:31];

   // write capture queue (sctag wr_req captured lines, data not yet done)
   reg [33:0]  mwcol_q [0:7];
   integer     mwcol_head, mwcol_tail, mwcol_cnt;
   integer     mwbeat;
   reg [511:0] mwsh;

   // writes outstanding until lm_wr_done
   reg [33:0]  mwout_q [0:7];
   integer     mwout_head, mwout_tail, mwout_cnt;

   // read order queue
   reg [2:0]   ro_id   [0:7];
   reg [33:0]  ro_line [0:7];
   reg         ro_crit [0:7];
   reg         ro_dum  [0:7];
   integer     ro_grp  [0:7];
   integer     ro_head, ro_tail, ro_cnt;
   integer     group_seq;
   reg [7:0]   slot_busy;
   reg [511:0] snap_line [0:7];
   integer     beat_sub;

   // expected beat pipeline metadata
   reg [127:0] exp_data [0:4095];
   reg [27:0]  exp_ecc  [0:4095];
   reg [2:0]   exp_id   [0:4095];
   reg [1:0]   exp_chunk[0:4095];
   reg         exp_dummy[0:4095];
   integer     exp_grp  [0:4095];
   integer     exp_wr, obs_rd;
   reg         dv1, dv2, dv3;
   reg         grp_mecc_seen [0:1023];

   // coverage / event counters
   integer rd_req_cnt, fills_done, dummy_cnt, raw_cnt;
   integer max_out, wr_req_cnt, writes_committed, wr_done_cnt;
   integer retry_cnt;
   reg [7:0] fbid_mask;
   integer rerr_beats, rerr_fills;
   reg     fatal_seen;
   reg [33:0] fatal_line;
   reg     prev_rd_req;
   reg     prev_proto, prev_addr;

   integer mi, mj, mnew;
   reg     raw_hit, do_pop, do_push;
   reg [1:0] exp_chunk_calc;
   reg [127:0] edata;
   reg [27:0]  eecc;
   integer gidx;

   always @(posedge clk) begin
      if (rst_l) begin
         do_push = rd_req;
         do_pop  = 1'b0;

         // ---- data stage compare (3 cycles after data_vld_r0) ----
         if (dv3) begin
            if (obs_rd >= exp_wr) begin
               fail("data beat with no expected entry");
            end else begin
               gidx = exp_grp[obs_rd];
               if (secc_err_r2) fail("secc_err asserted");
               if (mecc_err_r2) begin
                  rerr_beats = rerr_beats + 1;
                  if (exp_dummy[obs_rd])
                     fail("dummy read beat raised mecc");
                  if (!grp_mecc_seen[gidx]) begin
                     grp_mecc_seen[gidx] = 1'b1;
                     rerr_fills = rerr_fills + 1;
                  end
               end
               if (ecc_r2 !== exp_ecc[obs_rd]) begin
                  errors = errors + 1;
                  $display("FAIL: ecc mismatch beat=%0d id=%0d chunk=%0d got=%h exp=%h",
                           obs_rd, exp_id[obs_rd], exp_chunk[obs_rd],
                           ecc_r2, exp_ecc[obs_rd]);
               end
               if (data_r2 !== exp_data[obs_rd]) begin
                  if (!mecc_err_r2) begin
                     errors = errors + 1;
                     $display("FAIL: silent data corruption beat=%0d id=%0d chunk=%0d got=%h exp=%h",
                              obs_rd, exp_id[obs_rd], exp_chunk[obs_rd],
                              data_r2, exp_data[obs_rd]);
                  end
               end
               obs_rd = obs_rd + 1;
            end
         end

         // ---- snapshot read data at line-master acceptance ----
         if (lm_rd_req && lm_rd_accept) begin
            if (lidx(lm_rd_pa) < 0 || lidx(lm_rd_pa) >= NLINE)
               fail("lm_rd_pa outside pool");
            else
               snap_line[lm_rd_id] = oracle[lidx(lm_rd_pa)];
         end

         // ---- fill metadata capture ----
         if (data_vld_r0) begin
            if (ro_cnt == 0) begin
               fail("fill beat with no outstanding read");
            end else begin
               if (rd_req_id_r0 !== ro_id[ro_head]) begin
                  errors = errors + 1;
                  $display("FAIL: fill id order got=%0d exp=%0d",
                           rd_req_id_r0, ro_id[ro_head]);
               end
               exp_chunk_calc = ro_crit[ro_head] ? (beat_sub[1:0] + 2'd2)
                                                 : beat_sub[1:0];
               if (chunk_id_r0 !== exp_chunk_calc) begin
                  errors = errors + 1;
                  $display("FAIL: chunk order got=%0d exp=%0d id=%0d",
                           chunk_id_r0, exp_chunk_calc, rd_req_id_r0);
               end
               if (ro_dum[ro_head]) begin
                  edata = 128'd0;
               end else begin
                  edata = lchunk(snap_line[rd_req_id_r0], exp_chunk_calc);
               end
               eecc = ecc28(edata);
               exp_data[exp_wr]  = edata;
               exp_ecc[exp_wr]   = eecc;
               exp_id[exp_wr]    = rd_req_id_r0;
               exp_chunk[exp_wr] = exp_chunk_calc;
               exp_dummy[exp_wr] = ro_dum[ro_head];
               exp_grp[exp_wr]   = ro_grp[ro_head];
               exp_wr = exp_wr + 1;
               if (beat_sub == 2'd3) begin
                  slot_busy[ro_id[ro_head]] = 1'b0;
                  ro_head = (ro_head + 1) & 7;
                  do_pop = 1'b1;
                  fills_done = fills_done + 1;
                  beat_sub = 2'd0;
               end else begin
                  beat_sub = beat_sub + 2'd1;
               end
            end
         end

         // ---- read request capture (adapter accepts every rd_req) ----
         if (rd_req) begin
            rd_req_cnt = rd_req_cnt + 1;
            if (rd_dummy_req) dummy_cnt = dummy_cnt + 1;
            fbid_mask[rd_req_id] = 1'b1;
            raw_hit = 1'b0;
            for (mi = 0; mi < 8; mi = mi + 1)
               if (mi < mwout_cnt &&
                   mwout_q[(mwout_head + mi) & 7] == pa[34:1])
                  raw_hit = 1'b1;
            if (raw_hit) raw_cnt = raw_cnt + 1;
            ro_id[ro_tail]   = rd_req_id;
            ro_line[ro_tail] = pa[34:1];
            ro_crit[ro_tail] = pa[0];
            ro_dum[ro_tail]  = rd_dummy_req;
            ro_grp[ro_tail]  = group_seq;
            group_seq = group_seq + 1;
            ro_tail = (ro_tail + 1) & 7;
            slot_busy[rd_req_id] = 1'b1;
         end

         // ---- read queue count/max ----
         mnew = ro_cnt + (do_push ? 1 : 0) - (do_pop ? 1 : 0);
         if (mnew > 8) fail("read order queue overflow");
         if (mnew > max_out) max_out = mnew;
         ro_cnt = mnew;

         // ---- write request capture ----
         if (wr_req) begin
            wr_req_cnt = wr_req_cnt + 1;
            mwcol_q[mwcol_tail] = pa[34:1];
            mwcol_tail = (mwcol_tail + 1) & 7;
            mwcol_cnt = mwcol_cnt + 1;
            mwout_q[mwout_tail] = pa[34:1];
            mwout_tail = (mwout_tail + 1) & 7;
            mwout_cnt = mwout_cnt + 1;
         end

         // ---- write data collection / oracle update ----
         if (wr_data_vld) begin
            if (mwcol_cnt == 0) begin
               fail("write data with no captured wr_req");
            end else begin
               mwsh = {mwsh[447:0], wr_data};
               if (mwbeat == 7) begin
                  gidx = lidx(mwcol_q[mwcol_head]);
                  if (gidx < 0 || gidx >= NLINE)
                     fail("write line outside pool");
                  else
                     oracle[gidx] = mwsh;
                  mwsh = 512'd0;
                  mwbeat = 0;
                  mwcol_head = (mwcol_head + 1) & 7;
                  mwcol_cnt = mwcol_cnt - 1;
                  writes_committed = writes_committed + 1;
               end else begin
                  mwbeat = mwbeat + 1;
               end
            end
         end

         // ---- write completion ----
         if (lm_wr_done) begin
            if (mwout_cnt == 0) begin
               fail("lm_wr_done with no outstanding write");
            end else begin
               mwout_head = (mwout_head + 1) & 7;
               mwout_cnt = mwout_cnt - 1;
               wr_done_cnt = wr_done_cnt + 1;
            end
         end
         if (lm_wr_retry_event) retry_cnt = retry_cnt + 1;

         // ---- fatal capture ----
         if (lm_wr_fatal) begin
            if (!fatal_seen) begin
               fatal_seen = 1'b1;
               if (mwout_cnt > 0) fatal_line = mwout_q[mwout_head];
               else fatal_line = 34'd0;
            end
            if (!wr_err) fail("wr_err low while wr_fatal high");
         end

         // ---- handshake / protocol sanity ----
         if (rd_ack !== prev_rd_req)
            fail("rd_ack not one-cycle-later mirror of rd_req");
         prev_rd_req = rd_req;
         if (proto_err && !prev_proto) fail("proto_err asserted");
         if (addr_err && !prev_addr) fail("addr_err asserted");
         prev_proto = proto_err;
         prev_addr  = addr_err;

         // ---- data valid pipeline ----
         dv3 = dv2;
         dv2 = dv1;
         dv1 = data_vld_r0;
      end
   end

   // ----------------------------------------------------------------
   // constrained-random traffic generator (deterministic LCG)
   // ----------------------------------------------------------------
   reg [31:0] rng;
   function [31:0] rnd;
      input dummy;
      begin
         rng = rng * 32'd1664525 + 32'd1013904223;
         rnd = rng;
      end
   endfunction

   integer seed_arg, expect_fatal, allow_fatal;
   integer drv_reads, drv_writes;
   integer cycles, stop, timeout_hit;

   // write driver state
   reg     wnext_v, wcur_v;
   integer wnext_idx, wcur_idx;
   reg [63:0] wnext_d [0:7];
   reg [63:0] wcur_d  [0:7];
   integer wcur_beat, wcur_gap;
   reg     wprev_drove;

   integer ii, jj, t;
   reg [31:0] r1, r2, r3, r4;
   integer probe, free_id, found;
   integer ridx, widx, kk;
   reg [33:0] ltag;
   reg crit, dum;
   reg [63:0] dlo, dhi;
   integer fbid_used;
   reg wedge_bad;
   integer ll;

   initial begin
      // ---- init ----
      pa = 35'd0; rd_req = 0; rd_dummy_req = 0; wr_req = 0;
      wr_data_vld = 0; rd_req_id = 0; wr_data = 0;
      errors = 0;

      for (ii = 0; ii < 32; ii = ii + 1) oracle[ii] = 512'd0;
      for (ii = 0; ii < 8; ii = ii + 1) begin
         snap_line[ii] = 512'd0; ro_id[ii] = 0; ro_line[ii] = 0;
         ro_crit[ii] = 0; ro_dum[ii] = 0; ro_grp[ii] = 0;
         mwcol_q[ii] = 0; mwout_q[ii] = 0;
      end
      for (ii = 0; ii < 1024; ii = ii + 1) grp_mecc_seen[ii] = 1'b0;

      mwcol_head = 0; mwcol_tail = 0; mwcol_cnt = 0; mwbeat = 0; mwsh = 0;
      mwout_head = 0; mwout_tail = 0; mwout_cnt = 0;
      ro_head = 0; ro_tail = 0; ro_cnt = 0; group_seq = 0;
      slot_busy = 8'd0; beat_sub = 0;
      exp_wr = 0; obs_rd = 0; dv1 = 0; dv2 = 0; dv3 = 0;
      rd_req_cnt = 0; fills_done = 0; dummy_cnt = 0; raw_cnt = 0;
      max_out = 0; wr_req_cnt = 0; writes_committed = 0; wr_done_cnt = 0;
      retry_cnt = 0; fbid_mask = 8'd0;
      rerr_beats = 0; rerr_fills = 0;
      fatal_seen = 0; fatal_line = 0;
      prev_rd_req = 0; prev_proto = 0; prev_addr = 0;

      if (!$value$plusargs("seed=%d", seed_arg)) seed_arg = 32'h00c2_5eed;
      expect_fatal = $test$plusargs("expect_fatal") ? 1 : 0;
      allow_fatal  = $test$plusargs("allow_fatal")  ? 1 : 0;
      rng = seed_arg ^ 32'h9e3779b9;
      drv_reads = 0; drv_writes = 0;
      wnext_v = 0; wcur_v = 0; wcur_beat = 0; wcur_gap = 0;
      wprev_drove = 0;

      $display("TB_AXI_STRESS start seed=%0d expect_fatal=%0d allow_fatal=%0d",
               seed_arg, expect_fatal, allow_fatal);

      repeat (4) @(negedge clk);
      rst_l = 1'b1;
      repeat (2) @(negedge clk);

      // ---- main traffic loop ----
      stop = 0;
      timeout_hit = 0;
      cycles = 0;
      while (!stop && cycles < 400000) begin
         @(negedge clk);
         cycles = cycles + 1;

         // default: no request pulses
         rd_req = 1'b0; rd_dummy_req = 1'b0; wr_req = 1'b0;
         wr_data_vld = 1'b0;

         if (lm_wr_fatal || fatal_seen) begin
            stop = 1;
            wcur_v = 0; wnext_v = 0;
         end else begin
            // ---- advance write collection driver ----
            if (wcur_v) begin
               if (wprev_drove) begin
                  wprev_drove = 1'b0;
                  wcur_beat = wcur_beat + 1;
                  if (wcur_beat >= 8) begin
                     wcur_v = 0;
                  end else begin
                     wcur_gap = rnd(0) % 21;
                  end
               end
            end
            wprev_drove = 1'b0;

            // ---- promote acked write request ----
            if (wnext_v && wr_ack) begin
               for (jj = 0; jj < 8; jj = jj + 1)
                  wcur_d[jj] = wnext_d[jj];
               wcur_idx = wnext_idx;
               wcur_v = 1; wcur_beat = 0; wcur_gap = 0;
               wnext_v = 0;
            end

            // ---- drive write data beats (random gaps 0..20) ----
            if (wcur_v) begin
               if (wcur_beat < 8) begin
                  if (wcur_gap > 0) begin
                     wcur_gap = wcur_gap - 1;
                  end else begin
                     wr_data = wcur_d[wcur_beat];
                     wr_data_vld = 1'b1;
                     wprev_drove = 1'b1;
                  end
               end
            end

            // ---- issue a new write request (one outstanding sctag write) ----
            if (!wcur_v && !wnext_v && drv_writes < WR_TARGET &&
                mwout_cnt == 0) begin
               r1 = rnd(0);
               if ((r1 % 100) < 75) begin
                  widx = (r1 >> 8) % NLINE;
                  for (kk = 0; kk < 8; kk = kk + 1) begin
                     dlo = rnd(0);
                     dhi = rnd(0);
                     wnext_d[kk] = {dlo[31:0], dhi[31:0]};
                  end
                  wnext_idx = widx;
                  wnext_v = 1'b1;
                  ltag = BASE_TAG + widx;
                  pa = {ltag, 1'b0};
                  wr_req = 1'b1;
                  drv_writes = drv_writes + 1;
               end
            end

            // ---- issue reads (only when not pulsing wr_req: shared pa) ----
            if (!wr_req && drv_reads < RD_TARGET &&
                drv_reads < (2 * drv_writes + 24)) begin
               r2 = rnd(0);
               if ((r2 % 100) < 62) begin
                  // find a free FBID slot
                  probe = ((r2 >> 8) & 7);
                  free_id = -1;
                  for (kk = 0; kk < 8; kk = kk + 1) begin
                     if (free_id < 0 && !slot_busy[(probe + kk) & 7])
                        free_id = (probe + kk) & 7;
                  end
                  if (free_id >= 0) begin
                     r3 = rnd(0);
                     if (((r3 % 100) < 30) && (mwout_cnt > 0)) begin
                        // bias toward an active write line to force RAW
                        kk = r3 % mwout_cnt;
                        ltag = mwout_q[(mwout_head + kk) & 7];
                        ridx = lidx(ltag);
                     end else begin
                        ridx = (r3 >> 8) % NLINE;
                     end
                     if (ridx < 0 || ridx >= NLINE) ridx = 0;
                     ltag = BASE_TAG + ridx;
                     r4 = rnd(0);
                     crit = r4[8];
                     dum  = ((r4 % 100) < 6);
                     pa = {ltag, crit};
                     rd_req = 1'b1;
                     rd_req_id = free_id[2:0];
                     rd_dummy_req = dum;
                     drv_reads = drv_reads + 1;
                  end
               end
            end

            // ---- normal termination check ----
            if (drv_reads >= RD_TARGET && drv_writes >= WR_TARGET &&
                !wcur_v && !wnext_v && mwout_cnt == 0 &&
                ro_cnt == 0 && exp_wr == obs_rd) begin
               stop = 1;
            end
         end
      end

      if (cycles >= 400000 && !stop) begin
         timeout_hit = 1;
         fail("traffic loop timed out");
      end

      // let fatal monitor catch up / pipeline drain
      repeat (6) @(negedge clk);

      // ---- fatal wedge verification ----
      if (lm_wr_fatal || fatal_seen) begin
         if (!fatal_seen) begin
            // monitor should have latched within 6 cycles
            fail("wr_fatal high but monitor did not latch fatal");
         end
         if (lm_wr_fatal !== 1'b1) fail("wr_fatal not sticky high");
         if (wr_err !== 1'b1) fail("wr_err not high after fatal");
         if (retry_cnt < 4) fail("fatal with fewer than RETRY_BOUND retries");
         wedge_bad = 1'b0;
         for (t = 0; t < 200; t = t + 1) begin
            @(negedge clk);
            if (lm_rd_accept || awvalid || wvalid || lm_wr_done)
               wedge_bad = 1'b1;
         end
         if (wedge_bad) fail("wedge violated after fatal (activity seen)");
      end

      // ---- coverage report ----
      fbid_used = 0;
      for (ii = 0; ii < 8; ii = ii + 1)
         if (fbid_mask[ii]) fbid_used = fbid_used + 1;

      $display("COVER reads_req=%0d fills_done=%0d dummy=%0d writes_req=%0d writes_committed=%0d wr_done=%0d",
               rd_req_cnt, fills_done, dummy_cnt, wr_req_cnt,
               writes_committed, wr_done_cnt);
      $display("COVER raw_overlaps=%0d max_outstanding=%0d fbid_used=%0d retries=%0d fatal=%0d rerr_beats=%0d rerr_fills=%0d",
               raw_cnt, max_out, fbid_used, retry_cnt, fatal_seen,
               rerr_beats, rerr_fills);
      if (fatal_seen)
         $display("COVER fatal_line_idx=%0d cycles=%0d", lidx(fatal_line), cycles);
      else
         $display("COVER cycles=%0d", cycles);

      // ---- coverage min checks (normal completion) ----
      if (!fatal_seen) begin
         if (rd_req_cnt <= 200) fail("coverage: reads <= 200");
         if (fills_done <= 200) fail("coverage: fills <= 200");
         if (writes_committed <= 100) fail("coverage: writes <= 100");
         if (wr_done_cnt <= 100) fail("coverage: wr_done <= 100");
         if (wr_done_cnt != writes_committed)
            fail("wr_done count != writes committed");
         if (raw_cnt <= 10) fail("coverage: raw overlaps <= 10");
         if (fbid_used < 4) fail("coverage: fewer than 4 FBIDs used");
         if (max_out < 8) fail("coverage: never flooded all 8 read slots");
      end

      // ---- verdict ----
      if (errors != 0) begin
         $display("TB_AXI_STRESS FAIL errors=%0d fatal=%0d", errors, fatal_seen);
      end else if (fatal_seen) begin
         if (expect_fatal || allow_fatal)
            $display("TB_AXI_STRESS PASS-FATAL");
         else begin
            $display("FAIL: unexpected fatal (use +allow_fatal/+expect_fatal)");
            $display("TB_AXI_STRESS FAIL unexpected_fatal");
         end
      end else begin
         if (expect_fatal) begin
            $display("FAIL: +expect_fatal but no fatal occurred");
            $display("TB_AXI_STRESS FAIL expected_fatal_missing");
         end else begin
            $display("TB_AXI_STRESS PASS");
         end
      end
      $finish;
   end

   // global watchdog
   initial begin
      #20000000;
      $display("TB_AXI_STRESS TIMEOUT");
      $finish;
   end

endmodule
