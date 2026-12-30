// =====================================================================
// port/tb/tb_tsb_ps1_ecc.v - directed full-chain test for P0-1/P0-2:
// TLU unit -> bridge -> walker -> PCX requester -> L2 target.
//
// Scenario: ps0 TSB probe returns a line with UE (l2_mecc=1).  The
// requester must zero that response, the walker must miss, and the TLU
// unit must try ps1.  The ps1 probe returns a clean TTE and must fill
// the DTLB with the expected STLB tag/data.  This fails if the target
// leaks mecc_r/secc_r across transactions or if a split/ps1 request
// handshake gets out of sync.
// =====================================================================
`timescale 1ns/1ps
module tb_tsb_ps1_ecc;
   localparam integer IDX_W = 9;

   reg clk = 1'b0;
   reg rst_l = 1'b0;
   always #5 clk = ~clk;

   // MRA descriptor writes
   reg         mra_wr_vld = 1'b0;
   reg  [3:0]  mra_wr_ptr = 4'd0;
   reg         mra_ps0_we = 1'b0, mra_ps1_we = 1'b0, mra_cfg_we = 1'b0;
   reg  [47:0] mra_ps0_data = 48'd0, mra_ps1_data = 48'd0;
   reg  [5:0]  mra_cfg_data = 6'd0;

   // D-side miss
   reg         dmmu_miss_g = 1'b0;
   reg  [47:0] dmmu_va_g = 48'd0;
   reg  [12:0] dmmu_ctxt_m = 13'd0;
   reg         dmmu_real_g = 1'b0;
   reg  [1:0]  dmmu_tid_g = 2'd0;
   reg  [2:0]  pid0 = 3'd1, pid1 = 3'd0, pid2 = 3'd0, pid3 = 3'd0;

   // Unit <-> requester TTE memory interface
   wire        mem_req, mem_gnt;
   wire [35:0] mem_addr16;
   wire        mem_rvalid;
   wire [63:0] mem_tag, mem_data;

   // Requester <-> target PCX/CPX
   wire [4:0]  pcx_req_pq, pcx_grant_px;
   wire        pcx_atom_pq;
   wire [123:0] pcx_data_pa;
   wire        cpx_rdy;
   wire [144:0] cpx_data;

   // Target -> TB simple L2 model
   wire        l2_rd_req, l2_rd_gnt;
   reg         l2_rd_ack = 1'b0;
   wire [39:5] l2_rd_addr;
   reg         l2_data_vld = 1'b0;
   reg  [1:0]  l2_chunk_id = 2'd0;
   reg  [127:0] l2_data_corr = 128'd0;
   reg         l2_mecc = 1'b0, l2_secc = 1'b0;

   // Fill/status
   wire        dtlb_fill_vld, itlb_fill_vld;
   wire [47:13] dtlb_fill_va, itlb_fill_va;
   wire [58:0] dtlb_fill_tag, itlb_fill_tag;
   wire [42:0] dtlb_fill_data, itlb_fill_data;
   reg         dtlb_fill_ready = 1'b0, itlb_fill_ready = 1'b0;
   reg         dtlb_fill_commit = 1'b0, dtlb_fill_reject = 1'b0;
   wire [223:0] tsb_status;

   t1_tsb_tlu_unit #(.TSB_IDX_W(IDX_W)) u_unit (
      .clk(clk), .rst_l(rst_l),
      .mra_wr_vld(mra_wr_vld), .mra_wr_ptr(mra_wr_ptr),
      .mra_ps0_we(mra_ps0_we), .mra_ps1_we(mra_ps1_we),
      .mra_cfg_we(mra_cfg_we),
      .mra_ps0_data(mra_ps0_data), .mra_ps1_data(mra_ps1_data),
      .mra_cfg_data(mra_cfg_data),
      .mmu_pctxt_wr(4'd0), .mmu_sctxt_wr(4'd0),
      .mmu_pid_wr(4'd0), .mmu_rst_evt(4'd0),
      .dtlb_mmu_evt(1'b0), .itlb_mmu_evt(1'b0),
      .dmmu_miss_g(dmmu_miss_g), .dmmu_va_g(dmmu_va_g),
      .dmmu_ctxt_m(dmmu_ctxt_m), .dmmu_real_g(dmmu_real_g),
      .dmmu_tid_g(dmmu_tid_g),
      .lsu_pid_state0(pid0), .lsu_pid_state1(pid1),
      .lsu_pid_state2(pid2), .lsu_pid_state3(pid3),
      .immu_miss_m(1'b0), .immu_va_m(48'd0), .immu_ctxt_m(13'd0),
      .immu_real_m(1'b0), .immu_tid_m(2'd0),
      .mem_req(mem_req), .mem_gnt(mem_gnt), .mem_addr16(mem_addr16),
      .mem_rvalid(mem_rvalid), .mem_tag(mem_tag), .mem_data(mem_data),
      .dtlb_fill_vld(dtlb_fill_vld), .dtlb_fill_va(dtlb_fill_va),
      .dtlb_fill_tag(dtlb_fill_tag), .dtlb_fill_data(dtlb_fill_data),
      .dtlb_fill_ready(dtlb_fill_ready),
      .dtlb_fill_commit(dtlb_fill_commit),
      .dtlb_fill_reject(dtlb_fill_reject),
      .itlb_fill_vld(itlb_fill_vld), .itlb_fill_va(itlb_fill_va),
      .itlb_fill_tag(itlb_fill_tag), .itlb_fill_data(itlb_fill_data),
      .itlb_fill_ready(itlb_fill_ready),
      .itlb_fill_commit(1'b0), .itlb_fill_reject(1'b0),
      .tsb_status(tsb_status)
   );

   t1_tsb_pcx_requester u_req (
      .clk(clk), .rst_l(rst_l),
      .mem_req(mem_req), .mem_gnt(mem_gnt), .mem_addr16(mem_addr16),
      .mem_rvalid(mem_rvalid), .mem_tag(mem_tag), .mem_data(mem_data),
      .pcx_req_pq(pcx_req_pq), .pcx_atom_pq(pcx_atom_pq),
      .pcx_data_pa(pcx_data_pa), .pcx_grant_px(pcx_grant_px),
      .cpx_rdy(cpx_rdy), .cpx_data(cpx_data)
   );

   assign l2_rd_gnt = l2_rd_req;

   t1_tsb_l2_target u_tgt (
      .clk(clk), .rst_l(rst_l),
      .pcx_req_pq(pcx_req_pq), .pcx_atom_pq(pcx_atom_pq),
      .pcx_data_pa(pcx_data_pa), .pcx_grant_px(pcx_grant_px),
      .cpx_rdy(cpx_rdy), .cpx_data(cpx_data),
      .l2_rd_req(l2_rd_req), .l2_rd_gnt(l2_rd_gnt), .l2_rd_addr(l2_rd_addr),
      .l2_rd_ack(l2_rd_ack), .l2_data_vld(l2_data_vld),
      .l2_chunk_id(l2_chunk_id), .l2_data_corr(l2_data_corr),
      .l2_mecc(l2_mecc), .l2_secc(l2_secc)
   );

   integer errors = 0;
   task fail;
      input [8*100-1:0] msg;
      begin
         errors = errors + 1;
         $display("TSB PS1 ECC FAIL: %0s (t=%0t)", msg, $time);
      end
   endtask

   // Assert every walker request acceptance corresponds to U_RESP.
   reg walker_req_fire_q;
   always @(posedge clk) begin
      if (!rst_l)
         walker_req_fire_q <= 1'b0;
      else
         walker_req_fire_q <= u_unit.u_bridge.u_walker.req_valid &&
                              u_unit.u_bridge.u_walker.req_ready;
   end
   always @(negedge clk) begin
      if (rst_l && walker_req_fire_q && u_unit.ustate !== 2'd2) begin
         errors = errors + 1;
         $display("TSB PS1 ECC FAIL: walker accepted request without TLU U_RESP (t=%0t)", $time);
      end
   end

   function [47:0] mk_field;
      input [26:0] base29_13;
      input [3:0]  size;
      begin
         mk_field = {8'b0, base29_13, 9'b0, size};
      end
   endfunction

   function [63:0] mk_tag;
      input [47:0] va;
      input [12:0] ctxt;
      begin
         mk_tag = {{16{va[47]}}, va[47:13], ctxt};
      end
   endfunction

   function [63:0] mk_data;
      input [39:0] pa;
      reg [63:0] d;
      begin
         d = 64'd0;
         d[63] = 1'b1;
         d[39:13] = pa[39:13];
         d[2] = 1'b1;
         d[1] = 1'b1;
         mk_data = d;
      end
   endfunction

   function [58:0] ref_stlb_tag;
      input [63:0] data64;
      input [47:0] va;
      input [12:0] ctxt;
      input [2:0]  pid;
      input        real_bit;
      reg [2:0] pgsz;
      reg v27, v21, v15;
      reg [53:0] t;
      reg par;
      begin
         pgsz = {data64[48], data64[62:61]};
         v27 = (pgsz == 3'b000) || (pgsz == 3'b001) || (pgsz == 3'b011);
         v21 = (pgsz == 3'b000) || (pgsz == 3'b001);
         v15 = (pgsz == 3'b000);
         t = {va[47:28], va[27:22], v27, data64[63], data64[6],
              1'b1, va[21:16], v21, va[15:13], v15, ctxt};
         par = ^{pid, real_bit, t[53:27], t[25], t[23:0]};
         ref_stlb_tag = {pid, real_bit, par, t};
      end
   endfunction

   function [42:0] ref_stlb_data;
      input [63:0] data64;
      reg [2:0] pgsz;
      reg v27, v21, v15;
      reg [41:0] d;
      reg par;
      begin
         pgsz = {data64[48], data64[62:61]};
         v27 = (pgsz == 3'b000) || (pgsz == 3'b001) || (pgsz == 3'b011);
         v21 = (pgsz == 3'b000) || (pgsz == 3'b001);
         v15 = (pgsz == 3'b000);
         d = {data64[39:28], data64[27:22], ~v27,
              data64[21:16], ~v21,
              data64[15:13], ~v15,
              data64[63], data64[60], data64[59], data64[6],
              data64[5], data64[4], data64[3], data64[2], data64[1],
              3'b000};
         par = ^d;
         ref_stlb_data = {par, d};
      end
   endfunction

   task mra_write;
      input [3:0] ptr;
      input ps0, ps1, cfg;
      input [47:0] p0, p1;
      input [5:0] cf;
      begin
         @(negedge clk);
         mra_wr_vld = 1'b1;
         mra_wr_ptr = ptr;
         mra_ps0_we = ps0; mra_ps1_we = ps1; mra_cfg_we = cfg;
         mra_ps0_data = p0; mra_ps1_data = p1; mra_cfg_data = cf;
         @(posedge clk);
         @(negedge clk);
         mra_wr_vld = 1'b0;
         mra_ps0_we = 1'b0; mra_ps1_we = 1'b0; mra_cfg_we = 1'b0;
      end
   endtask

   integer t, kk;
   task respond_l2;
      input [39:0] exp_pa;
      input [1:0]  err_bits;   // injected on beat 0: {mecc,secc}
      input [63:0] tte_tag;
      input [63:0] tte_data;
      reg [511:0] ln;
      begin
         ln = 512'd0;
         for (kk = 0; kk < 8; kk = kk + 1) begin
            ln[511 - kk*8 -: 8] =
               (tte_tag >> (8*(7-kk))) & 8'hff;
            ln[511 - (8+kk)*8 -: 8] =
               (tte_data >> (8*(7-kk))) & 8'hff;
         end
         t = 0;
         while (!l2_rd_req && t < 300) begin @(posedge clk); t = t + 1; end
         if (!l2_rd_req) fail("l2_rd_req timeout");
         if (l2_rd_addr !== exp_pa[39:5]) begin
            $display("TSB PS1 ECC FAIL: l2_rd_addr=%h exp=%h",
                     l2_rd_addr, exp_pa[39:5]);
            errors = errors + 1;
         end
         // target sees combinational gnt at next edge
         @(posedge clk);
         @(negedge clk);
         l2_rd_ack = 1'b1;
         @(posedge clk);
         @(negedge clk);
         l2_rd_ack = 1'b0;
         for (kk = 0; kk < 4; kk = kk + 1) begin
            l2_data_vld = 1'b1;
            l2_chunk_id = kk[1:0];
            case (kk)
               0: l2_data_corr = ln[511:384];
               1: l2_data_corr = ln[383:256];
               2: l2_data_corr = ln[255:128];
               default: l2_data_corr = ln[127:0];
            endcase
            l2_mecc = (kk == 0) && err_bits[1];
            l2_secc = (kk == 0) && err_bits[0];
            @(posedge clk);
            @(negedge clk);
         end
         l2_data_vld = 1'b0;
         l2_mecc = 1'b0;
         l2_secc = 1'b0;
         repeat (3) @(posedge clk);
      end
   endtask

   reg [47:0] va1;
   reg [12:0] ctxt1;
   reg [47:0] fld0, fld1;
   reg [63:0] tte_tag, tte_data;
   reg [58:0] exp_tag;
   reg [42:0] exp_data;
   reg [39:0] ps0_pa, ps1_pa;

   initial begin
      va1      = 48'h0000_0441_0000;
      ctxt1    = 13'd0;
      fld0     = mk_field(27'h0001000, 4'd0); // 0x02000000
      fld1     = mk_field(27'h0002000, 4'd0); // 0x04000000
      tte_tag  = mk_tag(va1, ctxt1);
      tte_data = mk_data(40'h00_f000_2000);
      exp_tag  = ref_stlb_tag(tte_data, va1, ctxt1, pid0, 1'b0);
      exp_data = ref_stlb_data(tte_data);
      ps0_pa   = (40'h02000000) + (((va1 >> 13) & 9'h1ff) << 4);
      ps1_pa   = (40'h04000000) + (((va1 >> 13) & 9'h1ff) << 4);

      repeat (5) @(posedge clk);
      rst_l = 1'b1;
      repeat (2) @(posedge clk);

      // Program ps0 and ps1 descriptors (both 8K context config).
      mra_write(4'b0000, 1'b1, 1'b1, 1'b1, fld0, fld1, 6'b000_000);

      @(negedge clk);
      dmmu_ctxt_m = ctxt1;
      @(posedge clk);
      @(negedge clk);
      dmmu_miss_g = 1'b1;
      dmmu_va_g = va1;
      dmmu_tid_g = 2'd0;
      dmmu_real_g = 1'b0;
      @(posedge clk);
      @(negedge clk);
      dmmu_miss_g = 1'b0;

      // ps0 probe returns UE even though the line holds a valid TTE:
      // requester must zero it, walker must miss, unit must try ps1.
      respond_l2(ps0_pa, 2'b10, tte_tag, tte_data);
      // ps1 probe is clean and must fill the DTLB.
      respond_l2(ps1_pa, 2'b00, tte_tag, tte_data);

      t = 0;
      while (!dtlb_fill_vld && t < 300) begin @(posedge clk); t = t + 1; end
      if (!dtlb_fill_vld) fail("dtlb_fill_vld timeout after ps1 hit");
      if (itlb_fill_vld) fail("itlb_fill_vld wrongly asserted");
      if (dtlb_fill_tag !== exp_tag) fail("fill tag mismatch");
      if (dtlb_fill_data !== exp_data) fail("fill data mismatch");
      @(negedge clk);
      dtlb_fill_ready = 1'b1;
      dtlb_fill_commit = 1'b1;
      @(posedge clk);
      @(negedge clk);
      dtlb_fill_ready = 1'b0;
      dtlb_fill_commit = 1'b0;
      repeat (3) @(posedge clk);
      if (tsb_status[0] !== 1'b0) fail("status busy did not clear");
      if (tsb_status[1] !== 1'b1) fail("status hit not set");
      if (tsb_status[2] !== 1'b0) fail("status fallback wrongly set");
      if (tsb_status[7:5] !== 3'd0) fail("unexpected status encode");
      if (tsb_status[15:8] !== 8'd1) fail("hit count not 1");
      if (tsb_status[23:16] !== 8'd0) fail("fallback count not 0");
      if (tsb_status[31:24] !== 8'd1) fail("miss count not 1");

      if (errors == 0)
         $display("TSB PS1 ECC PASS: ps0 UE -> ps1 clean hit + fill + no ECC state leak");
      else
         $display("TSB PS1 ECC FAIL: errors=%0d", errors);
      $finish;
   end

   initial begin
      repeat (5000) @(posedge clk);
      $display("TSB PS1 ECC FAIL: timeout");
      $finish;
   end
endmodule
