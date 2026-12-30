// =====================================================================
// port/rtl/t1_tsb_l2_target.v - PCX target for TSB TTE reads on the
// SoC L2/sctag channel (FBID 1).
//
// Accepts a PCX LOAD packet from t1_tsb_pcx_requester, issues one
// 64-byte-line read on the t1_axi_mem channel-0 sctag interface using
// FBID 1, captures the four returned 16-byte chunks, and returns a CPX
// RET_LOAD packet carrying the requested 16-byte TTE.  Single
// outstanding; the sctag arbiter in t1_soc_top allows this read to use
// idle cycles of the channel-0 sctag request port.
// =====================================================================
module t1_tsb_l2_target (
   input              clk,
   input              rst_l,

   // PCX request side
   input  [4:0]       pcx_req_pq,
   input              pcx_atom_pq,
   input  [123:0]     pcx_data_pa,
   output reg [4:0]   pcx_grant_px,

   // CPX response side
   output reg         cpx_rdy,
   output reg [144:0] cpx_data,

   // sctag client (channel-0 L2 read, FBID 1)
   output reg         l2_rd_req,
   input              l2_rd_gnt,
   output reg [39:5]  l2_rd_addr,
   input              l2_rd_ack,
   input              l2_data_vld,
   input  [1:0]       l2_chunk_id,
   input  [127:0]     l2_data_corr,
   input              l2_mecc,
   input              l2_secc
);

   localparam [3:0] RET_LOAD = 4'b0000;

   localparam [2:0] T_IDLE = 3'd0,
                    T_CAP  = 3'd1,
                    T_REQ  = 3'd2,
                    T_ACK  = 3'd3,
                    T_DATA = 3'd4,
                    T_RSP  = 3'd5;

   reg [2:0] state;
   reg       cap_en_q;
   reg [4:0] cap_lane_q;
   reg [39:0] req_pa;
   reg [511:0] line_buf;
   reg [2:0]  beats;
   reg        mecc_r, secc_r;

   wire       req_any = |pcx_req_pq;
   wire [4:0] req_lane = pcx_req_pq;

   wire [4:0]  p_rq   = pcx_data_pa[122:118];
   wire [39:0] p_addr = pcx_data_pa[103:64];

   function [127:0] chunk128;
      input [511:0] l;
      input [1:0]   c;
      begin
         case (c)
            2'd0: chunk128 = l[511:384];
            2'd1: chunk128 = l[383:256];
            2'd2: chunk128 = l[255:128];
            default: chunk128 = l[127:0];
         endcase
      end
   endfunction

   function [144:0] load_pkt;
      input [1:0]   err;
      input [127:0] data;
      reg [144:0] p;
      begin
         p = 145'd0;
         p[144]     = 1'b1;
         p[143:140] = RET_LOAD;
         p[138:137] = err;
         p[127:0]   = data;
         load_pkt = p;
      end
   endfunction

   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         state       <= T_IDLE;
         cap_en_q    <= 1'b0;
         cap_lane_q  <= 5'd0;
         req_pa      <= 40'd0;
         line_buf    <= 512'd0;
         beats       <= 3'd0;
         mecc_r      <= 1'b0;
         secc_r      <= 1'b0;
         pcx_grant_px<= 5'd0;
         cpx_rdy     <= 1'b0;
         cpx_data    <= 145'd0;
         l2_rd_req   <= 1'b0;
         l2_rd_addr  <= 35'd0;
      end else begin
         cpx_rdy      <= 1'b0;
         pcx_grant_px <= 5'd0;

         if (req_any && (state == T_IDLE) && !cap_en_q) begin
            cap_en_q   <= 1'b1;
            cap_lane_q <= req_lane;
         end else if (cap_en_q) begin
            // PA cycle: capture the payload for the accepted PQ.
            cap_en_q <= 1'b0;
            if (p_rq == 5'b00000) begin
               req_pa      <= p_addr;
               l2_rd_addr  <= p_addr[39:5];
               l2_rd_req   <= 1'b1;
               pcx_grant_px<= cap_lane_q;
               // Reinitialize all per-transaction state for this LOAD.
               // ECC error bits and beat count must not leak from an
               // earlier TTE read (e.g. A UE followed by a clean B).
               beats       <= 3'd0;
               mecc_r      <= 1'b0;
               secc_r      <= 1'b0;
               line_buf    <= 512'd0;
               state       <= T_REQ;
            end else begin
               // unsupported PCX type: return an error load response.
               beats    <= 3'd0;
               mecc_r   <= 1'b0;
               secc_r   <= 1'b0;
               cpx_data <= load_pkt(2'b10, 128'd0);
               cpx_rdy  <= 1'b1;
               state    <= T_RSP;
            end
         end

         case (state)
            T_IDLE: ;
            T_REQ: begin
               if (l2_rd_gnt) begin
                  l2_rd_req <= 1'b0;
                  state     <= T_ACK;
               end
            end
            T_ACK: begin
               if (l2_rd_ack)
                  state <= T_DATA;
            end
            T_DATA: begin
               if (l2_data_vld) begin
                  case (l2_chunk_id)
                     2'd0: line_buf[511:384] <= l2_data_corr;
                     2'd1: line_buf[383:256] <= l2_data_corr;
                     2'd2: line_buf[255:128] <= l2_data_corr;
                     default: line_buf[127:0] <= l2_data_corr;
                  endcase
                  if (l2_mecc) mecc_r <= 1'b1;
                  if (l2_secc) secc_r <= 1'b1;
                  if (beats == 3'd3) begin
                     beats <= 3'd0;
                     state <= T_RSP;
                  end else begin
                     beats <= beats + 3'd1;
                  end
               end
            end
            T_RSP: begin
               // Return the 16-byte chunk containing req_pa[5:4].
               // The just-captured beat may be chunk id 3; line_buf
               // already includes all beats after the final capture
               // cycle because we enter T_RSP one cycle after edge.
               cpx_data <= load_pkt({mecc_r, secc_r},
                                    chunk128(line_buf, req_pa[5:4]));
               cpx_rdy  <= 1'b1;
               state    <= T_IDLE;
            end
            default: state <= T_IDLE;
         endcase
      end
   end

   wire unused_atom = pcx_atom_pq;

endmodule
