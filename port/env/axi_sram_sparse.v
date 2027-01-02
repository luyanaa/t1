// ---------------------------------------------------------------------
// axi_sram_sparse.v - SPARSE PAGE simulation AXI4 memory for the OS
// platform stage (round 63+, component C2).  NOT synthesizable hardware:
// it is the memory-side endpoint the synthesizable t1_axi_line_master
// talks to in simulation.  A real FPGA/DDR backend replaces this module,
// not the master.
//
// Derivation: a mechanical storage-layer transformation of the proven
// axi_sram_model.v (same read/write/interleave engines, same stress
// plusargs, same ECC sideband, same full-line write contract).  The one
// architectural change is the backing store granularity:
//
//   axi_sram_model: 64B line entries  (pool-capped at 32768 lines =
//                     2 MiB - the diagnostic-suite memory)
//   axi_sram_sparse: 4 KiB page entries, allocated on first touch, keyed
//                     by the full physical PAGE address PA[39:12].  The
//                     pool scales to hundreds of MiB of guest capacity
//                     with host memory proportional to the page working
//                     set (measured round-63: page-table fixed cost is
//                     ~64x smaller per unit capacity than a line pool,
//                     and touched cost is per-page, matching the OS's
//                     own page-granular usage).
//
// Correctness invariants inherited unchanged:
//   * full-PA keyed, no eviction, no aliasing: two addresses collide
//     only if they are the same page; an entry is never recycled, so a
//     write can never destroy or inherit unrelated content.
//   * pool exhaustion is FATAL, never a silent drop.
//   * reads of never-written lines return zeros with OKAY.
//
// New invariant of the page store (critical): the hash bucket of every
// key is a function of the PAGE key PA[39:12] ONLY.  Lines of one page
// share exactly one entry; if the bucket depended on the line index,
// a second line of the same page could miss the existing entry and
// allocate a duplicate, splitting the page's data across two entries.
//
// WRITE CONTRACT (identical to axi_sram_model, round-62): full-line
// writes only - AWLEN=3/AWSIZE=4/AWBURST=INCR, WSTRB=16'hffff on every
// beat, WLAST exactly on the 4th beat, AWADDR 64-byte aligned.  Any
// violation dies with a named $fatal.
//
// Capacity: POOLPAGES x 4 KiB per instance (default 131072 pages =
// 512 MiB per instance).  +axi_max_lines=<n> (name kept for harness
// compatibility) soft-caps live PAGE entries - note the granularity
// change when porting overflow benches: distinct lines inside one page
// count once.
// ---------------------------------------------------------------------

module axi_sram_sparse (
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
   // sparse main-memory line store, keyed by the FULL line PA[39:6].
   //   entry: line PA[39:6], 512b line, 112b ECC sideband, chain link
   // separate chaining over NSETS buckets: a lookup walks one short
   // chain (no 64K-entry scan per access), and an entry is never
   // recycled, so a write can never destroy an unrelated line.
   // ----------------------------------------------------------------
   parameter integer POOLPAGES = 131072;        // page entries (power of two)
   parameter integer NSETS     = 65536;         // hash buckets (power of two)
   parameter integer NSETBITS  = 16;            // log2(NSETS)
   localparam integer POOL = POOLPAGES;         // entry-count alias used below

   integer     head  [0:NSETS-1];               // bucket -> first entry (-1 = none)
   reg [27:0]   ent_key  [0:POOL-1];            // page key PA[39:12]
   // round-63 OS-platform performance rewrite: FLAT per-line arrays.
   // The original page-megaword shape (ent_pdat[POOL][32768]) forced a
   // full 32Kbit copy on every access because vvp cannot part-select a
   // memory word in place; measured ~25us/word on the preload path and
   // minutes of pure preload wall-time per boot.  Flattened, a line
   // access is a single indexed 512-bit transfer (~30x cheaper) with
   // identical external semantics.  Index = slot*64 + line_in_page,
   // where line_in_page is PA[11:6].
   reg [511:0]   ent_lines [0:POOL*64-1];       // line data, byte 0 at [511:504]
   reg [111:0]   ent_lecc  [0:POOL*64-1];       // 4x28b chunk ECC per line
   integer     ent_next [0:POOL-1];             // chain link (-1 = end)
   integer     ent_used;                        // allocated entries
   integer     alloc_ptr;                      // bump allocator

   integer ii;
   initial begin
      ent_used  = 0;
      alloc_ptr = 0;
      for (ii = 0; ii < NSETS; ii = ii + 1)
         head[ii] = -1;
      for (ii = 0; ii < POOL; ii = ii + 1) begin
         ent_key[ii] = 28'd0;
         ent_next[ii] = -1;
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
   integer axi_max_lines;                // soft cap on live line entries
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
      // soft cap on the number of live line entries.  Default = the whole
      // pool.  A bench may lower it to prove the overflow path is FATAL
      // and not a silent drop.
      if (!$value$plusargs("axi_max_lines=%d", axi_max_lines))
         axi_max_lines = POOL;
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
      if (axi_max_lines < 0) axi_max_lines = 0;
      if (axi_max_lines > POOL) axi_max_lines = POOL;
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
         $display("axi_sram_sparse: seed=%0h ar=%0d r=%0d aw=%0d w=%0d b=%0d rerr=%0d werr=%0d interleave=%0d",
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

   // full line PA of the current request (byte PA = {pa[39:6], 6'b0})
   wire [33:0] atag = araddr[39:6];
   wire [33:0] wtag = awaddr[39:6];

   // ----------------------------------------------------------------
   // table lookup: hash the full line PA into a bucket and walk the
   // bucket's chain.
   //   find_slot : entry holding the key, or -1 when absent
   //   alloc_line: fresh entry for a key, or -1 when the pool is full
   // ----------------------------------------------------------------
   // hash the PAGE key into a bucket.  The input is the full line key
   // PA[39:6] but ONLY its page part [33:6] may influence the result:
   // lines of one page share one entry and must always land in the same
   // bucket (see the header invariant).
   function integer bucket_of;
      input [33:0] k;
      reg [67:0] p;
      begin
         p = {34'd0, k[33:6]} * 68'd2654435761;
         bucket_of = p[47 -: NSETBITS];
      end
   endfunction

   // find_slot: entry holding the key, or -1 when absent
   function integer find_slot;
      input [33:0] k;
      integer b, e;
      integer found;
      begin
         find_slot = -1;
         found = 0;
         b = bucket_of(k);
         e = head[b];
         while (e >= 0 && !found) begin
            if (ent_key[e] == k[33:6]) begin
               find_slot = e;
               found = 1;
            end else begin
               e = ent_next[e];
            end
         end
      end
   endfunction

   // alloc_line: allocate a fresh entry for the key and link it into its
   // bucket's chain.  Returns -1 when the pool is exhausted - the
   // caller turns that into a FATAL overflow: main memory must never
   // drop a line silently.  Entries are NEVER recycled, so a new line
   // can never inherit a dead line's data or ECC.
   function integer alloc_line;
      input [33:0] k;
      integer b, n, e;
      begin
         alloc_line = -1;
         if (alloc_ptr < POOL && ent_used < axi_max_lines) begin
            e = alloc_ptr;
            alloc_ptr = alloc_ptr + 1;
            ent_used = ent_used + 1;
            ent_key[e]  = k[33:6];
            ent_next[e] = -1;
            // a fresh entry always starts with zeroed data AND zeroed
            // ECC: no recycled slot's bytes or ECC can leak into a new
            // line.  Enforced here, in the single allocation point.
            begin : zlines
               integer z;
               for (z = 0; z < 64; z = z + 1) begin
                  ent_lines[e*64+z] = 512'd0;
                  ent_lecc[e*64+z]  = 112'd0;
               end
            end
            b = bucket_of(k);
            n = head[b];
            if (n < 0) head[b] = e;
            else begin
               while (ent_next[n] >= 0)
                  n = ent_next[n];
               ent_next[n] = e;
            end
            alloc_line = e;
         end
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
   reg [33:0] r_key;      // full line PA of the request in flight
   reg [3:0]  r_id;
   reg        r_miss;
   reg        r_randerr;

   reg        ar_en;
   reg        ar_stall_r, r_stall_r;

   // interleave-mode state
   reg        il_active [0:7];
   reg [3:0]  il_id     [0:7];
   reg [33:0] il_key    [0:7];   // full line PA per outstanding read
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
         il_key[il_init_i]    = 34'd0;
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
            il_key[il_rst_i]     <= 34'd0;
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
               il_key[il_free_idx]     <= atag;
               il_beat[il_free_idx]    <= 2'd0;
               il_miss[il_free_idx]    <= (find_slot(atag) < 0);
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
               rresp   <= (is_err_line(il_key[il_sel_idx]) ||
                           il_randerr[il_sel_idx]) ? 2'b10 : 2'b00;
               rlast   <= (il_beat[il_sel_idx] == 2'd3);
               il_cur  <= il_sel_idx;
               il_rr   <= il_sel_idx + 3'd1;
               begin : il_rsel
                  reg [511:0] l;
                  reg [111:0] e;
                  integer sl;
                  sl = find_slot(il_key[il_sel_idx]);
                  if (il_miss[il_sel_idx] || sl < 0) begin
                     l = 512'd0; e = 112'd0;
                  end else begin
                     l = ent_lines[sl*64 + il_key[il_sel_idx][5:0]];
                     e = ent_lecc[sl*64 + il_key[il_sel_idx][5:0]];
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
               r_key   <= atag;
               r_id    <= arid;
               r_miss  <= (find_slot(atag) < 0);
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
                     rresp  <= (is_err_line(r_key) || r_randerr) ? 2'b10 : 2'b00;
                     rlast  <= (r_beat == 2'd3);
                     begin : rsel
                        reg [511:0] l;
                        reg [111:0] e;
                        integer sl;
                        sl = find_slot(r_key);
                        if (r_miss || sl < 0) begin
                           l = 512'd0; e = 112'd0;
                        end else begin
                           l = ent_lines[sl*64 + r_key[5:0]];
                           e = ent_lecc[sl*64 + r_key[5:0]];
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
   // Full-line writes ONLY - AxLEN/AxSIZE/AxBURST/WSTRB/WLAST violations
   // are fatal (see the write contract in the header).  Random stalls
   // gate the ready outputs and defer BVALID assertion (never deassert
   // an asserted BVALID).
   // ----------------------------------------------------------------
   reg        w_busy;
   reg        wpend;     // commit armed, fires next cycle
   reg [1:0]  w_beat;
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
               integer sl;
               sl = find_slot(w_tag);
               if (sl < 0) begin
                  // fresh line: allocate an entry.  alloc_line zeroes
                  // data + ECC, so no stale bytes or stale ECC of a
                  // recycled entry can leak into a new line (the old
                  // set-associative model copied the victim's image
                  // across).  The AXI path then commits the COMPLETE
                  // 64B line image, which subsumes the zeroing.
                  sl = alloc_line(w_tag);
                  if (sl < 0) begin
                     $display("[axi_sram_sparse] FATAL: main-memory line table overflow at PA %h (entries=%0d pool=%0d)",
                              {w_tag, 6'b0}, ent_used, POOL);
                     $fatal(1, "axi_sram_sparse: main-memory line table overflow - the line was NOT stored");
                  end
               end
               // the AXI path carries a whole 64B line image (4 beats of
               // 16B) plus its 4x28b ECC sideband, so the committed image
               // is the written one - the same full-line overwrite the
               // set-associative model did.
               ent_lines[sl*64 + w_tag[5:0]] <= w_line;
               ent_lecc[sl*64 + w_tag[5:0]] <= w_ecc;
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
            // round-62: the full-line write contract is ENFORCED, not
            // assumed - a burst that does not cover exactly one 64B line
            // would be committed as a full line with zero-filled holes.
            if (awlen !== 8'd3)
               $fatal(1, "axi_sram_sparse: write contract violation - AWLEN=%0d, must be 3 (4 beats x 16B = one 64B line; no partial/sub-line writes are supported)", awlen);
            if (awsize !== 3'd4)
               $fatal(1, "axi_sram_sparse: write contract violation - AWSIZE=%0d, must be 4 (16B beats)", awsize);
            if (awburst !== 2'b01)
               $fatal(1, "axi_sram_sparse: write contract violation - AWBURST=%b, must be INCR (01)", awburst);
            if (awaddr[5:0] !== 6'b0)
               $fatal(1, "axi_sram_sparse: write contract violation - AWADDR=%h is not 64-byte aligned (the model commits whole lines keyed on PA[39:6]; an unaligned burst would silently relocate to the truncated line)", awaddr);
            aw_en  <= 1'b0;
            w_en   <= 1'b1;
            w_busy <= 1'b1;
            w_beat <= 2'd0;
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
            // round-62: full strobes on every beat - a partial beat would
            // silently zero the unstrobed bytes of the committed line.
            if (wstrb !== 16'hffff)
               $fatal(1, "axi_sram_sparse: write contract violation - WSTRB=%h on beat %0d, must be ffff (full-line writes only; no read-merge exists)", wstrb, w_beat);
            if (wlast && (w_beat !== 2'd3))
               $fatal(1, "axi_sram_sparse: write contract violation - WLAST arrived on beat %0d, must be beat 3", w_beat);
            if (!wlast && (w_beat === 2'd3))
               $fatal(1, "axi_sram_sparse: write contract violation - beat 3 without WLAST (burst longer than one line)");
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
         for (i = 0; i < NSETS; i = i + 1) begin
            head[i] = -1;
         end
         alloc_ptr = 0;
         // NOTE (round-63 OS platform): the data/ECC arrays are NOT
         // bulk-zeroed here.  Soundness: entries are reachable only
         // through hash chains, chains only reference entries below
         // alloc_ptr, and alloc_line() fully zeroes data+ECC at
         // allocation time - so no stale content can ever be read.
         // The bulk zero cost dominated boot wall-time: 131072 x 32Kbit
         // wide writes per instance x 4 instances measured tens of
         // minutes in vvp before the image loader even started.
         for (i = 0; i < POOL; i = i + 1) begin
            ent_key[i]  = 28'd0;
            ent_next[i] = -1;
         end
         ent_used = 0;
      end
   endtask

   // Backdoor 64-bit write.  Same semantics as dram_l2mem's mem_write64:
   // merge the 8 bytes into the containing 64B line, big-endian line image
   // (line byte 0 is bits [511:504]), then recompute the ECC of every
   // 16B chunk the write touched.
   //
   // The line is looked up by the FULL line PA[39:6] - two different lines
   // can never alias each other, whatever their set/tag split would be.
   // A line that is not present yet is allocated with zeroed data AND zeroed
   // ECC before the merge, so a fresh line never inherits bytes or ECC from
   // a recycled slot.
   task mem_write64;
      input [39:0] byte_pa;
      input [63:0] data;
      integer sl;
      integer byte_in_line;
      reg [511:0] l;
      reg [111:0] e;
      begin
         sl = find_slot(byte_pa[39:6]);
         if (sl < 0) begin
            sl = alloc_line(byte_pa[39:6]);
            if (sl < 0) begin
               $display("[axi_sram_sparse] FATAL: main-memory line table overflow at PA %h (entries=%0d slots=%0d)",
                        {byte_pa[39:6], 6'b0}, ent_used, POOL);
               $fatal(1, "axi_sram_sparse: main-memory line table overflow - the line was NOT stored");
            end
            // alloc_line already zeroed data + ECC: no recycled slot's
            // bytes or ECC can leak into a new line.
         end
         l = ent_lines[sl*64 + byte_pa[11:6]];
         e = ent_lecc[sl*64 + byte_pa[11:6]];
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
         // recompute the ECC of every 16B chunk the 8 bytes touched
         begin : recce
            integer chunk;
            integer last_chunk;
            reg [27:0] ne;
            chunk      = byte_in_line[5:4];
            last_chunk = (byte_in_line + 7) >> 4;
            if (last_chunk > 3) last_chunk = 3;
            for (chunk = chunk; chunk <= last_chunk; chunk = chunk + 1) begin
               ne = ecc28_of(l[511 - chunk*128 -: 128]);
               case (chunk)
                 0: e[111:84] = ne;
                 1: e[83:56]  = ne;
                 2: e[55:28]  = ne;
                 default: e[27:0] = ne;
               endcase
            end
         end
         ent_lines[sl*64 + byte_pa[11:6]] = l;
         ent_lecc[sl*64 + byte_pa[11:6]] = e;
      end
   endtask

   // ----------------------------------------------------------------
   // round-63 OS-platform preload fast path.  mem_write64 costs one
   // 512-bit copy-in + one copy-out (+ECC copies) per 8-byte word, which
   // measured ~25us/word in vvp - a 2.6M-word kernel image needed over
   // an hour of pure preload.  The dense-image loader writes whole
   // consecutive lines; this task stores a full line with ONE wide
   // write per array and per-chunk ECC.  Bit layout and ECC packing
   // are byte-identical to what eight mem_write64 calls would produce
   // (verified shape-for-shape against the byte loop: data[63:56] is
   // byte 0 -> line[511:504]).
   // ----------------------------------------------------------------
   task mem_write_line;
      input [39:0] byte_pa;        // line base, PA[5:0] ignored
      input [511:0] line_image;
      integer sl;
      integer chunk;
      reg [111:0] e;
      reg [27:0] ne;
      begin
         sl = find_slot(byte_pa[39:6]);
         if (sl < 0) begin
            sl = alloc_line(byte_pa[39:6]);
            if (sl < 0) begin
               $display("[axi_sram_sparse] FATAL: main-memory line table overflow at PA %h (entries=%0d slots=%0d)",
                        {byte_pa[39:6], 6'b0}, ent_used, POOL);
               $fatal(1, "axi_sram_sparse: main-memory line table overflow - the line was NOT stored");
            end
         end
         e = 112'd0;
         for (chunk = 0; chunk < 4; chunk = chunk + 1) begin
            ne = ecc28_of(line_image[511 - chunk*128 -: 128]);
            case (chunk)
              0: e[111:84] = ne;
              1: e[83:56]  = ne;
              2: e[55:28]  = ne;
              default: e[27:0] = ne;
            endcase
         end
         ent_lines[sl*64 + byte_pa[11:6]] = line_image;
         ent_lecc[sl*64 + byte_pa[11:6]] = e;
      end
   endtask

   // round-63 OS-platform preload fast path variant: ECC supplied
   // precomputed (the image generator computes it in Python with the
   // bit-identical function).  The vectorized ecc28_of still costs
   // ~30s of vvp time per kernel image; precomputed ECC removes ECC
   // from preload entirely.  The bench spot-checks sampled lines
   // against the in-model computation at load time, so a generator
   // bug is caught loudly instead of corrupting memory silently.
   task mem_write_line_ecc;
      input [39:0] byte_pa;
      input [511:0] line_image;
      input [111:0] ecc_image;
      integer sl;
      begin
         sl = find_slot(byte_pa[39:6]);
         if (sl < 0) begin
            sl = alloc_line(byte_pa[39:6]);
            if (sl < 0) begin
               $display("[axi_sram_sparse] FATAL: main-memory line table overflow at PA %h (entries=%0d slots=%0d)",
                        {byte_pa[39:6], 6'b0}, ent_used, POOL);
               $fatal(1, "axi_sram_sparse: main-memory line table overflow - the line was NOT stored");
            end
         end
         ent_lines[sl*64 + byte_pa[11:6]] = line_image;
         ent_lecc[sl*64 + byte_pa[11:6]]  = ecc_image;
      end
   endtask

   task mem_read64;
      input  [39:0] byte_pa;
      output [63:0] data;
      integer sl;
      integer byte_in_line;
      reg [511:0] l;
      begin
         sl = find_slot(byte_pa[39:6]);
         if (sl < 0) begin
            data = 64'd0;         // never-written line reads as zeros
         end else begin
            l = ent_lines[sl*64 + byte_pa[11:6]];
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
      integer sl;
      integer sh;
      reg [511:0] l;
      begin
         sh = 32 * (15 - bpa[5:2]);
         sl = find_slot(bpa[39:6]);
         if (sl >= 0) begin
            l = ent_lines[sl*64 + bpa[11:6]];
            l = l ^ ({480'b0, mask} << sh);
            ent_lines[sl*64 + bpa[11:6]] = l;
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
         // round-63 performance rewrite: identical logic expressed as
         // mask + reduction-XOR.  ^(d & MASK) is bit-for-bit the same
         // xor-of-selected-bits (bitwise algebra: XOR reduction of a
         // masked word ignores masked-out zero bits), but compiles to
         // one wide vector op in vvp instead of ~20 scalar bit
         // extractions; measured as the dominant cost of line writes
         // (16 ecc7_of calls per line).  Correctness anchor: c3 has NO
         // d[31] and c[6] is overall parity, matching zzecc_sctag_ecc39
         // as documented below.  Masks were generated from the original
         // bit lists mechanically (scripts/eccmasks.py crosscheck).
         c[0] = ^(d & 32'h56aaad5b);
         c[1] = ^(d & 32'h9b33366d);
         c[2] = ^(d & 32'he3c3c78e);
         // canonical SECDED: c3 has NO d[31]; c[6] is the p6 overall
         // parity, not 0 - see the matching comment in
         // port/rtl/t1_l2mem_axi_ch.v.  Both must stay bit-identical to
         // zzecc_sctag_ecc39 or the RAS injection semantics break.
         c[3] = ^(d & 32'h03fc07f0);
         c[4] = ^(d & 32'h03fff800);
         c[5] = ^(d & 32'hfc000000);
         x    = ^(d & 32'ha95552a4);
         c[6] = c[1]^c[2]^c[3]^c[4]^c[5]^x;
         ecc7_of = c;
      end
   endfunction

endmodule
