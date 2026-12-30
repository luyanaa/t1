// Formal protocol/descriptor harness for port/rtl/t1_tsb_tlu_bridge.v.
// Exercises arbitrary descriptor/config changes, request holds, memory
// backpressure and response backpressure.  Checks that unsupported
// descriptors never launch/accept a walk, that only ready descriptors
// accept requests, and that the walker address corresponds to the
// descriptor active at acceptance.
`default_nettype none

module t1_tsb_tlu_bridge_formal (
   input  wire        clk,
   input  wire        rst_l,
   input  wire [5:0]  tlu_ctxt_cfg_w2,
   input  wire        tlu_tsb_rd_ps0_sel,
   input  wire [47:13] tlu_tsb_base_w2_d1,
   input  wire [3:0]  tlu_dtsb_size_w2,
   input  wire [3:0]  tlu_itsb_size_w2,
   input  wire        req_valid,
   input  wire [47:0] req_va,
   input  wire [12:0] req_ctxt,
   input  wire [2:0]  req_pid,
   input  wire        req_real,
   input  wire        mem_gnt,
   input  wire        mem_rvalid,
   input  wire [63:0] mem_tag,
   input  wire [63:0] mem_data,
   input  wire        rsp_ready
);

   wire        req_ready;
   wire        mem_req;
   wire [35:0] mem_addr16;
   wire        rsp_valid;
   wire        rsp_hit;
   wire [58:0] rsp_tte_tag;
   wire [42:0] rsp_tte_data;
   wire        desc_supported;
   wire        desc_ready;
   wire        fallback;

   t1_tsb_tlu_bridge #(.TSB_IDX_W(9)) dut (
      .clk(clk), .rst_l(rst_l),
      .tlu_ctxt_cfg_w2(tlu_ctxt_cfg_w2),
      .tlu_tsb_rd_ps0_sel(tlu_tsb_rd_ps0_sel),
      .tlu_tsb_base_w2_d1(tlu_tsb_base_w2_d1),
      .tlu_dtsb_size_w2(tlu_dtsb_size_w2),
      .tlu_itsb_size_w2(tlu_itsb_size_w2),
      .req_valid(req_valid), .req_ready(req_ready),
      .req_va(req_va), .req_ctxt(req_ctxt), .req_pid(req_pid),
      .req_real(req_real),
      .mem_req(mem_req), .mem_gnt(mem_gnt), .mem_addr16(mem_addr16),
      .mem_rvalid(mem_rvalid), .mem_tag(mem_tag), .mem_data(mem_data),
      .rsp_valid(rsp_valid), .rsp_ready(rsp_ready), .rsp_hit(rsp_hit),
      .rsp_tte_tag(rsp_tte_tag), .rsp_tte_data(rsp_tte_data),
      .desc_supported(desc_supported), .desc_ready(desc_ready),
      .fallback(fallback)
   );

   wire [2:0] ext_pgsz = tlu_tsb_rd_ps0_sel ? tlu_ctxt_cfg_w2[2:0] :
                                             tlu_ctxt_cfg_w2[5:3];
   wire [3:0] ext_size = tlu_tsb_rd_ps0_sel ? tlu_dtsb_size_w2 :
                                              tlu_itsb_size_w2;
   wire ext_pgsz_ok = (ext_pgsz == 3'b000) || (ext_pgsz == 3'b001) ||
                      (ext_pgsz == 3'b011) || (ext_pgsz == 3'b101);
   wire ext_supported = (ext_size == 4'd0) && ext_pgsz_ok;

   function [8:0] va_index;
      input [2:0]  pgsz;
      input [47:0] va;
      begin
         case (pgsz)
            3'b001:  va_index = va[24:16];
            3'b011:  va_index = va[30:22];
            3'b101:  va_index = va[36:28];
            default: va_index = va[21:13];
         endcase
      end
   endfunction

   localparam [1:0] S_IDLE = 2'd0, S_MREQ = 2'd1,
                    S_MWAIT = 2'd2, S_RSP = 2'd3;

   reg [1:0]  fstate;
   reg [3:0]  f_past_valid = 4'd0;
   reg [35:0] exp_addr;
   reg        acc_valid;

   always @(posedge clk) begin
      if (f_past_valid != 4'hf)
         f_past_valid <= f_past_valid + 4'd1;

      if (!rst_l) begin
         fstate    <= S_IDLE;
         exp_addr  <= 36'd0;
         acc_valid <= 1'b0;
      end else begin
         case (fstate)
            S_IDLE: if (req_valid && req_ready) fstate <= S_MREQ;
            S_MREQ: if (mem_gnt)                fstate <= S_MWAIT;
            S_MWAIT: if (mem_rvalid)            fstate <= S_RSP;
            default: if (rsp_ready)             fstate <= S_IDLE;
         endcase
         if (fstate == S_IDLE && req_valid && req_ready) begin
            exp_addr <= {tlu_tsb_base_w2_d1[39:13], 9'b0} +
                        ({27'd0, va_index(ext_pgsz, req_va)} & 36'h1ff);
            acc_valid <= 1'b1;
         end
      end
   end

   always @(posedge clk) begin
      if (f_past_valid == 4'd0)
         assume (!rst_l);
      else
         assume (rst_l);
      if (f_past_valid >= 4'd2 && req_valid && !req_ready)
         assume ($stable(req_va) && $stable(req_ctxt) &&
                 $stable(req_pid) && $stable(req_real));
   end

   always @(posedge clk) begin
      if (f_past_valid >= 4'd2 && rst_l) begin
         assert (desc_supported == ext_supported);
         if (desc_ready) assert (desc_supported);
         assert (fallback == (req_valid && !desc_supported));
         if (req_ready) begin
            assert (desc_ready && desc_supported && !fallback);
            assert (fstate == S_IDLE);
         end
         if (!desc_supported) begin
            assert (!desc_ready);
            assert (!req_ready);
         end
         if (mem_req) assert (fstate == S_MREQ);
         if (rsp_valid) assert (fstate == S_RSP);
         assert (!(mem_req && rsp_valid));
         if (fstate == S_MREQ && acc_valid)
            assert (mem_addr16 == exp_addr);
         if (fstate == S_IDLE && req_valid && !desc_supported) begin
            assert (!mem_req && !rsp_valid && fallback);
         end
      end
   end

endmodule
