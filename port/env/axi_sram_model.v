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
// Storage is a sparse 4-way associative hash over PA[39:6] (1024 sets):
// simulation traffic footprints are thousands of lines, not gigabytes.
// Reads of never-written lines return zeros with OKAY (like real SRAM
// power-on state would be, minus the Xs).  Write allocate.
//
// Verilog-2005, single clock, no async reset dependency.
// Backdoor tasks for the bench: mem_write64/mem_read64/mem_flip/mem_clear
// with the same names/semantics as dram_l2mem's, so dram_be_adapter's
// preload/RAS-injection flow ports mechanically.
// Error injection knobs (plusargs) live in the testbench, not here.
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
   // sparse line store: 1024 sets x 4 ways, keyed by PA[39:6].
   // way storage: valid, tag[33:0], line[511:0], ecc[111:0]
   // ----------------------------------------------------------------
   localparam SETS = 1024;
   reg         vld0 [0:SETS-1];
   reg         vld1 [0:SETS-1];
   reg         vld2 [0:SETS-1];
   reg         vld3 [0:SETS-1];
   reg [33:0]  tag0 [0:SETS-1]; reg [511:0] lin0 [0:SETS-1]; reg [111:0] ecc0 [0:SETS-1];
   reg [33:0]  tag1 [0:SETS-1]; reg [511:0] lin1 [0:SETS-1]; reg [111:0] ecc1 [0:SETS-1];
   reg [33:0]  tag2 [0:SETS-1]; reg [511:0] lin2 [0:SETS-1]; reg [111:0] ecc2 [0:SETS-1];
   reg [33:0]  tag3 [0:SETS-1]; reg [511:0] lin3 [0:SETS-1]; reg [111:0] ecc3 [0:SETS-1];
   reg [1:0]   lru  [0:SETS-1];

   integer ii;
   initial begin
      for (ii = 0; ii < SETS; ii = ii + 1) begin
         vld0[ii] = 1'b0; vld1[ii] = 1'b0; vld2[ii] = 1'b0; vld3[ii] = 1'b0;
         lru[ii] = 2'd0;
      end
   end

   wire [9:0]  aset = araddr[15:6];
   wire [33:0] atag = araddr[39:6];
   wire [9:0]  wset = awaddr[15:6];
   wire [33:0] wtag = awaddr[39:6];

   // lookup helpers (combinational, 4-way)
   function [2:0] hitway;
      input [9:0]  s;
      input [33:0] t;
      begin
         if (vld0[s] && tag0[s] == t)      hitway = 3'd0;
         else if (vld1[s] && tag1[s] == t) hitway = 3'd1;
         else if (vld2[s] && tag2[s] == t) hitway = 3'd2;
         else if (vld3[s] && tag3[s] == t) hitway = 3'd3;
         else                                hitway = 3'd7;   // miss
      end
   endfunction

   // ----------------------------------------------------------------
   // read engine: accept one AR at a time (arready only when idle),
   // then stream 4 beats.  Multiple masters' ARs are serialized here -
   // interleaving across IDs is therefore impossible in v1, which is
   // the most conservative legal AXI behavior.
   // ----------------------------------------------------------------
   reg        r_busy;
   reg [1:0]  r_beat;
   reg [33:0] r_tag;
   reg [9:0]  r_set;
   reg [3:0]  r_id;
   reg        r_miss;

   always @(posedge clk) begin
      if (!rst_l) begin
         arready <= 1'b1;
         rvalid  <= 1'b0;
         rlast   <= 1'b0;
         r_busy  <= 1'b0;
         r_beat  <= 2'd0;
      end else begin
         if (arvalid && arready && !r_busy) begin
            arready <= 1'b0;
            r_busy  <= 1'b1;
            r_beat  <= 2'd0;
            r_tag   <= atag;
            r_set   <= aset;
            r_id    <= arid;
            r_miss  <= (hitway(aset, atag) == 3'd7);
         end
         if (r_busy) begin
            if (!rvalid) begin
               // present beat r_beat
               rvalid <= 1'b1;
               rid    <= r_id;
               rresp  <= is_err_line(r_tag) ? 2'b10 : 2'b00;
               rlast  <= (r_beat == 2'd3);
               begin : rsel
                  reg [511:0] l;
                  reg [111:0] e;
                  integer w;
                  w = hitway(r_set, r_tag);
                  if (r_miss || w == 7) begin
                     l = 512'd0; e = 112'd0;
                  end else begin
                     case (w)
                       0: begin l = lin0[r_set]; e = ecc0[r_set]; end
                       1: begin l = lin1[r_set]; e = ecc1[r_set]; end
                       2: begin l = lin2[r_set]; e = ecc2[r_set]; end
                       default: begin l = lin3[r_set]; e = ecc3[r_set]; end
                     endcase
                  end
                  case (r_beat)
                    2'd0: begin rdata <= l[511:384]; ruser <= e[111:84]; end
                    2'd1: begin rdata <= l[383:256]; ruser <= e[83:56];  end
                    2'd2: begin rdata <= l[255:128]; ruser <= e[55:28];  end
                    default: begin rdata <= l[127:0]; ruser <= e[27:0];  end
                  endcase
               end
            end else if (rready) begin
               // beat taken
               if (r_beat == 2'd3) begin
                  rvalid  <= 1'b0;
                  rlast   <= 1'b0;
                  r_busy  <= 1'b0;
                  arready <= 1'b1;
               end else begin
                  rvalid <= 1'b0;    // re-present next cycle (1-cycle bubble, fine for v1)
                  rlast  <= 1'b0;
               end
               r_beat <= r_beat + 2'd1;
            end
         end
      end
   end

   // ----------------------------------------------------------------
   // write engine: accept AW when idle, then 4 W beats, then BRESP.
   // WSTRB is expected all-ones (full-line writes); partial strobes are
   // honored per-byte anyway.
   // ----------------------------------------------------------------
   reg        w_busy;
   reg        wpend;     // commit armed, fires next cycle
   reg [1:0]  w_beat;
   reg [9:0]  w_set;
   reg [33:0] w_tag;
   reg [511:0] w_line;
   reg [111:0] w_ecc;
   integer    bi;

   always @(posedge clk) begin
      if (!rst_l) begin
         awready <= 1'b1;
         wready  <= 1'b0;
         bvalid  <= 1'b0;
         w_busy  <= 1'b0;
         wpend   <= 1'b0;
         w_beat  <= 2'd0;
      end else begin
         if (wpend) begin
            // commit the fully-assembled line (final beat included)
            wpend <= 1'b0;
            begin : wcommit
               integer w;
               w = hitway(w_set, w_tag);
               if (w == 7) begin
                  if (!vld0[w_set])      w = 0;
                  else if (!vld1[w_set]) w = 1;
                  else if (!vld2[w_set]) w = 2;
                  else if (!vld3[w_set]) w = 3;
                  else                   w = lru[w_set];
               end
               case (w)
                 0: begin vld0[w_set] <= 1'b1; tag0[w_set] <= w_tag; lin0[w_set] <= w_line; ecc0[w_set] <= w_ecc; end
                 1: begin vld1[w_set] <= 1'b1; tag1[w_set] <= w_tag; lin1[w_set] <= w_line; ecc1[w_set] <= w_ecc; end
                 2: begin vld2[w_set] <= 1'b1; tag2[w_set] <= w_tag; lin2[w_set] <= w_line; ecc2[w_set] <= w_ecc; end
                 default: begin vld3[w_set] <= 1'b1; tag3[w_set] <= w_tag; lin3[w_set] <= w_line; ecc3[w_set] <= w_ecc; end
               endcase
               lru[w_set] <= (w == 3) ? 2'd0 : w + 1;
            end
            bvalid <= 1'b1;
            bid    <= 4'h0;
            bresp  <= is_err_line(w_tag) ? 2'b10 : 2'b00;
         end
         if (awvalid && awready) begin
            awready <= 1'b0;
            wready  <= 1'b1;
            w_busy  <= 1'b1;
            w_beat  <= 2'd0;
            w_set   <= wset;
            w_tag   <= wtag;
            w_line  <= 512'd0;
            w_ecc   <= 112'd0;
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
               wready <= 1'b0;
               wpend  <= 1'b1;
               w_busy <= 1'b0;
            end else begin
               w_beat <= w_beat + 2'd1;
            end
         end
         if (bvalid && bready) begin
            bvalid  <= 1'b0;
            awready <= 1'b1;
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
            begin vld0[i] = 1'b0; vld1[i] = 1'b0; vld2[i] = 1'b0; vld3[i] = 1'b0; end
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
         if (w == 7) begin
            if (!vld0[s])      w = 0;
            else if (!vld1[s]) w = 1;
            else if (!vld2[s]) w = 2;
            else if (!vld3[s]) w = 3;
            else               w = lru[s];
            case (w)
              0: begin l = lin0[s]; e = ecc0[s]; end
              1: begin l = lin1[s]; e = ecc1[s]; end
              2: begin l = lin2[s]; e = ecc2[s]; end
              default: begin l = lin3[s]; e = ecc3[s]; end
            endcase
            begin : vchk
               reg vv;
               case (w)
                 0: vv = vld0[s];
                 1: vv = vld1[s];
                 2: vv = vld2[s];
                 default: vv = vld3[s];
               endcase
               if (!vv) begin l = 512'd0; e = 112'd0; end
            end
         end else begin
            case (w)
              0: begin l = lin0[s]; e = ecc0[s]; end
              1: begin l = lin1[s]; e = ecc1[s]; end
              2: begin l = lin2[s]; e = ecc2[s]; end
              default: begin l = lin3[s]; e = ecc3[s]; end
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
           default: begin vld3[s] = 1'b1; tag3[s] = t; lin3[s] = l; ecc3[s] = e; end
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
         if (w == 7) begin
            data = 64'd0;
         end else begin
            case (w)
              0: l = lin0[s];
              1: l = lin1[s];
              2: l = lin2[s];
              default: l = lin3[s];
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
         if (w != 7) begin
            case (w)
              0: lin0[s] = lin0[s] ^ ({480'b0, mask} << sh);
              1: lin1[s] = lin1[s] ^ ({480'b0, mask} << sh);
              2: lin2[s] = lin2[s] ^ ({480'b0, mask} << sh);
              default: lin3[s] = lin3[s] ^ ({480'b0, mask} << sh);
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
