// =====================================================================
// port/tb/tb_vis2_unit.v - unit vectors for the standalone VIS 2.0
// integer helper subset (t1_vis2_int.v, lane G0).
// =====================================================================
`timescale 1ns/1ps

module tb_vis2_unit;

   reg  [8:0]  opf;
   reg  [63:0] rs1, rs2;
   reg  [31:0] gsr_mask;
   wire [63:0] result;
   wire        gsr_mask_we;
   wire [31:0] gsr_mask_next;
   wire        cc_update, cc_n, cc_z, cc_v, cc_c;
   wire        supported;
   wire        dec_legal, dec_edge, dec_array, dec_bmask, dec_bshuffle;
   wire        dec_int, dec_fp, dec_wgsr, dec_rgsr, dec_cc;
   wire        dec_no_cc, dec_little;
   wire [1:0]  dec_edge_size, dec_array_scale;
   integer     errors = 0;
   integer     checks = 0;
   integer     op, legal_count;
   reg         exp_edge, exp_array, exp_bmask, exp_bshuf, exp_legal;

   t1_vis2_int dut (
      .opf(opf), .rs1(rs1), .rs2(rs2), .gsr_mask(gsr_mask),
      .result(result), .gsr_mask_we(gsr_mask_we),
      .gsr_mask_next(gsr_mask_next), .cc_update(cc_update),
      .cc_n(cc_n), .cc_z(cc_z), .cc_v(cc_v), .cc_c(cc_c),
      .supported(supported)
   );

   t1_vis2_decode u_dec (
      .opf(opf), .legal(dec_legal), .is_edge(dec_edge),
      .is_array(dec_array), .is_bmask(dec_bmask),
      .is_bshuffle(dec_bshuffle), .uses_int_regs(dec_int),
      .uses_fp_regs(dec_fp), .writes_gsr_mask(dec_wgsr),
      .reads_gsr_mask(dec_rgsr), .updates_cc(dec_cc),
      .edge_no_cc(dec_no_cc), .edge_little(dec_little),
      .edge_size(dec_edge_size), .array_scale(dec_array_scale)
   );

   task chk;
      input [8*100-1:0] name;
      input [63:0] got;
      input [63:0] exp;
      begin
         checks = checks + 1;
         if (got !== exp) begin
            $display("VIS2 FAIL %0s: got=%h exp=%h (opf=%h rs1=%h rs2=%h)",
                     name, got, exp, opf, rs1, rs2);
            errors = errors + 1;
         end
      end
   endtask

   task check_flag;
      input [8*60-1:0] name;
      input got;
      input exp;
      begin
         checks = checks + 1;
         if (got !== exp) begin
            $display("VIS2 FAIL %0s: got=%b exp=%b (opf=%h)",
                     name, got, exp, opf);
            errors = errors + 1;
         end
      end
   endtask

   task edge_case;
      input [8:0]  op;
      input [63:0] a, b;
      input [63:0] exp_same;
      input        exp_cc;
      begin
         opf = op; rs1 = a; rs2 = b; gsr_mask = 32'd0; #1;
         check_flag("edge supported", supported, 1'b1);
         chk("edge same-block", result, exp_same);
         check_flag("edge cc_update", cc_update, exp_cc);
      end
   endtask

   initial begin
      opf = 9'd0; rs1 = 64'd0; rs2 = 64'd0; gsr_mask = 32'd0; #1;

      // All 12 edge variants, same 8-byte block (0x1003 vs 0x1005).
      edge_case(9'h000, 64'h1003, 64'h1005, 64'h1c, 1'b1);
      edge_case(9'h001, 64'h1003, 64'h1005, 64'h1c, 1'b0);
      edge_case(9'h002, 64'h1003, 64'h1005, 64'h38, 1'b1);
      edge_case(9'h003, 64'h1003, 64'h1005, 64'h38, 1'b0);
      edge_case(9'h004, 64'h1003, 64'h1005, 64'h6, 1'b1);
      edge_case(9'h005, 64'h1003, 64'h1005, 64'h6, 1'b0);
      edge_case(9'h006, 64'h1003, 64'h1005, 64'h6, 1'b1);
      edge_case(9'h007, 64'h1003, 64'h1005, 64'h6, 1'b0);
      edge_case(9'h008, 64'h1003, 64'h1005, 64'h3, 1'b1);
      edge_case(9'h009, 64'h1003, 64'h1005, 64'h3, 1'b0);
      edge_case(9'h00a, 64'h1003, 64'h1005, 64'h3, 1'b1);
      edge_case(9'h00b, 64'h1003, 64'h1005, 64'h3, 1'b0);

      // Different 8-byte blocks -> left-mask only.
      edge_case(9'h000, 64'h1003, 64'h2005, 64'h1f, 1'b1);
      edge_case(9'h002, 64'h1003, 64'h2005, 64'hf8, 1'b1);
      edge_case(9'h004, 64'h1003, 64'h2005, 64'h7, 1'b1);
      edge_case(9'h006, 64'h1003, 64'h2005, 64'he, 1'b1);

      // EDGE8 CC = subcc(0x1003 - 0x1005): N=1 Z=0 V=0 C=1.
      opf = 9'h000; rs1 = 64'h1003; rs2 = 64'h1005; #1;
      check_flag("edge cc_n", cc_n, 1'b1);
      check_flag("edge cc_z", cc_z, 1'b0);
      check_flag("edge cc_v", cc_v, 1'b0);
      check_flag("edge cc_c", cc_c, 1'b1);

      // ARRAY8/16/32 with rs2 bit-count clamp (0,1,3,5,6,63).
      opf = 9'h010; rs1 = 64'h0123456789abcdef;
      rs2 = 64'd0; #1; chk("array8 bits=0", result, 64'h39cd);
      rs2 = 64'd1; #1; chk("array8 bits=1", result, 64'h239cd);
      rs2 = 64'd3; #1; chk("array8 bits=3", result, 64'h2a39cd);
      rs2 = 64'd5; #1; chk("array8 bits=5", result, 64'h2aa39cd);
      rs2 = 64'd6; #1; chk("array8 bits>5 clamp", result, 64'h2aa39cd);
      opf = 9'h012; rs2 = 64'd5; #1;
      chk("array16 bits=5", result, 64'h554739a);
      opf = 9'h014; rs2 = 64'd5; #1;
      chk("array32 bits=5", result, 64'haa8e734);

      // BMASK: rd = rs1+rs2 and GSR.MASK = rd[31:0].
      opf = 9'h019; rs1 = 64'h1122334455667788;
      rs2 = 64'h0f0f0f0f0f0f0f0f; #1;
      chk("bmask sum", result, 64'h2031425364758697);
      check_flag("bmask gsr_we", gsr_mask_we, 1'b1);
      chk("bmask gsr_next", {32'd0, gsr_mask_next}, 64'h64758697);

      // BSHUFFLE byte routing from GSR.MASK nibbles.
      opf = 9'h04c; rs1 = 64'h0011223344556677;
      rs2 = 64'h8899aabbccddeeff; gsr_mask = 32'h76543210; #1;
      chk("bshuffle asc", result, 64'h0011223344556677);
      gsr_mask = 32'hfedcba98; #1;
      chk("bshuffle desc", result, 64'h8899aabbccddeeff);

      // Unsupported OPF is flagged and produces no writes.
      opf = 9'h1ff; rs1 = 64'h1; rs2 = 64'h2; gsr_mask = 32'h3; #1;
      check_flag("unsupported decode", supported, 1'b0);
      chk("unsupported result zero", result, 64'd0);
      check_flag("unsupported gsr_we", gsr_mask_we, 1'b0);

      // G1a decode classification: exhaustive 0..511 OPF sweep.  Decode
      // legality must match t1_vis2_int supported and every effect/class
      // flag must match the VIS 2.0 subset table.
      legal_count = 0;
      for (op = 0; op < 512; op = op + 1) begin
         opf = op[8:0]; rs1 = 64'd0; rs2 = 64'd0; gsr_mask = 32'd0; #1;
         exp_edge   = (op >= 0) && (op <= 9'h00b);
         exp_array  = (op == 9'h010) || (op == 9'h012) || (op == 9'h014);
         exp_bmask  = (op == 9'h019);
         exp_bshuf  = (op == 9'h04c);
         exp_legal  = exp_edge || exp_array || exp_bmask || exp_bshuf;
         checks = checks + 1;
         if (dec_legal !== exp_legal || supported !== exp_legal) begin
            $display("VIS2 DECODE FAIL opf=%h legal=%b supported=%b exp=%b",
                     opf, dec_legal, supported, exp_legal);
            errors = errors + 1;
         end
         if (exp_legal) legal_count = legal_count + 1;
         if (dec_edge !== exp_edge || dec_array !== exp_array ||
             dec_bmask !== exp_bmask || dec_bshuffle !== exp_bshuf) begin
            $display("VIS2 DECODE CLASS FAIL opf=%h", opf);
            errors = errors + 1;
         end
         if (exp_edge) begin
            if (dec_int !== 1'b1 || dec_fp !== 1'b0 ||
                dec_wgsr !== 1'b0 || dec_rgsr !== 1'b0 ||
                dec_no_cc !== opf[0] || dec_little !== opf[1] ||
                dec_cc !== ~opf[0] ||
                dec_edge_size !== opf[3:2]) begin
               $display("VIS2 DECODE EDGE FLAG FAIL opf=%h", opf);
               errors = errors + 1;
            end
         end else if (exp_array) begin
            if (dec_int !== 1'b1 || dec_fp !== 1'b0 ||
                dec_wgsr !== 1'b0 || dec_rgsr !== 1'b0 ||
                dec_cc !== 1'b0 ||
                dec_array_scale !== ((op == 9'h010) ? 2'd0 :
                                     (op == 9'h012) ? 2'd1 : 2'd2)) begin
               $display("VIS2 DECODE ARRAY FLAG FAIL opf=%h", opf);
               errors = errors + 1;
            end
         end else if (exp_bmask) begin
            if (dec_int !== 1'b1 || dec_fp !== 1'b0 ||
                dec_wgsr !== 1'b1 || dec_rgsr !== 1'b0 ||
                dec_cc !== 1'b0) begin
               $display("VIS2 DECODE BMASK FLAG FAIL opf=%h", opf);
               errors = errors + 1;
            end
         end else if (exp_bshuf) begin
            if (dec_int !== 1'b0 || dec_fp !== 1'b1 ||
                dec_wgsr !== 1'b0 || dec_rgsr !== 1'b1 ||
                dec_cc !== 1'b0) begin
               $display("VIS2 DECODE BSHUFFLE FLAG FAIL opf=%h", opf);
               errors = errors + 1;
            end
         end else if (dec_int !== 1'b0 || dec_fp !== 1'b0 ||
                      dec_wgsr !== 1'b0 || dec_rgsr !== 1'b0 ||
                      dec_cc !== 1'b0) begin
            $display("VIS2 DECODE ILLEGAL FLAG FAIL opf=%h", opf);
            errors = errors + 1;
         end
      end
      if (legal_count != 17) begin
         $display("VIS2 DECODE FAIL: legal opf count=%0d exp=17", legal_count);
         errors = errors + 1;
      end

      if (errors == 0)
         $display("VIS2-UNIT PASS: %0d checks (edge8/16/32 all variants, array8/16/32, bmask, bshuffle, 512-OPF decode table)", checks);
      else
         $display("VIS2-UNIT FAIL: %0d errors (%0d checks)", errors, checks);
      $finish;
   end
endmodule
