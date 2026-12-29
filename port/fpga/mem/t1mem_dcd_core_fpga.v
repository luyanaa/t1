// ========== Copyright Header Begin ==========================================
//
// OpenSPARC T1 Processor File: t1mem_dcd_core_fpga.v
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
// FPGA inference model for the L1 D$ data array (bw_r_dcd).
//
// Alternative implementation of the t1mem_dcd_core module interface.
// *** NEVER compile this file together with
// *** design/sys/iop/srams/rtl/t1mem_dcd_core.v - same module name,
// *** alternative implementation.  Simulation regression uses the
// *** behavioral core; FPGA synthesis flists substitute this file.
//
// This core is a single synchronous-posedge restructuring of the
// behavioral posedge-capture / negedge-access core.  All controller
// outputs are flop-launched at posedge, so the inputs are quasi-static
// across the cycle; doing the array access and read capture at the
// capture posedge reproduces the cycle-visible contract:
//   - the M-stage input registers capture at posedge under ~sehold;
//   - the 4-way read is captured at the same posedge from PRE-write
//     array state, i.e. a same-set read/write collision uniformly returns
//     OLD data.  Functionally unreachable (load requires memref_e=1 while
//     fill/STB-drain/diag writes require ~memref_e), so the behavioral
//     core's Icarus process-order alternation is a sim artifact;
//   - the write is a byte-masked RMW per byte lane: byte_wr_enable[k]
//     covers data byte k (8b) and parity bit k (low 16b of the 144b word);
//   - WB registers capture one posedge later, from the M-stage read;
//   - rvld_m=0 zeroes the M-stage read data and forces parity error 8'hff;
//   - rst_tri_en gates the write (live input, matching the behavioral
//     dcache_wvld_m = wvld_m & ~rst_tri_en);
//   - sehold freezes the input capture flops and the WB mux-select flops.
//
// Arrays are never initialized here (the t1_cache_init scrub engine owns
// array initialization in system integration); pipeline/control state is
// configuration-initialized to zero.
////////////////////////////////////////////////////////////////////////

module t1mem_dcd_core ( /*AUTOARG*/
   // Outputs
   dcache_rdata_wb, dcache_rparity_wb, dcache_rparity_err_wb, 
   dcache_rdata_msb_w0_m, dcache_rdata_msb_w1_m, 
   dcache_rdata_msb_w2_m, dcache_rdata_msb_w3_m, 
   // Inputs
   dcache_rd_addr_e, dcache_alt_addr_e, dcache_rvld_e, dcache_wvld_e, 
   dcache_wdata_e, dcache_wr_rway_e, dcache_byte_wr_en_e, 
   dcache_alt_rsel_way_e, dcache_rsel_way_wb, dcache_alt_mx_sel_e, 
   sehold, rst_tri_en, rclk, dcache_alt_data_w0_m, 
   dcache_arry_data_sel_m
   ) ;  

input [10:3]    dcache_rd_addr_e;     // read cache index [10:4] + bit [3] offset
input [10:3]    dcache_alt_addr_e;    // write/bist/diagnostic read cache index + offset 

input           dcache_rvld_e;        // read accesses d$.
input           dcache_wvld_e;        // valid write setup to m-stage.
   
input [143:0]   dcache_wdata_e;       // write data - 16Bx8 + 8b parity.
input [3:0]     dcache_wr_rway_e;     // replacement way for load miss/store.
input [15:0]    dcache_byte_wr_en_e;  // 16b byte wr enable for stores.

input [3:0]     dcache_alt_rsel_way_e ; // bist/diagnostic read way select
input [3:0]     dcache_rsel_way_wb;     // load way select, connect to cache_way_hit
input           dcache_alt_mx_sel_e;
       
input           sehold;
   
input           rst_tri_en ;		

input           rclk;

output  [63:0]  dcache_rdata_wb;
output  [7:0]   dcache_rparity_wb;
output          dcache_rparity_err_wb; 

   input [63:0] dcache_alt_data_w0_m; //from qdp1
   input        dcache_arry_data_sel_m;            //from dctl
   
   output [7:0] dcache_rdata_msb_w0_m;    //to dcdp
   output [7:0] dcache_rdata_msb_w1_m;    //to dcdp
   output [7:0] dcache_rdata_msb_w2_m;    //to dcdp
   output [7:0] dcache_rdata_msb_w3_m;    //to dcdp

   wire            clk;
   assign          clk = rclk;

   // 4 ways x 128 sets x 144b storage.  Never initial-initialized.
   (* ram_style = "block", no_rw_check = 1 *) reg [143:0]   w0 [0:127];
   (* ram_style = "block", no_rw_check = 1 *) reg [143:0]   w1 [0:127];
   (* ram_style = "block", no_rw_check = 1 *) reg [143:0]   w2 [0:127];
   (* ram_style = "block", no_rw_check = 1 *) reg [143:0]   w3 [0:127];

   // M-stage capture registers (posedge).
   reg [10:3]    dcache_rwaddr_m;
   reg [10:3]    dcache_raddr_m;
   reg           dcache_rvld_m;
   reg           wvld_m;
   reg [143:0]   dcache_wdata_m;
   reg [3:0]     dcache_wr_rway_m;
   reg [15:0]    byte_wr_enable;
   reg           dcache_alt_mx_sel_m;
   reg [3:0]     dcache_alt_rsel_way_m;

   reg           dcache_alt_mx_sel_wb;
   reg [3:0]     dcache_alt_rsel_way_wb;

   integer       k;

   // Read capture registers (equivalent to behavioral negedge capture).
   reg [143:0]   temp_w0a_reg;
   reg [143:0]   temp_w1a_reg;
   reg [143:0]   temp_w2a_reg;
   reg [143:0]   temp_w3a_reg;

   // WB stage registers.
   reg [63:0]    dcache_rdata_w0_wb;
   reg [63:0]    dcache_rdata_w1_wb;
   reg [63:0]    dcache_rdata_w2_wb;
   reg [63:0]    dcache_rdata_w3_wb;
   reg [7:0]     dcache_rparity_w0_wb;
   reg [7:0]     dcache_rparity_w1_wb;
   reg [7:0]     dcache_rparity_w2_wb;
   reg [7:0]     dcache_rparity_w3_wb;
   reg [7:0]     rd_parity_err_w0_wb;
   reg [7:0]     rd_parity_err_w1_wb;
   reg [7:0]     rd_parity_err_w2_wb;
   reg [7:0]     rd_parity_err_w3_wb;

   // Configuration-initialized pipeline/control state (NOT the array).
   initial begin
      dcache_rwaddr_m     = 8'b0;
      dcache_raddr_m      = 8'b0;
      dcache_rvld_m       = 1'b0;
      wvld_m              = 1'b0;
      dcache_wdata_m      = 144'b0;
      dcache_wr_rway_m    = 4'b0;
      byte_wr_enable      = 16'b0;
      dcache_alt_mx_sel_m = 1'b0;
      dcache_alt_rsel_way_m = 4'b0;
      dcache_alt_mx_sel_wb = 1'b0;
      dcache_alt_rsel_way_wb = 4'b0;
      temp_w0a_reg = 144'b0;
      temp_w1a_reg = 144'b0;
      temp_w2a_reg = 144'b0;
      temp_w3a_reg = 144'b0;
      dcache_rdata_w0_wb = 64'b0;
      dcache_rdata_w1_wb = 64'b0;
      dcache_rdata_w2_wb = 64'b0;
      dcache_rdata_w3_wb = 64'b0;
      dcache_rparity_w0_wb = 8'b0;
      dcache_rparity_w1_wb = 8'b0;
      dcache_rparity_w2_wb = 8'b0;
      dcache_rparity_w3_wb = 8'b0;
      rd_parity_err_w0_wb = 8'b0;
      rd_parity_err_w1_wb = 8'b0;
      rd_parity_err_w2_wb = 8'b0;
      rd_parity_err_w3_wb = 8'b0;
   end

   // Next-state (post-edge) M-stage values, sehold-aware.
   wire [10:3] rwaddr_e = dcache_alt_mx_sel_e ? dcache_alt_addr_e[10:3]
                                              : dcache_rd_addr_e[10:3];

   wire [10:3] rwaddr_n = sehold ? dcache_rwaddr_m : rwaddr_e;
   wire        rvld_n   = sehold ? dcache_rvld_m  : dcache_rvld_e;
   wire        wvld_n   = sehold ? wvld_m        : dcache_wvld_e;
   wire [143:0] wdata_n = sehold ? dcache_wdata_m : dcache_wdata_e;
   wire [3:0]  wrway_n  = sehold ? dcache_wr_rway_m : dcache_wr_rway_e;
   wire [15:0] byteen_n = sehold ? byte_wr_enable : dcache_byte_wr_en_e;
   wire        altsel_n = sehold ? dcache_alt_mx_sel_m : dcache_alt_mx_sel_e;
   wire [3:0]  altrsel_n = sehold ? dcache_alt_rsel_way_m : dcache_alt_rsel_way_e;

   wire [6:0]  set_n    = rwaddr_n[10:4];
   wire        half_n   = rwaddr_n[3];

   wire        wr_fire  = wvld_n & ~rst_tri_en;

   // Pack the 16 byte lanes into 9-bit BRAM bytes: lane k = {data byte k,
   // parity bit k}; an array word is therefore 16 x 9 = 144 bits with
   // byteen_n[k] as the byte-write enable for lane k.
   wire [143:0] wdata_pack;
   genvar gk;
   generate
      for (gk = 0; gk < 16; gk = gk + 1) begin : g_dcd_pack
         assign wdata_pack[gk*9 +: 9] =
            {wdata_n[16 + gk*8 +: 8], wdata_n[gk]};
      end
   endgenerate

   // Unpack the BRAM lane layout {data byte k, parity bit k} back to the
   // controller's original 144-bit word layout.  rvld_m=0 zeroes it.
   wire [143:0] temp_w0a_unpack, temp_w1a_unpack;
   wire [143:0] temp_w2a_unpack, temp_w3a_unpack;
   generate
      for (gk = 0; gk < 16; gk = gk + 1) begin : g_dcd_unpack
         assign temp_w0a_unpack[16 + gk*8 +: 8] = temp_w0a_reg[gk*9 + 1 +: 8];
         assign temp_w1a_unpack[16 + gk*8 +: 8] = temp_w1a_reg[gk*9 + 1 +: 8];
         assign temp_w2a_unpack[16 + gk*8 +: 8] = temp_w2a_reg[gk*9 + 1 +: 8];
         assign temp_w3a_unpack[16 + gk*8 +: 8] = temp_w3a_reg[gk*9 + 1 +: 8];
         assign temp_w0a_unpack[gk] = temp_w0a_reg[gk*9];
         assign temp_w1a_unpack[gk] = temp_w1a_reg[gk*9];
         assign temp_w2a_unpack[gk] = temp_w2a_reg[gk*9];
         assign temp_w3a_unpack[gk] = temp_w3a_reg[gk*9];
      end
   endgenerate
   wire [143:0] temp_w0a = dcache_rvld_m ? temp_w0a_unpack : 144'b0;
   wire [143:0] temp_w1a = dcache_rvld_m ? temp_w1a_unpack : 144'b0;
   wire [143:0] temp_w2a = dcache_rvld_m ? temp_w2a_unpack : 144'b0;
   wire [143:0] temp_w3a = dcache_rvld_m ? temp_w3a_unpack : 144'b0;

   wire [63:0] dcache_rdata_w0_m = ~dcache_rwaddr_m[3] ? temp_w0a[143:80] : temp_w0a[79:16];
   wire [63:0] dcache_rdata_w1_m = ~dcache_rwaddr_m[3] ? temp_w1a[143:80] : temp_w1a[79:16];
   wire [63:0] dcache_rdata_w2_m = ~dcache_rwaddr_m[3] ? temp_w2a[143:80] : temp_w2a[79:16];
   wire [63:0] dcache_rdata_w3_m = ~dcache_rwaddr_m[3] ? temp_w3a[143:80] : temp_w3a[79:16];

   wire [7:0] dcache_rparity_w0_m = ~dcache_rwaddr_m[3] ? temp_w0a[15:8] : temp_w0a[7:0];
   wire [7:0] dcache_rparity_w1_m = ~dcache_rwaddr_m[3] ? temp_w1a[15:8] : temp_w1a[7:0];
   wire [7:0] dcache_rparity_w2_m = ~dcache_rwaddr_m[3] ? temp_w2a[15:8] : temp_w2a[7:0];
   wire [7:0] dcache_rparity_w3_m = ~dcache_rwaddr_m[3] ? temp_w3a[15:8] : temp_w3a[7:0];

   wire [7:0] dcache_msb_w0_m =
       {dcache_rdata_w0_m[63], dcache_rdata_w0_m[55], dcache_rdata_w0_m[47],
        dcache_rdata_w0_m[39], dcache_rdata_w0_m[31], dcache_rdata_w0_m[23],
        dcache_rdata_w0_m[15], dcache_rdata_w0_m[07]};
   wire [7:0] dcache_alt_data_w0_msb_m =
       {dcache_alt_data_w0_m[63], dcache_alt_data_w0_m[55],
        dcache_alt_data_w0_m[47], dcache_alt_data_w0_m[39],
        dcache_alt_data_w0_m[31], dcache_alt_data_w0_m[23],
        dcache_alt_data_w0_m[15], dcache_alt_data_w0_m[07]};

   assign dcache_rdata_msb_w0_m = dcache_arry_data_sel_m ?
                                  dcache_msb_w0_m : dcache_alt_data_w0_msb_m;
   assign dcache_rdata_msb_w1_m =
       {dcache_rdata_w1_m[63], dcache_rdata_w1_m[55], dcache_rdata_w1_m[47],
        dcache_rdata_w1_m[39], dcache_rdata_w1_m[31], dcache_rdata_w1_m[23],
        dcache_rdata_w1_m[15], dcache_rdata_w1_m[07]};
   assign dcache_rdata_msb_w2_m =
       {dcache_rdata_w2_m[63], dcache_rdata_w2_m[55], dcache_rdata_w2_m[47],
        dcache_rdata_w2_m[39], dcache_rdata_w2_m[31], dcache_rdata_w2_m[23],
        dcache_rdata_w2_m[15], dcache_rdata_w2_m[07]};
   assign dcache_rdata_msb_w3_m =
       {dcache_rdata_w3_m[63], dcache_rdata_w3_m[55], dcache_rdata_w3_m[47],
        dcache_rdata_w3_m[39], dcache_rdata_w3_m[31], dcache_rdata_w3_m[23],
        dcache_rdata_w3_m[15], dcache_rdata_w3_m[07]};

   wire [63:0] rdata_w0_m = dcache_arry_data_sel_m ?
                            dcache_rdata_w0_m : dcache_alt_data_w0_m;
   wire [63:0] rdata_w1_m = dcache_rdata_w1_m;
   wire [63:0] rdata_w2_m = dcache_rdata_w2_m;
   wire [63:0] rdata_w3_m = dcache_rdata_w3_m;

   // Parity generation/check (odd parity, 8 bytes x 8 bits), inline
   // reduction XOR equivalent to lsu_dc_parity_gen #(8,8).
   wire [7:0] gen_dcache_parity_w0_m =
       {^dcache_rdata_w0_m[63:56], ^dcache_rdata_w0_m[55:48],
        ^dcache_rdata_w0_m[47:40], ^dcache_rdata_w0_m[39:32],
        ^dcache_rdata_w0_m[31:24], ^dcache_rdata_w0_m[23:16],
        ^dcache_rdata_w0_m[15:8],  ^dcache_rdata_w0_m[7:0]};
   wire [7:0] gen_dcache_parity_w1_m =
       {^dcache_rdata_w1_m[63:56], ^dcache_rdata_w1_m[55:48],
        ^dcache_rdata_w1_m[47:40], ^dcache_rdata_w1_m[39:32],
        ^dcache_rdata_w1_m[31:24], ^dcache_rdata_w1_m[23:16],
        ^dcache_rdata_w1_m[15:8],  ^dcache_rdata_w1_m[7:0]};
   wire [7:0] gen_dcache_parity_w2_m =
       {^dcache_rdata_w2_m[63:56], ^dcache_rdata_w2_m[55:48],
        ^dcache_rdata_w2_m[47:40], ^dcache_rdata_w2_m[39:32],
        ^dcache_rdata_w2_m[31:24], ^dcache_rdata_w2_m[23:16],
        ^dcache_rdata_w2_m[15:8],  ^dcache_rdata_w2_m[7:0]};
   wire [7:0] gen_dcache_parity_w3_m =
       {^dcache_rdata_w3_m[63:56], ^dcache_rdata_w3_m[55:48],
        ^dcache_rdata_w3_m[47:40], ^dcache_rdata_w3_m[39:32],
        ^dcache_rdata_w3_m[31:24], ^dcache_rdata_w3_m[23:16],
        ^dcache_rdata_w3_m[15:8],  ^dcache_rdata_w3_m[7:0]};

   wire [7:0] rd_parity_err_w0_m = dcache_rvld_m ? (dcache_rparity_w0_m ^ gen_dcache_parity_w0_m) : 8'hff;
   wire [7:0] rd_parity_err_w1_m = dcache_rvld_m ? (dcache_rparity_w1_m ^ gen_dcache_parity_w1_m) : 8'hff;
   wire [7:0] rd_parity_err_w2_m = dcache_rvld_m ? (dcache_rparity_w2_m ^ gen_dcache_parity_w2_m) : 8'hff;
   wire [7:0] rd_parity_err_w3_m = dcache_rvld_m ? (dcache_rparity_w3_m ^ gen_dcache_parity_w3_m) : 8'hff;

   // Output way select mux.
   wire [3:0] dcache_rd_sel_way_wb = dcache_alt_mx_sel_wb ?
                                     dcache_alt_rsel_way_wb : dcache_rsel_way_wb;

   assign dcache_rdata_wb[63:0] =
       (dcache_rd_sel_way_wb[0] ? dcache_rdata_w0_wb[63:0] : 64'b0) |
       (dcache_rd_sel_way_wb[1] ? dcache_rdata_w1_wb[63:0] : 64'b0) |
       (dcache_rd_sel_way_wb[2] ? dcache_rdata_w2_wb[63:0] : 64'b0) |
       (dcache_rd_sel_way_wb[3] ? dcache_rdata_w3_wb[63:0] : 64'b0);

   assign dcache_rparity_wb[7:0] =
       (dcache_rd_sel_way_wb[0] ? dcache_rparity_w0_wb[7:0] : 8'b0) |
       (dcache_rd_sel_way_wb[1] ? dcache_rparity_w1_wb[7:0] : 8'b0) |
       (dcache_rd_sel_way_wb[2] ? dcache_rparity_w2_wb[7:0] : 8'b0) |
       (dcache_rd_sel_way_wb[3] ? dcache_rparity_w3_wb[7:0] : 8'b0);

   wire rd_parity_err_w0 = |(rd_parity_err_w0_wb[7:0]);
   wire rd_parity_err_w1 = |(rd_parity_err_w1_wb[7:0]);
   wire rd_parity_err_w2 = |(rd_parity_err_w2_wb[7:0]);
   wire rd_parity_err_w3 = |(rd_parity_err_w3_wb[7:0]);

   assign dcache_rparity_err_wb =
       rd_parity_err_w3 & dcache_rd_sel_way_wb[3] |
       rd_parity_err_w2 & dcache_rd_sel_way_wb[2] |
       rd_parity_err_w1 & dcache_rd_sel_way_wb[1] |
       rd_parity_err_w0 & dcache_rd_sel_way_wb[0];

   // Main synchronous edge: input capture, array read capture, byte-masked
   // write, and WB-stage capture.  Reads resolve from pre-write array state.
   always @(posedge clk) begin
      // M-stage capture
      dcache_rwaddr_m      <= rwaddr_n;
      dcache_raddr_m       <= rwaddr_n;
      dcache_rvld_m        <= rvld_n;
      wvld_m               <= wvld_n;
      dcache_wdata_m       <= wdata_n;
      dcache_wr_rway_m     <= wrway_n;
      byte_wr_enable       <= byteen_n;
      dcache_alt_mx_sel_m  <= altsel_n;
      dcache_alt_rsel_way_m<= altrsel_n;

      // WB select pipeline
      dcache_alt_mx_sel_wb   <= sehold ? dcache_alt_mx_sel_wb : dcache_alt_mx_sel_m;
      dcache_alt_rsel_way_wb <= sehold ? dcache_alt_rsel_way_wb : dcache_alt_rsel_way_m;

      // Array read capture (all 4 ways) from pre-write state.
      if (rvld_n) begin
         temp_w0a_reg <= w0[set_n];
         temp_w1a_reg <= w1[set_n];
         temp_w2a_reg <= w2[set_n];
         temp_w3a_reg <= w3[set_n];
      end

      // Byte-masked per-9-bit-lane write (maps to BRAM byte enables).
      if (wr_fire) begin
         for (k = 0; k < 16; k = k + 1) begin
            if (wrway_n[0] && byteen_n[k])
               w0[set_n][k*9 +: 9] <= wdata_pack[k*9 +: 9];
            if (wrway_n[1] && byteen_n[k])
               w1[set_n][k*9 +: 9] <= wdata_pack[k*9 +: 9];
            if (wrway_n[2] && byteen_n[k])
               w2[set_n][k*9 +: 9] <= wdata_pack[k*9 +: 9];
            if (wrway_n[3] && byteen_n[k])
               w3[set_n][k*9 +: 9] <= wdata_pack[k*9 +: 9];
         end
      end

      // WB stage
      dcache_rdata_w0_wb    <= rdata_w0_m;
      dcache_rdata_w1_wb    <= rdata_w1_m;
      dcache_rdata_w2_wb    <= rdata_w2_m;
      dcache_rdata_w3_wb    <= rdata_w3_m;
      dcache_rparity_w0_wb  <= dcache_rparity_w0_m;
      dcache_rparity_w1_wb  <= dcache_rparity_w1_m;
      dcache_rparity_w2_wb  <= dcache_rparity_w2_m;
      dcache_rparity_w3_wb  <= dcache_rparity_w3_m;
      rd_parity_err_w0_wb   <= rd_parity_err_w0_m;
      rd_parity_err_w1_wb   <= rd_parity_err_w1_m;
      rd_parity_err_w2_wb   <= rd_parity_err_w2_m;
      rd_parity_err_w3_wb   <= rd_parity_err_w3_m;
   end

endmodule // t1mem_dcd_core
