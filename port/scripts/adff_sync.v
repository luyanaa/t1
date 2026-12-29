// FPGA sync-reset mapping helpers for $adff / $adffe cells.
//
// Round 38: the board SoC reset tree is already synchronized to gclk
// (reset_l -> arst_sync -> cmp_grst_l -> spc_grst_l), so async-reset
// flops can be converted to ordinary synchronous-reset semantics before
// Gowin RAM/FF mapping.  Yosys `async2sync` deliberately adds a
// combinational output-bypass gate to preserve asynchronous assertion
// until the next clock edge; that bypass turns the reset tree into a
// huge combinational reset-to-data timing cone on the FPGA.  Mapping
// $adff/$adffe directly to clocked if/else lets `opt_dff` infer $sdff /
// $sdffe and the Gowin DFFRE synchronous RESET pin with no output gating.
//
// This is valid only for resets that are guaranteed static/synchronized
// to the flop clock after board reset release (true for the round-38
// small-SoC board image).
module \$adff (output reg [WIDTH-1:0] Q, input CLK, input ARST,
               input [WIDTH-1:0] D);
parameter WIDTH = 1;
parameter CLK_POLARITY = 1;
parameter ARST_POLARITY = 1;
parameter ARST_VALUE = 0;
generate
  if (CLK_POLARITY) begin : g_pos
    always @(posedge CLK)
      if (ARST == ARST_POLARITY)
        Q <= ARST_VALUE;
      else
        Q <= D;
  end else begin : g_neg
    always @(negedge CLK)
      if (ARST == ARST_POLARITY)
        Q <= ARST_VALUE;
      else
        Q <= D;
  end
endgenerate
endmodule

module \$adffe (output reg [WIDTH-1:0] Q, input CLK, input ARST, input EN,
                input [WIDTH-1:0] D);
parameter WIDTH = 1;
parameter CLK_POLARITY = 1;
parameter ARST_POLARITY = 1;
parameter ARST_VALUE = 0;
parameter EN_POLARITY = 1;
generate
  if (CLK_POLARITY) begin : g_pos
    always @(posedge CLK)
      if (ARST == ARST_POLARITY)
        Q <= ARST_VALUE;
      else if (EN == EN_POLARITY)
        Q <= D;
  end else begin : g_neg
    always @(negedge CLK)
      if (ARST == ARST_POLARITY)
        Q <= ARST_VALUE;
      else if (EN == EN_POLARITY)
        Q <= D;
  end
endgenerate
endmodule
