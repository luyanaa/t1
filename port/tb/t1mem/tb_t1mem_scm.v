`timescale 1ns/1ps
// Golden behavior harness for bw_r_scm (unmodified RTL).
// Store-buffer CAM side: 32 entries x 45b.  Entry layout:
//   [44:9] = 36b tag compare field, [8] = stquad/bit8, [7:0] = byte mask.
// Port write/read: one shared 5-bit address {rw_tid[1:0], rw_ptr[2:0]} decoded
// to rw_wdline on posedge rclk; write/read data and enables captured posedge;
// array write/read at negedge rclk.  Write is write-through to rdata, including
// when read and write are both enabled on the same entry.  rst_tri_en suppresses
// the array write and forces the old array value onto rdata.  wptr/rptr both 0
// holds rdata.
// CAM: compare is recomputed from the live stb_cam_data/camwr_data/stb_cam_vld/
// quad_ld_cam inputs against all 32 array entries on posedge rclk; cam_tid is
// captured on posedge and selects one of four 8-bit slices for outputs.
// There is NO valid-bit input or storage in this module (header says valid bits
// are maintained outside the array): any entry with matching tag and nonzero
// byte match participates, with cam_vld/quad_ld_cam/sqsh_msk as qualifiers.
module tb_t1mem_scm;

  reg [44:15] stb_cam_data, stb_alt_wr_data;
  reg [14:0]  stb_camwr_data;
  reg         stb_alt_wsel;
  reg         stb_cam_vld;
  reg [1:0]   stb_cam_cm_tid;
  reg [7:0]   stb_cam_sqsh_msk;
  reg [2:0]   stb_cam_rw_ptr;
  reg         stb_cam_wptr_vld, stb_cam_rptr_vld;
  reg [1:0]   stb_cam_rw_tid;
  reg         stb_quad_ld_cam;
  reg         rclk, rst_tri_en;

  wire [44:0] stb_rdata_ramc;
  wire [7:0]  stb_ld_full_raw, stb_ld_partial_raw;
  wire [2:0]  stb_cam_hit_ptr;
  wire        stb_cam_hit, stb_cam_mhit;

  integer cycle;
  integer n;
  reg [44:0] wtmp;
  reg [44:0] ent;

  // Keys are 36-bit tag fields (entry[44:9]).
  localparam [35:0] K1 = 36'h123456789;
  localparam [35:0] K2 = 36'h23456789A;
  localparam [35:0] K3 = 36'h3456789AB;
  localparam [35:0] K4 = 36'h456789ABC;
  localparam [35:0] KZ = 36'h000000001;

  bw_r_scm dut (
    .stb_rdata_ramc(stb_rdata_ramc),
    .stb_ld_full_raw(stb_ld_full_raw),
    .stb_ld_partial_raw(stb_ld_partial_raw),
    .stb_cam_hit_ptr(stb_cam_hit_ptr),
    .stb_cam_hit(stb_cam_hit),
    .stb_cam_mhit(stb_cam_mhit),
    .stb_cam_data(stb_cam_data),
    .stb_alt_wr_data(stb_alt_wr_data),
    .stb_camwr_data(stb_camwr_data),
    .stb_alt_wsel(stb_alt_wsel),
    .stb_cam_vld(stb_cam_vld),
    .stb_cam_cm_tid(stb_cam_cm_tid),
    .stb_cam_sqsh_msk(stb_cam_sqsh_msk),
    .stb_cam_rw_ptr(stb_cam_rw_ptr),
    .stb_cam_wptr_vld(stb_cam_wptr_vld),
    .stb_cam_rptr_vld(stb_cam_rptr_vld),
    .stb_cam_rw_tid(stb_cam_rw_tid),
    .stb_quad_ld_cam(stb_quad_ld_cam),
    .rclk(rclk),
    .rst_tri_en(rst_tri_en)
  );

  task tick;
    begin
      #5 rclk = 1'b1;
      #5 rclk = 1'b0;
      cycle = cycle + 1;
      #1;
    end
  endtask

  task show;
    input [8*30-1:0] tag;
    input [31:0]     extra;
    begin
      $display("@%0d %0s rdata=%h full=%h part=%h ptr=%h mhit=%b hit=%b extra=%h",
               cycle, tag, stb_rdata_ramc, stb_ld_full_raw, stb_ld_partial_raw,
               stb_cam_hit_ptr, stb_cam_mhit, stb_cam_hit, extra);
    end
  endtask

  // Drive write datum into the 45-bit entry fields.
  task set_wdata;
    input [35:0] key;
    input        bit8;
    input [7:0]  bmask;
    begin
      ent = {key, bit8, bmask};
      stb_cam_data  = ent[44:15];
      stb_alt_wr_data = ent[44:15];
      stb_camwr_data = ent[14:0];
    end
  endtask

  // Drive CAM lookup key fields.
  task set_camkey;
    input [35:0] key;
    input        bit8;
    input [7:0]  bmask;
    begin
      ent = {key, bit8, bmask};
      stb_cam_data  = ent[44:15];
      stb_camwr_data = ent[14:0];
    end
  endtask

  // Port write/read operation on one entry.
  task port_wr;
    input [4:0]  idx;
    input [35:0] key;
    input        bit8;
    input [7:0]  bmask;
    begin
      stb_cam_rw_tid = idx[4:3];
      stb_cam_rw_ptr = idx[2:0];
      set_wdata(key, bit8, bmask);
      stb_alt_wsel = 1'b0;
      stb_cam_wptr_vld = 1'b1;
      stb_cam_rptr_vld = 1'b0;
      tick;
    end
  endtask

  task port_rd;
    input [4:0] idx;
    begin
      stb_cam_wptr_vld = 1'b0;
      stb_cam_rptr_vld = 1'b1;
      stb_cam_rw_tid = idx[4:3];
      stb_cam_rw_ptr = idx[2:0];
      tick;
    end
  endtask

  task port_rw;
    input [4:0]  idx;
    input [35:0] key;
    input        bit8;
    input [7:0]  bmask;
    begin
      stb_cam_rw_tid = idx[4:3];
      stb_cam_rw_ptr = idx[2:0];
      set_wdata(key, bit8, bmask);
      stb_alt_wsel = 1'b0;
      stb_cam_wptr_vld = 1'b1;
      stb_cam_rptr_vld = 1'b1;
      tick;
    end
  endtask

  task cam_op;
    input [1:0]  tid;
    input [35:0] key;
    input        bit8;
    input [7:0]  bmask;
    input [7:0]  sqsh;
    input        quad;
    input        vld;
    begin
      stb_cam_cm_tid = tid;
      set_camkey(key, bit8, bmask);
      stb_cam_sqsh_msk = sqsh;
      stb_quad_ld_cam = quad;
      stb_cam_vld = vld;
      tick;
    end
  endtask

  task init_all_entries;
    begin
      for (n = 0; n < 32; n = n + 1)
        port_wr(n[4:0], 36'h0, 1'b0, 8'h00);
      stb_cam_wptr_vld = 1'b0;
      stb_cam_rptr_vld = 1'b0;
    end
  endtask

  initial begin
    cycle = 0;
    stb_cam_data = 30'b0; stb_alt_wr_data = 30'b0;
    stb_camwr_data = 15'b0; stb_alt_wsel = 1'b0;
    stb_cam_vld = 1'b0; stb_cam_cm_tid = 2'b00;
    stb_cam_sqsh_msk = 8'b0;
    stb_cam_rw_ptr = 3'b0; stb_cam_wptr_vld = 1'b0;
    stb_cam_rptr_vld = 1'b0; stb_cam_rw_tid = 2'b00;
    stb_quad_ld_cam = 1'b0; rclk = 1'b0; rst_tri_en = 1'b0;
    tick;

    // Initialize all 32 entries to bmask=0 so unwritten entries cannot hit.
    init_all_entries;

    // ---- 1. Port write/read, write-through, alt_wsel, rst_tri_en
    // Entry index 11 = {tid 1, ptr 3}; entry index 13 = {tid 1, ptr 5}.
    port_wr(5'd11, K1, 1'b0, 8'h0F);
    show("PORT_WR11_OUT_NEW", 0);        // write block drives rdata even rptr off
    port_rd(5'd11);
    show("PORT_RD11", 0);
    port_wr(5'd13, K2, 1'b1, 8'hF0);
    port_rd(5'd13);
    show("PORT_RD13", 0);
    // write-through simultaneous read+write on entry 11 with new data
    port_rw(5'd11, K3, 1'b0, 8'hAA);
    show("PORT_RW11_WRITETHRU", 0);
    port_rd(5'd11);
    show("PORT_RD11_AFTER_RW", 0);
    // alt_wsel selects alt_wr_data[44:15]; camwr_data[14:0] still common
    stb_cam_rw_tid = 2'd2; stb_cam_rw_ptr = 3'd4; // index 20
    ent = {K4, 1'b0, 8'h33};
    stb_cam_data = ent[44:15];        // normal pipe data differs
    stb_alt_wr_data = 30'h2A5A51E; // alt data
    stb_camwr_data = ent[14:0];
    stb_alt_wsel = 1'b1;
    stb_cam_wptr_vld = 1'b1; stb_cam_rptr_vld = 1'b0;
    tick;
    stb_alt_wsel = 1'b0;
    port_rd(5'd20);
    show("PORT_ALT_WSEL_RD20", 0);
    // rst_tri_en: write suppressed, old array returned even with rptr off
    port_wr(5'd11, K1, 1'b0, 8'h0F);     // entry11 = old K1/0F
    rst_tri_en = 1'b1;
    stb_cam_rw_tid = 2'd1; stb_cam_rw_ptr = 3'd3;
    set_wdata(K4, 1'b1, 8'h55);
    stb_alt_wsel = 1'b0;
    stb_cam_wptr_vld = 1'b1; stb_cam_rptr_vld = 1'b0;
    tick;
    show("PORT_TRI_WR11_SUPPRESSED", 0);
    stb_cam_wptr_vld = 1'b0; stb_cam_rptr_vld = 1'b1;
    tick;
    show("PORT_TRI_RD11_OLD", 0);
    rst_tri_en = 1'b0;
    port_rd(5'd11);
    show("PORT_TRI_REL_RD11", 0);
    // both enables off holds rdata
    stb_cam_wptr_vld = 1'b0; stb_cam_rptr_vld = 1'b0; tick;
    show("PORT_IDLE_HOLD", 0);
    tick;
    show("PORT_IDLE_HOLD2", 0);
    // separate write entry 13 and entry 11 read: same shared address per cycle
    // (no different-entry simultaneous read/write possible).

    // ---- 2. CAM section: reinit all entries to bmask=0
    stb_cam_vld = 1'b0;
    init_all_entries;

    // Write E_A = idx 11 {tid1,ptr3}, K1, bit8=0, bmask=0F
    port_wr(5'd11, K1, 1'b0, 8'h0F);
    stb_cam_wptr_vld = 1'b0; stb_cam_rptr_vld = 1'b0;

    // hit full raw (entry 11 = ptr3 in tid1 slice)
    cam_op(2'd1, K1, 1'b0, 8'h03, 8'h00, 1'b0, 1'b1);
    show("CAM_K1_FULL_PTR3", 0);
    // partial raw: requested bytes overlap uncovered bytes
    cam_op(2'd1, K1, 1'b0, 8'h3C, 8'h00, 1'b0, 1'b1);
    show("CAM_K1_PARTIAL_PTR3", 0);
    // disjoint byte mask -> no byte_match, no hit
    cam_op(2'd1, K1, 1'b0, 8'h30, 8'h00, 1'b0, 1'b1);
    show("CAM_K1_DISJOINT", 0);
    // tag mismatch
    cam_op(2'd1, K2, 1'b0, 8'h03, 8'h00, 1'b0, 1'b1);
    show("CAM_TAG_MISS", 0);
    // bit8 (stquad) mismatch ignored when quad_ld_cam=1
    cam_op(2'd1, K1, 1'b1, 8'h03, 8'h00, 1'b0, 1'b1);
    show("CAM_BIT8_MISS_QUAD0", 0);
    cam_op(2'd1, K1, 1'b1, 8'h03, 8'h00, 1'b1, 1'b1);
    show("CAM_BIT8_IGNORED_QUAD1", 0);
    // cam_vld=0 disables all matches
    cam_op(2'd1, K1, 1'b0, 8'h03, 8'h00, 1'b0, 1'b0);
    show("CAM_VLD0_MISS", 0);
    // squashing individual cam_hit bit (ptr3)
    cam_op(2'd1, K1, 1'b0, 8'h03, 8'h08, 1'b0, 1'b1);
    show("CAM_SQSH_BIT3_MASKS", 0);
    cam_op(2'd1, K1, 1'b0, 8'h03, 8'h04, 1'b0, 1'b1);
    show("CAM_SQSH_OTHER_BIT_KEEPS", 0);

    // Second entry same thread/tag for multihit: idx 13 (ptr5), bmask 0F
    port_wr(5'd13, K1, 1'b0, 8'h0F);
    // Cross-thread entry idx 18 {tid2, ptr2}, same tag K1
    port_wr(5'd18, K1, 1'b0, 8'h0F);
    // Entry for bit8/quad test: idx 9 {tid1, ptr1}, K2, bit8=1, bmask F0
    port_wr(5'd9, K2, 1'b1, 8'hF0);
    stb_cam_wptr_vld = 1'b0; stb_cam_rptr_vld = 1'b0;

    cam_op(2'd1, K1, 1'b0, 8'h03, 8'h00, 1'b0, 1'b1);
    show("CAM_MULTIHIT_T1_PTR3_5", 0);
    cam_op(2'd2, K1, 1'b0, 8'h03, 8'h00, 1'b0, 1'b1);
    show("CAM_T2_SLICE_ONLY_PTR2", 0);
    cam_op(2'd0, K1, 1'b0, 8'h03, 8'h00, 1'b0, 1'b1);
    show("CAM_T0_SLICE_NO_HIT", 0);
    // K2 stored at ptr1 bit8=1 bmask F0: request bytes F0
    cam_op(2'd1, K2, 1'b1, 8'hC0, 8'h00, 1'b0, 1'b1);
    show("CAM_K2_PTR1_FULL", 0);
    cam_op(2'd1, K2, 1'b0, 8'hC0, 8'h00, 1'b0, 1'b1);
    show("CAM_K2_BIT8_MISMATCH", 0);
    cam_op(2'd1, K2, 1'b0, 8'hC0, 8'h00, 1'b1, 1'b1);
    show("CAM_K2_QUAD_IGNORES_BIT8", 0);
    // vld=0 with multihit also clears all
    cam_op(2'd1, K1, 1'b0, 8'h03, 8'h00, 1'b0, 1'b0);
    show("CAM_VLD0_CLEARS_MULTI", 0);
    // squashing one of two hits leaves the other
    cam_op(2'd1, K1, 1'b0, 8'h03, 8'h08, 1'b0, 1'b1);
    show("CAM_SQSH_ONE_OF_MULTI", 0);

    // CAM timing vs concurrent port write to same entry (idx 11):
    // CAM compare at posedge sees OLD array before negedge write lands.
    stb_cam_cm_tid = 2'd1;
    set_camkey(K1, 1'b0, 8'h03);
    stb_cam_sqsh_msk = 8'h00; stb_quad_ld_cam = 1'b0; stb_cam_vld = 1'b1;
    stb_cam_rw_tid = 2'd1; stb_cam_rw_ptr = 3'd3;
    set_wdata(K3, 1'b0, 8'h0F); // new tag K3 at idx 11
    stb_cam_wptr_vld = 1'b1; stb_cam_rptr_vld = 1'b0;
    tick;
    show("CAM_SAME_CYCLE_WR_KEY_IS_WDATA", 0);
    stb_cam_wptr_vld = 1'b0;
    set_camkey(K1, 1'b0, 8'h03); // keep lookup key live
    tick;
    show("CAM_AFTER_WR_K3_OTHER_K1_PTR5", 0);
    cam_op(2'd1, K3, 1'b0, 8'h03, 8'h00, 1'b0, 1'b1);
    show("CAM_LOOKUP_NEW_TAG_K3", 0);
    // Same-cycle CAM key + write to a *different* entry sharing that key:
    // old array snapshot matches the other entry (idx13=ptr5), not idx11 yet.
    port_wr(5'd13, K4, 1'b0, 8'h0F);
    stb_cam_wptr_vld = 1'b0; stb_cam_rptr_vld = 1'b0;
    stb_cam_cm_tid = 2'd1;
    set_camkey(K4, 1'b0, 8'h03);
    stb_cam_sqsh_msk = 8'h00; stb_quad_ld_cam = 1'b0; stb_cam_vld = 1'b1;
    stb_cam_rw_tid = 2'd1; stb_cam_rw_ptr = 3'd3; // idx 11
    set_wdata(K4, 1'b0, 8'h0F);
    stb_cam_wptr_vld = 1'b1; stb_cam_rptr_vld = 1'b0;
    tick;
    show("CAM_SAME_CYCLE_WR_OLD_PTR5", 0);
    stb_cam_wptr_vld = 1'b0;
    set_camkey(K4, 1'b0, 8'h03);
    tick;
    show("CAM_SAME_CYCLE_WR_NEXT_MULTI", 0);
    // CAM unaffected by rst_tri_en (only port read/write gated)
    rst_tri_en = 1'b1;
    cam_op(2'd1, K4, 1'b0, 8'h03, 8'h00, 1'b0, 1'b1);
    show("CAM_LOOKUP_TRI_STILL_HITS", 0);
    rst_tri_en = 1'b0;

    // CAM match output on an entry with no "valid" concept: rewritten entry
    // with bmask nonzero hits immediately with only stb_cam_vld set.
    cam_op(2'd1, K4, 1'b0, 8'h03, 8'h00, 1'b0, 1'b1);
    show("CAM_NO_VALID_PORT", 0);

    $display("TB_DONE cam_slice=8 per_tid collisions_observed=4");
    $finish(0);
  end

endmodule
