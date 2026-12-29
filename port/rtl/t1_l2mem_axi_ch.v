// ---------------------------------------------------------------------
// t1_l2mem_axi_ch.v - per-channel L2 memory adapter (TODO 7.1):
// the sctag-facing transaction contract of dram_l2mem_ch, implemented
// over a synthesizable AXI4 line master instead of simulation arrays.
//
// Contract toward the sctag side is EXACTLY dram_l2mem_ch's (interface
// inventory of record; tb_l2mem.v is the unit-test arbiter):
//   - rd_req pulse accepted immediately into the per-FBID slot; rd_ack
//     one cycle later, independent of fill streaming.  Acceptance never
//     waits on hazards: the slot table exactly matches sctag's
//     outstanding capacity, so hazards gate the AXI issue, never the
//     sctag handshake.
//   - fills: 4 consecutive data_vld_r0 beats per request in strict
//     acceptance order, critical-chunk-first wrap, rd_req_id echoed,
//     data/ecc/error flags 3 cycles after each beat's valid.
//   - rd_dummy_req: same 4 beats, zero payload, no errors, no AXI.
//   - write: the wr_req pulse is ALWAYS captured, even while a write is
//     in flight (sctag emits a one-cycle pulse; dropping it deadlocks
//     sctag forever).  wr_ack asserts when the write slot is free -
//     BEFORE any data beat.  8x64b beats with arbitrary gaps assemble
//     the line (NO timeout), ECC is computed, the AXI write is issued
//     once WAR clears, and the slot is retained until BRESP.
//   - ordering: a read whose line matches a captured/pending/in-flight
//     write waits for BRESP before its AXI read is issued (RAW).  The
//     write waits for any matching in-flight read burst before issue
//     (WAR).  Line identity is PA[39:6] - PA[5] is inside the line.
//   - RRESP non-OKAY forces mecc on the affected beats (never clean).
//   - ECC_POLICY (round 37): ECC_STORED_SIDEBAND keeps the full local
//     decode / stored-ruser contract; ECC_CONTROLLER and ECC_NONE
//     disable local DRAM ECC decode (RUSER is ignored; RRESP errors
//     still force mecc) and emit a locally computed ECC of the returned
//     data on ecc_r2 so downstream L2 consumers remain parity-coherent.
//     Write errors are disposed of in the line master as bounded retry
//     then fatal escalation; the master reports a permanent failure
//     with its sticky wr_fatal.  This adapter's wr_err output is a
//     direct combinational pass-through of that wr_fatal (the old
//     sticky-bit-and-continue semantics are gone: errors are no longer
//     left in an internal sticky bit while the system runs unaware).
//     On fatal the master never pulses lm_wr_done, so the adapter
//     naturally wedges in WS_FLIGHT: the write slot never releases,
//     wr_ack never re-asserts, and sctag backpressure propagates.  That
//     observable machine-check-class wedge is INTENDED - the memory
//     image is inconsistent and continuing is worse.
// ---------------------------------------------------------------------

`ifndef ECC_STORED_SIDEBAND
 `define ECC_STORED_SIDEBAND 0
 `define ECC_CONTROLLER      1
 `define ECC_NONE            2
`endif

module t1_l2mem_axi_ch #(
   parameter integer ECC_POLICY = `ECC_STORED_SIDEBAND
) (
   input          clk,
   input          rst_l,

   // sctag-facing request interface
   input  [34:0]  pa,             // PA[39:5]
   input          rd_req,
   input  [2:0]   rd_req_id,
   input          rd_dummy_req,
   input          wr_req,
   input          wr_data_vld,
   input  [63:0]  wr_data,
   output         rd_ack,
   output         wr_ack,
   output         data_vld_r0,
   output [1:0]   chunk_id_r0,
   output [2:0]   rd_req_id_r0,
   output [127:0] data_r2,
   output [127:0] data_corr_r2,
   output [27:0]  ecc_r2,
   output         mecc_err_r2,
   output         secc_err_r2,
   output reg     addr_err,
   output reg     proto_err,
   output         wr_err,         // pass-through of master wr_fatal (sticky)

   // line-master read interface
   output reg     lm_rd_req,
   output reg [33:0] lm_rd_pa,    // PA[39:6]
   output reg [2:0]  lm_rd_id,
   input          lm_rd_accept,
   input          lm_rd_beat_vld,
   input  [2:0]   lm_rd_beat_id,
   input  [127:0] lm_rd_beat_data,
   input  [27:0]  lm_rd_beat_ecc,
   input          lm_rd_beat_err,
   input          lm_rd_beat_last,

   // line-master write interface
   output reg     lm_wr_req,
   output reg [33:0] lm_wr_pa,
   output reg [511:0] lm_wr_data,
   output reg [111:0] lm_wr_ecc,
   input          lm_wr_accept,
   input          lm_wr_done,
   input          lm_wr_done_err,
   input          lm_wr_fatal
);

   // ----------------------------------------------------------------
   // ECC encode - must match tb_l2mem.v / dram_l2mem.v exactly; the
   // unit test re-encodes independently and is the arbiter.
   // ----------------------------------------------------------------
   function [6:0] ecc7;
      input [31:0] d;
      reg [6:0] c;
      reg x;
      begin
         c[0] = d[0]^d[1]^d[3]^d[4]^d[6]^d[8]^d[10]^d[11]^d[13]^d[15]^d[17]^d[19]^d[21]^d[23]^d[25]^d[26]^d[28]^d[30];
         c[1] = d[0]^d[2]^d[3]^d[5]^d[6]^d[9]^d[10]^d[12]^d[13]^d[16]^d[17]^d[20]^d[21]^d[24]^d[25]^d[27]^d[28]^d[31];
         c[2] = d[1]^d[2]^d[3]^d[7]^d[8]^d[9]^d[10]^d[14]^d[15]^d[16]^d[17]^d[22]^d[23]^d[24]^d[25]^d[29]^d[30]^d[31];
         // c3 canonical: NO d[31] (zzecc_sctag_ecc39 / dram_l2mem) - the
         // first round of this file had d[31] folded in and c[6] tied to
         // 0, which made encode/decode self-consistent inside the AXI
         // stack but bit-inexact against the sctag decoder: single-bit
         // flips decoded as double-bit (uncorrectable) on some words and
         // "corrected" the wrong bit on others (ras_ceue NEG victim
         // 0xC0DE0003 came back 0xC0DE0042 - bit6 flipped instead of the
         // injected bit0).  tb_axi_l2mem golden vectors guard this.
         c[3] = d[4]^d[5]^d[6]^d[7]^d[8]^d[9]^d[10]^d[18]^d[19]^d[20]^d[21]^d[22]^d[23]^d[24]^d[25];
         c[4] = d[11]^d[12]^d[13]^d[14]^d[15]^d[16]^d[17]^d[18]^d[19]^d[20]^d[21]^d[22]^d[23]^d[24]^d[25];
         c[5] = d[26]^d[27]^d[28]^d[29]^d[30]^d[31];
         x    = d[2]^d[5]^d[7]^d[9]^d[12]^d[14]^d[16]^d[18]^d[20]^d[22]^d[24]^d[27]^d[29]^d[31];
         c[6] = c[1]^c[2]^c[3]^c[4]^c[5]^x;   // p6 overall parity - NOT 0
         ecc7 = c;
      end
   endfunction
   function [27:0] ecc28;
      input [127:0] d;
      begin
         ecc28 = {ecc7(d[127:96]), ecc7(d[95:64]), ecc7(d[63:32]), ecc7(d[31:0])};
      end
   endfunction

   // ----------------------------------------------------------------
   // read slot table, one entry per FBID.
   //   ST_EMPTY -> ST_WAIT (axi issue pending) -> ST_FILLING (beats
   //   arriving) -> ST_READY (buffered, emission candidate) -> ST_EMPTY
   //   dummies jump straight to ST_READY with zero payload.
   // ----------------------------------------------------------------
   localparam ST_EMPTY   = 2'd0;
   localparam ST_WAIT    = 2'd1;
   localparam ST_FILLING = 2'd2;
   localparam ST_READY   = 2'd3;

   reg [1:0]   rd_state  [0:7];
   reg [33:0]  rd_line   [0:7];   // PA[39:6]
   reg         rd_crit   [0:7];   // PA[5]
   reg         rd_dum    [0:7];
   reg [511:0] rd_buf    [0:7];
   reg [111:0] rd_ecb    [0:7];
   reg [3:0]   rd_errb   [0:7];   // per-chunk RRESP error flags
   reg [1:0]   rd_nbeat  [0:7];

   // acceptance-order FIFO for strict emission ordering
   reg [2:0]   ord_id [0:7];
   reg [2:0]   ord_wr, ord_rd;
   reg [3:0]   ord_cnt;
   wire        ord_empty = (ord_cnt == 4'd0);

   // ----------------------------------------------------------------
   // write slot + pending-request latch
   // ----------------------------------------------------------------
   localparam WS_IDLE    = 2'd0;
   localparam WS_COLLECT = 2'd1;
   localparam WS_READY   = 2'd2;
   localparam WS_FLIGHT  = 2'd3;

   reg [1:0]   wstate;
   reg         wpending;
   reg [33:0]  wpending_pa;
   reg [33:0]  wline_pa;
   reg [511:0] wshift;
   reg [2:0]   wbeat;

   wire w_outst = (wstate != WS_IDLE) | wpending;

   // RAW hazard evaluated at AXI-issue time: any captured write to the
   // line, in any stage, blocks the read's issue (conservative and
   // correct: the read simply returns post-write data).
   // WAR: write issue waits while any same-line read is IN FLIGHT on
   // AXI (ST_FILLING).  ST_WAIT reads must NOT block the write: a
   // writeback requires the line present and dirty, hence a completed
   // fill - the first same-line access in any window is therefore
   // always the writeback itself, and a same-line read in ST_WAIT is
   // necessarily RAW-ordered BEHIND this write.  Counting it as WAR
   // would deadlock (write waits for read, read waits for write).
   reg war_hazard;
   integer ti;
   always @(*) begin
      war_hazard = 1'b0;
      for (ti = 0; ti < 8; ti = ti + 1)
         if ((rd_state[ti] == ST_FILLING) &&
             (rd_line[ti] == wline_pa) && !rd_dum[ti])
            war_hazard = 1'b1;
   end

   // ----------------------------------------------------------------
   // handshakes toward the line master: present-and-hold with retry.
   //   read:  ri_valid/ri_id track the request currently presented;
   //          acceptance advances the slot and frees the presenter.
   //   write: same pattern for the assembled line.
   // ----------------------------------------------------------------
   reg        ri_valid;
   reg [2:0]  ri_id;

   // emission engine
   reg        em_active;
   reg [1:0]  em_beat;
   reg [2:0]  em_id;
   reg        em_gap;

   // r0 -> r1 -> r2 -> r3 pipeline
   reg [127:0] dp1, dp2, dp3;
   reg [127:0] dcorr_p3;
   reg [27:0]  ep1, ep2, ep3;
   reg         fm_p1, fm_p2, fm_p3;   // forced-mecc (RRESP error) pipe
   reg         mecc_p3, secc_p3;

   wire [1:0] em_chunk = rd_crit[em_id] ? (em_beat + 2'd2) : em_beat;

   assign data_vld_r0  = em_active;
   assign chunk_id_r0  = em_chunk;
   assign rd_req_id_r0 = em_id;
   assign data_r2      = dp3;
   // Round 37 ECC backend policy:
   //  STORED_SIDEBAND: ecc_r2 is the stored RUSER sideband byte-for-byte.
   //  CONTROLLER / NONE: no stored sideband contract; emit locally
   //  computed ECC of the returned data so downstream L2 consumers see
   //  self-consistent parity (DRAM RAS protection is controller-native
   //  or explicitly disabled).
   wire stored_ecc = (ECC_POLICY == `ECC_STORED_SIDEBAND);
   assign data_corr_r2 = stored_ecc ? dcorr_p3 : dp3;
   assign ecc_r2       = stored_ecc ? ep3 : ecc28(dp3);
   assign mecc_err_r2  = mecc_p3 | fm_p3;
   assign secc_err_r2  = secc_p3 & ~mecc_p3 & ~fm_p3;

   // ECC decode of the dp2/ep2 stage (dram_l2mem.v:188-215 construction)
   wire [31:0] ec_d0, ec_d1, ec_d2, ec_d3;
   wire [5:0]  ec_c0, ec_c1, ec_c2, ec_c3;
   wire        ec_p0, ec_p1, ec_p2, ec_p3;
   zzecc_sctag_ecc39 u_ec_w0 (.din(dp2[127:96]), .parity(ep2[27:21]),
                              .dout(ec_d0), .cflag(ec_c0), .pflag(ec_p0));
   zzecc_sctag_ecc39 u_ec_w1 (.din(dp2[95:64]),  .parity(ep2[20:14]),
                              .dout(ec_d1), .cflag(ec_c1), .pflag(ec_p1));
   zzecc_sctag_ecc39 u_ec_w2 (.din(dp2[63:32]),  .parity(ep2[13:7]),
                              .dout(ec_d2), .cflag(ec_c2), .pflag(ec_p2));
   zzecc_sctag_ecc39 u_ec_w3 (.din(dp2[31:0]),   .parity(ep2[6:0]),
                              .dout(ec_d3), .cflag(ec_c3), .pflag(ec_p3));
   wire ec_ce   = ec_p0 | ec_p1 | ec_p2 | ec_p3;
   wire ec_ue   = ((ec_c0 != 6'b0) & ~ec_p0) | ((ec_c1 != 6'b0) & ~ec_p1) |
                  ((ec_c2 != 6'b0) & ~ec_p2) | ((ec_c3 != 6'b0) & ~ec_p3);
   wire ec_mecc = ec_ue;
   wire ec_secc = ec_ce & ~ec_ue;

   function [127:0] chunk128;
      input [511:0] l;
      input [1:0]   c;
      begin
         case (c)
           2'd0:    chunk128 = l[511:384];
           2'd1:    chunk128 = l[383:256];
           2'd2:    chunk128 = l[255:128];
           default: chunk128 = l[127:0];
         endcase
      end
   endfunction
   function [27:0] echunk28;
      input [111:0] e;
      input [1:0]   c;
      begin
         case (c)
           2'd0:    echunk28 = e[111:84];
           2'd1:    echunk28 = e[83:56];
           2'd2:    echunk28 = e[55:28];
           default: echunk28 = e[27:0];
         endcase
      end
   endfunction

   reg rack_r, wack_r;
   assign rd_ack = rack_r;
   assign wr_ack = wack_r;
   assign wr_err = lm_wr_fatal;

   // scan result for read issue: lowest-id waiting slot without a RAW
   // hazard, combinationally.
   reg        scan_hit;
   reg [2:0]  scan_id;
   integer    si;
   always @(*) begin
      scan_hit = 1'b0;
      scan_id  = 3'd0;
      for (si = 7; si >= 0; si = si - 1) begin
         if (rd_state[si] == ST_WAIT && !rd_dum[si] &&
             !(w_outst && (rd_line[si] == wline_pa)) &&
             !(wpending && (rd_line[si] == wpending_pa))) begin
            scan_hit = 1'b1;
            scan_id  = si[2:0];
         end
      end
   end

   // ord FIFO push/pop accounting (both can fire in one cycle)
   wire ord_push = rd_req;
   wire ord_pop  = em_active & (em_beat == 2'd3);

   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         rack_r <= 1'b0;
         wack_r <= 1'b0;
         ord_wr <= 3'd0;
         ord_rd <= 3'd0;
         ord_cnt <= 4'd0;
         for (ti = 0; ti < 8; ti = ti + 1) begin
            rd_state[ti] <= ST_EMPTY;
            rd_line[ti]  <= 34'd0;
            rd_crit[ti]  <= 1'b0;
            rd_dum[ti]   <= 1'b0;
            rd_buf[ti]   <= 512'd0;
            rd_ecb[ti]   <= 112'd0;
            rd_errb[ti]  <= 4'd0;
            rd_nbeat[ti] <= 2'd0;
         end
         wstate      <= WS_IDLE;
         wpending    <= 1'b0;
         wpending_pa <= 34'd0;
         wline_pa    <= 34'd0;
         wshift      <= 512'd0;
         wbeat       <= 3'd0;
         ri_valid    <= 1'b0;
         ri_id       <= 3'd0;
         em_active   <= 1'b0;
         em_beat     <= 2'd0;
         em_id       <= 3'd0;
         em_gap      <= 1'b0;
         dp1 <= 128'd0; dp2 <= 128'd0; dp3 <= 128'd0;
         dcorr_p3 <= 128'd0;
         ep1 <= 28'd0;  ep2 <= 28'd0;  ep3 <= 28'd0;
         fm_p1 <= 1'b0; fm_p2 <= 1'b0; fm_p3 <= 1'b0;
         mecc_p3 <= 1'b0; secc_p3 <= 1'b0;
         lm_rd_req <= 1'b0;
         lm_rd_pa  <= 34'd0;
         lm_rd_id  <= 3'd0;
         lm_wr_req <= 1'b0;
         lm_wr_pa  <= 34'd0;
         lm_wr_data<= 512'd0;
         lm_wr_ecc <= 112'd0;
         addr_err  <= 1'b0;
         proto_err <= 1'b0;
      end else begin
         rack_r <= 1'b0;
         wack_r <= 1'b0;

         // ---------------- read capture ----------------
         if (rd_req) begin
            rack_r <= 1'b1;
            if (rd_state[rd_req_id] != ST_EMPTY)
               proto_err <= 1'b1;   // sctag FBID violation; still acked
            rd_state[rd_req_id] <= rd_dummy_req ? ST_READY : ST_WAIT;
            rd_line[rd_req_id]  <= pa[34:1];
            rd_crit[rd_req_id]  <= pa[0];
            rd_dum[rd_req_id]   <= rd_dummy_req;
            rd_buf[rd_req_id]   <= 512'd0;
            rd_ecb[rd_req_id]   <= 112'd0;
            rd_errb[rd_req_id]  <= 4'd0;
            rd_nbeat[rd_req_id] <= 2'd0;
            ord_id[ord_wr] <= rd_req_id;
            ord_wr <= ord_wr + 3'd1;
         end
         if (ord_pop)
            ord_rd <= ord_rd + 3'd1;
         case ({ord_push, ord_pop})
           2'b10:   ord_cnt <= ord_cnt + 4'd1;
           2'b01:   ord_cnt <= ord_cnt - 4'd1;
           default: ord_cnt <= ord_cnt;
         endcase

         // ---------------- read issue: present-and-hold ----------------
         if (!ri_valid && scan_hit) begin
            ri_valid  <= 1'b1;
            ri_id     <= scan_id;
            lm_rd_req <= 1'b1;
            lm_rd_pa  <= rd_line[scan_id];
            lm_rd_id  <= scan_id;
         end else if (ri_valid && lm_rd_accept) begin
            // master captured the request; slot now filling
            rd_state[ri_id] <= ST_FILLING;
            ri_valid  <= 1'b0;
            lm_rd_req <= 1'b0;
         end

         // ---------------- read return capture ----------------
         if (lm_rd_beat_vld) begin
            case (rd_nbeat[lm_rd_beat_id])
              2'd0: begin
                 rd_buf[lm_rd_beat_id][511:384] <= lm_rd_beat_data;
                 rd_ecb[lm_rd_beat_id][111:84]  <= lm_rd_beat_ecc;
                 rd_errb[lm_rd_beat_id][0]      <= lm_rd_beat_err;
              end
              2'd1: begin
                 rd_buf[lm_rd_beat_id][383:256] <= lm_rd_beat_data;
                 rd_ecb[lm_rd_beat_id][83:56]   <= lm_rd_beat_ecc;
                 rd_errb[lm_rd_beat_id][1]      <= lm_rd_beat_err;
              end
              2'd2: begin
                 rd_buf[lm_rd_beat_id][255:128] <= lm_rd_beat_data;
                 rd_ecb[lm_rd_beat_id][55:28]   <= lm_rd_beat_ecc;
                 rd_errb[lm_rd_beat_id][2]      <= lm_rd_beat_err;
              end
              default: begin
                 rd_buf[lm_rd_beat_id][127:0]   <= lm_rd_beat_data;
                 rd_ecb[lm_rd_beat_id][27:0]    <= lm_rd_beat_ecc;
                 rd_errb[lm_rd_beat_id][3]      <= lm_rd_beat_err;
              end
            endcase
            rd_nbeat[lm_rd_beat_id] <= rd_nbeat[lm_rd_beat_id] + 2'd1;
            if (lm_rd_beat_last)
               rd_state[lm_rd_beat_id] <= ST_READY;
         end

         // ---------------- write request capture ----------------
         if (wr_req) begin
            if (wstate == WS_IDLE) begin
               wack_r      <= 1'b1;
               wstate      <= WS_COLLECT;
               wline_pa    <= pa[34:1];
               wshift      <= 512'd0;
               wbeat       <= 3'd0;
            end else if (!wpending) begin
               wpending    <= 1'b1;
               wpending_pa <= pa[34:1];
            end else begin
               proto_err <= 1'b1;   // sctag never double-pends writes
            end
         end

         // write data beats - arbitrary gaps, no timeout, ever
         if (wr_data_vld && (wstate == WS_COLLECT)) begin
            wshift <= {wshift[447:0], wr_data};
            if (wbeat == 3'd7) begin
               wstate <= WS_READY;
               wbeat  <= 3'd0;
            end else begin
               wbeat <= wbeat + 3'd1;
            end
         end

         // ---------------- write issue: present-and-hold ----------------
         if (wstate == WS_READY && !war_hazard && !lm_wr_req) begin
            lm_wr_req  <= 1'b1;
            lm_wr_pa   <= wline_pa;
            lm_wr_data <= wshift;
            lm_wr_ecc  <= {ecc28(wshift[511:384]), ecc28(wshift[383:256]),
                            ecc28(wshift[255:128]), ecc28(wshift[127:0])};
         end else if (lm_wr_req && lm_wr_accept) begin
            lm_wr_req <= 1'b0;
            wstate    <= WS_FLIGHT;
         end

         // ---------------- write completion: BRESP ends retention -------
         // lm_wr_done arrives only after an OKAY BRESP (the master retries
         // or wedges on errors), so no error latching is needed here.
         if (lm_wr_done && (wstate == WS_FLIGHT)) begin
            if (wpending) begin
               wack_r      <= 1'b1;
               wstate      <= WS_COLLECT;
               wline_pa    <= wpending_pa;
               wshift      <= 512'd0;
               wbeat       <= 3'd0;
               wpending    <= 1'b0;
            end else begin
               wstate <= WS_IDLE;
            end
         end

         // ---------------- emission engine ----------------
         if (!em_active && !em_gap && !ord_empty &&
             rd_state[ord_id[ord_rd]] == ST_READY) begin
            em_active <= 1'b1;
            em_beat   <= 2'd0;
            em_id     <= ord_id[ord_rd];
         end else if (em_active) begin
            if (em_beat == 2'd3) begin
               em_active <= 1'b0;
               em_gap    <= 1'b1;
               rd_state[em_id] <= ST_EMPTY;
            end else begin
               em_beat <= em_beat + 2'd1;
            end
         end else if (em_gap) begin
            em_gap <= 1'b0;
         end

         // fill pipeline: beat-valid at r0, data/ecc/err at r0+3.
         dp1   <= em_active ? chunk128(rd_buf[em_id], em_chunk) : 128'd0;
         ep1   <= em_active ? echunk28(rd_ecb[em_id], em_chunk) : 28'd0;
         fm_p1 <= em_active ? rd_errb[em_id][em_chunk]          : 1'b0;
         dp2   <= dp1;
         ep2   <= ep1;
         fm_p2 <= fm_p1;
         dp3   <= dp2;
         dcorr_p3 <= {ec_d0, ec_d1, ec_d2, ec_d3};
         ep3   <= ep2;
         fm_p3 <= fm_p2;
         mecc_p3 <= stored_ecc ? ec_mecc : 1'b0;
         secc_p3 <= stored_ecc ? ec_secc : 1'b0;
      end
   end

endmodule
