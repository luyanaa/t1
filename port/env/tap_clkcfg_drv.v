// =====================================================================
// tap_clkcfg_drv.v  (round 31, pass 4)
//
// Honest clock configuration through the real JTAG TAP port: replaces
// the pll_bypass / ctu_sel deep forces with the same TAP transaction a
// board-level debugger would perform.  One TAP_PLL_BYP instruction
// write toggles pll_bypass_tap inside ctu_dft_jtag, which (a) switches
// the PLL into bypass through the architecturally real select logic
// and (b) auto-loads the clock mux select flops with 100/100/001
// (ctu_dft_jtag.v: pll_bypass_tap branch of next_sel_*_ff).
//
// This is what the original Sun bench did for tapeout-mode validation
// (verif/env/cmp/tap_stub.v, cmp_top.v:1557-1595): TCK/TMS/TDI/TRST_L
// stimulus is configuration input at the chip boundary, not a bench
// force inside the design.
//
// Protocol per tap_stub.v: TMS/TDI change on negedge TCK, silicon
// samples posedge.  IR is 18 bits LSB-first.  FSM walk uses the
// standard TMS sequences; we implement only what we need:
//   TLR -> RTI -> SDS -> SIS -> CIR -> SIR (shift) -> E1I -> UIR -> RTI
//
// Activated by the bench only under +jtag_clkcfg; zero cost otherwise.
// =====================================================================

module tap_clkcfg_drv (
  output reg tck,
  output reg tms,
  output reg tdi,
  output reg trst_l,
  output reg done
);

  localparam [17:0] TAP_PLL_BYP = 18'b000000000000011000;  // 0x18

  integer i;
  reg [17:0] shifter;

  task tck_cycle;
    begin
      #500 tck = 1'b1;
      #500 tck = 1'b0;
    end
  endtask

  // one TMS-controlled clock edge: drive tms/tdi first, then pulse.
  task step(input tvms, input tvdi);
    begin
      tms = tvms;
      tdi = tvdi;
      tck_cycle;
    end
  endtask

  initial begin
    tck    = 1'b0;
    tms    = 1'b1;
    tdi    = 1'b0;
    trst_l = 1'b0;
    done   = 1'b0;

    // hold TAP in reset through the power-on window, then release and
    // walk to TLR with 5 TMS=1 cycles for certainty.
    #2000;
    trst_l = 1'b1;
    repeat (5) step(1'b1, 1'b0);        // -> test-logic-reset
    step(1'b0, 1'b0);                   // TLR -> RTI
    step(1'b1, 1'b0);                   // RTI -> select-DR-scan
    step(1'b1, 1'b0);                   // -> select-IR-scan
    step(1'b0, 1'b0);                   // -> capture-IR
    step(1'b0, 1'b0);                   // -> shift-IR

    // shift TAP_PLL_BYP, LSB first; last bit exits with TMS=1 (exit1-IR)
    shifter = TAP_PLL_BYP;
    for (i = 0; i < 18; i = i + 1) begin
      step((i == 17) ? 1'b1 : 1'b0, shifter[0]);
      shifter = shifter >> 1;
    end
    step(1'b1, 1'b0);                   // exit1-IR -> update-IR
    step(1'b0, 1'b0);                   // update-IR -> RTI: the write
                                        // commits; pll_bypass_tap toggles
    repeat (8) step(1'b0, 1'b0);        // settle in RTI: sel flops load
    done = 1'b1;
  end

endmodule
