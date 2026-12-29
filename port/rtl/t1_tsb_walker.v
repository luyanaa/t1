// =====================================================================
// port/rtl/t1_tsb_walker.v - standalone synthesizable TSB TLB walker
// (independent T2 track, round 40 work item).
//
// This block is a small hardware accelerator for a single TSB probe:
// given a missing VA/context/PID and a TSB pointer, it fetches one
// 16-byte TTE from a simple synchronous memory port, applies the exact
// T1 STLB tag-match rules (same fields/valid bits as
// t1mem_tlb_core.v / bw_r_tlb.v), and returns the TTE tag/data pair
// that software can install with an indexed TLB write.  It is NOT wired
// into the core TLU in this milestone: the TLU trap path is unchanged
// and this block is verified independently against a reference MMU
// model and formal properties.
//
// TTE memory format (16-byte entry, TSB base/index in 16B units):
//   mem_tag[58:0]  = T1 STLB_TAG layout
//                    [58:56] PID, [55] R, [54] parity,
//                    [53:34] VA[47:28], [33:28] VA[27:22], [27] V27,
//                    [26] V, [25] L, [24] U,
//                    [23:18] VA[21:16], [17] V21,
//                    [16:14] VA[15:13], [13] V15, [12:0] context
//   mem_data[42:0] = T1 STLB_DATA layout (PA/permissions)
//   mem_tag[63:59] and mem_data[63:43] are ignored/zero-padded.
//
// TSB descriptor configuration (software programmed; NOT derived from the
// miss VA): cfg_base16, cfg_mask and cfg_pgsz are latched by the
// cfg_we/cfg_ready handshake and held as the active TSB descriptor.  The
// page size must come from the software-configured TSB descriptor because
// a TLB miss does not itself reveal the missing mapping's page size.
// Writes are accepted only while single-outstanding walker is idle and no
// request is offered; writes while a walk is outstanding are ignored.
// The base page shift is selected by the descriptor page-size field:
//   3'b000 = 8 KiB   (shift 13)
//   3'b001 = 64 KiB  (shift 16)
//   3'b011 = 4 MiB   (shift 22)
//   3'b101 = 256 MiB (shift 28); other encodings default to 8 KiB.
// The index is the low TSB_IDX_W bits of
//   req_va[page_shift+TSB_IDX_W-1:page_shift] ^ req_ctxt[TSB_IDX_W-1:0]
// masked by the descriptor mask (a power-of-two entry count minus one);
// the 16-byte TTE address is cfg_base16 + index.  Starting from the page
// shift makes all VAs within a large page select the same TSB slot.
//
// Memory protocol: level mem_req with stable mem_addr16 until mem_gnt;
// then wait for a one-cycle mem_rvalid carrying {mem_tag,mem_data}.
// Response protocol: level rsp_valid with stable result until rsp_ready.
// =====================================================================
module t1_tsb_walker #(
   parameter integer TSB_IDX_W = 9
) (
   input              clk,
   input              rst_l,

   // software-programmed TSB descriptor (write while idle, held)
   input              cfg_we,
   output             cfg_ready,
   input  [35:0]      cfg_base16,       // PA[39:4] of TSB base
   input  [TSB_IDX_W-1:0] cfg_mask,     // (entries-1)
   input  [2:0]       cfg_pgsz,         // 000 8K, 001 64K, 011 4M, 101 256M

   // miss request (valid/ready)
   input              req_valid,
   output             req_ready,
   input  [47:0]      req_va,
   input  [12:0]      req_ctxt,
   input  [2:0]       req_pid,
   input              req_real,

   // TTE memory read interface (16B address units)
   output reg         mem_req,
   input              mem_gnt,
   output reg [35:0]  mem_addr16,
   input              mem_rvalid,
   input  [63:0]      mem_tag,
   input  [63:0]      mem_data,

   // refill result
   output reg         rsp_valid,
   input              rsp_ready,
   output reg         rsp_hit,
   output reg [58:0]  rsp_tte_tag,
   output reg [42:0]  rsp_tte_data
);

   localparam TAG_V = 26;

   localparam [1:0] S_IDLE = 2'd0,
                    S_MREQ = 2'd1,
                    S_MWAIT = 2'd2,
                    S_RSP  = 2'd3;

   reg [1:0] state;

   // Software-programmed TSB descriptor registers.
   reg [35:0]           desc_base16;
   reg [TSB_IDX_W-1:0]  desc_mask;
   reg [2:0]            desc_pgsz;

   // Captured request fields for the match performed on mem_rvalid.
   reg [47:0] va_r;
   reg [12:0] ctxt_r;
   reg [2:0]  pid_r;
   reg        real_r;

   wire [TSB_IDX_W-1:0] va_idx_8k =
      req_va[12+TSB_IDX_W:13];
   wire [TSB_IDX_W-1:0] va_idx_64k =
      req_va[15+TSB_IDX_W:16];
   wire [TSB_IDX_W-1:0] va_idx_4m =
      req_va[21+TSB_IDX_W:22];
   wire [TSB_IDX_W-1:0] va_idx_256m =
      req_va[27+TSB_IDX_W:28];
   wire [TSB_IDX_W-1:0] va_idx =
      (desc_pgsz == 3'b001) ? va_idx_64k :
      (desc_pgsz == 3'b011) ? va_idx_4m  :
      (desc_pgsz == 3'b101) ? va_idx_256m : va_idx_8k;
   wire [TSB_IDX_W-1:0] req_hash = va_idx ^ req_ctxt[TSB_IDX_W-1:0];
   wire [TSB_IDX_W-1:0] req_index = req_hash & desc_mask;

   wire idle = (state == S_IDLE);
   // Descriptor writes and miss requests are mutually exclusive on the
   // single-outstanding walker; writes never disturb an in-flight walk.
   assign cfg_ready = idle && !req_valid;
   assign req_ready = idle && !cfg_we;

   // Exact T1 STLB tag mismatch rule (mirrors mismatch_bit() in
   // t1mem_tlb_core_fpga.v / the behavioral bw_r_tlb core).
   function mismatch_bit;
      input [58:0] tag;
      input [53:0] cdata;
      input [2:0]  cpid;
      reg m47, m27, m21, m15, mct, mpid, mreal;
      begin
         m47  = (tag[53:34] != cdata[53:34]);
         m27  = (tag[33:28] != cdata[32:27]);
         m21  = (tag[23:18] != cdata[25:20]);
         m15  = (tag[16:14] != cdata[18:16]);
         mct  = (tag[12:0]  != cdata[12:0]);
         mpid = (tag[58:56] != cpid[2:0]);
         mreal = (tag[55] ^ cdata[13]);
         mismatch_bit =
           (m47 & cdata[33]) |
           (m27 & tag[27] & cdata[26]) |
           (m21 & tag[17] & cdata[19]) |
           (m15 & tag[13] & cdata[15]) |
           (mct & ~cdata[14]) |
           mreal |
           mpid;
      end
   endfunction

   wire [53:0] match_cdata = {
      va_r[47:28], 1'b1,
      va_r[27:22], 1'b1,
      va_r[21:16], 1'b1,
      va_r[15:13], 1'b1,
      real_r, real_r,
      ctxt_r
   };
   wire [58:0] fetched_tag = mem_tag[58:0];
   wire fetched_hit = ~mismatch_bit(fetched_tag, match_cdata, pid_r) &
                      fetched_tag[TAG_V];

   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         state         <= S_IDLE;
         desc_base16   <= 36'd0;
         desc_mask     <= {TSB_IDX_W{1'b0}};
         desc_pgsz     <= 3'b000;
         mem_req       <= 1'b0;
         mem_addr16    <= 36'd0;
         rsp_valid     <= 1'b0;
         rsp_hit       <= 1'b0;
         rsp_tte_tag   <= 59'd0;
         rsp_tte_data  <= 43'd0;
         va_r          <= 48'd0;
         ctxt_r        <= 13'd0;
         pid_r         <= 3'd0;
         real_r        <= 1'b0;
      end else begin
         if (cfg_we && cfg_ready) begin
            desc_base16 <= cfg_base16;
            desc_mask   <= cfg_mask;
            desc_pgsz   <= cfg_pgsz;
         end
         case (state)
            S_IDLE: begin
               mem_req   <= 1'b0;
               rsp_valid <= 1'b0;
               if (req_valid && req_ready) begin
                  va_r       <= req_va;
                  ctxt_r     <= req_ctxt;
                  pid_r      <= req_pid;
                  real_r     <= req_real;
                  mem_addr16 <= desc_base16 +
                                {{(36-TSB_IDX_W){1'b0}}, req_index};
                  mem_req    <= 1'b1;
                  state      <= S_MREQ;
               end
            end

            S_MREQ: begin
               if (mem_gnt) begin
                  mem_req <= 1'b0;
                  state   <= S_MWAIT;
               end
            end

            S_MWAIT: begin
               if (mem_rvalid) begin
                  rsp_tte_tag  <= fetched_tag;
                  rsp_tte_data <= mem_data[42:0];
                  rsp_hit      <= fetched_hit;
                  rsp_valid    <= 1'b1;
                  state        <= S_RSP;
               end
            end

            default: begin // S_RSP
               if (rsp_ready) begin
                  rsp_valid <= 1'b0;
                  state     <= S_IDLE;
               end
            end
         endcase
      end
   end

endmodule
