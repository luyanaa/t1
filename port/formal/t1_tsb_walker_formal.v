// Formal safety/protocol/correctness harness for port/rtl/t1_tsb_walker.v.
// Uses only external ports; shadow FSM, shadow software-configured TSB
// descriptor and registered pre-transition inputs check every protocol
// transition, descriptor gating and the independent match rule.
`default_nettype none

module t1_tsb_walker_formal (
   input  wire        clk,
   input  wire        rst_l,
   input  wire        cfg_we,
   input  wire [35:0] cfg_base16,
   input  wire [8:0]  cfg_mask,
   input  wire [2:0]  cfg_pgsz,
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

   wire        cfg_ready;
   wire        req_ready;
   wire        mem_req;
   wire [35:0] mem_addr16;
   wire        rsp_valid;
   wire        rsp_hit;
   wire [58:0] rsp_tte_tag;
   wire [42:0] rsp_tte_data;

   t1_tsb_walker #(.TSB_IDX_W(9)) dut (
      .clk(clk), .rst_l(rst_l),
      .cfg_we(cfg_we), .cfg_ready(cfg_ready),
      .cfg_base16(cfg_base16), .cfg_mask(cfg_mask), .cfg_pgsz(cfg_pgsz),
      .req_valid(req_valid), .req_ready(req_ready),
      .req_va(req_va), .req_ctxt(req_ctxt), .req_pid(req_pid),
      .req_real(req_real),
      .mem_req(mem_req), .mem_gnt(mem_gnt), .mem_addr16(mem_addr16),
      .mem_rvalid(mem_rvalid), .mem_tag(mem_tag), .mem_data(mem_data),
      .rsp_valid(rsp_valid), .rsp_ready(rsp_ready), .rsp_hit(rsp_hit),
      .rsp_tte_tag(rsp_tte_tag), .rsp_tte_data(rsp_tte_data)
   );

   localparam [1:0] S_IDLE = 2'd0, S_MREQ = 2'd1,
                    S_MWAIT = 2'd2, S_RSP = 2'd3;

   reg [1:0]  fstate;
   reg [3:0]  f_past_valid = 4'd0;

   // Previous-cycle (pre-transition) samples for one-step checks.
   reg [1:0]  p_state;
   reg        p_valid;
   reg        p_req_valid, p_req_ready, p_mem_gnt, p_mem_rvalid, p_rsp_ready;
   reg [35:0] p_mem_addr16;
   reg [58:0] p_rsp_tag;
   reg [42:0] p_rsp_data;
   reg        p_rsp_hit;
   reg [63:0] p_mem_tag;
   reg [63:0] p_mem_data;

   // Captured request fields for independent match check.
   reg [47:0] f_va;
   reg [12:0] f_ctxt;
   reg [2:0]  f_pid;
   reg        f_real;

   // Shadow of the software-programmed TSB descriptor.
   reg [35:0] f_base16;
   reg [8:0]  f_mask;
   reg [2:0]  f_pgsz;

   always @(posedge clk) begin
      if (f_past_valid != 4'hf)
         f_past_valid <= f_past_valid + 4'd1;

      // Shadow protocol FSM (updated from the same handshakes).
      if (!rst_l) begin
         fstate <= S_IDLE;
      end else begin
         case (fstate)
            S_IDLE:  if (req_valid && req_ready) fstate <= S_MREQ;
            S_MREQ:  if (mem_gnt)                fstate <= S_MWAIT;
            S_MWAIT: if (mem_rvalid)             fstate <= S_RSP;
            default: if (rsp_ready)              fstate <= S_IDLE;
         endcase
      end

      if (!rst_l) begin
         f_va <= 48'd0; f_ctxt <= 13'd0; f_pid <= 3'd0; f_real <= 1'b0;
      end else if (fstate == S_IDLE && req_valid && req_ready) begin
         f_va   <= req_va;
         f_ctxt <= req_ctxt;
         f_pid  <= req_pid;
         f_real <= req_real;
      end

      // Shadow descriptor follows accepted cfg writes only.
      if (!rst_l) begin
         f_base16 <= 36'd0;
         f_mask   <= 9'd0;
         f_pgsz   <= 3'b000;
      end else if (cfg_we && cfg_ready) begin
         f_base16 <= cfg_base16;
         f_mask   <= cfg_mask;
         f_pgsz   <= cfg_pgsz;
      end

      // Register pre-transition state/inputs for next-cycle assertions.
      p_state       <= fstate;
      p_valid       <= rst_l;
      p_req_valid   <= req_valid;
      p_req_ready   <= req_ready;
      p_mem_gnt     <= mem_gnt;
      p_mem_rvalid  <= mem_rvalid;
      p_rsp_ready   <= rsp_ready;
      p_mem_addr16  <= mem_addr16;
      p_rsp_tag     <= rsp_tte_tag;
      p_rsp_data    <= rsp_tte_data;
      p_rsp_hit     <= rsp_hit;
      p_mem_tag     <= mem_tag;
      p_mem_data    <= mem_data;
   end

   function [2:0] tte_pgsz;
      input [63:0] data64;
      begin
         tte_pgsz = {data64[48], data64[62:61]};
      end
   endfunction

   function ref_hit;
      input [63:0] tag64;
      input [63:0] data64;
      input [47:0] va;
      input [12:0] ctxt;
      reg [2:0] pgsz;
      reg canon, size_ok, va_ok;
      begin
         pgsz = tte_pgsz(data64);
         canon = (tag64[63:48] == {16{tag64[47]}}) &&
                 (tag64[47] == va[47]);
         size_ok = (pgsz == 3'b000) || (pgsz == 3'b001) ||
                   (pgsz == 3'b011) || (pgsz == 3'b101);
         case (pgsz)
            3'b000: va_ok = (tag64[47:13] == va[47:13]);
            3'b001: va_ok = (tag64[47:16] == va[47:16]);
            3'b011: va_ok = (tag64[47:22] == va[47:22]);
            3'b101: va_ok = (tag64[47:28] == va[47:28]);
            default: va_ok = 1'b0;
         endcase
         ref_hit = data64[63] && size_ok && canon &&
                   (tag64[12:0] == ctxt) && va_ok;
      end
   endfunction

   function [58:0] ref_stlb_tag;
      input [63:0] data64;
      input [47:0] va;
      input [12:0] ctxt;
      input [2:0]  pid;
      input        real_bit;
      reg [2:0] pgsz;
      reg v27, v21, v15;
      reg [53:0] t;
      reg par;
      begin
         pgsz = tte_pgsz(data64);
         v27 = (pgsz == 3'b000) || (pgsz == 3'b001) || (pgsz == 3'b011);
         v21 = (pgsz == 3'b000) || (pgsz == 3'b001);
         v15 = (pgsz == 3'b000);
         t = {va[47:28], va[27:22], v27, data64[63], data64[6],
              1'b1, va[21:16], v21, va[15:13], v15, ctxt};
         par = ^{pid, real_bit, t[53:27], t[25], t[23:0]};
         ref_stlb_tag = {pid, real_bit, par, t};
      end
   endfunction

   function [42:0] ref_stlb_data;
      input [63:0] data64;
      reg [2:0] pgsz;
      reg v27, v21, v15;
      reg [41:0] d;
      reg par;
      begin
         pgsz = tte_pgsz(data64);
         v27 = (pgsz == 3'b000) || (pgsz == 3'b001) || (pgsz == 3'b011);
         v21 = (pgsz == 3'b000) || (pgsz == 3'b001);
         v15 = (pgsz == 3'b000);
         d = {data64[39:28], data64[27:22], ~v27,
              data64[21:16], ~v21,
              data64[15:13], ~v15,
              data64[63], data64[60], data64[59], data64[6],
              data64[5], data64[4], data64[3], data64[2], data64[1],
              3'b000};
         par = ^d;
         ref_stlb_data = {par, d};
      end
   endfunction

   function [8:0] va_index;
      input [2:0]  pgsz;
      input [47:0] va;
      begin
         case (pgsz)
            3'b001:  va_index = va[24:16]; // 64 KiB
            3'b011:  va_index = va[30:22]; // 4 MiB
            3'b101:  va_index = va[36:28]; // 256 MiB
            default: va_index = va[21:13]; // 8 KiB
         endcase
      end
   endfunction

   // Environment assumptions: reset on step 0 only; request payload is
   // held stable while valid && !ready.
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
      if (f_past_valid >= 4'd2 && rst_l && p_valid) begin
         // Current-cycle output encoding follows the shadow FSM.  Config
         // and request valid handshakes are mutually exclusive; config
         // writes are only accepted while idle and no request is offered.
         assert (cfg_ready == (fstate == S_IDLE && !req_valid));
         assert (req_ready == (fstate == S_IDLE && !cfg_we));
         assert (mem_req == (fstate == S_MREQ));
         assert (rsp_valid == (fstate == S_RSP));
         assert (!(mem_req && rsp_valid));

         // Request acceptance -> memory request.
         if (p_state == S_IDLE && p_req_valid && p_req_ready) begin
            assert (fstate == S_MREQ);
            assert (mem_req);
         end
      end
   end

   // The address expectation needs the request inputs and active
   // descriptor sampled at the acceptance edge.
   reg [35:0] f_exp_addr;
   always @(posedge clk) begin
      if (!rst_l)
         f_exp_addr <= 36'd0;
      else if (fstate == S_IDLE && req_valid && req_ready)
         f_exp_addr <= f_base16 +
                       ({27'd0, va_index(f_pgsz, req_va)} &
                        {27'd0, f_mask});
   end

   always @(posedge clk) begin
      if (f_past_valid >= 4'd2 && rst_l && p_valid) begin
         if (p_state == S_IDLE && p_req_valid && p_req_ready) begin
            assert (mem_addr16 == f_exp_addr);
         end
         // Held address/grant transition.
         if (p_state == S_MREQ && !p_mem_gnt) begin
            assert (fstate == S_MREQ);
            assert (mem_req);
            assert (mem_addr16 == p_mem_addr16);
         end
         if (p_state == S_MREQ && p_mem_gnt) begin
            assert (fstate == S_MWAIT);
            assert (!mem_req);
         end
         // Memory response captured into a stable result.
         if (p_state == S_MWAIT && p_mem_rvalid) begin
            assert (fstate == S_RSP);
            assert (rsp_valid);
            assert (rsp_tte_tag == ref_stlb_tag(p_mem_data, f_va,
                                                 f_ctxt, f_pid, f_real));
            assert (rsp_tte_data == ref_stlb_data(p_mem_data));
            assert (rsp_hit == ref_hit(p_mem_tag, p_mem_data, f_va,
                                       f_ctxt));
         end
         if (p_state == S_MWAIT && !p_mem_rvalid) begin
            assert (fstate == S_MWAIT);
            assert (!rsp_valid);
         end
         // Result holds under backpressure and releases on ready.
         if (p_state == S_RSP && !p_rsp_ready) begin
            assert (fstate == S_RSP);
            assert (rsp_valid);
            assert (rsp_hit == p_rsp_hit);
            assert (rsp_tte_tag == p_rsp_tag);
            assert (rsp_tte_data == p_rsp_data);
         end
         if (p_state == S_RSP && p_rsp_ready) begin
            assert (fstate == S_IDLE);
            assert (!rsp_valid);
            assert (req_ready == !cfg_we);
         end
      end
   end
endmodule
`default_nettype wire
