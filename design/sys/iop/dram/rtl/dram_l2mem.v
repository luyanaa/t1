`ifdef RTL_L2MEM_DRAM
`ifndef RTL_AXI_DRAM

// ---------------------------------------------------------------------
// dram_l2mem_ch - one L2 memory channel, rebuilt as a *line transaction*
// adapter rather than a DRAM timing stub.
//
// Transaction semantics (matches what sctag_wbctl.v / sctag_mbctl.v
// actually expect, see dram_l2if.v:940-1030 and :1340-1420):
//
//   read   rd_req (pulse) + pa=PA[39:5] + rd_req_id
//          -> rd_ack  = "request captured" credit, one clk after the
//             pulse, independent of how many fills are still streaming
//          -> 4 fill beats, one per clk, tagged with rd_req_id_r0 and
//             chunk_id_r0; the first beat is the 16B chunk containing
//             the requested 32B (dram_l2if returns the critical chunk
//             first and wraps, not a fixed 0..3 ramp)
//          -> data_r2/ecc_r2 two clks after data_vld_r0 (the r0->r1->r2
//             staging sctag does for the fill buffer)
//          rd_dummy_req: ack only, no beats (opens no DRAM page in the
//          real controller; here it must still be acknowledged or the
//          mbctl entry leaks).
//
//   write  wr_req (level) -> wr_ack = "full 64B write buffer reserved",
//          asserted BEFORE any data arrives (wbctl leaves state1 on
//          dram_sctag_wr_ack_d1 and only then drives scbuf data, so an
//          ack that waits for data deadlocks and can only be broken by a
//          timeout).  Eight 64b beats then commit the whole line.
//          AXI BVALID later maps onto this slot, never onto wr_ack.
//
// Address map is explicit and non-overlapping: a 1 MB window at
// 0xfff0_0000_00 (boot image + diag text) and a 1 MB window at
// 0x00f0_0000_00 (diag data).  Anything else is an address error: the
// access is still acknowledged (or the L2 would hang) but returns zero
// data and sets addr_err, instead of silently aliasing onto some other
// line the way PA[22:5] truncation did.
// ---------------------------------------------------------------------
module dram_l2mem_ch #(
   // PA[39:20] of each 1 MB window
   parameter [19:0] BOOT_BASE = 20'hFFF00,   // 0xfff0_0000_00
   parameter [19:0] RAM_BASE  = 20'h00F00,   // 0x00f0_0000_00 (4 MB window)
   parameter [17:0] RAM_BASE_4M = 18'h003C0  // PA[39:22] of 0x0f0000000
)(
   input         clk,
   input         rst_l,
   input  [34:0] pa,              // PA[39:5] (32B granular)
   input         rd_req,
   input  [2:0]  rd_req_id,
   input         rd_dummy_req,
   input         wr_req,
   input         wr_data_vld,
   input  [63:0] wr_data,
   output        rd_ack,
   output        wr_ack,
   output        data_vld_r0,
   output [1:0]  chunk_id_r0,
   output [2:0]  rd_req_id_r0,
   output [127:0] data_r2,
   output [27:0]  ecc_r2,
   output         mecc_err_r2,
   output         secc_err_r2,
   output         addr_err,        // sticky: access outside both windows
   output         proto_err        // sticky: write abandoned mid-line
);

   // 1 MB = 16384 lines of 64 B, one 512b word per line, big-endian:
   // byte A+0 is [511:504], beat k (bytes A+8k..A+8k+7) is [511-64k -: 64].
   localparam integer LINES = 16384;

   reg [511:0] boot_mem [0:LINES-1];
   // ECC is stored next to the data, exactly like the DDR part it stands in
   // for: 4 x 28 bits of SEC-DED per 64B line, chunk c at [28*c +: 28].
   // Fills must return the *stored* ecc, never regenerate it, or an
   // injected bit error would be invisible to the L2's decoder.
   reg [111:0] boot_ecc [0:LINES-1];
   // The RAM window is 4 MB: the L2 index is PA[17:8] with 12 ways, so a
   // diag needs 13+ lines that share PA[17:8] (256 KB stride) to force a
   // dirty eviction, which does not fit in 1 MB.
   localparam integer RLINES = 65536;
   reg [511:0] ram_mem  [0:RLINES-1];
   reg [111:0] ram_ecc  [0:RLINES-1];

   // Clearing is a task, not an initial block: the bench preloads the image
   // at time 0 too, and two time-0 initial blocks have no defined order, so a
   // "zero everything" initial could wipe the image written a delta earlier.
   task mem_clear;
      integer i;
      begin
         for (i = 0; i < LINES; i = i + 1) begin
            boot_mem[i] = 512'b0;
            boot_ecc[i] = 112'b0;
         end
         for (i = 0; i < RLINES; i = i + 1) begin
            ram_mem[i]  = 512'b0;
            ram_ecc[i]  = 112'b0;
         end
      end
   endtask

   // ---------------------------------------------------------------
   // Address decode
   // ---------------------------------------------------------------
   wire        in_boot = (pa[34:15] == BOOT_BASE);   // PA[39:20]
   wire        in_ram  = (pa[34:17] == RAM_BASE_4M);
   wire        in_map  = in_boot | in_ram;
   wire [13:0] line_idx = pa[14:1];          // PA[19:6], boot window
   wire [15:0] ram_idx  = pa[16:1];          // PA[21:6], RAM window
   wire [1:0]  crit_chunk = {pa[0], 1'b0};   // 16B chunk holding PA[5]

   // ---------------------------------------------------------------
   // Read side: capture queue + 4-beat fill engine
   // ---------------------------------------------------------------
   // QD is a power of two so the pointers wrap naturally.  Derive every
   // width from it: the old hardcoded 2-bit pointers (left over from the
   // 4-entry FIFO) wrapped after 4 pushes and overwrote live entries while
   // q_cnt still said "not full" -> lost FBIDs, duplicate fills, deadlock.
   localparam integer QD     = 8;   // one entry per FBID (3 bits)
   localparam integer QPTR_W = $clog2(QD);       // 3
   localparam integer QCNT_W = $clog2(QD + 1);    // 4, holds 0..QD

   reg [15:0] q_idx [0:QD-1];
   reg [2:0]  q_id  [0:QD-1];
   reg [1:0]  q_s   [0:QD-1];
   reg        q_dum [0:QD-1];
   reg [1:0]  q_reg [0:QD-1];        // 1 = boot window, 0 = ram, 2 = no map
   reg [QPTR_W-1:0] q_wr, q_rd;
   reg [QCNT_W-1:0] q_cnt;

   // serving state
   reg        active;
   reg [1:0]  beat;
   reg [15:0] cur_idx;
   reg [2:0]  cur_id;
   reg [1:0]  cur_s;
   reg        cur_dum;
   reg [1:0]  cur_reg;

   reg        ack_r, wack_r, addr_err_r, proto_err_r;
   // sctag/tagctl sample fill data at r0+3: chunk_id_r0 -> r0_d1 -> r1 ->
   // fbwr_wen_r2, and dram_data_vld_r3/rd_req_id_r3 gate the ECC and write.
   // Presenting the beat at r0+2 (as the old stub did) put every chunk one
   // slot late, so the critical chunk read back as zero.
   reg [127:0] dp1, dp2, dp3;
   // L2 stores 7-bit SEC-DED per 32-bit word (4 words = 28 bits, ecc_r2[27:21]
   // = word0 = data[127:96] ... ecc_r2[6:0] = word3 = data[31:0], layout
   // {overall_parity, c5..c0} as in lib/m1/m1.behV zzecc_sctag_ecc39).
   // Driving zeros makes the sctag decoder "correct" one bit on every read.
   reg  [27:0] ep1, ep2, ep3;
   reg  [111:0] cur_ecc;
   reg  [511:0] cur_line;
   reg [511:0] wshift;
   reg [511:0] wline_t;
   reg [2:0]   wbeat;
   reg [15:0]  wline_idx;
   reg         wreg;
   reg         wvalid;
   reg         wr_busy;
   reg [4:0]   wto;

   wire q_push  = rd_req & (q_cnt != QD);
   // QD covers every FBID the L2 can hold, so a full queue means an
   // impossible state; flag it instead of dropping the beat silently.
   // P0-3 pending-write RAW hazard: a queued read whose line matches a
   // writeback that is still streaming beats must not pop.  cur_line is
   // captured from the array in the pop cycle, so a mid-writeback pop
   // freezes the PRE-commit contents and hands the L2 a stale fill.  wr_busy
   // stays high through the commit cycle (its clear is a NBA that races the
   // array update), so gating on it holds the pop off the commit edge too;
   // the read resumes the cycle after the line has landed.  The region bit
   // must take part: boot and RAM indices are unrelated 16b spaces
   // (q_reg 2'd1 = boot / 2'd0 = RAM, wreg 1 = boot / 0 = RAM).
   wire wb_raw = wr_busy & wvalid &
                 (q_reg[q_rd] != 2'd2) &
                 ((q_reg[q_rd] == 2'd1) == wreg) &
                 (wline_idx == q_idx[q_rd]);
   wire q_pop   = ~active & (q_cnt != 0) & ~wb_raw;
   wire [QPTR_W-1:0] q_wr_nxt = q_wr + 1'b1;

   assign rd_ack       = ack_r;
   assign wr_ack       = wack_r;
   // dummy reads produce the same 4-beat fill: the original controller
   // (dram_l2if.v:1375-1409) counts l2if_dummy_data_cnt_val into l2_val,
   // and sctag_fbctl needs the beats to retire the FBID.
   assign data_vld_r0  = active;
   assign chunk_id_r0  = cur_s + beat;
   assign rd_req_id_r0 = cur_id;
   assign data_r2      = dp3;
   assign ecc_r2       = ep3;
   // Error flags the way the real controller reports them: decoded from the
   // fill beat that is about to be returned (dp2/ep2), registered alongside
   // dp3.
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
   // sctag_decc_ctl.v:145-155: correctable (single-bit) = overall parity
   // flag set; uncorrectable (multi-bit) = syndrome set with parity clear.
   // Original T1 semantics: SECC = single-bit / correctable -> fb_cerr,
   // MECC = multi-bit / uncorrectable -> fb_uerr (dram_l2if.v:1589-1600,
   // sctag_fbctl.v:1740-1790).  A beat carrying both reports MECC only
   // (uncorrectable wins), matching l2if_secc_err = ~(mecc|pa_err) & single.
   wire ec_ce = ec_p0 || ec_p1 || ec_p2 || ec_p3;
   wire ec_ue = (ec_c0 != 6'd0 && !ec_p0) || (ec_c1 != 6'd0 && !ec_p1) ||
                (ec_c2 != 6'd0 && !ec_p2) || (ec_c3 != 6'd0 && !ec_p3);
   wire ec_mecc = ec_ue;
   wire ec_secc = ec_ce && !ec_ue;
   reg  mecc_r, secc_r;
   assign mecc_err_r2  = mecc_r;
   assign secc_err_r2  = secc_r;
   assign addr_err     = addr_err_r;
   assign proto_err    = proto_err_r;

   // 16B slice of the current line for the chunk being returned
   wire [1:0] chunk_now = cur_s + beat;
   reg [127:0] beat_data;
   always @(*) begin
      case (chunk_now)
         2'd0: beat_data = cur_line[511:384];
         2'd1: beat_data = cur_line[383:256];
         2'd2: beat_data = cur_line[255:128];
         default: beat_data = cur_line[127:0];
      endcase
   end

   reg l2trace;
   integer dbg_cnt;

   // 7-bit SEC-DED check generation for one 32-bit word (identical code to
   // zzecc_sctag_ecc39, with parity input 0 => cflag/pflag are the check bits
   // that make the decoder report a clean word).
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

   // ECC of a whole 64B line, chunk c (data [511-128c -: 128]) at [28*c +: 28]
   function [111:0] line_ecc;
      input [511:0] l;
      begin
         line_ecc = {ecc28(l[127:0]), ecc28(l[255:128]),
                     ecc28(l[383:256]), ecc28(l[511:384])};
      end
   endfunction

   initial begin
      l2trace = $test$plusargs("l2trace") ? 1'b1 : 1'b0;
      dbg_cnt = 0;
   end

   initial begin
      active = 1'b0; beat = 2'd0; cur_idx = 14'b0; cur_id = 3'b0;
      cur_s = 2'b0; cur_dum = 1'b0; cur_reg = 2'd0;
      ack_r = 1'b0; wack_r = 1'b0; addr_err_r = 1'b0; proto_err_r = 1'b0;
      dp1 = 128'b0; dp2 = 128'b0; dp3 = 128'b0; cur_line = 512'b0;
      ep1 = 28'b0; ep2 = 28'b0; ep3 = 28'b0; cur_ecc = 112'b0;
      mecc_r = 1'b0; secc_r = 1'b0;
      wshift = 512'b0; wbeat = 3'd0; wline_idx = 14'b0; wreg = 1'b0;
      wr_busy = 1'b0;
      wto = 5'd0; q_wr = 0; q_rd = 0; q_cnt = 0;
   end

   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         active <= 1'b0; beat <= 2'd0; cur_idx <= 14'b0; cur_id <= 3'b0;
         cur_s <= 2'b0; cur_dum <= 1'b0; cur_reg <= 2'd0;
         ack_r <= 1'b0; wack_r <= 1'b0; addr_err_r <= 1'b0;
         proto_err_r <= 1'b0;
         dp1 <= 128'b0; dp2 <= 128'b0; dp3 <= 128'b0; cur_line <= 512'b0;
         ep1 <= 28'b0; ep2 <= 28'b0; ep3 <= 28'b0; cur_ecc <= 112'b0;
         mecc_r <= 1'b0; secc_r <= 1'b0;
         wshift <= 512'b0; wbeat <= 3'd0; wline_idx <= 14'b0;
         wr_busy <= 1'b0; wreg <= 1'b0; wto <= 5'd0;
         q_wr <= 0; q_rd <= 0; q_cnt <= 0;
      end else begin
         ack_r <= 1'b0;
         wack_r <= 1'b0;

         // ---- read capture -----------------------------------------------
         // ack means "request is in the queue", not "data is on the bus"
         // one counter, both edges of the same cycle: a push landing in the
         // cycle a pop happens must not be lost
         q_cnt <= q_cnt + (q_push ? 1'b1 : 1'b0) - (q_pop ? 1'b1 : 1'b0);
         if (rd_req && q_cnt == QD) begin
            // impossible: QD == number of FBIDs, so the L2 cannot have a
            // ninth request outstanding.  Never drop it silently.
            proto_err_r <= 1'b1;
            $display("[dram_l2mem] %m: read request with full queue id=%0d pa=%h t=%0t",
                     rd_req_id, {pa, 5'b0}, $time);
         end else if (q_push) begin
            ack_r <= 1'b1;
            q_wr  <= q_wr_nxt;
            if (in_map) begin
               q_idx[q_wr] <= in_ram ? ram_idx : line_idx;
               q_id [q_wr] <= rd_req_id;
               q_s  [q_wr] <= crit_chunk;
            end else begin
               // still queued (the L2 must get *some* completion), but the
               // data is zero and the error is latched
               q_idx[q_wr] <= 14'b0;
               q_id [q_wr] <= rd_req_id;
               q_s  [q_wr] <= crit_chunk;
               addr_err_r  <= 1'b1;
               $display("[dram_l2mem] %m: read outside map pa=%h t=%0t",
                        {pa, 5'b0}, $time);
            end
            q_dum[q_wr] <= rd_dummy_req;
            q_reg[q_wr] <= in_boot ? 2'd1 : (in_ram ? 2'd0 : 2'd2);
            if (l2trace)
               $display("[dram_l2mem] REQ  %m pa=%h id=%0d crit_chunk=%0d dmy=%b t=%0t",
                        {pa, 5'b0}, rd_req_id, crit_chunk, rd_dummy_req, $time);
         end

         // ---- fill engine -------------------------------------------------
         // The no-map entry (reg 2'd2, idx 0) is excluded from wb_raw: it
         // returns zeros anyway and must not shadow a real writeback to
         // index 0.  The engine pops on q_pop (not q_cnt != 0) so a held
         // read stays at the head with its queue credit intact.
         if (l2trace && !active && (q_cnt != 0) && wb_raw)
            $display("[dram_l2mem] RAWW %m read idx=%0d reg=%0d held for writeback idx=%0d beat=%0d t=%0t",
                     q_idx[q_rd], q_reg[q_rd], wline_idx, wbeat, $time);
         if (!active) begin
            if (q_pop) begin
               active  <= 1'b1;
               beat    <= 2'd0;
               cur_idx <= q_idx[q_rd];
               cur_id  <= q_id [q_rd];
               cur_s   <= q_s  [q_rd];
               cur_dum <= q_dum[q_rd];
               cur_reg  <= q_reg[q_rd];
               // read the line in the pop cycle: it is wanted one clk later
               // a dummy request never touches the array: the L2 only needs
               // the beats so the FBID can retire (block store will overwrite
               // the whole line).  Zero payload for the first version.
               cur_line <= (q_reg[q_rd] == 2'd2) ? 512'b0 :
                           q_dum[q_rd] ? 512'b0 :
                           (q_reg[q_rd] == 2'd1) ? boot_mem[q_idx[q_rd]] :
                                                   ram_mem [q_idx[q_rd]];
               cur_ecc <= (q_reg[q_rd] == 2'd2) ? 112'b0 :
                          q_dum[q_rd] ? 112'b0 :
                          (q_reg[q_rd] == 2'd1) ? boot_ecc[q_idx[q_rd]] :
                                                  ram_ecc [q_idx[q_rd]];
               q_rd    <= q_rd + 1'b1;
            end
         end else if (beat == 2'd3) begin
            active <= 1'b0;
         end else begin
            beat <= beat + 2'd1;
         end

         if (l2trace && active && !cur_dum)
            $display("[dram_l2mem] FILL %m pa_idx=%0d chunk=%0d id=%0d data=%h t=%0t",
                     cur_idx, chunk_now, cur_id, beat_data, $time);
         if (l2trace && (active || (q_cnt != 0)) && (dbg_cnt < 48)) begin
            dbg_cnt = dbg_cnt + 1;
            $display("[dram_l2mem] ST   %m q_cnt=%0d act=%b beat=%0d idx=%0d rst_l=%b t=%0t",
                     q_cnt, active, beat, cur_idx, rst_l, $time);
         end

         // fill-data pipeline: vld_r0 at T, data_r2 (sctag sample point) at T+3
         dp1 <= beat_data;
         dp2 <= dp1;
         dp3 <= dp2;
         ep1 <= cur_ecc[28*chunk_now +: 28];
         mecc_r <= ec_mecc;
         secc_r <= ec_secc;
         ep2 <= ep1;
         ep3 <= ep2;

         // ---- write side ---------------------------------------------------
         // wr_ack reserves the line buffer; beats arrive afterwards
         if (wr_busy && wr_req) begin
            // protocol says a new WR_REQ cannot arrive before wr_ack; if it
            // does the line would be silently lost
            proto_err_r <= 1'b1;
            $display("[dram_l2mem] %m: WR_REQ while writeback busy pa=%h t=%0t",
                     {pa, 5'b0}, $time);
         end
         if (!wr_busy) begin
            if (wr_req) begin
               wack_r    <= 1'b1;
               wr_busy   <= 1'b1;
               // the sctag address bus is shared with reads, so nothing
               // about this write may be re-derived from `pa` at beat 7
               wline_idx <= in_ram ? ram_idx : line_idx;
               wreg      <= in_boot;
               wvalid    <= in_map;
               wbeat     <= 3'd0;
               wshift    <= 512'b0;
               wto       <= 5'd0;
               if (!in_map) begin
                  addr_err_r <= 1'b1;
                  $display("[dram_l2mem] %m: write outside map pa=%h t=%0t",
                           {pa, 5'b0}, $time);
               end
            end
         end else if (wr_data_vld) begin
            wto     <= 5'd0;
            wshift  <= {wshift[447:0], wr_data};
            wbeat   <= wbeat + 3'd1;
            if (wbeat == 3'd7) begin
               wr_busy <= 1'b0;
               if (wvalid) begin
                  wline_t = {wshift[447:0], wr_data};
                  if (wreg == 2'd1) begin
                     boot_mem[wline_idx] <= wline_t;
                     boot_ecc[wline_idx] <= line_ecc(wline_t);
                  end else begin
                     ram_mem[wline_idx]  <= wline_t;
                     ram_ecc[wline_idx]  <= line_ecc(wline_t);
                  end
                  if (l2trace)
                     $display("[dram_l2mem] WB   %m idx=%0d reg=%b data=%h t=%0t",
                              wline_idx, wreg, {wshift[447:0], wr_data}, $time);
               end
            end
         end else begin
            // no data for 32 clks: never silently drop a dirty line
            wto <= wto + 5'd1;
            if (wto == 5'd31) begin
               wr_busy    <= 1'b0;
               proto_err_r <= 1'b1;
               $display("[dram_l2mem] %m: writeback abandoned after %0d beats t=%0t",
                        wbeat, $time);
            end
         end
      end
   end

   // ---- preload / back door -------------------------------------------
   // diag2hex.py images are big-endian 64-bit words at PA/8.  The bench
   // writes the image into *this* array (and not into a private copy), so
   // instruction fetch and data reference the same physical memory.
   task mem_write64;
      input [39:0] bpa;
      input [63:0] wdata;
      reg [511:0] tmp;
      reg [511:0] mask;
      integer sh;
      begin
         sh  = 64 * (7 - bpa[5:3]);
         tmp = {448'b0, wdata} << sh;
         mask = {448'b0, {64{1'b1}}} << sh;   // replace this 64b lane only
         if (bpa[39:20] == BOOT_BASE) begin
            boot_mem[bpa[19:6]] = (boot_mem[bpa[19:6]] & ~mask) | tmp;
            boot_ecc[bpa[19:6]] = line_ecc(boot_mem[bpa[19:6]]);
         end else if (bpa[39:22] == RAM_BASE_4M) begin
            ram_mem[bpa[21:6]]  = (ram_mem[bpa[21:6]]  & ~mask) | tmp;
            ram_ecc[bpa[21:6]]  = line_ecc(ram_mem[bpa[21:6]]);
         end
         // addresses outside this channel's windows are another channel's
         // (or bench-shadow) business: stay silent
      end
   endtask

   task mem_read64;
      input  [39:0] bpa;
      output [63:0] rdata;
      reg [511:0] tmp;
      integer sh;
      begin
         sh = 64 * (7 - bpa[5:3]);
         if (bpa[39:20] == BOOT_BASE)
            tmp = boot_mem[bpa[19:6]];
         else if (bpa[39:22] == RAM_BASE_4M)
            tmp = ram_mem[bpa[21:6]];
         else
            tmp = 512'b0;
         rdata = tmp >> sh;
      end
   endtask

   // Inject a data-bit error, the way a failing DDR part would: the data
   // changes, the stored ECC does not.  `mask` selects the bits inside the
   // 32-bit word that holds PA - one bit for a correctable error, two for
   // an uncorrectable one.
   task mem_flip;
      input [39:0] bpa;
      input [31:0] mask;
      reg [511:0] tmp;
      integer sh;
      begin
         sh = 32 * (15 - bpa[5:2]);
         if (bpa[39:20] == BOOT_BASE) begin
            tmp = boot_mem[bpa[19:6]];
            boot_mem[bpa[19:6]] = tmp ^ ({480'b0, mask} << sh);
         end else if (bpa[39:22] == RAM_BASE_4M) begin
            tmp = ram_mem[bpa[21:6]];
            ram_mem[bpa[21:6]] = tmp ^ ({480'b0, mask} << sh);
         end
      end
   endtask

endmodule

// =====================================================================
// dram_l2mem.v - L2 memory-port stub for the FPGA/iverilog port.
//
// The real `dram` block ends in DDR2 pads plus an analog data-capture
// macro; neither exists on FPGA, and in the port build `io_dram*_data_valid`
// has no driver at all, which poisons every L2 fill (dram_dp.v:446).
//
// This replacement keeps the SAME module name and the SAME port list, so
// iop.v needs no edit, drops the whole DDR PHY, and answers the L2 memory
// port (sctag <-> scbuf handshake) from the line model above.  That
// handshake is the natural Wishbone/AXI4 attach point: `dram_l2mem_ch`
// already speaks line transactions, so an AXI4 master only has to replace
// the array behind it.
// =====================================================================
module dram (/*AUTOARG*/
   // Outputs
   dram_io_addr0, dram_io_addr1, dram_io_bank0, dram_io_bank1,
   dram_io_cas0_l, dram_io_cas1_l, dram_io_channel_disabled0,
   dram_io_channel_disabled1, dram_io_cke0, dram_io_cke1,
   dram_io_clk_enable0, dram_io_clk_enable1, dram_io_cs0_l,
   dram_io_cs1_l, dram_io_data0_out, dram_io_data1_out,
   dram_io_drive_data0, dram_io_drive_data1, dram_io_drive_enable0,
   dram_io_drive_enable1, dram_io_pad_clk_inv0, dram_io_pad_clk_inv1,
   dram_io_pad_enable0, dram_io_pad_enable1, dram_io_ptr_clk_inv0,
   dram_io_ptr_clk_inv1, dram_io_ras0_l, dram_io_ras1_l,
   dram_io_write_en0_l, dram_io_write_en1_l, dram_sctag0_data_vld_r0,
   dram_sctag0_rd_ack, dram_sctag0_scb_mecc_err,
   dram_sctag0_scb_secc_err, dram_sctag0_wr_ack,
   dram_sctag1_data_vld_r0, dram_sctag1_rd_ack,
   dram_sctag1_scb_mecc_err, dram_sctag1_scb_secc_err,
   dram_sctag1_wr_ack, ucb_iob_data, ucb_iob_stall, ucb_iob_vld,
   dram_sctag0_chunk_id_r0, dram_sctag0_mecc_err_r2,
   dram_sctag0_rd_req_id_r0, dram_sctag0_secc_err_r2,
   dram_sctag1_chunk_id_r0, dram_sctag1_mecc_err_r2,
   dram_sctag1_rd_req_id_r0, dram_sctag1_secc_err_r2,
   dram_scbuf0_data_r2, dram_scbuf0_ecc_r2, dram_scbuf1_data_r2,
   dram_scbuf1_ecc_r2, dram_local_pt0_opened_bank,
   dram_local_pt1_opened_bank, dram_pt_max_banks_open_valid,
   dram_pt_max_time_valid, dram_pt_ucb_data, dram_clk_tr, dram_so,
   // Inputs
   dram_other_pt_max_banks_open_valid, dram_other_pt_max_time_valid,
   dram_other_pt_ucb_data, dram_other_pt0_opened_bank,
   dram_other_pt1_opened_bank, io_dram0_data_in, io_dram0_data_valid,
   io_dram0_ecc_in, io_dram1_data_in, io_dram1_data_valid,
   io_dram1_ecc_in, iob_ucb_data, iob_ucb_stall, iob_ucb_vld,
   scbuf0_dram_data_mecc_r5, scbuf0_dram_data_vld_r5,
   scbuf0_dram_wr_data_r5, scbuf1_dram_data_mecc_r5,
   scbuf1_dram_data_vld_r5, scbuf1_dram_wr_data_r5, sctag0_dram_addr,
   sctag0_dram_rd_dummy_req, sctag0_dram_rd_req,
   sctag0_dram_rd_req_id, sctag0_dram_wr_req, sctag1_dram_addr,
   sctag1_dram_rd_dummy_req, sctag1_dram_rd_req,
   sctag1_dram_rd_req_id, sctag1_dram_wr_req, clspine_dram_rx_sync,
   clspine_dram_tx_sync, clspine_jbus_rx_sync, clspine_jbus_tx_sync,
   dram_gdbginit_l, clk_dram_jbus_cken, clk_dram_dram_cken,
   clk_dram_cmp_cken, clspine_dram_selfrsh, global_shift_enable,
   dram_si, jbus_gclk, dram_gclk, cmp_gclk, dram_adbginit_l,
   dram_arst_l, jbus_grst_l, dram_grst_l, cmp_grst_l,
   ctu_tst_scanmode, ctu_tst_pre_grst_l, ctu_tst_scan_disable,
   ctu_tst_macrotest, ctu_tst_short_chain
   );

//////////////////////////////
// OUTPUTS
//////////////////////////////
/*UTOOUTPUT*/
// Beginning of automatic outputs (from unused autoinst outputs)
output [14:0]		dram_io_addr0;		// From dramctl0 of dramctl.v
output [14:0]		dram_io_addr1;		// From dramctl1 of dramctl.v
output [2:0]		dram_io_bank0;		// From dramctl0 of dramctl.v
output [2:0]		dram_io_bank1;		// From dramctl1 of dramctl.v
output			dram_io_cas0_l;		// From dramctl0 of dramctl.v
output			dram_io_cas1_l;		// From dramctl1 of dramctl.v
output			dram_io_channel_disabled0;// From dramctl0 of dramctl.v
output			dram_io_channel_disabled1;// From dramctl1 of dramctl.v
output			dram_io_cke0;		// From dramctl0 of dramctl.v
output			dram_io_cke1;		// From dramctl1 of dramctl.v
output			dram_io_clk_enable0;	// From dramctl0 of dramctl.v
output			dram_io_clk_enable1;	// From dramctl1 of dramctl.v
output [3:0]		dram_io_cs0_l;		// From dramctl0 of dramctl.v
output [3:0]		dram_io_cs1_l;		// From dramctl1 of dramctl.v
output [287:0]		dram_io_data0_out;	// From dramctl0 of dramctl.v
output [287:0]		dram_io_data1_out;	// From dramctl1 of dramctl.v
output			dram_io_drive_data0;	// From dramctl0 of dramctl.v
output			dram_io_drive_data1;	// From dramctl1 of dramctl.v
output			dram_io_drive_enable0;	// From dramctl0 of dramctl.v
output			dram_io_drive_enable1;	// From dramctl1 of dramctl.v
output 			dram_io_pad_clk_inv0;	// From dramctl0 of dramctl.v
output 			dram_io_pad_clk_inv1;	// From dramctl1 of dramctl.v
output			dram_io_pad_enable0;	// From dramctl0 of dramctl.v
output			dram_io_pad_enable1;	// From dramctl1 of dramctl.v
output [4:0]		dram_io_ptr_clk_inv0;	// From dramctl0 of dramctl.v
output [4:0]		dram_io_ptr_clk_inv1;	// From dramctl1 of dramctl.v
output			dram_io_ras0_l;		// From dramctl0 of dramctl.v
output			dram_io_ras1_l;		// From dramctl1 of dramctl.v
output			dram_io_write_en0_l;	// From dramctl0 of dramctl.v
output			dram_io_write_en1_l;	// From dramctl1 of dramctl.v
output			dram_sctag0_data_vld_r0;// From dramctl0 of dramctl.v
output			dram_sctag0_rd_ack;	// From dramctl0 of dramctl.v
output			dram_sctag0_scb_mecc_err;// From dramctl0 of dramctl.v
output			dram_sctag0_scb_secc_err;// From dramctl0 of dramctl.v
output			dram_sctag0_wr_ack;	// From dramctl0 of dramctl.v
output			dram_sctag1_data_vld_r0;// From dramctl1 of dramctl.v
output			dram_sctag1_rd_ack;	// From dramctl1 of dramctl.v
output			dram_sctag1_scb_mecc_err;// From dramctl1 of dramctl.v
output			dram_sctag1_scb_secc_err;// From dramctl1 of dramctl.v
output			dram_sctag1_wr_ack;	// From dramctl1 of dramctl.v
output [3:0]		ucb_iob_data;		// From dram_ucb of dram_ucb.v
output			ucb_iob_stall;		// From dram_ucb of dram_ucb.v
output			ucb_iob_vld;		// From dram_ucb of dram_ucb.v
output [1:0]		dram_sctag0_chunk_id_r0;// From dramctl0 of dramctl.v
output			dram_sctag0_mecc_err_r2;// From dramctl0 of dramctl.v
output [2:0]		dram_sctag0_rd_req_id_r0;// From dramctl0 of dramctl.v
output			dram_sctag0_secc_err_r2;// From dramctl0 of dramctl.v
output [1:0]		dram_sctag1_chunk_id_r0;// From dramctl1 of dramctl.v
output			dram_sctag1_mecc_err_r2;// From dramctl1 of dramctl.v
output [2:0]		dram_sctag1_rd_req_id_r0;// From dramctl1 of dramctl.v
output			dram_sctag1_secc_err_r2;// From dramctl1 of dramctl.v
output [127:0]		dram_scbuf0_data_r2;	// From dramctl0 of dramctl.v
output [27:0]		dram_scbuf0_ecc_r2;	// From dramctl0 of dramctl.v
output [127:0]		dram_scbuf1_data_r2;	// From dramctl1 of dramctl.v
output [27:0]		dram_scbuf1_ecc_r2;	// From dramctl1 of dramctl.v
output			dram_local_pt0_opened_bank;// From dramctl0 of dramctl.v
output			dram_local_pt1_opened_bank;// From dramctl1 of dramctl.v
output          	dram_pt_max_banks_open_valid;
output          	dram_pt_max_time_valid;
output [16:0]   	dram_pt_ucb_data;

// End of automatics

//////////////////////////////
// INPUTS
//////////////////////////////
/*UTOINPUT*/
// Beginning of automatic inputs (from unused autoinst inputs)
input          		dram_other_pt_max_banks_open_valid;
input          		dram_other_pt_max_time_valid;
input [16:0]   		dram_other_pt_ucb_data;
input			dram_other_pt0_opened_bank;// To dram_common_ctl of dram_common_ctl.v
input			dram_other_pt1_opened_bank;// To dram_common_ctl of dram_common_ctl.v
input [255:0]		io_dram0_data_in;	// To dramctl0 of dramctl.v
input			io_dram0_data_valid;	// To dramctl0 of dramctl.v
input [31:0]		io_dram0_ecc_in;	// To dramctl0 of dramctl.v
input [255:0]		io_dram1_data_in;	// To dramctl1 of dramctl.v
input			io_dram1_data_valid;	// To dramctl1 of dramctl.v
input [31:0]		io_dram1_ecc_in;	// To dramctl1 of dramctl.v
input [3:0]		iob_ucb_data;		// To dram_ucb of dram_ucb.v
input			iob_ucb_stall;		// To dram_ucb of dram_ucb.v
input			iob_ucb_vld;		// To dram_ucb of dram_ucb.v
input			scbuf0_dram_data_mecc_r5;// To dramctl0 of dramctl.v
input			scbuf0_dram_data_vld_r5;// To dramctl0 of dramctl.v
input [63:0]		scbuf0_dram_wr_data_r5;	// To dramctl0 of dramctl.v
input			scbuf1_dram_data_mecc_r5;// To dramctl1 of dramctl.v
input			scbuf1_dram_data_vld_r5;// To dramctl1 of dramctl.v
input [63:0]		scbuf1_dram_wr_data_r5;	// To dramctl1 of dramctl.v
input [39:5]		sctag0_dram_addr;	// To dramctl0 of dramctl.v
input			sctag0_dram_rd_dummy_req;// To dramctl0 of dramctl.v
input			sctag0_dram_rd_req;	// To dramctl0 of dramctl.v
input [2:0]		sctag0_dram_rd_req_id;	// To dramctl0 of dramctl.v
input			sctag0_dram_wr_req;	// To dramctl0 of dramctl.v
input [39:5]		sctag1_dram_addr;	// To dramctl1 of dramctl.v
input			sctag1_dram_rd_dummy_req;// To dramctl1 of dramctl.v
input			sctag1_dram_rd_req;	// To dramctl1 of dramctl.v
input [2:0]		sctag1_dram_rd_req_id;	// To dramctl1 of dramctl.v
input			sctag1_dram_wr_req;	// To dramctl1 of dramctl.v
// End of automatics

//////////////////////////////
//ddr test/clk signals
//////////////////////////////
input			clspine_dram_rx_sync;	// To dramctl0 of dramctl.v, ...
input			clspine_dram_tx_sync;	// To dramctl0 of dramctl.v, ...
input			clspine_jbus_rx_sync;	// To dramctl0 of dramctl.v, ...
input			clspine_jbus_tx_sync;	// To dramctl0 of dramctl.v, ...
input			dram_gdbginit_l;	// Debug init for repeatability @jubs freq
input           	clk_dram_jbus_cken;     // jbus clock enable
input           	clk_dram_dram_cken; 	// ddr clock enable
input           	clk_dram_cmp_cken;      // cmp clock enable
input           	clspine_dram_selfrsh;   // signal from clk to put in self refresh @jbus freq
input           	global_shift_enable;    // scan shift enable signal
output          	dram_clk_tr;             // debug trigger @ jbus freq

input			dram_si;
output			dram_so;

input           	jbus_gclk;              // jbus clock
input           	dram_gclk;              // ddr clock
input           	cmp_gclk;               // cmp clock

input			dram_adbginit_l;	// active low async reset of dbginit_l
input			dram_arst_l;		// active low async reset of rst_l
input           	jbus_grst_l;            // active low reset signal
input           	dram_grst_l;            // active low reset signal
input           	cmp_grst_l;             // active low reset signal

input			ctu_tst_scanmode;
input			ctu_tst_pre_grst_l;
input			ctu_tst_scan_disable;
input			ctu_tst_macrotest;
input			ctu_tst_short_chain;

   // ---- DDR-PHY-side ports: tied off ----
   assign dram_io_addr0                = 15'b0;
   assign dram_io_addr1                = 15'b0;
   assign dram_io_bank0                = 3'b0;
   assign dram_io_bank1                = 3'b0;
   assign dram_io_cas0_l               = 1'b1;
   assign dram_io_cas1_l               = 1'b1;
   assign dram_io_channel_disabled0    = 1'b0;
   assign dram_io_channel_disabled1    = 1'b0;
   assign dram_io_cke0 = 1'b1;
   assign dram_io_cke1 = 1'b1;
   assign dram_io_clk_enable0 = 1'b1;
   assign dram_io_clk_enable1 = 1'b1;
   assign dram_io_cs0_l                = 4'hF;
   assign dram_io_cs1_l                = 4'hF;
   assign dram_io_data0_out            = 288'b0;
   assign dram_io_data1_out            = 288'b0;
   assign dram_io_drive_data0          = 1'b0;
   assign dram_io_drive_data1          = 1'b0;
   assign dram_io_drive_enable0        = 1'b0;
   assign dram_io_drive_enable1        = 1'b0;
   assign dram_io_pad_clk_inv0         = 1'b0;
   assign dram_io_pad_clk_inv1         = 1'b0;
   assign dram_io_pad_enable0 = 1'b1;
   assign dram_io_pad_enable1 = 1'b1;
   assign dram_io_ptr_clk_inv0         = 5'b0;
   assign dram_io_ptr_clk_inv1         = 5'b0;
   assign dram_io_ras0_l               = 1'b1;
   assign dram_io_ras1_l               = 1'b1;
   assign dram_io_write_en0_l          = 1'b1;
   assign dram_io_write_en1_l          = 1'b1;
   assign ucb_iob_data                 = 4'b0;
   assign ucb_iob_stall                = 1'b0;
   assign ucb_iob_vld                  = 1'b0;
   assign dram_local_pt0_opened_bank   = 1'b0;
   assign dram_local_pt1_opened_bank   = 1'b0;
   assign dram_pt_max_banks_open_valid = 1'b0;
   assign dram_pt_max_time_valid       = 1'b0;
   assign dram_pt_ucb_data             = 17'b0;
   assign dram_clk_tr                  = 1'b0;
   assign dram_so                      = 1'b0;

   // R14: the line model implements no DRAM scrub engine, so these four
   // legacy dramctl scrub-status outputs must read as "no scrub error".
   // Left undriven they float Z -> X in the sctag fb_uerr_pend /
   // fb_cerr_pend flops at reset release, and the first EE-gated victim
   // fill turns the stale X into a spurious UE bit on the CPX error
   // field (fbctl_dis_uerr_c3 -> uerr_ack -> rtn_err_field_c8[1]),
   // which the core's unqualified ce_rep_i2/ue_rep_i2 logic then
   // propagates into the trap ttype/PC selection and wedges the chip.
   // (oracle probe chain probe_x/probe_pend: fup=x/fcp=x from
   // dsm=z/dss=z at t=4561500; verified fix reaches the CE trap at
   // tt 0x63 with zero L2_DATA_ERR.)
   assign dram_sctag0_scb_mecc_err     = 1'b0;
   assign dram_sctag0_scb_secc_err     = 1'b0;
   assign dram_sctag1_scb_mecc_err     = 1'b0;
   assign dram_sctag1_scb_secc_err     = 1'b0;

   wire l2mem_ch0_addr_err, l2mem_ch0_proto_err;
   wire l2mem_ch1_addr_err, l2mem_ch1_proto_err;

   dram_l2mem_ch l2mem_ch0 (
      .clk              (cmp_gclk),
      .rst_l            (cmp_grst_l),
      .pa               (sctag0_dram_addr[39:5]),
      .rd_req           (sctag0_dram_rd_req),
      .rd_req_id        (sctag0_dram_rd_req_id[2:0]),
      .rd_dummy_req     (sctag0_dram_rd_dummy_req),
      .wr_req           (sctag0_dram_wr_req),
      .wr_data_vld      (scbuf0_dram_data_vld_r5),
      .wr_data          (scbuf0_dram_wr_data_r5[63:0]),
      .rd_ack           (dram_sctag0_rd_ack),
      .wr_ack           (dram_sctag0_wr_ack),
      .data_vld_r0      (dram_sctag0_data_vld_r0),
      .chunk_id_r0      (dram_sctag0_chunk_id_r0[1:0]),
      .rd_req_id_r0     (dram_sctag0_rd_req_id_r0[2:0]),
      .data_r2          (dram_scbuf0_data_r2[127:0]),
      .ecc_r2           (dram_scbuf0_ecc_r2[27:0]),
      .mecc_err_r2      (dram_sctag0_mecc_err_r2),
      .secc_err_r2      (dram_sctag0_secc_err_r2),
      .addr_err         (l2mem_ch0_addr_err),
      .proto_err        (l2mem_ch0_proto_err)
   );

   dram_l2mem_ch l2mem_ch1 (
      .clk              (cmp_gclk),
      .rst_l            (cmp_grst_l),
      .pa               (sctag1_dram_addr[39:5]),
      .rd_req           (sctag1_dram_rd_req),
      .rd_req_id        (sctag1_dram_rd_req_id[2:0]),
      .rd_dummy_req     (sctag1_dram_rd_dummy_req),
      .wr_req           (sctag1_dram_wr_req),
      .wr_data_vld      (scbuf1_dram_data_vld_r5),
      .wr_data          (scbuf1_dram_wr_data_r5[63:0]),
      .rd_ack           (dram_sctag1_rd_ack),
      .wr_ack           (dram_sctag1_wr_ack),
      .data_vld_r0      (dram_sctag1_data_vld_r0),
      .chunk_id_r0      (dram_sctag1_chunk_id_r0[1:0]),
      .rd_req_id_r0     (dram_sctag1_rd_req_id_r0[2:0]),
      .data_r2          (dram_scbuf1_data_r2[127:0]),
      .ecc_r2           (dram_scbuf1_ecc_r2[27:0]),
      .mecc_err_r2      (dram_sctag1_mecc_err_r2),
      .secc_err_r2      (dram_sctag1_secc_err_r2),
      .addr_err         (l2mem_ch1_addr_err),
      .proto_err        (l2mem_ch1_proto_err)
   );
endmodule
`endif
`endif
