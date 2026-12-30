// =====================================================================
// port/rtl/t1_vis2_decode.v - VIS 2.0 subset decode classification (G1a)
//
// Pure combinational decode table for the G0 integer helper subset
// (port/rtl/t1_vis2_int.v).  It is intentionally standalone until the
// EXU/FFU pipeline integration (G1b) so the default core images and the
// open FPU-concurrency path are unaffected.
//
// Classifies the VIS 2.0 OPF fields into:
//   EDGE8/16/32 (+N/L/LN), ARRAY8/16/32, BMASK, BSHUFFLE.
// For every supported OPF the side-effect/register-file flags are
// explicit: EDGE/ARRAY/BMASK use integer registers (EXU path), BSHUFFLE
// uses FP registers; BMASK writes GSR.MASK, BSHUFFLE reads GSR.MASK, and
// non-N EDGE forms update CC.
// =====================================================================
module t1_vis2_decode (
   input  [8:0] opf,
   output reg        legal,
   output reg        is_edge,
   output reg        is_array,
   output reg        is_bmask,
   output reg        is_bshuffle,
   output reg        uses_int_regs,
   output reg        uses_fp_regs,
   output reg        writes_gsr_mask,
   output reg        reads_gsr_mask,
   output reg        updates_cc,
   output reg        edge_no_cc,
   output reg        edge_little,
   output reg [1:0]  edge_size,   // 00=8B, 01=16B, 10=32B
   output reg [1:0]  array_scale  // 00=ARRAY8, 01=ARRAY16, 10=ARRAY32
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

   always @* begin
      legal         = 1'b0;
      is_edge       = 1'b0;
      is_array      = 1'b0;
      is_bmask      = 1'b0;
      is_bshuffle   = 1'b0;
      uses_int_regs = 1'b0;
      uses_fp_regs  = 1'b0;
      writes_gsr_mask = 1'b0;
      reads_gsr_mask  = 1'b0;
      updates_cc    = 1'b0;
      edge_no_cc    = 1'b0;
      edge_little   = 1'b0;
      edge_size     = 2'd0;
      array_scale   = 2'd0;

      case (opf)
         EDGE8, EDGE8N, EDGE8L, EDGE8LN,
         EDGE16, EDGE16N, EDGE16L, EDGE16LN,
         EDGE32, EDGE32N, EDGE32L, EDGE32LN: begin
            legal         = 1'b1;
            is_edge       = 1'b1;
            uses_int_regs = 1'b1;
            edge_size     = opf[3:2];
            edge_little   = opf[1];
            edge_no_cc    = opf[0];
            updates_cc    = ~opf[0];
         end
         ARRAY8: begin
            legal = 1'b1; is_array = 1'b1; uses_int_regs = 1'b1;
            array_scale = 2'd0;
         end
         ARRAY16: begin
            legal = 1'b1; is_array = 1'b1; uses_int_regs = 1'b1;
            array_scale = 2'd1;
         end
         ARRAY32: begin
            legal = 1'b1; is_array = 1'b1; uses_int_regs = 1'b1;
            array_scale = 2'd2;
         end
         BMASK: begin
            legal = 1'b1; is_bmask = 1'b1; uses_int_regs = 1'b1;
            writes_gsr_mask = 1'b1;
         end
         BSHUFFLE: begin
            legal = 1'b1; is_bshuffle = 1'b1; uses_fp_regs = 1'b1;
            reads_gsr_mask = 1'b1;
         end
         default: begin
            legal = 1'b0;
         end
      endcase
   end

endmodule
