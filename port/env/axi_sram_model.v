// ---------------------------------------------------------------------
// axi_sram_model.v - simulation AXI4 SRAM for the 7.1 memory adapter.
// NOT synthesizable hardware: it is the memory-side endpoint the
// synthesizable t1_axi_line_master talks to in simulation.  A real
// FPGA/DDR backend replaces this module, not the master.
//
// Geometry matches the master: 128-bit data, 4-beat INCR per 64B line,
// AxSIZE=4/AxLEN=3.  RUSER/WUSER[27:0] carry the stored-ECC sideband:
// the model stores 160 bits per 16B chunk (128 data + 28 ecc + 4 pad).
//
// Storage is a sparse 8-way associative hash over PA[39:6] (1024 sets):
// simulation traffic footprints are thousands of lines, not gigabytes.
// Reads of never-written lines return zeros with OKAY (like real SRAM
// power-on state would be, minus the Xs).  Write allocate.
//
// Verilog-2005, single clock, no async reset dependency.
// Backdoor tasks for the bench: mem_write64/mem_read64/mem_flip/mem_clear
// with the same names/semantics as dram_l2mem's, so dram_be_adapter's
// preload/RAS-injection flow ports mechanically.
// Stress/capability plusargs (all default-off; zero plusargs preserves the
// original deterministic timing exactly): +axi_ar_stall/+axi_r_stall/
// +axi_aw_stall/+axi_w_stall/+axi_b_stall=<pct>, +axi_rerr_pct/
// +axi_werr_pct=<pct>, +axi_interleave, +axi_seed=<n>, +axi_verbose.
// ---------------------------------------------------------------------

module axi_sram_model (
   input              clk,
   input              rst_l,

   input      [3:0]   awid,
   input      [39:0]  awaddr,
   input      [7:0]   awlen,
   input      [2:0]   awsize,
   input      [1:0]   awburst,
   input              awvalid,
   output reg         awready,
   input      [127:0] wdata,
   input      [15:0]  wstrb,
   input      [27:0]  wuser,
   input              wlast,
   input              wvalid,
   output reg         wready,
   output reg [3:0]   bid,
   output reg [1:0]   bresp,
   output reg         bvalid,
   input              bready,
   input      [3:0]   arid,
   input      [39:0]  araddr,
   input      [7:0]   arlen,
   input      [2:0]   arsize,
   input      [1:0]   arburst,
   input              arvalid,
   output reg         arready,
   output reg [3:0]   rid,
   output reg [127:0] rdata,
   output reg [27:0]  ruser,
   output reg [1:0]   rresp,
   output reg         rlast,
   output reg         rvalid,
   input              rready
);

   // ----------------------------------------------------------------
   // sparse line store: 1024 sets x 8 ways, keyed by PA[39:6].
   // way storage: valid, tag[33:0], line[511:0], ecc[111:0].
   // 8 ways (was 4) so a diag that dirties >4 evicted aliases in one
   // set (e.g. mem_evict17 on the 12-way baseline, 5 write-backs to one
   // set) does not lose lines in the simulation backing store itself.
   // ----------------------------------------------------------------
   localparam SETS = 1024;
   reg         vld0 [0:SETS-1];
   reg         vld1 [0:SETS-1];
   reg         vld2 [0:SETS-1];
   reg         vld3 [0:SETS-1];
   reg         vld4 [0:SETS-1];
   reg         vld5 [0:SETS-1];
   reg         vld6 [0:SETS-1];
   reg         vld7 [0:SETS-1];
   reg [33:0]  tag0 [0:SETS-1]; reg [511:0] lin0 [0:SETS-1]; reg [111:0] ecc0 [0:SETS-1];
   reg [33:0]  tag1 [0:SETS-1]; reg [511:0] lin1 [0:SETS-1]; reg [111:0] ecc1 [0:SETS-1];
   reg [33:0]  tag2 [0:SETS-1]; reg [511:0] lin2 [0:SETS-1]; reg [111:0] ecc2 [0:SETS-1];
   reg [33:0]  tag3 [0:SETS-1]; reg [511:0] lin3 [0:SETS-1]; reg [111:0] ecc3 [0:SETS-1];
   reg [33:0]  tag4 [0:SETS-1]; reg [511:0] lin4 [0:SETS-1]; reg [111:0] ecc4 [0:SETS-1];
   reg [33:0]  tag5 [0:SETS-1]; reg [511:0] lin5 [0:SETS-1]; reg [111:0] ecc5 [0:SETS-1];
   reg [33:0]  tag6 [0:SETS-1]; reg [511:0] lin6 [0:SETS-1]; reg [111:0] ecc6 [0:SETS-1];
   reg [33:0]  tag7 [0:SETS-1]; reg [511:0] lin7 [0:SETS-1]; reg [111:0] ecc7 [0:SETS-1];
   reg [2:0]   lru  [0:SETS-1];

   integer ii;
   initial begin
      for (ii = 0; ii < SETS; ii = ii + 1) begin
         vld0[ii] = 1'b0; vld1[ii] = 1'b0; vld2[ii] = 1'b0; vld3[ii] = 1'b0;
         vld4[ii] = 1'b0; vld5[ii] = 1'b0; vld6[ii] = 1'b0; vld7[ii] = 1'b0;
         lru[ii] = 3'd0;
      end
   end

   // ----------------------------------------------------------------
   // stress knobs: all plusargs, all default-OFF (no plusargs => the
   // original deterministic timing/behavior).  Seeded by +axi_seed so
   // runs are reproducible.
   //   +axi_ar_stall=<pct>  +axi_r_stall=<pct>
   //   +axi_aw_stall=<pct>  +axi_w_stall=<pct>  +axi_b_stall=<pct>
   //   +axi_rerr_pct=<pct>  +axi_werr_pct=<pct>
   //   +axi_interleave      (multi-RID out-of-order R beat scheduler)
   //   +axi_verbose         (startup configuration print)
   // ----------------------------------------------------------------
   integer axi_seed;
   integer axi_ar_stall_pct, axi_r_stall_pct;
   integer axi_aw_stall_pct, axi_w_stall_pct, axi_b_stall_pct;
   integer axi_rerr_pct, axi_werr_pct;
   integer axi_interleave_en, axi_verbose;
   integer seed_ar, seed_r, seed_aw, seed_w, seed_b, seed_rerr, seed_werr;
   reg [31:0] rv_rd, rv_wr;

   initial begin
      if (!$value$plusargs("axi_seed=%d", axi_seed))
         axi_seed = 32'h5eed1234;
      if (!$value$plusargs("axi_ar_stall=%d", axi_ar_stall_pct))
         axi_ar_stall_pct = 0;
      if (!$value$plusargs("axi_r_stall=%d", axi_r_stall_pct))
         axi_r_stall_pct = 0;
      if (!$value$plusargs("axi_aw_stall=%d", axi_aw_stall_pct))
         axi_aw_stall_pct = 0;
      if (!$value$plusargs("axi_w_stall=%d", axi_w_stall_pct))
         axi_w_stall_pct = 0;
      if (!$value$plusargs("axi_b_stall=%d", axi_b_stall_pct))
         axi_b_stall_pct = 0;
      if (!$value$plusargs("axi_rerr_pct=%d", axi_rerr_pct))
         axi_rerr_pct = 0;
      if (!$value$plusargs("axi_werr_pct=%d", axi_werr_pct))
         axi_werr_pct = 0;
      axi_interleave_en = $test$plusargs("axi_interleave") ? 1 : 0;
      axi_verbose       = $test$plusargs("axi_verbose") ? 1 : 0;
      if (axi_ar_stall_pct < 0) axi_ar_stall_pct = 0;
      if (axi_ar_stall_pct > 100) axi_ar_stall_pct = 100;
      if (axi_r_stall_pct < 0) axi_r_stall_pct = 0;
      if (axi_r_stall_pct > 100) axi_r_stall_pct = 100;
      if (axi_aw_stall_pct < 0) axi_aw_stall_pct = 0;
      if (axi_aw_stall_pct > 100) axi_aw_stall_pct = 100;
      if (axi_w_stall_pct < 0) axi_w_stall_pct = 0;
      if (axi_w_stall_pct > 100) axi_w_stall_pct = 100;
      if (axi_b_stall_pct < 0) axi_b_stall_pct = 0;
      if (axi_b_stall_pct > 100) axi_b_stall_pct = 100;
      if (axi_rerr_pct < 0) axi_rerr_pct = 0;
      if (axi_rerr_pct > 100) axi_rerr_pct = 100;
      if (axi_werr_pct < 0) axi_werr_pct = 0;
      if (axi_werr_pct > 100) axi_werr_pct = 100;
      // independent streams per channel so timing of one cannot perturb
      // the random sequence of another
      seed_ar   = axi_seed ^ 32'h1a2b3c4d;
      seed_r    = axi_seed ^ 32'h2b3c4d5e;
      seed_aw   = axi_seed ^ 32'h3c4d5e6f;
      seed_w    = axi_seed ^ 32'h4d5e6f70;
      seed_b    = axi_seed ^ 32'h5e6f7081;
      seed_rerr = axi_seed ^ 32'h6f708192;
      seed_werr = axi_seed ^ 32'h708192a3;
      if (axi_verbose)
         $display("axi_sram_model: seed=%0h ar=%0d r=%0d aw=%0d w=%0d b=%0d rerr=%0d werr=%0d interleave=%0d",
                  axi_seed, axi_ar_stall_pct, axi_r_stall_pct,
                  axi_aw_stall_pct, axi_w_stall_pct, axi_b_stall_pct,
                  axi_rerr_pct, axi_werr_pct, axi_interleave_en);
   end

   function chance;
      input integer pct;
      input [31:0] r;
      begin
         if (pct <= 0)       chance = 1'b0;
         else if (pct >= 100) chance = 1'b1;
         else                chance = (((r & 32'h7fffffff) % 100) < pct);
      end
   endfunction

   wire [9:0]  aset = araddr[15:6];
   wire [33:0] atag = araddr[39:6];
   wire [9:0]  wset = awaddr[15:6];
   wire [33:0] wtag = awaddr[39:6];

   // lookup helpers (combinational, 8-way; miss = 4'd8)
   function [3:0] hitway;
      input [9:0]  s;
      input [33:0] t;
      begin
         if (vld0[s] && tag0[s] == t)      hitway = 4'd0;
         else if (vld1[s] && tag1[s] == t) hitway = 4'd1;
         else if (vld2[s] && tag2[s] == t) hitway = 4'd2;
         else if (vld3[s] && tag3[s] == t) hitway = 4'd3;
         else if (vld4[s] && tag4[s] == t) hitway = 4'd4;
         else if (vld5[s] && tag5[s] == t) hitway = 4'd5;
         else if (vld6[s] && tag6[s] == t) hitway = 4'd6;
         else if (vld7[s] && tag7[s] == t) hitway = 4'd7;
         else                              hitway = 4'd8;   // miss
      end
   endfunction

   // ----------------------------------------------------------------
   // read engine.
   // default mode: accept one AR at a time (arready only when idle),
   // then stream 4 beats; exact original timing, with optional random
   // channel stalls.  +axi_interleave enables the multi-outstanding
   // out-of-order scheduler below (up to 8 in-flight ARs, beat-by-beat
   // round-robin across IDs, per-ID ordering preserved).
   // ----------------------------------------------------------------
   reg        r_busy;
   reg [1:0]  r_beat;
   reg [33:0] r_tag;
   reg [9:0]  r_set;
   reg [3:0]  r_id;
   reg        r_miss;
   reg        r_randerr;

   reg        ar_en;
   reg        ar_stall_r, r_stall_r;

   // interleave-mode state
   reg        il_active [0:7];
   reg [3:0]  il_id     [0:7];
   reg [33:0] il_tag    [0:7];
   reg [9:0]  il_set    [0:7];
   reg [1:0]  il_beat   [0:7];
   reg        il_miss   [0:7];
   reg        il_randerr[0:7];
   reg [15:0] il_seq    [0:7];
   reg [15:0] il_seq_next;
   reg [2:0]  il_rr;
   reg [2:0]  il_cur;
   reg        il_has_free;
   reg [2:0]  il_free_idx;
   reg        il_sel_valid;
   reg [2:0]  il_sel_idx;
   integer    il_init_i, il_free_i, il_rst_i, il_k, il_j;

   initial begin
      for (il_init_i = 0; il_init_i < 8; il_init_i = il_init_i + 1) begin
         il_active[il_init_i] = 1'b0;
         il_id[il_init_i]     = 4'd0;
         il_tag[il_init_i]    = 34'd0;
         il_set[il_init_i]    = 10'd0;
         il_beat[il_init_i]   = 2'd0;
         il_miss[il_init_i]   = 1'b0;
         il_randerr[il_init_i]= 1'b0;
         il_seq[il_init_i]    = 16'd0;
      end
      il_seq_next = 16'd0;
      il_rr = 3'd0;
      il_cur = 3'd0;
   end

   // free-slot scan for interleave AR acceptance
   always @(*) begin
      il_has_free = 1'b0;
      il_free_idx = 3'd0;
      for (il_free_i = 7; il_free_i >= 0; il_free_i = il_free_i - 1)
         if (!il_active[il_free_i]) begin
            il_has_free = 1'b1;
            il_free_idx = il_free_i[2:0];
         end
   end

   // next-beat slot selection: round-robin from il_rr, and never pick
   // a slot that would overtake an older active slot with the same ID.
   reg        il_elig;
   reg [2:0]  il_cand;
   always @(*) begin
      il_sel_valid = 1'b0;
      il_sel_idx   = 3'd0;
      il_elig      = 1'b0;
      il_cand      = 3'd0;
      for (il_k = 7; il_k >= 0; il_k = il_k - 1) begin
         il_cand = il_rr + il_k;
         il_elig = il_active[il_cand];
         for (il_j = 0; il_j < 8; il_j = il_j + 1)
            if (il_active[il_j] && il_id[il_j] == il_id[il_cand] &&
                il_seq[il_j] < il_seq[il_cand])
               il_elig = 1'b0;
         if (il_elig) begin
            il_sel_valid = 1'b1;
            il_sel_idx   = il_cand;
         end
      end
   end

   always @(*) arready = (axi_interleave_en ? il_has_free : ar_en) & ~ar_stall_r;

   always @(posedge clk) begin
      if (!rst_l) begin
         ar_en    <= 1'b1;
         rvalid   <= 1'b0;
         rlast    <= 1'b0;
         r_busy   <= 1'b0;
         r_beat   <= 2'd0;
         r_randerr<= 1'b0;
         ar_stall_r <= 1'b0;
         r_stall_r  <= 1'b0;
         for (il_rst_i = 0; il_rst_i < 8; il_rst_i = il_rst_i + 1) begin
            il_active[il_rst_i]  <= 1'b0;
            il_id[il_rst_i]      <= 4'd0;
            il_tag[il_rst_i]     <= 34'd0;
            il_set[il_rst_i]     <= 10'd0;
            il_beat[il_rst_i]    <= 2'd0;
            il_miss[il_rst_i]    <= 1'b0;
            il_randerr[il_rst_i] <= 1'b0;
            il_seq[il_rst_i]     <= 16'd0;
         end
         il_seq_next <= 16'd0;
         il_rr       <= 3'd0;
         il_cur      <= 3'd0;
      end else begin
         // per-cycle random channel stalls (no RNG consumption at pct=0)
         if (axi_ar_stall_pct > 0 && axi_ar_stall_pct < 100) begin
            rv_rd = $random(seed_ar);
            ar_stall_r <= chance(axi_ar_stall_pct, rv_rd);
         end else
            ar_stall_r <= (axi_ar_stall_pct >= 100);
         if (axi_r_stall_pct > 0 && axi_r_stall_pct < 100) begin
            rv_rd = $random(seed_r);
            r_stall_r <= chance(axi_r_stall_pct, rv_rd);
         end else
            r_stall_r <= (axi_r_stall_pct >= 100);

         if (axi_interleave_en) begin
            // ---- multi-RID interleaved read engine ----
            if (arvalid && arready && il_has_free) begin
               il_active[il_free_idx]  <= 1'b1;
               il_id[il_free_idx]      <= arid;
               il_tag[il_free_idx]     <= atag;
               il_set[il_free_idx]     <= aset;
               il_beat[il_free_idx]    <= 2'd0;
               il_miss[il_free_idx]    <= (hitway(aset, atag) == 4'd8);
               il_seq[il_free_idx]     <= il_seq_next;
               il_seq_next             <= il_seq_next + 16'd1;
               if (axi_rerr_pct > 0 && axi_rerr_pct < 100) begin
                  rv_rd = $random(seed_rerr);
                  il_randerr[il_free_idx] <= chance(axi_rerr_pct, rv_rd);
               end else
                  il_randerr[il_free_idx] <= (axi_rerr_pct >= 100);
            end
            if (rvalid) begin
               if (rready) begin
                  rvalid <= 1'b0;
                  rlast  <= 1'b0;
                  if (il_beat[il_cur] == 2'd3)
                     il_active[il_cur] <= 1'b0;
                  else
                     il_beat[il_cur] <= il_beat[il_cur] + 2'd1;
               end
            end else if (il_sel_valid && !r_stall_r) begin
               rvalid  <= 1'b1;
               rid     <= il_id[il_sel_idx];
               rresp   <= (is_err_line(il_tag[il_sel_idx]) ||
                           il_randerr[il_sel_idx]) ? 2'b10 : 2'b00;
               rlast   <= (il_beat[il_sel_idx] == 2'd3);
               il_cur  <= il_sel_idx;
               il_rr   <= il_sel_idx + 3'd1;
               begin : il_rsel
                  reg [511:0] l;
                  reg [111:0] e;
                  integer w;
                  w = hitway(il_set[il_sel_idx], il_tag[il_sel_idx]);
                  if (il_miss[il_sel_idx] || w == 8) begin
                     l = 512'd0; e = 112'd0;
                  end else begin
                     case (w)
                       0: begin l = lin0[il_set[il_sel_idx]]; e = ecc0[il_set[il_sel_idx]]; end
                       1: begin l = lin1[il_set[il_sel_idx]]; e = ecc1[il_set[il_sel_idx]]; end
                       2: begin l = lin2[il_set[il_sel_idx]]; e = ecc2[il_set[il_sel_idx]]; end
                       3: begin l = lin3[il_set[il_sel_idx]]; e = ecc3[il_set[il_sel_idx]]; end
                       4: begin l = lin4[il_set[il_sel_idx]]; e = ecc4[il_set[il_sel_idx]]; end
                       5: begin l = lin5[il_set[il_sel_idx]]; e = ecc5[il_set[il_sel_idx]]; end
                       6: begin l = lin6[il_set[il_sel_idx]]; e = ecc6[il_set[il_sel_idx]]; end
                       default: begin l = lin7[il_set[il_sel_idx]]; e = ecc7[il_set[il_sel_idx]]; end
                     endcase
                  end
                  case (il_beat[il_sel_idx])
                    2'd0: begin rdata <= l[511:384]; ruser <= e[111:84]; end
                    2'd1: begin rdata <= l[383:256]; ruser <= e[83:56];  end
                    2'd2: begin rdata <= l[255:128]; ruser <= e[55:28];  end
                    default: begin rdata <= l[127:0]; ruser <= e[27:0];  end
                  endcase
               end
            end
         end else begin
            // ---- default serialized read engine (original behavior) ----
            if (arvalid && arready && !r_busy) begin
               ar_en   <= 1'b0;
               r_busy  <= 1'b1;
               r_beat  <= 2'd0;
               r_tag   <= atag;
               r_set   <= aset;
               r_id    <= arid;
               r_miss  <= (hitway(aset, atag) == 4'd8);
               if (axi_rerr_pct > 0 && axi_rerr_pct < 100) begin
                  rv_rd = $random(seed_rerr);
                  r_randerr <= chance(axi_rerr_pct, rv_rd);
               end else
                  r_randerr <= (axi_rerr_pct >= 100);
            end
            if (r_busy) begin
               if (!rvalid) begin
                  if (!r_stall_r) begin
                     // present beat r_beat
                     rvalid <= 1'b1;
                     rid    <= r_id;
                     rresp  <= (is_err_line(r_tag) || r_randerr) ? 2'b10 : 2'b00;
                     rlast  <= (r_beat == 2'd3);
                     begin : rsel
                        reg [511:0] l;
                        reg [111:0] e;
                        integer w;
                        w = hitway(r_set, r_tag);
                        if (r_miss || w == 8) begin
                           l = 512'd0; e = 112'd0;
                        end else begin
                           case (w)
                             0: begin l = lin0[r_set]; e = ecc0[r_set]; end
                             1: begin l = lin1[r_set]; e = ecc1[r_set]; end
                             2: begin l = lin2[r_set]; e = ecc2[r_set]; end
                             3: begin l = lin3[r_set]; e = ecc3[r_set]; end
                             4: begin l = lin4[r_set]; e = ecc4[r_set]; end
                             5: begin l = lin5[r_set]; e = ecc5[r_set]; end
                             6: begin l = lin6[r_set]; e = ecc6[r_set]; end
                             default: begin l = lin7[r_set]; e = ecc7[r_set]; end
                           endcase
                        end
                        case (r_beat)
                          2'd0: begin rdata <= l[511:384]; ruser <= e[111:84]; end
                          2'd1: begin rdata <= l[383:256]; ruser <= e[83:56];  end
                          2'd2: begin rdata <= l[255:128]; ruser <= e[55:28];  end
                          default: begin rdata <= l[127:0]; ruser <= e[27:0];  end
                        endcase
                     end
                  end
               end else if (rready) begin
                  // beat taken
                  if (r_beat == 2'd3) begin
                     rvalid  <= 1'b0;
                     rlast   <= 1'b0;
                     r_busy  <= 1'b0;
                     ar_en   <= 1'b1;
                  end else begin
                     rvalid <= 1'b0;    // re-present next cycle (1-cycle bubble, fine for v1)
                     rlast  <= 1'b0;
                  end
                  r_beat <= r_beat + 2'd1;
               end
            end
         end
      end
   end

   // ----------------------------------------------------------------
   // write engine: accept AW when idle, then 4 W beats, then BRESP.
   // WSTRB is expected all-ones (full-line writes); partial strobes are
   // honored per-byte anyway.  Random stalls gate the ready outputs and
   // defer BVALID assertion (never deassert an asserted BVALID).
   // ----------------------------------------------------------------
   reg        w_busy;
   reg        wpend;     // commit armed, fires next cycle
   reg [1:0]  w_beat;
   reg [9:0]  w_set;
   reg [33:0] w_tag;
   reg [511:0] w_line;
   reg [111:0] w_ecc;
   reg        w_en;
   reg        aw_en;
   reg        aw_stall_r, w_stall_r, b_stall_r;
   reg        w_randerr;
   reg        b_pend;
   reg [1:0]  b_pend_resp;
   integer    bi;

   always @(*) awready = aw_en & ~aw_stall_r;
   always @(*) wready  = w_en  & ~w_stall_r;

   always @(posedge clk) begin
      if (!rst_l) begin
         aw_en   <= 1'b1;
         w_en    <= 1'b0;
         bvalid  <= 1'b0;
         w_busy  <= 1'b0;
         wpend   <= 1'b0;
         w_beat  <= 2'd0;
         w_randerr <= 1'b0;
         b_pend  <= 1'b0;
         b_pend_resp <= 2'b00;
         aw_stall_r <= 1'b0;
         w_stall_r  <= 1'b0;
         b_stall_r  <= 1'b0;
      end else begin
         // per-cycle random channel stalls (no RNG consumption at pct=0)
         if (axi_aw_stall_pct > 0 && axi_aw_stall_pct < 100) begin
            rv_wr = $random(seed_aw);
            aw_stall_r <= chance(axi_aw_stall_pct, rv_wr);
         end else
            aw_stall_r <= (axi_aw_stall_pct >= 100);
         if (axi_w_stall_pct > 0 && axi_w_stall_pct < 100) begin
            rv_wr = $random(seed_w);
            w_stall_r <= chance(axi_w_stall_pct, rv_wr);
         end else
            w_stall_r <= (axi_w_stall_pct >= 100);
         if (axi_b_stall_pct > 0 && axi_b_stall_pct < 100) begin
            rv_wr = $random(seed_b);
            b_stall_r <= chance(axi_b_stall_pct, rv_wr);
         end else
            b_stall_r <= (axi_b_stall_pct >= 100);

         if (wpend) begin
            // commit the fully-assembled line (final beat included)
            wpend <= 1'b0;
            begin : wcommit
               integer w;
               w = hitway(w_set, w_tag);
               if (w == 8) begin
                  if (!vld0[w_set])      w = 0;
                  else if (!vld1[w_set]) w = 1;
                  else if (!vld2[w_set]) w = 2;
                  else if (!vld3[w_set]) w = 3;
                  else if (!vld4[w_set]) w = 4;
                  else if (!vld5[w_set]) w = 5;
                  else if (!vld6[w_set]) w = 6;
                  else if (!vld7[w_set]) w = 7;
                  else                   w = lru[w_set];
               end
               case (w)
                 0: begin vld0[w_set] <= 1'b1; tag0[w_set] <= w_tag; lin0[w_set] <= w_line; ecc0[w_set] <= w_ecc; end
                 1: begin vld1[w_set] <= 1'b1; tag1[w_set] <= w_tag; lin1[w_set] <= w_line; ecc1[w_set] <= w_ecc; end
                 2: begin vld2[w_set] <= 1'b1; tag2[w_set] <= w_tag; lin2[w_set] <= w_line; ecc2[w_set] <= w_ecc; end
                 3: begin vld3[w_set] <= 1'b1; tag3[w_set] <= w_tag; lin3[w_set] <= w_line; ecc3[w_set] <= w_ecc; end
                 4: begin vld4[w_set] <= 1'b1; tag4[w_set] <= w_tag; lin4[w_set] <= w_line; ecc4[w_set] <= w_ecc; end
                 5: begin vld5[w_set] <= 1'b1; tag5[w_set] <= w_tag; lin5[w_set] <= w_line; ecc5[w_set] <= w_ecc; end
                 6: begin vld6[w_set] <= 1'b1; tag6[w_set] <= w_tag; lin6[w_set] <= w_line; ecc6[w_set] <= w_ecc; end
                 default: begin vld7[w_set] <= 1'b1; tag7[w_set] <= w_tag; lin7[w_set] <= w_line; ecc7[w_set] <= w_ecc; end
               endcase
               lru[w_set] <= (w == 7) ? 3'd0 : w + 1;
            end
            if (b_stall_r) begin
               b_pend      <= 1'b1;
               b_pend_resp <= (is_err_line(w_tag) || w_randerr) ? 2'b10 : 2'b00;
            end else begin
               bvalid <= 1'b1;
               bid    <= 4'h0;
               bresp  <= (is_err_line(w_tag) || w_randerr) ? 2'b10 : 2'b00;
            end
         end
         if (b_pend && !bvalid && !b_stall_r) begin
            b_pend <= 1'b0;
            bvalid <= 1'b1;
            bid    <= 4'h0;
            bresp  <= b_pend_resp;
         end
         if (awvalid && awready) begin
            aw_en  <= 1'b0;
            w_en   <= 1'b1;
            w_busy <= 1'b1;
            w_beat <= 2'd0;
            w_set  <= wset;
            w_tag  <= wtag;
            w_line <= 512'd0;
            w_ecc  <= 112'd0;
            if (axi_werr_pct > 0 && axi_werr_pct < 100) begin
               rv_wr = $random(seed_werr);
               w_randerr <= chance(axi_werr_pct, rv_wr);
            end else
               w_randerr <= (axi_werr_pct >= 100);
         end
         if (wvalid && wready) begin
            // merge the beat (full strobes in practice)
            for (bi = 0; bi < 16; bi = bi + 1) begin
               if (wstrb[bi]) begin
                  case (w_beat)
                    2'd0: w_line[511 - bi*8 -: 8] <= wdata[127 - bi*8 -: 8];
                    2'd1: w_line[383 - bi*8 -: 8] <= wdata[127 - bi*8 -: 8];
                    2'd2: w_line[255 - bi*8 -: 8] <= wdata[127 - bi*8 -: 8];
                    default: w_line[127 - bi*8 -: 8] <= wdata[127 - bi*8 -: 8];
                  endcase
               end
            end
            case (w_beat)
              2'd0: w_ecc[111:84] <= wuser;
              2'd1: w_ecc[83:56]  <= wuser;
              2'd2: w_ecc[55:28]  <= wuser;
              default: w_ecc[27:0] <= wuser;
            endcase
            if (wlast) begin
               // final beat merge and commit cannot share an edge:
               // the nonblocking merge above is invisible here.  Arm
               // the commit; it fires next cycle with the full line.
               w_en   <= 1'b0;
               wpend  <= 1'b1;
               w_busy <= 1'b0;
            end else begin
               w_beat <= w_beat + 2'd1;
            end
         end
         if (bvalid && bready) begin
            bvalid <= 1'b0;
            aw_en  <= 1'b1;
         end
      end
   end

   // ----------------------------------------------------------------
   // error injection: up to 4 line PAs[39:6] flagged erroring; reads
   // of them return SLVERR on every beat, writes get BRESP SLVERR.
   reg [33:0] err_tab [0:3];
   reg [3:0]  err_vld;
   initial err_vld = 4'b0000;
   task set_err;
      input [33:0] line_pa;
      input [1:0]  slot;
      begin
         err_tab[slot] = line_pa;
         err_vld[slot] = 1'b1;
      end
   endtask
   task clear_err;
      input [1:0] slot;
      begin
         err_vld[slot] = 1'b0;
      end
   endtask
   function is_err_line;
      input [33:0] t;
      integer ei;
      begin
         is_err_line = 1'b0;
         for (ei = 0; ei < 4; ei = ei + 1)
            if (err_vld[ei] && err_tab[ei] == t)
               is_err_line = 1'b1;
      end
   endfunction

   // ----------------------------------------------------------------
   // backdoor tasks - same names/semantics as dram_l2mem so the bench
   // preload/flip flow ports mechanically.  Addresses are byte PAs.
   // ----------------------------------------------------------------
   task mem_clear;
      integer i;
      begin
         for (i = 0; i < SETS; i = i + 1)
            begin
               vld0[i] = 1'b0; vld1[i] = 1'b0; vld2[i] = 1'b0; vld3[i] = 1'b0;
               vld4[i] = 1'b0; vld5[i] = 1'b0; vld6[i] = 1'b0; vld7[i] = 1'b0;
               lru[i] = 3'd0;
            end
      end
   endtask

   task mem_write64;
      input [39:0] byte_pa;
      input [63:0] data;
      integer w;
      reg [9:0]  s;
      reg [33:0] t;
      reg [511:0] l;
      reg [111:0] e;
      integer byte_in_line;
      begin
         s = byte_pa[15:6];
         t = byte_pa[39:6];
         w = hitway(s, t);
         if (w == 8) begin
            if (!vld0[s])      w = 0;
            else if (!vld1[s]) w = 1;
            else if (!vld2[s]) w = 2;
            else if (!vld3[s]) w = 3;
            else if (!vld4[s]) w = 4;
            else if (!vld5[s]) w = 5;
            else if (!vld6[s]) w = 6;
            else if (!vld7[s]) w = 7;
            else               w = lru[s];
            case (w)
              0: begin l = lin0[s]; e = ecc0[s]; end
              1: begin l = lin1[s]; e = ecc1[s]; end
              2: begin l = lin2[s]; e = ecc2[s]; end
              3: begin l = lin3[s]; e = ecc3[s]; end
              4: begin l = lin4[s]; e = ecc4[s]; end
              5: begin l = lin5[s]; e = ecc5[s]; end
              6: begin l = lin6[s]; e = ecc6[s]; end
              default: begin l = lin7[s]; e = ecc7[s]; end
            endcase
            begin : vchk
               reg vv;
               case (w)
                 0: vv = vld0[s];
                 1: vv = vld1[s];
                 2: vv = vld2[s];
                 3: vv = vld3[s];
                 4: vv = vld4[s];
                 5: vv = vld5[s];
                 6: vv = vld6[s];
                 default: vv = vld7[s];
               endcase
               if (!vv) begin l = 512'd0; e = 112'd0; end
            end
         end else begin
            case (w)
              0: begin l = lin0[s]; e = ecc0[s]; end
              1: begin l = lin1[s]; e = ecc1[s]; end
              2: begin l = lin2[s]; e = ecc2[s]; end
              3: begin l = lin3[s]; e = ecc3[s]; end
              4: begin l = lin4[s]; e = ecc4[s]; end
              5: begin l = lin5[s]; e = ecc5[s]; end
              6: begin l = lin6[s]; e = ecc6[s]; end
              default: begin l = lin7[s]; e = ecc7[s]; end
            endcase
         end
         byte_in_line = byte_pa[5:0];
         // big-endian line image: byte 0 is bits [511:504]
         l[511 - byte_in_line*8 -: 8] = data[63:56];
         l[511 - (byte_in_line+1)*8 -: 8] = data[55:48];
         l[511 - (byte_in_line+2)*8 -: 8] = data[47:40];
         l[511 - (byte_in_line+3)*8 -: 8] = data[39:32];
         l[511 - (byte_in_line+4)*8 -: 8] = data[31:24];
         l[511 - (byte_in_line+5)*8 -: 8] = data[23:16];
         l[511 - (byte_in_line+6)*8 -: 8] = data[15:8];
         l[511 - (byte_in_line+7)*8 -: 8] = data[7:0];
         // recompute ecc for the containing 128b chunk
         begin : recce
            integer chunk;
            reg [27:0] ne;
            chunk = byte_in_line[5:4];
            ne = ecc28_of(l[511 - chunk*128 -: 128]);
            case (chunk)
              0: e[111:84] = ne;
              1: e[83:56]  = ne;
              2: e[55:28]  = ne;
              default: e[27:0] = ne;
            endcase
         end
         case (w)
           0: begin vld0[s] = 1'b1; tag0[s] = t; lin0[s] = l; ecc0[s] = e; end
           1: begin vld1[s] = 1'b1; tag1[s] = t; lin1[s] = l; ecc1[s] = e; end
           2: begin vld2[s] = 1'b1; tag2[s] = t; lin2[s] = l; ecc2[s] = e; end
           3: begin vld3[s] = 1'b1; tag3[s] = t; lin3[s] = l; ecc3[s] = e; end
           4: begin vld4[s] = 1'b1; tag4[s] = t; lin4[s] = l; ecc4[s] = e; end
           5: begin vld5[s] = 1'b1; tag5[s] = t; lin5[s] = l; ecc5[s] = e; end
           6: begin vld6[s] = 1'b1; tag6[s] = t; lin6[s] = l; ecc6[s] = e; end
           default: begin vld7[s] = 1'b1; tag7[s] = t; lin7[s] = l; ecc7[s] = e; end
         endcase
      end
   endtask

   task mem_read64;
      input  [39:0] byte_pa;
      output [63:0] data;
      integer w;
      reg [9:0]  s;
      reg [33:0] t;
      reg [511:0] l;
      integer byte_in_line;
      begin
         s = byte_pa[15:6];
         t = byte_pa[39:6];
         w = hitway(s, t);
         if (w == 8) begin
            data = 64'd0;
         end else begin
            case (w)
              0: l = lin0[s];
              1: l = lin1[s];
              2: l = lin2[s];
              3: l = lin3[s];
              4: l = lin4[s];
              5: l = lin5[s];
              6: l = lin6[s];
              default: l = lin7[s];
            endcase
            byte_in_line = byte_pa[5:0];
            data = {l[511 - byte_in_line*8 -: 8],
                    l[511 - (byte_in_line+1)*8 -: 8],
                    l[511 - (byte_in_line+2)*8 -: 8],
                    l[511 - (byte_in_line+3)*8 -: 8],
                    l[511 - (byte_in_line+4)*8 -: 8],
                    l[511 - (byte_in_line+5)*8 -: 8],
                    l[511 - (byte_in_line+6)*8 -: 8],
                    l[511 - (byte_in_line+7)*8 -: 8]};
         end
      end
   endtask

   // mem_flip: corrupt the selected bits of the containing 32-bit word
   // WITHOUT touching stored ecc - the RAS injection primitive.  Same
   // bit-position semantics as dram_l2mem's mem_flip: sh = 32*(15-bpa[5:2]),
   // xor the line with ({480'b0, mask} << sh).  A line not present in the
   // sparse store is a no-op.
   task mem_flip;
      input [39:0] bpa;
      input [31:0] mask;
      integer w;
      integer sh;
      reg [9:0]  s;
      reg [33:0] t;
      begin
         s = bpa[15:6];
         t = bpa[39:6];
         sh = 32 * (15 - bpa[5:2]);
         w = hitway(s, t);
         if (w != 8) begin
            case (w)
              0: lin0[s] = lin0[s] ^ ({480'b0, mask} << sh);
              1: lin1[s] = lin1[s] ^ ({480'b0, mask} << sh);
              2: lin2[s] = lin2[s] ^ ({480'b0, mask} << sh);
              3: lin3[s] = lin3[s] ^ ({480'b0, mask} << sh);
              4: lin4[s] = lin4[s] ^ ({480'b0, mask} << sh);
              5: lin5[s] = lin5[s] ^ ({480'b0, mask} << sh);
              6: lin6[s] = lin6[s] ^ ({480'b0, mask} << sh);
              default: lin7[s] = lin7[s] ^ ({480'b0, mask} << sh);
            endcase
         end
      end
   endtask

   function [27:0] ecc28_of;
      input [127:0] d;
      reg [6:0] c0, c1, c2, c3;
      begin
         c0 = ecc7_of(d[127:96]);
         c1 = ecc7_of(d[95:64]);
         c2 = ecc7_of(d[63:32]);
         c3 = ecc7_of(d[31:0]);
         ecc28_of = {c0, c1, c2, c3};
      end
   endfunction
   function [6:0] ecc7_of;
      input [31:0] d;
      reg [6:0] c;
      reg x;
      begin
         c[0] = d[0]^d[1]^d[3]^d[4]^d[6]^d[8]^d[10]^d[11]^d[13]^d[15]^d[17]^d[19]^d[21]^d[23]^d[25]^d[26]^d[28]^d[30];
         c[1] = d[0]^d[2]^d[3]^d[5]^d[6]^d[9]^d[10]^d[12]^d[13]^d[16]^d[17]^d[20]^d[21]^d[24]^d[25]^d[27]^d[28]^d[31];
         c[2] = d[1]^d[2]^d[3]^d[7]^d[8]^d[9]^d[10]^d[14]^d[15]^d[16]^d[17]^d[22]^d[23]^d[24]^d[25]^d[29]^d[30]^d[31];
         // canonical SECDED: c3 has NO d[31]; c[6] is the p6 overall
         // parity, not 0 - see the matching comment in
         // port/rtl/t1_l2mem_axi_ch.v.  Both must stay bit-identical to
         // zzecc_sctag_ecc39 or the RAS injection semantics break.
         c[3] = d[4]^d[5]^d[6]^d[7]^d[8]^d[9]^d[10]^d[18]^d[19]^d[20]^d[21]^d[22]^d[23]^d[24]^d[25];
         c[4] = d[11]^d[12]^d[13]^d[14]^d[15]^d[16]^d[17]^d[18]^d[19]^d[20]^d[21]^d[22]^d[23]^d[24]^d[25];
         c[5] = d[26]^d[27]^d[28]^d[29]^d[30]^d[31];
         x    = d[2]^d[5]^d[7]^d[9]^d[12]^d[14]^d[16]^d[18]^d[20]^d[22]^d[24]^d[27]^d[29]^d[31];
         c[6] = c[1]^c[2]^c[3]^c[4]^c[5]^x;
         ecc7_of = c;
      end
   endfunction

endmodule
