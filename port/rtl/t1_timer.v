// =====================================================================
// port/rtl/t1_timer.v - minimal synthesizable free-running timer for
// the round-32 SoC.
//
// MMIO word discipline (addresses decoded in port/rtl/t1_iob.v):
//   word index 0 (offset 0x00) COUNTER  R: 64-bit free-running count
//   word index 1 (offset 0x08) COMPARE  RW: write sets compare (per
//                                       byte lane), arms the match and
//                                       clears pending
//   word index 2 (offset 0x10) STATUS   R: {63'b0, pending};
//                                       W bit0=1 clears pending
//
// The match is a one-shot event: writing COMPARE arms it, the first
// clock where counter >= compare sets pending and disarms it.  Clearing
// STATUS does not immediately re-fire while compare remains <= counter;
// a new COMPARE write re-arms.  The >= comparison is deliberate: a 64-bit
// equality match can be missed while the boot program is still retiring
// the store of COMPARE, and >= catches the crossing robustly.  The reset
// value compare=0 is never armed, so it never fires.
//
// wr_data / wr_be use the big-endian byte-lane convention of the core's
// PCX store data (lane j at bits [63-8*j -: 8]).
// =====================================================================

module t1_timer (
   input          clk,
   input          rst_l,

   input          wr_en,
   input  [1:0]   wr_addr,
   input  [63:0]  wr_data,
   input  [7:0]   wr_be,

   output [63:0]  counter,
   output [63:0]  compare,
   output [63:0]  status,
   output         irq            // level: match pending (cleared by STATUS)
);

   reg [63:0] counter_r;
   reg [63:0] compare_r;
   reg        pending_r;
   reg        armed_r;

   reg [63:0] cmp_merged;
   integer j;

   always @* begin
      for (j = 0; j < 8; j = j + 1) begin
         if (wr_be[j])
            cmp_merged[63 - 8*j -: 8] = wr_data[63 - 8*j -: 8];
         else
            cmp_merged[63 - 8*j -: 8] = compare_r[63 - 8*j -: 8];
      end
   end

   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         counter_r <= 64'd0;
         compare_r <= 64'd0;
         pending_r <= 1'b0;
         armed_r   <= 1'b0;
      end else begin
         counter_r <= counter_r + 64'd1;

         if (wr_en && (wr_addr == 2'd1)) begin
            compare_r <= cmp_merged;
            armed_r   <= 1'b1;
            pending_r <= 1'b0;
         end else if (wr_en && (wr_addr == 2'd2) && wr_be[7] &&
                      wr_data[0]) begin
            pending_r <= 1'b0;
         end else if (armed_r && (compare_r != 64'd0) &&
                      (counter_r >= compare_r)) begin
            pending_r <= 1'b1;
            armed_r   <= 1'b0;
         end
      end
   end

   assign counter = counter_r;
   assign compare = compare_r;
   assign status  = {63'b0, pending_r};
   assign irq     = pending_r;

endmodule
