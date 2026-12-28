// ---------------------------------------------------------------------
// t1_axi_line_master.v - per-channel AXI4 master for 64B line
// transactions (TODO 7.1).  One instance per L2 bank channel.
//
// Line-transaction interface toward t1_l2mem_axi_ch:
//
//   read:  rd_req pulse + rd_pa[39:6] + rd_id[2:0]; rd_accept high means
//          the request is captured in the same cycle and WILL complete
//          exactly once.  Return data streams back per beat:
//          rd_beat_vld + rd_beat_id + data/ecc/err; rd_beat_last marks
//          the 4th beat of its line.  AXI ID = {1'b0, FBID}: up to 8
//          reads outstanding, beats of different lines may interleave on
//          R, and the adapter sorts by id.  Backpressure is by withholding
//          rd_accept when the outstanding-request FIFO is full.
//
//   write: wr_req pulse + wr_pa + full line data/ecc; wr_accept when the
//          master is write-idle (single write in flight).  wr_done pulses
//          at BRESP OKAY; wr_done_err is now never asserted (kept in the
//          port list for interface stability - a failing write is
//          retried and, if retries exhaust, becomes wr_fatal).  The adapter
//          owns data retention until wr_done.
//
//   write error disposal: bounded retry then fatal escalation.  On a
//   non-OKAY BRESP the master RE-ISSUES the write (WAW -> WDATA -> WB)
//   from the retained wline/wecc/wpa registers, up to RETRY_BOUND times
//   (default 4).  wr_retry_event pulses one cycle per retry attempt;
//   wr_done/wr_done_err do not pulse for retried attempts.  If every
//   retry fails the master enters WFATAL: a permanent wedge where
//   awvalid/wvalid never assert again, rd_accept never asserts again
//   (the memory image is inconsistent, so continuing is worse), and
//   wr_done never pulses.  The level output wr_fatal asserts and stays
//   high until reset.
//
//   Safety of re-issue: full-line writes in this closed system are
//   idempotent.  There is a sole master per channel and RAW/WAR ordering
//   is enforced at the adapter, so no other agent can touch the line
//   between the original issue and BRESP.  Re-writing the identical full
//   line is therefore safe even if the slave partially applied the
//   original attempt.  Errors in FPGA memory controllers/interconnect
//   are typically permanent, so the fatal path is the architecturally
//   important one; transient tolerance is nearly free because wline/
//   wecc/wpa retention already exists for the adapter's benefit.
//
// AXI4 v1 geometry: 128-bit data, 4-beat INCR per 64B line, AxSIZE=4
// (16 bytes/beat), AxLEN=3, AxBURST=INCR.  WUSER/RUSER[27:0] carry the
// stored-ECC sideband (oracle decision 1a): nonstandard but synthesizable
// and the only transport preserving validated RAS injection semantics.
//
// Byte-lane layout: T1 lines are big-endian canonical: bit [511] is byte
// A+0 bit 7.  AXI beat k (bytes A+16k..A+16k+15) carries line bits
// [511-128k -: 128] with byte A+16k+0 in beat bits [127:120].  ECC chunk
// packing follows dram_l2mem line_ecc: {chunk0,chunk1,chunk2,chunk3}
// MSB-first in [111:0].  WSTRB is all-ones (full-line writes only).
// ---------------------------------------------------------------------

`ifndef ECC_STORED_SIDEBAND
 `define ECC_STORED_SIDEBAND 0
 `define ECC_CONTROLLER      1
 `define ECC_NONE            2
`endif

module t1_axi_line_master #(
   parameter RETRY_BOUND = 4,
   parameter integer ECC_POLICY = `ECC_STORED_SIDEBAND
) (
   input              clk,
   input              rst_l,

   // line-transaction read interface
   input              rd_req,
   input  [33:0]      rd_pa,        // PA[39:6]
   input  [2:0]       rd_id,
   output             rd_accept,
   output reg         rd_beat_vld,
   output reg [2:0]   rd_beat_id,
   output reg [127:0] rd_beat_data,
   output reg [27:0]  rd_beat_ecc,
   output reg         rd_beat_err,
   output reg         rd_beat_last,

   // line-transaction write interface
   input              wr_req,
   input  [33:0]      wr_pa,        // PA[39:6]
   input  [511:0]     wr_data,
   input  [111:0]     wr_ecc,
   output             wr_accept,
   output reg         wr_done,
   output reg         wr_done_err,
   output reg         wr_fatal,       // sticky level: retries exhausted
   output reg         wr_retry_event, // one-cycle pulse per retry attempt

   // AXI4 write address
   output reg [3:0]   awid,
   output reg [39:0]  awaddr,
   output reg [7:0]   awlen,
   output reg [2:0]   awsize,
   output reg [1:0]   awburst,
   output reg         awvalid,
   input              awready,
   // AXI4 write data
   output reg [127:0] wdata,
   output reg [15:0]  wstrb,
   output reg [27:0]  wuser,
   output reg         wlast,
   output reg         wvalid,
   input              wready,
   // AXI4 write response
   input      [3:0]   bid,
   input      [1:0]   bresp,
   input              bvalid,
   output reg         bready,
   // AXI4 read address
   output reg [3:0]   arid,
   output reg [39:0]  araddr,
   output reg [7:0]   arlen,
   output reg [2:0]   arsize,
   output reg [1:0]   arburst,
   output reg         arvalid,
   input              arready,
   // AXI4 read data
   input      [3:0]   rid,
   input      [127:0] rdata,
   input      [27:0]  ruser,
   input      [1:0]   rresp,
   input              rlast,
   input              rvalid,
   output reg         rready
);

   // ================================================================
   // read side: FIFO of accepted requests, ARs issued in FIFO order,
   // R beats streamed straight through tagged by rid[2:0].
   // ================================================================
   localparam RDQ = 8;                 // one per FBID
   reg [33:0] rdq_pa [0:RDQ-1];
   reg [2:0]  rdq_id [0:RDQ-1];
   reg [2:0]  rdq_wr, rdq_rd;
   reg [3:0]  rdq_cnt;

   wire rdq_full  = (rdq_cnt == RDQ[3:0]);
   wire rdq_empty = (rdq_cnt == 4'd0);
   // WFATAL wedges the read side too: the memory image is inconsistent.
   assign rd_accept = rd_req & ~rdq_full & ~wr_fatal;

   // AR engine: when idle and the FIFO is non-empty, present the head;
   // pop on handshake.  arvalid drops exactly one cycle after handshake
   // before the next present - bubble cost is irrelevant at v1.
   wire ar_fire = arvalid & arready;

   wire push = rd_accept;
   wire pop  = ar_fire;

   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         rdq_wr  <= 3'd0;
         rdq_rd  <= 3'd0;
         rdq_cnt <= 4'd0;
      end else begin
         if (push) begin
            rdq_pa[rdq_wr] <= rd_pa;
            rdq_id[rdq_wr] <= rd_id;
            rdq_wr <= rdq_wr + 3'd1;
         end
         if (pop)
            rdq_rd <= rdq_rd + 3'd1;
         case ({push, pop})
           2'b10:   rdq_cnt <= rdq_cnt + 4'd1;
           2'b01:   rdq_cnt <= rdq_cnt - 4'd1;
           default: rdq_cnt <= rdq_cnt;
         endcase
      end
   end

   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         arvalid <= 1'b0;
         arid    <= 4'd0;
         araddr  <= 40'd0;
         arlen   <= 8'd0;
         arsize  <= 3'd0;
         arburst <= 2'd0;
         rready  <= 1'b1;
      end else begin
         if (!arvalid && !rdq_empty) begin
            arvalid <= 1'b1;
            arid    <= {1'b0, rdq_id[rdq_rd]};
            araddr  <= {rdq_pa[rdq_rd], 6'b000000};
            arlen   <= 8'd3;
            arsize  <= 3'd4;
            arburst <= 2'b01;
         end else if (ar_fire) begin
            arvalid <= 1'b0;
         end
      end
   end

   // R stream-through.  rready is tied high: the channel adapter has a
   // full-line buffer per FBID and can always accept.  Interleaving
   // across ids is safe; beats of one line are contiguous per AXI.
   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         rd_beat_vld  <= 1'b0;
         rd_beat_id   <= 3'd0;
         rd_beat_data <= 128'd0;
         rd_beat_ecc  <= 28'd0;
         rd_beat_err  <= 1'b0;
         rd_beat_last <= 1'b0;
      end else begin
         rd_beat_vld  <= rvalid & rready;
         rd_beat_id   <= rid[2:0];
         rd_beat_data <= rdata;
         rd_beat_ecc  <= ruser;
         rd_beat_err  <= (rresp != 2'b00);
         rd_beat_last <= rvalid & rready & rlast;
      end
   end

   // ================================================================
   // write side: one line in flight, explicit FSM.
   //   WIDLE: capture at wr_accept (data+pa+ecc snapshotted)
   //   WAW:   present AW until handshake
   //   WDATA: present beats 0..3, advance per handshake
   //   WB:    drain - wait for B; OKAY -> wr_done/WIDLE, non-OKAY ->
   //          re-issue from retained wline/wecc/wpa while retries
   //          remain, else WFATAL
   //   WFATAL: permanent wedge (sticky wr_fatal high, all AXI quiesced)
   // The FSM guarantees wvalid drops after the final beat handshake:
   // the pre-FSM version re-presented the last beat forever, poisoning
   // every write after the first.
   // ================================================================
   localparam WIDLE  = 3'd0;
   localparam WAW    = 3'd1;
   localparam WDATA  = 3'd2;
   localparam WB     = 3'd3;
   localparam WFATAL = 3'd4;

   reg [2:0]   wfsm;
   reg [511:0] wline;
   reg [111:0] wecc;
   reg [33:0]  wpa;
   reg [1:0]   wbeat;
   reg [7:0]   wretry;      // failed attempts so far for this write

   assign wr_accept = wr_req & (wfsm == WIDLE);

   wire w_fire = wvalid & wready;

   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         wfsm     <= WIDLE;
         wline    <= 512'd0;
         wecc     <= 112'd0;
         wpa      <= 34'd0;
         wbeat    <= 2'd0;
         wretry   <= 8'd0;
         awvalid  <= 1'b0;
         awid     <= 4'd0;
         awaddr   <= 40'd0;
         awlen    <= 8'd0;
         awsize   <= 3'd0;
         awburst  <= 2'd0;
         wvalid   <= 1'b0;
         wdata    <= 128'd0;
         wstrb    <= 16'd0;
         wuser    <= 28'd0;
         wlast    <= 1'b0;
         bready   <= 1'b1;
         wr_done  <= 1'b0;
         wr_done_err <= 1'b0;
         wr_fatal     <= 1'b0;
         wr_retry_event <= 1'b0;
      end else begin
         wr_done        <= 1'b0;
         wr_retry_event <= 1'b0;

         case (wfsm)
           WIDLE: begin
              if (wr_req) begin
                 wline  <= wr_data;
                 wecc   <= wr_ecc;
                 wpa    <= wr_pa;
                 wbeat  <= 2'd0;
                 wretry <= 8'd0;
                 wfsm   <= WAW;
              end
           end

           WAW: begin
              if (!awvalid) begin
                 awvalid <= 1'b1;
                 awid    <= 4'h0;
                 awaddr  <= {wpa, 6'b000000};
                 awlen   <= 8'd3;
                 awsize  <= 3'd4;
                 awburst <= 2'b01;
              end else if (awready) begin
                 awvalid <= 1'b0;
                 wfsm    <= WDATA;
              end
           end

           WDATA: begin
              if (!wvalid) begin
                 wvalid <= 1'b1;
                 wstrb  <= 16'hffff;
                 case (wbeat)
                   2'd0:    begin wdata <= wline[511:384];
                                  wuser <= (ECC_POLICY == `ECC_STORED_SIDEBAND) ? wecc[111:84] : 28'd0; end
                   2'd1:    begin wdata <= wline[383:256];
                                  wuser <= (ECC_POLICY == `ECC_STORED_SIDEBAND) ? wecc[83:56] : 28'd0; end
                   2'd2:    begin wdata <= wline[255:128];
                                  wuser <= (ECC_POLICY == `ECC_STORED_SIDEBAND) ? wecc[55:28] : 28'd0; end
                   default: begin wdata <= wline[127:0];
                                  wuser <= (ECC_POLICY == `ECC_STORED_SIDEBAND) ? wecc[27:0] : 28'd0; end
                 endcase
                 wlast <= (wbeat == 2'd3);
              end else if (w_fire) begin
                 if (wbeat == 2'd3) begin
                    wvalid <= 1'b0;
                    wlast  <= 1'b0;
                    wfsm   <= WB;
                 end else begin
                    wbeat  <= wbeat + 2'd1;
                    wvalid <= 1'b0;   // re-present next cycle; bubble is fine at v1
                    wlast  <= 1'b0;
                 end
              end
           end

           WB: begin
              if (bvalid && bready) begin
                 if (bresp == 2'b00) begin
                    wr_done     <= 1'b1;
                    wr_done_err <= 1'b0;
                    wfsm        <= WIDLE;
                 end else if (wretry < RETRY_BOUND) begin
                    // re-issue identical full line from retained registers
                    wretry         <= wretry + 8'd1;
                    wbeat          <= 2'd0;
                    wvalid         <= 1'b0;
                    wlast          <= 1'b0;
                    awvalid        <= 1'b0;
                    wr_retry_event <= 1'b1;
                    wfsm           <= WAW;
                 end else begin
                    // retries exhausted: permanent wedge, sticky fatal
                    wvalid  <= 1'b0;
                    wlast   <= 1'b0;
                    awvalid <= 1'b0;
                    wr_fatal <= 1'b1;
                    wfsm      <= WFATAL;
                 end
              end
           end

           default: begin  // WFATAL: permanent wedge, no AXI activity
              awvalid <= 1'b0;
              wvalid  <= 1'b0;
              wlast   <= 1'b0;
           end
         endcase
      end
   end

endmodule
