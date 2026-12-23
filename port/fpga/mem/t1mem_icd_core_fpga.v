// ========== Copyright Header Begin ==========================================
//
// OpenSPARC T1 Processor File: t1mem_icd_core_fpga.v
// Copyright (c) 2006 Sun Microsystems, Inc.  All Rights Reserved.
// DO NOT ALTER OR REMOVE COPYRIGHT NOTICES.
//
// The above named program is free software; you can redistribute it and/or
// modify it under the terms of the GNU General Public
// License version 2 as published by the Free Software Foundation.
//
// The above named program is distributed in the hope that it will be
// useful, but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
// General Public License for more details.
//
// You should have received a copy of the GNU General Public
// License along with this work; if not, write to the Free Software
// Foundation, Inc., 51 Franklin St, Fifth Floor, Boston, MA 02110-1301, USA.
//
// ========== Copyright Header End ============================================
////////////////////////////////////////////////////////////////////////
// FPGA inference model for the L1 I$ data array (bw_r_icd).
//
// Alternative implementation of the t1mem_icd_core module interface.
// *** NEVER compile this file together with
// *** design/sys/iop/srams/rtl/t1mem_icd_core.v - same module name,
// *** alternative implementation.  Simulation regression uses the
// *** behavioral core; FPGA synthesis flists substitute this file.
//
// Organization: 256 lines x 4 words x 4 ways = 16 banks of 256 x 34b.
// Every bank has one synchronous read address (the shared line index) and
// one write port, so each bank is a natural single-port memory primitive.
// Read-data word selection happens after the bank outputs (q_* registers),
// which serve as the low-phase SA-latch equivalent; the output registers
// fetdata_s1/topdata_s1 sample that view at every posedge.
//
// Cycle-visible contract reproduced:
//   - shared 10-bit index, inputs and write data capture at posedge under
//     ~sehold; fetdata_s1/topdata_s1 update at EVERY posedge;
//   - fet reads word offset index_f[3:2], top forces index_f[2] to 1
//     (top_index = {index_f[11:3],1'b1});
//   - reversed write packing: worden[0]->word0=wrdata[135:102],
//     [1]->word1=[101:68], [2]->word2=[67:34], [3]->word3=[33:0],
//     per way wrway_f;
//   - rdreq_f=0 zeroes both read buses (visible after the s1 stage);
//   - rst_tri_en gates writes only; reset_l is not in the data path;
//   - read/write collision is functionally unreachable (fetch read requires
//     inst_access_bf, fill write requires ~inst_access_bf); the behavioral
//     all-X on collision is sim-only instrumentation.  This model returns
//     the natural pre-write (OLD) array data and the write still lands.
//
// Arrays are never initial-initialized; pipeline/control state is
// configuration-initialized to zero.
////////////////////////////////////////////////////////////////////////

module t1mem_icd_core(/*AUTOARG*/
   // Outputs
   icd_wsel_fetdata_s1, icd_wsel_topdata_s1, icd_fuse_repair_value, 
   icd_fuse_repair_en, 
   // Inputs
   rclk, se, reset_l, sehold, fdp_icd_index_bf, ifq_icd_index_bf, 
   fcl_icd_index_sel_ifq_bf, ifq_icd_wrway_bf, ifq_icd_worden_bf, 
   ifq_icd_wrdata_i2, fcl_icd_rdreq_bf, fcl_icd_wrreq_bf, 
   bist_ic_data, rst_tri_en, ifq_icd_data_sel_old_i2, 
   ifq_icd_data_sel_fill_i2, ifq_icd_data_sel_bist_i2, fuse_icd_wren, 
   fuse_icd_rid, fuse_icd_repair_value, fuse_icd_repair_en, 
   efc_spc_fuse_clk1
   );

   input          rclk, 
                  se,
                  reset_l;
   input          sehold;
   
   input [11:2]   fdp_icd_index_bf,    // index to write to/read from
                  ifq_icd_index_bf;
   input          fcl_icd_index_sel_ifq_bf;

   input [1:0]    ifq_icd_wrway_bf;    // way to write to
   input [3:0]    ifq_icd_worden_bf;   // word to write to (ignore index 1:0)
   input [135:0]  ifq_icd_wrdata_i2;   // 128b data, 4b sw, 4b parity

   input          fcl_icd_rdreq_bf,
		              fcl_icd_wrreq_bf;

   input [7:0]    bist_ic_data;        // needs to be expanded
   input          rst_tri_en;
   
   // datain mux selects
   input          ifq_icd_data_sel_old_i2,
                  ifq_icd_data_sel_fill_i2,
                  ifq_icd_data_sel_bist_i2;

   // efuse values for redundancy
   input         fuse_icd_wren;         
   input [3:0]   fuse_icd_rid;         
   input [7:0]   fuse_icd_repair_value;
   input [1:0]   fuse_icd_repair_en;

   // efuse non ovl clks
   input         efc_spc_fuse_clk1;  // use this clk to talk to fuse hdr
   // outputs
   output [135:0]  icd_wsel_fetdata_s1,
		               icd_wsel_topdata_s1;

   // redundancy reg read
   output [7:0]    icd_fuse_repair_value;
   output [1:0]    icd_fuse_repair_en;

   wire           clk;
   assign         clk = rclk;

   // ------------------------------------------------------------------
   // 16 banks of 256 x 34b (word 0..3 x way 0..3).  Never initialized.
   // ------------------------------------------------------------------
   (* ram_style = "block" *) reg [33:0] bank_w0y0 [0:255];
   (* ram_style = "block" *) reg [33:0] bank_w0y1 [0:255];
   (* ram_style = "block" *) reg [33:0] bank_w0y2 [0:255];
   (* ram_style = "block" *) reg [33:0] bank_w0y3 [0:255];
   (* ram_style = "block" *) reg [33:0] bank_w1y0 [0:255];
   (* ram_style = "block" *) reg [33:0] bank_w1y1 [0:255];
   (* ram_style = "block" *) reg [33:0] bank_w1y2 [0:255];
   (* ram_style = "block" *) reg [33:0] bank_w1y3 [0:255];
   (* ram_style = "block" *) reg [33:0] bank_w2y0 [0:255];
   (* ram_style = "block" *) reg [33:0] bank_w2y1 [0:255];
   (* ram_style = "block" *) reg [33:0] bank_w2y2 [0:255];
   (* ram_style = "block" *) reg [33:0] bank_w2y3 [0:255];
   (* ram_style = "block" *) reg [33:0] bank_w3y0 [0:255];
   (* ram_style = "block" *) reg [33:0] bank_w3y1 [0:255];
   (* ram_style = "block" *) reg [33:0] bank_w3y2 [0:255];
   (* ram_style = "block" *) reg [33:0] bank_w3y3 [0:255];

   // Registered bank read outputs (SA-stage equivalent).
   reg [33:0] q_w0y0, q_w0y1, q_w0y2, q_w0y3;
   reg [33:0] q_w1y0, q_w1y1, q_w1y2, q_w1y3;
   reg [33:0] q_w2y0, q_w2y1, q_w2y2, q_w2y3;
   reg [33:0] q_w3y0, q_w3y1, q_w3y2, q_w3y3;

   reg [135:0]  fetdata_s1;
   reg [135:0]  topdata_s1;

   reg [11:2]   index_f;
   reg          rdreq_f, wrreq_f;
   reg [3:0]    worden_f;
   reg [1:0]    wrway_f;
   reg [135:0]  wrdata_f;

   // Redundancy registers.
   reg [7:0]  red0_ev_row, red0_od_row;
   reg [9:0]  red0_ev_col, red0_od_col;
   reg [7:0]  red1_ev_row, red1_od_row;
   reg [9:0]  red1_ev_col, red1_od_col;
   reg [7:0]  red2_ev_row, red2_od_row;
   reg [9:0]  red2_ev_col, red2_od_col;
   reg [7:0]  red3_ev_row, red3_od_row;
   reg [9:0]  red3_ev_col, red3_od_col;
   reg [7:0]  icd_fuse_repair_value;
   reg [1:0]  icd_fuse_repair_en;

   // Configuration-initialized pipeline/control state (NOT the arrays).
   initial begin
      q_w0y0 = 34'b0; q_w0y1 = 34'b0; q_w0y2 = 34'b0; q_w0y3 = 34'b0;
      q_w1y0 = 34'b0; q_w1y1 = 34'b0; q_w1y2 = 34'b0; q_w1y3 = 34'b0;
      q_w2y0 = 34'b0; q_w2y1 = 34'b0; q_w2y2 = 34'b0; q_w2y3 = 34'b0;
      q_w3y0 = 34'b0; q_w3y1 = 34'b0; q_w3y2 = 34'b0; q_w3y3 = 34'b0;
      fetdata_s1 = 136'b0;
      topdata_s1 = 136'b0;
      index_f = 10'b0;
      rdreq_f = 1'b0;
      wrreq_f = 1'b0;
      worden_f = 4'b0;
      wrway_f = 2'b0;
      wrdata_f = 136'b0;
      red0_ev_row = 8'b0; red0_od_row = 8'b0;
      red1_ev_row = 8'b0; red1_od_row = 8'b0;
      red2_ev_row = 8'b0; red2_od_row = 8'b0;
      red3_ev_row = 8'b0; red3_od_row = 8'b0;
      red0_ev_col = 10'b0; red0_od_col = 10'b0;
      red1_ev_col = 10'b0; red1_od_col = 10'b0;
      red2_ev_col = 10'b0; red2_od_col = 10'b0;
      red3_ev_col = 10'b0; red3_od_col = 10'b0;
      icd_fuse_repair_value = 8'b0;
      icd_fuse_repair_en = 2'b0;
   end

   wire [11:2] index_bf = fcl_icd_index_sel_ifq_bf ? ifq_icd_index_bf
                                                   : fdp_icd_index_bf;

   wire [135:0] bist_data_expand =
       {bist_ic_data[1:0], {4{bist_ic_data[7:0]}},
        bist_ic_data[1:0], {4{bist_ic_data[7:0]}},
        bist_ic_data[1:0], {4{bist_ic_data[7:0]}},
        bist_ic_data[1:0], {4{bist_ic_data[7:0]}}};

   // mux3ds equivalent (one-hot selects; invalid selects are don't-care X).
   reg [135:0] next_wrdata_bf;
   always @* begin
      case ({ifq_icd_data_sel_bist_i2, ifq_icd_data_sel_fill_i2,
             ifq_icd_data_sel_old_i2})
        3'b001:  next_wrdata_bf = wrdata_f;
        3'b010:  next_wrdata_bf = ifq_icd_wrdata_i2;
        3'b100:  next_wrdata_bf = bist_data_expand;
        default: next_wrdata_bf = 136'bx;
      endcase
   end

   // Next-state captured values (sehold-aware).
   wire [11:2] index_n  = sehold ? index_f  : index_bf;
   wire        rdreq_n  = sehold ? rdreq_f  : fcl_icd_rdreq_bf;
   wire        wrreq_n  = sehold ? wrreq_f  : fcl_icd_wrreq_bf;
   wire [1:0]  wrway_n  = sehold ? wrway_f  : ifq_icd_wrway_bf;
   wire [3:0]  worden_n = sehold ? worden_f : ifq_icd_worden_bf;
   wire [135:0] wrdata_n = sehold ? wrdata_f : next_wrdata_bf;

   wire [7:0]  line_n   = index_n[11:4];
   wire [1:0]  word_n   = index_n[3:2];

   // Read word/top-word selects from the current post-edge state.
   wire [1:0]  rword   = index_f[3:2];
   wire [1:0]  topword = {index_f[3], 1'b1};

   wire [33:0] fet_w0 = (rword == 2'b00) ? q_w0y0 :
                        (rword == 2'b01) ? q_w1y0 :
                        (rword == 2'b10) ? q_w2y0 : q_w3y0;
   wire [33:0] fet_w1 = (rword == 2'b00) ? q_w0y1 :
                        (rword == 2'b01) ? q_w1y1 :
                        (rword == 2'b10) ? q_w2y1 : q_w3y1;
   wire [33:0] fet_w2 = (rword == 2'b00) ? q_w0y2 :
                        (rword == 2'b01) ? q_w1y2 :
                        (rword == 2'b10) ? q_w2y2 : q_w3y2;
   wire [33:0] fet_w3 = (rword == 2'b00) ? q_w0y3 :
                        (rword == 2'b01) ? q_w1y3 :
                        (rword == 2'b10) ? q_w2y3 : q_w3y3;

   wire [33:0] top_w0 = (topword == 2'b00) ? q_w0y0 :
                        (topword == 2'b01) ? q_w1y0 :
                        (topword == 2'b10) ? q_w2y0 : q_w3y0;
   wire [33:0] top_w1 = (topword == 2'b00) ? q_w0y1 :
                        (topword == 2'b01) ? q_w1y1 :
                        (topword == 2'b10) ? q_w2y1 : q_w3y1;
   wire [33:0] top_w2 = (topword == 2'b00) ? q_w0y2 :
                        (topword == 2'b01) ? q_w1y2 :
                        (topword == 2'b10) ? q_w2y2 : q_w3y2;
   wire [33:0] top_w3 = (topword == 2'b00) ? q_w0y3 :
                        (topword == 2'b01) ? q_w1y3 :
                        (topword == 2'b10) ? q_w2y3 : q_w3y3;

   wire [135:0] fetdata_read = {fet_w3, fet_w2, fet_w1, fet_w0};
   wire [135:0] topdata_read = {top_w3, top_w2, top_w1, top_w0};

   // Combinational read view (equivalent to SA-latch output).  Collision
   // returns the natural pre-write array data (behavioral X is sim-only).
   wire [135:0] fetdata_sa = rdreq_f ? fetdata_read : 136'b0;
   wire [135:0] topdata_sa = rdreq_f ? topdata_read : 136'b0;

   assign icd_wsel_fetdata_s1 = fetdata_s1;
   assign icd_wsel_topdata_s1 = topdata_s1;

   wire wr_fire = wrreq_n & ~rst_tri_en;

   // Main synchronous edge: capture, bank read, bank write, s1 output.
   always @(posedge clk) begin
      // Capture flops (sehold-aware).
      rdreq_f  <= rdreq_n;
      wrreq_f  <= wrreq_n;
      index_f  <= index_n;
      wrway_f  <= wrway_n;
      worden_f <= worden_n;
      wrdata_f <= wrdata_n;

      // Output pipeline stage: samples the SA view (pre-edge state).
      fetdata_s1 <= fetdata_sa;
      topdata_s1 <= topdata_sa;

      // Bank reads: all 16 banks at the captured line, pre-write contents.
      q_w0y0 <= bank_w0y0[line_n];
      q_w0y1 <= bank_w0y1[line_n];
      q_w0y2 <= bank_w0y2[line_n];
      q_w0y3 <= bank_w0y3[line_n];
      q_w1y0 <= bank_w1y0[line_n];
      q_w1y1 <= bank_w1y1[line_n];
      q_w1y2 <= bank_w1y2[line_n];
      q_w1y3 <= bank_w1y3[line_n];
      q_w2y0 <= bank_w2y0[line_n];
      q_w2y1 <= bank_w2y1[line_n];
      q_w2y2 <= bank_w2y2[line_n];
      q_w2y3 <= bank_w2y3[line_n];
      q_w3y0 <= bank_w3y0[line_n];
      q_w3y1 <= bank_w3y1[line_n];
      q_w3y2 <= bank_w3y2[line_n];
      q_w3y3 <= bank_w3y3[line_n];

      // Bank writes: reversed word packing, 4 words into wrway_n.
      if (wr_fire) begin
         case (wrway_n)
           2'b00: begin
              if (worden_n[0]) bank_w0y0[line_n] <= wrdata_n[135:102];
              if (worden_n[1]) bank_w1y0[line_n] <= wrdata_n[101:68];
              if (worden_n[2]) bank_w2y0[line_n] <= wrdata_n[67:34];
              if (worden_n[3]) bank_w3y0[line_n] <= wrdata_n[33:0];
           end
           2'b01: begin
              if (worden_n[0]) bank_w0y1[line_n] <= wrdata_n[135:102];
              if (worden_n[1]) bank_w1y1[line_n] <= wrdata_n[101:68];
              if (worden_n[2]) bank_w2y1[line_n] <= wrdata_n[67:34];
              if (worden_n[3]) bank_w3y1[line_n] <= wrdata_n[33:0];
           end
           2'b10: begin
              if (worden_n[0]) bank_w0y2[line_n] <= wrdata_n[135:102];
              if (worden_n[1]) bank_w1y2[line_n] <= wrdata_n[101:68];
              if (worden_n[2]) bank_w2y2[line_n] <= wrdata_n[67:34];
              if (worden_n[3]) bank_w3y2[line_n] <= wrdata_n[33:0];
           end
           2'b11: begin
              if (worden_n[0]) bank_w0y3[line_n] <= wrdata_n[135:102];
              if (worden_n[1]) bank_w1y3[line_n] <= wrdata_n[101:68];
              if (worden_n[2]) bank_w2y3[line_n] <= wrdata_n[67:34];
              if (worden_n[3]) bank_w3y3[line_n] <= wrdata_n[33:0];
           end
         endcase
      end
   end

   // ------------------------------------------------------------------
   // Redundancy registers (copied process structure from behavioral core).
   // ------------------------------------------------------------------
   always @(fuse_icd_rid or red0_ev_col or red0_ev_row
            or red0_od_col or red0_od_row or red1_ev_col
            or red1_ev_row or red1_od_col or red1_od_row
            or red2_ev_col or red2_ev_row or red2_od_col
            or red2_od_row or red3_ev_col or red3_ev_row
            or red3_od_col or red3_od_row)
      begin
         if (fuse_icd_rid[3:0] == 4'b0) begin
            icd_fuse_repair_value = {2'b0, red0_ev_row[5:0]};
            icd_fuse_repair_en = red0_ev_row[7:6];
         end else if (fuse_icd_rid[3:0] == 4'b1) begin
            icd_fuse_repair_value = {2'b0, red0_od_row[5:0]};
            icd_fuse_repair_en = red0_od_row[7:6];
         end else if (fuse_icd_rid[3:0] == 4'b10) begin
            icd_fuse_repair_value = red0_ev_col[7:0];
            icd_fuse_repair_en = red0_ev_col[9:8];
         end else if (fuse_icd_rid[3:0] == 4'b11) begin
            icd_fuse_repair_value = red0_od_col[7:0];
            icd_fuse_repair_en = red0_od_col[9:8];
         end else if (fuse_icd_rid[3:0] == 4'b100) begin
            icd_fuse_repair_value = {2'b0, red1_ev_row[5:0]};
            icd_fuse_repair_en = red1_ev_row[7:6];
         end else if (fuse_icd_rid[3:0] == 4'b101) begin
            icd_fuse_repair_value = {2'b0, red1_od_row[5:0]};
            icd_fuse_repair_en = red1_od_row[7:6];
         end else if (fuse_icd_rid[3:0] == 4'b110) begin
            icd_fuse_repair_value = red1_ev_col[7:0];
            icd_fuse_repair_en = red1_ev_col[9:8];
         end else if (fuse_icd_rid[3:0] == 4'b111) begin
            icd_fuse_repair_value = red1_od_col[7:0];
            icd_fuse_repair_en = red1_od_col[9:8];
         end else if (fuse_icd_rid[3:0] == 4'b1000) begin
            icd_fuse_repair_value = {2'b0, red2_ev_row[5:0]};
            icd_fuse_repair_en = red2_ev_row[7:6];
         end else if (fuse_icd_rid[3:0] == 4'b1001) begin
            icd_fuse_repair_value = {2'b0, red2_od_row[5:0]};
            icd_fuse_repair_en = red2_od_row[7:6];
         end else if (fuse_icd_rid[3:0] == 4'b1010) begin
            icd_fuse_repair_value = red2_ev_col[7:0];
            icd_fuse_repair_en = red2_ev_col[9:8];
         end else if (fuse_icd_rid[3:0] == 4'b1011) begin
            icd_fuse_repair_value = red2_od_col[7:0];
            icd_fuse_repair_en = red2_od_col[9:8];
         end else if (fuse_icd_rid[3:0] == 4'b1100) begin
            icd_fuse_repair_value = {2'b0, red3_ev_row[5:0]};
            icd_fuse_repair_en = red3_ev_row[7:6];
         end else if (fuse_icd_rid[3:0] == 4'b1101) begin
            icd_fuse_repair_value = {2'b0, red3_od_row[5:0]};
            icd_fuse_repair_en = red3_od_row[7:6];
         end else if (fuse_icd_rid[3:0] == 4'b1110) begin
            icd_fuse_repair_value = red3_ev_col[7:0];
            icd_fuse_repair_en = red3_ev_col[9:8];
         end else begin
            icd_fuse_repair_value = red3_od_col[7:0];
            icd_fuse_repair_en = red3_od_col[9:8];
         end
      end

   always @(posedge efc_spc_fuse_clk1 or negedge reset_l)
      begin
         if (~reset_l) begin
            red0_ev_row <= 8'b0; red1_ev_row <= 8'b0;
            red2_ev_row <= 8'b0; red3_ev_row <= 8'b0;
            red0_od_row <= 8'b0; red1_od_row <= 8'b0;
            red2_od_row <= 8'b0; red3_od_row <= 8'b0;
            red0_ev_col <= 10'b0; red1_ev_col <= 10'b0;
            red2_ev_col <= 10'b0; red3_ev_col <= 10'b0;
            red0_od_col <= 10'b0; red1_od_col <= 10'b0;
            red2_od_col <= 10'b0; red3_od_col <= 10'b0;
         end else if (fuse_icd_wren & reset_l) begin
            if (fuse_icd_rid[3:0] == 4'b0)
               red0_ev_row <= {fuse_icd_repair_en[1:0], fuse_icd_repair_value[5:0]};
            else if (fuse_icd_rid[3:0] == 4'b1)
               red0_od_row <= {fuse_icd_repair_en[1:0], fuse_icd_repair_value[5:0]};
            else if (fuse_icd_rid[3:0] == 4'b10)
               red0_ev_col <= {fuse_icd_repair_en[1:0], fuse_icd_repair_value[7:0]};
            else if (fuse_icd_rid[3:0] == 4'b11)
               red0_od_col <= {fuse_icd_repair_en[1:0], fuse_icd_repair_value[7:0]};
            else if (fuse_icd_rid[3:0] == 4'b100)
               red1_ev_row <= {fuse_icd_repair_en[1:0], fuse_icd_repair_value[5:0]};
            else if (fuse_icd_rid[3:0] == 4'b101)
               red1_od_row <= {fuse_icd_repair_en[1:0], fuse_icd_repair_value[5:0]};
            else if (fuse_icd_rid[3:0] == 4'b110)
               red1_ev_col <= {fuse_icd_repair_en[1:0], fuse_icd_repair_value[7:0]};
            else if (fuse_icd_rid[3:0] == 4'b111)
               red1_od_col <= {fuse_icd_repair_en[1:0], fuse_icd_repair_value[7:0]};
            else if (fuse_icd_rid[3:0] == 4'b1000)
               red2_ev_row <= {fuse_icd_repair_en[1:0], fuse_icd_repair_value[5:0]};
            else if (fuse_icd_rid[3:0] == 4'b1001)
               red2_od_row <= {fuse_icd_repair_en[1:0], fuse_icd_repair_value[5:0]};
            else if (fuse_icd_rid[3:0] == 4'b1010)
               red2_ev_col <= {fuse_icd_repair_en[1:0], fuse_icd_repair_value[7:0]};
            else if (fuse_icd_rid[3:0] == 4'b1011)
               red2_od_col <= {fuse_icd_repair_en[1:0], fuse_icd_repair_value[7:0]};
            else if (fuse_icd_rid[3:0] == 4'b1100)
               red3_ev_row <= {fuse_icd_repair_en[1:0], fuse_icd_repair_value[5:0]};
            else if (fuse_icd_rid[3:0] == 4'b1101)
               red3_od_row <= {fuse_icd_repair_en[1:0], fuse_icd_repair_value[5:0]};
            else if (fuse_icd_rid[3:0] == 4'b1110)
               red3_ev_col <= {fuse_icd_repair_en[1:0], fuse_icd_repair_value[7:0]};
            else
               red3_od_col <= {fuse_icd_repair_en[1:0], fuse_icd_repair_value[7:0]};
         end
      end

endmodule // t1mem_icd_core
