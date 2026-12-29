// =====================================================================
// port/tb/sdpx9b_sim_model.v - reduced behavioral simulation model of
// the Gowin SDPX9B primitive in the configuration emitted for the FRF
// banked inference model (BIT_WIDTH_0/BIT_WIDTH_1 = 36, BLK_SEL = 000,
// READ_MODE = 0, CLKA/CLKB = rclk).
//
// The oss-cad-suite Gowin cell libraries provide only a blackbox port
// declaration for SDPX9B, so post-synthesis FRF netlist tests need this
// model.  It implements the primitive port packing used by Yosys
// brams_map_gw5a.v for 36-bit width: address in AD[11:5] (128 words),
// four 9-bit write lanes controlled by AD[3:0]/CEA, and a synchronous
// read port clocked by CLKB (read-before-write on same-edge collision,
// matching the simple dual-port ordering; FRF control logic suppresses
// legal read+write collisions before they reach the primitive).  It is
// a simulation abstraction, not a vendor-timing or silicon-signoff model.
// =====================================================================
module SDPX9B(CLKA, CEA, CLKB, CEB, OCE, RESET, ADA, ADB, BLKSELA, BLKSELB, DI, DO);
   parameter READ_MODE = 1'b0;
   parameter BIT_WIDTH_0 = 36;
   parameter BIT_WIDTH_1 = 36;
   parameter BLK_SEL_0 = 3'b000;
   parameter BLK_SEL_1 = 3'b000;
   parameter RESET_MODE = "SYNC";
   parameter INIT_RAM_00 = 288'h0;
   parameter INIT_RAM_01 = 288'h0;
   parameter INIT_RAM_02 = 288'h0;
   parameter INIT_RAM_03 = 288'h0;
   parameter INIT_RAM_04 = 288'h0;
   parameter INIT_RAM_05 = 288'h0;
   parameter INIT_RAM_06 = 288'h0;
   parameter INIT_RAM_07 = 288'h0;
   parameter INIT_RAM_08 = 288'h0;
   parameter INIT_RAM_09 = 288'h0;
   parameter INIT_RAM_0A = 288'h0;
   parameter INIT_RAM_0B = 288'h0;
   parameter INIT_RAM_0C = 288'h0;
   parameter INIT_RAM_0D = 288'h0;
   parameter INIT_RAM_0E = 288'h0;
   parameter INIT_RAM_0F = 288'h0;
   parameter INIT_RAM_10 = 288'h0;
   parameter INIT_RAM_11 = 288'h0;
   parameter INIT_RAM_12 = 288'h0;
   parameter INIT_RAM_13 = 288'h0;
   parameter INIT_RAM_14 = 288'h0;
   parameter INIT_RAM_15 = 288'h0;
   parameter INIT_RAM_16 = 288'h0;
   parameter INIT_RAM_17 = 288'h0;
   parameter INIT_RAM_18 = 288'h0;
   parameter INIT_RAM_19 = 288'h0;
   parameter INIT_RAM_1A = 288'h0;
   parameter INIT_RAM_1B = 288'h0;
   parameter INIT_RAM_1C = 288'h0;
   parameter INIT_RAM_1D = 288'h0;
   parameter INIT_RAM_1E = 288'h0;
   parameter INIT_RAM_1F = 288'h0;
   parameter INIT_RAM_20 = 288'h0;
   parameter INIT_RAM_21 = 288'h0;
   parameter INIT_RAM_22 = 288'h0;
   parameter INIT_RAM_23 = 288'h0;
   parameter INIT_RAM_24 = 288'h0;
   parameter INIT_RAM_25 = 288'h0;
   parameter INIT_RAM_26 = 288'h0;
   parameter INIT_RAM_27 = 288'h0;
   parameter INIT_RAM_28 = 288'h0;
   parameter INIT_RAM_29 = 288'h0;
   parameter INIT_RAM_2A = 288'h0;
   parameter INIT_RAM_2B = 288'h0;
   parameter INIT_RAM_2C = 288'h0;
   parameter INIT_RAM_2D = 288'h0;
   parameter INIT_RAM_2E = 288'h0;
   parameter INIT_RAM_2F = 288'h0;
   parameter INIT_RAM_30 = 288'h0;
   parameter INIT_RAM_31 = 288'h0;
   parameter INIT_RAM_32 = 288'h0;
   parameter INIT_RAM_33 = 288'h0;
   parameter INIT_RAM_34 = 288'h0;
   parameter INIT_RAM_35 = 288'h0;
   parameter INIT_RAM_36 = 288'h0;
   parameter INIT_RAM_37 = 288'h0;
   parameter INIT_RAM_38 = 288'h0;
   parameter INIT_RAM_39 = 288'h0;
   parameter INIT_RAM_3A = 288'h0;
   parameter INIT_RAM_3B = 288'h0;
   parameter INIT_RAM_3C = 288'h0;
   parameter INIT_RAM_3D = 288'h0;
   parameter INIT_RAM_3E = 288'h0;
   parameter INIT_RAM_3F = 288'h0;

   input CLKA, CEA, CLKB, CEB, OCE, RESET;
   input [13:0] ADA, ADB;
   input [2:0] BLKSELA, BLKSELB;
   input [35:0] DI;
   output [35:0] DO;

   reg [35:0] mem [0:127];
   reg [35:0] q;
   integer i;
   initial begin
      for (i = 0; i < 128; i = i + 1)
         mem[i] = 36'b0;
      q = 36'b0;
   end

   wire [6:0] waddr = ADA[11:5];
   wire [6:0] raddr = ADB[11:5];

   always @(posedge CLKA) begin
      if (CEA && !RESET) begin
         if (ADA[0]) mem[waddr][8:0]   <= DI[8:0];
         if (ADA[1]) mem[waddr][17:9]  <= DI[17:9];
         if (ADA[2]) mem[waddr][26:18] <= DI[26:18];
         if (ADA[3]) mem[waddr][35:27] <= DI[35:27];
      end
   end

   always @(posedge CLKB) begin
      if (RESET)
         q <= 36'b0;
      else if (CEB && OCE)
         q <= mem[raddr];
   end

   assign DO = q;
endmodule
