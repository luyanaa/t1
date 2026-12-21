// ========== Copyright Header Begin ==========================================
// 
// OpenSPARC T1 Processor File: bw_r_dcm.v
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
// Local header file includes / local defines
////////////////////////////////////////////////////////////////////////

// The Four panels correspond to addr<10:9> decoded.
//
// Round 22 SRAM/CAM logical-type conversion (TODO 7.2).
// Thin wrapper: protocol core and the dcm_panel_pair / dcm_panel internal
// hierarchy live in t1mem_dcm_core (F6 family).  Port list, widths and
// directions are unchanged from the pre-conversion wrapper.

module bw_r_dcm(  /*AUTOARG*/
   // Outputs
   row_hit, rd_data0, rd_data1, rd_data2, rd_data3, so_0, so_1, 
   // Inputs
   cam_en, inv_mask0, inv_mask1, inv_mask2, inv_mask3, si_0, se_0, 
   si_1, se_1, sehold_0, sehold_1, rclk,  rd_en, rw_addr0, 
   rw_addr1, rw_addr2, rw_addr3, rst_l_0, rst_l_1, rst_warm_0, 
   rst_warm_1, wr_en, rst_tri_en_0, rst_tri_en_1, wr_data0, wr_data1, 
   wr_data2, wr_data3
   );

output	[31:0]	row_hit;

output [31:0]         rd_data0;               // From panel0 of dcm_panel.v
output [31:0]         rd_data1;               // From panel1 of dcm_panel.v
output [31:0]         rd_data2;               // From panel2 of dcm_panel.v
output [31:0]         rd_data3;               // From panel3 of dcm_panel.v

input   [3:0]         cam_en;

input [7:0]           inv_mask0;              // To panel0 of dcm_panel.v
input [7:0]           inv_mask1;              // To panel1 of dcm_panel.v
input [7:0]           inv_mask2;              // To panel2 of dcm_panel.v
input [7:0]           inv_mask3;              // To panel3 of dcm_panel.v

input		      si_0, se_0;
output		      so_0;
input		      si_1, se_1;
output		      so_1;
input		      sehold_0;
input		      sehold_1;

input                 rclk;                   // To panel0 of dcm_panel.v, ...

input  [3:0]          rd_en ;           // To panel0 of dcm_panel.v

input [5:0]           rw_addr0;      // To panel0 of dcm_panel.v
input [5:0]           rw_addr1;      // To panel1 of dcm_panel.v
input [5:0]           rw_addr2;      // To panel2 of dcm_panel.v
input [5:0]           rw_addr3;      // To panel3 of dcm_panel.v

input                 rst_l_0;                  // To panel0 of dcm_panel.v, ...
input                 rst_l_1;                  // To panel0 of dcm_panel.v, ...
input		      rst_warm_0;
input		      rst_warm_1;

input   [3:0]         wr_en;            // To panel0 of dcm_panel.v
input		      rst_tri_en_0; // used to disable writes during SCAN.
input		      rst_tri_en_1; // used to disable writes during SCAN.

input [32:0]          wr_data0;         // To panel0 of dcm_panel.v
input [32:0]          wr_data1;         // To panel1 of dcm_panel.v
input [32:0]          wr_data2;         // To panel2 of dcm_panel.v
input [32:0]          wr_data3;         // To panel3 of dcm_panel.v

   t1mem_dcm_core core (
      .row_hit      (row_hit),
      .rd_data0     (rd_data0),
      .rd_data1     (rd_data1),
      .rd_data2     (rd_data2),
      .rd_data3     (rd_data3),
      .so_0         (so_0),
      .so_1         (so_1),
      .cam_en       (cam_en),
      .inv_mask0    (inv_mask0),
      .inv_mask1    (inv_mask1),
      .inv_mask2    (inv_mask2),
      .inv_mask3    (inv_mask3),
      .si_0         (si_0),
      .se_0         (se_0),
      .si_1         (si_1),
      .se_1         (se_1),
      .sehold_0     (sehold_0),
      .sehold_1     (sehold_1),
      .rclk         (rclk),
      .rd_en        (rd_en),
      .rw_addr0     (rw_addr0),
      .rw_addr1     (rw_addr1),
      .rw_addr2     (rw_addr2),
      .rw_addr3     (rw_addr3),
      .rst_l_0      (rst_l_0),
      .rst_l_1      (rst_l_1),
      .rst_warm_0   (rst_warm_0),
      .rst_warm_1   (rst_warm_1),
      .wr_en        (wr_en),
      .rst_tri_en_0 (rst_tri_en_0),
      .rst_tri_en_1 (rst_tri_en_1),
      .wr_data0     (wr_data0),
      .wr_data1     (wr_data1),
      .wr_data2     (wr_data2),
      .wr_data3     (wr_data3)
   );

endmodule
