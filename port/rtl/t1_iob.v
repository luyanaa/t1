// =====================================================================
// port/rtl/t1_iob.v - pre-FPGA SoC PCX/CPX I/O bridge (synthesizable).
//
// Serves the single `sparc` core at the PCX/CPX seam with a standalone
// Boot ROM, a UART, a free-running timer, the thread-status MMIO sink,
// and a cacheable-DRAM path into channel 0 of t1_axi_mem (the exported
// AXI4 boundary).  It follows the tb_diag PCX/CPX responder contract:
//
//   * request acceptance: round-33 credit-controlled transport.  Each
//     of the 5 PCX destinations has a two-credit window mirroring the
//     core's lsu_pcx_qmon; a request is accepted only with credit and
//     is captured exactly once on its PA cycle via the registered
//     capture enable (no payload comparison).  Captured requests wait
//     in a 16-entry hold buffer; an entry is moved into the 16-entry
//     dispatch request FIFO and its grant pulse emitted only when a
//     dispatch slot is free, so no granted request can be dropped.
//     Atomic requests reserve two credits and capture/queue/grant a
//     back-to-back packet pair.  A captured packet with PCX_VLD=0 is a
//     core-killed speculative probe: it returns its grant/credit in
//     order but is not enqueued into the dispatch FIFO and emits no CPX
//     response (hold-buffer drop marker RQ_DROPPED=5'b11111 in h_rq,
//     leaving h_atom/h_atom_first intact for atomic pair waiting).
//   * reset injection: one CPX INT_RET reset packet for thread 0 after
//     the functional reset releases (not presented while the FSM is
//     busy; hardware reset packet is retired when driven).
//   * PCX types: IMISS, LOAD, STORE, STQ (two 8B halves keyed by PCX P),
//     CAS1/CAS2 pair and SWAP/LDSTUB.  IMISS returns two RET_IFILL
//     16B halves (low/gap/high/gap); LOAD returns one full 16B
//     RET_LOAD line; STORE writes its target and returns RET_STACK.
//     CAS1/CAS2 and SWAP/LDSTUB perform a real DRAM line read,
//     compare/merge and conditional write, then return an atomic
//     LOAD_RET (CPX[129], old line) and atomic ST_ACK (CPX[129]);
//     CAS suppresses the write on compare mismatch.  STQ_RQ with
//     P=10/P=01 writes the two 8B halves at the 16B-aligned base/+8
//     (each half still gets its own ST_ACK echoing P).
//   * ROM/peripheral region (PA[39]=1) keeps the tb_diag latencies
//     (IMISS delay 8 -> ILOW/IGAP0/IHIGH/IGAP1; LOAD delay 6 ->
//     LDRDY; STORE delay 6 -> SACK).  Words are read through the
//     synthesized 64 KiB boot ROM at PA 0xfff0000000..0xfff000ffff,
//     UART at 0xfff0021000, timer at 0xfff0022000.  Anything else in
//     PA[39]=1 reads zero and ignores writes (still acked as a store).
//   * status sink: a valid (PCX_VLD=1) STORE/STQ whose aligned-8 word
//     address is 0xfff0020000 is captured on the PCX fire cycle into the
//     exported status_we/status_word/status_tid monitor, independent of
//     the responder FSM, and also receives a normal RET_STACK.
//   * DRAM region (PA[39]=0) uses channel 0 of t1_axi_mem through its
//     sctag/scbuf ports:
//       - read: single outstanding read (FBID 0), rd_req pulse, wait
//         rd_ack, capture 4 fill beats via the 3-cycle data_vld_r0 ->
//         data_r2 pipeline, assemble the 512-bit 64B line by chunk_id.
//       - IMISS returns chunk 2*PA[5] (low) and 2*PA[5]+1 (high).
//       - LOAD returns chunk PA[5:4] (the 16B line containing PA).
//       - STORE/STQ performs RMW: read line, merge the big-endian PCX
//         store bytes (lane indexed by byte offset within the aligned 8B
//         dword) into the 64B line, wr_req pulse, wait wr_ack, send
//         8x64b beats (beat0 = line[511:448] ... beat7 = line[63:0]),
//         then delay 6 -> RET_STACK.  Same-line RAW ordering is owned
//         by t1_l2mem_axi_ch, so no write-completion wait is needed
//         here; back-to-back write requests serialize through wr_ack.
//       - ECC error policy: per-transaction mecc/secc is captured with
//         the line; LOAD/IFILL/atomic LOAD_RET carry the 2-bit error
//         field, RMW reads with an uncorrectable error abort before
//         writeback (non-atomic store enters explicit R_FATAL fail-stop;
//         atomic reports LOAD_RET error + atomic ST_ACK so the core can
//         take its architectural trap).  Unmapped RED loads/IMISS return
//         CPX error; unmapped RED stores and unsupported PCX types enter
//         explicit R_FATAL fail-stop.
//   * UART registers (word offsets 0x00 TXDATA W, 0x08 TXSTAT R,
//     0x10 RXDATA R clears rx_valid, 0x18 RXSTAT R); timer registers
//     (0x00 COUNTER R, 0x08 COMPARE RW, 0x10 STATUS R / clear W).
//     Partial writes are translated to big-endian byte-lane enables;
//     aligned stx writes behave like ordinary 64-bit register writes.
//   * Round 37 IRQ / error controller at PA 0xfff0023000: IRQ_STATUS,
//     IRQ_ENABLE, IRQ_SENT, ERR_STATUS, ERR_MASK, ERR_CLEAR, IRQ_TARGET
//     (details at the declaration below).  Timer pending and UART
//     rx_valid are level sources; each assertion delivers one CPX
//     hardware-interrupt packet (INT_RET type 00, target IRQ_TARGET
//     tid (default 0), vectors 16/17/18) when enabled.  Recoverable
//     errors latch in ERR_STATUS and can raise the error interrupt via
//     ERR_MASK; unrecoverable IOB/AXI fatal conditions remain explicit
//     fail-stop (soc_fatal) with no auto-reset.
//   * Round 39 thread control at PA 0xfff0024000: software can queue
//     CPX INT_RET reset (type 01), wake/resume (type 11) and nuke/idle
//     (type 10) packets for threads 0..3.  One packet is emitted per
//     idle responder cycle (priority reset > wake > nuke > interrupt);
//     pending bits clear when delivered and a saturating sent counter
//     plus last-delivered register let firmware observe completion.
// =====================================================================

module t1_iob #(
   parameter integer UART_BIT_CLKS = 8
) (
   input          clk,
   input          rst_l,

   // PCX/CPX seam to t1_cmp
   input  [4:0]   spc_pcx_req_pq,
   input          spc_pcx_atom_pq,
   input  [123:0] spc_pcx_data_pa,
   output [4:0]   pcx_spc_grant_px,
   output         cpx_spc_data_rdy_cx2,
   output [144:0] cpx_spc_data_cx2,

   // sctag/scbuf seam to t1_axi_mem channel 0
   output [39:5]  sctag_dram_addr,
   output         sctag_dram_rd_req,
   output [2:0]   sctag_dram_rd_req_id,
   output         sctag_dram_rd_dummy_req,
   output         sctag_dram_wr_req,
   output         scbuf_dram_data_vld_r5,
   output [63:0]  scbuf_dram_wr_data_r5,
   input          dram_rd_ack,
   input          dram_wr_ack,
   input          dram_data_vld_r0,
   input  [1:0]   dram_chunk_id_r0,
   input  [2:0]   dram_rd_req_id_r0,
   input  [127:0] dram_scbuf_data_r2,
   input  [127:0] dram_scbuf_data_corr_r2,
   input  [27:0]  dram_scbuf_ecc_r2,
   input          dram_mecc_err_r2,
   input          dram_secc_err_r2,

   // read-only TSB hardware-assist status (0xfff0025000 words 0..6)
   input  [223:0] tsb_status,

   // AXI/SoC error status inputs from t1_axi_mem (round 37)
   input          axi_wr_fatal,
   input          axi_wr_retry_event,
   input          axi_addr_err,
   input          axi_proto_err,
   input          axi_wr_err,

   // UART pins
   input          uart_rxd,
   output         uart_txd,

   // exported status monitor (observed by bench / system integrators)
   output reg     status_we,
   output reg [63:0] status_word,
   output reg [1:0] status_tid,

   // sticky DRAM read-side error flag from the adapter
   output         dram_read_err,
   // explicit fail-stop: RMW read uncorrectable, unmapped/unsupported request
   output         fatal
);

   localparam integer MAXQ = 16;

   localparam [4:0] RQ_LOAD  = 5'b00000;
   localparam [4:0] RQ_STORE = 5'b00001;
   localparam [4:0] RQ_CAS1  = 5'b00010;
   localparam [4:0] RQ_CAS2  = 5'b00011;
   localparam [4:0] RQ_SWAP  = 5'b00110;
   localparam [4:0] RQ_STQ   = 5'b00111;
   localparam [4:0] RQ_IMISS = 5'b10000;
   localparam [4:0] RQ_DROPPED = 5'b11111; // hold-buffer marker for PCX_VLD=0

   localparam [3:0] RET_LOAD  = 4'b0000;
   localparam [3:0] RET_IFILL = 4'b0001;
   localparam [3:0] RET_STACK = 4'b0100;
   localparam [3:0] RET_INT   = 4'b0111;

   localparam [39:0] STATUS_PA = 40'hff_f002_0000;
   localparam [39:0] IRQ_PAGE  = 40'hff_f002_3000;
   localparam [5:0]  VEC_TIMER = 6'd16;
   localparam [5:0]  VEC_UART  = 6'd17;
   localparam [5:0]  VEC_ERROR = 6'd18;

   // responder states
   localparam [4:0] R_IDLE    = 5'd0,
                    R_IDLY    = 5'd1,
                    R_ILOW    = 5'd2,
                    R_IGAP0   = 5'd3,
                    R_IHIGH   = 5'd4,
                    R_IGAP1   = 5'd5,
                    R_LDLY    = 5'd6,
                    R_LDRDY   = 5'd7,
                    R_SDLY    = 5'd8,
                    R_SACK    = 5'd9,
                    R_DRD_REQ = 5'd10,
                    R_DRD_ACK = 5'd11,
                    R_DRD_WAIT= 5'd12,
                    R_DWR_REQ = 5'd13,
                    R_DWR_ACK = 5'd14,
                    R_DWR_DATA= 5'd15,
                    R_ATOM_WAIT_CAS2 = 5'd16,
                    R_ATOM_CMP       = 5'd17,
                    R_ATOM_LD        = 5'd18,
                    R_ATOM_GAP       = 5'd19,
                    R_ATOM_ACK       = 5'd20,
                    R_FATAL          = 5'd21;

   localparam [1:0] DO_IMISS = 2'd0,
                    DO_LOAD  = 2'd1,
                    DO_STORE = 2'd2,
                    DO_ATOM  = 2'd3;

   localparam [7:0] BOOT_DELAY = 8'd16;

   // ----------------------------------------------------------------
   // PCX field extraction + grant/atom handshake
   // ----------------------------------------------------------------
   wire [4:0]  pcx_rq   = spc_pcx_data_pa[122:118];
   wire [1:0]  pcx_tid  = spc_pcx_data_pa[113:112];
   wire [1:0]  pcx_pid  = spc_pcx_data_pa[108:107];
   wire [2:0]  pcx_sz   = spc_pcx_data_pa[106:104];
   wire [39:0] pcx_addr = spc_pcx_data_pa[103:64];
   wire [63:0] pcx_data = spc_pcx_data_pa[63:0];
   wire        pcx_data_vld = spc_pcx_data_pa[123];

   // ----------------------------------------------------------------
   // Round-33 PCX transport:
   //   request (PQ) -> per-destination credit check -> capture-enable
   //   (PA cycle, exactly once; atom pair = two captures) -> hold buffer
   //   -> grant + move into the dispatch request FIFO.
   //
   // The core's PCX qmon has two credits per destination and may send a
   // speculative third request.  A request is accepted only when the
   // matching per-destination credit is available; otherwise it is
   // ignored and the core's squash/retry path re-presents it.  Every
   // accepted request is captured exactly once on its PA cycle using the
   // registered capture enable -- there is no payload comparison.  The
   // hold buffer absorbs the core's in-flight requests while the
   // dispatch FIFO is full; grants are emitted only when an entry moves
   // into the dispatch FIFO, so the FIFO can never overflow.  A captured
   // packet with PCX_VLD=0 (core-killed speculative probe) still moves
   // and returns its grant/credit in order, but is not enqueued and
   // produces no CPX response.
   // ----------------------------------------------------------------
   localparam integer MAXH = 16;
   localparam integer LANES = 5;

   reg [4:0] grant_px;
   reg [1:0] outstd [0:LANES-1];  // accepted, not yet granted, per lane
   reg [4:0] credit_ok;
   reg [1:0] outstd_next [0:LANES-1];
   integer cred_i;
   integer next_i;
   integer seq_i;

   // capture pipeline
   reg        cap_en_q;
   reg        cap_more_q;
   reg        cap_atom_q;
   reg        cap_atom_first_q;
   reg [4:0]  cap_lane_q;

   // hold buffer: captured payloads waiting for grant + dispatch FIFO
   reg [4:0]  h_lane       [0:MAXH-1];
   reg        h_atom       [0:MAXH-1];
   reg        h_atom_first [0:MAXH-1];
   reg [4:0]  h_rq   [0:MAXH-1];
   reg [1:0]  h_tid  [0:MAXH-1];
   reg [1:0]  h_pid  [0:MAXH-1];
   reg [2:0]  h_sz   [0:MAXH-1];
   reg [39:0] h_addr [0:MAXH-1];
   reg [63:0] h_data [0:MAXH-1];
   reg [3:0]  h_head;
   reg [4:0]  h_count;

   assign pcx_spc_grant_px = grant_px;

   // ----------------------------------------------------------------
   // Queue storage
   // ----------------------------------------------------------------
   reg [4:0]  q_rq   [0:MAXQ-1];
   reg [1:0]  q_tid  [0:MAXQ-1];
   reg [1:0]  q_pid  [0:MAXQ-1];
   reg [2:0]  q_sz   [0:MAXQ-1];
   reg [39:0] q_addr [0:MAXQ-1];
   reg [63:0] q_data [0:MAXQ-1];
   reg [3:0]  q_head;
   reg [4:0]  q_count;

   reg [7:0]  other_count;   // unsupported request count (diagnostic only)
   reg [7:0]  drop_count;    // transport overflow drops (must stay 0)
   reg [7:0]  spec_count;    // speculative requests deferred to the core

   // ----------------------------------------------------------------
   // DRAM line assembly and transaction state
   // ----------------------------------------------------------------
   reg [511:0] line_buf;
   reg [511:0] line_corr_buf;
   reg [511:0] wr_line;
   reg [2:0]   wr_beat;
   reg [2:0]   cap_cnt;
   reg         dram_err_r;
   reg         rd_mecc, rd_secc; // per-transaction read ECC state
   reg [3:0]   dv1, dv2, dv3;   // valid delay pipe
   reg [1:0]   ck1, ck2, ck3;   // chunk-id delay pipe

   assign dram_read_err = dram_err_r;

   // ----------------------------------------------------------------
   // Response/FSM registers
   // ----------------------------------------------------------------
   reg [4:0]  rsp_state;
   reg [7:0]  rsp_delay;
   reg [39:0] rsp_addr;
   reg [1:0]  rsp_tid;
   reg [1:0]  rsp_pktid;
   reg        rsp_is_dram;
   reg [2:0]  rsp_sz;
   reg [63:0] rsp_data;
   reg [1:0]  dram_op;
   reg [1:0]  rsp_err;
   reg        atom_is_cas;
   reg [63:0] atom_swap;
   reg [2:0]  atom_sz;
   reg        wr_then_atom;
   reg        fatal_r;
   assign fatal = fatal_r | axi_wr_fatal | axi_wr_err;

   // boot reset-packet offer state
   reg [7:0]  boot_dly;
   reg        boot_armed;
   reg        boot_pend;
   reg [1:0]  boot_tid;
   reg        boot_done;

   // ----------------------------------------------------------------
   // Helper functions
   // ----------------------------------------------------------------
   function [3:0] nbytes_of;
      input [2:0] sz;
      begin
         case (sz)
            3'b000:  nbytes_of = 4'd1;
            3'b001:  nbytes_of = 4'd2;
            3'b010:  nbytes_of = 4'd4;
            3'b011:  nbytes_of = 4'd8;
            3'b111:  nbytes_of = 4'd8;  // 16B STQ low half only
            default: nbytes_of = 4'd8;
         endcase
      end
   endfunction

   // Place PCX store bytes into big-endian 8-byte register lanes and
   // build the write byte-enable mask.  Returns {wr_be[7:0], wr_data[63:0]}.
   function [71:0] mmio_be_data;
      input [2:0]  sz;
      input [2:0]  aoff;
      input [63:0] stdata;
      reg [63:0] d;
      reg [7:0]  be;
      reg [3:0]  nb;
      reg [7:0]  b;
      integer    j;
      begin
         nb = nbytes_of(sz);
         d  = 64'b0;
         be = 8'b0;
         for (j = 0; j < 8; j = j + 1) begin
            if ((j >= aoff) && ((j - aoff) < nb)) begin
               // PCX store data lane = byte offset within the aligned 8B
               // word; the STB/atomic data path places the addressed bytes
               // in those lanes (replicated for STB/subword stores).
               b     = (stdata >> (8 * (7 - j))) & 64'hff;
               be[j] = 1'b1;
            end else begin
               b = 8'h00;
            end
            d = {d[55:0], b};
         end
         mmio_be_data = {be, d};
      end
   endfunction

   // Merge PCX store bytes into a 512-bit 64B line.  Line byte k is at
   // line[511-8k -: 8]; PCX store data lane is the byte offset within
   // the aligned 8B word (k[2:0]), matching the real L2 dword_mask merge.
   function [511:0] merge_line;
      input [511:0] line;
      input [5:0]   off;
      input [2:0]   sz;
      input [63:0]  stdata;
      reg [511:0] l;
      reg [7:0]   b;
      reg [3:0]   nb;
      integer     k;
      integer     lane;
      begin
         nb = nbytes_of(sz);
         l  = 512'b0;
         for (k = 0; k < 64; k = k + 1) begin
            if ((k >= off) && ((k - off) < nb)) begin
               lane = k & 7;
               b = (stdata >> (8 * (7 - lane))) & 64'hff;
            end else begin
               b = (line >> (8 * (63 - k))) & 64'hff;
            end
            l = {l[503:0], b};
         end
         merge_line = l;
      end
   endfunction

   // CAS compare: old line bytes at [off, off+nb) vs CAS1 compare data in
   // the matching PCX byte lanes.
   function atom_cmp_ok;
      input [511:0] line;
      input [5:0]   off;
      input [2:0]   sz;
      input [63:0]  cmpdata;
      reg           ok;
      reg [7:0]     lb, cb;
      reg [3:0]     nb;
      integer       k, pos, lane;
      begin
         ok = 1'b1;
         nb = nbytes_of(sz);
         for (k = 0; k < 8; k = k + 1) begin
            if (k < nb) begin
               pos = off + k;
               if (pos < 64) begin
                  lb = (line >> (8 * (63 - pos))) & 64'hff;
               end else begin
                  lb = 8'h00;
               end
               lane = pos & 7;
               cb = (cmpdata >> (8 * (7 - lane))) & 64'hff;
               if (lb != cb)
                  ok = 1'b0;
            end
         end
         atom_cmp_ok = ok;
      end
   endfunction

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

   function [63:0] wr_beat_word;
      input [511:0] l;
      input [2:0]   b;
      begin
         case (b)
            3'd0:    wr_beat_word = l[511:448];
            3'd1:    wr_beat_word = l[447:384];
            3'd2:    wr_beat_word = l[383:320];
            3'd3:    wr_beat_word = l[319:256];
            3'd4:    wr_beat_word = l[255:192];
            3'd5:    wr_beat_word = l[191:128];
            3'd6:    wr_beat_word = l[127:64];
            default: wr_beat_word = l[63:0];
         endcase
      end
   endfunction

   // CPX packet builders.  err = {uncorrectable(bit138), correctable(bit137)};
   // atomic sets CPX[129] (the atomic LOAD_RET/ST_ACK marker) and CPX_NC.
   function [144:0] ifill_pkt;
      input [1:0]   tid;
      input [127:0] data;
      input [1:0]   err;
      begin
         ifill_pkt          = 145'b0;
         ifill_pkt[144]     = 1'b1;
         ifill_pkt[143:140] = RET_IFILL;
         ifill_pkt[138:137] = err;
         ifill_pkt[135:134] = tid;
         ifill_pkt[127:0]   = data;
      end
   endfunction

   function [144:0] load_pkt;
      input [1:0]   tid;
      input [127:0] data;
      input [1:0]   err;
      input         atomic;
      begin
         load_pkt           = 145'b0;
         load_pkt[144]      = 1'b1;
         load_pkt[143:140]  = RET_LOAD;
         load_pkt[138:137]  = err;
         load_pkt[136]      = atomic;
         load_pkt[135:134]  = tid;
         load_pkt[129]      = atomic;
         load_pkt[127:0]    = data;
      end
   endfunction

   function [144:0] stack_pkt;
      input [1:0] tid;
      input [1:0] pktid;
      input [1:0] err;
      input       atomic;
      begin
         stack_pkt           = 145'b0;
         stack_pkt[144]      = 1'b1;
         stack_pkt[143:140]  = RET_STACK;
         stack_pkt[138:137]  = err;
         stack_pkt[136]      = atomic;
         stack_pkt[135:134]  = tid;
         stack_pkt[131:130]  = pktid;
         stack_pkt[129]      = atomic;
         stack_pkt[125]      = 1'b0;   // not squashed
         stack_pkt[124]      = 1'b0;   // IINV
         stack_pkt[123]      = 1'b0;   // DINV
         stack_pkt[120:118]  = 3'b000; // cpuid
      end
   endfunction

   function [144:0] rst_pkt;
      input [1:0] tid;
      begin
         rst_pkt           = 145'b0;
         rst_pkt[144]      = 1'b1;
         rst_pkt[143:140]  = RET_INT;
         rst_pkt[135:134]  = tid;
         rst_pkt[17:16]    = 2'b01;    // reset
         rst_pkt[9:8]      = tid;
      end
   endfunction

   // Hardware interrupt CPX INT_RET packet (type 00 = hw interrupt).
   // Vector [5:0], target {cpuid[2:0],tid[1:0]} in [12:8], type [17:16].
   function [144:0] hwint_pkt;
      input [1:0] tid;
      input [5:0] vec;
      begin
         hwint_pkt           = 145'b0;
         hwint_pkt[144]      = 1'b1;
         hwint_pkt[143:140]  = RET_INT;
         hwint_pkt[135:134]  = tid;
         hwint_pkt[17:16]    = 2'b00;  // hw interrupt
         hwint_pkt[12:10]    = 3'b000; // cpuid 0
         hwint_pkt[9:8]      = tid;
         hwint_pkt[5:0]      = vec;
      end
   endfunction

   // CPX INT_RET thread-control packet (type 01 reset, 10 nuke/idle,
   // 11 wake/resume).  tid goes in both target fields, cpuid 0, vector 0.
   function [144:0] thr_pkt;
      input [1:0] tid;
      input [1:0] typ;
      begin
         thr_pkt           = 145'b0;
         thr_pkt[144]      = 1'b1;
         thr_pkt[143:140]  = RET_INT;
         thr_pkt[135:134]  = tid;
         thr_pkt[17:16]    = typ;
         thr_pkt[12:10]    = 3'b000; // cpuid 0
         thr_pkt[9:8]      = tid;
      end
   endfunction

   // ----------------------------------------------------------------
   // Queue decode and side-effect decode (all combinational)
   // ----------------------------------------------------------------
   wire deq = rst_l && (rsp_state == R_IDLE) && (q_count != 5'd0) && !boot_pend;

   wire [4:0]  dq_rq   = q_rq[q_head];
   wire [1:0]  dq_tid  = q_tid[q_head];
   wire [1:0]  dq_pid  = q_pid[q_head];
   wire [2:0]  dq_sz   = q_sz[q_head];
   wire [39:0] dq_addr = q_addr[q_head];
   wire [63:0] dq_data = q_data[q_head];

   wire dq_store = deq && ((dq_rq == RQ_STORE) || (dq_rq == RQ_STQ));
   wire dq_load  = deq && (dq_rq == RQ_LOAD);
   wire dq_imiss = deq && (dq_rq == RQ_IMISS);
   wire dq_atom  = deq && ((dq_rq == RQ_CAS1) || (dq_rq == RQ_SWAP));
   wire dq_supp  = dq_store || dq_load || dq_imiss || dq_atom;
   wire dq_addr_dram = (dq_addr[39] == 1'b0);
   wire dq_red_mapped = (dq_addr[39:16] == 24'hFFF000) ||
                        (dq_addr[39:12] == 28'hFFF0020) ||
                        (dq_addr[39:12] == 28'hFFF0021) ||
                        (dq_addr[39:12] == 28'hFFF0022) ||
                        (dq_addr[39:12] == 28'hFFF0023) ||
                        (dq_addr[39:12] == 28'hFFF0024) ||
                        (dq_addr[39:12] == 28'hFFF0025);
   // STQ_RQ is a 16B store carried as two 8B PCX packets; PCX P=10 is
   // the first half at the 16B-aligned base, P=01 the second half at +8.
   // P=00 keeps the legacy single 8B store at the given address.
   wire [39:0] dq_addr_stq_eff =
      (dq_pid == 2'b10) ? {dq_addr[39:4], 4'b0} :
      (dq_pid == 2'b01) ? ({dq_addr[39:4], 4'b0} + 40'd8) :
                          dq_addr;
   wire [39:0] dq_addr_eff = (dq_rq == RQ_STQ) ? dq_addr_stq_eff : dq_addr;

   // ----------------------------------------------------------------
   // Transport combinational control
   // ----------------------------------------------------------------
   wire req_atom = spc_pcx_atom_pq;

   always @* begin
      for (cred_i = 0; cred_i < LANES; cred_i = cred_i + 1) begin
         if (req_atom)
            credit_ok[cred_i] = (outstd[cred_i] == 2'd0);
         else
            credit_ok[cred_i] = (outstd[cred_i] < 2'd2);
      end
   end

   // A request is accepted only while the receiver's per-destination
   // credit window has room.  cap_more_q marks the second cycle of an
   // atomic pair, in which no new PCX request may be accepted.
   wire [4:0] accept_lane = (rst_l && !cap_more_q) ?
                            (spc_pcx_req_pq & credit_ok) : 5'b0;
   wire       accept_req  = |accept_lane;

   wire [3:0] h_tail = h_head + h_count[3:0];
   wire [3:0] h_next = h_head + 4'd1;
   wire       head_atom_first = h_atom[h_head] && h_atom_first[h_head];
   wire       atom_pair_ready = (h_count >= 5'd2) && h_atom[h_next] &&
                                !h_atom_first[h_next];
   // Move an entry from the hold buffer into the dispatch FIFO and emit
   // its grant.  An atomic first packet waits for its second packet and
   // two free dispatch slots so the two grants are back-to-back.
   wire move = rst_l && (h_count != 5'd0) && (q_count < MAXQ) &&
               (!head_atom_first ||
                (atom_pair_ready && (q_count <= (MAXQ - 2))));

   always @* begin
      for (next_i = 0; next_i < LANES; next_i = next_i + 1) begin
         outstd_next[next_i] = outstd[next_i];
         if (accept_req && accept_lane[next_i]) begin
            if (req_atom)
               outstd_next[next_i] = outstd_next[next_i] + 2'd2;
            else
               outstd_next[next_i] = outstd_next[next_i] + 2'd1;
         end
         if (move && h_lane[h_head][next_i])
            outstd_next[next_i] = outstd_next[next_i] - 2'd1;
      end
   end

   // Inbound packets with PCX_VLD=0 are killed/squashed speculative probes:
   // still emit their grant/credit return, but do not dispatch or respond.
   // The drop marker is carried in the already-present h_rq field, leaving
   // h_atom/h_atom_first intact so atomic packet pairs still pair correctly.
   wire head_drop = (h_rq[h_head] == RQ_DROPPED);
   wire move_enq = move && !head_drop;
   wire q_push = move_enq;
   wire q_pop_atom = rst_l && (rsp_state == R_ATOM_WAIT_CAS2) &&
                     (q_count != 5'd0) && (q_rq[q_head] == RQ_CAS2);
   wire q_pop  = deq || q_pop_atom;
   wire [3:0] q_tail = q_head + q_count[3:0];
   wire h_pop  = move;
   wire h_push = rst_l && cap_en_q && ((h_count < MAXH) || h_pop);
   wire h_drop = rst_l && cap_en_q && (h_count == MAXH) && !h_pop;

   // Clear the read-capture counter on the edge a DRAM read is launched.
   wire start_dram_read = deq && dq_supp && dq_addr_dram;

   // MMIO store side effects
   wire [71:0] dq_mmio = mmio_be_data(dq_sz, dq_addr[2:0], dq_data);
   wire uart_sel_dq = dq_store &&
                      (dq_addr[39:12] == 28'hFFF0021) &&
                      (dq_addr[11:5] == 7'b0);
   wire timer_sel_dq = dq_store &&
                       (dq_addr[39:12] == 28'hFFF0022) &&
                       (dq_addr[11:5] == 7'b0);

   wire        uart_wr_en   = uart_sel_dq;
   wire [1:0]  uart_wr_addr = dq_addr[4:3];
   wire [63:0] uart_wr_data = dq_mmio[63:0];
   wire [7:0]  uart_wr_be   = dq_mmio[71:64];

   wire        timer_wr_en   = timer_sel_dq;
   wire [1:0]  timer_wr_addr = dq_addr[4:3];
   wire [63:0] timer_wr_data = dq_mmio[63:0];
   wire [7:0]  timer_wr_be   = dq_mmio[71:64];

   // UART read side effect: only an actual LOAD of the RXDATA word clears
   // rx_valid; the packet data is sampled from rxdata before the clock edge.
   wire uart_rd_clr = (rsp_state == R_LDRDY) && !rsp_is_dram &&
                      (rsp_addr[39:12] == 28'hFFF0021) &&
                      (rsp_addr[11:5] == 7'b0) &&
                      (rsp_addr[4:3] == 2'd2);

   // ----------------------------------------------------------------
   // Peripherals
   // ----------------------------------------------------------------
   wire [63:0] uart_txstat;
   wire [63:0] uart_rxdata;
   wire [63:0] uart_rxstat;
   wire        uart_irq;

   t1_uart #(.BIT_CLKS(UART_BIT_CLKS)) u_uart (
      .clk     (clk),
      .rst_l   (rst_l),
      .wr_en   (uart_wr_en),
      .wr_addr (uart_wr_addr),
      .wr_data (uart_wr_data),
      .wr_be   (uart_wr_be),
      .rd_clr  (uart_rd_clr),
      .txstat  (uart_txstat),
      .rxdata  (uart_rxdata),
      .rxstat  (uart_rxstat),
      .rxd     (uart_rxd),
      .txd     (uart_txd),
      .irq     (uart_irq)
   );

   wire [63:0] timer_counter;
   wire [63:0] timer_compare;
   wire [63:0] timer_status;
   wire        timer_irq;

   t1_timer u_timer (
      .clk     (clk),
      .rst_l   (rst_l),
      .wr_en   (timer_wr_en),
      .wr_addr (timer_wr_addr),
      .wr_data (timer_wr_data),
      .wr_be   (timer_wr_be),
      .counter (timer_counter),
      .compare (timer_compare),
      .status  (timer_status),
      .irq     (timer_irq)
   );

   // ----------------------------------------------------------------
   // Round 37 interrupt / error controller + round 39 thread control
   //   MMIO page 0xfff0023000:
   //     word 0 IRQ_STATUS R {err_req, uart_irq, timer_irq}
   //     word 1 IRQ_ENABLE RW [2:0]
   //     word 2 IRQ_SENT   R [2:0] (one-shot delivery latch)
   //     word 3 ERR_STATUS R [7:0] sticky:
   //       0 dram SECC, 1 dram MECC, 2 AXI wr retry, 3 AXI wr fatal/err,
   //       4 AXI addr_err, 5 AXI proto_err, 6 IOB fatal, 7 unmapped RED
   //     word 4 ERR_MASK   RW [7:0] -> error interrupt source bit2
   //     word 5 ERR_CLEAR  W1C [7:0]
   //     word 6 IRQ_TARGET RW [1:0] target thread id (default 0)
   //   Hardware interrupt packet: CPX INT_RET type 00, target
   //   IRQ_TARGET, vector VEC_TIMER/VEC_UART/VEC_ERROR.  Error status
   //   and IRQ status are reported even when interrupts are masked;
   //   fatal (bit6 / axi fatal) is an explicit fail-stop halt request
   //   (soc_fatal) with no auto-reset while the IOB responder is wedged.
   //
   //   MMIO page 0xfff0024000 (round 39 thread control):
   //     word 0 THREAD_RESET W [3:0] queue reset (type 01), R pending
   //     word 1 THREAD_WAKE  W [3:0] queue resume/wake (type 11), R pending
   //     word 2 THREAD_NUKE  W [3:0] queue nuke/idle (type 10), R pending
   //     word 3 THREAD_PENDING R {nuke[3:0], wake[3:0], reset[3:0]}
   //     word 4 THREAD_LAST  R {59'b0, last_valid, last_tid[1:0], last_type[1:0]}
   //     word 5 THREAD_SENT  R [15:0] delivered count (saturating)
   //   Delivery order reset > wake > nuke > hardware interrupt, one
   //   packet per idle responder cycle, only after boot reset packet.
   // ----------------------------------------------------------------
   reg [2:0] irq_en;
   reg [2:0] irq_sent;
   reg [7:0] err_status;
   reg [7:0] err_mask;
   reg [1:0] irq_tid;
   reg       irq_offer_q;

   reg [3:0] thr_rst_pend;
   reg [3:0] thr_wake_pend;
   reg [3:0] thr_nuke_pend;
   reg [15:0] thr_sent_cnt;
   reg       thr_last_valid;
   reg [1:0] thr_last_type;
   reg [1:0] thr_last_tid;

   wire        err_irq_req = |(err_status & err_mask);
   wire [2:0]  irq_src     = {err_irq_req, uart_irq, timer_irq};
   wire [2:0]  irq_pending = irq_src & irq_en & ~irq_sent;
   wire [1:0]  irq_sel     = irq_pending[2] ? 2'd2 :
                             irq_pending[1] ? 2'd1 : 2'd0;
   wire [5:0]  irq_vec     = (irq_sel == 2'd2) ? VEC_ERROR :
                             (irq_sel == 2'd1) ? VEC_UART : VEC_TIMER;
   wire        irq_any     = |irq_pending;
   wire        irq_page_dq = (dq_addr[39:12] == 28'hFFF0023) &&
                             (dq_addr[11:6] == 6'b0);
   wire        irq_wr      = dq_store && irq_page_dq;
   wire        thr_page_dq = (dq_addr[39:12] == 28'hFFF0024) &&
                             (dq_addr[11:6] == 6'b0);
   wire        thr_wr      = dq_store && thr_page_dq;
   wire        dram_ce_evt = dv3 && dram_secc_err_r2;
   wire        dram_ue_evt = dv3 && dram_mecc_err_r2;
   wire        red_unmapped_ld_evt =
                     deq && !dq_addr_dram && !dq_red_mapped &&
                     ((dq_rq == RQ_LOAD) || (dq_rq == RQ_IMISS));

   // Thread command selection: lowest thread id in the highest-priority
   // nonempty class.  Encoded combinationally from the pending vectors.
   reg [1:0] tcmd_type;
   reg [1:0] tcmd_tid;
   always @* begin
      tcmd_type = 2'b01;
      tcmd_tid  = 2'd0;
      if (|thr_rst_pend) begin
         tcmd_type = 2'b01;
         if (thr_rst_pend[0])      tcmd_tid = 2'd0;
         else if (thr_rst_pend[1]) tcmd_tid = 2'd1;
         else if (thr_rst_pend[2]) tcmd_tid = 2'd2;
         else                      tcmd_tid = 2'd3;
      end else if (|thr_wake_pend) begin
         tcmd_type = 2'b11;
         if (thr_wake_pend[0])      tcmd_tid = 2'd0;
         else if (thr_wake_pend[1]) tcmd_tid = 2'd1;
         else if (thr_wake_pend[2]) tcmd_tid = 2'd2;
         else                       tcmd_tid = 2'd3;
      end else if (|thr_nuke_pend) begin
         tcmd_type = 2'b10;
         if (thr_nuke_pend[0])      tcmd_tid = 2'd0;
         else if (thr_nuke_pend[1]) tcmd_tid = 2'd1;
         else if (thr_nuke_pend[2]) tcmd_tid = 2'd2;
         else                       tcmd_tid = 2'd3;
      end
   end

   wire tcmd_any = (|thr_rst_pend) | (|thr_wake_pend) | (|thr_nuke_pend);
   wire tcmd_offer = rst_l && boot_done && (rsp_state == R_IDLE) &&
                     !boot_pend && !deq && tcmd_any;
   wire irq_offer = rst_l && boot_done && (rsp_state == R_IDLE) &&
                    !boot_pend && !deq && irq_any && !irq_offer_q &&
                    !tcmd_any;
   wire [144:0] irq_pkt  = hwint_pkt(irq_tid, irq_vec);
   wire [144:0] tcmd_pkt = thr_pkt(tcmd_tid, tcmd_type);

   integer irq_i;
   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         irq_en         <= 3'd0;
         irq_sent       <= 3'd0;
         err_status     <= 8'd0;
         err_mask       <= 8'd0;
         irq_tid        <= 2'd0;
         irq_offer_q    <= 1'b0;
         thr_rst_pend   <= 4'd0;
         thr_wake_pend  <= 4'd0;
         thr_nuke_pend  <= 4'd0;
         thr_sent_cnt   <= 16'd0;
         thr_last_valid <= 1'b0;
         thr_last_type  <= 2'd0;
         thr_last_tid   <= 2'd0;
      end else begin
         irq_offer_q <= irq_offer;
         for (irq_i = 0; irq_i < 3; irq_i = irq_i + 1)
            if (!(irq_src[irq_i] & irq_en[irq_i]))
               irq_sent[irq_i] <= 1'b0;
         if (irq_offer)
            irq_sent[irq_sel] <= 1'b1;

         if (irq_wr && dq_mmio[71]) begin
            case (dq_addr[5:3])
               3'd1: irq_en   <= dq_mmio[2:0];
               3'd4: err_mask <= dq_mmio[7:0];
               3'd5: begin
                  if (dq_mmio[0]) err_status[0] <= 1'b0;
                  if (dq_mmio[1]) err_status[1] <= 1'b0;
                  if (dq_mmio[2]) err_status[2] <= 1'b0;
                  if (dq_mmio[3]) err_status[3] <= 1'b0;
                  if (dq_mmio[4]) err_status[4] <= 1'b0;
                  if (dq_mmio[5]) err_status[5] <= 1'b0;
                  if (dq_mmio[6]) err_status[6] <= 1'b0;
                  if (dq_mmio[7]) err_status[7] <= 1'b0;
               end
               3'd6: irq_tid <= dq_mmio[1:0];
               default: ;
            endcase
         end

         // Thread command queue writes (after boot reset is retired).
         if (thr_wr && dq_mmio[71] && boot_done) begin
            case (dq_addr[5:3])
               3'd0: thr_rst_pend  <= thr_rst_pend  | dq_mmio[3:0];
               3'd1: thr_wake_pend <= thr_wake_pend | dq_mmio[3:0];
               3'd2: thr_nuke_pend <= thr_nuke_pend | dq_mmio[3:0];
               default: ;
            endcase
         end
         if (tcmd_offer) begin
            if (tcmd_type == 2'b01)
               thr_rst_pend[tcmd_tid] <= 1'b0;
            else if (tcmd_type == 2'b11)
               thr_wake_pend[tcmd_tid] <= 1'b0;
            else
               thr_nuke_pend[tcmd_tid] <= 1'b0;
            if (thr_sent_cnt != 16'hffff)
               thr_sent_cnt <= thr_sent_cnt + 16'd1;
            thr_last_valid <= 1'b1;
            thr_last_type  <= tcmd_type;
            thr_last_tid   <= tcmd_tid;
         end

         // sticky system-error capture (wins over same-cycle W1C)
         if (dram_ce_evt)               err_status[0] <= 1'b1;
         if (dram_ue_evt)               err_status[1] <= 1'b1;
         if (axi_wr_retry_event)        err_status[2] <= 1'b1;
         if (axi_wr_fatal | axi_wr_err) err_status[3] <= 1'b1;
         if (axi_addr_err)              err_status[4] <= 1'b1;
         if (axi_proto_err)             err_status[5] <= 1'b1;
         if (fatal_r)                   err_status[6] <= 1'b1;
         if (red_unmapped_ld_evt)       err_status[7] <= 1'b1;
      end
   end

   // ----------------------------------------------------------------
   // Boot ROM read ports + word read mux
   // ----------------------------------------------------------------
   wire [39:0] rsp_line16 = {rsp_addr[39:4], 4'b0};
   // Round 38 FPGA timing: register the ROM/MMIO address and read data so
   // the 40-bit address adders, combinational boot ROM mux and CPX response
   // mux are three separate register-to-register paths.  The response FSM
   // already has multi-cycle R_IDLY/R_LDLY delay states, so prefetching the
   // low 16B word during R_IDLY/R_LDLY and the high 16B word during
   // R_ILOW/R_IGAP0 keeps the CPX response cycle unchanged.
   wire        rd_high    = (rsp_state == R_ILOW) ||
                            (rsp_state == R_IGAP0) ||
                            (rsp_state == R_IHIGH);
   wire        rd_line16  = (rsp_state == R_LDLY) ||
                            (rsp_state == R_LDRDY);
   wire [39:0] rd_base    = rd_high   ? (rsp_addr + 40'd16) :
                            rd_line16 ? rsp_line16 : rsp_addr;
   wire [39:0] rd_waddr0  = rd_base;
   wire [39:0] rd_waddr1  = rd_base + 40'd8;

   reg  [39:0] rd_waddr0_q, rd_waddr1_q;
   reg  [63:0] rd_data0_q,  rd_data1_q;

   wire [12:0] rom_addr0 = rd_waddr0_q[15:3];
   wire [12:0] rom_addr1 = rd_waddr1_q[15:3];
   wire [63:0] rom_data0;
   wire [63:0] rom_data1;

   t1_boot_rom u_rom (
      .addr0 (rom_addr0),
      .addr1 (rom_addr1),
      .data0 (rom_data0),
      .data1 (rom_data1)
   );

   reg [63:0] rd_data0;
   reg [63:0] rd_data1;

   always @* begin
      rd_data0 = 64'b0;
      if (rd_waddr0_q[39:16] == 24'hFFF000) begin
         rd_data0 = rom_data0;
      end else if ((rd_waddr0_q[39:12] == 28'hFFF0021) &&
                   (rd_waddr0_q[11:5] == 7'b0)) begin
         case (rd_waddr0_q[4:3])
            2'd1:    rd_data0 = uart_txstat;
            2'd2:    rd_data0 = uart_rxdata;
            2'd3:    rd_data0 = uart_rxstat;
            default: rd_data0 = 64'b0;
         endcase
      end else if ((rd_waddr0_q[39:12] == 28'hFFF0022) &&
                   (rd_waddr0_q[11:5] == 7'b0)) begin
         case (rd_waddr0_q[4:3])
            2'd0:    rd_data0 = timer_counter;
            2'd1:    rd_data0 = timer_compare;
            2'd2:    rd_data0 = timer_status;
            default: rd_data0 = 64'b0;
         endcase
      end else if ((rd_waddr0_q[39:12] == 28'hFFF0023) &&
                   (rd_waddr0_q[11:6] == 6'b0)) begin
         case (rd_waddr0_q[5:3])
            3'd0:    rd_data0 = {61'b0, err_irq_req, uart_irq, timer_irq};
            3'd1:    rd_data0 = {61'b0, irq_en};
            3'd2:    rd_data0 = {61'b0, irq_sent};
            3'd3:    rd_data0 = {56'b0, err_status};
            3'd4:    rd_data0 = {56'b0, err_mask};
            3'd6:    rd_data0 = {62'b0, irq_tid};
            default: rd_data0 = 64'b0;
         endcase
      end else if ((rd_waddr0_q[39:12] == 28'hFFF0024) &&
                   (rd_waddr0_q[11:6] == 6'b0)) begin
         case (rd_waddr0_q[5:3])
            3'd0:    rd_data0 = {60'b0, thr_rst_pend};
            3'd1:    rd_data0 = {60'b0, thr_wake_pend};
            3'd2:    rd_data0 = {60'b0, thr_nuke_pend};
            3'd3:    rd_data0 = {52'b0, thr_nuke_pend, thr_wake_pend,
                                 thr_rst_pend};
            3'd4:    rd_data0 = {59'b0, thr_last_valid, thr_last_tid,
                                 thr_last_type};
            3'd5:    rd_data0 = {48'b0, thr_sent_cnt};
            default: rd_data0 = 64'b0;
         endcase
      end else if ((rd_waddr0_q[39:12] == 28'hFFF0025) &&
                   (rd_waddr0_q[11:6] == 6'b0)) begin
         case (rd_waddr0_q[5:3])
            3'd0:    rd_data0 = {32'b0, tsb_status[31:0]};
            3'd1:    rd_data0 = {32'b0, tsb_status[63:32]};
            3'd2:    rd_data0 = {32'b0, tsb_status[95:64]};
            3'd3:    rd_data0 = {32'b0, tsb_status[127:96]};
            3'd4:    rd_data0 = {32'b0, tsb_status[159:128]};
            3'd5:    rd_data0 = {32'b0, tsb_status[191:160]};
            3'd6:    rd_data0 = {32'b0, tsb_status[223:192]};
            default: rd_data0 = 64'b0;
         endcase
      end
   end

   always @* begin
      rd_data1 = 64'b0;
      if (rd_waddr1_q[39:16] == 24'hFFF000) begin
         rd_data1 = rom_data1;
      end else if ((rd_waddr1_q[39:12] == 28'hFFF0021) &&
                   (rd_waddr1_q[11:5] == 7'b0)) begin
         case (rd_waddr1_q[4:3])
            2'd1:    rd_data1 = uart_txstat;
            2'd2:    rd_data1 = uart_rxdata;
            2'd3:    rd_data1 = uart_rxstat;
            default: rd_data1 = 64'b0;
         endcase
      end else if ((rd_waddr1_q[39:12] == 28'hFFF0022) &&
                   (rd_waddr1_q[11:5] == 7'b0)) begin
         case (rd_waddr1_q[4:3])
            2'd0:    rd_data1 = timer_counter;
            2'd1:    rd_data1 = timer_compare;
            2'd2:    rd_data1 = timer_status;
            default: rd_data1 = 64'b0;
         endcase
      end else if ((rd_waddr1_q[39:12] == 28'hFFF0023) &&
                   (rd_waddr1_q[11:6] == 6'b0)) begin
         case (rd_waddr1_q[5:3])
            3'd0:    rd_data1 = {61'b0, err_irq_req, uart_irq, timer_irq};
            3'd1:    rd_data1 = {61'b0, irq_en};
            3'd2:    rd_data1 = {61'b0, irq_sent};
            3'd3:    rd_data1 = {56'b0, err_status};
            3'd4:    rd_data1 = {56'b0, err_mask};
            3'd6:    rd_data1 = {62'b0, irq_tid};
            default: rd_data1 = 64'b0;
         endcase
      end else if ((rd_waddr1_q[39:12] == 28'hFFF0024) &&
                   (rd_waddr1_q[11:6] == 6'b0)) begin
         case (rd_waddr1_q[5:3])
            3'd0:    rd_data1 = {60'b0, thr_rst_pend};
            3'd1:    rd_data1 = {60'b0, thr_wake_pend};
            3'd2:    rd_data1 = {60'b0, thr_nuke_pend};
            3'd3:    rd_data1 = {52'b0, thr_nuke_pend, thr_wake_pend,
                                 thr_rst_pend};
            3'd4:    rd_data1 = {59'b0, thr_last_valid, thr_last_tid,
                                 thr_last_type};
            3'd5:    rd_data1 = {48'b0, thr_sent_cnt};
            default: rd_data1 = 64'b0;
         endcase
      end else if ((rd_waddr1_q[39:12] == 28'hFFF0025) &&
                   (rd_waddr1_q[11:6] == 6'b0)) begin
         case (rd_waddr1_q[5:3])
            3'd0:    rd_data1 = {32'b0, tsb_status[31:0]};
            3'd1:    rd_data1 = {32'b0, tsb_status[63:32]};
            3'd2:    rd_data1 = {32'b0, tsb_status[95:64]};
            3'd3:    rd_data1 = {32'b0, tsb_status[127:96]};
            3'd4:    rd_data1 = {32'b0, tsb_status[159:128]};
            3'd5:    rd_data1 = {32'b0, tsb_status[191:160]};
            3'd6:    rd_data1 = {32'b0, tsb_status[223:192]};
            default: rd_data1 = 64'b0;
         endcase
      end
   end

   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         rd_waddr0_q <= 40'b0;
         rd_waddr1_q <= 40'b0;
         rd_data0_q  <= 64'b0;
         rd_data1_q  <= 64'b0;
      end else begin
         rd_waddr0_q <= rd_waddr0;
         rd_waddr1_q <= rd_waddr1;
         rd_data0_q  <= rd_data0;
         rd_data1_q  <= rd_data1;
      end
   end

   // ----------------------------------------------------------------
   // sctag / scbuf drive toward t1_axi_mem channel 0
   // ----------------------------------------------------------------
   assign sctag_dram_addr        = rsp_addr[39:5];
   assign sctag_dram_rd_req      = (rsp_state == R_DRD_REQ);
   assign sctag_dram_rd_req_id   = 3'd0;
   assign sctag_dram_rd_dummy_req= 1'b0;
   assign sctag_dram_wr_req      = (rsp_state == R_DWR_REQ);
   assign scbuf_dram_data_vld_r5 = (rsp_state == R_DWR_DATA);
   assign scbuf_dram_wr_data_r5  = wr_beat_word(wr_line, wr_beat);

   // RMW/CAS operate on the SECDED-corrected line so a correctable
   // error in an untouched byte cannot be re-encoded as clean data;
   // normal load/IFILL responses keep the raw line + CPX error flags.
   wire [511:0] merged_line = merge_line(line_corr_buf, rsp_addr[5:0],
                                         rsp_sz, rsp_data);
   wire [511:0] atom_merged_line = merge_line(line_corr_buf, rsp_addr[5:0],
                                         atom_sz, atom_swap);
   wire atom_cmp_pass = atom_cmp_ok(line_corr_buf, rsp_addr[5:0],
                                    rsp_sz, rsp_data);

   // ----------------------------------------------------------------
   // CPX response output mux (combinational, mirrors tb_diag)
   // ----------------------------------------------------------------
   reg         cpx_rdy;
   reg [144:0] cpx_data;

   always @* begin
      cpx_rdy  = 1'b0;
      cpx_data = 145'b0;

      if (boot_pend && (rsp_state == R_IDLE)) begin
         cpx_rdy  = 1'b1;
         cpx_data = rst_pkt(boot_tid);
      end else if (tcmd_offer) begin
         cpx_rdy  = 1'b1;
         cpx_data = tcmd_pkt;
      end else if (irq_offer) begin
         cpx_rdy  = 1'b1;
         cpx_data = irq_pkt;
      end else if (rsp_state == R_ILOW) begin
         cpx_rdy = 1'b1;
         if (rsp_is_dram)
            cpx_data = ifill_pkt(rsp_tid,
                                 chunk128(line_buf, {rsp_addr[5], 1'b0}),
                                 rsp_err);
         else
            cpx_data = ifill_pkt(rsp_tid, {rd_data0_q, rd_data1_q}, rsp_err);
      end else if (rsp_state == R_IHIGH) begin
         cpx_rdy = 1'b1;
         if (rsp_is_dram)
            cpx_data = ifill_pkt(rsp_tid,
                                 chunk128(line_buf, {rsp_addr[5], 1'b1}),
                                 rsp_err);
         else
            cpx_data = ifill_pkt(rsp_tid, {rd_data0_q, rd_data1_q}, rsp_err);
      end else if (rsp_state == R_LDRDY) begin
         cpx_rdy = 1'b1;
         if (rsp_is_dram)
            cpx_data = load_pkt(rsp_tid,
                                chunk128(line_buf, rsp_addr[5:4]),
                                rsp_err, 1'b0);
         else
            cpx_data = load_pkt(rsp_tid, {rd_data0_q, rd_data1_q},
                                rsp_err, 1'b0);
      end else if (rsp_state == R_ATOM_LD) begin
         cpx_rdy  = 1'b1;
         cpx_data = load_pkt(rsp_tid,
                             chunk128(line_buf, rsp_addr[5:4]),
                             rsp_err, 1'b1);
      end else if (rsp_state == R_ATOM_ACK) begin
         cpx_rdy  = 1'b1;
         cpx_data = stack_pkt(rsp_tid, rsp_pktid, 2'b00, 1'b1);
      end else if (rsp_state == R_SACK) begin
         cpx_rdy  = 1'b1;
         cpx_data = stack_pkt(rsp_tid, rsp_pktid, 2'b00, 1'b0);
      end
   end

   assign cpx_spc_data_rdy_cx2 = cpx_rdy;
   assign cpx_spc_data_cx2     = cpx_data;

   // ----------------------------------------------------------------
   // Status-sink monitor (independent of responder FSM, keyed off the
   // exact-once transport capture strobe)
   // ----------------------------------------------------------------
   wire status_hit = rst_l && cap_en_q && pcx_data_vld &&
                     ((pcx_rq == RQ_STORE) || (pcx_rq == RQ_STQ)) &&
                     ((pcx_addr[39:3]) == (STATUS_PA[39:3]));

   // ----------------------------------------------------------------
   // DRAM fill capture pipeline: data_vld_r0 + chunk_id at r0, data/ecc
   // at r0+3.  Capture on the cycle dv3 is observed with data_r2 valid.
   // ----------------------------------------------------------------
   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         dv1      <= 3'b0;
         dv2      <= 3'b0;
         dv3      <= 3'b0;
         ck1      <= 2'd0;
         ck2      <= 2'd0;
         ck3      <= 2'd0;
         cap_cnt  <= 3'd0;
         line_buf <= 512'b0;
         line_corr_buf <= 512'b0;
         dram_err_r <= 1'b0;
         rd_mecc  <= 1'b0;
         rd_secc  <= 1'b0;
      end else begin
         dv1 <= dram_data_vld_r0;
         dv2 <= dv1;
         dv3 <= dv2;
         ck1 <= dram_chunk_id_r0;
         ck2 <= ck1;
         ck3 <= ck2;

         if (start_dram_read) begin
            cap_cnt <= 3'd0;
            rd_mecc <= 1'b0;
            rd_secc <= 1'b0;
         end

         if (dv3) begin
            case (ck3)
               2'd0: begin
                  line_buf[511:384]      <= dram_scbuf_data_r2;
                  line_corr_buf[511:384] <= dram_scbuf_data_corr_r2;
               end
               2'd1: begin
                  line_buf[383:256]      <= dram_scbuf_data_r2;
                  line_corr_buf[383:256] <= dram_scbuf_data_corr_r2;
               end
               2'd2: begin
                  line_buf[255:128]      <= dram_scbuf_data_r2;
                  line_corr_buf[255:128] <= dram_scbuf_data_corr_r2;
               end
               default: begin
                  line_buf[127:0]        <= dram_scbuf_data_r2;
                  line_corr_buf[127:0]   <= dram_scbuf_data_corr_r2;
               end
            endcase
            if (cap_cnt != 3'd4)
               cap_cnt <= cap_cnt + 3'd1;
            if (dram_mecc_err_r2) begin
               dram_err_r <= 1'b1;
               rd_mecc <= 1'b1;
            end
            if (dram_secc_err_r2) begin
               dram_err_r <= 1'b1;
               rd_secc <= 1'b1;
            end
         end
      end
   end

   // ----------------------------------------------------------------
   // Main sequential block: grant/atom, boot offer, capture, FSM, status
   // ----------------------------------------------------------------
   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         grant_px        <= 5'b0;
         cap_en_q        <= 1'b0;
         cap_more_q      <= 1'b0;
         cap_atom_q      <= 1'b0;
         cap_atom_first_q<= 1'b0;
         cap_lane_q      <= 5'b0;
         h_head          <= 4'd0;
         h_count         <= 5'd0;
         q_head          <= 4'd0;
         q_count         <= 5'd0;
         other_count     <= 8'd0;
         drop_count      <= 8'd0;
         spec_count      <= 8'd0;
         for (seq_i = 0; seq_i < LANES; seq_i = seq_i + 1)
            outstd[seq_i] <= 2'd0;
         rsp_state   <= R_IDLE;
         rsp_delay   <= 8'd0;
         rsp_addr    <= 40'd0;
         rsp_tid     <= 2'd0;
         rsp_pktid   <= 2'd0;
         rsp_is_dram <= 1'b0;
         rsp_sz      <= 3'd0;
         rsp_data    <= 64'd0;
         dram_op     <= DO_IMISS;
         rsp_err     <= 2'b00;
         atom_is_cas <= 1'b0;
         atom_swap   <= 64'd0;
         atom_sz     <= 3'd0;
         wr_then_atom<= 1'b0;
         fatal_r     <= 1'b0;
         wr_line     <= 512'b0;
         wr_beat     <= 3'd0;
         boot_dly    <= 8'd0;
         boot_armed  <= 1'b0;
         boot_pend   <= 1'b0;
         boot_tid    <= 2'd0;
         boot_done   <= 1'b0;
         status_we   <= 1'b0;
         status_word <= 64'd0;
         status_tid  <= 2'd0;
      end else begin
         // ----------------------------------------------------------
         // Transport: credits, capture pipeline, hold buffer, dispatch
         // FIFO, and grant emission.
         // ----------------------------------------------------------
         for (seq_i = 0; seq_i < LANES; seq_i = seq_i + 1)
            outstd[seq_i] <= outstd_next[seq_i];

         if (cap_more_q) begin
            // second PA cycle of an atomic pair
            cap_en_q         <= 1'b1;
            cap_more_q       <= 1'b0;
            cap_atom_q       <= 1'b1;
            cap_atom_first_q <= 1'b0;
         end else begin
            cap_en_q         <= accept_req;
            cap_more_q       <= accept_req && req_atom;
            if (accept_req) begin
               cap_lane_q       <= accept_lane;
               cap_atom_q       <= req_atom;
               cap_atom_first_q <= req_atom;
            end else begin
               cap_atom_q       <= 1'b0;
               cap_atom_first_q <= 1'b0;
            end
         end

         // speculative requests (no per-destination credit) are deferred
         // back to the core's squash/retry path; count them for diagnostics
         if ((|spc_pcx_req_pq) && !accept_req && !cap_more_q)
            spec_count <= spec_count + 8'd1;

         // capture exactly once at the PA cycle
         if (h_push) begin
            h_lane      [h_tail] <= cap_lane_q;
            h_atom      [h_tail] <= cap_atom_q;
            h_atom_first[h_tail] <= cap_atom_first_q;
            h_rq        [h_tail] <= pcx_data_vld ? pcx_rq : RQ_DROPPED;
            h_tid       [h_tail] <= pcx_tid;
            h_pid       [h_tail] <= pcx_pid;
            h_sz        [h_tail] <= pcx_sz;
            h_addr      [h_tail] <= pcx_addr;
            h_data      [h_tail] <= pcx_data;
         end
         if (h_drop)
            drop_count <= drop_count + 8'd1;

         case ({h_push, h_pop})
            2'b10:   h_count <= h_count + 5'd1;
            2'b01:   h_count <= h_count - 5'd1;
            default: h_count <= h_count;
         endcase

         // move granted entry into the dispatch request FIFO; invalid
         // (PCX_VLD=0) packets only return their grant/credit
         if (move) begin
            if (move_enq) begin
               q_rq  [q_tail] <= h_rq  [h_head];
               q_tid [q_tail] <= h_tid [h_head];
               q_pid [q_tail] <= h_pid [h_head];
               q_sz  [q_tail] <= h_sz  [h_head];
               q_addr[q_tail] <= h_addr[h_head];
               q_data[q_tail] <= h_data[h_head];
            end
            grant_px       <= h_lane[h_head];
            h_head         <= h_head + 4'd1;
         end else begin
            grant_px <= 5'b0;
         end

         case ({q_push, q_pop})
            2'b10:   q_count <= q_count + 5'd1;
            2'b01:   q_count <= q_count - 5'd1;
            default: q_count <= q_count;
         endcase

         // boot reset packet: one thread-0 reset after reset release
         if (!boot_armed) begin
            if (boot_dly == (BOOT_DELAY - 8'd1))
               boot_armed <= 1'b1;
            else
               boot_dly <= boot_dly + 8'd1;
         end
         if (boot_pend) begin
            if (rsp_state == R_IDLE) begin
               boot_pend <= 1'b0;
               boot_done <= 1'b1;
            end
         end else if (boot_armed && !boot_done && (rsp_state == R_IDLE)) begin
            boot_pend <= 1'b1;
            boot_tid  <= 2'd0;
         end

         // status monitor pulse + payload (captured in the PA cycle)
         status_we <= status_hit;
         if (status_hit) begin
            status_word <= pcx_data;
            status_tid  <= pcx_tid;
         end

         // responder FSM
         case (rsp_state)
            R_IDLE: begin
               if (deq) begin
                  q_head <= q_head + 4'd1;
                  if (dq_rq == RQ_IMISS) begin
                     rsp_addr <= {dq_addr[39:5], 5'b0};
                     rsp_tid  <= dq_tid;
                     rsp_sz   <= dq_sz;
                     rsp_data <= dq_data;
                     if (dq_addr_dram) begin
                        rsp_is_dram <= 1'b1;
                        rsp_err     <= 2'b00;
                        dram_op     <= DO_IMISS;
                        rsp_state   <= R_DRD_REQ;
                     end else begin
                        rsp_is_dram <= 1'b0;
                        rsp_err     <= dq_red_mapped ? 2'b00 : 2'b10;
                        rsp_delay   <= 8'd8;
                        rsp_state   <= R_IDLY;
                     end
                  end else if (dq_rq == RQ_LOAD) begin
                     rsp_addr <= dq_addr;
                     rsp_tid  <= dq_tid;
                     rsp_sz   <= dq_sz;
                     rsp_data <= dq_data;
                     if (dq_addr_dram) begin
                        rsp_is_dram <= 1'b1;
                        rsp_err     <= 2'b00;
                        dram_op     <= DO_LOAD;
                        rsp_state   <= R_DRD_REQ;
                     end else begin
                        rsp_is_dram <= 1'b0;
                        rsp_err     <= dq_red_mapped ? 2'b00 : 2'b10;
                        rsp_delay   <= 8'd6;
                        rsp_state   <= R_LDLY;
                     end
                  end else if ((dq_rq == RQ_STORE) ||
                               (dq_rq == RQ_STQ)) begin
                     rsp_addr  <= dq_addr_eff;
                     rsp_tid   <= dq_tid;
                     rsp_pktid <= dq_pid;
                     rsp_sz    <= (dq_rq == RQ_STQ) ? 3'b011 : dq_sz;
                     rsp_data  <= dq_data;
                     if (dq_addr_dram) begin
                        rsp_is_dram <= 1'b1;
                        rsp_err     <= 2'b00;
                        dram_op     <= DO_STORE;
                        rsp_state   <= R_DRD_REQ;
                     end else if (dq_red_mapped) begin
                        rsp_is_dram <= 1'b0;
                        rsp_err     <= 2'b00;
                        rsp_delay   <= 8'd6;
                        rsp_state   <= R_SDLY;
                     end else begin
                        // unmapped RED store: explicit fail-stop, no silent
                        // discard/ack of a write that went nowhere
                        fatal_r   <= 1'b1;
                        rsp_state <= R_FATAL;
                     end
                  end else if ((dq_rq == RQ_CAS1) || (dq_rq == RQ_SWAP)) begin
                     rsp_addr    <= dq_addr;
                     rsp_tid     <= dq_tid;
                     rsp_pktid   <= dq_pid;
                     rsp_sz      <= dq_sz;
                     rsp_data    <= dq_data;
                     atom_is_cas <= (dq_rq == RQ_CAS1);
                     atom_swap   <= dq_data;
                     atom_sz     <= dq_sz;
                     rsp_err     <= 2'b00;
                     if (dq_addr_dram) begin
                        rsp_is_dram <= 1'b1;
                        dram_op     <= DO_ATOM;
                        rsp_state   <= R_DRD_REQ;
                     end else begin
                        // atomics are cacheable-DRAM only in the small SoC
                        fatal_r   <= 1'b1;
                        rsp_state <= R_FATAL;
                     end
                  end else begin
                     other_count <= other_count + 8'd1;
                     fatal_r     <= 1'b1;
                     rsp_state   <= R_FATAL;
                  end
               end
            end

            R_IDLY: begin
               if (rsp_delay == 8'd0) rsp_state <= R_ILOW;
               else                   rsp_delay <= rsp_delay - 8'd1;
            end
            R_ILOW:  rsp_state <= R_IGAP0;
            R_IGAP0: rsp_state <= R_IHIGH;
            R_IHIGH: rsp_state <= R_IGAP1;
            R_IGAP1: rsp_state <= R_IDLE;

            R_LDLY: begin
               if (rsp_delay == 8'd0) rsp_state <= R_LDRDY;
               else                   rsp_delay <= rsp_delay - 8'd1;
            end
            R_LDRDY: rsp_state <= R_IDLE;

            R_SDLY: begin
               if (rsp_delay == 8'd0) rsp_state <= R_SACK;
               else                   rsp_delay <= rsp_delay - 8'd1;
            end
            R_SACK: rsp_state <= R_IDLE;

            // ---------------- DRAM read transaction ----------------
            R_DRD_REQ: begin
               rsp_state <= R_DRD_ACK;
            end
            R_DRD_ACK: begin
               if (dram_rd_ack)
                  rsp_state <= R_DRD_WAIT;
            end
            R_DRD_WAIT: begin
               if (cap_cnt == 3'd4) begin
                  rsp_err <= {rd_mecc, rd_secc};
                  if (dram_op == DO_IMISS) begin
                     rsp_state <= R_ILOW;
                  end else if (dram_op == DO_LOAD) begin
                     rsp_state <= R_LDRDY;
                  end else if (dram_op == DO_STORE) begin
                     if (rd_mecc) begin
                        // RMW read was uncorrectable: abort before writeback
                        // and fail-stop (no silent corrupted write / no ack)
                        fatal_r   <= 1'b1;
                        rsp_state <= R_FATAL;
                     end else begin
                        wr_line      <= merged_line;
                        wr_then_atom <= 1'b0;
                        wr_beat      <= 3'd0;
                        rsp_state    <= R_DWR_REQ;
                     end
                  end else begin // DO_ATOM
                     if (atom_is_cas)
                        rsp_state <= R_ATOM_WAIT_CAS2;
                     else
                        rsp_state <= R_ATOM_CMP;
                  end
               end
            end

            // ---------------- atomic request handling ----------------
            R_ATOM_WAIT_CAS2: begin
               if (q_count != 5'd0) begin
                  if (q_rq[q_head] == RQ_CAS2) begin
                     // q_pop_atom advances q_head/q_count this edge
                     atom_swap <= q_data[q_head];
                     atom_sz   <= q_sz[q_head];
                     rsp_pktid <= q_pid[q_head];
                     rsp_state <= R_ATOM_CMP;
                  end else begin
                     fatal_r   <= 1'b1;
                     rsp_state <= R_FATAL;
                  end
               end
            end

            R_ATOM_CMP: begin
               if (rd_mecc) begin
                  // abort atomic write on uncorrectable read; respond with
                  // LOAD_RET error + atomic ST_ACK so the core takes the
                  // architectural trap instead of consuming bad data
                  wr_then_atom <= 1'b0;
                  rsp_state    <= R_ATOM_LD;
               end else if (!atom_is_cas || atom_cmp_pass) begin
                  wr_line      <= atom_merged_line;
                  wr_then_atom <= 1'b1;
                  wr_beat      <= 3'd0;
                  rsp_state    <= R_DWR_REQ;
               end else begin
                  wr_then_atom <= 1'b0;
                  rsp_state    <= R_ATOM_LD;
               end
            end

            R_ATOM_LD:   rsp_state <= R_ATOM_GAP;
            R_ATOM_GAP:  rsp_state <= R_ATOM_ACK;
            R_ATOM_ACK:  rsp_state <= R_IDLE;

            R_FATAL: begin
               fatal_r   <= 1'b1;
               rsp_state <= R_FATAL;
            end

            // ---------------- DRAM write (RMW store / atomic) ----------------
            R_DWR_REQ: begin
               rsp_state <= R_DWR_ACK;
            end
            R_DWR_ACK: begin
               if (dram_wr_ack) begin
                  wr_beat   <= 3'd0;
                  rsp_state <= R_DWR_DATA;
               end
            end
            R_DWR_DATA: begin
               if (wr_beat == 3'd7) begin
                  if (wr_then_atom) begin
                     wr_then_atom <= 1'b0;
                     rsp_state    <= R_ATOM_LD;
                  end else begin
                     rsp_delay <= 8'd6;
                     rsp_state <= R_SDLY;
                  end
               end else begin
                  wr_beat <= wr_beat + 3'd1;
               end
            end

            default: rsp_state <= R_IDLE;
         endcase
      end
   end


   // Simulation-only atomic-pair / drop-marker invariant checks:
   // a PCX_VLD=0 grant-only drop must not corrupt h_atom/h_atom_first or
   // let an atomic first packet move without its matching second packet.
`ifndef SYNTHESIS
   always @(posedge clk) begin
      if (rst_l && (h_count != 5'd0)) begin
         if (h_atom_first[h_head] && !h_atom[h_head]) begin
            $display("T1_IOB ASSERTION FAIL: malformed atom-pair hold encoding");
            $finish;
         end
         if ((h_count >= 5'd2) && h_atom[h_head] && h_atom_first[h_head] &&
             !(h_atom[h_next] && !h_atom_first[h_next])) begin
            $display("T1_IOB ASSERTION FAIL: atomic first without second partner (drop=%b)",
                     head_drop);
            $finish;
         end
         if (move && h_atom[h_head] && h_atom_first[h_head] && !atom_pair_ready) begin
            $display("T1_IOB ASSERTION FAIL: atomic first moved before pair ready");
            $finish;
         end
      end
   end
`endif

endmodule
