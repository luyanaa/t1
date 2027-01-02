// =====================================================================
// port/env/dram_be_adapter.v - the only place in the bench that knows
// how the DRAM backend is wired.
//
// Everything the *bench* has to do to the backing store (clear it, load
// an image into it, read a word back) goes through these tasks, and
// everything the *checker* needs to observe (committed write-backs) comes
// out of these ports.  Swapping dram_l2mem for the original dram.v / DIMM
// path, or later for an AXI4 bridge, is a change to this file alone.
//
// Rules this adapter exists to enforce:
//   clear/preload are pre-run only (the bench arms the core afterwards),
//   read64 is observation only, and a write-back report is only produced
//   by a real memory-side commit inside the model - never by the bench.
//
// Item-6 P0: the commit report is a PER-BANK event vector sampled every
// clk, not one shared pulse.  The old else-if chain kept only the first
// bank committing in a cycle, wb_multi was never set (dead), and two
// commits in consecutive cycles held the pulse high so the consumer's
// @(posedge wb_pulse) never fired for the second - events were silently
// lost both ways.  A per-bank vector also gives a future AXI bridge the
// same interface: sample the banks, present one event per beat.
// =====================================================================

`timescale 1ps/1ps
module dram_be_adapter(
   output reg [3:0]    wb_vld,     // bit k: bank k committed a 64B line this clk
   output reg [3:0]    wb_reg,     // bit k: 1 = boot window, 0 = RAM window
   output reg [159:0]  wb_idx,     // 40b per bank: FULL byte PA of the committed line
   output reg [2047:0] wb_data     // 512b per bank: the full line as committed
);

   // ---- clocks -------------------------------------------------------
   // dram_gclk is forced to the bench clock by cmp_top_env; sampling it
   // here keeps that one XMR out of the rest of the bench.
   wire be_clk = cmp_top.iop.cmp_gclk;   // the clock the model itself runs on

   task clear_all;
      begin
         cmp_top.iop.dram02.l2mem_ch0.mem_clear();
         cmp_top.iop.dram02.l2mem_ch1.mem_clear();
         cmp_top.iop.dram13.l2mem_ch0.mem_clear();
         cmp_top.iop.dram13.l2mem_ch1.mem_clear();
      end
   endtask

   // Image load.  Legal only before the bench arms the core; cmp_top_env
   // calls it exclusively from boot_load_image / boot_image_init.
   task preload_write;
      input [39:0] pa;
      input [63:0] val;
      begin
         // each channel ignores addresses outside its own windows
         cmp_top.iop.dram02.l2mem_ch0.mem_write64(pa, val);
         cmp_top.iop.dram02.l2mem_ch1.mem_write64(pa, val);
         cmp_top.iop.dram13.l2mem_ch0.mem_write64(pa, val);
         cmp_top.iop.dram13.l2mem_ch1.mem_write64(pa, val);
      end
   endtask
   // round-63 OS-platform fast preload: whole 64B line per call.
   // ~8x cheaper than preload_write per byte covered because the
   // endpoint performs one wide store instead of 8 RMWs.
   task preload_line;
      input [39:0] pa;          // line base (64B aligned)
      input [511:0] line_image;
      begin
         cmp_top.iop.dram02.l2mem_ch0.mem_write_line(pa, line_image);
         cmp_top.iop.dram02.l2mem_ch1.mem_write_line(pa, line_image);
         cmp_top.iop.dram13.l2mem_ch0.mem_write_line(pa, line_image);
         cmp_top.iop.dram13.l2mem_ch1.mem_write_line(pa, line_image);
      end
   endtask
   // precomputed-ECC variant: see axi_sram_sparse.mem_write_line_ecc
   task preload_line_ecc;
      input [39:0] pa;
      input [511:0] line_image;
      input [111:0] ecc_image;
      begin
         cmp_top.iop.dram02.l2mem_ch0.mem_write_line_ecc(pa, line_image, ecc_image);
         cmp_top.iop.dram02.l2mem_ch1.mem_write_line_ecc(pa, line_image, ecc_image);
         cmp_top.iop.dram13.l2mem_ch0.mem_write_line_ecc(pa, line_image, ecc_image);
         cmp_top.iop.dram13.l2mem_ch1.mem_write_line_ecc(pa, line_image, ecc_image);
      end
   endtask

   // R14: flip data bits in the RAM window without touching the stored
   // ECC - the way a failing DDR part would (dram_l2mem mem_flip).
   // Applied to all four channel arrays: every channel backs the whole
   // RAM window (identical copies), so the victim line is corrupted no
   // matter which channel the PA hashes to.
   task mem_flip_all;
      input [39:0] pa;
      input [31:0] mask;
      begin
         cmp_top.iop.dram02.l2mem_ch0.mem_flip(pa, mask);
         cmp_top.iop.dram02.l2mem_ch1.mem_flip(pa, mask);
         cmp_top.iop.dram13.l2mem_ch0.mem_flip(pa, mask);
         cmp_top.iop.dram13.l2mem_ch1.mem_flip(pa, mask);
      end
   endtask

   // Read one 64-bit word.  `ch` is the channel that owns the line -
   // 0..3 = dram02/0, dram02/1, dram13/0, dram13/1.
   task read64;
      input  [1:0]  ch;
      input  [39:0] pa;
      output [63:0] val;
      begin
         case (ch)
           2'd0: cmp_top.iop.dram02.l2mem_ch0.mem_read64(pa, val);
           2'd1: cmp_top.iop.dram02.l2mem_ch1.mem_read64(pa, val);
           2'd2: cmp_top.iop.dram13.l2mem_ch0.mem_read64(pa, val);
           default: cmp_top.iop.dram13.l2mem_ch1.mem_read64(pa, val);
         endcase
      end
   endtask

   // Full 64B line, for post-commit checks.  Local words, then one
   // concatenation: passing part-selects of an output straight into
   // another task's output is legal but fragile.
   task read_line;
      input  [1:0]   ch;
      input  [39:0]  pa;
      output [511:0] val;
      integer k;
      reg [63:0] w;
      begin
         for (k = 0; k < 8; k = k + 1) begin
            read64(ch, pa + 8*k, w);
            val[511 - 64*k -: 64] = w;
         end
      end
   endtask

   // ---- write-back commit monitor ------------------------------------
   // A commit is the model's own beat-7 event; the data is the same
   // concatenation the model stores, taken before the clock edge.  All
   // four banks are sampled independently in the same always block: two
   // commits in the same cycle set two wb_vld bits, and the consumer
   // walks all four banks every clk, so nothing is lost.
   //   bank 0 = dram02/l2mem_ch0   bank 1 = dram02/l2mem_ch1
   //   bank 2 = dram13/l2mem_ch0   bank 3 = dram13/l2mem_ch1
   reg legacy_note_printed;

   always @(posedge be_clk) begin
      wb_vld <= 4'b0;
`ifdef RTL_AXI_DRAM
      // AXI backend: lm_wr_done pulses at BRESP, after the model has
      // already committed the line.  wshift is the full assembled line,
      // wline_pa is PA[39:6] (34 bits), the full physical line address.
      // wb_idx carries the FULL 40-bit byte PA of the committed line:
      //   normal : {wline_pa[33:0], 6'b0}
      //   boot   : 40'hfff0000000 + {wline_pa[13:0], 6'b0} (existing
      //            boot/register-window special case, encoded directly)
      if (cmp_top.iop.dram02.aximem.l2mem_ad0.lm_wr_done) begin
         wb_vld[0]      <= 1'b1;
         wb_data[511:0] <= cmp_top.iop.dram02.aximem.l2mem_ad0.wshift;
         if (cmp_top.iop.dram02.aximem.l2mem_ad0.wline_pa[33:14] == 20'hFFF00) begin
            wb_reg[0]    <= 1'b1;
            wb_idx[39:0] <= 40'hfff0000000 +
                            {20'b0, cmp_top.iop.dram02.aximem.l2mem_ad0.wline_pa[13:0], 6'b0};
         end else begin
            wb_reg[0]    <= 1'b0;
            wb_idx[39:0] <= {cmp_top.iop.dram02.aximem.l2mem_ad0.wline_pa[33:0], 6'b0};
         end
      end
      if (cmp_top.iop.dram02.aximem.l2mem_ad1.lm_wr_done) begin
         wb_vld[1]          <= 1'b1;
         wb_data[1023:512]  <= cmp_top.iop.dram02.aximem.l2mem_ad1.wshift;
         if (cmp_top.iop.dram02.aximem.l2mem_ad1.wline_pa[33:14] == 20'hFFF00) begin
            wb_reg[1]    <= 1'b1;
            wb_idx[79:40] <= 40'hfff0000000 +
                             {20'b0, cmp_top.iop.dram02.aximem.l2mem_ad1.wline_pa[13:0], 6'b0};
         end else begin
            wb_reg[1]    <= 1'b0;
            wb_idx[79:40] <= {cmp_top.iop.dram02.aximem.l2mem_ad1.wline_pa[33:0], 6'b0};
         end
      end
      if (cmp_top.iop.dram13.aximem.l2mem_ad0.lm_wr_done) begin
         wb_vld[2]          <= 1'b1;
         wb_data[1535:1024] <= cmp_top.iop.dram13.aximem.l2mem_ad0.wshift;
         if (cmp_top.iop.dram13.aximem.l2mem_ad0.wline_pa[33:14] == 20'hFFF00) begin
            wb_reg[2]    <= 1'b1;
            wb_idx[119:80] <= 40'hfff0000000 +
                              {20'b0, cmp_top.iop.dram13.aximem.l2mem_ad0.wline_pa[13:0], 6'b0};
         end else begin
            wb_reg[2]    <= 1'b0;
            wb_idx[119:80] <= {cmp_top.iop.dram13.aximem.l2mem_ad0.wline_pa[33:0], 6'b0};
         end
      end
      if (cmp_top.iop.dram13.aximem.l2mem_ad1.lm_wr_done) begin
         wb_vld[3]          <= 1'b1;
         wb_data[2047:1536] <= cmp_top.iop.dram13.aximem.l2mem_ad1.wshift;
         if (cmp_top.iop.dram13.aximem.l2mem_ad1.wline_pa[33:14] == 20'hFFF00) begin
            wb_reg[3]    <= 1'b1;
            wb_idx[159:120] <= 40'hfff0000000 +
                               {20'b0, cmp_top.iop.dram13.aximem.l2mem_ad1.wline_pa[13:0], 6'b0};
         end else begin
            wb_reg[3]    <= 1'b0;
            wb_idx[159:120] <= {cmp_top.iop.dram13.aximem.l2mem_ad1.wline_pa[33:0], 6'b0};
         end
      end
`else
      // Legacy (non-AXI) dram_l2mem model: TRUNCATED address model.  It
      // only keeps a 14/16-bit wline_idx (PA[19:6]/PA[21:6]) and a
      // 1-bit wreg window flag; it models fixed 1 MB boot / 4 MB RAM
      // windows, not the full 40-bit PA space.  Reconstruct the byte PA
      // with the same fixed window bases the consumer used to apply so
      // the full-PA port stays aligned for mapped legacy addresses:
      //   wreg=1 -> 40'hfff0000000 + {14'b0, {4'b0,wline_idx}, 6'b0}
      //   wreg=0 -> 40'h0f0000000  + {14'b0, {4'b0,wline_idx}, 6'b0}
      if (!legacy_note_printed) begin
         legacy_note_printed = 1'b1;
         $display("[dram_be_adapter] NOTE: legacy TRUNCATED memory model (no full PA); wb PA reconstructed from wline_idx+wreg window base");
      end
      if (cmp_top.iop.dram02.l2mem_ch0.wr_busy &&
          cmp_top.iop.dram02.l2mem_ch0.wr_data_vld &&
          cmp_top.iop.dram02.l2mem_ch0.wbeat == 3'd7 &&
          cmp_top.iop.dram02.l2mem_ch0.wvalid) begin
         wb_vld[0]      <= 1'b1;
         wb_reg[0]      <= cmp_top.iop.dram02.l2mem_ch0.wreg;
         wb_idx[39:0]   <= (cmp_top.iop.dram02.l2mem_ch0.wreg ? 40'hfff0000000 : 40'h0f0000000) +
                           {14'b0, {4'b0, cmp_top.iop.dram02.l2mem_ch0.wline_idx}, 6'b0};
         wb_data[511:0] <= {cmp_top.iop.dram02.l2mem_ch0.wshift[447:0],
                            cmp_top.iop.dram02.l2mem_ch0.wr_data};
      end
      if (cmp_top.iop.dram02.l2mem_ch1.wr_busy &&
          cmp_top.iop.dram02.l2mem_ch1.wr_data_vld &&
          cmp_top.iop.dram02.l2mem_ch1.wbeat == 3'd7 &&
          cmp_top.iop.dram02.l2mem_ch1.wvalid) begin
         wb_vld[1]        <= 1'b1;
         wb_reg[1]        <= cmp_top.iop.dram02.l2mem_ch1.wreg;
         wb_idx[79:40]    <= (cmp_top.iop.dram02.l2mem_ch1.wreg ? 40'hfff0000000 : 40'h0f0000000) +
                             {14'b0, {4'b0, cmp_top.iop.dram02.l2mem_ch1.wline_idx}, 6'b0};
         wb_data[1023:512] <= {cmp_top.iop.dram02.l2mem_ch1.wshift[447:0],
                               cmp_top.iop.dram02.l2mem_ch1.wr_data};
      end
      if (cmp_top.iop.dram13.l2mem_ch0.wr_busy &&
          cmp_top.iop.dram13.l2mem_ch0.wr_data_vld &&
          cmp_top.iop.dram13.l2mem_ch0.wbeat == 3'd7 &&
          cmp_top.iop.dram13.l2mem_ch0.wvalid) begin
         wb_vld[2]         <= 1'b1;
         wb_reg[2]         <= cmp_top.iop.dram13.l2mem_ch0.wreg;
         wb_idx[119:80]    <= (cmp_top.iop.dram13.l2mem_ch0.wreg ? 40'hfff0000000 : 40'h0f0000000) +
                              {14'b0, {4'b0, cmp_top.iop.dram13.l2mem_ch0.wline_idx}, 6'b0};
         wb_data[1535:1024] <= {cmp_top.iop.dram13.l2mem_ch0.wshift[447:0],
                                cmp_top.iop.dram13.l2mem_ch0.wr_data};
      end
      if (cmp_top.iop.dram13.l2mem_ch1.wr_busy &&
          cmp_top.iop.dram13.l2mem_ch1.wr_data_vld &&
          cmp_top.iop.dram13.l2mem_ch1.wbeat == 3'd7 &&
          cmp_top.iop.dram13.l2mem_ch1.wvalid) begin
         wb_vld[3]         <= 1'b1;
         wb_reg[3]         <= cmp_top.iop.dram13.l2mem_ch1.wreg;
         wb_idx[159:120]   <= (cmp_top.iop.dram13.l2mem_ch1.wreg ? 40'hfff0000000 : 40'h0f0000000) +
                              {14'b0, {4'b0, cmp_top.iop.dram13.l2mem_ch1.wline_idx}, 6'b0};
         wb_data[2047:1536] <= {cmp_top.iop.dram13.l2mem_ch1.wshift[447:0],
                                cmp_top.iop.dram13.l2mem_ch1.wr_data};
      end
`endif
   end

   initial begin
      wb_vld  = 4'b0;
      wb_reg  = 4'b0;
      wb_idx  = 160'b0;
      legacy_note_printed = 1'b0;
      wb_data = 2048'b0;
   end

endmodule
