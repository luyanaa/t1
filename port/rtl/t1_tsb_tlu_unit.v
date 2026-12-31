// =====================================================================
// port/rtl/t1_tsb_tlu_unit.v - single-outstanding hardwire TSB miss
// assist wired to the real TLU software TSB/context registers.
//
// Software TSB/context register snoop
// -----------------------------------
// The TLU MRA stores per {thread, zero/nonzero context, I/D} entries of
// {ps0 TSB, ps1 TSB, tag-access, context-config}.  This block mirrors
// the software-programmed ps0/ps1 TSB and context-config fields by
// snooping the actual TLU MRA write port (mra_wr_vld/mra_wr_ptr/
// mra_byte_wen/mra_wdata).  That keeps the descriptor source identical
// to the software MMU registers while the walker can read it on a miss
// without disturbing the shared MRA read port.
//
// On a DMMU or IMMU miss (single outstanding), it selects the matching
// entry and tries ps0, then ps1 (sequential, still single outstanding),
// using the software-configured TSB base/size and context-config page
// size.  Page size is never derived from the miss VA.  Each probe goes
// through t1_tsb_tlu_bridge -> t1_tsb_walker, fetches a T1 sun4r software
// TTE via the external PCX/L2 TTE requester, and on a hit builds the
// STLB hardware tag/data and writes the DTLB or ITLB directly.
//
// Unsupported TSB sizes, missing TSB/cfg programming, or a TTE miss
// complete as fallback (no TLB write) so the normal T1 software trap
// path handles the miss unchanged.
// =====================================================================
module t1_tsb_tlu_unit #(
   parameter integer TSB_IDX_W = 9
) (
   input                 clk,
   input                 rst_l,

   // TLU MRA write-port snoop (software TSB/context registers)
   input                 mra_wr_vld,
   input  [3:0]          mra_wr_ptr,
   input                 mra_ps0_we,
   input                 mra_ps1_we,
   input                 mra_cfg_we,
   input  [47:0]         mra_ps0_data,
   input  [47:0]         mra_ps1_data,
   input  [5:0]          mra_cfg_data,

   // Per-thread MMU state-change / demap / software TLB events
   input  [3:0]          mmu_pctxt_wr,
   input  [3:0]          mmu_sctxt_wr,
   input  [3:0]          mmu_pid_wr,
   input  [3:0]          mmu_rst_evt,
   input                 dtlb_mmu_evt,
   input                 itlb_mmu_evt,

   // D-side miss information (aligned to lsu_tlu_dmmu_miss_g)
   input                 dmmu_miss_g,
   input  [47:0]         dmmu_va_g,
   input  [12:0]         dmmu_ctxt_m,     // M-stage context; delayed here
   input                 dmmu_real_g,
   input  [1:0]          dmmu_tid_g,
   input  [2:0]          lsu_pid_state0,
   input  [2:0]          lsu_pid_state1,
   input  [2:0]          lsu_pid_state2,
   input  [2:0]          lsu_pid_state3,

   // I-side miss information (aligned to ifu_tlu_immu_miss_m)
   input                 immu_miss_m,
   input  [47:0]         immu_va_m,
   input  [12:0]         immu_ctxt_m,
   input                 immu_real_m,
   input  [1:0]          immu_tid_m,

   // TTE memory read interface (to PCX/L2 requester)
   output                mem_req,
   input                 mem_gnt,
   output [35:0]         mem_addr16,
   input                 mem_rvalid,
   input  [63:0]         mem_tag,
   input  [63:0]         mem_data,

   // DTLB hardware fill (victim selection is inside the TLB core)
   output                dtlb_fill_vld,
   output [47:13]        dtlb_fill_va,
   output [58:0]         dtlb_fill_tag,
   output [42:0]         dtlb_fill_data,
   input                 dtlb_fill_ready,
   input                 dtlb_fill_commit,
   input                 dtlb_fill_reject,

   // ITLB hardware fill
   output                itlb_fill_vld,
   output [47:13]        itlb_fill_va,
   output [58:0]         itlb_fill_tag,
   output [42:0]         itlb_fill_data,
   input                 itlb_fill_ready,
   input                 itlb_fill_commit,
   input                 itlb_fill_reject,

   // status/debug for software wait registers (read-only MMIO, 7 words)
   output [223:0]        tsb_status
);

   localparam [1:0] U_IDLE   = 2'd0,
                    U_DESC   = 2'd1,
                    U_RESP   = 2'd2,
                    U_FILL   = 2'd3;

   reg [1:0]  ustate;
   reg        busy_r;

   // Snooped TLU software descriptor shadow: 16 entries indexed by
   // {thread[1:0], nzctxt, iside}; each entry has ps0 TSB, ps1 TSB and
   // context-config.
   reg [47:0] sh_ps0 [0:15];
   reg [47:0] sh_ps1 [0:15];
   reg [5:0]  sh_cfg [0:15];
   reg [15:0] v_ps0;
   reg [15:0] v_ps1;
   reg [15:0] v_cfg;

   // Captured miss request.
   reg [47:0] va_r;
   reg [12:0] ctxt_r;
   reg [2:0]  pid_r;
   reg        real_r;
   reg [1:0]  tid_r;
   reg        side_r;       // 0 = DTLB, 1 = ITLB
   reg [3:0]  entry_r;
   reg        ps_r;         // 1 = ps0, 0 = ps1
   reg [12:0] d_ctxt_q;

   // Captured TTE/fill payload.
   reg [58:0] fill_tag_r;
   reg [42:0] fill_data_r;

   // Per-thread, per-side MMU generation/epoch.  Context changes and
   // descriptor updates bump only the affected thread (context changes
   // affect both sides); demap/software-TLB side events bump all threads
   // on that side because the TLB is core-shared.
   reg [7:0]  epoch_d [0:3];
   reg [7:0]  epoch_i [0:3];
   reg [7:0]  walk_epoch_r;
   reg        cancel_r;

   // Status/last result.
   reg        last_hit_r;
   reg        last_fallback_r;
   reg        last_cancel_r;
   reg        last_side_r;
   reg        last_desc_ok_r;
   reg        last_reject_r;
   reg [2:0]  last_ps_r;
   reg [7:0]  hit_count_r;
   reg [7:0]  fallback_count_r;
   reg [7:0]  miss_count_r;

   // Per-thread completion/ownership status.
   reg [7:0]  miss_cnt_t [0:3];
   reg [7:0]  hit_cnt_t [0:3];
   reg [7:0]  fallback_cnt_t [0:3];
   reg [7:0]  cancel_cnt_t [0:3];
   reg [3:0]  thr_hit;
   reg [3:0]  thr_fallback;
   reg [3:0]  thr_cancel;
   reg [3:0]  thr_desc_ok;
   reg [3:0]  thr_side;
   reg [3:0]  thr_valid;
   reg [3:0]  thr_done_tog;
   // Pending misses are tracked per thread AND per side so that a D-side
   // miss and an I-side miss of the same thread are represented
   // independently; capturing one side must not erase the other side's
   // outstanding request.  Software trap/retry remains authoritative: this
   // is bookkeeping only, with NO hardware request queue and NO
   // starvation-free arbitration promise.
   reg [3:0]  thr_pending_d;   // per-thread D-side pending
   reg [3:0]  thr_pending_i;   // per-thread I-side pending
   reg        owner_valid_r;
   reg        dmmu_miss_q;
   reg        immu_miss_q;
   integer    si;
   integer    rp;

   integer i;
   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         for (i = 0; i < 16; i = i + 1) begin
            sh_ps0[i] <= 48'd0;
            sh_ps1[i] <= 48'd0;
            sh_cfg[i] <= 6'd0;
         end
         v_ps0 <= 16'd0;
         v_ps1 <= 16'd0;
         v_cfg <= 16'd0;
      end else if (mra_wr_vld) begin
         if (mra_ps0_we) begin
            sh_ps0[mra_wr_ptr] <= mra_ps0_data;
            v_ps0[mra_wr_ptr] <= 1'b1;
         end
         if (mra_ps1_we) begin
            sh_ps1[mra_wr_ptr] <= mra_ps1_data;
            v_ps1[mra_wr_ptr] <= 1'b1;
         end
         if (mra_cfg_we) begin
            sh_cfg[mra_wr_ptr] <= mra_cfg_data;
            v_cfg[mra_wr_ptr] <= 1'b1;
         end
      end
   end

   always @(posedge clk or negedge rst_l) begin
      if (!rst_l)
         d_ctxt_q <= 13'd0;
      else
         d_ctxt_q <= dmmu_ctxt_m;
   end

   // Descriptor mux for the currently attempted ps field.
   wire [47:0] cur_ps0 = sh_ps0[entry_r];
   wire [47:0] cur_ps1 = sh_ps1[entry_r];
   wire [5:0]  cur_cfg = sh_cfg[entry_r];
   wire        ps_valid = ps_r ? v_ps0[entry_r] : v_ps1[entry_r];
   wire        cfg_valid = v_cfg[entry_r];
   wire        cur_split = ps_r ? cur_ps0[12] : cur_ps1[12];

   wire [47:13] br_base_w2_d1 = ps_r ? cur_ps0[47:13] : cur_ps1[47:13];
   wire [5:0]   br_ctxt_cfg   = cur_cfg;
   wire         br_tsb_rd_ps0_sel = ps_r;
   wire [3:0]   br_dtsb_size  = cur_ps0[3:0];
   wire [3:0]   br_itsb_size  = cur_ps1[3:0];

   wire         br_req_ready;
   wire         br_rsp_valid;
   wire         br_rsp_hit;
   wire [58:0]  br_rsp_tte_tag;
   wire [42:0]  br_rsp_tte_data;
   wire         br_desc_supported;
   wire         br_desc_ready;
   wire         br_fallback;
   wire         br_mem_req;
   wire [35:0]  br_mem_addr16;

   // Request issue and U_DESC state transition must use the exact same
   // eligibility predicate: split descriptors are skipped before any
   // walker request can be presented, so a walker acceptance can never
   // race a ps0->ps1/fallback state change.
   wire desc_eligible = ps_valid && cfg_valid && !cur_split &&
                        br_desc_supported;
   wire br_req_valid = (ustate == U_DESC) && desc_eligible && br_desc_ready &&
                       !cancel_r && !walk_kill_now;
   wire br_rsp_ready = (ustate == U_RESP);

   // Per-thread MMU epoch update/decode.
   wire [3:0]  ctx_wr_evt = mmu_pctxt_wr | mmu_sctxt_wr;
   wire        mra_desc_we = mra_wr_vld &&
                             (mra_ps0_we | mra_ps1_we | mra_cfg_we);
   wire [3:0]  desc_inc_d = (mra_desc_we && !mra_wr_ptr[0]) ?
                            (4'b0001 << mra_wr_ptr[3:2]) : 4'b0000;
   wire [3:0]  desc_inc_i = (mra_desc_we &&  mra_wr_ptr[0]) ?
                            (4'b0001 << mra_wr_ptr[3:2]) : 4'b0000;
   integer     ep_i;
   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         for (ep_i = 0; ep_i < 4; ep_i = ep_i + 1) begin
            epoch_d[ep_i] <= 8'd0;
            epoch_i[ep_i] <= 8'd0;
         end
      end else begin
         for (ep_i = 0; ep_i < 4; ep_i = ep_i + 1) begin
            epoch_d[ep_i] <= epoch_d[ep_i] +
                             {7'd0, ctx_wr_evt[ep_i]} +
                             {7'd0, mmu_pid_wr[ep_i]} +
                             {7'd0, mmu_rst_evt[ep_i]} +
                             {7'd0, dtlb_mmu_evt} +
                             {7'd0, desc_inc_d[ep_i]};
            epoch_i[ep_i] <= epoch_i[ep_i] +
                             {7'd0, ctx_wr_evt[ep_i]} +
                             {7'd0, mmu_pid_wr[ep_i]} +
                             {7'd0, mmu_rst_evt[ep_i]} +
                             {7'd0, itlb_mmu_evt} +
                             {7'd0, desc_inc_i[ep_i]};
         end
      end
   end

   wire [7:0] walk_epoch_cur = side_r ? epoch_i[tid_r] : epoch_d[tid_r];
   wire       walk_epoch_mismatch = (walk_epoch_cur != walk_epoch_r);
   wire       walk_side_evt = side_r ? itlb_mmu_evt : dtlb_mmu_evt;
   wire       walk_ctx_evt  = ctx_wr_evt[tid_r];
   wire       walk_desc_evt = mra_desc_we && (mra_wr_ptr[0] == side_r) &&
                              (mra_wr_ptr[3:2] == tid_r);
   wire       walk_pid_evt  = mmu_pid_wr[tid_r];
   wire       walk_rst_evt  = mmu_rst_evt[tid_r];
   wire       walk_kill_now = walk_epoch_mismatch | walk_side_evt |
                              walk_ctx_evt | walk_desc_evt |
                              walk_pid_evt | walk_rst_evt;
   wire       fill_abort = (ustate == U_FILL) && (cancel_r | walk_kill_now);
   // Rising-edge miss detection keeps a held pipeline miss level from
   // setting a false "unaccepted" pending bit after the first capture.
   wire       dmmu_miss_rise = dmmu_miss_g & ~dmmu_miss_q;
   wire       immu_miss_rise = immu_miss_m & ~immu_miss_q;

   t1_tsb_tlu_bridge #(.TSB_IDX_W(TSB_IDX_W)) u_bridge (
      .clk                 (clk),
      .rst_l               (rst_l),
      .tlu_ctxt_cfg_w2     (br_ctxt_cfg),
      .tlu_tsb_rd_ps0_sel  (br_tsb_rd_ps0_sel),
      .tlu_tsb_base_w2_d1  (br_base_w2_d1),
      .tlu_dtsb_size_w2    (br_dtsb_size),
      .tlu_itsb_size_w2    (br_itsb_size),
      .req_valid           (br_req_valid),
      .req_ready           (br_req_ready),
      .req_va              (va_r),
      .req_ctxt            (ctxt_r),
      .req_pid             (pid_r),
      .req_real            (real_r),
      .mem_req             (br_mem_req),
      .mem_gnt             (mem_gnt),
      .mem_addr16          (br_mem_addr16),
      .mem_rvalid          (mem_rvalid),
      .mem_tag             (mem_tag),
      .mem_data            (mem_data),
      .rsp_valid           (br_rsp_valid),
      .rsp_ready           (br_rsp_ready),
      .rsp_hit             (br_rsp_hit),
      .rsp_tte_tag         (br_rsp_tte_tag),
      .rsp_tte_data        (br_rsp_tte_data),
      .desc_supported      (br_desc_supported),
      .desc_ready          (br_desc_ready),
      .fallback            (br_fallback)
   );

   assign mem_req    = br_mem_req;
   assign mem_addr16 = br_mem_addr16;

   assign dtlb_fill_vld  = (ustate == U_FILL) && !side_r && !fill_abort;
   assign itlb_fill_vld  = (ustate == U_FILL) &&  side_r && !fill_abort;
   assign dtlb_fill_va   = va_r[47:13];
   assign itlb_fill_va   = va_r[47:13];
   assign dtlb_fill_tag  = fill_tag_r;
   assign dtlb_fill_data = fill_data_r;
   assign itlb_fill_tag  = fill_tag_r;
   assign itlb_fill_data = fill_data_r;

   wire fill_ready  = side_r ? itlb_fill_ready  : dtlb_fill_ready;
   wire fill_commit = side_r ? itlb_fill_commit : dtlb_fill_commit;
   wire fill_reject = side_r ? itlb_fill_reject : dtlb_fill_reject;

`ifndef SYNTHESIS
   // Fill handshake sanity: while the TLU presents a fill and the target
   // reports ready (with no cancel), the TLB core must classify it as
   // either commit or reject.  This catches fill_ready/sync_reset or
   // software-priority mismatches that would otherwise hang U_FILL.
   always @(posedge clk) begin
      if (rst_l && (ustate == U_FILL) && !fill_abort && fill_ready) begin
         if (!(fill_commit || fill_reject)) begin
            $display("T1_TSB_TLU_UNIT ASSERTION FAIL: fill_ready without commit/reject");
            $finish;
         end
         if (fill_commit && fill_reject) begin
            $display("T1_TSB_TLU_UNIT ASSERTION FAIL: fill_commit and fill_reject both high");
            $finish;
         end
      end
   end
`endif

   function [2:0] sel_pid;
      input [1:0] tid;
      input [2:0] p0, p1, p2, p3;
      begin
         case (tid)
            2'd0: sel_pid = p0;
            2'd1: sel_pid = p1;
            2'd2: sel_pid = p2;
            default: sel_pid = p3;
         endcase
      end
   endfunction

   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         ustate <= U_IDLE;
         busy_r <= 1'b0;
         va_r <= 48'd0;
         ctxt_r <= 13'd0;
         pid_r <= 3'd0;
         real_r <= 1'b0;
         tid_r <= 2'd0;
         side_r <= 1'b0;
         entry_r <= 4'd0;
         ps_r <= 1'b1;
         fill_tag_r <= 59'd0;
         fill_data_r <= 43'd0;
         walk_epoch_r <= 8'd0;
         cancel_r <= 1'b0;
         last_hit_r <= 1'b0;
         last_fallback_r <= 1'b0;
         last_cancel_r <= 1'b0;
         last_side_r <= 1'b0;
         last_desc_ok_r <= 1'b0;
         last_reject_r <= 1'b0;
         last_ps_r <= 3'd0;
         hit_count_r <= 8'd0;
         fallback_count_r <= 8'd0;
         miss_count_r <= 8'd0;
         for (si = 0; si < 4; si = si + 1) begin
            miss_cnt_t[si] <= 8'd0;
            hit_cnt_t[si] <= 8'd0;
            fallback_cnt_t[si] <= 8'd0;
            cancel_cnt_t[si] <= 8'd0;
         end
         thr_hit <= 4'd0;
         thr_fallback <= 4'd0;
         thr_cancel <= 4'd0;
         thr_desc_ok <= 4'd0;
         thr_side <= 4'd0;
         thr_valid <= 4'd0;
         thr_done_tog <= 4'd0;
         thr_pending_d <= 4'd0;
         thr_pending_i <= 4'd0;
         owner_valid_r <= 1'b0;
         dmmu_miss_q <= 1'b0;
         immu_miss_q <= 1'b0;
      end else begin
         dmmu_miss_q <= dmmu_miss_g;
         immu_miss_q <= immu_miss_m;
         // Capture a new miss only when no walk is outstanding.
         if (ustate == U_IDLE) begin
            busy_r <= 1'b0;
            cancel_r <= 1'b0;
            if (dmmu_miss_g || immu_miss_m) begin
               busy_r <= 1'b1;
               last_hit_r <= 1'b0;
               last_fallback_r <= 1'b0;
               last_cancel_r <= 1'b0;
               last_reject_r <= 1'b0;
               miss_count_r <= miss_count_r + 8'd1;
               owner_valid_r <= 1'b1;
               ps_r <= 1'b1;
               if (dmmu_miss_g) begin
                  side_r  <= 1'b0;
                  va_r    <= dmmu_va_g;
                  ctxt_r  <= d_ctxt_q;
                  tid_r   <= dmmu_tid_g;
                  pid_r   <= sel_pid(dmmu_tid_g, lsu_pid_state0,
                                     lsu_pid_state1, lsu_pid_state2,
                                     lsu_pid_state3);
                  real_r  <= dmmu_real_g;
                  entry_r <= {dmmu_tid_g, (d_ctxt_q != 13'd0), 1'b0};
                  walk_epoch_r <= epoch_d[dmmu_tid_g];
                  // Capturing the D-side request clears only D-side
                  // pending for that thread; any I-side pending stays.
                  thr_pending_d[dmmu_tid_g] <= 1'b0;
                  miss_cnt_t[dmmu_tid_g] <= miss_cnt_t[dmmu_tid_g] + 8'd1;
                  thr_valid[dmmu_tid_g] <= 1'b1;
                  thr_hit[dmmu_tid_g] <= 1'b0;
                  thr_fallback[dmmu_tid_g] <= 1'b0;
                  thr_cancel[dmmu_tid_g] <= 1'b0;
                  thr_desc_ok[dmmu_tid_g] <= 1'b0;
                  thr_side[dmmu_tid_g] <= 1'b0;
               end else begin
                  side_r  <= 1'b1;
                  va_r    <= immu_va_m;
                  ctxt_r  <= immu_ctxt_m;
                  tid_r   <= immu_tid_m;
                  pid_r   <= sel_pid(immu_tid_m, lsu_pid_state0,
                                     lsu_pid_state1, lsu_pid_state2,
                                     lsu_pid_state3);
                  real_r  <= immu_real_m;
                  entry_r <= {immu_tid_m, (immu_ctxt_m != 13'd0), 1'b1};
                  walk_epoch_r <= epoch_i[immu_tid_m];
                  // Capturing the I-side request clears only I-side
                  // pending for that thread; any D-side pending stays.
                  thr_pending_i[immu_tid_m] <= 1'b0;
                  miss_cnt_t[immu_tid_m] <= miss_cnt_t[immu_tid_m] + 8'd1;
                  thr_valid[immu_tid_m] <= 1'b1;
                  thr_hit[immu_tid_m] <= 1'b0;
                  thr_fallback[immu_tid_m] <= 1'b0;
                  thr_cancel[immu_tid_m] <= 1'b0;
                  thr_desc_ok[immu_tid_m] <= 1'b0;
                  thr_side[immu_tid_m] <= 1'b1;
               end
               last_side_r <= dmmu_miss_g ? 1'b0 : 1'b1;
               last_desc_ok_r <= 1'b0;
               last_ps_r <= 3'd0;
               if (dmmu_miss_g && immu_miss_m)
                  thr_pending_i[immu_tid_m] <= 1'b1;
               ustate <= U_DESC;
            end
         end else if (ustate == U_DESC) begin
            if (walk_kill_now) begin
               // Demap/context/descriptor change before a walk launches:
               // abandon and let the software trap path handle the miss.
               last_fallback_r <= 1'b1;
               last_cancel_r <= 1'b1;
               last_reject_r <= 1'b0;
               fallback_count_r <= fallback_count_r + 8'd1;
               fallback_cnt_t[tid_r] <= fallback_cnt_t[tid_r] + 8'd1;
               cancel_cnt_t[tid_r] <= cancel_cnt_t[tid_r] + 8'd1;
               thr_fallback[tid_r] <= 1'b1;
               thr_hit[tid_r] <= 1'b0;
               thr_cancel[tid_r] <= 1'b1;
               thr_side[tid_r] <= side_r;
               thr_done_tog[tid_r] <= ~thr_done_tog[tid_r];
               busy_r <= 1'b0;
               ustate <= U_IDLE;
            end else if (!desc_eligible) begin
               // Missing/split descriptor or unsupported size/page size:
               // try ps1 after ps0, otherwise fall back to software.
               if (ps_r) begin
                  ps_r <= 1'b0;
               end else begin
                  last_fallback_r <= 1'b1;
                  last_cancel_r <= 1'b0;
                  last_reject_r <= 1'b0;
                  fallback_count_r <= fallback_count_r + 8'd1;
                  fallback_cnt_t[tid_r] <= fallback_cnt_t[tid_r] + 8'd1;
                  thr_fallback[tid_r] <= 1'b1;
                  thr_hit[tid_r] <= 1'b0;
                  thr_cancel[tid_r] <= 1'b0;
                  thr_side[tid_r] <= side_r;
                  thr_done_tog[tid_r] <= ~thr_done_tog[tid_r];
                  busy_r <= 1'b0;
                  ustate <= U_IDLE;
               end
            end else if (br_req_valid && br_req_ready) begin
               last_desc_ok_r <= 1'b1;
               thr_desc_ok[tid_r] <= 1'b1;
               last_ps_r <= ps_r ? 3'd1 : 3'd2; // 1=ps0, 2=ps1
               ustate <= U_RESP;
            end
         end else if (ustate == U_RESP) begin
            // Once a walker request is accepted we must drain its response
            // before returning to idle; a kill only suppresses the fill.
            if (walk_kill_now)
               cancel_r <= 1'b1;
            if (br_rsp_valid) begin
               if (walk_kill_now || cancel_r) begin
                  last_fallback_r <= 1'b1;
                  last_cancel_r <= 1'b1;
                  last_reject_r <= 1'b0;
                  fallback_count_r <= fallback_count_r + 8'd1;
                  fallback_cnt_t[tid_r] <= fallback_cnt_t[tid_r] + 8'd1;
                  cancel_cnt_t[tid_r] <= cancel_cnt_t[tid_r] + 8'd1;
                  thr_fallback[tid_r] <= 1'b1;
                  thr_hit[tid_r] <= 1'b0;
                  thr_cancel[tid_r] <= 1'b1;
                  thr_side[tid_r] <= side_r;
                  thr_done_tog[tid_r] <= ~thr_done_tog[tid_r];
                  busy_r <= 1'b0;
                  ustate <= U_IDLE;
               end else if (br_rsp_hit) begin
                  fill_tag_r  <= br_rsp_tte_tag;
                  fill_data_r <= br_rsp_tte_data;
                  ustate <= U_FILL;
               end else if (ps_r) begin
                  ps_r <= 1'b0;
                  ustate <= U_DESC;
               end else begin
                  last_fallback_r <= 1'b1;
                  last_cancel_r <= 1'b0;
                  last_reject_r <= 1'b0;
                  fallback_count_r <= fallback_count_r + 8'd1;
                  fallback_cnt_t[tid_r] <= fallback_cnt_t[tid_r] + 8'd1;
                  thr_fallback[tid_r] <= 1'b1;
                  thr_hit[tid_r] <= 1'b0;
                  thr_cancel[tid_r] <= 1'b0;
                  thr_side[tid_r] <= side_r;
                  thr_done_tog[tid_r] <= ~thr_done_tog[tid_r];
                  busy_r <= 1'b0;
                  ustate <= U_IDLE;
               end
            end
         end else begin // U_FILL
            if (fill_abort) begin
               last_fallback_r <= 1'b1;
               last_cancel_r <= 1'b1;
               last_reject_r <= 1'b0;
               fallback_count_r <= fallback_count_r + 8'd1;
               fallback_cnt_t[tid_r] <= fallback_cnt_t[tid_r] + 8'd1;
               cancel_cnt_t[tid_r] <= cancel_cnt_t[tid_r] + 8'd1;
               thr_fallback[tid_r] <= 1'b1;
               thr_hit[tid_r] <= 1'b0;
               thr_cancel[tid_r] <= 1'b1;
               thr_side[tid_r] <= side_r;
               thr_done_tog[tid_r] <= ~thr_done_tog[tid_r];
               busy_r <= 1'b0;
               ustate <= U_IDLE;
            end else if (fill_reject && fill_ready) begin
               last_hit_r <= 1'b0;
               last_fallback_r <= 1'b1;
               last_cancel_r <= 1'b0;
               last_reject_r <= 1'b1;
               fallback_count_r <= fallback_count_r + 8'd1;
               fallback_cnt_t[tid_r] <= fallback_cnt_t[tid_r] + 8'd1;
               thr_fallback[tid_r] <= 1'b1;
               thr_hit[tid_r] <= 1'b0;
               thr_cancel[tid_r] <= 1'b0;
               thr_side[tid_r] <= side_r;
               thr_done_tog[tid_r] <= ~thr_done_tog[tid_r];
               busy_r <= 1'b0;
               ustate <= U_IDLE;
            end else if (fill_commit && fill_ready) begin
               last_hit_r <= 1'b1;
               last_cancel_r <= 1'b0;
               last_reject_r <= 1'b0;
               if (hit_count_r != 8'hff)
                  hit_count_r <= hit_count_r + 8'd1;
               if (hit_cnt_t[tid_r] != 8'hff)
                  hit_cnt_t[tid_r] <= hit_cnt_t[tid_r] + 8'd1;
               thr_hit[tid_r] <= 1'b1;
               thr_fallback[tid_r] <= 1'b0;
               thr_cancel[tid_r] <= 1'b0;
               thr_side[tid_r] <= side_r;
               thr_done_tog[tid_r] <= ~thr_done_tog[tid_r];
               busy_r <= 1'b0;
               ustate <= U_IDLE;
            end
         end
      end
      // Track per-thread, per-side misses observed while the single walker
      // is busy; that side's pending clears when that thread's miss is
      // accepted in U_IDLE.  Only a new miss rising edge counts, not a held
      // pipeline miss level.  A thread reset (mmu_rst_evt) kills that
      // thread's in-flight walk (walk_rst_evt -> walk_kill_now) and must
      // also drop that thread's pending bookkeeping, so a stale pending bit
      // can never make a dead request look outstanding; the other threads'
      // pending bits are untouched.  The clear is last so it wins for that
      // thread.
      if (ustate != U_IDLE) begin
         if (dmmu_miss_rise)
            thr_pending_d[dmmu_tid_g] <= 1'b1;
         if (immu_miss_rise)
            thr_pending_i[immu_tid_m] <= 1'b1;
      end
      // Explicit thread-reset pending cleanup.  A thread reset has no new
      // miss for that thread to accept in the same cycle, so this clear
      // unconditionally wins for the reset thread.
      for (rp = 0; rp < 4; rp = rp + 1) begin
         if (mmu_rst_evt[rp]) begin
            thr_pending_d[rp] <= 1'b0;
            thr_pending_i[rp] <= 1'b0;
         end
      end
   end

   wire [31:0] status_word0 = {miss_count_r, fallback_count_r, hit_count_r,
                               2'b00, last_cancel_r, last_desc_ok_r,
                               last_side_r, last_fallback_r, last_hit_r,
                               busy_r};
   wire [3:0] active_owner_mask = busy_r ? (4'b0001 << tid_r) : 4'b0000;
   wire [3:0] last_owner_mask = owner_valid_r ? (4'b0001 << tid_r) : 4'b0000;
   // tsb_status[51:48] stays backward compatible with the per-thread
   // "any side pending" summary; the per-side detail lives in the
   // previously-unused bits [60:57] (I) and [56:53] (D).
   wire [31:0] status_word1 = {3'd0, thr_pending_i[3:0], thr_pending_d[3:0],
                               last_reject_r,
                               (thr_pending_d | thr_pending_i),
                               last_owner_mask, active_owner_mask,
                               last_ps_r, cancel_r, side_r, tid_r, busy_r};
   wire [7:0] thr_flags0 = {thr_valid[0], thr_done_tog[0],
                            (busy_r && (tid_r == 2'd0)), thr_side[0],
                            thr_desc_ok[0], thr_cancel[0],
                            thr_fallback[0], thr_hit[0]};
   wire [7:0] thr_flags1 = {thr_valid[1], thr_done_tog[1],
                            (busy_r && (tid_r == 2'd1)), thr_side[1],
                            thr_desc_ok[1], thr_cancel[1],
                            thr_fallback[1], thr_hit[1]};
   wire [7:0] thr_flags2 = {thr_valid[2], thr_done_tog[2],
                            (busy_r && (tid_r == 2'd2)), thr_side[2],
                            thr_desc_ok[2], thr_cancel[2],
                            thr_fallback[2], thr_hit[2]};
   wire [7:0] thr_flags3 = {thr_valid[3], thr_done_tog[3],
                            (busy_r && (tid_r == 2'd3)), thr_side[3],
                            thr_desc_ok[3], thr_cancel[3],
                            thr_fallback[3], thr_hit[3]};
   wire [31:0] status_word2 = {thr_flags3, thr_flags2,
                               thr_flags1, thr_flags0};
   wire [31:0] status_word3 = {miss_cnt_t[3], miss_cnt_t[2],
                               miss_cnt_t[1], miss_cnt_t[0]};
   wire [31:0] status_word4 = {hit_cnt_t[3], hit_cnt_t[2],
                               hit_cnt_t[1], hit_cnt_t[0]};
   wire [31:0] status_word5 = {fallback_cnt_t[3], fallback_cnt_t[2],
                               fallback_cnt_t[1], fallback_cnt_t[0]};
   wire [31:0] status_word6 = {cancel_cnt_t[3], cancel_cnt_t[2],
                               cancel_cnt_t[1], cancel_cnt_t[0]};

   assign tsb_status = {status_word6, status_word5, status_word4,
                        status_word3, status_word2, status_word1,
                        status_word0};

endmodule
