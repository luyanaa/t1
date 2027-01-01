`timescale 1ns/1ps

// =====================================================================
// tb_sctag_mbist_vuad_hi.v - target-geometry MBIST VUAD high-bank check
//
// Drives the REAL sctag_mbist module (target 16-way geometry) against
// modelled VUAD (legacy 26b x2 + high-bank 10b x2), L2 data (39b) and L2 tag
// (28b) arrays, and observes the REAL mbist_l2vuad_fail / mbist_l2data_fail /
// mbist_l2tag_fail outputs.  The comparator / expected-value logic is NOT
// reimplemented in the bench.
//
// Fast path: the full MBIST engine march would run ~33.75M cycles because it
// first sweeps the L2 data and tag arrays.  The bench preloads the engine's
// control register (hierarchical deposit) to the start of the VUAD array
// phase (array_sel = 2) so only the VUAD march (~328k cycles) is simulated.
// Everything from the VUAD march onward (address counter, pattern generator,
// read pipeline, expected-value compare, fail latch) is the real RTL.
//
// The bench runs three passes:
//   1. clean                    -> l2vuad_fail/l2data_fail/l2tag_fail all 0
//   2. high-bank-only bit flip  -> mbist_l2vuad_fail MUST be 1
//   3. legacy-only bit flip     -> mbist_l2vuad_fail MUST be 1
// =====================================================================

module tb_sctag_mbist_vuad_hi;

   reg rclk = 1'b0;
   always #5 rclk = ~rclk;

   reg arst_l = 1'b0;
   reg grst_l = 1'b0;
   reg mbist_start = 1'b0;

   // DUT outputs
   wire        d_wr, t_rd, t_wr, v_rd, v_wr;
   wire [9:0]  d_idx, t_idx, v_idx;
   wire [3:0]  d_way, d_word, t_way;
   wire [15:0] t_dec_way;
   wire        v_vd;
   wire [7:0]  wdata;
   wire        done, d_fail, t_fail, v_fail;
   wire        arb_l2d_en, arb_l2d_wr, l2d_en;

   // Modelled-array inputs
   reg  [38:0] data_in = 39'b0;
   reg  [27:0] tag_in  = 28'b0;
   reg  [25:0] vuad_in = 26'b0;
   reg  [9:0]  vuad_hi_in = 10'b0;

   sctag_mbist dut (
      .rclk                      (rclk),
      .si                        (1'b0),
      .se                        (1'b0),
      .arst_l                    (arst_l),
      .grst_l                    (grst_l),
      .mbist_start               (mbist_start),
      .mbist_userdata_mode       (1'b0),
      .mbist_bisi_mode           (1'b0),
      .mbist_loop_mode           (1'b0),
      .mbist_loop_on_address     (1'b0),
      .mbist_stop_on_fail        (1'b0),
      .mbist_stop_on_next_fail   (1'b0),
      .mbist_l2data_data_in      (data_in),
      .mbist_l2tag_data_in       (tag_in),
      .mbist_l2vuad_data_in      (vuad_in),
      .mbist_l2vuad_hi_data_in   (vuad_hi_in),
      .mbist_l2data_write        (d_wr),
      .mbist_l2tag_read          (t_rd),
      .mbist_l2tag_write         (t_wr),
      .mbist_arbctl_l2t_write    (),
      .mbist_l2vuad_read         (v_rd),
      .mbist_l2vuad_write        (v_wr),
      .mbist_l2data_index        (d_idx),
      .mbist_l2data_way          (d_way),
      .mbist_l2data_word         (d_word),
      .mbist_l2tag_index         (t_idx),
      .mbist_l2tag_way           (t_way),
      .mbist_l2tag_dec_way       (t_dec_way),
      .mbist_l2vuad_index        (v_idx),
      .mbist_l2vuad_vd           (v_vd),
      .mbist_write_data          (wdata),
      .mbist_done                (done),
      .mbist_l2data_fail         (d_fail),
      .mbist_l2tag_fail          (t_fail),
      .mbist_l2vuad_fail         (v_fail),
      .mbist_arb_l2d_en          (arb_l2d_en),
      .mbist_arb_l2d_write       (arb_l2d_wr),
      .mbist_l2d_en              (l2d_en),
      .so                        ()
   );

   // ------------------------------------------------------------------
   // Modelled arrays
   // ------------------------------------------------------------------
   reg [25:0] vuad_ua [0:1023];
   reg [25:0] vuad_vd [0:1023];
   reg [9:0]  hi_ua   [0:1023];
   reg [9:0]  hi_vd   [0:1023];

   reg [38:0] data_mem [0:262143];
   reg [27:0] tag_mem  [0:16383];

   integer i;

   // ------------------------------------------------------------------
   // Read-data pipelines (latency from sampled read strobe to the cycle
   // the MBIST comparator consumes the data):
   //   VUAD  : 9 cycles after mbist_l2vuad_read (read pipe is 10 stages,
   //           PX1..C8); 10 stages 0..9 -> present stage 9.
   //   TAG   : 4 cycles after mbist_l2tag_read  (read pipe is 5 stages).
   //   DATA  : 6 cycles after mbist_l2d_en read  (read pipe is 8 stages
   //           plus the 1-flop capture ff_mbist_l2data_data).
   // ------------------------------------------------------------------
   reg [25:0] v_pipe  [0:9];
   reg [9:0]  vh_pipe [0:9];
   reg [27:0] t_pipe  [0:4];
   reg [38:0] d_pipe  [0:6];

   integer pi;
   reg [1:0] mode;          // 0 clean, 1 high-only flip, 2 legacy-only flip
   reg       inject_armed;
   reg [25:0] wv;
   reg [9:0]  wh;
   reg [27:0] wt;
   reg [38:0] wd;
   reg [7:0]  pat;
   reg [17:0] d_addr;

   always @(negedge rclk) begin
      // ---- shift pipelines ----
      for (pi = 9; pi > 0; pi = pi - 1) begin
         v_pipe[pi]  = v_pipe[pi-1];
         vh_pipe[pi] = vh_pipe[pi-1];
      end
      for (pi = 4; pi > 0; pi = pi - 1)
         t_pipe[pi] = t_pipe[pi-1];
      for (pi = 6; pi > 0; pi = pi - 1)
         d_pipe[pi] = d_pipe[pi-1];

      // ---- VUAD read ----
      v_pipe[0]  = 26'b0;
      vh_pipe[0] = 10'b0;
      if (v_rd) begin
         wv = v_vd ? vuad_vd[v_idx] : vuad_ua[v_idx];
         wh = v_vd ? hi_vd[v_idx]   : hi_ua[v_idx];
         if (inject_armed && mode == 2) begin
            wv[0] = ~wv[0];
            inject_armed = 1'b0;
         end
         if (inject_armed && mode == 1) begin
            wh[0] = ~wh[0];
            inject_armed = 1'b0;
         end
         v_pipe[0]  = wv;
         vh_pipe[0] = wh;
      end
      vuad_in    = v_pipe[9];
      vuad_hi_in = vh_pipe[9];

      // ---- VUAD write ----
      if (v_wr) begin
         pat = wdata;
         if (v_vd) begin
            vuad_vd[v_idx] = {pat[1:0], {3{pat[7:0]}}};
            hi_vd[v_idx]   = {pat[1], pat[7:4], pat[0], pat[3:0]};
         end else begin
            vuad_ua[v_idx] = {pat[1:0], {3{pat[7:0]}}};
            hi_ua[v_idx]   = {pat[1], pat[7:4], pat[0], pat[3:0]};
         end
      end

      // ---- TAG read/write ----
      t_pipe[0] = 28'b0;
      if (t_rd)
         t_pipe[0] = tag_mem[{t_way, t_idx}];
      tag_in = t_pipe[4];
      if (t_wr) begin
         pat = wdata;
         tag_mem[{t_way, t_idx}] = {pat[3:0], {3{pat[7:0]}}};
      end

      // ---- L2 DATA read/write ----
      d_pipe[0] = 39'b0;
      if (l2d_en && !d_wr) begin
         d_addr = {d_word, d_way, d_idx};
         d_pipe[0] = data_mem[d_addr];
      end
      data_in = d_pipe[6];
      if (d_wr) begin
         pat = wdata;
         d_addr = {d_word, d_way, d_idx};
         data_mem[d_addr] = {pat[6:0], {4{pat[7:0]}}};
      end
   end

   // ------------------------------------------------------------------
   // Result checking helpers
   // ------------------------------------------------------------------
   integer errors = 0;
   integer pass_no = 0;

   task fail;
      input [8*80-1:0] msg;
      begin
         errors = errors + 1;
         $display("MBIST VUAD HI FAIL: %0s (t=%0t)", msg, $time);
      end
   endtask

   // Drive one MBIST run (VUAD array phase only) and check the fail flags.
   task run_pass;
      input [1:0] m;
      input       exp_vuad;
      input [8*40-1:0] name;
      begin
         // Stop (start low long enough to clear config_out[1]), then raise
         // start again so the engine re-initialises via start_transition.
         @(negedge rclk);
         mbist_start = 1'b0;
         repeat (4) @(posedge rclk);
         @(posedge rclk);
         mode = m;
         inject_armed = (m != 0);
         @(negedge rclk);
         mbist_start = 1'b1;
         repeat (2) @(posedge rclk);
         // Preload control register to the start of the VUAD array phase:
         // array_sel = 2 (control_out[27:26]), all counters/march = 0.
         @(negedge rclk);
         dut.control_reg.q = 33'h08000000;
         // A previous run's done is still high until the 10-flop
         // array_sel3_0..10 chain drains; wait for the full 0->1 cycle.
         wait (done == 1'b0);
         wait (done == 1'b1);
         @(negedge rclk);
         // done is registered; flags are valid at done.
         if (d_fail !== 1'b0) begin
            errors = errors + 1;
            $display("MBIST VUAD HI FAIL: %0s: mbist_l2data_fail=%b (expected 0)", name, d_fail);
         end
         if (t_fail !== 1'b0) begin
            errors = errors + 1;
            $display("MBIST VUAD HI FAIL: %0s: mbist_l2tag_fail=%b (expected 0)", name, t_fail);
         end
         if (v_fail !== exp_vuad) begin
            errors = errors + 1;
            $display("MBIST VUAD HI FAIL: %0s: mbist_l2vuad_fail=%b (expected %b)", name, v_fail, exp_vuad);
         end else begin
            $display("MBIST VUAD HI: %0s -> l2vuad_fail=%b l2data_fail=%b l2tag_fail=%b (OK)",
                     name, v_fail, d_fail, t_fail);
         end
         // If a fail was injected, the fail address/data were captured;
         // print them for the record.
         if (v_fail) begin
            $display("MBIST VUAD HI: %0s fail_add_reg=%h fail_data_reg=%h",
                     name, dut.fail_add_reg_out, dut.fail_data_reg_out);
         end
         @(negedge rclk);
         mbist_start = 1'b0;
      end
   endtask

   initial begin
      // initialize arrays
      for (i = 0; i < 1024; i = i + 1) begin
         vuad_ua[i] = 26'b0;
         vuad_vd[i] = 26'b0;
         hi_ua[i]   = 10'b0;
         hi_vd[i]   = 10'b0;
      end
      for (i = 0; i < 262144; i = i + 1)
         data_mem[i] = 39'b0;
      for (i = 0; i < 16384; i = i + 1)
         tag_mem[i] = 28'b0;
      for (i = 0; i < 10; i = i + 1) begin
         v_pipe[i]  = 26'b0;
         vh_pipe[i] = 10'b0;
      end
      for (i = 0; i < 5; i = i + 1) t_pipe[i] = 28'b0;
      for (i = 0; i < 7; i = i + 1) d_pipe[i] = 39'b0;
      mode = 2'd0;

      repeat (4) @(posedge rclk);
      @(negedge rclk);
      arst_l = 1'b1;
      grst_l = 1'b1;

      // 1. clean
      run_pass(2'd0, 1'b0, "clean");

      // 2. high-bank-only corruption (must be detected by the new compare)
      run_pass(2'd1, 1'b1, "high-bank-only corruption");

      // 3. legacy-only corruption (old behaviour preserved)
      run_pass(2'd2, 1'b1, "legacy-only corruption");

      if (errors == 0)
         $display("MBIST VUAD HI PASS: clean + high-bank mismatch detected + legacy mismatch detected");
      else
         $display("MBIST VUAD HI FAIL: errors=%0d", errors);
      $finish;
   end

   initial begin
      // timeout well above one VUAD phase (~328k cycles) * 3 passes
      repeat (1500000) @(posedge rclk);
      $display("MBIST VUAD HI FAIL: timeout");
      $finish;
   end
endmodule
