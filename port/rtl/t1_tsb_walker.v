// =====================================================================
// port/rtl/t1_tsb_walker.v - synthesizable single-outstanding TSB TLB
// walker (integration version).
//
// Performs one direct-mapped TSB probe for a missing TLB translation,
// parses the T1 sun4r software TTE stored in the TSB (16-byte entry:
// 8-byte TTE tag + 8-byte TTE data), and returns the T1 STLB tag/data
// pair required by the hardware TLB write port (bw_r_tlb/t1mem_tlb_core).
//
// TSB descriptor configuration (software-programmed; page size is NEVER
// inferred from the miss VA):
//   cfg_base16 = TSB physical base in 16-byte units (PA[39:4])
//   cfg_mask   = 2^(9+N)-1 (TSB size N -> 2^(9+N) 16-byte entries)
//   cfg_pgsz   = descriptor page size used for the TSB index:
//                000 = 8 KiB (VA shift 13)
//                001 = 64 KiB (VA shift 16)
//                011 = 4 MiB (VA shift 22)
//                101 = 256 MiB (VA shift 28).
//                Reserved encodings are rejected as unsupported by
//                t1_tsb_tlu_bridge (integrated TLU path -> fallback).
// Descriptor writes are accepted only while idle and no request is
// offered; writes during an outstanding walk are ignored.
//
// Index = T1 TSB pointer formula: (req_va >> page_shift) low TSB_IDX_W
// bits, masked by cfg_mask.  (T1 uses VA page-number bits only; the
// context is matched in the TTE tag, not XORed into the index.)
// TTE address = cfg_base16 + index (16-byte units).
//
// TTE tag word (software TTE tag / tag-access form, big-endian memory):
//   [63:48] sign extension of VA[47]   [47:13] VA[47:13]
//   [12:0]  context
// TTE data word (sun4r software TTE data, big-endian memory):
//   [63] V, [62:61] size[1:0], [60] NFO, [59] IE, [48] size[2],
//   [40:13] PA[40:13], [6] L, [5] CP, [4] CV, [3] E, [2] P, [1] W.
//
// Hit rules match the T1 software fast-miss handler:
//   * TTE data V=1, supported page size (8K/64K/4M/256M)
//   * TTE tag context matches req_ctxt
//   * upper tag bits [63:48] are the canonical sign extension of VA[47]
//   * page-size mask comparison of TTE tag VA vs miss VA
//     (8K: [47:13], 64K: [47:16], 4M: [47:22], 256M: [47:28])
//   * PID / R are supplied by hardware state on the hardware fill
//     (req_pid / req_real) exactly as tlu_mmu_dp builds the STLB tag.
//
// Memory protocol: level mem_req with stable mem_addr16 until mem_gnt;
// then a one-cycle mem_rvalid carrying {mem_tag,mem_data}.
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

   // refill result (STLB hardware tag/data for indexed TLB fill)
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
   wire [TSB_IDX_W-1:0] req_index = va_idx & desc_mask;

   wire idle = (state == S_IDLE);
   // Descriptor writes and miss requests are mutually exclusive on the
   // single-outstanding walker; writes never disturb an in-flight walk.
   assign cfg_ready = idle && !req_valid;
   assign req_ready = idle && !cfg_we;

   // ------------------------------------------------------------------
   // Fetched TTE decode / T1 fast-miss matching
   // ------------------------------------------------------------------
   // Software sun4r TTE data page-size field: {data[48], data[62:61]}
   // 000=8K, 001=64K, 011=4M, 101=256M; 010 (512K) unsupported in RTL.
   wire [2:0] tte_pgsz = {mem_data[48], mem_data[62:61]};
   wire       tte_size_ok = (tte_pgsz == 3'b000) ||
                            (tte_pgsz == 3'b001) ||
                            (tte_pgsz == 3'b011) ||
                            (tte_pgsz == 3'b101);
   wire       tte_v = mem_data[63];

   // TTE tag comparison (T1 fast-miss handler semantics).
   wire tte_canon = (mem_tag[63:48] == {16{va_r[47]}});
   wire tte_ctxt_ok = (mem_tag[12:0] == ctxt_r);
   wire tte_va_ok =
      (tte_pgsz == 3'b000) ? (mem_tag[47:13] == va_r[47:13]) :
      (tte_pgsz == 3'b001) ? (mem_tag[47:16] == va_r[47:16]) :
      (tte_pgsz == 3'b011) ? (mem_tag[47:22] == va_r[47:22]) :
      (tte_pgsz == 3'b101) ? (mem_tag[47:28] == va_r[47:28]) : 1'b0;

   wire fetched_hit = tte_v && tte_size_ok && tte_canon &&
                      tte_ctxt_ok && tte_va_ok;

   // ------------------------------------------------------------------
   // Build STLB hardware tag/data for the TLB write port
   // ------------------------------------------------------------------
   wire v27 = (tte_pgsz == 3'b000) || (tte_pgsz == 3'b001) ||
              (tte_pgsz == 3'b011);
   wire v21 = (tte_pgsz == 3'b000) || (tte_pgsz == 3'b001);
   wire v15 = (tte_pgsz == 3'b000);

   wire [53:0] stlb_tag_b53t0 = {
      va_r[47:28],          // STLB[53:34]
      va_r[27:22],          // STLB[33:28]
      v27,                  // STLB[27]
      tte_v,                // STLB[26] V
      mem_data[6],          // STLB[25] L (sun4r data bit6)
      1'b1,                 // STLB[24] U (must be set on write)
      va_r[21:16],          // STLB[23:18]
      v21,                  // STLB[17]
      va_r[15:13],          // STLB[16:14]
      v15,                  // STLB[13]
      ctxt_r[12:0]          // STLB[12:0]
   };

   wire tag_parity = ^{pid_r[2:0], real_r,
                       stlb_tag_b53t0[53:27], stlb_tag_b53t0[25],
                       stlb_tag_b53t0[23:0]};
   wire [58:0] stlb_tag = {pid_r[2:0], real_r, tag_parity,
                           stlb_tag_b53t0[53:0]};

   wire [41:0] stlb_data_b41t0 = {
      mem_data[39:28],      // STLB[41:30] PA[39:28]
      mem_data[27:22],      // STLB[29:24] PA[27:22]
      ~v27,                 // STLB[23] PA_27_22_SEL
      mem_data[21:16],      // STLB[22:17] PA[21:16]
      ~v21,                 // STLB[16] PA_21_16_SEL
      mem_data[15:13],      // STLB[15:13] PA[15:13]
      ~v15,                 // STLB[12] PA_15_13_SEL
      mem_data[63],         // STLB[11] V
      mem_data[60],         // STLB[10] NFO
      mem_data[59],         // STLB[9]  IE
      mem_data[6],          // STLB[8]  L
      mem_data[5],          // STLB[7]  CP
      mem_data[4],          // STLB[6]  CV
      mem_data[3],          // STLB[5]  E
      mem_data[2],          // STLB[4]  P
      mem_data[1],          // STLB[3]  W
      3'b000                // STLB[2:0] spare
   };
   wire data_parity = ^stlb_data_b41t0;
   wire [42:0] stlb_data = {data_parity, stlb_data_b41t0};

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
                  rsp_tte_tag  <= stlb_tag;
                  rsp_tte_data <= stlb_data;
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
