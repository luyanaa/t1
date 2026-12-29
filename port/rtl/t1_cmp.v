// =====================================================================
// port/rtl/t1_cmp.v - single-core pre-FPGA SoC core cluster wrapper.
//
// Wraps the unmodified OpenSPARC T1 `sparc` core with the single-core
// board straps used by the earlier iop_fpga slice (cpuid 0, maskid
// 0x20, scan thread id 1, all scan/BIST/fuse inputs inactive) and brings
// out the PCX/CPX seam plus the reset/scrub controls owned by
// t1_reset_ctl.  No simulation-only signal is referenced.
// =====================================================================

module t1_cmp #(
   parameter integer TSB_HW_EN = 0
) (
   // clock / reset / scrub controls from t1_reset_ctl and t1_soc_top
   input          gclk,
   input          cmp_arst_l,
   input          cmp_grst_l,
   input          adbginit_l,
   input          gdbginit_l,
   input          ctu_tst_pre_grst_l,
   input          cluster_cken,
   input          ctl_scrub_rst_l,
   input          ctl_scrub_start,
   output         cluster_init_done,

   // PCX / CPX seam
   output [4:0]   spc_pcx_req_pq,
   output         spc_pcx_atom_pq,
   output [123:0] spc_pcx_data_pa,
   input  [4:0]   pcx_spc_grant_px,
   input          cpx_spc_data_rdy_cx2,
   input  [144:0] cpx_spc_data_cx2,

   // hardware TSB TTE read interface (to SoC PCX/L2 target)
   output         tsb_mem_req,
   output [35:0]  tsb_mem_addr16,
   input          tsb_mem_gnt,
   input          tsb_mem_rvalid,
   input  [63:0]  tsb_mem_tag,
   input  [63:0]  tsb_mem_data,
   output [31:0]  tsb_status
);

   // straps (same as design/sys/iop/rtl/iop_fpga.v)
   wire [3:0] const_cpuid        = 4'b0000;
   wire [7:0] const_maskid       = 8'h20;
   wire       ctu_tck            = 1'b0;
   wire       ctu_sscan_se       = 1'b0;
   wire       ctu_sscan_snap     = 1'b0;
   wire [3:0] ctu_sscan_tid      = 4'h1;
   wire       ctu_tst_mbist_enable = 1'b0;
   wire       efc_spc_fuse_clk1  = 1'b0;
   wire       efc_spc_fuse_clk2  = 1'b0;
   wire       efc_spc_ifuse_ashift = 1'b0;
   wire       efc_spc_ifuse_dshift = 1'b0;
   wire       efc_spc_ifuse_data = 1'b0;
   wire       efc_spc_dfuse_ashift = 1'b0;
   wire       efc_spc_dfuse_dshift = 1'b0;
   wire       efc_spc_dfuse_data = 1'b0;
   wire       ctu_tst_macrotest  = 1'b0;
   wire       ctu_tst_scan_disable = 1'b0;
   wire       ctu_tst_short_chain = 1'b0;
   wire       global_shift_enable = 1'b0;
   wire       ctu_tst_scanmode   = 1'b0;
   wire       spc_scanin0        = 1'b0;
   wire       spc_scanin1        = 1'b0;

   // unexposed scanner / BIST / fuse read backs
   wire       spc_sscan_so;
   wire       spc_scanout0;
   wire       spc_scanout1;
   wire       tst_ctu_mbist_done;
   wire       tst_ctu_mbist_fail;
   wire       spc_efc_ifuse_data;
   wire       spc_efc_dfuse_data;

   sparc #(.TSB_HW_EN(TSB_HW_EN)) sparc0 (
      .spc_pcx_req_pq        (spc_pcx_req_pq),
      .spc_pcx_atom_pq       (spc_pcx_atom_pq),
      .spc_pcx_data_pa       (spc_pcx_data_pa),
      .spc_sscan_so          (spc_sscan_so),
      .spc_scanout0          (spc_scanout0),
      .spc_scanout1          (spc_scanout1),
      .tst_ctu_mbist_done    (tst_ctu_mbist_done),
      .tst_ctu_mbist_fail    (tst_ctu_mbist_fail),
      .spc_efc_ifuse_data    (spc_efc_ifuse_data),
      .spc_efc_dfuse_data    (spc_efc_dfuse_data),
      .pcx_spc_grant_px      (pcx_spc_grant_px),
      .cpx_spc_data_rdy_cx2  (cpx_spc_data_rdy_cx2),
      .cpx_spc_data_cx2      (cpx_spc_data_cx2),
      .const_cpuid           (const_cpuid),
      .const_maskid          (const_maskid),
      .ctu_tck               (ctu_tck),
      .ctu_sscan_se          (ctu_sscan_se),
      .ctu_sscan_snap        (ctu_sscan_snap),
      .ctu_sscan_tid         (ctu_sscan_tid),
      .ctu_tst_mbist_enable  (ctu_tst_mbist_enable),
      .efc_spc_fuse_clk1     (efc_spc_fuse_clk1),
      .efc_spc_fuse_clk2     (efc_spc_fuse_clk2),
      .efc_spc_ifuse_ashift  (efc_spc_ifuse_ashift),
      .efc_spc_ifuse_dshift  (efc_spc_ifuse_dshift),
      .efc_spc_ifuse_data    (efc_spc_ifuse_data),
      .efc_spc_dfuse_ashift  (efc_spc_dfuse_ashift),
      .efc_spc_dfuse_dshift  (efc_spc_dfuse_dshift),
      .efc_spc_dfuse_data    (efc_spc_dfuse_data),
      .ctu_tst_macrotest     (ctu_tst_macrotest),
      .ctu_tst_scan_disable  (ctu_tst_scan_disable),
      .ctu_tst_short_chain   (ctu_tst_short_chain),
      .global_shift_enable   (global_shift_enable),
      .ctu_tst_scanmode      (ctu_tst_scanmode),
      .spc_scanin0           (spc_scanin0),
      .spc_scanin1           (spc_scanin1),
      .cluster_cken          (cluster_cken),
      .gclk                  (gclk),
      .cmp_grst_l            (cmp_grst_l),
      .cmp_arst_l            (cmp_arst_l),
      .ctu_tst_pre_grst_l    (ctu_tst_pre_grst_l),
      .adbginit_l            (adbginit_l),
      .gdbginit_l            (gdbginit_l),
      .cluster_init_done     (cluster_init_done),
      .ctl_scrub_rst_l       (ctl_scrub_rst_l),
      .ctl_scrub_start       (ctl_scrub_start),
      .tsb_mem_req           (tsb_mem_req),
      .tsb_mem_addr16        (tsb_mem_addr16),
      .tsb_mem_gnt           (tsb_mem_gnt),
      .tsb_mem_rvalid        (tsb_mem_rvalid),
      .tsb_mem_tag           (tsb_mem_tag),
      .tsb_mem_data          (tsb_mem_data),
      .tsb_status            (tsb_status)
   );

endmodule
