// ========== Copyright Header Begin ==========================================
// 
// OpenSPARC T1 Processor File: bw_r_tlb.v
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
// Round 22 SRAM/CAM logical-type conversion (TODO 7.2).
// Thin wrapper: protocol core lives in t1mem_tlb_core (F13 family, 64-entry
// behavioral branch).  Port list, widths and directions unchanged; the dead
// FPGA_SYN/FPGA_SYN_TLB branch was removed per SRAM_CONVERSION_ARCH.md 4.4.

module bw_r_tlb ( /*AUTOARG*/
   // Outputs
   tlb_rd_tte_tag, tlb_rd_tte_data, tlb_pgnum, tlb_pgnum_crit, 
   tlb_cam_hit, cache_way_hit, cache_hit, hw_fill_commit, hw_fill_reject, so,
   // Inputs
   tlb_cam_vld, tlb_cam_key, tlb_cam_pid,  
   tlb_demap_key, tlb_addr_mask_l, tlb_ctxt, 
   tlb_wr_vld, tlb_wr_tte_tag, tlb_wr_tte_data, tlb_rd_tag_vld, 
   tlb_rd_data_vld, tlb_rw_index, tlb_rw_index_vld, tlb_demap, 
   tlb_demap_auto, tlb_demap_all, hw_fill_vld, hw_fill_va,
   hw_fill_tte_tag, hw_fill_tte_data, cache_ptag_w0, cache_ptag_w1, 
   cache_ptag_w2, cache_ptag_w3, cache_set_vld, tlb_bypass_va, 
   tlb_bypass, se, si, hold, adj, arst_l, rst_soft_l, rclk,
   rst_tri_en
   ) ;	


input			tlb_cam_vld ;		// ld/st requires xlation. 
input	[40:0]		tlb_cam_key ;		// cam data for loads/stores;includes vld 
						// CHANGE : add real bit for cam.
input	[2:0]		tlb_cam_pid ;		// NEW: pid for cam. 
input	[40:0]		tlb_demap_key ;		// cam data for demap; includes vlds. 
						// CHANGE : add real bit for demap
input			tlb_addr_mask_l ;	// address masking occurs
input	[12:0]		tlb_ctxt ;		// context for cam xslate/demap. 
input			tlb_wr_vld;		// write to tlb. 
input	[58:0]		tlb_wr_tte_tag;		// CHANGE:tte tag to be written (55+4-1)
						// R(+1b),PID(+3b),G(-1b). 
input	[42:0]		tlb_wr_tte_data;	// tte data to be written.
						// No change(!!!) - G bit becomes spare
input			tlb_rd_tag_vld ;	// read tag
input			tlb_rd_data_vld ;	// read data
input	[5:0]		tlb_rw_index ;		// index to read/write tlb.
input			tlb_rw_index_vld ;	// indexed write else use algorithm.
input			tlb_demap ;		// demap : page/ctxt/all/auto.  
input			tlb_demap_auto ;	// demap is of type auto 
input			tlb_demap_all;		// demap-all operation : encoded separately.
// Hardware TSB fill sideband: atomic T1 replacement write plus
// page-size/context/real/PID-aware overlap auto-demap (no indexed write).
input			hw_fill_vld;
input	[47:13]		hw_fill_va;
input	[58:0]		hw_fill_tte_tag;
input	[42:0]		hw_fill_tte_data;
input  	[29:0]    	cache_ptag_w0;       	// way1 30b(D)/29b(I) tag.
input  	[29:0]    	cache_ptag_w1;       	// way2 30b(D)/29b(I) tag.
input  	[29:0]     	cache_ptag_w2;       	// way0 30b(D)/29b(I) tag.
input  	[29:0]     	cache_ptag_w3;       	// way3 30b(D)/29b(I) tag.
input	[3:0]		cache_set_vld;       	// set vld-4 ways
input	[12:10]		tlb_bypass_va;	   	// bypass va.other va bits from cam-data
input			tlb_bypass;		// bypass tlb xslation

input			se ;			// scan-enable ; unused
input			si ;			// scan data in ; unused
input			hold ;			// scan hold signal
input	[7:0]		adj ;			// self-time adjustment ; unused
input			arst_l ;		// synchronous for tlb ; unused	
input			rst_soft_l ;		// software reset - asi
input			rclk;
input			rst_tri_en ;

output	[58:0]		tlb_rd_tte_tag;		// CHANGE: tte tag read from tlb.
output	[42:0]		tlb_rd_tte_data;	// tte data read from tlb.
// Need two ports for tlb_pgnum - critical and non-critical.
output	[39:10]		tlb_pgnum ;		// bypass or xslated pgnum
output	[39:10]		tlb_pgnum_crit ;	// bypass or xslated pgnum - critical
output			tlb_cam_hit ;		// xlation hits in tlb.
output	[3:0]		cache_way_hit;		// tag comparison results.
output			cache_hit;		// tag comparison result - 'or' of above.
output			hw_fill_commit;		// hardware TSB fill committed
output			hw_fill_reject;		// hardware TSB fill rejected

//output			tlb_writeable ;		// tlb can be written in current cycle.

output			so ;		// scan data out ; unused

   t1mem_tlb_core core (
      .tlb_rd_tte_tag(tlb_rd_tte_tag),
      .tlb_rd_tte_data(tlb_rd_tte_data),
      .tlb_pgnum(tlb_pgnum),
      .tlb_pgnum_crit(tlb_pgnum_crit),
      .tlb_cam_hit(tlb_cam_hit),
      .cache_way_hit(cache_way_hit),
      .cache_hit(cache_hit),
      .hw_fill_commit(hw_fill_commit),
      .hw_fill_reject(hw_fill_reject),
      .so(so),
      .tlb_cam_vld(tlb_cam_vld),
      .tlb_cam_key(tlb_cam_key),
      .tlb_cam_pid(tlb_cam_pid),
      .tlb_demap_key(tlb_demap_key),
      .tlb_addr_mask_l(tlb_addr_mask_l),
      .tlb_ctxt(tlb_ctxt),
      .tlb_wr_vld(tlb_wr_vld),
      .tlb_wr_tte_tag(tlb_wr_tte_tag),
      .tlb_wr_tte_data(tlb_wr_tte_data),
      .tlb_rd_tag_vld(tlb_rd_tag_vld),
      .tlb_rd_data_vld(tlb_rd_data_vld),
      .tlb_rw_index(tlb_rw_index),
      .tlb_rw_index_vld(tlb_rw_index_vld),
      .tlb_demap(tlb_demap),
      .tlb_demap_auto(tlb_demap_auto),
      .tlb_demap_all(tlb_demap_all),
      .hw_fill_vld(hw_fill_vld),
      .hw_fill_va(hw_fill_va),
      .hw_fill_tte_tag(hw_fill_tte_tag),
      .hw_fill_tte_data(hw_fill_tte_data),
      .cache_ptag_w0(cache_ptag_w0),
      .cache_ptag_w1(cache_ptag_w1),
      .cache_ptag_w2(cache_ptag_w2),
      .cache_ptag_w3(cache_ptag_w3),
      .cache_set_vld(cache_set_vld),
      .tlb_bypass_va(tlb_bypass_va),
      .tlb_bypass(tlb_bypass),
      .se(se),
      .si(si),
      .hold(hold),
      .adj(adj),
      .arst_l(arst_l),
      .rst_soft_l(rst_soft_l),
      .rclk(rclk),
      .rst_tri_en(rst_tri_en)
   );

endmodule
