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
// =====================================================================

`timescale 1ps/1ps

module dram_be_adapter(
   output reg         wb_pulse,   // one clk per committed 64B line
   output reg [1:0]   wb_ch,      // 0..3 = dram02/0, dram02/1, dram13/0, dram13/1
   output reg [15:0]  wb_idx,     // model line index (64B lines)
   output reg [511:0] wb_data,    // the full line as committed
   output reg         wb_multi    // two commits in one clk: report is partial
);

   // ---- clocks -------------------------------------------------------
   // dram_gclk is forced to the bench clock by cmp_top_env; sampling it
   // here keeps that one XMR out of the rest of the bench.
   wire be_clk = cmp_top.iop.dram_gclk;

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

   task read64;
      input  [39:0] pa;
      output [63:0] val;
      begin
         cmp_top.iop.dram02.l2mem_ch0.mem_read64(pa, val);
      end
   endtask

   // ---- write-back commit monitor ------------------------------------
   // A commit is the model's own beat-7 event; the data is the same
   // concatenation the model stores, taken before the clock edge.
   always @(posedge be_clk) begin
      wb_pulse <= 1'b0;
      wb_multi <= 1'b0;
      if (cmp_top.iop.dram02.l2mem_ch0.wr_busy &&
          cmp_top.iop.dram02.l2mem_ch0.wr_data_vld &&
          cmp_top.iop.dram02.l2mem_ch0.wbeat == 3'd7 &&
          cmp_top.iop.dram02.l2mem_ch0.wvalid) begin
         wb_pulse <= 1'b1;
         wb_ch    <= 2'd0;
         wb_idx   <= cmp_top.iop.dram02.l2mem_ch0.wline_idx;
         wb_data  <= {cmp_top.iop.dram02.l2mem_ch0.wshift[447:0],
                      cmp_top.iop.dram02.l2mem_ch0.wr_data};
      end else if (cmp_top.iop.dram02.l2mem_ch1.wr_busy &&
                   cmp_top.iop.dram02.l2mem_ch1.wr_data_vld &&
                   cmp_top.iop.dram02.l2mem_ch1.wbeat == 3'd7 &&
                   cmp_top.iop.dram02.l2mem_ch1.wvalid) begin
         wb_pulse <= 1'b1;
         wb_ch    <= 2'd1;
         wb_idx   <= cmp_top.iop.dram02.l2mem_ch1.wline_idx;
         wb_data  <= {cmp_top.iop.dram02.l2mem_ch1.wshift[447:0],
                      cmp_top.iop.dram02.l2mem_ch1.wr_data};
      end else if (cmp_top.iop.dram13.l2mem_ch0.wr_busy &&
                   cmp_top.iop.dram13.l2mem_ch0.wr_data_vld &&
                   cmp_top.iop.dram13.l2mem_ch0.wbeat == 3'd7 &&
                   cmp_top.iop.dram13.l2mem_ch0.wvalid) begin
         wb_pulse <= 1'b1;
         wb_ch    <= 2'd2;
         wb_idx   <= cmp_top.iop.dram13.l2mem_ch0.wline_idx;
         wb_data  <= {cmp_top.iop.dram13.l2mem_ch0.wshift[447:0],
                      cmp_top.iop.dram13.l2mem_ch0.wr_data};
      end else if (cmp_top.iop.dram13.l2mem_ch1.wr_busy &&
                   cmp_top.iop.dram13.l2mem_ch1.wr_data_vld &&
                   cmp_top.iop.dram13.l2mem_ch1.wbeat == 3'd7 &&
                   cmp_top.iop.dram13.l2mem_ch1.wvalid) begin
         wb_pulse <= 1'b1;
         wb_ch    <= 2'd3;
         wb_idx   <= cmp_top.iop.dram13.l2mem_ch1.wline_idx;
         wb_data  <= {cmp_top.iop.dram13.l2mem_ch1.wshift[447:0],
                      cmp_top.iop.dram13.l2mem_ch1.wr_data};
      end
   end

   initial begin
      wb_pulse = 1'b0;
      wb_ch    = 2'd0;
      wb_idx   = 16'd0;
      wb_data  = 512'b0;
      wb_multi = 1'b0;
   end

endmodule
