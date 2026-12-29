// =====================================================================
// port/tb/tb_tsb_walker.v - reference-MMU diff + protocol test for the
// integrated hardware TSB walker (port/rtl/t1_tsb_walker.v).
//
// The memory model stores TSB entries in the T1 sun4r software TTE
// format used by the fast TLB miss handler: 64-bit TTE tag (canonical
// VA[47:13] | context) followed by 64-bit TTE data (V, size, PA, flags).
// The walker converts a hit to the STLB hardware tag/data pair accepted
// by the TLB write port.  A separate reference model decodes and matches
// the software TTE and builds the expected STLB tag/data; every request
// checks address, hit, STLB tag/data, stall stability, and backpressure.
// =====================================================================
`timescale 1ns/1ps

module tb_tsb_walker;
   localparam integer IDX_W = 6;
   localparam integer ENTRIES = 1 << IDX_W;
   localparam [35:0] TSB_BASE16 = 36'h123456780;

   reg clk = 1'b0;
   reg rst_l = 1'b0;
   always #5 clk = ~clk;

   reg              cfg_we = 1'b0;
   wire             cfg_ready;
   reg  [35:0]      cfg_base16 = TSB_BASE16;
   reg  [IDX_W-1:0] cfg_mask = {IDX_W{1'b1}};
   reg  [2:0]       cfg_pgsz = 3'b000;

   reg              req_valid = 1'b0;
   wire             req_ready;
   reg  [47:0]      req_va = 48'd0;
   reg  [12:0]      req_ctxt = 13'd0;
   reg  [2:0]       req_pid = 3'd0;
   reg              req_real = 1'b0;

   reg  [35:0]      cur_base16 = TSB_BASE16;
   reg  [IDX_W-1:0] cur_mask = {IDX_W{1'b1}};
   reg  [2:0]       cur_pgsz = 3'b000;
   reg  [35:0]      exp_mem_addr16 = 36'd0;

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
      .cfg_we(cfg_we), .cfg_ready(cfg_ready),
      .cfg_base16(cfg_base16), .cfg_mask(cfg_mask), .cfg_pgsz(cfg_pgsz),
      .req_valid(req_valid), .req_ready(req_ready),
      .req_va(req_va), .req_ctxt(req_ctxt), .req_pid(req_pid),
      .req_real(req_real),
      .mem_req(mem_req), .mem_gnt(mem_gnt), .mem_addr16(mem_addr16),
      .mem_rvalid(mem_rvalid), .mem_tag(mem_tag), .mem_data(mem_data),
      .rsp_valid(rsp_valid), .rsp_ready(rsp_ready), .rsp_hit(rsp_hit),
      .rsp_tte_tag(rsp_tte_tag), .rsp_tte_data(rsp_tte_data)
   );

   reg [63:0] tsb_tag  [0:ENTRIES-1];
   reg [63:0] tsb_data [0:ENTRIES-1];

   integer errors = 0;
   task fail;
      input [8*100-1:0] msg;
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
   integer    addr_err_seen = 0;

   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         mstate <= M_IDLE;
         mem_gnt <= 1'b0;
         mem_rvalid <= 1'b0;
         mem_tag <= 64'd0;
         mem_data <= 64'd0;
         maddr_q <= 36'd0;
         mdelay <= 8'd0;
      end else begin
         mem_gnt <= 1'b0;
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
            default: mstate <= M_IDLE;
         endcase
      end
   end

   // ------------------------------------------------
   // reference model: T1 sun4r TTE decode + STLB conversion
   // ------------------------------------------------
   function [1:0] size_bits;
      input [2:0] pgsz;
      begin
         // 3-bit code {size2, size[1:0]} encoded as bit48 + data[62:61]
         case (pgsz)
            3'b000: size_bits = 2'b00;
            3'b001: size_bits = 2'b01;
            3'b011: size_bits = 2'b11;
            3'b101: size_bits = 2'b01;
            default: size_bits = 2'b00;
         endcase
      end
   endfunction

   function [63:0] make_soft_tag;
      input [47:0] va;
      input [12:0] ctxt;
      begin
         make_soft_tag = {{16{va[47]}}, va[47:13], ctxt};
      end
   endfunction

   function [63:0] make_soft_data;
      input [2:0]  pgsz;
      input [39:0] pa;
      input        v;
      input [5:0]  flags;
      reg [63:0] d;
      begin
         d = 64'd0;
         d[63]    = v;
         d[62:61] = size_bits(pgsz);
         d[48]    = pgsz[2];
         d[39:13] = pa[39:13];
         d[6:1]   = flags;
         d[0]     = 1'b1;
         make_soft_data = d;
      end
   endfunction

   function [2:0] decode_tte_pgsz;
      input [63:0] data64;
      begin
         decode_tte_pgsz = {data64[48], data64[62:61]};
      end
   endfunction

   function ref_hit;
      input [63:0] tag64;
      input [63:0] data64;
      input [47:0] va;
      input [12:0] ctxt;
      reg [2:0] pgsz;
      reg canon, size_ok, va_ok;
      begin
         pgsz = decode_tte_pgsz(data64);
         canon = (tag64[63:48] == {16{tag64[47]}}) &&
                 (tag64[47] == va[47]);
         size_ok = (pgsz == 3'b000) || (pgsz == 3'b001) ||
                   (pgsz == 3'b011) || (pgsz == 3'b101);
         case (pgsz)
            3'b000: va_ok = (tag64[47:13] == va[47:13]);
            3'b001: va_ok = (tag64[47:16] == va[47:16]);
            3'b011: va_ok = (tag64[47:22] == va[47:22]);
            3'b101: va_ok = (tag64[47:28] == va[47:28]);
            default: va_ok = 1'b0;
         endcase
         ref_hit = data64[63] && size_ok && canon &&
                   (tag64[12:0] == ctxt) && va_ok;
      end
   endfunction

   function [IDX_W-1:0] ref_index;
      input [47:0] va;
      input [IDX_W-1:0] mask;
      input [2:0]  pgsz;
      reg [IDX_W-1:0] h;
      begin
         case (pgsz)
            3'b001:  h = va[15+IDX_W:16];
            3'b011:  h = va[21+IDX_W:22];
            3'b101:  h = va[27+IDX_W:28];
            default: h = va[12+IDX_W:13];
         endcase
         ref_index = h & mask;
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
         pgsz = decode_tte_pgsz(data64);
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
         pgsz = decode_tte_pgsz(data64);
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

   task cfg_write;
      input [35:0] base16;
      input [IDX_W-1:0] mask;
      input [2:0] pgsz;
      integer t;
      begin
         @(negedge clk);
         cfg_base16 = base16;
         cfg_mask   = mask;
         cfg_pgsz   = pgsz;
         cfg_we     = 1'b1;
         t = 0;
         while (!cfg_ready && t < 100) begin @(posedge clk); t = t + 1; end
         if (!cfg_ready) fail("cfg_ready timeout");
         @(posedge clk);
         @(negedge clk);
         cfg_we = 1'b0;
         cur_base16 = base16;
         cur_mask   = mask;
         cur_pgsz   = pgsz;
      end
   endtask

   task do_request;
      input integer iter;
      reg [47:0] va;
      reg [12:0] ctxt;
      reg [2:0]  pid;
      reg        real_bit;
      reg [2:0]  pgsz;
      reg [2:0]  tte_pgsz;
      reg [IDX_W-1:0] idx;
      reg [63:0] tag64, data64;
      reg [58:0] exp_tag, held_tag;
      reg [42:0] exp_data, held_data;
      reg        exp_hit, held_hit;
      reg [35:0] exp_addr16;
      integer    t;
      reg [5:0]  flags;
      begin
         va       = {$random(seed), $random(seed)};
         ctxt     = $random(seed) & 13'h1FFF;
         pid      = $random(seed) & 3'h7;
         real_bit = $random(seed) & 1;
         pgsz     = cur_pgsz;
         // keep TTE page size primarily equal to descriptor page size,
         // with occasional large-page/unsupported-size entries.
         tte_pgsz = pgsz;
         idx      = ref_index(va, cur_mask, pgsz);
         flags    = $random(seed);

         tag64  = make_soft_tag(va, ctxt);
         data64 = make_soft_data(tte_pgsz, $random(seed) & 40'hFF_FFFF_E000,
                                 1'b1, flags);

         // choose hit vs. targeted miss
         if (($random(seed) & 3) != 0) begin
            // hit case; on large-page cases vary in-page tag bits to
            // prove masked compare ignores them.
            if (pgsz == 3'b001)
               tag64[15:13] = $random(seed) & 3'b111;
            else if (pgsz == 3'b011)
               tag64[21:13] = $random(seed) & 9'h1ff;
            else if (pgsz == 3'b101)
               tag64[27:13] = $random(seed) & 15'h7fff;
         end else begin
            case ($random(seed) & 7)
               0: data64[63] = 1'b0;                    // invalid V
               1: begin data64[62:61] = 2'b10; data64[48] = 1'b0; end // unsupported 512K
               2: tag64[12:0] = tag64[12:0] ^ 13'h1;    // context mismatch
               3: tag64[63:48] = ~tag64[63:48];         // non-canonical tag
               4: tag64[47:28] = tag64[47:28] ^ 20'h1;  // VA mismatch high
               5: tag64[13] = ~tag64[13];               // 8K VA mismatch
               6: data64[48] = ~data64[48];             // size2 change
               default: data64[62:61] = 2'b10;          // unsupported size
            endcase
         end
         // Avoid accidental 2-bit size encoding collisions in miss cases:
         // some mutations above could still produce a supported page size
         // that hits; recompute expected from the reference model.
         tsb_tag[idx]  = tag64;
         tsb_data[idx] = data64;

         @(negedge clk);
         req_va    = va;
         req_ctxt  = ctxt;
         req_pid   = pid;
         req_real  = real_bit;
         exp_mem_addr16 = cur_base16 + idx;
         req_valid = 1'b1;
         rsp_ready = 1'b0;

         t = 0;
         while (!req_ready && t < 100) begin @(posedge clk); t = t + 1; end
         if (!req_ready) fail("req_ready timeout");
         @(posedge clk);
         @(negedge clk);
         req_valid = 1'b0;

         t = 0;
         while (!rsp_valid && t < 200) begin @(posedge clk); t = t + 1; end
         if (!rsp_valid) fail("rsp_valid timeout");
         held_hit  = rsp_hit;
         held_tag  = rsp_tte_tag;
         held_data = rsp_tte_data;
         exp_hit   = ref_hit(tag64, data64, va, ctxt);
         exp_tag   = ref_stlb_tag(data64, va, ctxt, pid, real_bit);
         exp_data  = ref_stlb_data(data64);

         repeat (2) begin
            @(posedge clk);
            if (!rsp_valid || rsp_hit !== held_hit ||
                rsp_tte_tag !== held_tag || rsp_tte_data !== held_data)
               fail("response changed while stalled");
         end
         if (rsp_hit !== exp_hit) begin
            errors = errors + 1;
            $display("TSB WALKER FAIL: iter=%0d hit got=%b exp=%b va=%h ctxt=%h data=%h tag=%h",
                     iter, rsp_hit, exp_hit, va, ctxt, data64, tag64);
         end
         if (exp_hit && (rsp_tte_tag !== exp_tag || rsp_tte_data !== exp_data)) begin
            errors = errors + 1;
            $display("TSB WALKER FAIL: iter=%0d stlb tag/data mismatch got=%h/%h exp=%h/%h",
                     iter, rsp_tte_tag, rsp_tte_data, exp_tag, exp_data);
         end
         @(negedge clk);
         rsp_ready = 1'b1;
         @(posedge clk);
         @(negedge clk);
         rsp_ready = 1'b0;
         req_va = 48'd0;
      end
   endtask

   task do_fixed_request;
      input [47:0] va;
      input [12:0] ctxt;
      input [2:0]  pid;
      input        real_bit;
      input [2:0]  pgsz;
      input        exp_hit;
      reg [IDX_W-1:0] idx;
      reg [63:0] tag64, data64;
      reg [58:0] exp_tag;
      reg [42:0] exp_data;
      integer t;
      begin
         if (cur_pgsz !== pgsz)
            fail("fixed probe page size does not match descriptor");
         idx = ref_index(va, cur_mask, pgsz);
         // Use a page-aligned TTE tag, as software does for large pages.
         tag64 = make_soft_tag(va & ~( (pgsz == 3'b001) ? 48'hFFFF :
                                       (pgsz == 3'b011) ? 48'h3F_FFFF :
                                       (pgsz == 3'b101) ? 48'hFFF_FFFF : 48'h0),
                               ctxt);
         data64 = make_soft_data(pgsz, 40'hF0_5000_0000, 1'b1, 6'h02);
         tsb_tag[idx]  = tag64;
         tsb_data[idx] = data64;
         exp_tag = ref_stlb_tag(data64, va, ctxt, pid, real_bit);
         exp_data = ref_stlb_data(data64);
         @(negedge clk);
         req_va = va; req_ctxt = ctxt; req_pid = pid;
         req_real = real_bit;
         exp_mem_addr16 = cur_base16 + idx;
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
         if (exp_hit && (rsp_tte_tag !== exp_tag || rsp_tte_data !== exp_data))
            fail("fixed page probe STLB tag/data mismatch");
         @(negedge clk);
         rsp_ready = 1'b1;
         @(posedge clk);
         @(negedge clk);
         rsp_ready = 1'b0;
         req_va = 48'd0;
      end
   endtask

   task test_cfg_busy_ignored;
      reg [47:0] va;
      reg [12:0] ctxt;
      reg [2:0]  pid;
      reg        real_bit;
      reg [IDX_W-1:0] idx;
      reg [63:0] tag64, data64;
      integer t;
      begin
         cfg_write(TSB_BASE16, {IDX_W{1'b1}}, 3'b000);
         va = 48'h0000_4567_89AB;
         ctxt = 13'h0015;
         pid = 3'd1;
         real_bit = 1'b0;
         idx = ref_index(va, cur_mask, cur_pgsz);
         tag64 = make_soft_tag(va, ctxt);
         data64 = make_soft_data(cur_pgsz, 40'hF0_1234_0000, 1'b1, 6'h02);
         tsb_tag[idx]  = tag64;
         tsb_data[idx] = data64;
         @(negedge clk);
         req_va = va; req_ctxt = ctxt; req_pid = pid; req_real = real_bit;
         exp_mem_addr16 = cur_base16 + idx;
         req_valid = 1'b1; rsp_ready = 1'b0;
         t = 0;
         while (!req_ready && t < 100) begin @(posedge clk); t = t + 1; end
         if (!req_ready) fail("cfg-busy req_ready timeout");
         @(posedge clk);
         @(negedge clk);
         req_valid = 1'b0;
         t = 0;
         while (!mem_req && t < 50) begin @(posedge clk); t = t + 1; end
         if (!mem_req) fail("cfg-busy mem_req not asserted");
         @(negedge clk);
         cfg_base16 = cur_base16 + 36'h100;
         cfg_mask   = {IDX_W{1'b0}};
         cfg_pgsz   = 3'b101;
         cfg_we     = 1'b1;
         @(posedge clk);
         if (cfg_ready !== 1'b0)
            fail("cfg_ready asserted while walk outstanding");
         @(negedge clk);
         cfg_we = 1'b0;
         cfg_base16 = cur_base16;
         cfg_mask   = cur_mask;
         cfg_pgsz   = cur_pgsz;
         t = 0;
         while (!rsp_valid && t < 200) begin @(posedge clk); t = t + 1; end
         if (!rsp_valid) fail("cfg-busy rsp_valid timeout");
         if (rsp_hit !== 1'b1) fail("cfg-busy in-flight response missed");
         @(negedge clk);
         rsp_ready = 1'b1;
         @(posedge clk);
         @(negedge clk);
         rsp_ready = 1'b0;
         req_va = 48'd0;
         do_fixed_request(va, ctxt, pid, real_bit, 3'b000, 1'b1);
      end
   endtask

   always @(posedge clk) begin
      if (rst_l && mem_req && mem_gnt) begin
         if (mem_addr16 !== exp_mem_addr16) begin
            addr_err_seen = addr_err_seen + 1;
            $display("TSB WALKER FAIL: mem_addr16=%h expected=%h",
                     mem_addr16, exp_mem_addr16);
         end
      end
   end

   integer i;
   initial begin
      for (i = 0; i < ENTRIES; i = i + 1) begin
         tsb_tag[i] = 64'd0;
         tsb_data[i] = 64'd0;
      end
      repeat (5) @(posedge clk);
      rst_l = 1'b1;
      repeat (3) @(posedge clk);

      // Large-page fixed probes: descriptor page size controls the TSB
      // index; TTE page size controls tag compare masking.
      cfg_write(TSB_BASE16, {IDX_W{1'b1}}, 3'b001);
      do_fixed_request(48'h0000_2345_0123, 13'h0011, 3'd2, 1'b0, 3'b001, 1'b1);
      do_fixed_request(48'h0000_2345_E456, 13'h0011, 3'd2, 1'b0, 3'b001, 1'b1);
      cfg_write(TSB_BASE16, {IDX_W{1'b1}}, 3'b011);
      do_fixed_request(48'h0000_4040_0123, 13'h0022, 3'd3, 1'b0, 3'b011, 1'b1);
      do_fixed_request(48'h0000_405F_E456, 13'h0022, 3'd3, 1'b0, 3'b011, 1'b1);
      cfg_write(TSB_BASE16, {IDX_W{1'b1}}, 3'b101);
      do_fixed_request(48'h0000_8000_0123, 13'h0033, 3'd4, 1'b0, 3'b101, 1'b1);
      do_fixed_request(48'h0000_8FFF_E456, 13'h0033, 3'd4, 1'b0, 3'b101, 1'b1);

      cfg_write(TSB_BASE16, {IDX_W{1'b1}}, 3'b000);
      for (i = 0; i < 250; i = i + 1) do_request(i);
      cfg_write(TSB_BASE16, {IDX_W{1'b1}}, 3'b001);
      for (i = 250; i < 500; i = i + 1) do_request(i);
      cfg_write(TSB_BASE16, {IDX_W{1'b1}}, 3'b011);
      for (i = 500; i < 750; i = i + 1) do_request(i);
      cfg_write(TSB_BASE16, {IDX_W{1'b1}}, 3'b101);
      for (i = 750; i < 1000; i = i + 1) do_request(i);

      test_cfg_busy_ignored();

      if (addr_err_seen != 0) errors = errors + addr_err_seen;
      if (errors == 0)
         $display("TSB WALKER PASS: 1000 random T1 software-TTE probes across all descriptor page sizes match reference MMU; protocol/backpressure OK");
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
