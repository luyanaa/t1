// =====================================================================
// port/rtl/t1_tsb_pcx_requester.v - single-outstanding PCX/CPX TTE
// requester for the hardware TSB walker.
//
// Translates the walker's simple 16-byte TTE memory-read interface into
// one real PCX LOAD request (PCX packet issued in the PQ cycle, payload
// in the following PA cycle) and consumes the CPX RET_LOAD response.
// The request is single outstanding; the PCX lane is bank 0 for this
// first integration (the SoC TSB target accepts the lane explicitly).
// =====================================================================
module t1_tsb_pcx_requester (
   input              clk,
   input              rst_l,

   // walker memory interface (16-byte address units)
   input              mem_req,
   output             mem_gnt,
   input  [35:0]      mem_addr16,
   output reg         mem_rvalid,
   output reg [63:0]  mem_tag,
   output reg [63:0]  mem_data,

   // PCX request (PQ one cycle before PA payload)
   output reg [4:0]   pcx_req_pq,
   output             pcx_atom_pq,
   output reg [123:0] pcx_data_pa,
   input  [4:0]       pcx_grant_px,

   // CPX response
   input              cpx_rdy,
   input  [144:0]     cpx_data
);

   localparam [2:0] S_IDLE = 3'd0,
                    S_PQ   = 3'd1,
                    S_PA   = 3'd2,
                    S_WAIT = 3'd3,
                    S_RSP  = 3'd4;

   reg [2:0]  state;
   reg [35:0] addr16_q;
   reg [123:0] pkt_q;

   assign pcx_atom_pq = 1'b0;

   // Accept the walker request in IDLE.  The walker lives in the core's
   // rclk domain, which is gclk delayed by the cluster header's 10ps
   // clock-tree model, and samples this grant 10ps after the gclk edge
   // that moves us into S_PQ.  Keep the grant asserted through S_PQ so
   // the rclk edge sees it; the walker drops mem_req as soon as it
   // observes the grant.
   assign mem_gnt = ((state == S_IDLE) || (state == S_PQ)) && mem_req;

   wire [39:0] req_pa = {mem_addr16, 4'b0000};

   function [123:0] make_load_pkt;
      input [39:0] pa;
      reg [123:0] p;
      begin
         p = 124'd0;
         p[123]    = 1'b1;          // PCX_VLD
         p[122:118]= 5'b00000;      // RQ_LOAD
         p[117]    = 1'b0;          // cacheable (NC=0)
         p[116:114]= 3'b000;        // cpuid 0
         p[113:112]= 2'b00;         // tid 0 (unused by TSB target)
         p[111:109]= 3'b000;        // buffer id
         p[108:107]= 2'b00;         // packet id / way
         p[106:104]= 3'b111;        // 16B TTE read
         p[103:64] = pa;            // PA[39:0]
         p[63:0]   = 64'd0;
         make_load_pkt = p;
      end
   endfunction

   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         state       <= S_IDLE;
         addr16_q    <= 36'd0;
         pkt_q       <= 124'd0;
         pcx_req_pq  <= 5'b0;
         pcx_data_pa <= 124'd0;
         mem_rvalid  <= 1'b0;
         mem_tag     <= 64'd0;
         mem_data    <= 64'd0;
      end else begin
         pcx_req_pq <= 5'b0;
         mem_rvalid <= 1'b0;
         case (state)
            S_IDLE: begin
               if (mem_req) begin
                  addr16_q <= mem_addr16;
                  pkt_q    <= make_load_pkt(req_pa);
                  state    <= S_PQ;
               end
            end
            S_PQ: begin
               // PQ cycle: one-hot lane 0 request; PA payload follows.
               pcx_req_pq <= 5'b00001;
               pcx_data_pa <= 124'd0;
               state <= S_PA;
            end
            S_PA: begin
               // PA cycle: PCX payload is valid on pcx_data_pa.
               pcx_data_pa <= pkt_q;
               state <= S_WAIT;
            end
            S_WAIT: begin
               // Keep payload zero after the PA cycle.
               pcx_data_pa <= 124'd0;
               if (cpx_rdy) begin
                  // RET_LOAD: CPX data[127:0] is a big-endian 16-byte
                  // line chunk.  Low/high halves carry the TTE tag/data
                  // words in address order.  Error field [138:137]:
                  // uncorrectable/correctable; zero the response on UE so
                  // the walker reports miss and software traps fall back.
                  if (cpx_data[138]) begin
                     mem_tag  <= 64'd0;
                     mem_data <= 64'd0;
                  end else begin
                     mem_tag  <= cpx_data[127:64];
                     mem_data <= cpx_data[63:0];
                  end
                  mem_rvalid <= 1'b1;
                  state <= S_RSP;
               end
            end
            default: begin // S_RSP
               mem_rvalid <= 1'b0;
               state <= S_IDLE;
            end
         endcase
      end
   end

   // PCX grant is informational in this first integration (single
   // outstanding requester); keep the input referenced.
   wire unused_grant = |pcx_grant_px;

endmodule
