// =====================================================================
// port/rtl/t1_vis2_int.v - standalone VIS 2.0 integer helper subset (G0)
//
// Independent lane for the VIS 2.0 subset work: pure combinational
// integer mask/permute primitives with no dependency on the shared FFU
// FPU pipeline or the open FPU-concurrency issue.  Decode/integration
// into EXU/FFU comes after this isolated block is validated against
// reference vectors.
//
// Implemented VIS 2.0 OPF subset (matches the emulation semantics
// documented for VIS 2.0 / T1-style integer helpers):
//   EDGE8/8N/8L/8LN   OPF 0x000..0x003
//   EDGE16/16N/16L/16LN OPF 0x004..0x007
//   EDGE32/32N/32L/32LN OPF 0x008..0x00b
//   ARRAY8/16/32      OPF 0x010/0x012/0x014
//   BMASK             OPF 0x019 (rd = rs1 + rs2; GSR.MASK = rd[31:0])
//   BSHUFFLE          OPF 0x04c (byte permute from GSR.MASK nibbles)
//
// EDGE results use the 8-byte relative block comparison:
//   if ((rs1 & ~7) == (rs2 & ~7)) result = left_mask & right_mask;
//   else result = left_mask;
// and only the non-N variants update CC with the 64-bit subcc flags
// (N/Z/V/C) of rs1 - rs2.
// =====================================================================
module t1_vis2_int (
   input  [8:0]  opf,
   input  [63:0] rs1,
   input  [63:0] rs2,
   input  [31:0] gsr_mask,
   output reg [63:0] result,
   output reg        gsr_mask_we,
   output reg [31:0] gsr_mask_next,
   output reg        cc_update,
   output reg        cc_n,
   output reg        cc_z,
   output reg        cc_v,
   output reg        cc_c,
   output reg        supported
);

   localparam [8:0] EDGE8     = 9'h000,
                    EDGE8N    = 9'h001,
                    EDGE8L    = 9'h002,
                    EDGE8LN   = 9'h003,
                    EDGE16    = 9'h004,
                    EDGE16N   = 9'h005,
                    EDGE16L   = 9'h006,
                    EDGE16LN  = 9'h007,
                    EDGE32    = 9'h008,
                    EDGE32N   = 9'h009,
                    EDGE32L   = 9'h00a,
                    EDGE32LN  = 9'h00b,
                    ARRAY8    = 9'h010,
                    ARRAY16   = 9'h012,
                    ARRAY32   = 9'h014,
                    BMASK     = 9'h019,
                    BSHUFFLE  = 9'h04c;

   function [7:0] edge8_left;
      input [2:0] idx;
      begin
         case (idx)
            3'd0: edge8_left = 8'hff; 3'd1: edge8_left = 8'h7f;
            3'd2: edge8_left = 8'h3f; 3'd3: edge8_left = 8'h1f;
            3'd4: edge8_left = 8'h0f; 3'd5: edge8_left = 8'h07;
            3'd6: edge8_left = 8'h03; default: edge8_left = 8'h01;
         endcase
      end
   endfunction

   function [7:0] edge8_right;
      input [2:0] idx;
      begin
         case (idx)
            3'd0: edge8_right = 8'h80; 3'd1: edge8_right = 8'hc0;
            3'd2: edge8_right = 8'he0; 3'd3: edge8_right = 8'hf0;
            3'd4: edge8_right = 8'hf8; 3'd5: edge8_right = 8'hfc;
            3'd6: edge8_right = 8'hfe; default: edge8_right = 8'hff;
         endcase
      end
   endfunction

   function [7:0] edge8l_left;
      input [2:0] idx;
      begin
         case (idx)
            3'd0: edge8l_left = 8'hff; 3'd1: edge8l_left = 8'hfe;
            3'd2: edge8l_left = 8'hfc; 3'd3: edge8l_left = 8'hf8;
            3'd4: edge8l_left = 8'hf0; 3'd5: edge8l_left = 8'he0;
            3'd6: edge8l_left = 8'hc0; default: edge8l_left = 8'h80;
         endcase
      end
   endfunction

   function [7:0] edge8l_right;
      input [2:0] idx;
      begin
         case (idx)
            3'd0: edge8l_right = 8'h01; 3'd1: edge8l_right = 8'h03;
            3'd2: edge8l_right = 8'h07; 3'd3: edge8l_right = 8'h0f;
            3'd4: edge8l_right = 8'h1f; 3'd5: edge8l_right = 8'h3f;
            3'd6: edge8l_right = 8'h7f; default: edge8l_right = 8'hff;
         endcase
      end
   endfunction

   function [3:0] edge16_left;
      input [1:0] idx;
      begin
         case (idx)
            2'd0: edge16_left = 4'hf; 2'd1: edge16_left = 4'h7;
            2'd2: edge16_left = 4'h3; default: edge16_left = 4'h1;
         endcase
      end
   endfunction

   function [3:0] edge16_right;
      input [1:0] idx;
      begin
         case (idx)
            2'd0: edge16_right = 4'h8; 2'd1: edge16_right = 4'hc;
            2'd2: edge16_right = 4'he; default: edge16_right = 4'hf;
         endcase
      end
   endfunction

   function [3:0] edge16l_left;
      input [1:0] idx;
      begin
         case (idx)
            2'd0: edge16l_left = 4'hf; 2'd1: edge16l_left = 4'he;
            2'd2: edge16l_left = 4'hc; default: edge16l_left = 4'h8;
         endcase
      end
   endfunction

   function [3:0] edge16l_right;
      input [1:0] idx;
      begin
         case (idx)
            2'd0: edge16l_right = 4'h1; 2'd1: edge16l_right = 4'h3;
            2'd2: edge16l_right = 4'h7; default: edge16l_right = 4'hf;
         endcase
      end
   endfunction

   function [1:0] edge32_left;
      input idx;
      begin
         case (idx)
            1'b0: edge32_left = 2'b11; default: edge32_left = 2'b01;
         endcase
      end
   endfunction

   function [1:0] edge32_right;
      input idx;
      begin
         case (idx)
            1'b0: edge32_right = 2'b10; default: edge32_right = 2'b11;
         endcase
      end
   endfunction

   function [1:0] edge32l_left;
      input idx;
      begin
         case (idx)
            1'b0: edge32l_left = 2'b11; default: edge32l_left = 2'b10;
         endcase
      end
   endfunction

   function [1:0] edge32l_right;
      input idx;
      begin
         case (idx)
            1'b0: edge32l_right = 2'b01; default: edge32l_right = 2'b11;
         endcase
      end
   endfunction

   reg [63:0] edge_left;
   reg [63:0] edge_right;
   reg [63:0] diff;
   reg [5:0]  array_bits;
   reg [63:0] array_mask;
   reg [63:0] array_v;
   reg [7:0]  shuf_byte;
   reg [3:0]  shuf_sel;
   integer    i;

   always @* begin
      result        = 64'd0;
      gsr_mask_we   = 1'b0;
      gsr_mask_next = gsr_mask;
      cc_update     = 1'b0;
      cc_n          = 1'b0;
      cc_z          = 1'b0;
      cc_v          = 1'b0;
      cc_c          = 1'b0;
      supported     = 1'b1;
      edge_left     = 64'd0;
      edge_right    = 64'd0;
      diff          = rs1 - rs2;
      array_bits    = (rs2 > 64'd5) ? 6'd5 : rs2[5:0];
      array_mask    = (64'd1 << array_bits) - 64'd1;
      array_v       = 64'd0;
      shuf_byte     = 8'd0;
      shuf_sel      = 4'd0;
      i             = 0;

      case (opf)
         EDGE8, EDGE8N, EDGE8L, EDGE8LN,
         EDGE16, EDGE16N, EDGE16L, EDGE16LN,
         EDGE32, EDGE32N, EDGE32L, EDGE32LN: begin
            if (opf[3:2] == 2'b00) begin
               if (!opf[1]) begin
                  edge_left[7:0]  = edge8_left(rs1[2:0]);
                  edge_right[7:0] = edge8_right(rs2[2:0]);
               end else begin
                  edge_left[7:0]  = edge8l_left(rs1[2:0]);
                  edge_right[7:0] = edge8l_right(rs2[2:0]);
               end
            end else if (opf[3:2] == 2'b01) begin
               if (!opf[1]) begin
                  edge_left[3:0]  = edge16_left(rs1[2:1]);
                  edge_right[3:0] = edge16_right(rs2[2:1]);
               end else begin
                  edge_left[3:0]  = edge16l_left(rs1[2:1]);
                  edge_right[3:0] = edge16l_right(rs2[2:1]);
               end
            end else begin
               if (!opf[1]) begin
                  edge_left[1:0]  = edge32_left(rs1[2]);
                  edge_right[1:0] = edge32_right(rs2[2]);
               end else begin
                  edge_left[1:0]  = edge32l_left(rs1[2]);
                  edge_right[1:0] = edge32l_right(rs2[2]);
               end
            end
            if ((rs1 & ~64'h7) == (rs2 & ~64'h7))
               result = edge_left & edge_right;
            else
               result = edge_left;
            cc_update = ~opf[0];
            cc_n      = diff[63];
            cc_z      = (diff == 64'd0);
            cc_v      = (rs1[63] != rs2[63]) && (rs1[63] != diff[63]);
            cc_c      = (rs1 < rs2);
         end

         ARRAY8, ARRAY16, ARRAY32: begin
            array_v = (((rs1 >> 11) & 64'h3) << 0) |
                      (((rs1 >> 33) & 64'h3) << 2) |
                      (((rs1 >> 55) & 64'h1) << 4) |
                      (((rs1 >> 13) & 64'hf) << 5) |
                      (((rs1 >> 35) & 64'hf) << 9) |
                      (((rs1 >> 56) & 64'hf) << 13) |
                      ((((rs1 >> 17) & array_mask) << 17)) |
                      ((((rs1 >> 39) & array_mask) << (17 + array_bits))) |
                      ((((rs1 >> 60) & 64'hf) << (17 + 2*array_bits)));
            if (opf == ARRAY16)
               array_v = array_v << 1;
            else if (opf == ARRAY32)
               array_v = array_v << 2;
            result = array_v;
         end

         BMASK: begin
            result        = rs1 + rs2;
            gsr_mask_we   = 1'b1;
            gsr_mask_next = result[31:0];
         end

         BSHUFFLE: begin
            result = 64'd0;
            for (i = 0; i < 8; i = i + 1) begin
               shuf_sel = gsr_mask[i*4 +: 4];
               if (!shuf_sel[3])
                  shuf_byte = rs1[shuf_sel[2:0]*8 +: 8];
               else
                  shuf_byte = rs2[shuf_sel[2:0]*8 +: 8];
               result[i*8 +: 8] = shuf_byte;
            end
         end

         default: begin
            supported = 1'b0;
         end
      endcase
   end

endmodule
