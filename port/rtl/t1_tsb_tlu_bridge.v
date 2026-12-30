// =====================================================================
// port/rtl/t1_tsb_tlu_bridge.v - single-outstanding TLU-facing TSB
// descriptor bridge for t1_tsb_walker (first integration step).
//
// Wires the existing TLU software-configured TSB/context registers into
// t1_tsb_walker's descriptor interface:
//   * base:   tlu_tsb_base_w2_d1[39:13] -> walker cfg_base16 = PA[39:4]
//   * page:   tlu_ctxt_cfg_w2[2:0] when tlu_tsb_rd_ps0_sel, else [5:3]
//             (same selection as tlu_mmu_ctl's tsb_page_size_g)
//   * size:   tlu_dtsb_size_w2 when tlu_tsb_rd_ps0_sel, else
//             tlu_itsb_size_w2 (same selection as tlu_mmu_ctl's tsb_size).
//             T1 TSB size N means 2^(9+N) 16-byte entries; the bridge
//             derives the walker index mask when 9+N <= TSB_IDX_W.
//             For larger TSBs desc_supported=0 and a pending request is
//             not issued (caller falls back to the software trap path).
//   * context config page size is used exactly as supplied; it is never
//     inferred from the miss VA.  Reserved encodings outside the T1
//     subset (8K/64K/4M/256M) make desc_supported=0 so the caller falls
//     back to the software trap path rather than indexing as 8K.
//
// Descriptor updates are propagated only while the walker is idle and a
// request is held off until the new descriptor has been latched.  The
// block is deliberately one-outstanding: one miss request at a time,
// matching the original T1 software-MMU behavior selected for the first
// integration stage.  It is not yet instantiated inside sparc/tlu.v;
// this module is the ready-to-wire TLU descriptor + walker bridge.
// =====================================================================
module t1_tsb_tlu_bridge #(
   parameter integer TSB_IDX_W = 9
) (
   input              clk,
   input              rst_l,

   // TLU software-configured descriptor sources (existing TLU signals)
   input  [5:0]       tlu_ctxt_cfg_w2,
   input              tlu_tsb_rd_ps0_sel,
   input  [47:13]     tlu_tsb_base_w2_d1,
   input  [3:0]       tlu_dtsb_size_w2,
   input  [3:0]       tlu_itsb_size_w2,

   // single-outstanding miss request (valid/ready; TLU/LSU side)
   input              req_valid,
   output             req_ready,
   input  [47:0]      req_va,
   input  [12:0]      req_ctxt,
   input  [2:0]       req_pid,
   input              req_real,

   // TTE memory read interface
   output             mem_req,
   input              mem_gnt,
   output [35:0]      mem_addr16,
   input              mem_rvalid,
   input  [63:0]      mem_tag,
   input  [63:0]      mem_data,

   // refill result
   output             rsp_valid,
   input              rsp_ready,
   output             rsp_hit,
   output [58:0]      rsp_tte_tag,
   output [42:0]      rsp_tte_data,

   // descriptor status / fallback indicator
   output             desc_supported,
   output             desc_ready,
   output             fallback
);

   wire [2:0]  tlu_pgsz =
      tlu_tsb_rd_ps0_sel ? tlu_ctxt_cfg_w2[2:0] : tlu_ctxt_cfg_w2[5:3];
   wire [3:0]  tlu_tsb_size =
      tlu_tsb_rd_ps0_sel ? tlu_dtsb_size_w2 : tlu_itsb_size_w2;
   wire [35:0] tlu_base16 = {tlu_tsb_base_w2_d1[39:13], 9'b0};

   // T1 TSB size N = 2^(9+N) 16-byte entries; index width = 9+N.
   wire [4:0]  t1_index_bits = 5'd9 + {1'b0, tlu_tsb_size};
   wire [31:0] tlu_mask32 = (32'h1 << t1_index_bits) - 32'h1;
   wire [TSB_IDX_W-1:0] tlu_mask = tlu_mask32[TSB_IDX_W-1:0];
   // Reject unsupported descriptor page sizes (e.g. 512K=010) as
   // unsupported so the TLU unit falls back instead of silently using
   // the 8K index shift.
   wire tlu_pgsz_ok = (tlu_pgsz == 3'b000) || (tlu_pgsz == 3'b001) ||
                      (tlu_pgsz == 3'b011) || (tlu_pgsz == 3'b101);
   assign desc_supported = (t1_index_bits <= TSB_IDX_W) && tlu_pgsz_ok;

   // Shadow of the last descriptor accepted by the walker.
   reg [35:0]          loaded_base16;
   reg [TSB_IDX_W-1:0] loaded_mask;
   reg [2:0]           loaded_pgsz;
   reg                 loaded_valid;
   wire desc_diff = !loaded_valid ||
                    (loaded_base16 != tlu_base16) ||
                    (loaded_mask != tlu_mask) ||
                    (loaded_pgsz != tlu_pgsz);
   assign desc_ready = loaded_valid && !desc_diff && desc_supported;

   // Walker descriptor update is issued only for supported descriptors
   // and held off until the walker is idle (cfg_ready handshake).
   wire walker_cfg_we = desc_supported && desc_diff;
   wire walker_cfg_ready;
   wire walker_req_ready;
   wire walker_req_valid = req_valid && desc_supported && !desc_diff;

   // Do not accept a miss request until the current descriptor is loaded
   // in the walker; unsupported descriptors fall back to software.
   assign req_ready = walker_req_ready && desc_supported && !desc_diff;
   assign fallback  = req_valid && !desc_supported;

   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         loaded_base16 <= 36'd0;
         loaded_mask   <= {TSB_IDX_W{1'b0}};
         loaded_pgsz   <= 3'b000;
         loaded_valid  <= 1'b0;
      end else if (walker_cfg_we && walker_cfg_ready) begin
         loaded_base16 <= tlu_base16;
         loaded_mask   <= tlu_mask;
         loaded_pgsz   <= tlu_pgsz;
         loaded_valid  <= 1'b1;
      end
   end

   t1_tsb_walker #(.TSB_IDX_W(TSB_IDX_W)) u_walker (
      .clk       (clk),
      .rst_l     (rst_l),
      .cfg_we    (walker_cfg_we),
      .cfg_ready (walker_cfg_ready),
      .cfg_base16(tlu_base16),
      .cfg_mask  (tlu_mask),
      .cfg_pgsz  (tlu_pgsz),
      .req_valid (walker_req_valid),
      .req_ready (walker_req_ready),
      .req_va    (req_va),
      .req_ctxt  (req_ctxt),
      .req_pid   (req_pid),
      .req_real  (req_real),
      .mem_req   (mem_req),
      .mem_gnt   (mem_gnt),
      .mem_addr16(mem_addr16),
      .mem_rvalid(mem_rvalid),
      .mem_tag   (mem_tag),
      .mem_data  (mem_data),
      .rsp_valid (rsp_valid),
      .rsp_ready (rsp_ready),
      .rsp_hit   (rsp_hit),
      .rsp_tte_tag(rsp_tte_tag),
      .rsp_tte_data(rsp_tte_data)
   );

endmodule
