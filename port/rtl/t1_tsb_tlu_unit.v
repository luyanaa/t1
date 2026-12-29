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

   // DTLB hardware fill
   output                dtlb_fill_vld,
   output [5:0]          dtlb_fill_idx,
   output [58:0]         dtlb_fill_tag,
   output [42:0]         dtlb_fill_data,
   input                 dtlb_fill_ready,

   // ITLB hardware fill
   output                itlb_fill_vld,
   output [5:0]          itlb_fill_idx,
   output [58:0]         itlb_fill_tag,
   output [42:0]         itlb_fill_data,
   input                 itlb_fill_ready,

   // status/debug for software wait register (read-only MMIO)
   output [31:0]         tsb_status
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
   reg [5:0]  fill_idx_r;
   reg [5:0]  fill_slot_r;

   // Status/last result.
   reg        last_hit_r;
   reg        last_fallback_r;
   reg        last_side_r;
   reg        last_desc_ok_r;
   reg [2:0]  last_ps_r;
   reg [7:0]  hit_count_r;
   reg [7:0]  fallback_count_r;
   reg [7:0]  miss_count_r;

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

   wire br_req_valid = (ustate == U_DESC) && ps_valid && cfg_valid &&
                       br_desc_supported && br_desc_ready;
   wire br_rsp_ready = (ustate == U_RESP);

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

   assign dtlb_fill_vld  = (ustate == U_FILL) && !side_r;
   assign itlb_fill_vld  = (ustate == U_FILL) &&  side_r;
   assign dtlb_fill_idx  = fill_idx_r;
   assign dtlb_fill_tag  = fill_tag_r;
   assign dtlb_fill_data = fill_data_r;
   assign itlb_fill_idx  = fill_idx_r;
   assign itlb_fill_tag  = fill_tag_r;
   assign itlb_fill_data = fill_data_r;

   wire fill_ready = side_r ? itlb_fill_ready : dtlb_fill_ready;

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
         fill_idx_r <= 6'd0;
         fill_slot_r <= 6'h3f;
         last_hit_r <= 1'b0;
         last_fallback_r <= 1'b0;
         last_side_r <= 1'b0;
         last_desc_ok_r <= 1'b0;
         last_ps_r <= 3'd0;
         hit_count_r <= 8'd0;
         fallback_count_r <= 8'd0;
         miss_count_r <= 8'd0;
      end else begin
         // Capture a new miss only when no walk is outstanding.
         if (ustate == U_IDLE) begin
            busy_r <= 1'b0;
            if (dmmu_miss_g || immu_miss_m) begin
               busy_r <= 1'b1;
               last_hit_r <= 1'b0;
               last_fallback_r <= 1'b0;
               miss_count_r <= miss_count_r + 8'd1;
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
               end
               last_side_r <= dmmu_miss_g ? 1'b0 : 1'b1;
               last_desc_ok_r <= 1'b0;
               last_ps_r <= 3'd0;
               ustate <= U_DESC;
            end
         end else if (ustate == U_DESC) begin
            if (!ps_valid || !cfg_valid || cur_split) begin
               // Try ps1 after ps0; otherwise fall back to software trap.
               if (ps_r) begin
                  ps_r <= 1'b0;
               end else begin
                  last_fallback_r <= 1'b1;
                  fallback_count_r <= fallback_count_r + 8'd1;
                  busy_r <= 1'b0;
                  ustate <= U_IDLE;
               end
            end else if (!br_desc_supported) begin
               // Unsupported descriptor size for this ps.
               if (ps_r) begin
                  ps_r <= 1'b0;
               end else begin
                  last_fallback_r <= 1'b1;
                  fallback_count_r <= fallback_count_r + 8'd1;
                  busy_r <= 1'b0;
                  ustate <= U_IDLE;
               end
            end else if (br_req_valid && br_req_ready) begin
               last_desc_ok_r <= 1'b1;
               last_ps_r <= {2'b00, ps_r};
               ustate <= U_RESP;
            end
         end else if (ustate == U_RESP) begin
            if (br_rsp_valid) begin
               if (br_rsp_hit) begin
                  fill_tag_r  <= br_rsp_tte_tag;
                  fill_data_r <= br_rsp_tte_data;
                  fill_idx_r  <= fill_slot_r;
                  ustate <= U_FILL;
               end else begin
                  if (ps_r) begin
                     ps_r <= 1'b0;
                     ustate <= U_DESC;
                  end else begin
                     last_fallback_r <= 1'b1;
                     fallback_count_r <= fallback_count_r + 8'd1;
                     busy_r <= 1'b0;
                     ustate <= U_IDLE;
                  end
               end
            end
         end else begin // U_FILL
            if (fill_ready) begin
               last_hit_r <= 1'b1;
               if (hit_count_r != 8'hff)
                  hit_count_r <= hit_count_r + 8'd1;
               fill_slot_r <= fill_slot_r - 6'd1;
               busy_r <= 1'b0;
               ustate <= U_IDLE;
            end
         end
      end
   end

   assign tsb_status = {miss_count_r, fallback_count_r, hit_count_r,
                        3'b000, last_desc_ok_r, last_side_r,
                        last_fallback_r, last_hit_r, busy_r};

endmodule
