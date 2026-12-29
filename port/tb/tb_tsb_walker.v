// =====================================================================
// port/tb/tb_tsb_walker.v - reference-MMU diff + protocol test for the
// standalone hardware TSB walker (port/rtl/t1_tsb_walker.v).
//
// The reference MMU lookup below is an independent field-by-field T1
// STLB tag decoder using the lsu.h STLB_TAG_* layout.  For each random
// request the bench builds a 64-entry TSB, chooses hit/miss TTE cases,
// checks the walker's memory address/handshake/flow control, and
// compares rsp_hit/rsp_tte_tag/rsp_tte_data against the reference.
// =====================================================================
`timescale 1ns/1ps

module tb_tsb_walker;
   localparam integer IDX_W = 6;
   localparam integer ENTRIES = 1 << IDX_W;
   localparam [35:0] TSB_BASE16 = 36'h123456780; // PA[39:4] base, 64-entry aligned

   reg clk = 1'b0;
   reg rst_l = 1'b0;
   always #5 clk = ~clk;

   reg              req_valid = 1'b0;
   wire             req_ready;
   reg  [47:0]      req_va = 48'd0;
   reg  [2:0]       req_pgsz = 3'b000;
   reg  [12:0]      req_ctxt = 13'd0;
   reg  [2:0]       req_pid = 3'd0;
   reg              req_real = 1'b0;
   reg  [35:0]      req_tsb_base16 = TSB_BASE16;
   reg  [IDX_W-1:0] req_tsb_mask = {IDX_W{1'b1}};

   wire             mem_req;
   reg              mem_gnt = 1'b0;
   wire [35:0]      mem_addr16;
   reg              mem_rvalid = 1'b0;
   reg  [63:0]      mem_tag = 64'd0;
   reg  [63:0]      mem_data = 64'd0;

   wire             rsp_valid;
   reg              rsp_ready = 1'b0;
   wire             rsp_hit;
   wire [58:0]      rsp_tte_tag;
   wire [42:0]      rsp_tte_data;

   t1_tsb_walker #(.TSB_IDX_W(IDX_W)) dut (
      .clk(clk), .rst_l(rst_l),
      .req_valid(req_valid), .req_ready(req_ready),
      .req_va(req_va), .req_pgsz(req_pgsz), .req_ctxt(req_ctxt),
      .req_pid(req_pid),
      .req_real(req_real), .req_tsb_base16(req_tsb_base16),
      .req_tsb_mask(req_tsb_mask),
      .mem_req(mem_req), .mem_gnt(mem_gnt), .mem_addr16(mem_addr16),
      .mem_rvalid(mem_rvalid), .mem_tag(mem_tag), .mem_data(mem_data),
      .rsp_valid(rsp_valid), .rsp_ready(rsp_ready), .rsp_hit(rsp_hit),
      .rsp_tte_tag(rsp_tte_tag), .rsp_tte_data(rsp_tte_data)
   );

   // TSB array of 16-byte TTE entries
   reg [63:0] tsb_tag  [0:ENTRIES-1];
   reg [63:0] tsb_data [0:ENTRIES-1];

   integer errors = 0;

   task fail;
      input [8*80-1:0] msg;
      begin
         errors = errors + 1;
         $display("TSB WALKER FAIL: %0s (t=%0t)", msg, $time);
      end
   endtask

   // ------------------------------------------------
   // synchronous memory responder with random latency
   // ------------------------------------------------
   localparam [1:0] M_IDLE = 2'd0, M_GNT = 2'd1, M_WAIT = 2'd2, M_VLD = 2'd3;
   reg [1:0]  mstate = M_IDLE;
   reg [35:0] maddr_q = 36'd0;
   reg [7:0]  mdelay = 8'd0;
   integer    seed = 32'h1a2b3c4d;
   reg [7:0]  mrand;
   integer    addr_err_seen = 0;

   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         mstate   <= M_IDLE;
         mem_gnt  <= 1'b0;
         mem_rvalid <= 1'b0;
         mem_tag  <= 64'd0;
         mem_data <= 64'd0;
         maddr_q  <= 36'd0;
         mdelay   <= 8'd0;
      end else begin
         mem_gnt    <= 1'b0;
         mem_rvalid <= 1'b0;
         case (mstate)
            M_IDLE: begin
               if (mem_req) begin
                  maddr_q <= mem_addr16;
                  mdelay  <= ($random(seed) & 3);
                  mstate  <= M_GNT;
               end
            end
            M_GNT: begin
               mem_gnt <= 1'b1;
               mstate  <= M_WAIT;
            end
            M_WAIT: begin
               if (mdelay == 8'd0) begin
                  mem_rvalid <= 1'b1;
                  mem_tag    <= tsb_tag[(maddr_q - TSB_BASE16)];
                  mem_data   <= tsb_data[(maddr_q - TSB_BASE16)];
                  mstate     <= M_VLD;
               end else begin
                  mdelay <= mdelay - 8'd1;
               end
            end
            default: begin // M_VLD
               mstate <= M_IDLE;
            end
         endcase
      end
   end

   // ------------------------------------------------
   // independent reference MMU lookup (lsu.h STLB_TAG layout)
   // ------------------------------------------------
   function ref_hit;
      input [63:0] tag64;
      input [63:0] data64;
      input [47:0] va;
      input [12:0] ctxt;
      input [2:0]  pid;
      input        real_bit;
      reg [58:0] tag;
      begin
         tag = tag64[58:0];
         ref_hit = tag[26] &&                       // STLB_TAG_V
                   (tag[58:56] == pid) &&           // PID
                   (tag[55] == real_bit) &&         // R
                   (tag[53:34] == va[47:28]) &&     // VA47_28
                   (!tag[27] || (tag[33:28] == va[27:22])) &&
                   (!tag[17] || (tag[23:18] == va[21:16])) &&
                   (!tag[13] || (tag[16:14] == va[15:13])) &&
                   (real_bit || (tag[12:0] == ctxt));
      end
   endfunction

   function [IDX_W-1:0] ref_index;
      input [47:0] va;
      input [12:0] ctxt;
      input [IDX_W-1:0] mask;
      input [2:0]  pgsz;
      reg [IDX_W-1:0] h;
      begin
         case (pgsz)
            3'b001:  h = va[15+IDX_W:16] ^ ctxt[IDX_W-1:0]; // 64 KiB
            3'b011:  h = va[21+IDX_W:22] ^ ctxt[IDX_W-1:0]; // 4 MiB
            3'b101:  h = va[27+IDX_W:28] ^ ctxt[IDX_W-1:0]; // 256 MiB
            default: h = va[12+IDX_W:13] ^ ctxt[IDX_W-1:0]; // 8 KiB
         endcase
         ref_index = h & mask;
      end
   endfunction

   function [58:0] make_tag;
      input [47:0] va;
      input [12:0] ctxt;
      input [2:0]  pid;
      input        real_bit;
      input        valid;
      input [2:0]  pgsz;
      reg [58:0] t;
      begin
         t = 59'd0;
         t[58:56] = pid;
         t[55]    = real_bit;
         t[53:34] = va[47:28];
         t[33:28] = va[27:22];
         t[27]    = (pgsz != 3'b101);
         t[26]    = valid;
         t[23:18] = va[21:16];
         t[17]    = (pgsz == 3'b000) || (pgsz == 3'b001);
         t[16:14] = va[15:13];
         t[13]    = (pgsz == 3'b000);
         t[12:0]  = ctxt;
         make_tag = t;
      end
   endfunction

   // ------------------------------------------------
   // per-request driver/checker
   // ------------------------------------------------
   task do_request;
      input integer iter;
      reg [47:0] va;
      reg [12:0] ctxt;
      reg [2:0]  pid;
      reg        real_bit;
      reg [2:0]  pgsz;
      reg [IDX_W-1:0] idx;
      reg [58:0] tag_ref;
      reg [63:0] tag64, data64;
      reg        exp_hit;
      reg [35:0] exp_addr16;
      integer    t;
      reg [58:0] held_tag;
      reg [42:0] held_data;
      reg        held_hit;
      reg        hit_case;
      begin
         // random request (page size sampled; VA low offset bits arbitrary)
         va       = {$random(seed), $random(seed)};
         ctxt     = $random(seed) & 13'h1FFF;
         pid      = $random(seed) & 3'h7;
         real_bit = $random(seed) & 1;
         case ($random(seed) & 3)
            0: pgsz = 3'b000; // 8 KiB
            1: pgsz = 3'b001; // 64 KiB
            2: pgsz = 3'b011; // 4 MiB
            3: pgsz = 3'b101; // 256 MiB
         endcase
         idx      = ref_index(va, ctxt, req_tsb_mask, pgsz);
         hit_case = $random(seed) & 1;

         if (hit_case) begin
            tag_ref = make_tag(va, ctxt, pid, real_bit, 1'b1, pgsz);
         end else begin
            // force a mismatch in one of the compared fields
            tag_ref = make_tag(va, ctxt, pid, real_bit, 1'b1, pgsz);
            case ($random(seed) & 7)
               0: tag_ref[26] = 1'b0;                 // invalid
               1: tag_ref[58:56] = tag_ref[58:56] + 1; // pid
               2: tag_ref[53:34] = tag_ref[53:34] ^ 1; // va hi
               3: tag_ref[55] = ~tag_ref[55];          // real
               4: tag_ref[12:0] = tag_ref[12:0] ^ 1;   // ctxt
               5: if (tag_ref[27]) tag_ref[33:28] = tag_ref[33:28] ^ 1;
                  else tag_ref[58:56] = tag_ref[58:56] + 1;
               6: if (tag_ref[17]) tag_ref[23:18] = tag_ref[23:18] ^ 1;
                  else tag_ref[58:56] = tag_ref[58:56] + 1;
               default: if (tag_ref[13]) tag_ref[16:14] = tag_ref[16:14] ^ 1;
                        else tag_ref[58:56] = tag_ref[58:56] + 1;
            endcase
         end
         tag64  = {5'b0, tag_ref};
         data64 = {$random(seed), $random(seed)};

         tsb_tag[idx]  = tag64;
         tsb_data[idx] = data64;

         // drive request
         @(negedge clk);
         req_va       = va;
         req_pgsz     = pgsz;
         req_ctxt     = ctxt;
         req_pid      = pid;
         req_real     = real_bit;
         req_tsb_mask = {IDX_W{1'b1}};
         req_valid    = 1'b1;
         rsp_ready    = 1'b0;

         t = 0;
         while (!req_ready && t < 100) begin @(posedge clk); t = t + 1; end
         if (!req_ready) fail("req_ready timeout");
         @(posedge clk); // accepted at this edge
         @(negedge clk);
         req_valid = 1'b0;

         // expected address = base + index
         exp_addr16 = TSB_BASE16 + idx;

         // wait for response and hold under backpressure
         t = 0;
         while (!rsp_valid && t < 200) begin @(posedge clk); t = t + 1; end
         if (!rsp_valid) fail("rsp_valid timeout");
         held_hit  = rsp_hit;
         held_tag  = rsp_tte_tag;
         held_data = rsp_tte_data;
         exp_hit   = ref_hit(tag64, data64, va, ctxt, pid, real_bit);

         // hold rsp_ready low for a few cycles and verify stable output
         repeat (2) begin
            @(posedge clk);
            if (!rsp_valid ||
                rsp_hit !== held_hit ||
                rsp_tte_tag !== held_tag ||
                rsp_tte_data !== held_data)
               fail("response changed while stalled");
         end
         @(negedge clk);
         rsp_ready = 1'b1;
         @(posedge clk);
         if (rsp_hit !== exp_hit) begin
            errors = errors + 1;
            $display("TSB WALKER FAIL: iter=%0d hit got=%b exp=%b va=%h ctxt=%h pid=%0d real=%b tag=%h",
                     iter, rsp_hit, exp_hit, va, ctxt, pid, real_bit, tag64);
         end
         if (rsp_tte_tag !== tag64[58:0])
            fail("rsp_tte_tag does not echo fetched tag");
         if (rsp_tte_data !== data64[42:0])
            fail("rsp_tte_data does not echo fetched data");
         @(negedge clk);
         rsp_ready = 1'b0;
         req_va = 48'd0;
      end
   endtask

   // Fixed request used to prove all VAs within a large page select the
   // same TSB slot and match one TTE.
   task do_fixed_request;
      input [47:0] va;
      input [12:0] ctxt;
      input [2:0]  pid;
      input        real_bit;
      input [2:0]  pgsz;
      input        exp_hit;
      reg [IDX_W-1:0] idx;
      reg [58:0] tag_ref;
      reg [63:0] tag64, data64;
      integer t;
      begin
         idx = ref_index(va, ctxt, {IDX_W{1'b1}}, pgsz);
         tag_ref = make_tag(va, ctxt, pid, real_bit, 1'b1, pgsz);
         tag64  = {5'b0, tag_ref};
         data64 = {$random(seed), $random(seed)};
         tsb_tag[idx]  = tag64;
         tsb_data[idx] = data64;
         @(negedge clk);
         req_va = va; req_ctxt = ctxt; req_pid = pid;
         req_real = real_bit; req_pgsz = pgsz;
         req_tsb_base16 = TSB_BASE16;
         req_tsb_mask = {IDX_W{1'b1}};
         req_valid = 1'b1; rsp_ready = 1'b0;
         t = 0;
         while (!req_ready && t < 100) begin @(posedge clk); t = t + 1; end
         if (!req_ready) fail("req_ready timeout");
         @(posedge clk);
         @(negedge clk);
         req_valid = 1'b0;
         t = 0;
         while (!rsp_valid && t < 200) begin @(posedge clk); t = t + 1; end
         if (!rsp_valid) fail("rsp_valid timeout");
         if (rsp_hit !== exp_hit) begin
            errors = errors + 1;
            $display("TSB WALKER FAIL: fixed page probe hit=%b exp=%b va=%h pgsz=%b",
                     rsp_hit, exp_hit, va, pgsz);
         end
         if (rsp_tte_tag !== tag_ref) fail("fixed page probe tag mismatch");
         @(negedge clk);
         rsp_ready = 1'b1;
         @(posedge clk);
         @(negedge clk);
         rsp_ready = 1'b0;
         req_va = 48'd0;
      end
   endtask

   // verify memory address on each granted request
   always @(posedge clk) begin
      if (rst_l && mem_req && mem_gnt) begin
         if ((mem_addr16 < TSB_BASE16) ||
             (mem_addr16 >= TSB_BASE16 + ENTRIES)) begin
            addr_err_seen = addr_err_seen + 1;
            $display("TSB WALKER FAIL: mem_addr16=%h base=%h",
                     mem_addr16, TSB_BASE16);
         end
      end
   end

   integer i;
   initial begin
      // initialize TSB to zero
      for (i = 0; i < ENTRIES; i = i + 1) begin
         tsb_tag[i] = 64'd0;
         tsb_data[i] = 64'd0;
      end
      repeat (5) @(posedge clk);
      rst_l = 1'b1;
      repeat (3) @(posedge clk);

      // Page-size-aware index: different offsets within one large page
      // must select the same TSB slot and hit the same TTE.
      // 64 KiB page: vary bits [15:13] (which the old 8 KiB-only hash
      // used for indexing) while keeping page number constant.
      do_fixed_request(48'h0000_2345_0123, 13'h0011, 3'd2, 1'b0,
                       3'b001, 1'b1);
      do_fixed_request(48'h0000_2345_E456, 13'h0011, 3'd2, 1'b0,
                       3'b001, 1'b1);
      // 4 MiB page: vary bits [21:13] within the same 4 MiB page.
      do_fixed_request(48'h0000_4040_0123, 13'h0022, 3'd3, 1'b0,
                       3'b011, 1'b1);
      do_fixed_request(48'h0000_405F_E456, 13'h0022, 3'd3, 1'b0,
                       3'b011, 1'b1);
      // 256 MiB page: vary bits [27:13] within the same 256 MiB page.
      do_fixed_request(48'h0000_8000_0123, 13'h0033, 3'd4, 1'b0,
                       3'b101, 1'b1);
      do_fixed_request(48'h0000_8FFF_E456, 13'h0033, 3'd4, 1'b0,
                       3'b101, 1'b1);

      for (i = 0; i < 1000; i = i + 1)
         do_request(i);

      if (addr_err_seen != 0) errors = errors + addr_err_seen;
      if (errors == 0)
         $display("TSB WALKER PASS: 1000 random TTE probes match reference MMU; protocol/backpressure OK");
      else
         $display("TSB WALKER FAIL: errors=%0d", errors);
      $finish;
   end

   initial begin
      repeat (200000) @(posedge clk);
      $display("TSB WALKER FAIL: global timeout");
      $finish;
   end
endmodule
