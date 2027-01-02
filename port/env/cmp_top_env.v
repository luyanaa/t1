`include "iop.h"

// 6.1 config-portable XMR scopes: the LSU generate-block names depend on
// the thread configuration (SPARC_SMT==1 picks g_b2/g_b4/g_qctl_smt1, the
// multi-thread datapath picks g_b2_n/g_b4_n/g_qctl_smtn).  Every bench
// tap into the LSU uses these macros so the env compiles for the full
// support matrix instead of only the SMT4 layout.
`ifdef SPARC_1THREAD
  `define LSUX_B2   g_b2
  `define LSUX_B4   g_b4
  `define LSUX_QCTL g_qctl_smt1
`else
  `define LSUX_B2   g_b2_n
  `define LSUX_B4   g_b4_n
  `define LSUX_QCTL g_qctl_smtn
`endif

// =====================================================================
// port/env/cmp_top_env.v - unified full-chip integration testbench.
//
// Combines every legacy verif/env/cmp/cmp_top.v lane into one
// open-source bench:
//   - full chip `OpenSPARCT1 iop`           (port/env/cmp_top_port.v)
//   - DDR env  `cmp_dram` (4 channels)      (port/env/dram/)
//   - JBus slave agents `jp_sjm j_sjm_4/5`  (verif/env/iss/pli/sjm/rtl/sjm.v)
//     + the 22 $sjm_* VPI tasks             (port/pli/sjm/sjm.vpi)
//   - $init_jbus_model VPI shim             (port/pli/init_jbus_model_vpi.c)
//   - $dispmon no-op shim                   (port/pli/dispmon.vpi)
//
// Structure mirrors cmp_top_port.v (proven Phase-1 fallback, kept
// untouched) extended with the legacy JBus plumbing from
// verif/env/cmp/cmp_top.v:1060-1360.
//
// LOAD-BEARING NAMES: top module `cmp_top`, chip instance `iop` (RTL's
// CTU_PATH = cmp_top.iop.ctu XMR).  SJM hierarchical calls use
// cmp_top.j_sjm_4 / cmp_top.j_sjm_5 exactly like the legacy bench.
//
// OUT OF SCOPE here: the full `monitor` / `pc_cmp` lane is ported
// separately; do NOT instantiate monitor in this file.  Hook point
// reserved below (diags_done/status wires).
// =====================================================================

`timescale 1ps/1ps

module cmp_top;

  //---------------------------------------------------------------
  // JBus / core clocks (legacy: cmp_clk drives j_clk; here free-run)
  //---------------------------------------------------------------
  reg j_clk_r = 1'b0;
  wire j_clk = j_clk_r;
  wire jbus_j_clk = j_clk;          // legacy cmp_top.v:374
  wire [1:0] J_CLK;
  assign J_CLK[0] = j_clk;          // legacy cmp_top.v:1101-1102
  assign J_CLK[1] = ~j_clk;
  always #500 j_clk_r = ~j_clk_r;   // ~1 GHz JBus clock

  // Workaround: drive the three IOP gclks straight from the TB clock, bypassing
  // the CTU/PLL clock spine (which dead-locks in this env).  +tb_gclk only.
  initial begin
    if ($test$plusargs("tb_gclk")) begin
      force cmp_top.iop.cmp_gclk  = j_clk_r;
      force cmp_top.iop.jbus_gclk = j_clk_r;
      force cmp_top.iop.dram_gclk = j_clk_r;
      $display("[cmp_top_env] +tb_gclk: cmp/jbus/dram gclk forced from TB clock");
    end
  end

  //---------------------------------------------------------------
  // Static / reset inputs
  //---------------------------------------------------------------
  reg PWRON_RST_L = 1'b0;       // power-on reset, active low
  reg J_RST_L     = 1'b0;       // jbus reset, active low
  reg TEST_MODE   = 1'b0;
  reg PLL_CHAR_IN = 1'b0;
  reg TCK   = 1'b0;
  reg TCK2  = 1'b0;
  reg TRST_L = 1'b0;
  reg TDI   = 1'b0;
  reg TMS   = 1'b0;
  reg TEMP_TRIG    = 1'b0;
  reg CLK_STRETCH  = 1'b0;
  reg DO_BIST      = 1'b0;
  reg EXT_INT_L    = 1'b1;
  reg BURNIN       = 1'b0;
  reg PMI          = 1'b0;
  reg PGRM_EN      = 1'b0;
  reg VREG_SELBG_L = 1'b0;
  reg TRIGIN       = 1'b0;
  reg HSTL_VREF    = 1'b0;
  reg DTL_L_VREF   = 1'b0;
  reg DTL_R_VREF   = 1'b0;
  reg JBUS_P_REF_RES = 1'b0;
  reg JBUS_N_REF_RES = 1'b0;
  reg DRAM01_P_REF_RES = 1'b0;
  reg DRAM01_N_REF_RES = 1'b0;
  reg DRAM23_P_REF_RES = 1'b0;
  reg DRAM23_N_REF_RES = 1'b0;
  reg DBG_VREF     = 1'b0;

  // J_PACK4/J_PACK5 are inout pads in the legacy bench (weak-pulled),
  // not bench regs - see cmp_top.v:1079-1080.
  wire [2:0] J_PACK4;
  wire [2:0] J_PACK5;

  // J_PAR is an inout pad driven by the parity generator (cmp_top.v:1253).
  wire J_PAR;

  // JBus aliases into the legacy signal names used by jp_sjm/jbus logic.
  wire j_rst_l = J_RST_L;           // jp_sjm drives 1'bz on this net
  wire pwrok   = PWRON_RST_L;       // legacy: cmp_clk output

  //---------------------------------------------------------------
  // JBus proper (cmp_top.v:1060-1140)
  //---------------------------------------------------------------
  wire [127:0] J_AD;
  wire [3:0]   J_ADP;
  wire [7:0]   J_ADTYPE;
  wire [2:0]   J_PACK0;
  wire [2:0]   J_PACK1;
  wire [2:0]   j_pack2;
  wire [2:0]   j_pack3;
  wire [2:0]   j_pack6;
  wire [5:0]   j_req_out_l_0;
  wire [5:0]   j_req_out_l_1;
  wire [5:0]   j_req_out_l_2;
  wire [5:0]   j_req_out_l_3;
  wire [5:0]   j_req_out_l_4;
  wire [5:0]   j_req_out_l_5;
  wire [5:0]   j_req_out_l_6;
  wire [5:0]   j_req_in_l_0;
  wire [5:0]   j_req_in_l_1;
  wire [5:0]   j_req_in_l_2;
  wire [5:0]   j_req_in_l_3;
  wire [5:0]   j_req_in_l_4;
  wire [5:0]   j_req_in_l_5;
  wire [5:0]   j_req_in_l_6;
  wire         J_REQ4_IN_L;
  wire         J_REQ5_IN_L;
  wire         J_REQ0_OUT_L;
  wire         J_REQ1_OUT_L;
  wire         J_ERR;
  wire         j_change_l;

  // weak pull-ups so the bus idles at high-Z=1 when nobody drives it
  assign (weak0,weak1) J_AD       = 128'hffffffffffffffffffffffffffffffff;
  assign (weak0,weak1) J_ADP      = 4'b1111;
  assign (weak0,weak1) J_ADTYPE   = 8'b11111111;
  assign (weak0,weak1) J_PACK0    = 3'b111;
  assign (weak0,weak1) J_PACK1    = 3'b111;
  assign (weak0,weak1) j_pack2    = 3'b111;
  assign (weak0,weak1) j_pack3    = 3'b111;
  assign (weak0,weak1) J_PACK4    = 3'b111;
  assign (weak0,weak1) J_PACK5    = 3'b111;
  assign (weak0,weak1) j_pack6    = 3'b111;
  assign (weak0,weak1) j_req_out_l_0 = 6'b111111;
  assign (weak0,weak1) j_req_out_l_1 = 6'b111111;
  assign (weak0,weak1) j_req_out_l_2 = 6'b111111;
  assign (weak0,weak1) j_req_out_l_3 = 6'b111111;
  assign (weak0,weak1) j_req_out_l_4 = 6'b111111;
  assign (weak0,weak1) j_req_out_l_5 = 6'b111111;
  assign (weak0,weak1) j_req_out_l_6 = 6'b111111;
  assign (weak0,weak1) j_req_in_l_0  = 6'b111111;
  assign (weak0,weak1) j_req_in_l_1  = 6'b111111;
  assign (weak0,weak1) j_req_in_l_2  = 6'b111111;
  assign (weak0,weak1) j_req_in_l_3  = 6'b111111;
  assign (weak0,weak1) j_req_in_l_4  = 6'b111111;
  assign (weak0,weak1) j_req_in_l_5  = 6'b111111;
  assign (weak0,weak1) j_req_in_l_6  = 6'b111111;
  assign (weak0,weak1) j_change_l    = 1'b1;

  // bw pins (cmp_top.v:1123-1129)
  assign j_req_out_l_0 = {3{J_REQ1_OUT_L, J_REQ0_OUT_L}};
  assign J_REQ4_IN_L   = j_req_in_l_0[3];
  assign J_REQ5_IN_L   = j_req_in_l_0[4];

  // bw cross-connections
  assign j_req_in_l_0[3] = j_req_out_l_4[0];
  assign j_req_in_l_0[4] = j_req_out_l_5[0];

  // sjm 4 cross-connections (cmp_top.v:1132-1134)
  assign j_req_in_l_4[0] = j_req_out_l_5[0];
  assign j_req_in_l_4[2] = j_req_out_l_0[0];
  assign j_req_in_l_4[3] = j_req_out_l_1[0];

  // sjm 5 cross-connections (cmp_top.v:1137-1139)
  assign j_req_in_l_5[1] = j_req_out_l_0[1];
  assign j_req_in_l_5[2] = j_req_out_l_1[0];
  assign j_req_in_l_5[5] = j_req_out_l_4[0];

  //---------------------------------------------------------------
  // SJM control (cmp_top.v:1171-1200)
  //---------------------------------------------------------------
  reg  [1:0] sjm_4_status;
  reg  [1:0] sjm_5_status;
  reg        trigger_sjm_4;
  reg        trigger_sjm_5;
  reg        reset_handler_done;
  integer    sjm_init_status;
  reg        jbus_j_por_l_reg;
  wire       jbus_j_por_l = jbus_j_por_l_reg;

  // Power-on reset pulse for the SJM models: high at t0, low for 15
  // jbus_j_clk cycles, then deasserted (cmp_top.v:1145-1151).  The
  // initial 1->0 edge triggers $sjm_assert_por inside jp_sjm (sjm.v:276).
  initial begin
    jbus_j_por_l_reg = 1'b1;
    #1;
    jbus_j_por_l_reg = 1'b0;
    repeat (15) @(posedge jbus_j_clk);
    jbus_j_por_l_reg = 1'b1;
    $display("[cmp_top_env] jbus_j_por_l deasserted at %0t", $time);
  end

  initial begin
    trigger_sjm_4     = 1'b0;
    trigger_sjm_5     = 1'b0;
    reset_handler_done = 1'b0;
    sjm_init_status = 0;
    $sjm_init;
    $display("[cmp_top_env] $sjm_init done");
    // Legacy cmp_clk asserted pwrok right after pwron_rst_l; report pwr
    // to the SJM models explicitly (sjm.v detects posedge pwr_ok in the
    // commented legacy hook; we call the task directly).
    @(posedge pwrok);
    #1;
    $sjm_assert_pwr(4);
    $sjm_assert_pwr(5);
    $display("[cmp_top_env] $sjm_assert_pwr issued for sjm 4/5");
  end

  reg grst_prev = 1'bx;
  always @(posedge j_clk) begin
    if (grst_prev !== iop.jbus_grst_l) begin
      $display("[cmp_top_env] t=%0t jbus_grst_l %b -> %b", $time, grst_prev, iop.jbus_grst_l);
      grst_prev = iop.jbus_grst_l;
    end
    // Port note: iverilog does not reliably deliver @ events on nets read
    // through downward XMR, so poll on j_clk instead of @(posedge grst).
    while (iop.jbus_grst_l !== 1'b0) @(posedge j_clk);
    // wait for jbus_grst_l deassertion (polled)
    while (iop.jbus_grst_l !== 1'b1) @(posedge j_clk);
    repeat (8) @(posedge j_clk);
    if (!trigger_sjm_4) begin
      trigger_sjm_4      = 1'b1;
      trigger_sjm_5      = 1'b1;
      reset_handler_done = 1'b1;
      $display("[cmp_top_env] trigger_sjm_4/5 set at %0t", $time);
    end
  end

  // OPEN-SOURCE BRING-UP BLOCKER / fallback: the CTU/efc boot chain that
  // deasserts jbus_grst_l (ctu_clsp_jbusgif.u_jbus_grst_l, gated by the
  // efuse-readout sequencing) is not exercised in this bring-up env yet,
  // so the legacy trigger above never fires.  Until that chain is fixed,
  // +sjm_trigger_force=<time_ps> forces the SJM trigger at an absolute
  // time (e.g. +sjm_trigger_force=1200000 = 1.2us, after the 400ns reset).
  reg [63:0] sjm_force_t;
  initial begin
    if ($value$plusargs("sjm_trigger_force=%d", sjm_force_t)) begin
      #(sjm_force_t);
      if (!trigger_sjm_4) begin
        trigger_sjm_4      = 1'b1;
        trigger_sjm_5      = 1'b1;
        reset_handler_done = 1'b1;
        $display("[cmp_top_env] trigger_sjm_4/5 FORCED at %0t (grst fallback)", $time);
      end
    end
  end

  always @(posedge j_clk) begin
    cmp_top.j_sjm_4.sjm_status(sjm_4_status);
  end

  always @(posedge j_clk) begin
    cmp_top.j_sjm_5.sjm_status(sjm_5_status);
  end

  always @(posedge trigger_sjm_4) begin
    $display("[cmp_top_env] Starting sjm_4 master devices");
    cmp_top.j_sjm_4.sjm_start_executing;
  end

  always @(posedge trigger_sjm_5) begin
    $display("[cmp_top_env] Starting sjm_5 master devices");
    cmp_top.j_sjm_5.sjm_start_executing;
  end

  //---------------------------------------------------------------
  // JBus parity generation (cmp_top.v:1330-1359)
  //---------------------------------------------------------------
  reg [2:0] j_pack0_d, j_pack1_d, j_pack2_d, j_pack3_d;
  reg [2:0] j_pack4_d, j_pack5_d, j_pack6_d;
  reg       j_par_d1, j_par_d2;

  always @(posedge jbus_j_clk) begin
    j_pack0_d <= J_PACK0;
    j_pack1_d <= J_PACK1;
    j_pack2_d <= j_pack2;
    j_pack3_d <= j_pack3;
    j_pack4_d <= J_PACK4;
    j_pack5_d <= J_PACK5;
    j_pack6_d <= j_pack6;

    j_par_d1  <= ~((j_req_out_l_0[0]) ^
                   (j_req_out_l_1[0]) ^
                   (j_req_out_l_2[0]) ^
                   (j_req_out_l_3[0]) ^
                   (j_req_out_l_4[0]) ^
                   (j_req_out_l_5[0]) ^
                   (j_req_out_l_6[0]) ^
                   (^j_pack0_d) ^ (^j_pack1_d) ^ (^j_pack2_d) ^
                   (^j_pack3_d) ^ (^j_pack4_d) ^ (^j_pack5_d) ^
                   (^j_pack6_d));
    j_par_d2  <= j_par_d1;
  end

  assign J_PAR = j_par_d2;

  //---------------------------------------------------------------
  // monitor / pc_cmp (de-SAS'd port): good/bad-trap scorer.
  // monitor_min.v is a self-contained de-SAS port of verif/env/cmp/monitor.v;
  // it watches iop.sparcN TLU trap outputs + IFU thread-FSM state via XMR.
  // Ports match legacy cmp_top.v:683 (clk=cmp_rclk, cmp_gclk, rst_l=cmp_grst_l).
  //---------------------------------------------------------------
  wire cmp_rclk  = iop.ccx.rclk;       // ccx read clock  (cmp_top.v:288,323)
  wire cmp_gclk  = iop.cmp_gclk;       // cmp global clock (cmp_top.v:289)
  wire cmp_grst_l = iop.cmp_grst_out_l;// cmp reset, active-low (cmp_top.v:296)

  monitor   monitor(
		    // Inputs
		    .clk		(cmp_rclk),
		    .cmp_gclk		(cmp_gclk),
		    .rst_l		(cmp_grst_l));

  wire        diags_done = 1'b0;      // monitor_min hook point
  wire [1:0]  status     = {sjm_5_status, sjm_4_status};

  //---------------------------------------------------------------
  // DDR pad <-> behavioral DRAM channel model (cmp_dram)
  //---------------------------------------------------------------
  wire        DRAM0_RAS_L, DRAM0_CAS_L, DRAM0_WE_L, DRAM0_CKE;
  wire [3:0]  DRAM0_CS_L, DRAM0_CK_P, DRAM0_CK_N;
  wire [14:0] DRAM0_ADDR;
  wire [2:0]  DRAM0_BA;
  wire [127:0] DRAM0_DQ;
  wire [15:0]  DRAM0_CB;
  wire [35:0]  DRAM0_DQS;

  wire        DRAM1_RAS_L, DRAM1_CAS_L, DRAM1_WE_L, DRAM1_CKE;
  wire [3:0]  DRAM1_CS_L, DRAM1_CK_P, DRAM1_CK_N;
  wire [14:0] DRAM1_ADDR;
  wire [2:0]  DRAM1_BA;
  wire [127:0] DRAM1_DQ;
  wire [15:0]  DRAM1_CB;
  wire [35:0]  DRAM1_DQS;

  wire        DRAM2_RAS_L, DRAM2_CAS_L, DRAM2_WE_L, DRAM2_CKE;
  wire [3:0]  DRAM2_CS_L, DRAM2_CK_P, DRAM2_CK_N;
  wire [14:0] DRAM2_ADDR;
  wire [2:0]  DRAM2_BA;
  wire [127:0] DRAM2_DQ;
  wire [15:0]  DRAM2_CB;
  wire [35:0]  DRAM2_DQS;

  wire        DRAM3_RAS_L, DRAM3_CAS_L, DRAM3_WE_L, DRAM3_CKE;
  wire [3:0]  DRAM3_CS_L, DRAM3_CK_P, DRAM3_CK_N;
  wire [14:0] DRAM3_ADDR;
  wire [2:0]  DRAM3_BA;
  wire [127:0] DRAM3_DQ;
  wire [15:0]  DRAM3_CB;
  wire [35:0]  DRAM3_DQS;

  wire DRAM02_SDA = 1'b1;
  wire DRAM13_SDA = 1'b1;
  wire DRAM02_SCL = 1'b0;
  wire DRAM13_SCL = 1'b0;

  wire        XXWP = 1'b0;
  wire [2:0]  XXSA = 3'b000;
  wire        DRAM_FAIL_OVER = 1'b0;
  wire [5:0]  DRAM_FAIL_PART = 6'b0;

  wire cmp_grst  = ~iop.cmp_grst_out_l;
  wire dram_gclk = iop.dram_gclk;

  //---------------------------------------------------------------
  // The chip.  Instance name `iop` is REQUIRED (CTU_PATH XMR).
  //---------------------------------------------------------------
  OpenSPARCT1 iop(
    // JBus / core clocks + resets
    .J_CLK            (J_CLK),
    .PWRON_RST_L      (PWRON_RST_L),
    .J_RST_L          (J_RST_L),
    // static / reference inputs
    .TEST_MODE        (TEST_MODE),
    .PLL_CHAR_IN      (PLL_CHAR_IN),
    .TCK              (TCK),
    .TCK2             (TCK2),
    .TRST_L           (TRST_L),
    .TDI              (TDI),
    .TMS              (TMS),
    .TEMP_TRIG        (TEMP_TRIG),
    .CLK_STRETCH      (CLK_STRETCH),
    .DO_BIST          (DO_BIST),
    .EXT_INT_L        (EXT_INT_L),
`ifdef RTL_IOBDG
    .SSI_MOSI         (ssi_mosi_w),
    .SSI_SCK          (ssi_sck_w),
    .SSI_MISO         (ssi_miso_w),
`endif
    .BURNIN           (BURNIN),
    .PMI              (PMI),
    .PGRM_EN          (PGRM_EN),
    .VREG_SELBG_L     (VREG_SELBG_L),
    .TRIGIN           (TRIGIN),
    .HSTL_VREF        (HSTL_VREF),
    .DTL_L_VREF       (DTL_L_VREF),
    .DTL_R_VREF       (DTL_R_VREF),
    .JBUS_P_REF_RES   (JBUS_P_REF_RES),
    .JBUS_N_REF_RES   (JBUS_N_REF_RES),
    .DRAM01_P_REF_RES (DRAM01_P_REF_RES),
    .DRAM01_N_REF_RES (DRAM01_N_REF_RES),
    .DRAM23_P_REF_RES (DRAM23_P_REF_RES),
    .DRAM23_N_REF_RES (DRAM23_N_REF_RES),
    .DBG_VREF         (DBG_VREF),
    // JBus slave side (cross-connected, see above)
    .J_REQ4_IN_L      (J_REQ4_IN_L),
    .J_REQ5_IN_L      (J_REQ5_IN_L),
    // JBus master pads / request outputs
    .J_AD             (J_AD),
    .J_ADP            (J_ADP),
    .J_ADTYPE         (J_ADTYPE),
    .J_PAR            (J_PAR),
    .J_PACK0          (J_PACK0),
    .J_PACK1          (J_PACK1),
    .J_PACK4          (J_PACK4),
    .J_PACK5          (J_PACK5),
    .J_REQ0_OUT_L     (J_REQ0_OUT_L),
    .J_REQ1_OUT_L     (J_REQ1_OUT_L),
    .J_ERR            (J_ERR),
    // DDR channel 0
    .DRAM0_RAS_L      (DRAM0_RAS_L),
    .DRAM0_CAS_L      (DRAM0_CAS_L),
    .DRAM0_WE_L       (DRAM0_WE_L),
    .DRAM0_CS_L       (DRAM0_CS_L),
    .DRAM0_CKE        (DRAM0_CKE),
    .DRAM0_ADDR       (DRAM0_ADDR),
    .DRAM0_BA         (DRAM0_BA),
    .DRAM0_CK_P       (DRAM0_CK_P),
    .DRAM0_CK_N       (DRAM0_CK_N),
    .DRAM0_DQ         (DRAM0_DQ),
    .DRAM0_CB         (DRAM0_CB),
    .DRAM0_DQS        (DRAM0_DQS),
    // DDR channel 1
    .DRAM1_RAS_L      (DRAM1_RAS_L),
    .DRAM1_CAS_L      (DRAM1_CAS_L),
    .DRAM1_WE_L       (DRAM1_WE_L),
    .DRAM1_CS_L       (DRAM1_CS_L),
    .DRAM1_CKE        (DRAM1_CKE),
    .DRAM1_ADDR       (DRAM1_ADDR),
    .DRAM1_BA         (DRAM1_BA),
    .DRAM1_CK_P       (DRAM1_CK_P),
    .DRAM1_CK_N       (DRAM1_CK_N),
    .DRAM1_DQ         (DRAM1_DQ),
    .DRAM1_CB         (DRAM1_CB),
    .DRAM1_DQS        (DRAM1_DQS),
    // DDR channel 2
    .DRAM2_RAS_L      (DRAM2_RAS_L),
    .DRAM2_CAS_L      (DRAM2_CAS_L),
    .DRAM2_WE_L       (DRAM2_WE_L),
    .DRAM2_CS_L       (DRAM2_CS_L),
    .DRAM2_CKE        (DRAM2_CKE),
    .DRAM2_ADDR       (DRAM2_ADDR),
    .DRAM2_BA         (DRAM2_BA),
    .DRAM2_CK_P       (DRAM2_CK_P),
    .DRAM2_CK_N       (DRAM2_CK_N),
    .DRAM2_DQ         (DRAM2_DQ),
    .DRAM2_CB         (DRAM2_CB),
    .DRAM2_DQS        (DRAM2_DQS),
    // DDR channel 3
    .DRAM3_RAS_L      (DRAM3_RAS_L),
    .DRAM3_CAS_L      (DRAM3_CAS_L),
    .DRAM3_WE_L       (DRAM3_WE_L),
    .DRAM3_CS_L       (DRAM3_CS_L),
    .DRAM3_CKE        (DRAM3_CKE),
    .DRAM3_ADDR       (DRAM3_ADDR),
    .DRAM3_BA         (DRAM3_BA),
    .DRAM3_CK_P       (DRAM3_CK_P),
    .DRAM3_CK_N       (DRAM3_CK_N),
    .DRAM3_DQ         (DRAM3_DQ),
    .DRAM3_CB         (DRAM3_CB),
    .DRAM3_DQS        (DRAM3_DQS)
    // Remaining ports (SPARE_*/VDD sense/SSI/PMO/DBG_*/CLKOBS) are
    // inouts that idle tri-stated - intentionally unconnected.
  );

  // Behavioral 4-channel DDR2 + ECC environment (Sun cmp_dram).
  cmp_dram cmp_dram(
    .DRAM0_CB         (DRAM0_CB),
    .DRAM0_DQ         (DRAM0_DQ),
    .DRAM0_DQS        (DRAM0_DQS),
    .DRAM1_CB         (DRAM1_CB),
    .DRAM1_DQ         (DRAM1_DQ),
    .DRAM1_DQS        (DRAM1_DQS),
    .DRAM2_CB         (DRAM2_CB),
    .DRAM2_DQ         (DRAM2_DQ),
    .DRAM2_DQS        (DRAM2_DQS),
    .DRAM3_CB         (DRAM3_CB),
    .DRAM3_DQ         (DRAM3_DQ),
    .DRAM3_DQS        (DRAM3_DQS),
    .DRAM02_SDA       (DRAM02_SDA),
    .DRAM13_SDA       (DRAM13_SDA),
    .DRAM02_SCL       (DRAM02_SCL),
    .DRAM13_SCL       (DRAM13_SCL),
    .DRAM0_ADDR       (DRAM0_ADDR),
    .DRAM0_BA         (DRAM0_BA),
    .DRAM0_CAS_L      (DRAM0_CAS_L),
    .DRAM0_CKE        (DRAM0_CKE),
    .DRAM0_CK_N       (DRAM0_CK_N),
    .DRAM0_CK_P       (DRAM0_CK_P),
    .DRAM0_CS_L       (DRAM0_CS_L),
    .DRAM0_RAS_L      (DRAM0_RAS_L),
    .DRAM0_RST_L      (iop.cmp_grst_out_l),
    .DRAM0_WE_L       (DRAM0_WE_L),
    .DRAM1_ADDR       (DRAM1_ADDR),
    .DRAM1_BA         (DRAM1_BA),
    .DRAM1_CAS_L      (DRAM1_CAS_L),
    .DRAM1_CKE        (DRAM1_CKE),
    .DRAM1_CK_N       (DRAM1_CK_N),
    .DRAM1_CK_P       (DRAM1_CK_P),
    .DRAM1_CS_L       (DRAM1_CS_L),
    .DRAM1_RAS_L      (DRAM1_RAS_L),
    .DRAM1_RST_L      (iop.cmp_grst_out_l),
    .DRAM1_WE_L       (DRAM1_WE_L),
    .DRAM2_ADDR       (DRAM2_ADDR),
    .DRAM2_BA         (DRAM2_BA),
    .DRAM2_CAS_L      (DRAM2_CAS_L),
    .DRAM2_CKE        (DRAM2_CKE),
    .DRAM2_CK_N       (DRAM2_CK_N),
    .DRAM2_CK_P       (DRAM2_CK_P),
    .DRAM2_CS_L       (DRAM2_CS_L),
    .DRAM2_RAS_L      (DRAM2_RAS_L),
    .DRAM2_RST_L      (iop.cmp_grst_out_l),
    .DRAM2_WE_L       (DRAM2_WE_L),
    .DRAM3_ADDR       (DRAM3_ADDR),
    .DRAM3_BA         (DRAM3_BA),
    .DRAM3_CAS_L      (DRAM3_CAS_L),
    .DRAM3_CKE        (DRAM3_CKE),
    .DRAM3_CK_N       (DRAM3_CK_N),
    .DRAM3_CK_P       (DRAM3_CK_P),
    .DRAM3_CS_L       (DRAM3_CS_L),
    .DRAM3_RAS_L      (DRAM3_RAS_L),
    .DRAM3_RST_L      (iop.cmp_grst_out_l),
    .DRAM3_WE_L       (DRAM3_WE_L),
    .DRAM_FAIL_OVER   (DRAM_FAIL_OVER),
    .DRAM_FAIL_PART   (DRAM_FAIL_PART),
    .XXSA             (XXSA),
    .XXWP             (XXWP),
    .cmp_grst         (cmp_grst),
    .dram_gclk        (dram_gclk)
  );

  //---------------------------------------------------------------
  // Back-door memory array for $init_jbus_model (see mem_backdoor.v)
  //---------------------------------------------------------------
  mem_backdoor mem_backdoor();

  // Single owner of the DRAM backend wiring (see port/env/dram_be_adapter.v).
  // No other site in this bench touches dram02/dram13 instances directly.
  // Item-6 P0: per-bank commit event vector (see dram_be_adapter.v).  The
  // old single pulse + else-if chain lost same-cycle and consecutive
  // commits; the consumer below now walks all four banks every clk.
  wire [3:0]    be_wb_vld;
  wire [3:0]    be_wb_reg;
  wire [159:0]  be_wb_idx;
  wire [2047:0] be_wb_data;
  dram_be_adapter u_dram_be(
     .wb_vld(be_wb_vld), .wb_reg(be_wb_reg), .wb_idx(be_wb_idx),
     .wb_data(be_wb_data));

  // End-of-run census of the backend arrays: proves whether anything the
  // model committed actually landed in its own storage.
  task be_dump_arrays;
    integer i;
    begin
`ifdef RTL_AXI_DRAM
      $display("[cmp_top_env] DUMP: sparse AXI memory - array dump unavailable");
`else
      i = 0;
      while (i < 65536 && cmp_top.iop.dram02.l2mem_ch0.ram_mem[i] === 512'b0)
        i = i + 1;
      if (i < 65536)
        $display("[cmp_top_env] DUMP ch0 first-nonzero=%0d word0=%h", i,
                 cmp_top.iop.dram02.l2mem_ch0.ram_mem[i][511:448]);
      else
        $display("[cmp_top_env] DUMP ch0 ALL-ZERO");
      $display("[cmp_top_env] DUMP ch0[12288]=%h",
               cmp_top.iop.dram02.l2mem_ch0.ram_mem[12288][511:448]);
`endif
    end
  endtask

  // ----------------------------------------------------------------
  // Store-intent scoreboard.  Every cacheable store the core issues is
  // *observed* here - recorded, never applied to any memory.  A write-back
  // is then checked three ways: the committed line must carry the recorded
  // value in every word we saw a store for, the address encoded in the
  // reported line index must be the one the store went to, and reading the
  // line back from the model just after the commit must return exactly
  // what was committed.
  // Strict only under +scb (cmp-diag passes it): a diag that uses byte or
  // halfword stores would need store-mask modelling, which this table does
  // not have yet.
  // ----------------------------------------------------------------
  // round-8: 128 entries fit one thread's traffic; dual-core chain/
  // rendezvous diags (smp_tso records an 8x8x2-cell result matrix plus
  // ~40 iteration-indexed sync cells) legitimately overflowed it -
  // "42 store(s) unrecorded" in tso_p3.  Pure bench bookkeeping, no
  // checking semantic changes.
  localparam integer SCBN = 512;
  reg [39:0] scb_pa [0:SCBN-1];
  reg [63:0] scb_dt [0:SCBN-1];
  reg [7:0]  scb_bm [0:SCBN-1];   // which bytes of the 8B word this store covers
  reg        scb_v  [0:SCBN-1];
  integer    scb_n, scb_wb_n, scb_word_n, scb_bad_n, scb_mem_bad_n, scb_ovf;
  reg        scb_on;
  initial begin
    scb_on = $test$plusargs("scb") ? 1'b1 : 1'b0;
    scb_n = 0; scb_wb_n = 0; scb_word_n = 0; scb_bad_n = 0;
    scb_mem_bad_n = 0; scb_ovf = 0;
  end

`ifdef RTL_AXI_DRAM
  // ---------------------------------------------------------------
  // Round-30 memory-error interface observation (axi backend only).
  // The write-error disposal contract is bounded retry then fatal
  // wedge inside t1_axi_mem (t1_axi_line_master); there is no
  // architected write-error path in T1, so the bench IS the error
  // interface observer.  Two always-on instruments, both zero-output
  // on error-free runs (frozen golden lanes never inject errors):
  //   MEMFATAL: one line per channel when wr_fatal first rises
  //             (edge-detected on the shell wire wr_err, which is the
  //             adapter pass-through of the master wr_fatal).
  //   MEMRETRY: counted per channel on every wr_retry_event pulse;
  //             end-of-test print ONLY when nonzero.
  // ---------------------------------------------------------------
  reg  [3:0] memfatal_seen = 4'b0000;
  integer    memretry_n [0:3];
  integer    mri;
  initial for (mri = 0; mri < 4; mri = mri + 1) memretry_n[mri] = 0;

  wire [3:0] memfatal_lvl = {
    cmp_top.iop.dram13.l2mem_ch1_wr_err,
    cmp_top.iop.dram13.l2mem_ch0_wr_err,
    cmp_top.iop.dram02.l2mem_ch1_wr_err,
    cmp_top.iop.dram02.l2mem_ch0_wr_err};
  wire [3:0] memretry_pulse = {
    cmp_top.iop.dram13.l2mem_ch1_wr_retry_event,
    cmp_top.iop.dram13.l2mem_ch0_wr_retry_event,
    cmp_top.iop.dram02.l2mem_ch1_wr_retry_event,
    cmp_top.iop.dram02.l2mem_ch0_wr_retry_event};

  always @(posedge cmp_top.iop.cmp_gclk) begin
    for (mri = 0; mri < 4; mri = mri + 1) begin
      if (memfatal_lvl[mri] === 1'b1 && !memfatal_seen[mri]) begin
        memfatal_seen[mri] = 1'b1;
        $display("[cmp_top_env] MEMFATAL ch=%0d t=%0t", mri, $time);
      end
      if (memretry_pulse[mri] === 1'b1)
        memretry_n[mri] = memretry_n[mri] + 1;
    end
  end
`endif

  // Byte mask -> 64-bit mask, so a subword store only claims the bytes it
  // actually wrote.  The table is keyed by the 8B word: consecutive byte
  // stores into the same word accumulate, which is exactly how the L2 builds
  // the line before it is evicted.
  // Memory word layout is big-endian: byte A+k is bits [63-8k -: 8].
  function [63:0] byte_expand;
    input [7:0] m;
    integer b;
    begin
      byte_expand = 64'b0;
      for (b = 0; b < 8; b = b + 1)
        byte_expand[63 - 8*b -: 8] = {8{m[b]}};
    end
  endfunction

  task scb_record;
    input [39:0] pa;
    input [63:0] d;
    input [2:0]  sz;             // PCX size: 0=1B 1=2B 2=4B 3=8B
    integer i, b, nby;
    reg found;
    reg [39:0] wpa;
    reg [7:0]  bm;
    begin
      wpa = {pa[39:3], 3'b0};
      // The LSU replicates a subword store's data across the 64b lane
      // (a `stb 5` shows up on PCX as 0x05050505_05050505), so the byte the
      // address selects is d[(n-1-j)*8 +: 8] for the j-th byte of the store,
      // not d's own lane k.
      nby = 8;
      case (sz)
        3'b000: nby = 1;
        3'b001: nby = 2;
        3'b010: nby = 4;
        default: nby = 8;         // 8B, and block stores as the full word
      endcase
      bm = 8'b0;
      for (b = 0; b < 8; b = b + 1)
        if (b < nby && (pa[2:0] + b) < 8) bm[pa[2:0] + b] = 1'b1;
      found = 1'b0;
      for (i = 0; i < SCBN; i = i + 1)
        if (scb_v[i] && scb_pa[i] == wpa) begin
          for (b = 0; b < 8; b = b + 1)
            if (bm[b]) begin
              scb_dt[i][63 - 8*b -: 8] = d[8*(nby-1-(b - pa[2:0])) +: 8];
              scb_bm[i][b]             = 1'b1;
            end
          found = 1'b1;
        end
      if (!found) begin
        if (scb_n < SCBN) begin
          scb_pa[scb_n] = wpa;
          scb_dt[scb_n] = 64'b0;
          for (b = 0; b < 8; b = b + 1)
            if (bm[b]) scb_dt[scb_n][63 - 8*b -: 8] = d[8*(nby-1-(b - pa[2:0])) +: 8];
          scb_bm[scb_n] = bm;
          scb_v[scb_n]  = 1'b1;
          scb_n = scb_n + 1;
        end else
          scb_ovf = scb_ovf + 1;
      end
    end
  endtask

  // Committed write-backs, straight from the backend adapter.  Printed
  // unconditionally so a regression log always shows what reached memory.
  // Item-6 P0: walk the per-bank event vector every clk.  The old
  // @(posedge be_wb_pulse) trigger missed a commit that followed another
  // within one clk (the registered pulse never fell in between), and the
  // adapter's else-if chain had already collapsed same-cycle commits from
  // two banks into one report.  The whole vector is latched at the clock
  // edge before any #1 delay, so an adapter update mid-loop cannot
  // overwrite a second same-cycle bank's event.
  always @(posedge cmp_top.iop.cmp_gclk) begin : wb_check
    reg [3:0]    evld;
    reg [3:0]    ereg;
    reg [159:0]  eidx;
    reg [2047:0] edata;
    reg [39:0]   base;
    reg [511:0]  got;
    reg [63:0]   wv;
    reg [1:0]    ch;
    reg          wbreg;
    reg [19:0]   idx;
    reg [511:0]  data;
    integer      bk, w, i, checked, bad, membad;
    reg          hit;
    begin
      evld  = be_wb_vld;
      ereg  = be_wb_reg;
      eidx  = be_wb_idx;
      edata = be_wb_data;
      for (bk = 0; bk < 4; bk = bk + 1) begin
        if (evld[bk] === 1'b1) begin
          ch    = bk[1:0];
          wbreg = ereg[bk];
          // FULL 40-bit byte PA of the committed line, carried by the
          // adapter.  No window-base guess or index truncation here.
          base  = eidx[40*bk +: 40];
          idx   = base[25:6];   // line-index bits kept for log labels
          data  = edata[512*bk +: 512];
          $display("[cmp_top_env] WB ch=%0d idx=%0d reg=%b pa=%h data=%h t=%0t",
                   ch, idx, wbreg, base, data, $time);

          checked = 0; bad = 0; membad = 0;
          for (w = 0; w < 8; w = w + 1) begin
            wv = data[511 - 64*w -: 64];
            hit = 1'b0;
            for (i = 0; i < SCBN; i = i + 1)
              if (scb_v[i] && scb_pa[i] == base + 8*w) begin
                hit = 1'b1;
                checked = checked + 1;
                // R2-P0-3: !== on 4-state data.  With != an X in wv
                // made the whole expression X, `if (X)` is false, and
                // unknown data silently passed the expected-value check.
                if (((wv ^ scb_dt[i]) & byte_expand(scb_bm[i])) !== 64'b0)
                  bad = bad + 1;
              end
          end
          // the model committed the line with a non-blocking assignment at
          // the same edge this event was registered; one full clk later,
          // when this loop samples the vector, the array holds the new line
          #1;
          u_dram_be.read_line(ch, base, got);
          if (got !== data) membad = 1;
          scb_wb_n      = scb_wb_n + 1;
          scb_word_n    = scb_word_n + checked;
          scb_bad_n     = scb_bad_n + bad;
          scb_mem_bad_n = scb_mem_bad_n + membad;
          $display("[cmp_top_env] SCB WB ch=%0d idx=%0d pa=%h words=%0d match=%0d mem=%0s",
                   ch, idx, base, checked, bad,
                   membad ? "BAD" : "OK");
          if (bad != 0)
            $display("[cmp_top_env] SCB FAIL: committed data != recorded store, idx=%0d", idx);
          if (membad) begin
            $display("[cmp_top_env] SCB FAIL: memory after commit != committed line, ch=%0d pa=%h mem0=%h exp0=%h",
                     ch, base, got[511:448], data[511:448]);
`ifdef RTL_AXI_DRAM
            // sparse AXI model has no ram_mem array to dump
`else
            if (ch == 2'd0)
              $display("[cmp_top_env] SCB FAIL:   ch0 model array[%0d]=%h",
                       idx, cmp_top.iop.dram02.l2mem_ch0.ram_mem[idx][511:448]);
`endif
          end
          if (scb_on && checked == 0)
            $display("[cmp_top_env] SCB NOTE: write-back idx=%0d has no recorded store (data %h) pa=%h",
                     idx, data, base);
        end
      end
    end
  end

  //---------------------------------------------------------------
  // $init_jbus_model (legacy cmp_top.v:735).  Reads +mem.image=<file>
  // plusarg, defaults to "mem.image".
  //---------------------------------------------------------------
  reg [8*128:1] mem_image_name;
  initial begin
    if ($value$plusargs("mem.image=%s", mem_image_name))
      $init_jbus_model(mem_image_name);
    else
      // Default path relative to the compile dir (/shared/t1), from which
      // the run is launched; the bare "mem.image" only worked from port/env.
      $init_jbus_model("port/env/mem.image");
  end

  //---------------------------------------------------------------
  // Reset sequence: PWRON_RST_L asserted at t0, deasserted after ~400 JBus
  // clock cycles.  J_RST_L is deasserted LATER, only after the CTU clocks
  // are up (start_clk_cl asserted), per the legacy reset order.
  //---------------------------------------------------------------
  initial begin : reset_seq
    integer por_release_ps;
    // +por_release_ps=<N>: override the default 400 ns (400000 ps) POR
    // release wait.  Default path is bit-identical (#400000).
    por_release_ps = 400000;
    if ($value$plusargs("por_release_ps=%d", por_release_ps)) ;
    $display("[cmp_top_env] start: PWRON_RST_L/J_RST_L asserted");
    #por_release_ps;
    PWRON_RST_L = 1'b1;
    $display("[cmp_top_env] PWRON_RST_L deasserted at %0t (J_RST_L still LOW)", $time);

    // Wait for CTU cpu-domain start_clk_cl (clocks running) before
    // releasing J_RST_L.  Poll on a timer (XMR events unreliable).
    begin : wait_start_clk
      integer t;
      reg seen;
      seen = 1'b0;
      for (t = 0; t < 4000; t = t + 1) begin
        #1000;
        if (iop.ctu.ctu_clsp.u_ctu_clsp_clkgn.start_clk_cl === 1'b1) begin
          seen = 1'b1;
          disable wait_start_clk;
        end
      end
      if (!seen)
        $display("[cmp_top_env] WARNING: start_clk_cl never asserted; releasing J_RST_L on fallback timeout");
      else
        $display("[cmp_top_env] start_clk_cl observed at %0t", $time);
    end
    #1000;
    if ($test$plusargs("hold_jbus_rst")) begin
      $display("[cmp_top_env] J_RST_L HELD LOW (+hold_jbus_rst)", $time);
    end else begin
      J_RST_L     = 1'b1;
      $display("[cmp_top_env] J_RST_L deasserted at %0t (after clocks up)", $time);
    end
    // arch-4.1 repair: the jbusr pad input cell corrupts io_j_rst_l in
    // steady state in this env (ctrl's j_rst_l reads 0 after boot
    // although the boot FSM passed WAIT_J_RST, so the pad path worked
    // at boot).  When the CTU ctrl FSM first reaches IDLE - after the
    // 8000-jbus-cycle EFC_RD, ~36.5us of sim time - the warm-reset
    // exit condition (ignore_wrm_rst | j_rst_l) sees the stuck-low
    // j_rst_l and re-fires the entire reset sequence, which never
    // completes: every diag still running past ~36.5us wedges (the
    // original "atomic CAS deadlock" symptom).  Track the bench pin
    // here: a continuous-eval force on the net, applied only after the
    // boot-time deassertion the FSM depends on, in the same
    // intervention class as the pll_bypass/ctu_sel forces above.
    $display("[cmp_top_env] jrst repair: io_j_rst_l=%b ctrl j_rst_l=%b at force time %0t",
             cmp_top.iop.io_j_rst_l,
             cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_ctrl.j_rst_l, $time);
    if (!$test$plusargs("no_clkforce_jrst"))
      force cmp_top.iop.io_j_rst_l = j_rst_l;
  end

  //---------------------------------------------------------------
  // R31 pass-4: honest clock configuration through the real JTAG TAP
  // port (+jtag_clkcfg).  tap_clkcfg_drv issues one TAP_PLL_BYP
  // instruction - the exact transaction the original Sun bench ran for
  // tapeout-mode validation (tap_stub.v/cmp_top.v:1557-1595) - which
  // toggles pll_bypass_tap and auto-loads the clock mux select flops
  // 100/100/001 inside ctu_dft_jtag.  Replaces the pll_bypass/ctu_sel
  // deep forces with chip-boundary configuration input.
  wire tck_drv, tms_drv, tdi_drv, trst_drv, tapcfg_done;
  tap_clkcfg_drv u_tap_clkcfg (
    .tck(tck_drv), .tms(tms_drv), .tdi(tdi_drv),
    .trst_l(trst_drv), .done(tapcfg_done));
  initial begin
    // R31 pass-4 flip: TAP clock configuration is the DEFAULT.  The
    // deep pll/sel forces it replaces only exist under +legacy_clkforce;
    // the escape is symmetric.  The temporary power-up deposits below
    // bridge the pre-TAP-write window (silicon has its configuration
    // strapped from t=0) and release the moment the real TAP write
    // lands - same convergence-assist class as the stretch pipeline.
    if (!$test$plusargs("legacy_clkforce") || $test$plusargs("jtag_clkcfg")) begin
      // Temporary power-up assist: silicon has its clock configuration
      // present from t=0 (the TAP write models board-debugger/configured
      // state); the bench TAP transaction completes at ~15k while the
      // divider chain starts at t=2000.  Holding pll_bypass at its
      // post-TAP value until the write commits keeps the chain startup
      // phase identical to a t=0-configured chip.  Released when the
      // TAP-owned value takes over (same convergence-assist class as
      // the stretch pipeline); the +no_clkforce_pll escape still drops
      // everything for ablation.
      if (!$test$plusargs("no_clkforce_pll"))
        force cmp_top.iop.ctu.u_pll.pll_bypass = 1'b1;
      // Same window-closing deposit for the sel flops: silicon enters
      // the configured encoding directly; the combinational sel cells
      // then derive correct outputs even while trst is asserted.  Held
      // until the TAP write loads the same values through the real
      // update_ir path, then released (convergence-assist class).
      if (!$test$plusargs("no_clkforce_sel")) begin
        force cmp_top.iop.ctu.ctu_dft.u_jtag.sel_cpu_ff  = 3'b100;
        force cmp_top.iop.ctu.ctu_dft.u_jtag.sel_jbus_ff = 3'b100;
        force cmp_top.iop.ctu.ctu_dft.u_jtag.sel_dram_ff = 3'b001;
      end
      force TCK    = tck_drv;
      force TMS    = tms_drv;
      force TDI    = tdi_drv;
      force TRST_L = trst_drv;
      @(posedge tapcfg_done);
      release cmp_top.iop.ctu.u_pll.pll_bypass;
      if (!$test$plusargs("no_clkforce_sel")) begin
        release cmp_top.iop.ctu.ctu_dft.u_jtag.sel_cpu_ff;
        release cmp_top.iop.ctu.ctu_dft.u_jtag.sel_jbus_ff;
        release cmp_top.iop.ctu.ctu_dft.u_jtag.sel_dram_ff;
      end
      #1000;
      $display("[cmp_top_env] JTAG-CLKCFG readout: pll_bypass=%b sel_cpu=%b sel_jbus=%b sel_dram=%b (ctu pins) u_pll.bypass=%b",
               cmp_top.iop.ctu.pll_bypass,
               cmp_top.iop.ctu.ctu_sel_cpu,
               cmp_top.iop.ctu.ctu_sel_jbus,
               cmp_top.iop.ctu.ctu_sel_dram,
               cmp_top.iop.ctu.u_pll.pll_bypass);
    end
  end

  //---------------------------------------------------------------
  // R31 pass-4: honest clock configuration through the board straps.
  // +clkstrap replaces the pll_bypass/ctu_sel deep forces with the real
  // pin path: DRAM1_DQ[34] (afi_bypass_mode) strapped high + TEST_MODE
  // high, exactly what the original Sun bench did (cmp_clk.v:104-131).
  // The sel bits are then produced combinationally inside ctu_dft_jtag
  // (ctu_jtag_clk_sel_*_ff cells) independent of TAP/flop init state.
  // +clkstrap_trst additionally releases TRST_L (TAP out of reset).
  // Readout at 2000ns proves the values before any force-removal
  // experiment relies on them.
  initial begin
    if ($test$plusargs("clkstrap")) begin
      force DRAM1_DQ[34] = 1'b1;   // pll_bypass pin strap
      TEST_MODE = 1'b1;
      if ($test$plusargs("clkstrap_trst"))
        TRST_L = 1'b1;
      #2000000;
      $display("[cmp_top_env] CLKSTRAP readout: pll_bypass=%b sel_cpu=%b sel_jbus=%b sel_dram=%b (ctu pins) u_pll.bypass=%b",
               cmp_top.iop.ctu.pll_bypass,
               cmp_top.iop.ctu.ctu_sel_cpu,
               cmp_top.iop.ctu.ctu_sel_jbus,
               cmp_top.iop.ctu.ctu_sel_dram,
               cmp_top.iop.ctu.u_pll.pll_bypass);
    end
  end

  //---------------------------------------------------------------
  // CTU clock bring-up: bypass the PLL (pll_clk_out = J_CLK) and
  // release the Johnson dividers, which come up X in this env and
  // otherwise dead-lock the cmp/jbus/dram gclk generation.
  // Encoding (oracle-verified): 3'b100 = pll_bypass source,
  // 3'b001 = div source.  dram has no bypass path -> 3'b001.
  //---------------------------------------------------------------
  // R31 pass-4 ablation hooks: each force group can be dropped with
  // +no_clkforce_<name> for elimination experiments.  Default behavior is
  // bit-identical to before (all forces applied); the frozen lanes validate
  // the default.  Ablation runs are diagnostic, never regression lanes.
  initial begin
    // (1) PLL bypass: pll_clk_out follows J_CLK combinationally.
    // R31 pass-4 DEFAULT FLIP: the deep pll/sel forces are the legacy
    // path - the default is now the honest TAP clock configuration
    // (tap_clkcfg_drv, TAP_PLL_BYP through the real JTAG port, silicon
    // select logic loads 100/100/001).  +legacy_clkforce restores the
    // pre-flip deep forces for archaeology/ablation; +no_clkforce_*
    // remain pure ablation escape hatches in either mode.
    if ($test$plusargs("legacy_clkforce") && !$test$plusargs("no_clkforce_pll")) begin
      force cmp_top.iop.ctu.u_pll.pll_bypass = 1'b1;
      force cmp_top.iop.ctu.pll_bypass       = 1'b1;
    end
    // (2) Clock source mux selects.
    if ($test$plusargs("legacy_clkforce") && !$test$plusargs("no_clkforce_sel")) begin
      force cmp_top.iop.ctu.ctu_sel_cpu  = 3'b100;
      force cmp_top.iop.ctu.ctu_sel_jbus = 3'b100;
      force cmp_top.iop.ctu.ctu_sel_dram = 3'b001;
      // mirror into the ctu_clsp port nets so the internal consumers see it
      force cmp_top.iop.ctu.ctu_clsp.jtag_clsp_sel_cpu  = 3'b100;
      force cmp_top.iop.ctu.ctu_clsp.jtag_clsp_sel_jbus = 3'b100;
      force cmp_top.iop.ctu.ctu_clsp.jtag_clsp_sel_dram = 3'b001;
    end
    // (3) Release the Johnson dividers with a real 0->1 edge on init_div_l.
    // NOTE: the str forces must stay behind the SAME #2000 as in the
    // pre-ablation bench - moving them to t=0 shifted clock-tree phase
    // relationships and the real-boot chain stalled at the second SPI
    // frame (measured regression, ioboot v3 run 1).
    if (!$test$plusargs("no_clkforce_div")) begin
      force cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_clkgn.u_ctu_clsp_clkgn_fstlog.init_div_l = 1'b0;
      #2000;
      force cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_clkgn.u_ctu_clsp_clkgn_fstlog.init_div_l = 1'b1;
      // R31 pass-4: +div_release makes the init pulse a pure power-up
      // assist rather than a permanent force - release after the
      // divider chain has converged and let the silicon logic own the
      // net.  Convergence evidence: tapH (no pulse at all) is dead, so
      // the pulse is required; whether it must PERSIST is what the
      // release experiment measures.
      if ($test$plusargs("div_release")) begin
        #10000;
        release cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_clkgn.u_ctu_clsp_clkgn_fstlog.init_div_l;
        $display("[cmp_top_env] +div_release: init_div_l released at %0t", $time);
      end
    end else begin
      #2000;
    end
    // (4) Clock-stretch pipeline assist.  Silicon truth (pass-4
    // explorer analysis, stretch_analysis.md): the pipeline has a
    // unique bounded-time attractor at clk_str_en=111 (stretch inactive,
    // free-running clocks - CLK_STRETCH pin is strapped 0); real chips
    // converge there long before the control FSM releases the Johnson
    // dividers (after PLL lock + j_rst_l, thousands of cycles).  In
    // zero-init sim the gate-level bw_zzctu_sync cells power up X, and
    // the bench's compressed reset sequence releases init_div_l at
    // t=2000 BEFORE convergence (~t=3000), so the X state would leak
    // into the divider phase alignment.  The assist is therefore
    // TEMPORARY: hold the buffer at its silicon-convergent value only
    // until the unforced pipeline flops themselves reach 111, then
    // release.  The net value is 111 throughout either way, so this is
    // bit-exact against the former permanent force by construction.
    // The fallback timeout keeps the assist permanent in the degenerate
    // case (never observed; would print).
    if (!$test$plusargs("no_clkforce_str")) begin
      force cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_clkgn.u_ctu_clsp_clkgn_fstlog.clk_str_en_buf   = 3'b111;
      force cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_clkgn.u_ctu_clsp_clkgn_fstlog.clk_str_en_buf_b = 3'b111;
      // +str_permanent restores the pre-pass-4 permanent force exactly
      // (divergence forensics: byte-comparison discrimination).
      if (!$test$plusargs("str_permanent"))
        r31_str_assist = 1'b1;
    end
    $display("[cmp_top_env] CTU clock bring-up forces applied at %0t", $time);
  end

  // Stretch-pipeline convergence observer: releases the temporary
  // clk_str_en_buf assist the moment the unforced pipeline flops reach
  // their silicon attractor (111).  Two independent processes - one
  // waits for convergence, one is a degenerate-case watchdog.  Lives
  // outside the bring-up initial block (iverilog g2005, no fork needed).
  reg r31_str_assist;
  initial r31_str_assist = 1'b0;
  initial begin
    wait (r31_str_assist === 1'b1);
    wait (cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_clkgn.u_ctu_clsp_clkgn_fstlog.clk_str_en_ff === 3'b111);
    release cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_clkgn.u_ctu_clsp_clkgn_fstlog.clk_str_en_buf;
    release cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_clkgn.u_ctu_clsp_clkgn_fstlog.clk_str_en_buf_b;
    $display("[cmp_top_env] stretch pipeline self-converged; assist released at %0t", $time);
  end
  initial begin
    wait (r31_str_assist === 1'b1);
    #200000;
    if (cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_clkgn.u_ctu_clsp_clkgn_fstlog.clk_str_en_ff !== 3'b111)
      $display("[cmp_top_env] WARNING: stretch pipeline unconverged at %0t; assist held (degenerate)", $time);
  end

  //---------------------------------------------------------------
  // CTU clock-control X-poison fix (ROOT CAUSE of the L2 way-select X flood).
  // `update_clkctrl_reg_cl` is a dffrl_async_ns whose D = (...) & start_clk_cl
  // and is X-poisoned at t=0 (ctu_clsp_synch_jlcl.v:958).  The downstream
  // async-set flops (ctu_clsp_clkctrl.v:1237-1261) *select on it*, so its X
  // propagates into clsp_ctrl_*_en_cl -> ctu_*_cken_cl -> ctu_*_cmp_cken_cg
  // -> cluster_cken.  cluster_header.v:92 then makes rclk = gclk & sync_enable
  // = X, so the cmp-domain flops NEVER get a posedge, and their resets are
  // SYNCHRONOUS (swrvr_clib.v:314 dffre_s: @(posedge clk) only) -> resets
  // never fire -> csr_l2_control_reg/way_sel stay X forever.
  // Forcing update_clkctrl_reg_cl=0 (NOT 1 - 1 re-arms the mux and re-poisons)
  // de-poisons the chain.  Verified by oracle: 25712 -> 0 L2_DATA_ERR events.
  //---------------------------------------------------------------
  initial begin : cluster_cken_forces
    integer late_clk_id;
    integer dead_clk_id;
    integer late_clk_ps;
    reg     late_clk_on;
    reg     dead_clk_on;
    reg     sel_0, sel_1, sel_2, sel_3, sel_4, sel_5;
    // Negative-test clock instruments (default OFF):
    //   +late_clk=<id> +late_clk_ps=<T>: force selected cluster_cken 0 at
    //     t0, then force 1 at #T (id: 0=sparc0,1=sparc1,2..5=sctag0..3).
    //   +dead_clk=<id>: selected cluster_cken forced 0 for the whole run.
    // Default path (neither plusarg) is unchanged: all cken forced 1 at t0.
    late_clk_id = 0;
    dead_clk_id = 0;
    late_clk_on = $value$plusargs("late_clk=%d", late_clk_id);
    dead_clk_on = $value$plusargs("dead_clk=%d", dead_clk_id);
    late_clk_ps = 1000000;
    if ($value$plusargs("late_clk_ps=%d", late_clk_ps)) ;
    sel_0 = (late_clk_on && (late_clk_id == 0)) || (dead_clk_on && (dead_clk_id == 0));
    sel_1 = (late_clk_on && (late_clk_id == 1)) || (dead_clk_on && (dead_clk_id == 1));
    sel_2 = (late_clk_on && (late_clk_id == 2)) || (dead_clk_on && (dead_clk_id == 2));
    sel_3 = (late_clk_on && (late_clk_id == 3)) || (dead_clk_on && (dead_clk_id == 3));
    sel_4 = (late_clk_on && (late_clk_id == 4)) || (dead_clk_on && (dead_clk_id == 4));
    sel_5 = (late_clk_on && (late_clk_id == 5)) || (dead_clk_on && (dead_clk_id == 5));

    // clkctrl/cken: eliminated in the default configuration - the
    // POR-init coverage extension (round 31, lib/u1/u1.behV prims +
    // dffsl_async_ns) resolves the zero-init X-lock their force
    // suppressed, proven bit-exact-functional (porcc matrix).  Dead/
    // late-cluster cken tie-offs below are test-configuration inputs
    // (+dead_clk/+late_clk), not artifact assists: those stay.
    if ($test$plusargs("legacy_clkforce") && !$test$plusargs("no_clkforce_clkctrl")) begin
      force cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_clkctrl.update_clkctrl_reg_cl = 1'b0;
      force cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_clkctrl.rd_clkctrl_reg_cl     = 1'b0;
    end
    // Belt-and-braces: explicit cluster clock-enables.
    // R31 pass-4 flip: in normal lanes (no +dead_clk/+late_clk test
    // configuration) the batch is ELIMINATED - the zero-init X-lock it
    // suppressed is resolved by the POR-init coverage extension, proven
    // functionally bit-exact (porcc matrix).  The batch survives when
    // (a) +legacy_clkforce, or (b) a dead/late clock test configuration
    // actually needs the per-cluster 0/1 selection.
    if (($test$plusargs("legacy_clkforce") || dead_clk_on || late_clk_on)
        && !$test$plusargs("no_clkforce_cken")) begin
    if (sel_0) force cmp_top.iop.sparc0.cluster_cken = 1'b0;
    else       force cmp_top.iop.sparc0.cluster_cken = 1'b1;
`ifdef RTL_SPARC1
    // R11: sparc1's own cluster clock-enable net (iop.v:3662).  Same X-fix
    // rationale as sparc0; without it sparc1's reset synchronizer never
    // fires.  Guarded so single-core builds do not XMR a missing instance.
    if (sel_1) force cmp_top.iop.sparc1.cluster_cken = 1'b0;
    else       force cmp_top.iop.sparc1.cluster_cken = 1'b1;
`endif
    if (sel_2) force cmp_top.iop.sctag0.cluster_cken = 1'b0;
    else       force cmp_top.iop.sctag0.cluster_cken = 1'b1;
    if (sel_3) force cmp_top.iop.sctag1.cluster_cken = 1'b0;
    else       force cmp_top.iop.sctag1.cluster_cken = 1'b1;
    if (sel_4) force cmp_top.iop.sctag2.cluster_cken = 1'b0;
    else       force cmp_top.iop.sctag2.cluster_cken = 1'b1;
    if (sel_5) force cmp_top.iop.sctag3.cluster_cken = 1'b0;
    else       force cmp_top.iop.sctag3.cluster_cken = 1'b1;
    force cmp_top.iop.scdata0.cluster_cken = 1'b1;
    force cmp_top.iop.scdata1.cluster_cken = 1'b1;
    force cmp_top.iop.scdata2.cluster_cken = 1'b1;
    force cmp_top.iop.scdata3.cluster_cken = 1'b1;
    force cmp_top.iop.scbuf0.cluster_cken  = 1'b1;
    force cmp_top.iop.scbuf1.cluster_cken  = 1'b1;
    force cmp_top.iop.scbuf2.cluster_cken  = 1'b1;
    force cmp_top.iop.scbuf3.cluster_cken  = 1'b1;
`ifdef RTL_FPU
`ifndef SPARC_NO_FPU
    force cmp_top.iop.fpu.cluster_cken     = 1'b1;
`endif
`endif
    force cmp_top.iop.ccx.clk_ccx_cken     = 1'b1;  // ccx uses clk_ccx_cken
    end
    $display("[cmp_top_env] CTU clkctrl un-poison + cluster_cken forces at %0t", $time);

    // +late_clk=<id>: release the selected cluster clock-enable at #T.
    if (late_clk_on) begin
      case (late_clk_id)
        0: begin #(late_clk_ps); force cmp_top.iop.sparc0.cluster_cken = 1'b1;
                 $display("[cmp_top_env] +late_clk: sparc0 cluster_cken released at %0t", $time); end
`ifdef RTL_SPARC1
        1: begin #(late_clk_ps); force cmp_top.iop.sparc1.cluster_cken = 1'b1;
                 $display("[cmp_top_env] +late_clk: sparc1 cluster_cken released at %0t", $time); end
`endif
        2: begin #(late_clk_ps); force cmp_top.iop.sctag0.cluster_cken = 1'b1;
                 $display("[cmp_top_env] +late_clk: sctag0 cluster_cken released at %0t", $time); end
        3: begin #(late_clk_ps); force cmp_top.iop.sctag1.cluster_cken = 1'b1;
                 $display("[cmp_top_env] +late_clk: sctag1 cluster_cken released at %0t", $time); end
        4: begin #(late_clk_ps); force cmp_top.iop.sctag2.cluster_cken = 1'b1;
                 $display("[cmp_top_env] +late_clk: sctag2 cluster_cken released at %0t", $time); end
        5: begin #(late_clk_ps); force cmp_top.iop.sctag3.cluster_cken = 1'b1;
                 $display("[cmp_top_env] +late_clk: sctag3 cluster_cken released at %0t", $time); end
        default: $display("[cmp_top_env] +late_clk: unknown id %0d ignored", late_clk_id);
      endcase
    end
  end

  //---------------------------------------------------------------
  // +init_monitor: reset-controller barrier monitor (DEFAULT OFF).
  //   - records cmp_grst_out_l rise time and init_done_all rise time
  //     (controller instance contract: cmp_top.iop.t1_reset_ctl,
  //      output init_done_all);
  //   - prints ONE summary line at init_done_all rise:
  //       [init_monitor] init_done_all at <t>, grst_out at <t>
  //   - violation (assert-no-display unless it fires): any gated cluster
  //     reset copy rpt_cmp_grst_l_c[0..7] rising before init_done_all.
  //   - +dead_clk: at ~20us, if init_done_all is still 0, verify the
  //     selected cluster's synchronized grst is still low, print
  //     INIT_BARRIER HOLD PASS and $finish early.
  // All display/behavior is gated by +init_monitor (default: silent).
  //---------------------------------------------------------------
  reg        init_monitor_on;
  reg        im_init_done_seen;
  reg        im_grst_seen;
  reg        im_summary_done;
  time       im_init_done_t;
  time       im_grst_t;
  reg [7:0]  im_rpt_grst_q;

  initial begin : init_monitor_init
    init_monitor_on  = $test$plusargs("init_monitor");
    im_init_done_seen = 1'b0;
    im_grst_seen      = 1'b0;
    im_summary_done   = 1'b0;
    im_init_done_t    = 0;
    im_grst_t         = 0;
    im_rpt_grst_q     = 8'b0;
  end

  // Gated copies of cmp_grst_out_l fanned out to the clusters (iop.v:1102-1109).
  wire [7:0] im_rpt_grst = {
    cmp_top.iop.rpt_cmp_grst_l_c7,
    cmp_top.iop.rpt_cmp_grst_l_c6,
    cmp_top.iop.rpt_cmp_grst_l_c5,
    cmp_top.iop.rpt_cmp_grst_l_c4,
    cmp_top.iop.rpt_cmp_grst_l_c3,
    cmp_top.iop.rpt_cmp_grst_l_c2,
    cmp_top.iop.rpt_cmp_grst_l_c1,
    cmp_top.iop.rpt_cmp_grst_l_c0
  };

  always @(posedge cmp_top.iop.cmp_grst_out_l) begin
    if (init_monitor_on && !im_grst_seen) begin
      im_grst_seen = 1'b1;
      im_grst_t    = $time;
    end
  end

  always @(posedge cmp_top.iop.t1_reset_ctl.init_done_all) begin
    if (init_monitor_on && !im_init_done_seen) begin
      im_init_done_seen = 1'b1;
      im_init_done_t    = $time;
      if (!im_summary_done) begin
        im_summary_done = 1'b1;
        if (im_grst_seen)
          $display("[init_monitor] init_done_all at %0t, grst_out at %0t",
                   im_init_done_t, im_grst_t);
        else
          $display("[init_monitor] init_done_all at %0t, grst_out at not_seen",
                   im_init_done_t);
      end
    end
  end

  // Violation: any gated cluster reset rising before init_done_all.
  always @(im_rpt_grst) begin : im_grst_viol_check
    integer i;
    reg rose;
    if (init_monitor_on) begin
      rose = 1'b0;
      for (i = 0; i < 8; i = i + 1)
        if ((im_rpt_grst[i] === 1'b1) && (im_rpt_grst_q[i] === 1'b0))
          rose = 1'b1;
      if (rose && (cmp_top.iop.t1_reset_ctl.init_done_all !== 1'b1))
        $display("[init_monitor] ERROR: rpt_cmp_grst released before init_done_all at %0t (rpt_cmp_grst_l=%b)",
                 $time, im_rpt_grst);
      im_rpt_grst_q = im_rpt_grst;
    end
  end

  // +dead_clk: barrier hold check at ~20 us; verify cluster grst stays low.
  initial begin : init_monitor_dead_check
    integer dc_id;
    reg     cluster_grst_low;
    if ($test$plusargs("init_monitor")) begin
      dc_id = -1;
      if ($value$plusargs("dead_clk=%d", dc_id)) begin
        #20000000;
        if (cmp_top.iop.t1_reset_ctl.init_done_all !== 1'b1) begin
          case (dc_id)
            0: cluster_grst_low = (cmp_top.iop.sparc0.spc_grst_l === 1'b0);
`ifdef RTL_SPARC1
            1: cluster_grst_low = (cmp_top.iop.sparc1.spc_grst_l === 1'b0);
`endif
            2: cluster_grst_low = (cmp_top.iop.sctag0.cluster_grst_l === 1'b0);
            3: cluster_grst_low = (cmp_top.iop.sctag1.cluster_grst_l === 1'b0);
            4: cluster_grst_low = (cmp_top.iop.sctag2.cluster_grst_l === 1'b0);
            5: cluster_grst_low = (cmp_top.iop.sctag3.cluster_grst_l === 1'b0);
            default: cluster_grst_low = 1'b0;
          endcase
          if (cluster_grst_low)
            $display("[init_monitor] INIT_BARRIER HOLD PASS at %0t (init_done_all=0, cluster_grst_l=0)",
                     $time);
          else
            $display("[init_monitor] INIT_BARRIER HOLD FAIL at %0t (cluster_grst_l is not low)",
                     $time);
          if (!im_summary_done) begin
            im_summary_done = 1'b1;
            $display("[init_monitor] init_done_all at %0t, grst_out at %0t",
                     im_init_done_t, im_grst_t);
          end
          $finish;
        end
      end
    end
  end

  //---------------------------------------------------------------
  // IFU IMISS power-up state: the Missed-Instruction-List flops mil0..3
  // (sparc_ifu_ifqdp.v:390-407) and the PCX thread-select flop
  // (sparc_ifu_ifqctl.v:1325) have no reset, so plain simulation starts
  // them at x and the milreq mux (dp_mux4ds) turns a non-one-hot select
  // into an x address that floods the CCX arbiter.
  // These flops now carry an explicit power-up value in the RTL
  // (swrvr_clib dff_s POR parameter: 41'b0 for the MIL entries, 4'b0001
  // for pcxthr_ff), enabled by RTL_FF_POR_INIT in the port build.  The
  // former t=0 slam-and-release forces are gone.
  //---------------------------------------------------------------

  //======================================================================
  // BRING-UP FIX SET A+B (t=0, before the first cmp_gclk edge).
  // Oracle-verified: with these, thr_f/thr_d/e/m/w = 1, spc_pcx_req_pq=0,
  // queue_write=11111 and L2_DATA_ERR = 0 over the whole run.
  //======================================================================
  initial begin
    // (1) ISSUE A: FCL thread-select flop is a dff_s with NO reset; the RTL
    //     comment (sparc_ifu_fcl.v:2897) says it must power up 4'b0001.
    //     If X, thr_d/e/m/w are X -> rstint_m/intr_vld_w X -> thrfsm
    //     (sparc_ifu_thrfsm.v:77-95) can never leave IDLE.  HOLD.
    //     Now modelled in the RTL itself: thrf_reg is instantiated with
    //     dff_s POR = 4'b0001 (sparc_ifu_fcl.v:2904), so no force is needed.

    // (2) ISSUE B: LSU IOB-forward-packet flop (lsu_qctl2.v:700 fwdpkt_ff,
    //     dffre_s) has rst=fwdpkt_reset(:694) and en=cpx_fwd_pkt_en_cx(:680)
    //     both X -> stuck X.  fwdpkt_rq_vld=X poisons lsu_rrobin_picker2 ->
    //     spc_pcx_req_pq -> CCX PCX -> sctag way-select X -> L2_DATA_ERR.
    //     Modelled in the RTL now: fwdpkt_ff (dffre_s) powers up 0 via the
    //     dffre_s POR parameter, so fwdpkt_rq_vld is 0 from the first cycle.

    // (2b) SPU load/store packet flop (spu_lsurpt1, dff_s, no reset) is X.
    //      lsu_qdp1:1626 selects it as `imiss_strm_pcx_pkt` whenever
    //      imiss_pcx_mx_sel (= imiss_pcx_rq_sel_d1) is 0, so an X SPU packet
    //      reaches spc_pcx_data_pa -> CCX PCX -> pcx_io_data_rdy_px2 = X,
    //      which kills the reset fetch.  SPU is unused for boot: hold it 0.
    //      VERIFIED: with this, spu_lsu_ldst_pckt_d1 / imiss_strm_pcx_pkt /
    //      spc_pcx_data_pa all read 0 (clean).
    //      Modelled in the RTL now: spu_lsu_ldst_pckt_d1 is a dff_s that
    //      powers up 0 via the POR parameter, so the packet is clean.

    // (2c) TLU trap base address (%tba) is a reset-less dff_s
    //      (tlu_tdp.v:1453 tba0), so it is X until software writes it and the
    //      trap PC (tlu_ifu_trappc_w2) is X.  Do NOT hold TBA at a constant:
    //      the boot image's boot_main writes %tba itself.  Only slam the
    //      thread-select that feeds the tba_data mux4ds (tlu_tdp.v:1546).
    //      mux4ds emits x for a non-one-hot select, and tlu_thrd_wsel_w2
    //      (tlu_tcl.v:1233, the thread taking a trap) is X between traps, so
    //      tba_data stays X even after %tba is written.  Holding it one-hot
    //      makes tba_data track true_tba0, which boot_main programs.
    //      Modelled in the RTL now: tlu_thrd_wsel_w2 is decoded from
    //      tsa_wr_tid, which powers up 00 -> thread0_wtrp_w2 = 1, so the
    //      select is one-hot (0001) without any force.

    // (3) LSU PCX queue monitors (lsu_qctl1.v:3890-3965, lsu_pcx_qmon.v:120/
    //     135 dffre_s, rst/en mutually dependent) stuck X -> queue_write=X
    //     blocks the first IMISS request.  HOLD (loses the 2-entry flow
    //     control; CCX still backpressures with grants).
    //      Modelled in the RTL now: the qmon entry_full flops (dffre_s in
    //      lsu_pcx_qmon.v) power up 0 via the POR parameter.

    // (4) sparc1..7 are not compiled (iop.v:3595/3684/4129); their PCX
    //     request/atom nets float into the shared arbiter.  HOLD at 0.
    //     R8: sparc0's atom_pq force is REMOVED - it was a P0 workaround
    //     for the qmon X-init chain (spc_pcx_atom_pq_buf2 feeding
    //     mcycle_squash_d1), whose source flops are POR-clean since the
    //     fix-set modelling noted above.  Keeping it forced 0 kills the
    //     atomic pairing sideband: CAS1/CAS2 both issue (probe-proven)
    //     but the CCX never treats them as a pair and the sctag
    //     miss-buffer dependency never resolves - the first CASXA in
    //     port history wedged with zero CPX response.  The atom net is
    //     a real flop-fed wire now; if the squash X ever returns the
    //     boot fetch stream itself will wedge long before this matters.
`ifndef RTL_SPARC1
    // R11: when sparc1 IS compiled these forces must NOT exist - they would
    // pin the core's PCX request lines to zero forever.  spc2..7 stay
    // pinned in every build (no RTL_SPARC2..7 anywhere in the port).
    force cmp_top.iop.spc1_pcx_req_pq = 5'b0;  force cmp_top.iop.spc1_pcx_atom_pq = 1'b0;
`endif
    force cmp_top.iop.spc2_pcx_req_pq = 5'b0;  force cmp_top.iop.spc2_pcx_atom_pq = 1'b0;
    force cmp_top.iop.spc3_pcx_req_pq = 5'b0;  force cmp_top.iop.spc3_pcx_atom_pq = 1'b0;
    force cmp_top.iop.spc4_pcx_req_pq = 5'b0;  force cmp_top.iop.spc4_pcx_atom_pq = 1'b0;
    force cmp_top.iop.spc5_pcx_req_pq = 5'b0;  force cmp_top.iop.spc5_pcx_atom_pq = 1'b0;
    force cmp_top.iop.spc6_pcx_req_pq = 5'b0;  force cmp_top.iop.spc6_pcx_atom_pq = 1'b0;
    force cmp_top.iop.spc7_pcx_req_pq = 5'b0;  force cmp_top.iop.spc7_pcx_atom_pq = 1'b0;

    // (5) iobdg CPX port: ONLY tie it off when iobdg is NOT compiled
    //     (`ifdef RTL_IOBDG, iop.v:3227).  When iobdg IS built it drives
    //     these itself and forcing them would fight the real logic.
    //     In the no-iobdg build jbus_boot_resp (instantiated below) drives
    //     iob_cpx_* to answer the CPU boot fetch, so we do NOT force them.
`ifdef RTL_IOBDG
`else
    // iobdg absent: the ccx iob PCX port has no consumer.  Nothing to force
    // here - jbus_boot_resp supplies the CPX return via continuous assigns.
`endif
    $display("[cmp_top_env] fix set A+B applied (thrf/qmon/spc/iobdg) at %0t", $time);
  end

  //---------------------------------------------------------------
  // Removed round 25: the R7 icache (icv) and R10 dcache (dva)
  // valid-array POR XMR clears are gone - hardware t1_cache_init scrub
  // (SCRUB_EN in bw_r_rf16x32) zeroes these arrays in the POR window;
  // see port/T1_RESET_ARCH.md.
  //---------------------------------------------------------------

  // +scrub_attack: adversarial scrub validation.  Poison all 64 VUAD
  // array instances (4 sctags x 16 subarrays, 32 x 108-bit entries)
  // with all-ones after t0 POR init settles and before any clock edge.
  // If the hardware scrub fails, every L2 line looks valid+dirty with
  // maximal architectural damage.
  `define SCRUB_ATTACK_ONE(SCTAG, SUB) for (sa_i = 0; sa_i < 32; sa_i = sa_i + 1) cmp_top.iop.SCTAG.SUB.core.inq_ary[sa_i] = {108{1'b1}};
  initial begin : scrub_attack_blk
    integer sa_i;
    if ($test$plusargs("scrub_attack")) begin
      #1;
      `SCRUB_ATTACK_ONE(sctag0, subarray_0)
      `SCRUB_ATTACK_ONE(sctag0, subarray_1)
      `SCRUB_ATTACK_ONE(sctag0, subarray_2)
      `SCRUB_ATTACK_ONE(sctag0, subarray_3)
      `SCRUB_ATTACK_ONE(sctag0, subarray_4)
      `SCRUB_ATTACK_ONE(sctag0, subarray_5)
      `SCRUB_ATTACK_ONE(sctag0, subarray_6)
      `SCRUB_ATTACK_ONE(sctag0, subarray_7)
      `SCRUB_ATTACK_ONE(sctag0, subarray_8)
      `SCRUB_ATTACK_ONE(sctag0, subarray_9)
      `SCRUB_ATTACK_ONE(sctag0, subarray_10)
      `SCRUB_ATTACK_ONE(sctag0, subarray_11)
      `SCRUB_ATTACK_ONE(sctag0, subarray_12)
      `SCRUB_ATTACK_ONE(sctag0, subarray_13)
      `SCRUB_ATTACK_ONE(sctag0, subarray_14)
      `SCRUB_ATTACK_ONE(sctag0, subarray_15)
      $display("[cmp_top_env] scrub_attack: VUAD sctag0 poisoned with all-ones at %0t", $time);
      `SCRUB_ATTACK_ONE(sctag1, subarray_0)
      `SCRUB_ATTACK_ONE(sctag1, subarray_1)
      `SCRUB_ATTACK_ONE(sctag1, subarray_2)
      `SCRUB_ATTACK_ONE(sctag1, subarray_3)
      `SCRUB_ATTACK_ONE(sctag1, subarray_4)
      `SCRUB_ATTACK_ONE(sctag1, subarray_5)
      `SCRUB_ATTACK_ONE(sctag1, subarray_6)
      `SCRUB_ATTACK_ONE(sctag1, subarray_7)
      `SCRUB_ATTACK_ONE(sctag1, subarray_8)
      `SCRUB_ATTACK_ONE(sctag1, subarray_9)
      `SCRUB_ATTACK_ONE(sctag1, subarray_10)
      `SCRUB_ATTACK_ONE(sctag1, subarray_11)
      `SCRUB_ATTACK_ONE(sctag1, subarray_12)
      `SCRUB_ATTACK_ONE(sctag1, subarray_13)
      `SCRUB_ATTACK_ONE(sctag1, subarray_14)
      `SCRUB_ATTACK_ONE(sctag1, subarray_15)
      $display("[cmp_top_env] scrub_attack: VUAD sctag1 poisoned with all-ones at %0t", $time);
      `SCRUB_ATTACK_ONE(sctag2, subarray_0)
      `SCRUB_ATTACK_ONE(sctag2, subarray_1)
      `SCRUB_ATTACK_ONE(sctag2, subarray_2)
      `SCRUB_ATTACK_ONE(sctag2, subarray_3)
      `SCRUB_ATTACK_ONE(sctag2, subarray_4)
      `SCRUB_ATTACK_ONE(sctag2, subarray_5)
      `SCRUB_ATTACK_ONE(sctag2, subarray_6)
      `SCRUB_ATTACK_ONE(sctag2, subarray_7)
      `SCRUB_ATTACK_ONE(sctag2, subarray_8)
      `SCRUB_ATTACK_ONE(sctag2, subarray_9)
      `SCRUB_ATTACK_ONE(sctag2, subarray_10)
      `SCRUB_ATTACK_ONE(sctag2, subarray_11)
      `SCRUB_ATTACK_ONE(sctag2, subarray_12)
      `SCRUB_ATTACK_ONE(sctag2, subarray_13)
      `SCRUB_ATTACK_ONE(sctag2, subarray_14)
      `SCRUB_ATTACK_ONE(sctag2, subarray_15)
      $display("[cmp_top_env] scrub_attack: VUAD sctag2 poisoned with all-ones at %0t", $time);
      `SCRUB_ATTACK_ONE(sctag3, subarray_0)
      `SCRUB_ATTACK_ONE(sctag3, subarray_1)
      `SCRUB_ATTACK_ONE(sctag3, subarray_2)
      `SCRUB_ATTACK_ONE(sctag3, subarray_3)
      `SCRUB_ATTACK_ONE(sctag3, subarray_4)
      `SCRUB_ATTACK_ONE(sctag3, subarray_5)
      `SCRUB_ATTACK_ONE(sctag3, subarray_6)
      `SCRUB_ATTACK_ONE(sctag3, subarray_7)
      `SCRUB_ATTACK_ONE(sctag3, subarray_8)
      `SCRUB_ATTACK_ONE(sctag3, subarray_9)
      `SCRUB_ATTACK_ONE(sctag3, subarray_10)
      `SCRUB_ATTACK_ONE(sctag3, subarray_11)
      `SCRUB_ATTACK_ONE(sctag3, subarray_12)
      `SCRUB_ATTACK_ONE(sctag3, subarray_13)
      `SCRUB_ATTACK_ONE(sctag3, subarray_14)
      `SCRUB_ATTACK_ONE(sctag3, subarray_15)
      $display("[cmp_top_env] scrub_attack: VUAD sctag3 poisoned with all-ones at %0t", $time);
    end
  end
  `undef SCRUB_ATTACK_ONE



  //====================================================================
  // [r31-pass1] CONFIG-INDEPENDENT BOOT/VERDICT INFRASTRUCTURE - hoisted
  // out of the `ifndef RTL_IOBDG region.  These items are bench-
  // intrinsic (image loading, verdict accumulation, drain-queue state)
  // in BOTH configurations: the IOBDG build keeps them for store
  // observation/verdict detection at the real IO boundary (pass 2+).
  // No-iobdg semantics are bit-identical: same declarations, same
  // module scope, same elaboration content.
  //====================================================================
  //------------------------------------------------------------------
  // Boot image.  Two banks, mirroring port/tb/tb_diag.v:
  //   mem_red : PA[39:28]==0xfff (RED boot page) indexed by PA[19:3]
  //   mem_low : everything else (diag text/data) indexed by PA[27:3]
  // Loaded from a diag2hex.py image (+boot_mem=<file>, @idx = PA/8,
  // 16-hex-digit big-endian 64-bit words).  With no image, the built-in
  // mini program is planted at the reset PC so the bench still boots.
  //------------------------------------------------------------------
  // F4 (round 63): widened to 32 MB because the Linux kernel image
  // occupies PA 0x400000..0x17caec8 (~20.7 MB) and the preload shadow
  // must carry all of it.  Index width PA[24:3].
  localparam integer BOOT_LOW_WORDS = 1 << 22;   // PA[24:3], up to 32 MB
  // P0-2: widened PA[16:3] -> PA[21:3].  The 14-bit index wrapped
  // every 64 KB, so .tstatus at red offset 0x20000 aliased
  // trap-vector slot tt0 (offset 0): the image's trailing .tstatus
  // zero word overwrote the tt0 SLOT_BAD at load time, and any
  // runtime verdict store would have done the same.  The shadow now
  // covers the full 4 MB RED page the diags map; red offsets beyond
  // 4 MB still wrap (see mmio_shadow_write).
  localparam integer BOOT_RED_WORDS = 1 << 19;   // PA[21:3], 4 MB of RED
  reg [63:0] boot_mem_low [0:BOOT_LOW_WORDS-1];
  reg [63:0] boot_mem_red [0:BOOT_RED_WORDS-1];
  integer    boot_image_words;

  function [63:0] boot_mem_read;
    input [39:0] pa;
    begin
      if (pa[39:28] == 12'hfff)
        boot_mem_read = boot_mem_red[pa[21:3]];
      else if (pa[39:25] == 15'h0)           // shadow covers PA < 32 MB
        boot_mem_read = boot_mem_low[pa[24:3]];
      else
        boot_mem_read = 64'b0;
    end
  endfunction

  // `+realmem`: stop shadowing the core's PCX requests (IFILL / LOAD /
  // STORE) so the real L2 and the dram_l2mem arrays serve every access.
  // The image is mirrored into the memory model, so fetch and data share
  // one physical array instead of a bench-private copy.
  reg realmem_mode;
  initial realmem_mode = $test$plusargs("realmem") ? 1'b1 : 1'b0;

  // The backing store may only be written before the core starts running.
  // After bench_armed is set, the cached arrays change exclusively through
  // real memory-side write transactions on dram_l2mem.
  // Cleared at the top of boot_image_init, i.e. in the same block that
  // loads the image: two separate initial blocks have no defined order,
  // and an X here would silently skip the preload.
  reg bench_armed;

  task image_preload_write;
    input [39:0] pa;
    input [63:0] val;
    begin
      if (bench_armed) begin
        $display("[cmp_top_env] BENCH ERROR: preload write t=%0t pa=%h after arming",
                 $time, pa);
      end else begin
        if (pa[39:28] == 12'hfff)
`ifdef RTL_IOBDG
          begin
            boot_mem_red[pa[21:3]] = val;
            u_spi_rom.write_word(pa, val);
          end
`else
          boot_mem_red[pa[21:3]] = val;
`endif
        else if (pa[39:25] == 15'h0)         // shadow covers PA < 32 MB (kernel image)
          boot_mem_low[pa[24:3]] = val;
        // PA 0x0f000000 (the L2 DRAM window) is modelled by the backend
        // alone; this is the only legal way in from the bench, and it stops
        // once the image is loaded.
        u_dram_be.preload_write(pa, val);
      end
    end
  endtask

  // ----------------------------------------------------------------
  // OS platform device layer (round 63+, C6; OS_MEMMAP.md section 4).
  // The platform MMIO page 0xfff0021000 (red page index 0xfff0021 in
  // pa[39:12]) carries bench-answered device registers instead of
  // shadow memory.  Always-on: no legacy diag accesses this page (the
  // DIAG verdict sink is one page below at 0xfff0020000), so existing
  // lanes are bit-identical.
  //
  //   offset 0x00 CONSOLE_TXDATA  store: byte emitted to the host
  //                               console stream (+oscon=path file,
  //                               and a tagged sim-log line)
  //   offset 0x08 CONSOLE_TXSTAT  load: bit0 = ready (always 1)
  //   offset 0x10 CONSOLE_RXDATA  load: bit8 valid + byte (v1: empty)
  //   offset 0x18 CONSOLE_RXSTAT  load: bit0 = input pending (v1: 0)
  //   offset 0x20 PLATFORM_RESET  store nonzero: end the simulation,
  //                               value[31:0] is the exit code
  //   offset 0x28 TICK_HZ         load: nominal tick frequency constant
  //   offset 0x30/0x38 RAMDISK    load: +osrd_pa/+osrd_size mirrors
  //
  // Access granularity is the LSU doubleword (8B); the subword byte
  // value is read from val[7:0], the lane the LSU replication leaves
  // the stored byte in for every size (scb_record proven idiom).
  localparam [27:0] OSDEV_PAGE = 28'hfff0021;
  integer           oscon_fd;
  reg               oscon_open;
  reg [63:0]        osrd_pa;
  reg [63:0]        osrd_size;
  reg               osdev_exit_seen;
  reg [3:0]         osdev_txblk_count;
  integer           osdev_nb;
  integer           osdev_bi;
  reg [7:0]         osdev_ch;

  initial begin
    oscon_fd       = 0;
    oscon_open     = 1'b0;
    osrd_pa        = 64'h0;
    osrd_size      = 64'h0;
    osdev_exit_seen = 1'b0;
    osdev_txblk_count = 0;
    begin : osdev_plusargs
      reg [1023:0] path;
      integer      n;
      if ($value$plusargs("oscon=%s", path)) begin
        // strip the trailing padding spaces of the fixed reg
        n = 1024;
        while ((n > 0) && (path[8*n-1 -: 8] == 8'h00)) n = n - 1;
        oscon_fd = $fopen(path, "w");
        if (oscon_fd != 0) begin
          oscon_open = 1'b1;
          $display("[cmp_top_env] oscon: host console stream -> %0s", path);
        end else
          $display("[cmp_top_env] oscon: ERROR cannot open %0s", path);
      end
      if (!$value$plusargs("osrd_pa=%h", osrd_pa))   osrd_pa   = 64'h0;
      if (!$value$plusargs("osrd_size=%h", osrd_size)) osrd_size = 64'h0;
    end
  end

  function [63:0] osdev_read;
    input [39:0] pa;
    begin
      case (pa[11:3])
        9'h01:  osdev_read = 64'h1;                 // TXSTAT: always ready
        9'h02:  osdev_read = 64'h0;                 // RXDATA: empty (bit8=0)
        9'h03:  osdev_read = 64'h0;                 // RXSTAT: nothing pending
        9'h05:  osdev_read = 64'd1000000000;        // TICK_HZ nominal 1 GHz
        9'h06:  osdev_read = osrd_pa;               // RAMDISK_PA
        9'h07:  osdev_read = osrd_size;             // RAMDISK_SIZE
        default: osdev_read = 64'h0;
      endcase
    end
  endfunction

  task osdev_store;
    input [39:0] pa;
    input [63:0] val;
    begin
      case (pa[11:3])
        9'h00: begin                                // CONSOLE_TXDATA
          $display("[OSCON] %0s byte=%h char=%c t=%0t",
                   oscon_open ? "file+log" : "log-only", val[7:0], val[7:0], $time);
          if (oscon_open) begin
            $fwrite(oscon_fd, "%c", val[7:0]);
            // per-byte flush: console progress must be observable
            // mid-run, not only after PLATFORM RESET closes the file
            $fflush(oscon_fd);
          end
        end
        9'h08: begin                                // CONSOLE_TXBLK: bulk
          // console output, up to 8 bytes per store.  Byte count is
          // taken from the store SIZE the LSU reports - the device
          // contract is: firmware packs bytes big-endian into the
          // doubleword and stores with the exact byte count as size.
          // The PCX observation path does not carry the size into this
          // task, so v1 semantics: a full 8-byte doubleword store
          // emits all 8 bytes; a store of a doubleword with the low
          // byte zero is NOT a terminator check - the firmware pads
          // short bursts with repeated full stores and tracks length
          // itself, so trailing pad bytes must never be emitted.
          // To keep the device honest the firmware uses the count
          // register at 0x48 first; here we emit the bytes selected
          // by the txblk count latch.
          begin
            osdev_nb = osdev_txblk_count;
            if (osdev_nb == 0) osdev_nb = 8;
            for (osdev_bi = 0; osdev_bi < osdev_nb; osdev_bi = osdev_bi + 1) begin
              osdev_ch = val[63 - 8*osdev_bi -: 8];
              $display("[OSCON] file+log byte=%h char=%c t=%0t (bulk)",
                       osdev_ch, osdev_ch, $time);
              if (oscon_open) begin
                $fwrite(oscon_fd, "%c", osdev_ch);
                $fflush(oscon_fd);
              end
            end
            osdev_txblk_count = 0;
          end
        end
        9'h09: begin                                // CONSOLE_TXCNT: next bulk
          osdev_txblk_count = val[3:0];             // store byte count (1-8)
        end
        9'h04: begin                                // PLATFORM_RESET
          if ((val != 64'h0) && !osdev_exit_seen) begin
            osdev_exit_seen = 1'b1;
            if (oscon_open) $fflush(oscon_fd);
            $display("[cmp_top_env] PLATFORM RESET exit=%0d t=%0t - end of simulation",
                     val[31:0], $time);
            // post-mortem TLB dump (round 63): every boot-experiment
            // death so far ended here, and the recurring question
            // 'was the translation ever written?' was previously
            // unanswerable.  Raw entry dump, decoded offline - the
            // bench does not interpret internal formats.
            begin : tlb_postmortem
              integer te;
              for (te = 0; te < 64; te = te + 1) begin
                if (cmp_top.iop.sparc0.ifu.itlb.core.tlb_entry_vld[te])
                  $display("[TLBPM] ITLB[%0d] vld=1 lock=%b tag=%h data=%h",
                    te, cmp_top.iop.sparc0.ifu.itlb.core.tlb_entry_locked[te],
                    cmp_top.iop.sparc0.ifu.itlb.core.tte_tag_ram[te],
                    cmp_top.iop.sparc0.ifu.itlb.core.tte_data_ram[te]);
                if (cmp_top.iop.sparc0.lsu.dtlb.core.tlb_entry_vld[te])
                  $display("[TLBPM] DTLB[%0d] vld=1 lock=%b tag=%h data=%h",
                    te, cmp_top.iop.sparc0.lsu.dtlb.core.tlb_entry_locked[te],
                    cmp_top.iop.sparc0.lsu.dtlb.core.tte_tag_ram[te],
                    cmp_top.iop.sparc0.lsu.dtlb.core.tte_data_ram[te]);
              end
            end
            $finish;
          end
        end
        default: ;                                  // other offsets: plain device memory
      endcase
    end
  endtask

  // IO device memory (PA[39]=1) is a bench fiction: it must never be
  // mirrored into the cached backing store.
  // P0-2: size-aware byte merge.  The PCX carries the store size
  // (iop.h:97-110: 000=1B .. 011=8B) and silicon derives byte enables
  // from size+address (jbi_ncio_prqq_ctl.v:436-455); the pre-P0-2
  // whole-word write let a byte store clobber its entire doubleword,
  // which no memory-like device does.  Merge semantics mirror
  // scb_record exactly (proven): the LSU replicates subword data
  // across the 64b lane, so the j-th byte of the store is sourced
  // from val[8*(nby-1-j) +: 8] and merged into byte lane pa[2:0]+j,
  // big-endian (lane 0 = [63:56]).  Bytes that would cross the
  // doubleword boundary are dropped, same as scb_record.
  task mmio_shadow_write;
    input [39:0] pa;
    input [63:0] val;
    input [2:0]  sz;             // PCX size: 0=1B 1=2B 2=4B 3=8B
    integer b, nby;
    reg [63:0] w;
    begin
      nby = 8;
      case (sz)
        3'b000: nby = 1;
        3'b001: nby = 2;
        3'b010: nby = 4;
        default: nby = 8;        // 8B; block stores as the full word
      endcase
      if (pa[39:28] == 12'hfff) begin
        // P0-2 tripwire (oracle recommendation): a runtime store into
        // the trap-vector space (TL0 table 0x0-0x3fff, TL>0 space
        // 0x4000-0x7fff per TBA+0x4000+tt*0x20) or the low .text band
        // silently corrupts the very instructions the cores fetch -
        // the mmio_xcore residual was exactly this (burst area at red
        // offset 0x2000 = the tt 0x100 vector, overwritten by worker
        // stx, cascade dmmu_miss -> illtrap x3 -> RED tt5 -> FAIL).
        // Loud, non-fatal: the store still lands, since real device
        // memory is writable and the diag author may mean it - and
        // sometimes does: intr_timer_sftint / ipi_xcore / ras_ceue /
        // mmu_xlate deliberately patch interrupt/TLB-miss vectors at
        // runtime (32-bit branch writes into hw slots 0x820-0xf80),
        // so a handful of hits in those lanes is expected-benign.
        // Any hit in a diag that does not patch vectors on purpose
        // is the bug this tripwire exists for.
        if (pa[21:3] < (19'h8000 >> 3) ||
            (pa[21:3] >= (19'h10000 >> 3) && pa[21:3] < (19'h18000 >> 3)))
          $display("[cmp_top_env] ERROR mmio store into boot image space at %0t pa=%h (red off %h) - vector/text corruption?",
                   $time, pa, pa[21:0]);
        w = boot_mem_red[pa[21:3]];
        for (b = 0; b < nby; b = b + 1)
          if ((pa[2:0] + b) < 8)
            w[63 - 8*(pa[2:0]+b) -: 8] = val[8*(nby-1-b) +: 8];
        boot_mem_red[pa[21:3]] = w;
      end else if (pa[39:23] == 17'h0_0000) begin
        w = boot_mem_low[pa[24:3]];
        for (b = 0; b < nby; b = b + 1)
          if ((pa[2:0] + b) < 8)
            w[63 - 8*(pa[2:0]+b) -: 8] = val[8*(nby-1-b) +: 8];
        boot_mem_low[pa[24:3]] = w;
      end
    end
  endtask

  // 32-bit big-endian instruction at byte address pa.
  function [31:0] boot_prog_word;
    input [39:0] pa;
    reg   [63:0] w;
    begin
      w = boot_mem_read(pa);
      boot_prog_word = pa[2] ? w[31:0] : w[63:32];
    end
  endfunction

  // diag2hex.py format: sparse $readmemh, "@<idx>" (idx = PA/8) then one
  // 16-hex-digit word per line.  $fscanf("%s") right-aligns into `line`,
  // so records are told apart by $sscanf, exactly like tb_diag.v.
  task boot_load_image;
    input [256*8-1:0] path;
    integer fid, code;
    reg [255:0] line;
    reg [63:0]  idx, waddr, wval;
    begin
      fid = $fopen(path, "r");
      if (fid == 0) begin
        // R31 hard-error (fputrack artifact class): a missing boot image
        // silently substituted the built-in mini program twice in two
        // days (round-30 c2 image artifact, fpu c2 repro v1), producing
        // zero-content runs that LOOK like simulation.  An explicitly
        // requested image that cannot be opened is never a bootable
        // system - die here instead of after hours of wall time.
        $display("[cmp_top_env] BENCH ERROR: cannot open +boot_mem %0s - refusing to boot the mini-program fallback for an explicit image",
                 path);
        $finish;
      end else begin
        waddr = 64'b0;
        while (!$feof(fid)) begin
          code = $fscanf(fid, "%s", line);
          if (code == 1) begin
            if ($sscanf(line, "@%h", idx) == 1) begin
              waddr = idx;
            end else if (line[7:0] == 8'h2f) begin
              // '//' comment token; ignore
            end else if ($sscanf(line, "%h", wval) == 1) begin
              image_preload_write({waddr[36:0], 3'b000}, wval);
              waddr = waddr + 1;
              boot_image_words = boot_image_words + 1;
            end
          end
        end
        $fclose(fid);
        $display("[cmp_top_env] boot image: %0d words from %0s",
                 boot_image_words, path);
      end
    end
  endtask

  // ----------------------------------------------------------------
  // Fast dense image loader (round 63 F4): the fscanf-per-word sparse
  // loader measures ~17us/word (2.6M-word kernel image = ~45 min of
  // pure parsing).  +boot_dense=<base> loads a $readmemh-consumable
  // file whose FIRST record corresponds to word index <base> (PA/8
  // units) and whose subsequent words advance one index each.
  // $readmemh loads the whole body in milliseconds.  The sparse
  // +boot_mem path is unchanged; the two may be combined (firmware
  // sparse + kernel dense), with dense writes ordered first.
  // ----------------------------------------------------------------
  // dense-preload ECC spot-check helper: bit-identical reimplementation
  // of axi_sram_sparse.ecc28_of (mask form).  Existence justified in the
  // loader comment: sidecar-vs-model divergence must be fatal at load.
  function [6:0] fw_ecc7;
    input [31:0] d;
    reg [6:0] c;
    reg x;
    begin
      c[0] = ^(d & 32'h56aaad5b);
      c[1] = ^(d & 32'h9b33366d);
      c[2] = ^(d & 32'he3c3c78e);
      c[3] = ^(d & 32'h03fc07f0);
      c[4] = ^(d & 32'h03fff800);
      c[5] = ^(d & 32'hfc000000);
      x    = ^(d & 32'ha95552a4);
      c[6] = c[1]^c[2]^c[3]^c[4]^c[5]^x;
      fw_ecc7 = c;
    end
  endfunction
  function [111:0] fw_dense_ecc_check;
    input [511:0] line_image;
    integer chunk;
    reg [27:0] ne;
    begin
      fw_dense_ecc_check = 112'd0;
      for (chunk = 0; chunk < 4; chunk = chunk + 1) begin
        ne = {fw_ecc7(line_image[511 - chunk*128 -: 32]),
              fw_ecc7(line_image[511 - chunk*128 - 32 -: 32]),
              fw_ecc7(line_image[511 - chunk*128 - 64 -: 32]),
              fw_ecc7(line_image[511 - chunk*128 - 96 -: 32])};
        case (chunk)
          0: fw_dense_ecc_check[111:84] = ne;
          1: fw_dense_ecc_check[83:56]  = ne;
          2: fw_dense_ecc_check[55:28]  = ne;
          default: fw_dense_ecc_check[27:0] = ne;
        endcase
      end
    end
  endfunction

  reg [63:0] dense_staging [0:4194303];   // 32 MB worth of words max
  reg [111:0] dense_ecc [0:524287];       // one 112-bit ECC per 64B line
  task boot_load_dense;
    input [256*8-1:0] path;
    input [63:0] base_idx;
    integer i, n;
    reg [39:0] pa;
    reg [511:0] dense_line;
    begin
      $display("[cmp_top_env] dense: readmemh start t=%0t", $time);
      $readmemh(path, dense_staging);
      $display("[cmp_top_env] dense: readmemh done t=%0t", $time);
      // ECC sidecar: generated next to the image as <file>.ecc by
      // elf2dense.py.  A missing sidecar is fatal - silent zero-ECC
      // preload would corrupt every read with false UE storms.
      begin : dense_ecc_load
        reg [256*8-1:0] eccpath;
        integer efid;
        eccpath = {path, ".ecc"};
        efid = $fopen(eccpath, "r");
        if (efid == 0) begin
          $display("[cmp_top_env] BENCH ERROR: dense image %0s has no ECC sidecar %0s",
                   path, eccpath);
          $finish;
        end
        $fclose(efid);
        $readmemh(eccpath, dense_ecc);
      end
      // walk the staging array: entries beyond the image body read X;
      // the image generator must emit the exact span, so a fixed scan
      // bound is not knowable here - the staging tail trick is used:
      // index 4194303 is pre-seeded X-safe and detection stops at the
      // first X word after at least one valid word.
      n = 0;
      // line-batched fast path: the generator emits a 64B-aligned span
      // (elf2dense pads), so groups of 8 consecutive words form complete
      // lines.  Data words go through the whole-line endpoint store
      // (~8x cheaper per byte than the per-word RMW path); the low
      // shadow is written per word (cheap flat array).  RED-window
      // overlap is impossible for the kernel PA range by construction.
      for (i = 0; i < 4194304; i = i + 8) begin
        if (^dense_staging[i] === 1'bx) begin
          if (n > 0) i = 4194304;   // first X after content: end of image
        end else begin
          pa = {base_idx[36:0] + i, 3'b000};
          // big-endian line image: word 0 occupies bits [511:448]
          dense_line = {dense_staging[i],   dense_staging[i+1],
                        dense_staging[i+2], dense_staging[i+3],
                        dense_staging[i+4], dense_staging[i+5],
                        dense_staging[i+6], dense_staging[i+7]};
          if (pa[39:25] == 15'h0) begin : dense_low_copy
            integer j;
            for (j = 0; j < 8; j = j + 1)
              boot_mem_low[(pa[24:3]) + j] = dense_staging[i+j];
          end
          u_dram_be.preload_line_ecc({pa[39:6], 6'b000000}, dense_line,
                                     dense_ecc[i/8]);
          // spot-check: every 65536th line, recompute ECC in-model and
          // compare against the sidecar value actually stored.  A
          // generator/model divergence dies here, loudly, once per boot.
          if ((i[17:0] == 18'h0) && (dense_ecc[i/8] !== fw_dense_ecc_check(dense_line))) begin
            $display("[cmp_top_env] BENCH ERROR: dense ECC sidecar mismatch at line %0d (sidecar %h model %h) - memory image ECC is corrupt",
                     i/8, dense_ecc[i/8], fw_dense_ecc_check(dense_line));
            $finish;
          end
          n = n + 8;
        end
      end
      $display("[cmp_top_env] dense image: %0d words from %0s base_idx=%h done t=%0t",
               n, path, base_idx, $time);
    end
  endtask

  initial begin : boot_image_init
    reg [256*8-1:0] boot_mem_path;
    reg [256*8-1:0] boot_dense_path;
    reg [63:0] boot_dense_base;
    reg [63:0]      chk64;
    integer         por_w;
    boot_image_words = 0;
    bench_armed = 1'b0;
    // P0-1b EXPERIMENT/MODEL-FIX: zero-fill both shadow arrays before
    // the sparse image load.  Silicon memory is never X - every
    // unwritten location is physically defined (nominally zero after
    // power-on clear or arbitrary-but-determined garbage).  An
    // uninitialized verilog array instead returns X on read, and the
    // first sparse-region fetch (idle threads falling off trap slots,
    // mmio_xcore t=9596000) loads that X into a CPX fill payload.  The
    // payload is an architectural don't-care when undelivered, but the
    // io-ack forwarding path (lsu_ifill_pkt_vld guard bits,
    // lsu_qctl2.v:1521-1525) is the first consumer in port history
    // consumed downstream: the X-payload ifill entry carries the
    // inv-carrying decode bit SET, io-ifill lane replication spreads
    // the X into invctl's inv-vector bit positions, and the capture-
    // time X in ifqop_i2 wedges the ifq/invctl loop (XCV trap,
    // t=9609000) - total wedge, L2_DATA_ERR flood downstream
    // (evidence chain in DIAG_STATUS post-D P0-1b).  Zero-fill
    // is exact for power-on-cleared memory and inert for every byte
    // the image actually defines.
    for (por_w = 0; por_w < BOOT_LOW_WORDS; por_w = por_w + 1)
      boot_mem_low[por_w] = 64'b0;
    for (por_w = 0; por_w < BOOT_RED_WORDS; por_w = por_w + 1)
      boot_mem_red[por_w] = 64'b0;
    $display("[cmp_top_env] boot init: shadows zeroed, clearing backends t=%0t", $time);
    // one owner: clear the L2 model and then load it, in this block only
    u_dram_be.clear_all();
    $display("[cmp_top_env] boot init: backends cleared t=%0t", $time);
`ifdef RTL_IOBDG
    // same single-owner ordering for the SPI ROM (oracle pass-1 gate)
    u_spi_rom.clear_all();
`endif
    // dense image first: the firmware sparse image may then overlay
    // disjoint RED-window words without ordering hazards
    if ($value$plusargs("boot_dense=%s", boot_dense_path)) begin
      boot_dense_base = 64'h80000;   // default: kernel at PA 0x400000
      if (!$value$plusargs("boot_dense_base=%h", boot_dense_base)) ;
      boot_load_dense(boot_dense_path, boot_dense_base);
    end
    if ($value$plusargs("boot_mem=%s", boot_mem_path))
      boot_load_image(boot_mem_path);
    // round-63 hv-copy preload (+hv_copy): the firmware re-vectors its
    // hypervisor service image (RED offsets 0x4000..0xBFFF: boot+text+
    // hvectors, 32 KB) into cacheable DRAM at PA 0x8004000 before the
    // kernel handoff.  Copying those bytes AT RUNTIME would execute
    // uncached in the RED window at ~1500 sim-ticks per fetch quantum
    // (kboot16 evidence: the memcpy alone cost minutes of wall time and
    // was still unfinished).  Preloading is exact and free: the source
    // bytes already sit in boot_mem_red after boot_load_image (red idx
    // = PA[21:3], image offset 0x4000 -> idx 0x800).  ECC is computed
    // in-model with the same bit-identical function the dense-image
    // spot-check uses, so no sidecar plumbing is needed for 512 lines.
    // Copy base 0x8004000 places the hvectors copy at 0x8008000, which
    // is the 32KB alignment %htba requires (the hvectors sit at image
    // offset 0x4000, so copying at the granule base 0x8000000 would
    // have put the table at the misaligned 0x8004000 - latent bug in
    // the first runtime-copy draft).
    if ($test$plusargs("hv_copy")) begin : hv_copy_preload
      integer hl;
      reg [511:0] hline;
      reg [39:0]  hpa;
      for (hl = 0; hl < 512; hl = hl + 1) begin
        hline = {boot_mem_red[19'h800 + hl*8 + 0],
                 boot_mem_red[19'h800 + hl*8 + 1],
                 boot_mem_red[19'h800 + hl*8 + 2],
                 boot_mem_red[19'h800 + hl*8 + 3],
                 boot_mem_red[19'h800 + hl*8 + 4],
                 boot_mem_red[19'h800 + hl*8 + 5],
                 boot_mem_red[19'h800 + hl*8 + 6],
                 boot_mem_red[19'h800 + hl*8 + 7]};
        // round-63 final placement: copy base 0x8004000 - outside the
        // 128MB mdesc memblock entirely (the memblock ends at exactly
        // 0x8000000), so no kernel allocation can ever collide, and
        // the hvectors copy at base+0x4000 = 0x8008000 is 32KB aligned
        // as %htba requires.  The inside-final-granule placement was
        // abandoned: memblock allocates the free tail of the kernel's
        // last granule, so it never actually protected the copy.
        hpa = 40'h0008004000 + (hl << 6);
        u_dram_be.preload_line_ecc(hpa, hline, fw_dense_ecc_check(hline));
      end
      $display("[cmp_top_env] hv-copy: 32KB service image preloaded at PA 0x8004000 t=%0t", $time);
    end

    // R14 RAS victims, +ras_inject-gated (inert without the plusarg -
    // no frozen lane passes it).  Order is load-bearing: preload the
    // victim pattern (which computes correct ECC), THEN corrupt the
    // data bits without touching ECC.  The lines live in the scratch
    // DRAM window PA=VA 0x00f0000xxx; the diag image never writes
    // them, so they reach the core exactly as corrupted.
    //   0x00f0000800 CE victim, one bit in word lane 0  (mask 0x1)
    //   0x00f0000840 UE victim, two bits in word lane 0 (mask 0x3)
    //   0x00f0000880 NEG victim, one bit, read with EE=0 (must be silent)
    if ($test$plusargs("ras_inject")) begin
      // arch-4.3: full-line preloads.  The R14 form wrote only lane 0 of
      // each 64B victim line; lanes 1-7 stayed X in DRAM, line_ecc()
      // computed X ECC, and SECDED error indices came out X - the true
      // root of the X-laden ESR fields documented in R14/arch-4.2 (the
      // sticky-bit latch in sctag_csr merely preserved it).  All eight
      // lanes now get defined content so SECDED error indices are
      // meaningful; the corruption is still exactly the specified bits.
      // Lane pattern: lane N of the CE victim is C0DE0001_0000000N, etc.
      u_dram_be.preload_write(40'h0_f000_0800, 64'hC0DE_0001_0000_0000);
      u_dram_be.preload_write(40'h0_f000_0808, 64'hC0DE_0001_0000_0001);
      u_dram_be.preload_write(40'h0_f000_0810, 64'hC0DE_0001_0000_0002);
      u_dram_be.preload_write(40'h0_f000_0818, 64'hC0DE_0001_0000_0003);
      u_dram_be.preload_write(40'h0_f000_0820, 64'hC0DE_0001_0000_0004);
      u_dram_be.preload_write(40'h0_f000_0828, 64'hC0DE_0001_0000_0005);
      u_dram_be.preload_write(40'h0_f000_0830, 64'hC0DE_0001_0000_0006);
      u_dram_be.preload_write(40'h0_f000_0838, 64'hC0DE_0001_0000_0007);
      u_dram_be.preload_write(40'h0_f000_0840, 64'hC0DE_0002_0000_0000);
      u_dram_be.preload_write(40'h0_f000_0848, 64'hC0DE_0002_0000_0001);
      u_dram_be.preload_write(40'h0_f000_0850, 64'hC0DE_0002_0000_0002);
      u_dram_be.preload_write(40'h0_f000_0858, 64'hC0DE_0002_0000_0003);
      u_dram_be.preload_write(40'h0_f000_0860, 64'hC0DE_0002_0000_0004);
      u_dram_be.preload_write(40'h0_f000_0868, 64'hC0DE_0002_0000_0005);
      u_dram_be.preload_write(40'h0_f000_0870, 64'hC0DE_0002_0000_0006);
      u_dram_be.preload_write(40'h0_f000_0878, 64'hC0DE_0002_0000_0007);
      u_dram_be.preload_write(40'h0_f000_0880, 64'hC0DE_0003_0000_0000);
      u_dram_be.preload_write(40'h0_f000_0888, 64'hC0DE_0003_0000_0001);
      u_dram_be.preload_write(40'h0_f000_0890, 64'hC0DE_0003_0000_0002);
      u_dram_be.preload_write(40'h0_f000_0898, 64'hC0DE_0003_0000_0003);
      u_dram_be.preload_write(40'h0_f000_08a0, 64'hC0DE_0003_0000_0004);
      u_dram_be.preload_write(40'h0_f000_08a8, 64'hC0DE_0003_0000_0005);
      u_dram_be.preload_write(40'h0_f000_08b0, 64'hC0DE_0003_0000_0006);
      u_dram_be.preload_write(40'h0_f000_08b8, 64'hC0DE_0003_0000_0007);
      u_dram_be.mem_flip_all(40'h0_f000_0800, 32'h0000_0001);
      u_dram_be.mem_flip_all(40'h0_f000_0840, 32'h0000_0003);
      u_dram_be.mem_flip_all(40'h0_f000_0880, 32'h0000_0001);
      $display("[cmp_top_env] RAS: victim lines preloaded full-line + ECC-inconsistent bits injected (CE@800 UE@840 NEG@880)");
    end

    u_dram_be.read64(2'd0, 40'h0f0000000, chk64);
    $display("[cmp_top_env] preload check ram[0f0000000] = %h", chk64);
`ifdef RTL_IOBDG
    begin : spi_rom_preload_chk
      reg [63:0] romchk;
      // reset vector ff_f000_0020 lands at red index 4 (offset 0x20/8)
      romchk = u_spi_rom.mem[4];
      $display("[cmp_top_env] preload check spi_rom[reset vec] = %h", romchk);
    end
`endif
    if (boot_image_words == 0) begin
      // No image: the proven mini program at the reset PC (0xfffff0000020).
      //   sethi %hi(0xdeadb000),%g1 / or %g1,0x123,%g1 / ta 0x40 / ba . / nop
      image_preload_write(40'hff_fff0_0020, 64'h0337_AB6C_8210_6123);
      image_preload_write(40'hff_fff0_0028, 64'h91D0_2040_1080_0000);
      image_preload_write(40'hff_fff0_0030, 64'h0100_0000_0100_0000);
      $display("[cmp_top_env] boot image: built-in mini program");
    end
    // From here on the core owns the cached array: only dram_l2mem write
    // transactions may change it.
    bench_armed = 1'b1;
  end

  wire tb_lsu_on = $test$plusargs("tb_lsu_protocol") ? 1'b1 : 1'b0;

  reg [7:0]   lcpx_req;
  reg [144:0] lcpx_data;
  reg [144:0] lcpx_stage;
  reg [1:0]   lcpx_outst;
  initial begin
    lcpx_req   = 8'b0;
    lcpx_data  = 145'b0;
    lcpx_stage = 145'b0;
    lcpx_outst = 2'd0;
  end

  reg        st_pend;
  reg [39:0] st_pa;
  reg [63:0] st_data;
  reg [1:0]  st_thr;
  reg [1:0]  st_p;
  reg [2:0]  st_sz;
  initial begin
    st_pend = 1'b0; st_pa = 40'b0; st_data = 64'b0; st_thr = 2'b0; st_p = 2'b0;
  end

  // Verdict accumulator: each thread's good-trap store is a one-hot TID in
  // the low word, so OR the stores instead of letting the last writer win.
  // R11: 8 bits wide - one per global thread {cpuid[2:0],tid[1:0]}.  The
  // boot shim's verdict store now carries the full 5-bit one-hot; for
  // single-core diags the upper nibble simply stays zero and the verdict
  // comparison is bitwise-identical to the old 4-bit one.
  reg [7:0]  seen_thr_mask;
  reg [31:0] fail_code;
  reg        diag_done;
  initial begin
    seen_thr_mask = 8'b0; fail_code = 32'b0; diag_done = 1'b0;
  end

  // L2-owned stores: snoop the sctag px2 packet and hand it to the main
  // loop, which records + ST_ACKs it once the CPX bus is free.
  reg l2st_q;
  // st_pend is the hand-off flag for the +oldserve loop ONLY.  In the
  // default (non-oldserve) responder the store is recorded directly in the
  // capture block below (boot_store_record there handles the verdict word,
  // mmio shadow and scoreboard).  Latching st_pend here in that mode leaves
  // it set forever - nothing clears it outside +oldserve - which then
  // disables this capture and boot_bus_hold for the rest of the run.  Gate
  // the latch on +oldserve so the default path keeps st_pend clear.
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if (cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_VLD] !== 1'b1)
      l2st_q <= 1'b0;
    if ($test$plusargs("oldserve") &&
        !$test$plusargs("real_cpx") && !st_pend && !l2st_q &&
        cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_VLD] === 1'b1 &&
        (cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_RQ_HI:`PCX_RQ_LO] == 5'b00001 ||
         cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_RQ_HI:`PCX_RQ_LO] == 5'b00111)) begin
      l2st_q <= 1'b1;
      st_pend = 1'b1;
      st_pa   = cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_AD_HI:`PCX_AD_LO];
      st_data = cmp_top.iop.sctag0.pcx_sctag_data_px2[63:0];
      st_thr  = cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_TH_HI:`PCX_TH_LO];
      st_p    = cmp_top.iop.sctag0.pcx_sctag_data_px2[108:107];
      st_sz   = cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_SZ_HI:`PCX_SZ_LO];
    end
  end

  task boot_bus_hold;
    integer k;
    begin
      for (k = 0; k < 8; k = k + 1) begin
        @(posedge cmp_top.iop.cmp_gclk);
        if ($test$plusargs("oldserve") &&
            !st_pend && cmp_top.iop.pcx_iob_data_rdy_px2 &&
            cmp_top.iop.pcx_iob_data_px2[123] &&
            (cmp_top.iop.pcx_iob_data_px2[122:118] == 5'b00001 ||
             cmp_top.iop.pcx_iob_data_px2[122:118] == 5'b00111)) begin
          st_pend = 1'b1;
          st_pa   = cmp_top.iop.pcx_iob_data_px2[103:64];
          st_data = cmp_top.iop.pcx_iob_data_px2[63:0];
          st_thr  = cmp_top.iop.pcx_iob_data_px2[`PCX_TH_HI:`PCX_TH_LO];
          st_p    = cmp_top.iop.pcx_iob_data_px2[108:107];
          st_sz   = cmp_top.iop.pcx_iob_data_px2[`PCX_SZ_HI:`PCX_SZ_LO];
        end
      end
    end
  endtask

  task boot_store_record;
    input [39:0] pa;
    input [63:0] data;
    input [1:0]  thr;
    input [2:0]  sz;             // PCX size: 0=1B 1=2B 2=4B 3=8B
    begin
      $display("[cmp_top_env] BOOT store at %0t pa=%h data=%h thr=%b sz=%0d",
               $time, pa, data, thr, sz);
      // No back door into memory: observed stores only update the shadow
      // that models an IO device, and only when the bench is the responder
      // for that address.  A cacheable store tells the bench nothing about
      // the L2 line, which reaches memory through writeback alone.
      if (!realmem_mode || pa[39])
        mmio_shadow_write(pa, data, sz);
      else
        scb_record(pa, data, sz);   // observe only: the L2 line is untouched
      // OS platform device page (C6): side effects in addition to the
      // shadow write.  The shadow write itself is harmless device-memory
      // state and keeps mmio byte-merge observability.
      if (pa[39:12] == OSDEV_PAGE)
        osdev_store(pa, data);
      // Standard T1 diag verdict word (same convention as port/tb/tb_diag.v):
      // one-hot TID in the low 32 bits, fail code in the upper 32 bits
      // (zero => good trap).
      if (pa[39:0] == 40'hff_f002_0000) begin
        seen_thr_mask = seen_thr_mask | data[31:0];
        if (data[63:32] != 32'h0) fail_code = fail_code | data[63:32];
        $display("[cmp_top_env] DIAG %0s: thread_status_mem=%h (seen=%b)",
                 (data[63:32] == 32'h0) ? "PASS" : "FAIL", data, seen_thr_mask);
      end
    end
  endtask

  localparam [144:0] POR_RST_PKT_T0 =
      145'h1700000000000000000000000000000010001;

  // Threads started by the POR sequence (+threads=N, default 1).
  integer por_threads;
  initial begin
    por_threads = 1;
    if ($value$plusargs("threads=%d", por_threads)) ;
`ifdef RTL_SPARC1
    // R11: 8 global threads over 2 cores (t0-3 core0, t4-7 core1).
    if (por_threads > 8) por_threads = 8;
`else
    if (por_threads > 4) por_threads = 4;
`endif
    if (por_threads < 1) por_threads = 1;
  end

  reg por_busy;
  initial por_busy = 1'b1;

`ifndef RTL_IOBDG

  //======================================================================
  // JBus/IO-bridge BOOT RESPONDER (no-iobdg build).
  // The sparc0 reset fetch is an UNCACHED IMISS to PCX dest 4 (FP/IO
  // bridge) -> answered over the JBus by a ROM in the real system.  With
  // iobdg absent nothing answers and thread0 hangs in THRFSM_WAIT.  This
  // responder plays i2c_fdp: watch the ccx "iob" PCX request and return an
  // IFILL_RET CPX packet carrying a "ba ." self-loop, so the core executes
  // a deterministic loop the monitor can trap on.
  //======================================================================
  wire [7:0]   boot_cpx_req;
  wire [144:0] boot_cpx_data;
  wire         boot_pcx_stall;

  // Diagnostic-only instantiation (its outputs are not wired into the DUT;
  // the actual boot return is injected at sparc0.cpx_spc_data_cx2 below).
  // Kept behind BOOT_RESP_DBG so the default build stays identical to the
  // proven-good one.  jbus_boot_resp.v remains the reference implementation
  // for a future real iobdg/JBus path.
`ifdef BOOT_RESP_DBG
  jbus_boot_resp u_boot_resp (
    .clk         (cmp_top.iop.cmp_gclk),
    .rst_l       (cmp_top.iop.cmp_grst_out_l),
    .pcx_req     (cmp_top.iop.pcx_iob_data_px2),
    .pcx_req_rdy (cmp_top.iop.pcx_iob_data_rdy_px2),
    .cpx_req     (boot_cpx_req),
    .cpx_data    (boot_cpx_data),
    .pcx_stall   (boot_pcx_stall)
  );
`endif

  // iob_cpx_* are ALSO driven by the v_m_help/repeater instance in iop.v, so
  // forcing them dynamically made the sim oscillate at grst release.  Instead
  // we park them as constants (the known-good config) and deliver the boot
  // return at the sparc0 CPX input - the SAME injection point already proven
  // not to hang - but carrying real IFILL_RET data when a request appears.
  // +tb_lsu_protocol drives the real CCX CPX source-4 port instead of the
  // direct force at sparc0.cpx_spc_data_cx2.  In that mode leave
  // ccx.cpx.io_cpx_* free for the responder's continuous assign.
  wire [7:0]   proto_cpx_req;
  wire [144:0] proto_cpx_data;
  wire         proto_pcx_stall;

  initial begin

  end
  // P0-1: PCX backpressure for the IOB destination.  iob_pcx_stall_pq has
  // no driver in this build (v_m_help sits inside `ifdef
  // DO_NOT_DEFINE_VERILOG_MODE_EXPAND, iobdg inside `ifdef RTL_IOBDG, and
  // the ccx_iob rpt instances only read it), so a bench assign is a
  // single-owner drive.  iverilog cannot force an expression RHS (the
  // value freezes at execution - measured), so the responder's computed
  // stall crosses this plain assign; the old unconditional force is gone
  // because a force would override the assign and pin the stall low.
  // R13 history: the legacy drain ring was 8 entries deep then and
  // q_push2 had no full check.  The first heavy legacy traffic (R13:
  // 8 polling threads + exit-store burst) overran it - q_cnt reached
  // 9, the tail wrapped onto the head, and the receivers' outstanding
  // IFILL_RETs were overwritten before they could pop (probe v17:
  // fill word 80a52000 never presented at the core).  The threads then
  // parked in THRFSM_WAIT with wm_imiss, which architecturally masks
  // the hypervisor-interrupt wake (sparc_ifu_swl.v:946) - the reason
  // no amount of transport/guard tuning ever produced a tt 0x60 trap.
  // The proto responder never hits this because it credit-stalls the
  // PCX; legacy now does the same.  Threshold 4 leaves four slots:
  // two for the CCX stall latency and two for a same-cycle double
  // grant from both cores' PCX ports.
  // NOTE: deliberately NO legacy PCX stall.  Probe v18 proved the
  // core does not hold an IFILL request across a stalled grant: the
  // request is presented once, displaced by any competing packet, and
  // never re-presented - a permanent wm_imiss wedge.  Overflow safety
  // comes from ring depth below, not backpressure.
  assign cmp_top.iop.iob_pcx_stall_pq = tb_lsu_on ? proto_pcx_stall : 1'b0;

  // P0-2 responder split: the protocol responder runs ONLY in
  // +tb_lsu_protocol mode.  Its whole body sits in the reset-else branch,
  // so holding rst_l low makes it fully inert otherwise.  (Measured before
  // this gate: in legacy mode it still captured iob-dest requests, its TX
  // side never saw a grant, and it spammed "[TBPROTO] ERROR fifo full"
  // 58-304 times per default-mode run.)
  // R11: POR packets for the proto responder's priority injector.
  // Bit gth set = thread gth needs its POR reset packet delivered as real
  // arbitrated CPX traffic.  Never set in single-core runs (the injector
  // is dormant and timing-identical); dual-core uses it because the
  // direct force-overdrive injection provably kills in-flight responses
  // on a core whose earlier threads are already fetching.
  reg [7:0] por_pend_proto;
  initial por_pend_proto = 8'b0;

  tb_lsu_protocol u_tb_lsu_protocol (
    .clk        (cmp_top.iop.cmp_gclk),
    .rst_l      (tb_lsu_on ? cmp_top.iop.cmp_grst_out_l : 1'b0),
    .por_pend   (por_pend_proto),
    .pcx_req    (cmp_top.iop.pcx_iob_data_px2[123:0]),
    .pcx_req_rdy(cmp_top.iop.pcx_iob_data_rdy_px2),
    .pcx_stall  (proto_pcx_stall),
    .cpx_req    (proto_cpx_req),
    .cpx_data   (proto_cpx_data),
    .cpx_grant  (cmp_top.iop.cpx_iob_grant_cx2[7:0])
  );
  // Drive the CCX arbiter's IOB source directly (single owner).  When the
  // mode is off the initial force above owns the net, so gate the assign.
  // Drive the CCX arbiter IOB source directly.  Driving iop.iob_cpx_*
  // oscillates (v_m_help repeater co-drives it), so use the downstream
  // ccx.cpx.io_cpx_* ports which have a single owner in this mode.
  assign cmp_top.iop.ccx.cpx.io_cpx_req_cq  = tb_lsu_on ? proto_cpx_req  : lcpx_req;
  assign cmp_top.iop.ccx.cpx.io_cpx_data_ca = tb_lsu_on ? proto_cpx_data : lcpx_data;

  //======================================================================
  // ROOT X-FIX for pcx_io_data_rdy_px2 = X after the first boot fetch.
  //
  // iobdg is not compiled, so iop.v:3227 (`ifdef RTL_IOBDG) leaves the whole
  // UCB/JTAG debug-init port with ZERO DRIVERS (pure HiZ):
  //   iop.iob_clsp_vld / iob_clsp_data / iob_clsp_stall
  //     -> ctu_clsp.u_ctu_clsp_ucb (ucb_noflow -> ucb_bus_in) captures HiZ
  //        -> ucb_clsp_rd_req_vld = X, ucb_clsp_addr_in = z
  //        -> clsp_dbg_init_sel = X      (ctu_clsp_creg.v:642)
  //        -> dbginit_1sht = X           (ctu_clsp_creg.v:923)
  //        -> shadreg.cmp_dbginit_cl_l -> ctu_clsp_cmpgif.u_cmp_dbginit_l.q
  //        -> cmp_gdbginit_out_l = X
  //        -> rpt_cmp_gdbginit_l_c3 -> ccx_gdbginit_l = X
  //        -> ccx.rst_l_buf1_middle = X
  //        -> ccx_arbctl.ff_rstl latches X as ccx_reset_l_d1
  //        -> ccx_arbdp.v:564-565 gates grant_a -> ccx_dest_data_rdy_a = X
  //        -> arb4.dff_ccx_com_dr -> pcx_io_data_rdy_px2 = X.
  // That single X takes out ALL FIVE ccx arbiters, so the IMISS is never
  // acknowledged (only one fetch ever issues).
  //
  // NOTE: slamming the downstream rdy/data flops does NOT work (measured:
  // 0 fetches) - rdy=1 legitimately means "data present", and pcx_databuf_pa
  // is a pass-through.  The fix must be at this zero-driver source.
  // These nets have no driver in this build, so force is safe (no
  // multiple-driver hang, unlike iob_cpx_*).  Hold permanently.
  // Oracle-measured: BOOT imiss served 1 -> 1350 (every PC 0x20..0xd3c),
  // pcx_io_data_rdy_px2 X samples 165 -> 0, thr0_state cycles 05<->19.
  //======================================================================
  initial begin
    force cmp_top.iop.iob_clsp_vld   = 1'b0;
    force cmp_top.iop.iob_clsp_data  = 4'b0;
    force cmp_top.iop.iob_clsp_stall = 1'b0;
  end

  //======================================================================
  // ISSUE A trigger (NO-iobdg build only): emulate the missing iobdg
  // "first thread reset" CPX packet (iobdg_ctrl.v:1050-1077 firstthr_int).
  // With -DRTL_IOBDG the real iobdg generates firstthr_int itself, so this
  // injection (and its CPX parking hack) must NOT run.
  // VLD=1, RQ=INT_RET(0111), type=IOB_RESET(01), cputhread=core0/thr0,
  // vector=1 (POR).
  //======================================================================
  //======================================================================
  // BOOT responder helpers.
  //
  // A store offered by the core while an IFILL_RET/LOAD_RET is being consumed
  // must not be lost: the PCX IOB port lets the store path present an
  // independent request during that window (measured: the diag's final
  // thread_status_mem `stx` landed inside the 8-cycle response hold and was
  // dropped - 133 IOB requests vs 132 IMISS, no "unhandled").  `boot_bus_hold`
  // keeps the response stable while sniffing for such a store, and the main
  // loop records+acks it once the bus is free.
  //======================================================================





  task boot_store_ack;
    input [1:0] thr;
    input [1:0] pkt_id;
    reg [144:0] pkt;
    begin
      pkt = 145'b0;
      pkt[`CPX_VLD]= 1'b1;        // CPX_VLD
      pkt[143:140] = 4'b0100;     // ST_ACK
      pkt[`CPX_TH_HI:`CPX_TH_LO] = thr;
      pkt[131:130] = pkt_id;      // echo the store packet id
      if (!tb_lsu_on) begin
        force cmp_top.iop.sparc0.cpx_spc_data_cx2     = pkt;
        force cmp_top.iop.sparc0.cpx_spc_data_rdy_cx2 = 1'b1;
        repeat (8) @(posedge cmp_top.iop.cmp_gclk);
        if ($test$plusargs("real_cpx")) release cmp_top.iop.sparc0.cpx_spc_data_cx2;
        else force cmp_top.iop.sparc0.cpx_spc_data_cx2     = 145'b0;
        if ($test$plusargs("real_cpx")) release cmp_top.iop.sparc0.cpx_spc_data_rdy_cx2;
        else force cmp_top.iop.sparc0.cpx_spc_data_rdy_cx2 = 1'b0;
      end
    end
  endtask


  // The POR reset packet is decoded per thread (tlu_tcl.v:1897-1903:
  // por_rstint_g[thr] = (rstid_g == POR) & thread<thr>_rsel_g), so one
  // packet per thread brings all of them out of reset.

  task por_reset_one;
    input [4:0] gth;        // R11: global thread id {cpuid[2:0],tid[1:0]};
                            // bit2 selects the core (0/1), low bits the strand
    reg [144:0] pkt;
    begin
      pkt = POR_RST_PKT_T0;
      // The reset/interrupt packet carries its target thread in the INT
      // packet field thr[4:0] = cpx[12:8] ({cpuid[2:0], tid[1:0]}), not in
      // CPX_TH: see tlu.h INT_THR_HI/LO and sparc_tlu_intdp.v:239-243.
      pkt[12:8] = gth[4:0];
`ifdef RTL_SPARC1
      if (tb_lsu_on) begin
        // Dual-core proto: hand the packet to the responder's priority
        // injector (real arbitrated CPX traffic).  Fire-and-forget: the
        // CCX muxing can never overlap two packets on the core input, so
        // the delivery ordering against in-flight boot responses is
        // exactly what real hardware would do.  The force path below is
        // the documented collision: an injection window overlapping the
        // response TX of an ALREADY-FETCHING thread of the same core
        // suppresses that response at the core input and wedges the
        // thread forever (t4 wedged at t=4752500 in the first dual-core
        // boot: its response TX landed inside the t5 force window).
        por_pend_proto[gth[2:0]] = 1'b1;
      end else if (!tb_lsu_on) begin
        // Dual-core legacy: the queue drain is the legacy responder's
        // equivalent of arbitrated traffic - it forces ONLY onto an idle
        // core input (q_idle_ct >= 4 consecutive idle cycles) clear of
        // the L2/shadow gates, so queued POR packets inherit that safety.
        // Depth accounting: 8 POR pushes fit the depth-8 ring and threads
        // cannot produce responder traffic before their own delivery.
        q_push2(pkt, gth[2]);
      end else if (gth[2]) begin
        force cmp_top.iop.sparc1.cpx_spc_data_cx2     = pkt;
        force cmp_top.iop.sparc1.cpx_spc_data_rdy_cx2 = 1'b1;
        repeat (3) @(posedge cmp_top.iop.cmp_gclk);
        if ($test$plusargs("real_cpx") || tb_lsu_on) release cmp_top.iop.sparc1.cpx_spc_data_cx2;
        else force cmp_top.iop.sparc1.cpx_spc_data_cx2     = 145'b0;
        if ($test$plusargs("real_cpx") || tb_lsu_on) release cmp_top.iop.sparc1.cpx_spc_data_rdy_cx2;
        else force cmp_top.iop.sparc1.cpx_spc_data_rdy_cx2 = 1'b0;
      end else
`endif
`ifndef RTL_SPARC1
      // R13 rewrite: single-core LEGACY POR goes through the drain
      // queue (IOB TX engine) like dual-core.  The historical force
      // path below left a PERMANENT force-zero on the core CPX input
      // that only the old drain force-injector overwrote; with force
      // injection removed the input would clamp to 0 forever
      // (mem_img_legacy wedged on the first fetch this way).  Proto
      // single-core keeps the force+release path untouched: those
      // lanes are frozen byte-exact baselines.
      if (!tb_lsu_on) begin
        q_push2(pkt, 1'b0);
      end else
`endif
      begin
        force cmp_top.iop.sparc0.cpx_spc_data_cx2     = pkt;
        force cmp_top.iop.sparc0.cpx_spc_data_rdy_cx2 = 1'b1;
        repeat (3) @(posedge cmp_top.iop.cmp_gclk);
        // Park the core CPX input so it does not see a stale packet.
        // In tb_lsu_protocol mode the force must be RELEASED (like +real_cpx):
        // the tb responder drives the CCX IOB source-4 port, and a parked force
        // here permanently disconnects the real ccx_spc_rpt0 driver from the
        // core CPX input, so no post-POR packet can ever reach sparc0.
        if ($test$plusargs("real_cpx") || tb_lsu_on) release cmp_top.iop.sparc0.cpx_spc_data_cx2;
        else force cmp_top.iop.sparc0.cpx_spc_data_cx2     = 145'b0;
        if ($test$plusargs("real_cpx") || tb_lsu_on) release cmp_top.iop.sparc0.cpx_spc_data_rdy_cx2;
        else force cmp_top.iop.sparc0.cpx_spc_data_rdy_cx2 = 1'b0;
      end
      $display("[cmp_top_env] POR reset packet injected for thread %0d at %0t",
               gth, $time);
      repeat (8) @(posedge cmp_top.iop.cmp_gclk);         // keep packets apart
    end
  endtask

  initial begin : por_reset_all
    integer t;
    while (cmp_top.iop.cmp_grst_out_l !== 1'b1) @(posedge cmp_top.iop.cmp_gclk);
    repeat (128) @(posedge cmp_top.iop.cmp_gclk);          // ~128 ns
    while (!$test$plusargs("oldserve") && (q_hold != 4'd0 || q_cnt != 4'd0))
      @(posedge cmp_top.iop.cmp_gclk);                     // responder idle
    for (t = 0; t < por_threads; t = t + 1)
      por_reset_one(t);
    por_busy = 1'b0;

    //------------------------------------------------------------------
    // BOOT ROM SERVING: the reset fetch (and every subsequent fetch) is an
    // UNCACHED 4B IMISS to the IO bridge (dest 4) - it can never hit the I$
    // or the MIL (ifqctl.v:763/791/1160-1166), so each instruction comes as
    // its own IMISS.  We answer at the sparc0 CPX input with CPX_IF4B=1
    // (one instruction, goes straight to the TIR) carrying a real mini
    // program, so actual SPARC instructions execute.
    //------------------------------------------------------------------

    begin : boot_fetch_serve
      integer guard;
      reg [144:0] ifill_pkt;
      reg [39:0] pc_pa;
      reg [1:0]  req_thr;
      reg [1:0]  lane;
      reg [4:0]  rqtype;
      reg        l2st_q;
      reg [39:0] l2pa;
      reg [63:0] l2dat;
      reg [1:0]  l2thr, l2pid;
      if (!$test$plusargs("oldserve")) begin
        // non-blocking queue responder (default; +oldserve reverts)
        repeat (2000000) @(posedge cmp_top.iop.cmp_gclk);
      end else
      for (guard = 0; guard < 2000000; guard = guard + 1) begin
        @(posedge cmp_top.iop.cmp_gclk);
        if (cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_VLD] !== 1'b1)
          l2st_q = 1'b0;
        if (st_pend) begin
          // A store that arrived while we were holding a fetch/load
          // response.  Record and ack it now that the bus is free.
          boot_store_record(st_pa, st_data, st_thr, st_sz);
          boot_store_ack(st_thr, st_p);
          st_pend = 1'b0;
        end else if (cmp_top.iop.pcx_iob_data_rdy_px2 &&
            cmp_top.iop.pcx_iob_data_px2[123]) begin
          rqtype  = cmp_top.iop.pcx_iob_data_px2[122:118];
          pc_pa   = cmp_top.iop.pcx_iob_data_px2[103:64];
          req_thr = cmp_top.iop.pcx_iob_data_px2[`PCX_TH_HI:`PCX_TH_LO];
          lane    = cmp_top.iop.pcx_iob_data_px2[66:65];  // PA[3:2]

          if (rqtype == 5'b10000) begin
          // IMISS.  The IFU consumes data[lane] where lane = PA[3:2]
          // (ifqdp.v:309 stores imiss_paddr[39:2]; ifqdp.v:424
          // ifd_ifc_instoffsetN = mil_entryN[3:2]; ifqctl.v:944-947 selects
          // the 16B lane).  Pad the other lanes with nops and place this
          // PA's instruction in the lane the IFU will actually read.
          $display("[cmp_top_env] BOOT imiss at %0t pc=%h thr=%b lane=%0d",
                   $time, pc_pa, req_thr, lane);
          ifill_pkt = 145'b0;
          ifill_pkt[`CPX_VLD]  = 1'b1;        // CPX_VLD
          ifill_pkt[143:140]   = 4'b0001;     // IFILL_RET
          ifill_pkt[`CPX_NC]   = 1'b1;        // CPX_NC
          ifill_pkt[`CPX_TH_HI:`CPX_TH_LO]   = req_thr;     // CPX_TH (echo)
          ifill_pkt[`CPX_IF4B]= 1'b1;        // CPX_IF4B (one 4B instr)
          ifill_pkt[127:96]    = 32'h0100_0000;   // nop
          ifill_pkt[95:64]     = 32'h0100_0000;   // nop
          ifill_pkt[63:32]     = 32'h0100_0000;   // nop
          ifill_pkt[31:0]      = 32'h0100_0000;   // nop
          case (pc_pa[3:2])
            2'd0: ifill_pkt[127:96] = boot_prog_word(pc_pa);
            2'd1: ifill_pkt[95:64]  = boot_prog_word(pc_pa);
            2'd2: ifill_pkt[63:32]  = boot_prog_word(pc_pa);
            2'd3: ifill_pkt[31:0]   = boot_prog_word(pc_pa);
          endcase
          force cmp_top.iop.sparc0.cpx_spc_data_cx2     = ifill_pkt;
          force cmp_top.iop.sparc0.cpx_spc_data_rdy_cx2 = 1'b1;
          boot_bus_hold;
          if ($test$plusargs("real_cpx")) release cmp_top.iop.sparc0.cpx_spc_data_cx2;
      else force cmp_top.iop.sparc0.cpx_spc_data_cx2     = 145'b0;
          if ($test$plusargs("real_cpx")) release cmp_top.iop.sparc0.cpx_spc_data_rdy_cx2;
      else force cmp_top.iop.sparc0.cpx_spc_data_rdy_cx2 = 1'b0;
          $display("[cmp_top_env] BOOT IFILL_RET delivered at %0t (thr=%b)",
                   $time, req_thr);
          // Keep serving: every fetch is a fresh uncached IMISS.
          end else if (rqtype == 5'b00000) begin
           // LOAD: the boot harness reads %asr26 (halt/thread id).  Return
           // the image word so rd %asr26, T_RD_THID and the halt loop see a
           // clean value.
           $display("[cmp_top_env] BOOT load at %0t pa=%h thr=%b",
                    $time, pc_pa, req_thr);
           ifill_pkt = 145'b0;
           ifill_pkt[`CPX_VLD]= 1'b1;        // CPX_VLD
           ifill_pkt[143:140] = 4'b0000;     // LOAD_RET
           ifill_pkt[`CPX_NC] = 1'b1;        // CPX_NC
           ifill_pkt[`CPX_TH_HI:`CPX_TH_LO] = req_thr;
           ifill_pkt[63:0]    = boot_mem_read(pc_pa);
           force cmp_top.iop.sparc0.cpx_spc_data_cx2     = ifill_pkt;
           force cmp_top.iop.sparc0.cpx_spc_data_rdy_cx2 = 1'b1;
           boot_bus_hold;
           if ($test$plusargs("real_cpx")) release cmp_top.iop.sparc0.cpx_spc_data_cx2;
      else force cmp_top.iop.sparc0.cpx_spc_data_cx2     = 145'b0;
           if ($test$plusargs("real_cpx")) release cmp_top.iop.sparc0.cpx_spc_data_rdy_cx2;
      else force cmp_top.iop.sparc0.cpx_spc_data_rdy_cx2 = 1'b0;
          end else if (rqtype == 5'b00001 || rqtype == 5'b00111) begin
           // STORE / STQ: record it (thread_status_mem is the diag verdict)
           // and ack so the store buffer drains.
           boot_store_record(pc_pa, cmp_top.iop.pcx_iob_data_px2[63:0], req_thr,
                             cmp_top.iop.pcx_iob_data_px2[`PCX_SZ_HI:`PCX_SZ_LO]);
           boot_store_ack(req_thr, cmp_top.iop.pcx_iob_data_px2[108:107]);
          end else begin
           $display("[cmp_top_env] BOOT unhandled rq=%b pa=%h at %0t",
                    rqtype, pc_pa, $time);
          end
        end
      end
      $display("[cmp_top_env] WARNING: no iob PCX boot fetch seen");
    end
  end
`endif

  // Multi-thread verdict: PASS once every started thread has reported a
  // good trap (one-hot OR'ed in seen_thr_mask); FAIL as soon as any thread
  // reports a fail code.
  wire [7:0] exp_thr_mask = (8'd1 << por_threads) - 8'd1;
  reg  finish_on_diag;
  reg  finish_done = 1'b0;
  reg  scb_summed  = 1'b0;
  reg  scb_stbchk  = 1'b0;
  // R2-P0-3: the verdict is not the end of the transaction stream -
  // write-backs can still be in flight when the last thread reports.
  // R4-P0-2: a FIXED drain window cannot tell "drained" from
  // "wedged": it under-waits when the stream outlives the window and
  // hands a hung run the same clean summary as a quiesced one.  The
  // summary now waits for true system quiescence instead:
  //   +scb_quiet=N (default 512): N consecutive quiet cycles after
  //     diag_done, where a quiet cycle has no PCX packet on the bus or
  //     committing, no be_wb_vld write-back event, no ST_ACK in flight
  //     (st_ack_busy) and nothing pending in either responder
  //     (protocol: tb_lsu_protocol rcnt/outstanding; legacy:
  //     q_cnt/q_hold; the inactive one reads 0).
  //   +scb_drain=N (default 2048): TIMEOUT on that wait.  A run that
  //     never quiesces prints DRAIN TIMEOUT and fails - CMP_ERR_RE
  //     carries the pattern, so broken runs are red, not summarized.
  // arch-4.1 microstate capture: per-sctag miss-buffer dump.  The
  // capture list separates the CAS-deadlock hypotheses (recon,
  // sctag_mbctl.v / sctag_arbctl.v):
  //   saturation-skip:  valid=ffff, count>=16, write_ptr=0 (the
  //     insertion wrote no slot yet mb_count incremented - sim check
  //     at sctag_mbctl.v:864-874 may also print).
  //   mispair deadlock: a CAS2 entry valid with l2_ready=0 and
  //     ctrue=0 forever - the fixed-delay wakeup named the wrong
  //     slot (sctag_mbctl.v:1944-2026).
  //   aliased ctrue:    cas_rdy hit a slot that is not the paired
  //     CAS2 - ctrue set on an unrelated entry.
  //   wbb backpressure: dram fills pending, dram_ready entries
  //     waiting on writeback acks.
  // Called on the DRAIN TIMEOUT path and on the WATCHDOG path (a
  // hard wedge starves the verdict, so drain never starts there).
  task mbstate_dump;
    begin
      $display("[cmp_top_env] MBSTATE sctag0 t=%0t valid=%h ctrue=%h l2rdy=%h dramrdy=%h count=%0d wptr=%h young=%h idxfull=%b mbfull=%b",
               $time,
               cmp_top.iop.sctag0.mbctl.mb_valid, cmp_top.iop.sctag0.mbctl.mb_ctrue,
               cmp_top.iop.sctag0.mbctl.mb_l2_ready, cmp_top.iop.sctag0.mbctl.mb_dram_ready,
               cmp_top.iop.sctag0.mbctl.mb_count_c4, cmp_top.iop.sctag0.mbctl.mb_write_ptr_c2,
               cmp_top.iop.sctag0.mbctl.mb_young, cmp_top.iop.sctag0.mbctl.mb_idx_count_full_c4,
               cmp_top.iop.sctag0.arbctl.mbfull_px2);
      $display("[cmp_top_env] MBSTATE sctag1 t=%0t valid=%h ctrue=%h l2rdy=%h dramrdy=%h count=%0d wptr=%h young=%h idxfull=%b mbfull=%b",
               $time,
               cmp_top.iop.sctag1.mbctl.mb_valid, cmp_top.iop.sctag1.mbctl.mb_ctrue,
               cmp_top.iop.sctag1.mbctl.mb_l2_ready, cmp_top.iop.sctag1.mbctl.mb_dram_ready,
               cmp_top.iop.sctag1.mbctl.mb_count_c4, cmp_top.iop.sctag1.mbctl.mb_write_ptr_c2,
               cmp_top.iop.sctag1.mbctl.mb_young, cmp_top.iop.sctag1.mbctl.mb_idx_count_full_c4,
               cmp_top.iop.sctag1.arbctl.mbfull_px2);
      $display("[cmp_top_env] MBSTATE sctag2 t=%0t valid=%h ctrue=%h l2rdy=%h dramrdy=%h count=%0d wptr=%h young=%h idxfull=%b mbfull=%b",
               $time,
               cmp_top.iop.sctag2.mbctl.mb_valid, cmp_top.iop.sctag2.mbctl.mb_ctrue,
               cmp_top.iop.sctag2.mbctl.mb_l2_ready, cmp_top.iop.sctag2.mbctl.mb_dram_ready,
               cmp_top.iop.sctag2.mbctl.mb_count_c4, cmp_top.iop.sctag2.mbctl.mb_write_ptr_c2,
               cmp_top.iop.sctag2.mbctl.mb_young, cmp_top.iop.sctag2.mbctl.mb_idx_count_full_c4,
               cmp_top.iop.sctag2.arbctl.mbfull_px2);
      $display("[cmp_top_env] MBSTATE sctag3 t=%0t valid=%h ctrue=%h l2rdy=%h dramrdy=%h count=%0d wptr=%h young=%h idxfull=%b mbfull=%b",
               $time,
               cmp_top.iop.sctag3.mbctl.mb_valid, cmp_top.iop.sctag3.mbctl.mb_ctrue,
               cmp_top.iop.sctag3.mbctl.mb_l2_ready, cmp_top.iop.sctag3.mbctl.mb_dram_ready,
               cmp_top.iop.sctag3.mbctl.mb_count_c4, cmp_top.iop.sctag3.mbctl.mb_write_ptr_c2,
               cmp_top.iop.sctag3.mbctl.mb_young, cmp_top.iop.sctag3.mbctl.mb_idx_count_full_c4,
               cmp_top.iop.sctag3.arbctl.mbfull_px2);
    end
  endtask

  // ------------------------------------------------------------------
  // arch-4.1 PCX/CPX event tap (+pcx_cpx_tap).  Post-mortem occupancy
  // cannot convict a LOSS mechanism - the microstate at WATCHDOG time
  // reads fully idle whether the lost completion was a CAS pairing or
  // a plain fill.  The tap logs every PCX grant (request accepted
  // onto the crossbar) and every CPX delivery toward each core with
  // type/thread/address, so the wedge log tail shows the last request
  // class that never saw its response.  Measured interface facts:
  //   PCX: the valid line drops ON the grant cycle, so the packet
  //     must be captured while vld=1 (pk_hold style) and logged when
  //     the grant arrives.  spc data bus is active-high.
  //   CPX: cpx_datacx2_ff inverts the latched bus (upstream muxes
  //     pre-invert), data_rdy_cx2 is the per-packet validity strobe,
  //     and at rdy=1 the RAW bus carries the true packet positive
  //     (matches verif/env/cmp/cmp_pcxandcpx.v decoding).  Encoding
  //     (iop.h): PCX rq 0=LOAD 1=STORE 2=CAS1 3=CAS2 4=STRLOAD
  //     5=STRST 6=SWAP 7=STQ 10=IFILL(hex); CPX rt 0=LOAD_RET
  //     1=IFILL_RET 3=INV/EVICT 4=ST_ACK.
  // ------------------------------------------------------------------
  reg pcx_cpx_tap;
  initial pcx_cpx_tap = $test$plusargs("pcx_cpx_tap") ? 1'b1 : 1'b0;
  // FIFO capture: CAS1/CAS2 valid windows overlap (the atom bit
  // presents CAS2 immediately after CAS1), so a single capture
  // register mislabels the pair.  Push on vld, pop on grant - PCX
  // requests are per-source in-order.  Depth 4 covers the measured
  // overlap; overflow prints once instead of mislabeling silently.
  reg [`PCX_WIDTH-1:0] tap_q0 [0:3];
  reg [`PCX_WIDTH-1:0] tap_q1 [0:3];
  integer tap_w0, tap_r0, tap_w1, tap_r1;
  initial begin
    tap_w0 = 0; tap_r0 = 0; tap_w1 = 0; tap_r1 = 0;
  end
  // arch-4.2 decisive probe: oracle-recommended LSU internal state around
  // every LOAD_RET delivery.  rt=0 fires the trailing window; the LSU nets
  // printed are exactly the consumption gates of lsu_dctl.v:2851-2862 plus
  // DFQ bookkeeping.  Discriminates prefetch-swallow / atm-ack / UE-gate /
  // TID misattribution with one run.
  reg [3:0] lsu_probe_win;
  reg       lsu_probe_seen;
  initial begin
    lsu_probe_win = 4'b0;
    lsu_probe_seen = 1'b0;
  end
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if (pcx_cpx_tap) begin
      lsu_probe_win <= {lsu_probe_win[2:0],
        (cmp_top.iop.cpx_spc0_data_rdy_cx2 === 1'b1 &&
         cmp_top.iop.cpx_spc0_data_cx2[`CPX_VLD] === 1'b1 &&
         cmp_top.iop.cpx_spc0_data_cx2[`CPX_RQ_HI:`CPX_RQ_LO] === 4'b0000)};
      if (cmp_top.iop.cpx_spc0_data_rdy_cx2 === 1'b1 &&
          cmp_top.iop.cpx_spc0_data_cx2[`CPX_VLD] === 1'b1 &&
          cmp_top.iop.cpx_spc0_data_cx2[`CPX_RQ_HI:`CPX_RQ_LO] === 4'b0000 &&
          cmp_top.iop.cpx_spc0_data_cx2[39:32] === 8'hxx ) begin end
      if (cmp_top.iop.cpx_spc0_data_rdy_cx2 === 1'b1 &&
          cmp_top.iop.cpx_spc0_data_cx2[`CPX_VLD] === 1'b1 &&
          cmp_top.iop.cpx_spc0_data_cx2[`CPX_RQ_HI:`CPX_RQ_LO] === 4'b0000) begin
        lsu_probe_seen <= 1'b1;
        $display("[cmp_top_env] LSU0 t=%0t hdr: vld=%b rq=%b err=%b nc=%b tid=%b wyvld=%b wy=%b bf=%b",
                 $time,
                 cmp_top.iop.cpx_spc0_data_cx2[`CPX_VLD],
                 cmp_top.iop.cpx_spc0_data_cx2[`CPX_RQ_HI:`CPX_RQ_LO],
                 cmp_top.iop.cpx_spc0_data_cx2[`CPX_ERR_HI:`CPX_ERR_LO],
                 cmp_top.iop.cpx_spc0_data_cx2[`CPX_NC],
                 cmp_top.iop.cpx_spc0_data_cx2[`CPX_TH_HI:`CPX_TH_LO],
                 cmp_top.iop.cpx_spc0_data_cx2[`CPX_WYVLD],
                 cmp_top.iop.cpx_spc0_data_cx2[`CPX_WY_HI:`CPX_WY_LO],
                 cmp_top.iop.cpx_spc0_data_cx2[`CPX_BF_HI:`CPX_BF_LO]);
      end
      if (lsu_probe_seen && |lsu_probe_win) begin
        lsu_probe_seen <= 1'b0;
      end
      if (|lsu_probe_win) begin
        $display("[cmp_top_env] LSU1 t=%0t dcfill=%b l2fill=%b cmplt=%b ldmiss=%b dfthr=%b lderr=%b atmst=%b pf2=%b memref=%b ibufb=%b dfqldv=%b dfqbypf=%b dfqadv=%b dfqtid=%b",
                 $time,
                 cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.dcfill_active_e,
                 cmp_top.iop.sparc0.lsu.`LSUX_B4.dctl.l2fill_vld_e,
                 cmp_top.iop.sparc0.lsu.`LSUX_B4.dctl.lsu_ifu_ldst_cmplt,
                 cmp_top.iop.sparc0.lsu.`LSUX_B4.dctl.lsu_ifu_ldst_miss_w,
                 cmp_top.iop.sparc0.lsu.`LSUX_B4.dctl.dfill_thread0,
                 cmp_top.iop.sparc0.lsu.qdp2.lsu_cpx_pkt_ld_err,
                 cmp_top.iop.sparc0.lsu.qdp2.lsu_cpx_pkt_atm_st_cmplt,
                 cmp_top.iop.sparc0.lsu.`LSUX_B4.dctl.lsu_cpx_pkt_prefetch2,
                 cmp_top.iop.sparc0.lsu.`LSUX_B4.dctl.memref_e,
                 cmp_top.iop.sparc0.ifu.ifqctl.ifu_lsu_ibuf_busy,
                 cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.lsu_dfq_ld_vld,
                 cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.dfq_byp_full,
                 cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.dfq_rd_advance,
                 cmp_top.iop.sparc0.lsu.qdp2.dfq_tid);
      end
    end
  end
  // ------------------------------------------------------------------
  // round-11 FPU-anomaly instrumentation (oracle H1/H2 discriminators).
  // Per-core census of FP traffic through the FFU:
  //   - fpu_op_e issues (PCX FP request leaving the core)
  //   - FP_RET arrivals (cpx_req_d1==FP_RET && cpx_vld_d1)
  //   - arrivals consumed (is_fpu_result) vs DROPPED (fp_pending==0)
  //   - kill_fp while fp_pending (in-flight op killed by flush/trap)
  //   - CPX_TH of the return vs the FFU's tid (misdelivery)
  // Dumped at end of simulation.  +fp_ret_trace plusarg gates all of it.
  // ------------------------------------------------------------------
  reg fp_ret_trace;
  integer fp_iss_cnt [0:1];
  integer fp_ret_cnt [0:1];
  integer fp_cns_cnt [0:1];
  integer fp_drp_cnt [0:1];
  integer fp_kil_cnt [0:1];
  integer fp_thm_cnt [0:1];
  initial begin
    fp_ret_trace = $test$plusargs("fp_ret_trace");
    fp_iss_cnt[0] = 0; fp_iss_cnt[1] = 0;
    fp_ret_cnt[0] = 0; fp_ret_cnt[1] = 0;
    fp_cns_cnt[0] = 0; fp_cns_cnt[1] = 0;
    fp_drp_cnt[0] = 0; fp_drp_cnt[1] = 0;
    fp_kil_cnt[0] = 0; fp_kil_cnt[1] = 0;
    fp_thm_cnt[0] = 0; fp_thm_cnt[1] = 0;
  end
  wire fpvld0 = cmp_top.iop.sparc0.ffu.ctl.cpx_vld_d1 && (cmp_top.iop.sparc0.ffu.ctl.cpx_req_d1[3:0] == 4'b1000);
  // the FFU's cpx_dff registers vld/req/fcc but NOT the thread bits, so
  // the raw bus TH field must be flopped in step for a stage-correct
  // comparison at is_fpu_result time.
  reg [1:0] fp_cpxth0_d1, fp_cpxth1_d1;
  always @(posedge cmp_top.iop.cmp_gclk) begin
    fp_cpxth0_d1 <= cmp_top.iop.cpx_spc0_data_cx2[`CPX_TH_HI:`CPX_TH_LO];
`ifdef RTL_SPARC1
    fp_cpxth1_d1 <= cmp_top.iop.cpx_spc1_data_cx2[`CPX_TH_HI:`CPX_TH_LO];
`endif
  end
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if (fp_ret_trace) begin
      if (cmp_top.iop.sparc0.ffu.ctl.fpu_op_e) fp_iss_cnt[0] = fp_iss_cnt[0] + 1;
      if (fpvld0) begin
        fp_ret_cnt[0] = fp_ret_cnt[0] + 1;
        if (cmp_top.iop.sparc0.ffu.ctl.is_fpu_result) fp_cns_cnt[0] = fp_cns_cnt[0] + 1;
        else if (!cmp_top.iop.sparc0.ffu.ctl.fp_pending) begin
          fp_drp_cnt[0] = fp_drp_cnt[0] + 1;
          $display("[cmp_top_env] FPRET-DROP c0 t=%0t tid=%b", $time, cmp_top.iop.sparc0.ffu.ctl.tid_next);
        end
        if (cmp_top.iop.sparc0.ffu.ctl.is_fpu_result &&
            (fp_cpxth0_d1 !== cmp_top.iop.sparc0.ffu.ctl.tid_next))
          fp_thm_cnt[0] = fp_thm_cnt[0] + 1;
      end
      if (cmp_top.iop.sparc0.ffu.ctl.kill_fp && cmp_top.iop.sparc0.ffu.ctl.fp_pending) begin
        fp_kil_cnt[0] = fp_kil_cnt[0] + 1;
        $display("[cmp_top_env] FPRET-KILL c0 t=%0t", $time);
      end
`ifdef RTL_SPARC1
      if (cmp_top.iop.sparc1.ffu.ctl.fpu_op_e) fp_iss_cnt[1] = fp_iss_cnt[1] + 1;
      if (cmp_top.iop.sparc1.ffu.ctl.cpx_vld_d1 && (cmp_top.iop.sparc1.ffu.ctl.cpx_req_d1[3:0] == 4'b1000)) begin
        fp_ret_cnt[1] = fp_ret_cnt[1] + 1;
        if (cmp_top.iop.sparc1.ffu.ctl.is_fpu_result) fp_cns_cnt[1] = fp_cns_cnt[1] + 1;
        else if (!cmp_top.iop.sparc1.ffu.ctl.fp_pending) begin
          fp_drp_cnt[1] = fp_drp_cnt[1] + 1;
          $display("[cmp_top_env] FPRET-DROP c1 t=%0t tid=%b", $time, cmp_top.iop.sparc1.ffu.ctl.tid_next);
        end
        if (cmp_top.iop.sparc1.ffu.ctl.is_fpu_result &&
            (fp_cpxth1_d1 !== cmp_top.iop.sparc1.ffu.ctl.tid_next))
          fp_thm_cnt[1] = fp_thm_cnt[1] + 1;
      end
      if (cmp_top.iop.sparc1.ffu.ctl.kill_fp && cmp_top.iop.sparc1.ffu.ctl.fp_pending) begin
        fp_kil_cnt[1] = fp_kil_cnt[1] + 1;
        $display("[cmp_top_env] FPRET-KILL c1 t=%0t", $time);
      end
`endif
    end
  end

  // FPU input beat-pairing monitor: valid packet = rdy && vld bit123.
  reg         fp_expect_b;
  reg [4:0]   fp_expect_id;
  integer     fp_pair_viol, fp_orphan_b;
  initial begin fp_expect_b = 0; fp_expect_id = 0; fp_pair_viol = 0; fp_orphan_b = 0; end
`ifdef RTL_FPU
`ifndef SPARC_NO_FPU
  wire        fpin_rdy  = cmp_top.iop.fpu.fpu_in.pcx_fpio_data_rdy_px2;
  wire [123:0] fpin_pkt = cmp_top.iop.fpu.fpu_in.pcx_fpio_data_px2;
  wire        fpin_vld  = fpin_rdy && fpin_pkt[123];
  wire [4:0]  fpin_rq   = fpin_pkt[122:118];
  wire [4:0]  fpin_id   = fpin_pkt[116:112];
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if (fp_ret_trace && fpin_vld) begin
      if (fp_expect_b) begin
        if ((fpin_rq != 5'h0b) || (fpin_id !== fp_expect_id)) begin
          fp_pair_viol = fp_pair_viol + 1;
          $display("[cmp_top_env] FPIN-PAIRVIOL t=%0t expectB_id=%b got_rq=%h got_id=%b",
                   $time, fp_expect_id, fpin_rq, fpin_id);
        end
        fp_expect_b <= 1'b0;
      end else if (fpin_rq == 5'h0a) begin
        fp_expect_b <= 1'b1;
        fp_expect_id <= fpin_id;
      end else if (fpin_rq == 5'h0b) begin
        fp_orphan_b = fp_orphan_b + 1;
        $display("[cmp_top_env] FPIN-ORPHANB t=%0t id=%b", $time, fpin_id);
      end
    end
  end
`endif
`endif

  // ------------------------------------------------------------------
  // FRF write-suppression census (round-12 fp_smp anomaly hypothesis
  // H3-FRF): the FFU gates ctl_frf_wen with ~ctl_frf_ren and the chain
  // rf_ecc_gen -> rf_wen is a bare one-cycle pipeline with NO retry, so
  // any cycle with rf_wen && ctl_frf_ren is a SILENTLY DROPPED FRF
  // writeback (sparc_ffu_ctl.v:1416-1425).  Count coincidences per
  // core; non-zero in failing runs / zero in passing runs is the
  // causal discriminator.  +fp_ret_trace gates it like the rest.
  // ------------------------------------------------------------------
  integer frf_wxs_cnt [0:1];
  integer frf_wdrop_cnt [0:1];
  initial begin
    frf_wxs_cnt[0] = 0; frf_wxs_cnt[1] = 0;
    frf_wdrop_cnt[0] = 0; frf_wdrop_cnt[1] = 0;
  end
  wire frf0_wen  = cmp_top.iop.sparc0.ffu.ctl.rf_wen;
  wire frf0_ren  = cmp_top.iop.sparc0.ffu.ctl.ctl_frf_ren;
  wire frf0_wen0 = cmp_top.iop.sparc0.ffu.ctl.ctl_frf_wen[0];
  wire frf0_wen1 = cmp_top.iop.sparc0.ffu.ctl.ctl_frf_wen[1];
`ifdef RTL_SPARC1
  wire frf1_wen  = cmp_top.iop.sparc1.ffu.ctl.rf_wen;
  wire frf1_ren  = cmp_top.iop.sparc1.ffu.ctl.ctl_frf_ren;
  wire frf1_wen0 = cmp_top.iop.sparc1.ffu.ctl.ctl_frf_wen[0];
  wire frf1_wen1 = cmp_top.iop.sparc1.ffu.ctl.ctl_frf_wen[1];
`endif
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if (fp_ret_trace) begin
      if (frf0_wen) begin
        frf_wxs_cnt[0] = frf_wxs_cnt[0] + 1;
        if (frf0_ren && !(frf0_wen0 || frf0_wen1)) begin
          frf_wdrop_cnt[0] = frf_wdrop_cnt[0] + 1;
          if (frf_wdrop_cnt[0] < 20)
            $display("[cmp_top_env] FRF-WDROP t=%0t c0: rf_wen with ctl_frf_ren coincident - writeback SILENTLY SUPPRESSED", $time);
        end
      end
`ifdef RTL_SPARC1
      if (frf1_wen) begin
        frf_wxs_cnt[1] = frf_wxs_cnt[1] + 1;
        if (frf1_ren && !(frf1_wen0 || frf1_wen1)) begin
          frf_wdrop_cnt[1] = frf_wdrop_cnt[1] + 1;
          if (frf_wdrop_cnt[1] < 20)
            $display("[cmp_top_env] FRF-WDROP t=%0t c1: rf_wen with ctl_frf_ren coincident - writeback SILENTLY SUPPRESSED", $time);
        end
      end
`endif
    end
  end

  // verilog-2005 has no final blocks: periodic census instead - the
  // last line before the verdict/timeout carries the end state.
  always begin : fp_census_print
    #5000000;
    if (fp_ret_trace) begin
      $display("[cmp_top_env] FPRET-CENSUS t=%0t c0 iss=%0d ret=%0d consumed=%0d dropped=%0d killed=%0d thmm=%0d pairviol=%0d orphanb=%0d wen=%0d wdrop=%0d c1 iss=%0d ret=%0d consumed=%0d dropped=%0d killed=%0d thmm=%0d wen=%0d wdrop=%0d",
               $time,
               fp_iss_cnt[0], fp_ret_cnt[0], fp_cns_cnt[0], fp_drp_cnt[0], fp_kil_cnt[0], fp_thm_cnt[0],
               fp_pair_viol, fp_orphan_b,
               frf_wxs_cnt[0], frf_wdrop_cnt[0],
               fp_iss_cnt[1], fp_ret_cnt[1], fp_cns_cnt[1], fp_drp_cnt[1], fp_kil_cnt[1], fp_thm_cnt[1],
               frf_wxs_cnt[1], frf_wdrop_cnt[1]);
    end
  end

  // arch-4.3 X-hunt: windowed sampling of the sctag0 error-recording
  // inputs.  Windows cover boot-idle (5.00-5.01M), CE victim event
  // (16.9-17.6M), UE victim event (27-30M) and the ESR readback window
  // (30.4-30.7M).  Prints once per 20 cmp cycles inside a window.
  integer esi_ctr;
  initial esi_ctr = 0;
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if (pcx_cpx_tap) begin
      esi_ctr <= esi_ctr + 1;
      if ((esi_ctr % 4) == 0 &&
          (($time >=  4900000 && $time <=  5200000) ||
           ($time >= 16900000 && $time <= 18000000) ||
           ($time >= 27000000 && $time <= 30100000) ||
           ($time >= 30400000 && $time <= 30800000)))
        $display("[cmp_top_env] ESI0 t=%0t ldac_veu=%b rw=%b mec=%b meu=%b",
                 $time,
                 cmp_top.iop.sctag0.csr_ctl.err_state_in,
                 cmp_top.iop.sctag0.csr_ctl.err_state_in_rw,
                 cmp_top.iop.sctag0.csr_ctl.err_state_in_mec,
                 cmp_top.iop.sctag0.csr_ctl.err_state_in_meu);
        // arch-4.3 X-hunt level 2: the error-detector INPUTS at c8/c12.
        // X in any of them poisons the priority/mutual-exclusion network
        // (MEU = |(~wr_vec & new_vec)) regardless of the real error bits.
        $display("[cmp_top_env] ESI1 t=%0t spcdc=%b spcdu=%b spcfbc=%b spcfbu=%b scrdc=%b scrdu=%b bscdc=%b bscdu=%b vuad=%b dir=%b tag=%b fbunc=%b dramscb=%b%b",
                 $time,
                 cmp_top.iop.sctag0.csr_ctl.decc_spcd_corr_err_c8,
                 cmp_top.iop.sctag0.csr_ctl.decc_spcd_uncorr_err_c8,
                 cmp_top.iop.sctag0.csr_ctl.decc_spcfb_corr_err_c8,
                 cmp_top.iop.sctag0.csr_ctl.decc_spcfb_uncorr_err_c8,
                 cmp_top.iop.sctag0.csr_ctl.decc_scrd_corr_err_c8,
                 cmp_top.iop.sctag0.csr_ctl.decc_scrd_uncorr_err_c8,
                 cmp_top.iop.sctag0.csr_ctl.decc_bscd_corr_err_c8,
                 cmp_top.iop.sctag0.csr_ctl.decc_bscd_uncorr_err_c8,
                 cmp_top.iop.sctag0.csr_ctl.vuad_error_c8,
                 cmp_top.iop.sctag0.csr_ctl.dir_error_c8,
                 cmp_top.iop.sctag0.csr_ctl.tag_error_c8,
                 cmp_top.iop.sctag0.csr_ctl.fbctl_uncorr_err_c8,
                 cmp_top.iop.sctag0.csr_ctl.dram_scb_secc_err_d1,
                 cmp_top.iop.sctag0.csr_ctl.dram_scb_mecc_err_d1);
        // arch-4.3 X-hunt level 3: the exact DAC/MEC formation chain.
        // fbc8 = fbctl_corr_err_c8, fbu8 = uncorr, dacn = err_state_new_c9
        // [ERR_DAC], dacstatus = err_status_in[ERR_DAC] (the priority output),
        // wruv/nruv = wr_uerr_vec/new_uerr_vec (MEU operands).
        $display("[cmp_top_env] ESI2 t=%0t fbc8=%b fbu8=%b dacn=%b dacs=%b veu=%b vec=%b wruv=%b nruv=%b",
                 $time,
                 cmp_top.iop.sctag0.csr_ctl.fbctl_corr_err_c8,
                 cmp_top.iop.sctag0.csr_ctl.fbctl_uncorr_err_c8,
                 cmp_top.iop.sctag0.csr_ctl.err_state_new_c9[42],
                 cmp_top.iop.sctag0.csr_ctl.err_status_in[42],
                 cmp_top.iop.sctag0.csr_ctl.err_status_in[35],
                 cmp_top.iop.sctag0.csr_ctl.err_status_in[36],
                 cmp_top.iop.sctag0.csr_ctl.wr_uerr_vec_c9,
                 cmp_top.iop.sctag0.csr_ctl.new_uerr_vec_c9);
        // arch-4.3 X-hunt level 4: the post-flop detector-state vector
        // [53:35] (err_state_new_c9) plus the eviction/RMW-path inputs
        // not covered at level 2.  If any err_state_new bit is x in the
        // BOOT-IDLE window, the poison is permanent state (not a
        // transient), which the DAC=x-with-clean-inputs capture implies.
        $display("[cmp_top_env] ESI3 t=%0t esn=%b evu=%b evc=%b rmdu=%b rmdc=%b store=%b ld64hit=%b",
                 $time,
                 cmp_top.iop.sctag0.csr_ctl.err_state_new_c9,
                 cmp_top.iop.sctag0.csr_ctl.ev_uerr_r6,
                 cmp_top.iop.sctag0.csr_ctl.ev_cerr_r6,
                 cmp_top.iop.sctag0.csr_ctl.rdmard_uerr_c12,
                 cmp_top.iop.sctag0.csr_ctl.rdmard_cerr_c12,
                 cmp_top.iop.sctag0.csr_ctl.store_err_c8,
                 cmp_top.iop.sctag0.csr_ctl.fbctl_ld64_fb_hit_c12);
        // arch-4.3 X-hunt level 5 (final): the sticky register itself and
        // its write-enable port.  Bits [63:32]=MEU..syn-upper region,
        // printed fields: vec=reg[36] veu=reg[35] mec meu dac=reg[42]
        // wren = csr_errstate_wr_en_c8.  If any is x in the BOOT window,
        // the por-init did not reach these flops despite the define.
        $display("[cmp_top_env] ESI4 t=%0t rvec=%b rveu=%b rmec=%b rmeu=%b rdac=%b wren=%b synd=%b",
                 $time,
                 cmp_top.iop.sctag0.csr.csr_l2_errstate_reg[36],
                 cmp_top.iop.sctag0.csr.csr_l2_errstate_reg[35],
                 cmp_top.iop.sctag0.csr.csr_l2_errstate_reg[62],
                 cmp_top.iop.sctag0.csr.csr_l2_errstate_reg[63],
                 cmp_top.iop.sctag0.csr.csr_l2_errstate_reg[42],
                 cmp_top.iop.sctag0.csr.csr_errstate_wr_en_c8,
                 cmp_top.iop.sctag0.csr.csr_l2_errstate_reg[31:0]);
    end
  end
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if (cmp_top.iop.spc0_pcx_data_pa[`PCX_VLD] === 1'b1) begin
      tap_q0[tap_w0[1:0]] <= cmp_top.iop.spc0_pcx_data_pa;
      tap_w0 <= tap_w0 + 1;
    end
    if ((|cmp_top.iop.pcx_spc0_grant_px) === 1'b1 && tap_w0 != tap_r0)
      tap_r0 <= tap_r0 + 1;
`ifdef RTL_SPARC1
    if (cmp_top.iop.spc1_pcx_data_pa[`PCX_VLD] === 1'b1) begin
      tap_q1[tap_w1[1:0]] <= cmp_top.iop.spc1_pcx_data_pa;
      tap_w1 <= tap_w1 + 1;
    end
    if ((|cmp_top.iop.pcx_spc1_grant_px) === 1'b1 && tap_w1 != tap_r1)
      tap_r1 <= tap_r1 + 1;
`endif
    if (pcx_cpx_tap) begin
      // PCX grants: one-hot grant arrives the cycle after the valid
      // window; the packet content is in the capture register.
      if ((|cmp_top.iop.pcx_spc0_grant_px) === 1'b1) begin
        if (tap_w0 == tap_r0)
          $display("[cmp_top_env] PCX0 t=%0t GRANT-ORPHAN (fifo empty)", $time);
        else
          $display("[cmp_top_env] PCX0 t=%0t rq=%h thr=%h nc=%b pa=%h",
                   $time, tap_q0[tap_r0[1:0]][`PCX_RQ_HI:`PCX_RQ_LO],
                   tap_q0[tap_r0[1:0]][`PCX_TH_HI:`PCX_TH_LO],
                   tap_q0[tap_r0[1:0]][`PCX_NC],
                   tap_q0[tap_r0[1:0]][`PCX_AD_HI:`PCX_AD_LO]);
      end
      // CPX deliveries: rdy is the validity strobe, raw bus positive.
      if (cmp_top.iop.cpx_spc0_data_rdy_cx2 === 1'b1 &&
          cmp_top.iop.cpx_spc0_data_cx2[`CPX_VLD] === 1'b1)
        // arch-4.2: errf (CPX error field [139:137]) added - CSR read
        // returns after error-recording activity may carry error tags
        // that change LSU consumption semantics.
        $display("[cmp_top_env] CPX0 t=%0t rt=%h thr=%h pa/way=%h iinv=%b dinv=%b invpa=%b%b invidx=%h errf=%h",
                 $time, cmp_top.iop.cpx_spc0_data_cx2[`CPX_RQ_HI:`CPX_RQ_LO],
                 cmp_top.iop.cpx_spc0_data_cx2[`CPX_TH_HI:`CPX_TH_LO],
                 cmp_top.iop.cpx_spc0_data_cx2[39:0],
                 cmp_top.iop.cpx_spc0_data_cx2[`CPX_IINV],
                 cmp_top.iop.cpx_spc0_data_cx2[`CPX_DINV],
                 cmp_top.iop.cpx_spc0_data_cx2[`CPX_INVPA5],
                 cmp_top.iop.cpx_spc0_data_cx2[`CPX_INVPA4],
                 cmp_top.iop.cpx_spc0_data_cx2[`CPX_INV_IDX_HI:`CPX_INV_IDX_LO],
                 cmp_top.iop.cpx_spc0_data_cx2[`CPX_ERR_HI:`CPX_ERR_LO]);
        // arch-4.2: the CSR-overlay control window [127:112] and data
        // high bits - csr_rd_data[63:48] overlays payload[127:112]
        // (sctag_oqdp.v int_diag_sel muxes), so X/Z ESR content lands
        // in bits the LSU may compare.  Printed for every packet;
        // volume is acceptable in windowed diag runs.
        $display("[cmp_top_env] CPX0X t=%0t rt=%h w127_112=%h w111_96=%h w95_64=%h w63_32=%h w31_0=%h",
                 $time, cmp_top.iop.cpx_spc0_data_cx2[`CPX_RQ_HI:`CPX_RQ_LO],
                 cmp_top.iop.cpx_spc0_data_cx2[127:112],
                 cmp_top.iop.cpx_spc0_data_cx2[111:96],
                 cmp_top.iop.cpx_spc0_data_cx2[95:64],
                 cmp_top.iop.cpx_spc0_data_cx2[63:32],
                 cmp_top.iop.cpx_spc0_data_cx2[31:0]);
`ifdef RTL_SPARC1
      if ((|cmp_top.iop.pcx_spc1_grant_px) === 1'b1) begin
        if (tap_w1 == tap_r1)
          $display("[cmp_top_env] PCX1 t=%0t GRANT-ORPHAN (fifo empty)", $time);
        else
          $display("[cmp_top_env] PCX1 t=%0t rq=%h thr=%h nc=%b pa=%h",
                   $time, tap_q1[tap_r1[1:0]][`PCX_RQ_HI:`PCX_RQ_LO],
                   tap_q1[tap_r1[1:0]][`PCX_TH_HI:`PCX_TH_LO],
                   tap_q1[tap_r1[1:0]][`PCX_NC],
                   tap_q1[tap_r1[1:0]][`PCX_AD_HI:`PCX_AD_LO]);
      end
      if (cmp_top.iop.cpx_spc1_data_rdy_cx2 === 1'b1 &&
          cmp_top.iop.cpx_spc1_data_cx2[`CPX_VLD] === 1'b1)
        $display("[cmp_top_env] CPX1 t=%0t rt=%h thr=%h pa/way=%h iinv=%b dinv=%b invpa=%b%b invidx=%h",
                 $time, cmp_top.iop.cpx_spc1_data_cx2[`CPX_RQ_HI:`CPX_RQ_LO],
                 cmp_top.iop.cpx_spc1_data_cx2[`CPX_TH_HI:`CPX_TH_LO],
                 cmp_top.iop.cpx_spc1_data_cx2[39:0],
                 cmp_top.iop.cpx_spc1_data_cx2[`CPX_IINV],
                 cmp_top.iop.cpx_spc1_data_cx2[`CPX_DINV],
                 cmp_top.iop.cpx_spc1_data_cx2[`CPX_INVPA5],
                 cmp_top.iop.cpx_spc1_data_cx2[`CPX_INVPA4],
                 cmp_top.iop.cpx_spc1_data_cx2[`CPX_INV_IDX_HI:`CPX_INV_IDX_LO]);
`endif
    end
  end

  // raw interface semantics probe (+pcx_dbg): PCX/CPX timing truth.
  // Measured facts (cpx_datacx2_ff.v): the cx2 data bus is INVERTED
  // (active-low repeater chain) and re-latched every cycle with no
  // enable, so idle reads all-ones; data_rdy_cx2 is the validity
  // strobe.  Decode = ~bus, valid = rdy.  PCX spc data is active
  // high (pk_hold/q_push2 in this bench have always decoded it
  // positive).
  reg pcx_dbg;
  integer pcx_dbg_n;
  initial begin
    pcx_dbg = $test$plusargs("pcx_dbg") ? 1'b1 : 1'b0;
    pcx_dbg_n = 0;
  end
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if (pcx_dbg && pcx_dbg_n < 60) begin
      if ((|cmp_top.iop.pcx_spc0_grant_px) === 1'b1 ||
          cmp_top.iop.spc0_pcx_data_pa[`PCX_VLD] === 1'b1 ||
          cmp_top.iop.cpx_spc0_data_rdy_cx2 === 1'b1) begin
        pcx_dbg_n = pcx_dbg_n + 1;
        $display("[cmp_top_env] PCXDBG t=%0t grant=%b vld=%b rq=%h rdy=%b rawrt=%h invrt=%h",
                 $time, cmp_top.iop.pcx_spc0_grant_px,
                 cmp_top.iop.spc0_pcx_data_pa[`PCX_VLD],
                 cmp_top.iop.spc0_pcx_data_pa[`PCX_RQ_HI:`PCX_RQ_LO],
                 cmp_top.iop.cpx_spc0_data_rdy_cx2,
                 cmp_top.iop.cpx_spc0_data_cx2[`CPX_RQ_HI:`CPX_RQ_LO],
                 ~cmp_top.iop.cpx_spc0_data_cx2[`CPX_RQ_HI:`CPX_RQ_LO]);
      end
    end
  end

  always @(posedge cmp_top.iop.cmp_gclk) begin
    if (pcx_cpx_tap) begin
      if ((|cmp_top.iop.pcx_spc0_grant_px) === 1'b1 &&
          cmp_top.iop.spc0_pcx_data_pa[`PCX_VLD] === 1'b1)
        $display("[cmp_top_env] PCX0 t=%0t rq=%h thr=%h nc=%b pa=%h",
                 $time, cmp_top.iop.spc0_pcx_data_pa[`PCX_RQ_HI:`PCX_RQ_LO],
                 cmp_top.iop.spc0_pcx_data_pa[`PCX_TH_HI:`PCX_TH_LO],
                 cmp_top.iop.spc0_pcx_data_pa[`PCX_NC],
                 cmp_top.iop.spc0_pcx_data_pa[`PCX_AD_HI:`PCX_AD_LO]);
      if (cmp_top.iop.cpx_spc0_data_rdy_cx2 === 1'b1 &&
          (~cmp_top.iop.cpx_spc0_data_cx2[`CPX_VLD]) === 1'b1)
        $display("[cmp_top_env] CPX0 t=%0t rt=%h thr=%h pa/way=%h",
                 $time, ~cmp_top.iop.cpx_spc0_data_cx2[`CPX_RQ_HI:`CPX_RQ_LO],
                 ~cmp_top.iop.cpx_spc0_data_cx2[`CPX_TH_HI:`CPX_TH_LO],
                 ~cmp_top.iop.cpx_spc0_data_cx2[39:0]);
`ifdef RTL_SPARC1
      if ((|cmp_top.iop.pcx_spc1_grant_px) === 1'b1 &&
          cmp_top.iop.spc1_pcx_data_pa[`PCX_VLD] === 1'b1)
        $display("[cmp_top_env] PCX1 t=%0t rq=%h thr=%h nc=%b pa=%h",
                 $time, cmp_top.iop.spc1_pcx_data_pa[`PCX_RQ_HI:`PCX_RQ_LO],
                 cmp_top.iop.spc1_pcx_data_pa[`PCX_TH_HI:`PCX_TH_LO],
                 cmp_top.iop.spc1_pcx_data_pa[`PCX_NC],
                 cmp_top.iop.spc1_pcx_data_pa[`PCX_AD_HI:`PCX_AD_LO]);
      if (cmp_top.iop.cpx_spc1_data_rdy_cx2 === 1'b1 &&
          (~cmp_top.iop.cpx_spc1_data_cx2[`CPX_VLD]) === 1'b1)
        $display("[cmp_top_env] CPX1 t=%0t rt=%h thr=%h pa/way=%h",
                 $time, ~cmp_top.iop.cpx_spc1_data_cx2[`CPX_RQ_HI:`CPX_RQ_LO],
                 ~cmp_top.iop.cpx_spc1_data_cx2[`CPX_TH_HI:`CPX_TH_LO],
                 ~cmp_top.iop.cpx_spc1_data_cx2[39:0]);
`endif
    end
  end

  // arch-4.1 periodic microstate sampler (+scb_census): post-mortem
  // occupancy reads idle even when the loss was born in a saturated
  // transient, so sample the miss-buffer/fill/queue dynamics every
  // 2M timesteps.  The pre-wedge trace either revives the saturation
  // story as the fill-loss mechanism or kills it for good.
  integer p5_sample_ct;
  initial p5_sample_ct = 0;
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if (scb_census) begin
      p5_sample_ct = p5_sample_ct + 1;
      if (p5_sample_ct == 4000) begin  // 4000 cmp cycles = 2M timesteps
        p5_sample_ct = 0;
        $display("[cmp_top_env] P5SAMPLE t=%0t mbcount=%0d/%0d/%0d/%0d mbvalid=%h/%h/%h/%h fb=%0d/%0d/%0d/%0d wb=%0d/%0d/%0d/%0d iq=%0d/%0d/%0d/%0d",
                 $time,
                 cmp_top.iop.sctag0.mbctl.mb_count_c4, cmp_top.iop.sctag1.mbctl.mb_count_c4,
                 cmp_top.iop.sctag2.mbctl.mb_count_c4, cmp_top.iop.sctag3.mbctl.mb_count_c4,
                 cmp_top.iop.sctag0.mbctl.mb_valid, cmp_top.iop.sctag1.mbctl.mb_valid,
                 cmp_top.iop.sctag2.mbctl.mb_valid, cmp_top.iop.sctag3.mbctl.mb_valid,
                 cmp_top.iop.sctag0.fbctl.fb_count, cmp_top.iop.sctag1.fbctl.fb_count,
                 cmp_top.iop.sctag2.fbctl.fb_count, cmp_top.iop.sctag3.fbctl.fb_count,
                 cmp_top.iop.sctag0.wbctl.wb_count, cmp_top.iop.sctag1.wbctl.wb_count,
                 cmp_top.iop.sctag2.wbctl.wb_count, cmp_top.iop.sctag3.wbctl.wb_count,
                 cmp_top.iop.sctag0.iqctl.que_cnt, cmp_top.iop.sctag1.iqctl.que_cnt,
                 cmp_top.iop.sctag2.iqctl.que_cnt, cmp_top.iop.sctag3.iqctl.que_cnt);
      end
    end
  end

  // arch-4.1 sctag0/dram02 lifecycle trace (+sctag0_trace).  The
  // wedge losing a plain LOAD fill with all queues post-mortem idle
  // means the loss is invisible in occupancy; this traces the fill
  // handshake: L2->DRAM read req (+wr req writebacks), DRAM ack,
  // DRAM data-return chunk valids, and miss-buffer insert/free
  // pulses.  The lost fill's lifecycle then shows exactly which
  // stage never fired:
  //   rd_req missing            -> sctag arb/mb never issued the fill
  //   req+ack, no data_vld      -> dram controller/model dropped it
  //   data_vld complete, no CPX -> loss inside sctag oq / ccx path
  reg sctag0_trace;
  initial sctag0_trace = $test$plusargs("sctag0_trace") ? 1'b1 : 1'b0;
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if (sctag0_trace) begin
      if (cmp_top.iop.sctag0_dram02_rd_req === 1'b1)
        $display("[cmp_top_env] L2RDRQ t=%0t addr=%h id=%h",
                 $time, cmp_top.iop.sctag0_dram02_addr,
                 cmp_top.iop.sctag0_dram02_rd_req_id);
      if (cmp_top.iop.sctag0_dram02_wr_req === 1'b1)
        $display("[cmp_top_env] L2WRRQ t=%0t addr=%h",
                 $time, cmp_top.iop.sctag0_dram02_addr);
      if (cmp_top.iop.dram02_sctag0_rd_ack === 1'b1)
        $display("[cmp_top_env] DRMRACK t=%0t", $time);
      if (cmp_top.iop.dram02_sctag0_data_vld_r0 === 1'b1)
        $display("[cmp_top_env] DRMDAT t=%0t id=%h chunk=%h",
                 $time, cmp_top.iop.dram02_sctag0_rd_req_id_r0,
                 cmp_top.iop.dram02_sctag0_chunk_id_r0);
      if (cmp_top.iop.sctag0.mbctl.mbf_insert_c2 === 1'b1)
        $display("[cmp_top_env] MBINS t=%0t count=%0d",
                 $time, cmp_top.iop.sctag0.mbctl.mb_count_c4);
      if ((|cmp_top.iop.sctag0.mbctl.reset_valid_bit_c3) === 1'b1)
        $display("[cmp_top_env] MBFRE t=%0t vec=%h count=%0d",
                 $time, cmp_top.iop.sctag0.mbctl.reset_valid_bit_c3,
                 cmp_top.iop.sctag0.mbctl.mb_count_c4);
    end
  end

  // arch-4.1 wedge-window chain probe (+scb_census): the fill for the
  // wedge LOAD is provably lost between the iop-boundary wire
  // (sctag0_dram02_rd_req = 1 seen) and the dram_l2mem input (no REQ
  // log).  Sample every stage of the repeater/flop chain plus the
  // model queue internals each cmp cycle in a tight window around the
  // deterministic loss point; any-change printing keeps the log small.
  // X-detection: q_cnt/rd_req shown with %b so X bits are visible.
  reg [26:0] chn_prev;
  initial chn_prev = 27'hxxxxxxx;
  wire [26:0] chn_now = {
    cmp_top.iop.sctag0_dram02_rd_req,          // [26]
    cmp_top.iop.sctag0_dram02_rd_req_buf2,     // [25]
    cmp_top.iop.sctag0_dram02_rd_req_buf3,     // [24]
    cmp_top.iop.sctag0_dram02_rd_req_d1,       // [23]
    cmp_top.iop.sctag0_dram02_addr[13:5],      // [22:14]
`ifdef RTL_AXI_DRAM
    cmp_top.iop.dram02.aximem.l2mem_ad0.ord_cnt,      // [13:10]
    cmp_top.iop.dram02.aximem.l2mem_ad0.ord_wr,       // [9:7]
    cmp_top.iop.dram02.aximem.l2mem_ad0.ord_rd,       // [6:4]
    cmp_top.iop.dram02.aximem.l2mem_ad0.em_active,    // [3]
    (cmp_top.iop.dram02.aximem.l2mem_ad0.wstate != 2'd0), // [2]
    cmp_top.iop.dram02.aximem.l2mem_ad0.lm_wr_req,    // [1]
    1'b0                                       // [0]
`else
    cmp_top.iop.dram02.l2mem_ch0.q_cnt,        // [13:10]
    cmp_top.iop.dram02.l2mem_ch0.q_wr,         // [9:7]
    cmp_top.iop.dram02.l2mem_ch0.q_rd,         // [6:4]
    cmp_top.iop.dram02.l2mem_ch0.active,       // [3]
    cmp_top.iop.dram02.l2mem_ch0.wr_busy,      // [2]
    cmp_top.iop.dram02.l2mem_ch0.wvalid,       // [1]
    cmp_top.iop.dram02.l2mem_ch0.wb_raw       // [0]
`endif
  };
`ifdef RTL_AXI_DRAM
  wire ch0_l2mem_rst_l = cmp_top.iop.dram02.aximem.l2mem_ad0.rst_l;
`else
  wire ch0_l2mem_rst_l = cmp_top.iop.dram02.l2mem_ch0.rst_l;
`endif
  reg [5:0] rst_prev;
  initial rst_prev = 6'bxxxxxx;
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if (scb_census && $time > 34000000 && $time < 37000000) begin
      if (chn_now !== chn_prev) begin
        $display("[cmp_top_env] CHN t=%0t rq_io=%b buf2=%b buf3=%b d1=%b ad9=%h qcnt=%b qwr=%b qrd=%b act=%b wrb=%b wv=%b raw=%b",
                 $time, chn_now[26], chn_now[25], chn_now[24], chn_now[23],
                 chn_now[22:14], chn_now[13:10], chn_now[9:7], chn_now[6:4],
                 chn_now[3], chn_now[2], chn_now[1], chn_now[0]);
      end
      chn_prev <= chn_now;
      // reset-line watch: the wedge arithmetic (246 pushes mod 8 = 6 but
      // qwr reads 0 with wvalid surviving, which is absent from the
      // reset list) proves the dram_l2mem async reset fired around the
      // loss point.  Trace every ctu reset output + the bench pwrok.
      if ({cmp_top.iop.cmp_grst_out_l, cmp_top.iop.dram_grst_l,
           cmp_top.iop.cmp_arst_l, ch0_l2mem_rst_l,
           PWRON_RST_L, cmp_top.iop.dram02.cmp_grst_l} !== rst_prev) begin
        rst_prev <= {cmp_top.iop.cmp_grst_out_l, cmp_top.iop.dram_grst_l,
                     cmp_top.iop.cmp_arst_l, ch0_l2mem_rst_l,
                     PWRON_RST_L, cmp_top.iop.dram02.cmp_grst_l};
        $display("[cmp_top_env] RST t=%0t cmp_grst=%b dram_grst=%b cmp_arst=%b l2mem_rst=%b pwron=%b jbus_grst=%b",
                 $time, cmp_top.iop.cmp_grst_out_l, cmp_top.iop.dram_grst_l,
                 cmp_top.iop.cmp_arst_l, ch0_l2mem_rst_l,
                 PWRON_RST_L, cmp_top.iop.dram02.cmp_grst_l);
      end
    end
  end
  // FSM-trigger discrimination: pll lock, warm-reset outputs, ctrl FSM
  // state and frequency-change pending.  Printed on ANY change in the
  // same window, so the first line after t=36.4M names the trigger.
  reg [22:0] fsm_prev;
  initial fsm_prev = 23'hxxxxxx;
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if (scb_census && $time > 34000000 && $time < 39000000) begin
      if ({cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_pllcnt.pll_locked_jl,
           cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_ctrl.wrm_rst_ref,
           cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_ctrl.frq_chng_pending_jl,
           cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_ctrl.ctrlsm,
           cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_ctrl.j_rst_l,
           cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_cmpgif.start_clk_cg,
           cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_ctrl.a_grst_jl} !== fsm_prev) begin
        fsm_prev <= {cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_pllcnt.pll_locked_jl,
                     cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_ctrl.wrm_rst_ref,
                     cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_ctrl.frq_chng_pending_jl,
                     cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_ctrl.ctrlsm,
                     cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_ctrl.j_rst_l,
                     cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_cmpgif.start_clk_cg,
                     cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_ctrl.a_grst_jl};
        $display("[cmp_top_env] FSM t=%0t pll_lock=%b wrm_rst=%b frqchg=%b ctrlsm=%h jrstl=%b startclk=%b agrst=%b",
                 $time,
                 cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_pllcnt.pll_locked_jl,
                 cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_ctrl.wrm_rst_ref,
                 cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_ctrl.frq_chng_pending_jl,
                 cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_ctrl.ctrlsm,
                 cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_ctrl.j_rst_l,
                 cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_cmpgif.start_clk_cg,
                 cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_ctrl.a_grst_jl);
      end
    end
  end

  reg  scb_drained  = 1'b0;
  reg  scb_drain_to = 1'b0;
  integer scb_quiet_ct;    // consecutive quiet cycles so far
  integer scb_quiet_n;     // target consecutive quiet cycles
  integer scb_drain_ct;    // cycles counted since diag_done
  integer scb_drain_n;     // timeout after diag_done
  initial begin
    finish_on_diag = $test$plusargs("finish_on_diag") ? 1'b1 : 1'b0;
    if (!$value$plusargs("scb_quiet=%d", scb_quiet_n))
      scb_quiet_n = 512;
    if (!$value$plusargs("scb_drain=%d", scb_drain_n))
      scb_drain_n = 2048;
    scb_quiet_ct = 0;
    scb_drain_ct = 0;
  end
  // R4-P0-2 quiescence detector.  X is treated as inactive (===),
  // matching the rest of this bench.  A PCX packet held on the bus
  // without a grant (wedged arbiter) keeps pk_bus_vld high, so it
  // blocks quiescence too.
  wire pk_bus_vld = (cmp_top.iop.spc0_pcx_data_pa[`PCX_VLD] === 1'b1)
`ifdef RTL_SPARC1
                 || (cmp_top.iop.spc1_pcx_data_pa[`PCX_VLD] === 1'b1)
`endif
                 ;
  wire pk_commit  = (((|cmp_top.iop.pcx_spc0_grant_px) === 1'b1) &&
                     (pk_vld_hold === 1'b1))
`ifdef RTL_SPARC1
                 || (((|cmp_top.iop.pcx_spc1_grant_px) === 1'b1) &&
                     (pk1_vld_hold === 1'b1))
`endif
                 ;
  wire sys_quiet  = !pk_bus_vld && !pk_commit &&
                    ((|be_wb_vld) !== 1'b1) &&
                    (st_ack_busy === 4'd0) &&
`ifndef RTL_IOBDG
                    (u_tb_lsu_protocol.rcnt === 4'd0) &&
                    (u_tb_lsu_protocol.outstanding === 2'd0) &&
`endif
                    (q_cnt === 4'd0) && (q_hold === 4'd0) &&
                    (lcpx_outst === 2'd0) && (lcpx_req === 8'b0) &&
                    p5_deep_quiet;
  // ------------------------------------------------------------------
  // P0-5 deep quiescence.  Before this round sys_quiet covered only
  // bus activity and the bench responders; the state that matters
  // past the PCX grant is now conjuncted in via p5_deep_quiet:
  // per-sctag miss/fill/writeback/OQ/IQ counters (ALL FOUR
  // partitions - both cores reach every partition through the CCX),
  // the dram_l2mem engines (the real memory controller in this
  // RTL_L2MEM_DRAM build - dram.v is compiled out), the cores'
  // DFQ/STB/MIL/LMQ state, and the CCX PCX destination FIFOs
  // (post-grant in-flight state the bus does not show).  The frozen
  // silicon RTL is untouched: the occupancy state already exists in
  // the RTL modules - the direction of "export idle/pending state"
  // is met by observing it, not by modifying the design.
  //
  // Methodology was instrument-first: the +scb_census print at drain
  // time probed mmio_sub, mem_evict and mmio_xcore-legacy BEFORE
  // anything was wired in.  Every candidate read idle in healthy
  // lanes.  One false negative was caught by construction: the
  // channel's wvalid is set on write start and never cleared (nor
  // reset) - it is a write-data-valid qualifier while busy, not
  // occupancy, so it must not participate in the idle condition
  // (wr_busy === 0 is the correct write-side idle; the fill-side
  // pipeline tail past active dropping is covered transitively by
  // the L2 fill-buffer occupancy, which only clears after the fill
  // lands in the cache).
  //
  // +scb_census remains as permanent diagnostics: on the drained
  // path it confirms deepq=1, on the DRAIN TIMEOUT path it names
  // which deep structure was still occupied.
  //
  // Idle polarity: counts/valids == 0; lsu_stb_empty == 4'b1111.
  // === keeps X conservative (X reads as NOT idle).
  // ------------------------------------------------------------------
  wire [3:0] p5_mb_idle = {
    (cmp_top.iop.sctag3.mbctl.mb_count_c4 === 5'd0) && (cmp_top.iop.sctag3.mbctl.mb_valid === 16'h0000),
    (cmp_top.iop.sctag2.mbctl.mb_count_c4 === 5'd0) && (cmp_top.iop.sctag2.mbctl.mb_valid === 16'h0000),
    (cmp_top.iop.sctag1.mbctl.mb_count_c4 === 5'd0) && (cmp_top.iop.sctag1.mbctl.mb_valid === 16'h0000),
    (cmp_top.iop.sctag0.mbctl.mb_count_c4 === 5'd0) && (cmp_top.iop.sctag0.mbctl.mb_valid === 16'h0000)};
  wire [3:0] p5_fb_idle = {
    (cmp_top.iop.sctag3.fbctl.fb_count === 4'd0),
    (cmp_top.iop.sctag2.fbctl.fb_count === 4'd0),
    (cmp_top.iop.sctag1.fbctl.fb_count === 4'd0),
    (cmp_top.iop.sctag0.fbctl.fb_count === 4'd0)};
  wire [3:0] p5_wb_idle = {
    (cmp_top.iop.sctag3.wbctl.wb_count === 4'd0) && (cmp_top.iop.sctag3.wbctl.or_wb_valid === 1'b0) && (cmp_top.iop.sctag3.rdmatctl.rdma_dram_req === 4'h0),
    (cmp_top.iop.sctag2.wbctl.wb_count === 4'd0) && (cmp_top.iop.sctag2.wbctl.or_wb_valid === 1'b0) && (cmp_top.iop.sctag2.rdmatctl.rdma_dram_req === 4'h0),
    (cmp_top.iop.sctag1.wbctl.wb_count === 4'd0) && (cmp_top.iop.sctag1.wbctl.or_wb_valid === 1'b0) && (cmp_top.iop.sctag1.rdmatctl.rdma_dram_req === 4'h0),
    (cmp_top.iop.sctag0.wbctl.wb_count === 4'd0) && (cmp_top.iop.sctag0.wbctl.or_wb_valid === 1'b0) && (cmp_top.iop.sctag0.rdmatctl.rdma_dram_req === 4'h0)};
  wire [3:0] p5_oq_idle = {
    (cmp_top.iop.sctag3.oqctl.oq_count_p === 5'd0) && (|{cmp_top.iop.sctag3.oqctl.xbar7_cnt,cmp_top.iop.sctag3.oqctl.xbar6_cnt,cmp_top.iop.sctag3.oqctl.xbar5_cnt,cmp_top.iop.sctag3.oqctl.xbar4_cnt,cmp_top.iop.sctag3.oqctl.xbar3_cnt,cmp_top.iop.sctag3.oqctl.xbar2_cnt,cmp_top.iop.sctag3.oqctl.xbar1_cnt,cmp_top.iop.sctag3.oqctl.xbar0_cnt} === 1'b0),
    (cmp_top.iop.sctag2.oqctl.oq_count_p === 5'd0) && (|{cmp_top.iop.sctag2.oqctl.xbar7_cnt,cmp_top.iop.sctag2.oqctl.xbar6_cnt,cmp_top.iop.sctag2.oqctl.xbar5_cnt,cmp_top.iop.sctag2.oqctl.xbar4_cnt,cmp_top.iop.sctag2.oqctl.xbar3_cnt,cmp_top.iop.sctag2.oqctl.xbar2_cnt,cmp_top.iop.sctag2.oqctl.xbar1_cnt,cmp_top.iop.sctag2.oqctl.xbar0_cnt} === 1'b0),
    (cmp_top.iop.sctag1.oqctl.oq_count_p === 5'd0) && (|{cmp_top.iop.sctag1.oqctl.xbar7_cnt,cmp_top.iop.sctag1.oqctl.xbar6_cnt,cmp_top.iop.sctag1.oqctl.xbar5_cnt,cmp_top.iop.sctag1.oqctl.xbar4_cnt,cmp_top.iop.sctag1.oqctl.xbar3_cnt,cmp_top.iop.sctag1.oqctl.xbar2_cnt,cmp_top.iop.sctag1.oqctl.xbar1_cnt,cmp_top.iop.sctag1.oqctl.xbar0_cnt} === 1'b0),
    (cmp_top.iop.sctag0.oqctl.oq_count_p === 5'd0) && (|{cmp_top.iop.sctag0.oqctl.xbar7_cnt,cmp_top.iop.sctag0.oqctl.xbar6_cnt,cmp_top.iop.sctag0.oqctl.xbar5_cnt,cmp_top.iop.sctag0.oqctl.xbar4_cnt,cmp_top.iop.sctag0.oqctl.xbar3_cnt,cmp_top.iop.sctag0.oqctl.xbar2_cnt,cmp_top.iop.sctag0.oqctl.xbar1_cnt,cmp_top.iop.sctag0.oqctl.xbar0_cnt} === 1'b0)};
  wire [3:0] p5_iq_idle = {
    (cmp_top.iop.sctag3.iqctl.que_cnt === 5'd0),
    (cmp_top.iop.sctag2.iqctl.que_cnt === 5'd0),
    (cmp_top.iop.sctag1.iqctl.que_cnt === 5'd0),
    (cmp_top.iop.sctag0.iqctl.que_cnt === 5'd0)};
`ifdef RTL_AXI_DRAM
  wire [3:0] p5_dram_idle = {
    (cmp_top.iop.dram13.aximem.l2mem_ad1.ord_cnt === 4'd0) && (cmp_top.iop.dram13.aximem.l2mem_ad1.wstate === 2'd0) && (cmp_top.iop.dram13.aximem.l2mem_ad1.wpending === 1'b0) && (cmp_top.iop.dram13.aximem.l2mem_ad1.em_active === 1'b0) && (cmp_top.iop.dram13.aximem.l2mem_ad1.ri_valid === 1'b0) && (cmp_top.iop.dram13.aximem.l2mem_lm1.rdq_cnt === 4'd0) && (cmp_top.iop.dram13.aximem.l2mem_lm1.wfsm === 3'd0),
    (cmp_top.iop.dram13.aximem.l2mem_ad0.ord_cnt === 4'd0) && (cmp_top.iop.dram13.aximem.l2mem_ad0.wstate === 2'd0) && (cmp_top.iop.dram13.aximem.l2mem_ad0.wpending === 1'b0) && (cmp_top.iop.dram13.aximem.l2mem_ad0.em_active === 1'b0) && (cmp_top.iop.dram13.aximem.l2mem_ad0.ri_valid === 1'b0) && (cmp_top.iop.dram13.aximem.l2mem_lm0.rdq_cnt === 4'd0) && (cmp_top.iop.dram13.aximem.l2mem_lm0.wfsm === 3'd0),
    (cmp_top.iop.dram02.aximem.l2mem_ad1.ord_cnt === 4'd0) && (cmp_top.iop.dram02.aximem.l2mem_ad1.wstate === 2'd0) && (cmp_top.iop.dram02.aximem.l2mem_ad1.wpending === 1'b0) && (cmp_top.iop.dram02.aximem.l2mem_ad1.em_active === 1'b0) && (cmp_top.iop.dram02.aximem.l2mem_ad1.ri_valid === 1'b0) && (cmp_top.iop.dram02.aximem.l2mem_lm1.rdq_cnt === 4'd0) && (cmp_top.iop.dram02.aximem.l2mem_lm1.wfsm === 3'd0),
    (cmp_top.iop.dram02.aximem.l2mem_ad0.ord_cnt === 4'd0) && (cmp_top.iop.dram02.aximem.l2mem_ad0.wstate === 2'd0) && (cmp_top.iop.dram02.aximem.l2mem_ad0.wpending === 1'b0) && (cmp_top.iop.dram02.aximem.l2mem_ad0.em_active === 1'b0) && (cmp_top.iop.dram02.aximem.l2mem_ad0.ri_valid === 1'b0) && (cmp_top.iop.dram02.aximem.l2mem_lm0.rdq_cnt === 4'd0) && (cmp_top.iop.dram02.aximem.l2mem_lm0.wfsm === 3'd0)};
`else
  wire [3:0] p5_dram_idle = {
    (cmp_top.iop.dram13.l2mem_ch1.q_cnt === 4'd0) && (cmp_top.iop.dram13.l2mem_ch1.active === 1'b0) && (cmp_top.iop.dram13.l2mem_ch1.wr_busy === 1'b0),
    (cmp_top.iop.dram13.l2mem_ch0.q_cnt === 4'd0) && (cmp_top.iop.dram13.l2mem_ch0.active === 1'b0) && (cmp_top.iop.dram13.l2mem_ch0.wr_busy === 1'b0),
    (cmp_top.iop.dram02.l2mem_ch1.q_cnt === 4'd0) && (cmp_top.iop.dram02.l2mem_ch1.active === 1'b0) && (cmp_top.iop.dram02.l2mem_ch1.wr_busy === 1'b0),
    (cmp_top.iop.dram02.l2mem_ch0.q_cnt === 4'd0) && (cmp_top.iop.dram02.l2mem_ch0.active === 1'b0) && (cmp_top.iop.dram02.l2mem_ch0.wr_busy === 1'b0)};
`endif
  wire [3:0] p5_core_idle = {
    (cmp_top.iop.sparc0.ifu.ifqctl.mil_valid_s === 4'b0000),
    (cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.dfq_vld_entry_exists === 1'b0) && (cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.lsu_dfq_vld === 1'b0),
    // SMT=1: the T1..T3 store buffers do not exist.  In the SMT1 branch
    // of lsu.v (g_b6) stb_ctl1..3 leave .lsu_stb_empty() OPEN
    // (lsu.v:4220/4310/4400), so lsu_stb_empty[3:1] is Z in that build
    // (only bit 0 is driven, lsu.v:4126) and the `=== 4'b1111` test can
    // never be true - the quiescence detector then reports a DRAIN
    // TIMEOUT on a run whose core is genuinely idle (the SMT=1 cell of
    // the configuration matrix hit exactly that: DIAG PASS followed by
    // "DRAIN TIMEOUT ... core=1101").  The upstream RTL is frozen, so the
    // bench checks only the bit that EXISTS in this configuration; the
    // Z is reported as an upstream output-hygiene defect
    // (design/sys/iop/sparc/lsu/rtl/lsu.v, SMT1 g_b0: tie
    // lsu_stb_empty[3:1] = 3'b111 next to the lsu_stbcnt1..3 tie-offs).
`ifdef SPARC_1THREAD
    (cmp_top.iop.sparc0.lsu.lsu_stb_empty[0] === 1'b1),
`else
    (cmp_top.iop.sparc0.lsu.lsu_stb_empty === 4'b1111),
`endif
    (cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.ld0_pkt_vld === 1'b0) && (cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.ld1_pkt_vld === 1'b0) && (cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.ld2_pkt_vld === 1'b0) && (cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.ld3_pkt_vld === 1'b0)};
`ifdef RTL_SPARC1
  wire [3:0] p5_core1_idle = {
    (cmp_top.iop.sparc1.ifu.ifqctl.mil_valid_s === 4'b0000),
    (cmp_top.iop.sparc1.lsu.`LSUX_B2.qctl2.dfq_vld_entry_exists === 1'b0) && (cmp_top.iop.sparc1.lsu.`LSUX_B2.qctl2.lsu_dfq_vld === 1'b0),
    // mirror of the SMT=1 store-buffer-empty treatment above
`ifdef SPARC_1THREAD
    (cmp_top.iop.sparc1.lsu.lsu_stb_empty[0] === 1'b1),
`else
    (cmp_top.iop.sparc1.lsu.lsu_stb_empty === 4'b1111),
`endif
    (cmp_top.iop.sparc1.lsu.`LSUX_QCTL.qctl1.ld0_pkt_vld === 1'b0) && (cmp_top.iop.sparc1.lsu.`LSUX_QCTL.qctl1.ld1_pkt_vld === 1'b0) && (cmp_top.iop.sparc1.lsu.`LSUX_QCTL.qctl1.ld2_pkt_vld === 1'b0) && (cmp_top.iop.sparc1.lsu.`LSUX_QCTL.qctl1.ld3_pkt_vld === 1'b0)};
`else
  wire [3:0] p5_core1_idle = 4'b1111;
`endif
  // CCX PCX destination FIFOs: post-grant in-flight state the bus
  // does not show.  CPX has no occupancy state at all in the CCX
  // (purely combinational after grant - covered from the producer
  // side by the sctag xbar counters above).
  wire [4:0] p5_ccx_idle = {
    (cmp_top.iop.ccx.pcx.arb4.arbctl.fifo_valid === 1'b0),
    (cmp_top.iop.ccx.pcx.arb3.arbctl.fifo_valid === 1'b0),
    (cmp_top.iop.ccx.pcx.arb2.arbctl.fifo_valid === 1'b0),
    (cmp_top.iop.ccx.pcx.arb1.arbctl.fifo_valid === 1'b0),
    (cmp_top.iop.ccx.pcx.arb0.arbctl.fifo_valid === 1'b0)};
  wire p5_deep_quiet = (&p5_mb_idle) && (&p5_fb_idle) && (&p5_wb_idle) &&
                       (&p5_oq_idle) && (&p5_iq_idle) && (&p5_dram_idle) &&
                       (&p5_core_idle) && (&p5_core1_idle) && (&p5_ccx_idle);
  reg scb_census;
  initial scb_census = $test$plusargs("scb_census") ? 1'b1 : 1'b0;
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if (!diag_done && fail_code != 32'h0) begin
      diag_done = 1'b1;
      $display("[cmp_top_env] DIAG FAIL (%0d thread(s)): fail_code=%h seen=%b",
               por_threads, fail_code, seen_thr_mask);
    end else if (!diag_done && seen_thr_mask == exp_thr_mask) begin
      diag_done = 1'b1;
      $display("[cmp_top_env] DIAG PASS (%0d thread(s)): seen=%b",
               por_threads, seen_thr_mask);
    end
    // R4-P0-2: quiescence-based drain between the verdict and the
    // summary.  Any activity restarts the quiet counter; the summary
    // follows scb_quiet_n consecutive quiet cycles.  Still busy
    // scb_drain_n cycles after the verdict means wedged, not drained:
    // latch it, say so, and let CMP_ERR_RE fail the run.
    if (diag_done && !scb_drained && !scb_drain_to) begin
      if (sys_quiet) begin
        scb_quiet_ct = scb_quiet_ct + 1;
        if (scb_quiet_ct >= scb_quiet_n)
          scb_drained = 1'b1;
      end else
        scb_quiet_ct = 0;
      scb_drain_ct = scb_drain_ct + 1;
      // a same-cycle quiesce must not also latch the timeout (possible
      // only with a tight +scb_drain on a healthy run: quiet_n >= drain_n)
      if (!scb_drained && scb_drain_ct >= scb_drain_n) begin
        scb_drain_to = 1'b1;
`ifndef RTL_IOBDG
        $display("[cmp_top_env] DRAIN TIMEOUT: %0d cycles after verdict and the system never quiesced (quiet=%0d/%0d, proto rcnt=%0d outstanding=%0d, legacy q_cnt=%0d q_hold=%0d) - run is RED",
                 scb_drain_ct, scb_quiet_ct, scb_quiet_n,
                 u_tb_lsu_protocol.rcnt, u_tb_lsu_protocol.outstanding,
                 q_cnt, q_hold);
`else
        $display("[cmp_top_env] DRAIN TIMEOUT: %0d cycles after verdict and the system never quiesced (quiet=%0d/%0d, legacy q_cnt=%0d q_hold=%0d) - run is RED",
                 scb_drain_ct, scb_quiet_ct, scb_quiet_n,
                 q_cnt, q_hold);
`endif
        // P0-5: on the timeout path the census is diagnostic gold -
        // it names which deep structures were still occupied when the
        // external detector gave up.
        if (scb_census)
          $display("[cmp_top_env] P5CENSUS-TO t=%0t mb=%b fb=%b wb=%b oq=%b iq=%b dram=%b core=%b core1=%b ccx=%b deepq=%b",
                   $time, p5_mb_idle, p5_fb_idle, p5_wb_idle, p5_oq_idle,
                   p5_iq_idle, p5_dram_idle, p5_core_idle, p5_core1_idle,
                   p5_ccx_idle, p5_deep_quiet);
        // arch-4.1: miss-buffer microstate dump (task below) - the
        // capture list that separates the CAS-deadlock hypotheses.
        if (scb_census) mbstate_dump;
      end
    end
    if (diag_done && scb_drained && !scb_stbchk) begin
      // P0-5 instrument-first census: at the moment the EXTERNAL
      // detector declares quiescence, dump the deep-state idle bits.
      // Bit vectors are {partition-or-bit3..0} order per the wire
      // declarations; 1 = idle.  deepq=1 means every deep structure
      // also reads empty.  Any bit that is 0 in HEALTHY passing lanes
      // across the matrix is a candidate for exclusion (perpetual or
      // X-contaminated); bits that are reliably 1 are the ones that
      // will join sys_quiet.
      if (scb_census)
        $display("[cmp_top_env] P5CENSUS t=%0t mb=%b fb=%b wb=%b oq=%b iq=%b dram=%b core=%b core1=%b ccx=%b deepq=%b",
                 $time, p5_mb_idle, p5_fb_idle, p5_wb_idle, p5_oq_idle,
                 p5_iq_idle, p5_dram_idle, p5_core_idle, p5_core1_idle,
                 p5_ccx_idle, p5_deep_quiet);
      // post-D P0-1: the external quiescence detector cannot see a
      // store that was consumed INSIDE the core.  After 512
      // consecutive quiet cycles every thread's store buffer must be
      // empty; residue here is a permanently wedged STB entry - the
      // signature of ack-accounting defect classes like the R14
      // CSR-window double-ack (over-retire -> stbcnt underflow ->
      // wm_stbwait).  Checked on the drained path only: the DRAIN
      // TIMEOUT path never reached quiescence, so non-zero there
      // carries no additional information.
      scb_stbchk = 1'b1;
      if (cmp_top.iop.sparc0.lsu.lsu_ifu_stbcnt0 !== 4'd0 ||
          cmp_top.iop.sparc0.lsu.lsu_ifu_stbcnt1 !== 4'd0 ||
          cmp_top.iop.sparc0.lsu.lsu_ifu_stbcnt2 !== 4'd0 ||
          cmp_top.iop.sparc0.lsu.lsu_ifu_stbcnt3 !== 4'd0)
        $display("[cmp_top_env] STB RESIDUE: core0 store buffer not empty at quiescent drain (t0=%h t1=%h t2=%h t3=%h)",
                 cmp_top.iop.sparc0.lsu.lsu_ifu_stbcnt0,
                 cmp_top.iop.sparc0.lsu.lsu_ifu_stbcnt1,
                 cmp_top.iop.sparc0.lsu.lsu_ifu_stbcnt2,
                 cmp_top.iop.sparc0.lsu.lsu_ifu_stbcnt3);
`ifdef RTL_SPARC1
      if (cmp_top.iop.sparc1.lsu.lsu_ifu_stbcnt0 !== 4'd0 ||
          cmp_top.iop.sparc1.lsu.lsu_ifu_stbcnt1 !== 4'd0 ||
          cmp_top.iop.sparc1.lsu.lsu_ifu_stbcnt2 !== 4'd0 ||
          cmp_top.iop.sparc1.lsu.lsu_ifu_stbcnt3 !== 4'd0)
        $display("[cmp_top_env] STB RESIDUE: core1 store buffer not empty at quiescent drain (t0=%h t1=%h t2=%h t3=%h)",
                 cmp_top.iop.sparc1.lsu.lsu_ifu_stbcnt0,
                 cmp_top.iop.sparc1.lsu.lsu_ifu_stbcnt1,
                 cmp_top.iop.sparc1.lsu.lsu_ifu_stbcnt2,
                 cmp_top.iop.sparc1.lsu.lsu_ifu_stbcnt3);
`endif
    end
    if (diag_done && (scb_drained || scb_drain_to) && !scb_summed) begin
      scb_summed = 1'b1;
      $display("[cmp_top_env] SCB SUMMARY write-backs=%0d words-checked=%0d data-mismatch=%0d mem-mismatch=%0d overflow=%0d",
               scb_wb_n, scb_word_n, scb_bad_n, scb_mem_bad_n, scb_ovf);
      // P0 (item 6): counters alone were silent - a mismatch or a
      // scoreboard overflow only showed up as numbers in this summary,
      // and a runner grepping verdicts called the run green.  Every
      // non-zero defect is now an explicit failure line.
      if (scb_bad_n != 0)
        $display("[cmp_top_env] SCB FAIL SUMMARY: %0d committed word(s) != recorded store(s)",
                 scb_bad_n);
      if (scb_mem_bad_n != 0)
        $display("[cmp_top_env] SCB FAIL SUMMARY: %0d write-back(s) where memory != committed line",
                 scb_mem_bad_n);
      if (scb_ovf != 0)
        $display("[cmp_top_env] SCB FAIL SUMMARY: scoreboard overflow, %0d store(s) unrecorded",
                 scb_ovf);
`ifdef RTL_AXI_DRAM
      // round-30 retry observability: print only nonzero counts, so
      // error-free frozen lanes produce no new output at all.
      for (mri = 0; mri < 4; mri = mri + 1)
        if (memretry_n[mri] != 0)
          $display("[cmp_top_env] MEMRETRY ch=%0d count=%0d", mri, memretry_n[mri]);
`endif
      be_dump_arrays;
    end
    if (scb_summed && finish_on_diag && !finish_done) begin
      // Nothing behind this point is under test; without this the sim would
      // grind to +max_cycle long after the result is known, and a passing
      // run would look like a timeout to the regression driver.  R2-P0-3:
      // finish follows the drained+summed scoreboard, not the verdict.
      finish_done = 1'b1;
      // R2-P1-1: backpressure coverage report (protocol mode only -
      // legacy keeps the responder in reset, its counters read 0).
`ifndef RTL_IOBDG
      if (tb_lsu_on) u_tb_lsu_protocol.proto_report;
`endif
      #100000;   // 100 ns: let the pending $display drain
      $finish;
    end
  end

  // Smoke window: stop after reset release + SJM trigger.
  // (jbus_grst_l deasserts a few us after POR - efc/efuse readout chain.)
  initial begin
    #20000000;
    if ($test$plusargs("no_smoke_finish")) begin
      $display("[cmp_top_env] smoke finish skipped (+no_smoke_finish)");
    end else begin
      $display("[cmp_top_env] CMP-ENV SMOKE END at %0t - elaborate+reset+SJM OK",
               $time);
      $finish;
    end
  end

  // Watchdog
  reg [63:0] watchdog_ps;
  initial begin
    // R12: raised from #40000000 - interrupt diags poll uncached DRAM at
    // ~130k time units per loop iteration and need multi-window negative
    // margins.  Provably inert for every frozen lane: no R9 baseline log
    // ever printed WATCHDOG and the longest finish is 19089500.
    // R31: the real-boot ROM stub costs ~1.4M time units per serial-ROM
    // instruction; a boot-to-DRAM diag needs ~100M before it can even
    // reach the fast memory path.  IOBDG default raised accordingly;
    // +watchdog_ps overrides either way.  Std-config default unchanged.
    if (!$value$plusargs("watchdog_ps=%d", watchdog_ps)) begin
`ifdef RTL_IOBDG
      // measured thread-0 verdict milestone ~99.6M (ioboot v3); woken
      // threads start their own ~81M ROM-stub serial boot at ~100M and
      // share the single SPI slave, so their milestones project past
      // 200M.  450M covers with margin.
      watchdog_ps = 450000000;
`else
      watchdog_ps = 80000000;
`endif
    end
    #(watchdog_ps);
    $display("[cmp_top_env] WATCHDOG timeout");
    if (scb_census) begin
      $display("[cmp_top_env] P5CENSUS-WD t=%0t mb=%b fb=%b wb=%b oq=%b iq=%b dram=%b core=%b core1=%b ccx=%b deepq=%b",
               $time, p5_mb_idle, p5_fb_idle, p5_wb_idle, p5_oq_idle,
               p5_iq_idle, p5_dram_idle, p5_core_idle, p5_core1_idle,
               p5_ccx_idle, p5_deep_quiet);
      mbstate_dump;
    end
`ifndef RTL_IOBDG
    if (tb_lsu_on) u_tb_lsu_protocol.proto_report;
`endif
    $finish;
  end

  //---------------------------------------------------------------
  // SJM slave agents (cmp_top.v:1221-1240 and 1303-1322, verbatim)
  //---------------------------------------------------------------
  jp_sjm j_sjm_4 (
                 .j_id        (3'b100),
                 .j_req_in_l  (j_req_in_l_4),
                 .j_req_out_l (j_req_out_l_4),  //output
                 .j_ad        (J_AD),          //inout
                 .j_adp       (J_ADP),         //inout
                 .j_adtype    (J_ADTYPE),      //inout
                 .j_pack0     (J_PACK0),      //inout
                 .j_pack1     (J_PACK1),      //inout
                 .j_pack2     (j_pack2),      //inout
                 .j_pack3     (j_pack3),      //inout
                 .j_pack4     (J_PACK4),      //inout
                 .j_pack5     (J_PACK5),      //inout
                 .j_pack6     (j_pack6),      //inout
                 .j_change_l  (j_change_l),      //inout
                 .j_rst_l     (j_rst_l),        //inout
                 .j_por_l     (jbus_j_por_l),        //inout
                 .j_clk       (jbus_j_clk),
                 .pwr_ok      (pwrok)
                 );

  jp_sjm j_sjm_5 (
                 .j_id        (3'b101),
                 .j_req_in_l  (j_req_in_l_5),
                 .j_req_out_l (j_req_out_l_5),  //output
                 .j_ad        (J_AD),          //inout
                 .j_adp       (J_ADP),         //inout
                 .j_adtype    (J_ADTYPE),      //inout
                 .j_pack0     (J_PACK0),      //inout
                 .j_pack1     (J_PACK1),      //inout
                 .j_pack2     (j_pack2),      //inout
                 .j_pack3     (j_pack3),      //inout
                 .j_pack4     (J_PACK4),      //inout
                 .j_pack5     (J_PACK5),      //inout
                 .j_pack6     (j_pack6),      //inout
                 .j_change_l  (j_change_l),      //inout
                 .j_rst_l     (j_rst_l),        //inout
                 .j_por_l     (jbus_j_por_l),        //inout
                 .j_clk       (jbus_j_clk),
                 .pwr_ok      (pwrok)
                 );

  //---------------------------------------------------------------
  // IVPORT debug: DDR calibration monitor (compile-time, -DDDR_DBG).
  // Prints per-channel DRAM commands and returned read data at the
  // pad level, used to calibrate the PA -> (channel,row,col,bank)
  // mapping implemented in port/pli/init_jbus_model_vpi.c.
  //---------------------------------------------------------------
`ifdef DDR_DBG
  // polled reset-state tracker (XMR events are unreliable in iverilog)
  reg dbg_cmp_grst_q = 1'bx, dbg_dram_grst_q = 1'bx;
  always @(posedge dram_gclk) begin
    if (dbg_cmp_grst_q !== iop.cmp_grst_out_l) begin
      dbg_cmp_grst_q = iop.cmp_grst_out_l;
      $display("[DDR_DBG] %0t cmp_grst_out_l -> %b", $time, iop.cmp_grst_out_l);
    end
    if (dbg_dram_grst_q !== iop.dram_grst_l) begin
      dbg_dram_grst_q = iop.dram_grst_l;
      $display("[DDR_DBG] %0t dram_grst_l -> %b", $time, iop.dram_grst_l);
    end
  end
  reg [127:0] dbg_dq_d [0:3];
  reg [15:0]  dbg_cb_d [0:3];
  reg [127:0] dbg_dq_q [0:3];
  reg [15:0]  dbg_cb_q [0:3];

  task dbg_cmd;
    input ch;
    input [3:0] cs_l;
    input ras, cas, we;
    input [2:0] ba;
    input [14:0] addr;
    begin
      if (cs_l[0] == 1'b0) begin
        if ({ras, cas, we} == 3'b011) $display("[DDR_DBG] %0t CH%0d RAS  ba=%h addr=%h", $time, ch, ba, addr);
        else if ({ras, cas, we} == 3'b101) $display("[DDR_DBG] %0t CH%0d READ ba=%h addr=%h", $time, ch, ba, addr);
        else if ({ras, cas, we} == 3'b100) $display("[DDR_DBG] %0t CH%0d WRITE ba=%h addr=%h", $time, ch, ba, addr);
        else if ({ras, cas, we} == 3'b000) $display("[DDR_DBG] %0t CH%0d SETUP ba=%h addr=%h", $time, ch, ba, addr);
      end
    end
  endtask

  always @(posedge dram_gclk) begin
    dbg_cmd(0, iop.DRAM0_CS_L, iop.DRAM0_RAS_L, iop.DRAM0_CAS_L, iop.DRAM0_WE_L, iop.DRAM0_BA, iop.DRAM0_ADDR);
    dbg_cmd(1, iop.DRAM1_CS_L, iop.DRAM1_RAS_L, iop.DRAM1_CAS_L, iop.DRAM1_WE_L, iop.DRAM1_BA, iop.DRAM1_ADDR);
    dbg_cmd(2, iop.DRAM2_CS_L, iop.DRAM2_RAS_L, iop.DRAM2_CAS_L, iop.DRAM2_WE_L, iop.DRAM2_BA, iop.DRAM2_ADDR);
    dbg_cmd(3, iop.DRAM3_CS_L, iop.DRAM3_RAS_L, iop.DRAM3_CAS_L, iop.DRAM3_WE_L, iop.DRAM3_BA, iop.DRAM3_ADDR);
  end

  // sample returned read data on DQS edges (dimm0 strobe = DQS[18])
  always @(posedge DRAM0_DQS[18]) begin dbg_dq_d[0] = DRAM0_DQ; dbg_cb_d[0] = DRAM0_CB; end
  always @(posedge DRAM1_DQS[8])  begin dbg_dq_d[1] = DRAM1_DQ; dbg_cb_d[1] = DRAM1_CB; end
  always @(posedge DRAM2_DQS[18]) begin dbg_dq_d[2] = DRAM2_DQ; dbg_cb_d[2] = DRAM2_CB; end
  always @(posedge DRAM3_DQS[18]) begin dbg_dq_d[3] = DRAM3_DQ; dbg_cb_d[3] = DRAM3_CB; end

  always @(posedge dram_gclk) begin
    if (dbg_dq_d[0] !== dbg_dq_q[0] && dbg_dq_d[0] !== 128'bx) begin
      dbg_dq_q[0] = dbg_dq_d[0];
      $display("[DDR_DBG] %0t CH0 DATA dq=%h cb=%h", $time, dbg_dq_d[0], dbg_cb_d[0]);
    end
    if (dbg_dq_d[1] !== dbg_dq_q[1] && dbg_dq_d[1] !== 128'bx) begin
      dbg_dq_q[1] = dbg_dq_d[1];
      $display("[DDR_DBG] %0t CH1 DATA dq=%h cb=%h", $time, dbg_dq_d[1], dbg_cb_d[1]);
    end
    if (dbg_dq_d[2] !== dbg_dq_q[2] && dbg_dq_d[2] !== 128'bx) begin
      dbg_dq_q[2] = dbg_dq_d[2];
      $display("[DDR_DBG] %0t CH2 DATA dq=%h cb=%h", $time, dbg_dq_d[2], dbg_cb_d[2]);
    end
    if (dbg_dq_d[3] !== dbg_dq_q[3] && dbg_dq_d[3] !== 128'bx) begin
      dbg_dq_q[3] = dbg_dq_d[3];
      $display("[DDR_DBG] %0t CH3 DATA dq=%h cb=%h", $time, dbg_dq_d[3], dbg_cb_d[3]);
    end
  end

  // ---- clock-chain probe: do the CTU/PLL clocks ever toggle? -------------
  // The whole cmp domain sits behind cmp_grst_out_l, a clocked flop fed by
  // cmp_gclk.  If cmp_gclk (or the PLL feeding it) never toggles, every
  // cmp-domain reset stays asserted forever -> the "ctu/efc chain" blocker.
  reg [31:0] cnt_cmp_gclk  = 0;
  reg [31:0] cnt_jbus_gclk = 0;
  reg [31:0] cnt_dram_gclk = 0;
  reg [31:0] cnt_pll       = 0;
  always @(posedge iop.cmp_gclk)  cnt_cmp_gclk  = cnt_cmp_gclk + 1;
  always @(posedge iop.jbus_gclk) cnt_jbus_gclk = cnt_jbus_gclk + 1;
  always @(posedge iop.dram_gclk) cnt_dram_gclk = cnt_dram_gclk + 1;
  // pll_clk_out is the clkgn input upstream of the cmp/jbus/dram gclks
  // (driven by u_pll inside ctu; instance path is iop.ctu.ctu_clsp).
  always @(posedge iop.ctu.ctu_clsp.pll_clk_out) cnt_pll = cnt_pll + 1;

  initial begin : clk_chain_probe
    integer t;
    reg l_cmp, l_jb, l_dr, l_pwron, l_jrst;
    for (t = 0; t < 6; t = t + 1) begin
      #4000000;  // 4 us per sample
      l_cmp  = iop.cmp_grst_out_l;
      l_jb   = iop.jbus_grst_l;
      l_dr   = iop.dram_grst_l;
      l_pwron= PWRON_RST_L;
      l_jrst = J_RST_L;
      $display("[CLKCHAIN] t=%0t pwron=%b jrst=%b | cmp_gclk_cnt=%0d jbus_gclk_cnt=%0d dram_gclk_cnt=%0d pll_cnt=%0d | cmp_grst=%b jbus_grst=%b dram_grst=%b",
               $time, l_pwron, l_jrst,
               cnt_cmp_gclk, cnt_jbus_gclk, cnt_dram_gclk, cnt_pll,
               l_cmp, l_jb, l_dr);
    end
  end
  // ---- boot-state probe: how far does sparc0 get after grst release? -----
  initial begin : boot_state_probe
    integer tt;
    for (tt = 0; tt < 3; tt = tt + 1) begin
      if (tt == 0) #6500000; else #3500000;
      $display("[BOOT] t=%0t grst_l: cmp=%b jbus=%b dram=%b | sparc0 thr_state=%b %b %b %b (THRFSM_HALT=00010) trap_vld0=%b",
               $time,
               iop.cmp_grst_out_l, iop.jbus_grst_l, iop.dram_grst_l,
               iop.sparc0.ifu.swl.thrfsm0.thr_state,
               iop.sparc0.ifu.swl.thr1_state,
               iop.sparc0.ifu.swl.thr2_state,
               iop.sparc0.ifu.swl.thr3_state,
               iop.sparc0.tlu.tlu_ifu_trappc_vld_w1);
    end
  end
`endif // DDR_DBG


`ifdef L2_TRACE
  // First-packet probe on the tag bank: is the PCX request itself defined?
  integer l2_tr_n = 0;
  always @(posedge iop.cmp_gclk) begin
    if (l2_tr_n < 80 &&
        (cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_VLD] !== 1'b0)) begin
      l2_tr_n = l2_tr_n + 1;
      $display("L2TR t=%0t vld=%b rq=%b ad=%h iqsel=%b iqvld=%b iqvbit=%b mbc=%b stall=%b",
               $time,
               cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_VLD],
               cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_RQ_HI:`PCX_RQ_LO],
               cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_AD_HI:`PCX_AD_LO],
               cmp_top.iop.sctag0.arbctl_iqsel_px2,
               cmp_top.iop.sctag0.iq_arbctl_vld_px2,
               cmp_top.iop.sctag0.iq_arbctl_vbit_px2,
               cmp_top.iop.sctag0.arbctl_mb_camen_px2,
               cmp_top.iop.sctag0.sctag_pcx_stall_pq);
    end
  end
`endif

  // R31 pass-4: the csr_l2_control force is ELIMINATED.  It was load-
  // bearing only in the pre-coverage world (dffe_s_por0 has no async
  // reset; enable-gated X persistence in zero-init sim).  Under the
  // RTL_ANY_POR_INIT coverage (round 27) the flop powers up at its
  // silicon POR value 1 (L2 on, sctag_csr.v:249-256) and the force was
  // vacuous ever since - proven by ablation: fp_cmp proto PASS fin
  // 14718500 byte-equal-fin with and without it (r31csrabl matrix).
`ifdef L2_TRACE2
  // Probe A: every valid packet arriving at bank0 after 4us (does the store arrive?)
  integer l2pkt_n0 = 0;
  always @(posedge iop.cmp_gclk) begin
    if (l2pkt_n0 < 12 && $time >= 4000000 &&
        cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_VLD] === 1'b1) begin
      l2pkt_n0 = l2pkt_n0 + 1;
      $display("L2PKT b0 t=%0t rq=%b ad=%h way=%b temp=%b sls=%b mbs=%b wbf=%b",
        $time,
        cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_RQ_HI:`PCX_RQ_LO],
        cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_AD_HI:`PCX_AD_LO],
        cmp_top.iop.sctag0.tagctl.scdata_way_sel_c2,
        cmp_top.iop.sctag0.tagctl.temp_way_sel_c2,
        cmp_top.iop.sctag0.arbctl.sel_lkup_stalled_tag_px2,
        cmp_top.iop.sctag0.arbctl.mbsel_px2,
        cmp_top.iop.sctag0.arbctl.wbctl_arbctl_full_px1);
    end
  end
  // Probe G2: event-based DRAM read request / fill return / write / ack
  integer l2rqa_n = 0, l2rt_n = 0, l2wr_n = 0, l2ak_n = 0;
  always @(posedge cmp_top.iop.sctag0_dram02_rd_req_d1) begin
    if (l2rqa_n < 30) begin
      l2rqa_n = l2rqa_n + 1;
      $display("L2RQ2 t=%0t ad=%h id=%h dummy=%b", $time,
        cmp_top.iop.sctag0_dram02_addr_d1, cmp_top.iop.sctag0_dram02_rd_req_id_d1[2:0],
        cmp_top.iop.sctag0_dram02_rd_dummy_req_d1);
    end
  end
  // Probe H2: fill-beat and miss-buffer write detail
  integer l2h2_n = 0;
  always @(posedge iop.cmp_gclk) begin
    if (l2h2_n < 120 && $time >= 5180000 && $time <= 5400000) begin
      l2h2_n = l2h2_n + 1;
      $display("L2H2 t=%0t rs=%0d dv=%b cid=%h mbv=%h ins=%h wr=%b nwr=%h ack=%b pk=%b lp=%b lw=%b avail=%b",
        $time, 2'd0,
        cmp_top.iop.dram02_sctag0_data_vld_r0,
        cmp_top.iop.dram02_sctag0_chunk_id_r0,
        cmp_top.iop.sctag0.mbctl.mb_data_vld,
        cmp_top.iop.sctag0.mbctl.insert_ptr_c8,
        cmp_top.iop.sctag0.mbctl.mbdata_wr_en_c8,
        cmp_top.iop.sctag0.tagctl.sctag_scbuf_fbwr_wen_r1,
        cmp_top.iop.sctag0.tagctl.ff_scbuf_fbwr_wen_r2.q,
        cmp_top.iop.dram02_sctag0_wr_ack,
        cmp_top.iop.sctag0.mbctl.dram_pick,
        cmp_top.iop.sctag0.mbctl.l2_pick,
        cmp_top.iop.sctag0.mbctl.l2_wait,
        cmp_top.iop.sctag0.mbctl.fbctl_mbctl_entry_avail);
    end
  end
  always @(posedge cmp_top.iop.scbuf0_dram02_data_vld_r5_d1) begin
    if (l2wr_n < 30) begin
      l2wr_n = l2wr_n + 1;
      $display("L2WR t=%0t dat=%h", $time, cmp_top.iop.scbuf0_dram02_wr_data_r5_d1);
    end
  end
  always @(posedge cmp_top.iop.dram02_sctag0_rd_ack) begin
    if (l2ak_n < 30) begin
      l2ak_n = l2ak_n + 1;
      $display("L2AK t=%0t rd_ack=1 wr_ack=%b", $time, cmp_top.iop.dram02_sctag0_wr_ack);
    end
  end
  // Probe F: ready_miss chain at the moment lq first goes X
  integer l2rm_n = 0;
  always @(posedge iop.cmp_gclk) begin
    if (l2rm_n < 30 && $time >= 4735000 && $time <= 4752000) begin
      l2rm_n = l2rm_n + 1;
      $display("L2RM t=%0t r1=%b r2=%b c0=%b c2=%b dv=%b byp=%b dmp=%b rld=%b st=%b nfl=%b dec=%h mir=%h lqi=%h",
        $time,
        cmp_top.iop.sctag0.fbctl.fbf_ready_miss_r1,
        cmp_top.iop.sctag0.mbctl.ready_miss_r2,
        cmp_top.iop.sctag0.fbctl.dram_count_state0,
        cmp_top.iop.sctag0.fbctl.dram_count_state2,
        cmp_top.iop.sctag0.fbctl.dram_data_vld_r0_d1,
        cmp_top.iop.sctag0.fbctl.l2_bypass_mode_on_d1,
        cmp_top.iop.sctag0.fbctl.l2_dir_map_on_d1,
        cmp_top.iop.sctag0.fbctl.ready_ld_r0_d1,
        cmp_top.iop.sctag0.fbctl.fb_stinst,
        cmp_top.iop.sctag0.fbctl.fb_nofill,
        cmp_top.iop.sctag0.fbctl.dec_rdreq_id_r0_d1,
        cmp_top.iop.sctag0.mbctl.mb_miss_rdy_r2,
        cmp_top.iop.sctag0.mbctl.mb_l2_ready_in);
    end
  end
  // Probe E: fbctl DRAM return-id path around the first fill return
  integer l2fb_n = 0;
  always @(posedge iop.cmp_gclk) begin
    if (l2fb_n < 40 && $time >= 4680000 && $time <= 4760000) begin
      l2fb_n = l2fb_n + 1;
      $display("L2FB t=%0t rid1=%h dec1=%h rmiss1=%b enc=%h m1=%h m2=%h m4=%h m7=%h rmiss2=%b ret=%h sent=%h fb0=%h",
        $time,
        cmp_top.iop.sctag0.fbctl.dram_rd_req_id_r0_d1,
        cmp_top.iop.sctag0.fbctl.dec_rdreq_id_r0_d1,
        cmp_top.iop.sctag0.fbctl.fbf_ready_miss_r1,
        cmp_top.iop.sctag0.fbctl.fbf_enc_ld_mbid_r1,
        cmp_top.iop.sctag0.fbctl.mux1_mbid_r1,
        cmp_top.iop.sctag0.fbctl.mux2_mbid_r1,
        cmp_top.iop.sctag0.fbctl.mbid4,
        cmp_top.iop.sctag0.fbctl.mbid7,
        cmp_top.iop.sctag0.mbctl.ready_miss_r2,
        cmp_top.iop.dram02_sctag0_rd_req_id_r0,
        cmp_top.iop.sctag0_dram02_rd_req_id_buf2,
        cmp_top.iop.sctag0.fbctl.dram_sctag_rd_req_id_r0);
    end
  end
  // Probe D: first cycles where mb_l2_ready_qual goes X (root of l2_pick X)
  integer l2rq_n = 0;
  always @(posedge iop.cmp_gclk) begin
    if (l2rq_n < 8 && $time >= 2000 &&
        (^cmp_top.iop.sctag0.mbctl.mb_l2_ready_qual) === 1'bx) begin
      l2rq_n = l2rq_n + 1;
      $display("L2RQ t=%0t lq=%h lqi=%h lqr=%h rdma=%h inp=%b rvpx0=%b cnt=%h set=%b stc=%b rset=%b mir=%h fbd=%h mbd=%h wbd=%h rdd=%h cas=%h csr=%h po1=%b lp1=%b mvl=%h cmid=%h",
        $time,
        cmp_top.iop.sctag0.mbctl.mb_l2_ready_qual,
        cmp_top.iop.sctag0.mbctl.mb_l2_ready_in,
        cmp_top.iop.sctag0.mbctl.mb_l2_ready,
        cmp_top.iop.sctag0.mbctl.mb_rdma,
        cmp_top.iop.sctag0.tagctl.rdma_vld_px0_p_in,
        cmp_top.iop.sctag0.tagctl.rdma_vld_px0_p,
        cmp_top.iop.sctag0.tagctl.rdma_cnt,
        cmp_top.iop.sctag0.tagctl.set_rdma_reg_vld_c3,
        cmp_top.iop.sctag0.tagctl.oqctl_st_complete_c7,
        cmp_top.iop.sctag0.tagctl.reset_rdma_vld_px0_p_in,
        cmp_top.iop.sctag0.mbctl.mb_miss_rdy_r2,
        cmp_top.iop.sctag0.mbctl.fb_dep_rdy_c5,
        cmp_top.iop.sctag0.mbctl.mb_dep_rdy_c4,
        cmp_top.iop.sctag0.mbctl.wbb_dep_rdy_d1,
        cmp_top.iop.sctag0.mbctl.rdmat_dep_rdy_d1,
        cmp_top.iop.sctag0.mbctl.cas2_or_pst_rdy_c8,
        cmp_top.iop.sctag0.mbctl.csr_inst_rdy,
        cmp_top.iop.sctag0.mbctl.picker_out_d1,
        cmp_top.iop.sctag0.mbctl.l2_pick_d1,
        cmp_top.iop.sctag0.mbctl.mb_valid,
        cmp_top.iop.sctag0.mbctl.csr_mbid);
    end
  end
  // Probe C: DRAM request/ack path around the store window
  integer l2dr_n = 0;
  always @(posedge iop.cmp_gclk) begin
    if (l2dr_n < 60 && $time >= 5190000 && $time <= 5210000) begin
      l2dr_n = l2dr_n + 1;
      $display("L2DR t=%0t req=%b ad=%h ack=%b ack1=%b pend=%b dpk=%b dpk2=%b lp=%b lw=%b mdr=%h avail=%b lq=%h ev=%h tc=%h dv=%h rw8=%b rw7=%b q=%b",
        $time,
        cmp_top.iop.sctag0_dram02_rd_req_buf2,
        cmp_top.iop.sctag0_dram02_addr_buf2,
        cmp_top.iop.dram02_sctag0_rd_ack,
        cmp_top.iop.sctag0.mbctl.dram_sctag_rd_ack_d1,
        cmp_top.iop.sctag0.mbctl.dram_ack_pend_state,
        cmp_top.iop.sctag0.mbctl.dram_pick,
        cmp_top.iop.sctag0.mbctl.dram_pick_2,
        cmp_top.iop.sctag0.mbctl.l2_pick,
        cmp_top.iop.sctag0.mbctl.l2_wait,
        cmp_top.iop.sctag0.mbctl.mb_dram_ready,
        cmp_top.iop.sctag0.mbctl.fbctl_mbctl_entry_avail,
        cmp_top.iop.sctag0.mbctl.mb_l2_ready_qual,
        cmp_top.iop.sctag0.mbctl.mb_evict_ready,
        cmp_top.iop.sctag0.mbctl.mb_tecc_ready,
        cmp_top.iop.sctag0.mbctl.mb_data_vld,
        cmp_top.iop.sctag0.mbctl.mb_rewrite_en_c8,
        cmp_top.iop.sctag0.mbctl.mb_rewrite_en_c7,
        cmp_top.iop.sctag0.mbctl.picker_out_qual);
    end
  end
  // Probe B: first cycles where mbctl pick chain is X
  integer l2mb_n = 0;
  always @(posedge iop.cmp_gclk) begin
    if (l2mb_n < 6 && $time >= 1000 &&
        ((^cmp_top.iop.sctag0.mbctl.l2_wait) === 1'bx ||
         (^cmp_top.iop.sctag0.mbctl.l2_pick) === 1'bx ||
         (^cmp_top.iop.sctag0.mbctl.picker_out_qual) === 1'bx ||
         (^cmp_top.iop.sctag0.mbctl.dram_pick_2) === 1'bx ||
         (^cmp_top.iop.sctag0.mbctl.mb_rewrite_en_c8) === 1'bx)) begin
      l2mb_n = l2mb_n + 1;
      $display("L2MB t=%0t wait=%b pick=%b qual=%b dram=%b rew=%b vec=%b rstb=%b ack=%b ack1=%b pend=%b dpk=%b avail=%b mdr=%b",
        $time,
        cmp_top.iop.sctag0.mbctl.l2_wait,
        cmp_top.iop.sctag0.mbctl.l2_pick,
        cmp_top.iop.sctag0.mbctl.picker_out_qual,
        cmp_top.iop.sctag0.mbctl.dram_pick_2,
        cmp_top.iop.sctag0.mbctl.mb_rewrite_en_c8,
        cmp_top.iop.sctag0.mbctl.l2_pick_vec,
        cmp_top.iop.sctag0.arbctl.dbb_rst_l,
        cmp_top.iop.sctag0.mbctl.dram_sctag_rd_ack,
        cmp_top.iop.sctag0.mbctl.dram_sctag_rd_ack_d1,
        cmp_top.iop.sctag0.mbctl.dram_ack_pend_state,
        cmp_top.iop.sctag0.mbctl.dram_pick,
        cmp_top.iop.sctag0.mbctl.fbctl_mbctl_entry_avail,
        cmp_top.iop.sctag0.mbctl.mb_dram_ready);
    end
  end
  // CSRX: one-shot ESR/err-state samples just before the first CSR read
  // (t=30400000) and just after its return (t=30480000) - tests whether
  // the sticky-OR ESR vector accumulated sim-X from unfired error classes.
  reg csrx_done = 0;
  always @(posedge iop.cmp_gclk) begin
    if (!csrx_done && $time >= 30400000) begin
      csrx_done = 1;
      $display("CSRX pre t=%0t esr0=%h ein0=%h esr1=%h ein1=%h rd0=%h",
        $time,
        cmp_top.iop.sctag0.csr.csr_l2_errstate_reg,
        cmp_top.iop.sctag0.csr_ctl.err_state_in,
        cmp_top.iop.sctag1.csr.csr_l2_errstate_reg,
        cmp_top.iop.sctag1.csr_ctl.err_state_in,
        cmp_top.iop.sctag0.csr.csr_rd_data_c8);
    end
    if ($time >= 30480000 && $time < 30482000) begin
      $display("CSRX post t=%0t esr0=%h rd0=%h",
        $time,
        cmp_top.iop.sctag0.csr.csr_l2_errstate_reg,
        cmp_top.iop.sctag0.csr.csr_rd_data_c8);
    end
  end
  // CSRW: window probe around the RAS ESR-readback corruption onset.
  // Bisects core PA-stage output vs post-repeater vs sctag input pins,
  // plus CPX return activity at the core boundary.
  always @(posedge iop.cmp_gclk) begin
    if ($time >= 30450000 && $time <= 30590000) begin
      $display("CSRW t=%0t pavld=%b parq=%b paad=%h pareq=%b bufvld=%b bufrq=%b bufad=%h s0vld=%b s0rq=%b s0ad=%h s1vld=%h cpxvld=%b cpxrq=%b cpxrdy=%b",
        $time,
        cmp_top.iop.spc0_pcx_data_pa[`PCX_VLD],
        cmp_top.iop.spc0_pcx_data_pa[`PCX_RQ_HI:`PCX_RQ_LO],
        cmp_top.iop.spc0_pcx_data_pa[`PCX_AD_HI:`PCX_AD_LO],
        cmp_top.iop.spc0_pcx_req_pq[4:0],
        cmp_top.iop.spc0_pcx_data_pa_buf[`PCX_VLD],
        cmp_top.iop.spc0_pcx_data_pa_buf[`PCX_RQ_HI:`PCX_RQ_LO],
        cmp_top.iop.spc0_pcx_data_pa_buf[`PCX_AD_HI:`PCX_AD_LO],
        cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_VLD],
        cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_RQ_HI:`PCX_RQ_LO],
        cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_AD_HI:`PCX_AD_LO],
        cmp_top.iop.sctag1.pcx_sctag_data_px2[`PCX_VLD],
        cmp_top.iop.cpx_spc0_data_cx2[`CPX_VLD],
        cmp_top.iop.cpx_spc0_data_cx2[143:140],
        cmp_top.iop.cpx_spc0_data_rdy_cx2);
    end
  end
  // Catch the first cycles where any bank's data way select goes X, and
  // dump the whole C2 chain of that bank at the same edge.
  // P0-1 flood hunt: time-unbounded X detector on both cores' PCX
  // request vectors - the oracle's 4-bank-signature discriminator.
  // First X anywhere in either vector prints with full context; the
  // L2X lines below independently capture the first bank way_sel X.
  integer pcxx_n = 0;
  always @(posedge iop.cmp_gclk) begin
    if (pcxx_n < 30 &&
        (((^cmp_top.iop.spc0_pcx_req_pq[4:0]) === 1'bx) ||
         ((^cmp_top.iop.spc1_pcx_req_pq[4:0]) === 1'bx))) begin
      pcxx_n = pcxx_n + 1;
      $display("PCXX t=%0t req0=%b req1=%b atom0=%b atom1=%b pavld0=%b parq0=%b paad0=%h pavld1=%b parq1=%b paad1=%h",
        $time,
        cmp_top.iop.spc0_pcx_req_pq[4:0],
        cmp_top.iop.spc1_pcx_req_pq[4:0],
        cmp_top.iop.spc0_pcx_atom_pq,
        cmp_top.iop.spc1_pcx_atom_pq,
        cmp_top.iop.spc0_pcx_data_pa[`PCX_VLD],
        cmp_top.iop.spc0_pcx_data_pa[`PCX_RQ_HI:`PCX_RQ_LO],
        cmp_top.iop.spc0_pcx_data_pa[`PCX_AD_HI:`PCX_AD_LO],
        cmp_top.iop.spc1_pcx_data_pa[`PCX_VLD],
        cmp_top.iop.spc1_pcx_data_pa[`PCX_RQ_HI:`PCX_RQ_LO],
        cmp_top.iop.spc1_pcx_data_pa[`PCX_AD_HI:`PCX_AD_LO]);
    end
  end
  // P0-1 flood hunt phase 2 (v3): core0 LSU store-path + qmon bank4 +
  // grant + DFQ ring trace.  24-deep ring sampling every cycle; the
  // FIRST X anywhere in the vector dumps the ring, giving exact
  // X-birth ordering (oracle decision-table row-1 test).  Bit layout
  // machine-generated, 118 bits.
  wire [117:0] stpb_vec = {
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.fpiobridge_qmon.entry0_full,
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.fpiobridge_qmon.entry1_full,
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.pre_qwr[4:0],
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.queue_write[4:0],
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.st0_q_wr[4:0],
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.st0_l2bnk_dest[4:0],
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.st0_pcx_rq_vld,
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.st0_pcx_rq_sel,
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.pcx_rq_sel,
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.st0_pkt_vld,
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.stb0_rqtype[2:1],
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.stb0_rqaddr[2:0],
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.stb0_rd_for_pcx,
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.pcx_rq_for_stb[0],
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.all_pcx_rq_pick[3:0],
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.current_pkt_dest[4:0],
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.spc_pcx_req_pq[4:0],
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.pcx_req_squash,
        cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_vld[7:0],
        cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_ack[7:0],
        cmp_top.iop.sparc0.lsu.stb_ctl0.dec_rptr_pcx[7:0],
        cmp_top.iop.sparc0.lsu.stb_ctl0.stb_rptr_dfq[3:0],
        cmp_top.iop.sparc0.lsu.stb_ctl0.stb_wptr[3:0],
        cmp_top.iop.sparc0.lsu.stb_ctl0.cpx_st_ack_tid,
        cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_io[7:0],
        cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.lsu_st_ack_dq_stb[0],
        cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.cpx_local_st_ack_type,
        cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.dfq_wr_en,
        cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.dfq_st_cmplt,
        cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.dfq_st_vld,
        cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.cpx_st_ack_type,
        cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.cpx_st_ack_tid0,
        cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.squash_ack,
        cmp_top.iop.pcx_spc0_grant_px[4:0],
        cmp_top.iop.spc0_pcx_req_pq[4:0],
        cmp_top.iop.spc0_pcx_data_pa[`PCX_VLD],
        cmp_top.iop.spc0_pcx_data_pa[`PCX_RQ_HI:`PCX_RQ_LO],
        cmp_top.iop.spc0_pcx_data_pa[39],
        cmp_top.iop.spc0_pcx_data_pa[7:0]};
  // trigger vector: only signals that are POR-clean at boot, so the
  // first X here IS the fatal birth (the idle request vector carries
  // continuous X noise and is excluded).
  wire [52:0] stpb_trv = {
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.fpiobridge_qmon.entry0_full,
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.fpiobridge_qmon.entry1_full,
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.pre_qwr[4:0],
        cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_vld[7:0],
        cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_ack[7:0],
        cmp_top.iop.sparc0.lsu.stb_ctl0.dec_rptr_pcx[7:0],
        cmp_top.iop.pcx_spc0_grant_px[4:0],
        cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.cpx_st_ack_type,
        cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.cpx_st_ack_tid0,
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.st0_pcx_rq_vld,
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.st0_pcx_rq_sel,
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.pcx_rq_sel,
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.st0_pkt_vld,
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.stb0_rd_for_pcx,
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.pcx_rq_for_stb[0],
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.all_pcx_rq_pick[3:0],
        cmp_top.iop.sparc0.lsu.`LSUX_QCTL.qctl1.pcx_req_squash,
        cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.dfq_wr_en,
        cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.dfq_st_cmplt,
        cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.dfq_st_vld,
        cmp_top.iop.spc0_pcx_data_pa[`PCX_VLD]};
  reg [117:0] stpb_ring [0:23];
  integer stpb_w = 0;
  integer stpb_dumped = 0;
  integer stpb_i;
  always @(posedge iop.cmp_gclk) begin
    if (!stpb_dumped) begin
      stpb_ring[stpb_w] = stpb_vec;
      stpb_w = (stpb_w + 1) % 24;
      if ((^stpb_trv) === 1'bx && $time > 1000000) begin
        stpb_dumped = 1;
        for (stpb_i = 0; stpb_i < 24; stpb_i = stpb_i + 1) begin
          $display("STPB h%0d e0=%b e1=%b preqwr=%b qwr=%b st0qwr=%b dest=%b rvld=%b rsel=%b rqsel=%b pkt=%b rqt=%b rqa=%b rdfp=%b rqfs=%b pick=%b curdest=%b reqpq=%b sqsh=%b vld8=%b ack8=%b drpcx=%b rdfq=%h wptr=%h acktid=%b io8=%b dq=%b lack=%b dfqwr=%b dfqc=%b dfqv=%b acktype=%b tid0=%b squash=%b grt=%b req0=%b pvld=%b prq=%b pa39=%b pa70=%h",
            stpb_i,
            stpb_ring[(stpb_w+stpb_i)%24][117],
            stpb_ring[(stpb_w+stpb_i)%24][116],
            stpb_ring[(stpb_w+stpb_i)%24][115:111],
            stpb_ring[(stpb_w+stpb_i)%24][110:106],
            stpb_ring[(stpb_w+stpb_i)%24][105:101],
            stpb_ring[(stpb_w+stpb_i)%24][100:96],
            stpb_ring[(stpb_w+stpb_i)%24][95],
            stpb_ring[(stpb_w+stpb_i)%24][94],
            stpb_ring[(stpb_w+stpb_i)%24][93],
            stpb_ring[(stpb_w+stpb_i)%24][92],
            stpb_ring[(stpb_w+stpb_i)%24][91:90],
            stpb_ring[(stpb_w+stpb_i)%24][89:87],
            stpb_ring[(stpb_w+stpb_i)%24][86],
            stpb_ring[(stpb_w+stpb_i)%24][85],
            stpb_ring[(stpb_w+stpb_i)%24][84:81],
            stpb_ring[(stpb_w+stpb_i)%24][80:76],
            stpb_ring[(stpb_w+stpb_i)%24][75:71],
            stpb_ring[(stpb_w+stpb_i)%24][70],
            stpb_ring[(stpb_w+stpb_i)%24][69:62],
            stpb_ring[(stpb_w+stpb_i)%24][61:54],
            stpb_ring[(stpb_w+stpb_i)%24][53:46],
            stpb_ring[(stpb_w+stpb_i)%24][45:42],
            stpb_ring[(stpb_w+stpb_i)%24][41:38],
            stpb_ring[(stpb_w+stpb_i)%24][37],
            stpb_ring[(stpb_w+stpb_i)%24][36:29],
            stpb_ring[(stpb_w+stpb_i)%24][28],
            stpb_ring[(stpb_w+stpb_i)%24][27],
            stpb_ring[(stpb_w+stpb_i)%24][26],
            stpb_ring[(stpb_w+stpb_i)%24][25],
            stpb_ring[(stpb_w+stpb_i)%24][24],
            stpb_ring[(stpb_w+stpb_i)%24][23],
            stpb_ring[(stpb_w+stpb_i)%24][22],
            stpb_ring[(stpb_w+stpb_i)%24][21],
            stpb_ring[(stpb_w+stpb_i)%24][20:16],
            stpb_ring[(stpb_w+stpb_i)%24][15:11],
            stpb_ring[(stpb_w+stpb_i)%24][10],
            stpb_ring[(stpb_w+stpb_i)%24][9],
            stpb_ring[(stpb_w+stpb_i)%24][8],
            stpb_ring[(stpb_w+stpb_i)%24][7:0]);
        end
        $display("STPB DUMP-END t=%0t", $time);
      end
    end
  end
  // P0-1b flood hunt round 2: invalidate chain + i2-capture input cone.
  // Machine-generated layout, 73 bits.
  reg [72:0] ifup_prev = 73'h0;
  integer ifup_init = 0;
  wire [72:0] ifup_vec = {
    cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.lsu_ifill_pkt_vld,
    cmp_top.iop.sparc0.ifu.ifqctl.ifd_ifc_cpxreq_i1,
    cmp_top.iop.sparc0.ifu.ifqctl.stpkt_i1,
    cmp_top.iop.sparc0.ifu.ifqctl.invalidate_i1,
    cmp_top.iop.sparc0.ifu.ifqctl.inv_ifc_inv_pending,
    cmp_top.iop.sparc0.ifu.ifqctl.ifu_lsu_inv_clear,
    cmp_top.iop.sparc0.ifu.ifqctl.inq_vld,
    cmp_top.iop.sparc0.ifu.ifqctl.ifu_lsu_ibuf_busy,
    cmp_top.iop.sparc0.ifu.ifqctl.ifqadv_i1,
    cmp_top.iop.sparc0.ifu.ifqctl.ic_pkt_i1,
    cmp_top.iop.sparc0.ifu.invctl.invalidate_i2,
    cmp_top.iop.sparc0.ifu.invctl.invalidate_f,
    cmp_top.iop.sparc0.ifu.invctl.stpkt_i2,
    cmp_top.iop.sparc0.ifu.invctl.w0_dec_way_i2[3:0],
    cmp_top.iop.sparc0.ifu.invctl.ifq_icv_wren_bf[15:0],
    cmp_top.iop.sparc0.ifu.ifqctl.fwd_stall,
    cmp_top.iop.sparc0.ifu.ifqctl.ifc_ifd_ifqbyp_sel_fwd_l,
    cmp_top.iop.sparc0.ifu.ifqctl.ifc_ifd_ifqbyp_sel_inq_l,
    cmp_top.iop.sparc0.ifu.ifqctl.ifc_ifd_ifqbyp_sel_asi_l,
    cmp_top.iop.sparc0.ifu.ifqctl.ifc_ifd_ifqbyp_sel_lsu_l,
    cmp_top.iop.sparc0.ifu.ifqctl.ifc_ifd_ifqbyp_en_l,
    cmp_top.iop.sparc0.ifu.ifqdp.lsu_ifu_cpxpkt_i1[144:140],
    cmp_top.iop.sparc0.ifu.ifqdp.inq_cpxpkt_i1[144:140],
    cmp_top.iop.sparc0.ifu.ifqdp.fwd_data_pkt[144:140],
    cmp_top.iop.sparc0.ifu.ifqdp.stxa_data_pkt[144:140],
    cmp_top.iop.sparc0.ifu.ifqdp.ifqop_i1[144:140],
    cmp_top.iop.sparc0.ifu.ifqdp.ifqop_i2[144:140]};
  integer ifup_n = 0;
  always @(posedge iop.cmp_gclk) begin
    if ($time >= 9560000 && $time <= 9680000 && ifup_n < 500) begin
      if (ifup_vec !== ifup_prev || !ifup_init) begin
        ifup_init = 1;
        ifup_prev = ifup_vec;
        ifup_n = ifup_n + 1;
        $display("IFUP t=%0t ifv=%b creq=%b stp1=%b inv1=%b pend=%b clr=%b inq=%b busy=%b adv=%b icp=%b inv2=%b invf=%b stp2=%b w0way=%b wren=%b fstall=%b self=%b seli=%b sela=%b sell=%b enl=%b lsupkt=%b inqpkt=%b fwdpkt=%b asipkt=%b ifqo1=%b ifqo2=%b",
          $time,
          ifup_vec[72], ifup_vec[71:67], ifup_vec[66], ifup_vec[65], ifup_vec[64], ifup_vec[63], ifup_vec[62], ifup_vec[61], ifup_vec[60], ifup_vec[59], ifup_vec[58], ifup_vec[57], ifup_vec[56], ifup_vec[55:52], ifup_vec[51:36], ifup_vec[35], ifup_vec[34], ifup_vec[33], ifup_vec[32], ifup_vec[31], ifup_vec[30], ifup_vec[29:25], ifup_vec[24:20], ifup_vec[19:15], ifup_vec[14:10], ifup_vec[9:5], ifup_vec[4:0]);
      end
    end
  end
  // P0-1b WRITER TRAP: the XCV trap proved dfq_rdata[147/133/130] are a
  // persistent X reservoir long before the invctl cascade.  This trap
  // catches the first WRITE into the DFQ carrying X anywhere, printing
  // the packet type + key payload bits + which exact bit positions are X,
  // from reset onward (the poisoning may happen thousands of cycles
  // before the io acks - do not window it).  One-shot plus a count.
  integer dfqw_n = 0;
  integer dfqw_xseen = 0;
  always @(negedge iop.cmp_gclk) begin
    if (dfqw_n < 12 &&
        cmp_top.iop.sparc0.lsu.dfq_wptr_vld === 1'b1 &&
        (^cmp_top.iop.sparc0.lsu.dfq_wdata[151:0]) === 1'bx) begin
      dfqw_n = dfqw_n + 1;
      $display("DFQW t=%0t rq=%b tid=%b cp=%b b151=%b b147=%b b133=%b b130=%b b129=%b b128=%b d127_120=%h d79_72=%h d39_32=%h xcount64=%b xcpulow=%h",
        $time,
        cmp_top.iop.sparc0.lsu.dfq_wdata[143:140],
        cmp_top.iop.sparc0.lsu.dfq_wdata[135:134],
        cmp_top.iop.sparc0.lsu.dfq_wdata[120:118],
        cmp_top.iop.sparc0.lsu.dfq_wdata[151],
        cmp_top.iop.sparc0.lsu.dfq_wdata[147],
        cmp_top.iop.sparc0.lsu.dfq_wdata[133],
        cmp_top.iop.sparc0.lsu.dfq_wdata[130],
        cmp_top.iop.sparc0.lsu.dfq_wdata[129],
        cmp_top.iop.sparc0.lsu.dfq_wdata[128],
        cmp_top.iop.sparc0.lsu.dfq_wdata[127:120],
        cmp_top.iop.sparc0.lsu.dfq_wdata[79:72],
        cmp_top.iop.sparc0.lsu.dfq_wdata[39:32],
        {(^cmp_top.iop.sparc0.lsu.dfq_wdata[151:96]) === 1'bx,
         (^cmp_top.iop.sparc0.lsu.dfq_wdata[95:32]) === 1'bx,
         (^cmp_top.iop.sparc0.lsu.dfq_wdata[31:0]) === 1'bx,
         5'b0},
        cmp_top.iop.sparc0.lsu.dfq_wdata[31:0]);
    end
  end

  // P0-1b DECISIVE PROBE (oracle-designed): negedge sampler, traps the
  // first X appearing in ifqop_i2[144:140] - the unqualified header copy
  // invctl decodes (ifqdp.v:601-611).  Because invctl is combinational,
  // an X in the i2 register is a CAPTURE event one or more clocks
  // earlier; sampling at negedge reads the settled post-edge values, so
  // the trap frame shows exactly what the register captured.  Two frames
  // of history are kept and both are printed at the trap.
  //
  // Field order (61 bits): see XCV format below.
  wire [60:0] xcv = {
    cmp_top.iop.sparc0.ifu.ifqdp.ifqop_i2[144:140],          // 60:56 hdr
    cmp_top.iop.sparc0.ifu.ifqdp.ifqop_i1[144:140],          // 55:51 mux out
    cmp_top.iop.sparc0.ifu.ifqdp.inq_cpxpkt_i1[144:140],     // 50:46 ibuf
    cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.lsu_ifill_pkt_vld,   // 45    lsu vld ctl
    cmp_top.iop.sparc0.lsu.qdp2.dfq_byp_mx_data[143:140],    // 44:41 lsu data hdr
    cmp_top.iop.sparc0.lsu.qdp2.dfq_rd_vld_d1,               // 40    byp sel
    cmp_top.iop.sparc0.lsu.qdp2.dfq_byp_ff_en,               // 39
    1'b0,                                                   // 38 spare
    cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.dfq_rd_advance,      // 37
    cmp_top.iop.sparc0.lsu.dfq_rdata[147],                   // 36    ram st_ack type
    cmp_top.iop.sparc0.lsu.dfq_rdata[133],                   // 35    ram wyvld
    cmp_top.iop.sparc0.lsu.dfq_rdata[130],                   // 34    ram dcfill vld
    cmp_top.iop.sparc0.ifu.ifqctl.ifqadv_i1,                 // 33
    cmp_top.iop.sparc0.ifu.ifqctl.ifc_inv_ifqadv_i2,         // 32
    cmp_top.iop.sparc0.ifu.fcl.fcl_ifq_grant_bf,             // 31
    cmp_top.iop.sparc0.ifu.ifqctl.fwd_stall,                 // 30
    cmp_top.iop.sparc0.ifu.ifqctl.inq_vld,                   // 29
    cmp_top.iop.sparc0.ifu.ifqctl.ifc_ifd_ifqbyp_sel_fwd_l,  // 28
    cmp_top.iop.sparc0.ifu.ifqctl.ifc_ifd_ifqbyp_sel_inq_l,  // 27
    cmp_top.iop.sparc0.ifu.ifqctl.ifc_ifd_ifqbyp_sel_asi_l,  // 26
    cmp_top.iop.sparc0.ifu.ifqctl.ifc_ifd_ifqbyp_sel_lsu_l,  // 25
    cmp_top.iop.sparc0.ifu.ifqctl.ifc_ifd_ifqbyp_en_l,       // 24
    cmp_top.iop.sparc0.ifu.ifqctl.ifu_asireq_i1,             // 23
    cmp_top.iop.sparc0.ifu.invctl.invalidate_i2,             // 22
    cmp_top.iop.sparc0.ifu.invctl.stpkt_i2,                  // 21
    21'b0                                                    // 20:0  spare
    };
  reg [60:0] xcv_h1 = 61'b0, xcv_h2 = 61'b0;
  integer xcv_trapped = 0;
  always @(negedge iop.cmp_gclk) begin
    if (!xcv_trapped && $time >= 9550000 && $time <= 9640000) begin
      if ((^cmp_top.iop.sparc0.ifu.ifqdp.ifqop_i2[144:140]) === 1'bx) begin
        xcv_trapped = 1;
        $display("XCV-TRAP t=%0t hdr2=%b mux1=%b ibuf=%b lsuvld=%b lsudat=%b rdvld=%b bypen=%b rdadv=%b r147=%b r133=%b r130=%b adv1=%b adv2=%b grt=%b fstl=%b inq=%b sf=%b si=%b sa=%b sl=%b enl=%b asi=%b inv2=%b stp2=%b",
          $time,
          xcv[60:56], xcv[55:51], xcv[50:46], xcv[45], xcv[44:41],
          xcv[40], xcv[39], xcv[37], xcv[36], xcv[35], xcv[34],
          xcv[33], xcv[32], xcv[31], xcv[30], xcv[29], xcv[28], xcv[27],
          xcv[26], xcv[25], xcv[24], xcv[23], xcv[22], xcv[21]);
        $display("XCV-H1  prev-edge: hdr2=%b mux1=%b ibuf=%b lsuvld=%b lsudat=%b rdvld=%b bypen=%b rdadv=%b r147=%b r133=%b r130=%b adv1=%b adv2=%b grt=%b fstl=%b inq=%b sf=%b si=%b sa=%b sl=%b enl=%b asi=%b inv2=%b stp2=%b",
          xcv_h1[60:56], xcv_h1[55:51], xcv_h1[50:46], xcv_h1[45], xcv_h1[44:41],
          xcv_h1[40], xcv_h1[39], xcv_h1[37], xcv_h1[36], xcv_h1[35], xcv_h1[34],
          xcv_h1[33], xcv_h1[32], xcv_h1[31], xcv_h1[30], xcv_h1[29], xcv_h1[28], xcv_h1[27],
          xcv_h1[26], xcv_h1[25], xcv_h1[24], xcv_h1[23], xcv_h1[22], xcv_h1[21]);
        $display("XCV-H2  prev-prev: hdr2=%b mux1=%b ibuf=%b lsuvld=%b lsudat=%b rdvld=%b bypen=%b rdadv=%b r147=%b r133=%b r130=%b adv1=%b adv2=%b grt=%b fstl=%b inq=%b sf=%b si=%b sa=%b sl=%b enl=%b asi=%b inv2=%b stp2=%b",
          xcv_h2[60:56], xcv_h2[55:51], xcv_h2[50:46], xcv_h2[45], xcv_h2[44:41],
          xcv_h2[40], xcv_h2[39], xcv_h2[37], xcv_h2[36], xcv_h2[35], xcv_h2[34],
          xcv_h2[33], xcv_h2[32], xcv_h2[31], xcv_h2[30], xcv_h2[29], xcv_h2[28], xcv_h2[27],
          xcv_h2[26], xcv_h2[25], xcv_h2[24], xcv_h2[23], xcv_h2[22], xcv_h2[21]);
      end
      xcv_h2 = xcv_h1;
      xcv_h1 = xcv;
    end
  end
  integer l2x_n0 = 0, l2x_n1 = 0, l2x_n2 = 0, l2x_n3 = 0;
  always @(posedge iop.cmp_gclk) begin
    if (l2x_n0 < 20 && ((^cmp_top.iop.sctag0.tagctl.scdata_way_sel_c2) === 1'bx)) begin
      l2x_n0 = l2x_n0 + 1;
      $display("L2X b0 t=%0t vld=%b rq=%b ad=%h way=%b unq=%b temp=%b hit=%b lru=%b ev=%b vlddp=%b tagsel=%b ivld=%b mbhit=%b sh=%b rd=%b wr=%b idx=%h ttag=%h wsel=%b ben=%b qws=%b se=%b tws=%b lkt=%b sls=%b m3a=%h adc1=%h prev=%b mul=%b ims=%b scl=%b evv=%b fil=%b inv=%b l2d=%b l2t=%b l2v=%b tecc=%b decc=%b cken=%b rst=%b iv11=%b iv26=%b ivpx=%b st2=%b mbs=%b fbs=%b sns=%b ivb=%b mbv=%b mbc1=%b mbf1=%b wbf=%b",
               $time,
               cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_VLD],
               cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_RQ_HI:`PCX_RQ_LO],
               cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_AD_HI:`PCX_AD_LO],
               cmp_top.iop.sctag0.tagctl.scdata_way_sel_c2,
               cmp_top.iop.sctag0.tagctl.way_sel_unqual_c2_n,
               cmp_top.iop.sctag0.tagctl.temp_way_sel_c2,
               cmp_top.iop.sctag0.tagctl.hit_way_vld_c2,
               cmp_top.iop.sctag0.tagctl.lru_way_sel_c3,
               cmp_top.iop.sctag0.tagctl.evict_unqual_vld_c3,
               cmp_top.iop.sctag0.tagctl.vuad_dp_valid_c2,
               cmp_top.iop.sctag0.tagctl.tag_way_sel_c2,
               cmp_top.iop.sctag0.tagctl.arbctl_waysel_inst_vld_c2,
               cmp_top.iop.sctag0.tagctl.mbctl_tagctl_hit_unqual_c2,
               cmp_top.iop.sctag0.tag.subbank01.sehold,
               cmp_top.iop.sctag0.tag.subbank01.rden_d1,
               cmp_top.iop.sctag0.tag.subbank01.wren_d1,
               cmp_top.iop.sctag0.tag.subbank01.index_d1,
               cmp_top.iop.sctag0.tag.subbank01.temp_tag_way0,
               cmp_top.iop.sctag0.tag.subbank01.wayselect0,
               cmp_top.iop.sctag0.tagctl.bist_data_enable_c1,
               cmp_top.iop.sctag0.tagctl.qual_way_sel_c1,
               cmp_top.iop.sctag0.tag.subbank01.se,
               cmp_top.iop.sctag0.tag.subbank01.temp_wayselect0,
               cmp_top.iop.sctag0.tag.subbank01.lkuptag,
               cmp_top.iop.sctag0.arbaddrdp.sel_lkup_stalled_tag_px2,
               cmp_top.iop.sctag0.arbaddrdp.mux3_addr_px2,
               cmp_top.iop.sctag0.arbaddrdp.arbdp_addr_c1,
               cmp_top.iop.sctag0.arbctl.arbctl_prev_stall_c1,
               cmp_top.iop.sctag0.arbctl.arbctl_multi_cyc_c1,
               cmp_top.iop.sctag0.arbctl.imiss_stall_op_c1inc1,
               cmp_top.iop.sctag0.arbctl.same_col_stall_c1,
               cmp_top.iop.sctag0.arbctl.arbctl_evict_vld_c2,
               cmp_top.iop.sctag0.arbctl.arbctl_fill_vld_c2,
               cmp_top.iop.sctag0.arbctl.inval_inst_vld_c2,
               cmp_top.iop.sctag0.arbctl.inst_l2data_vld_c2,
               cmp_top.iop.sctag0.arbctl.inst_l2tag_vld_c2,
               cmp_top.iop.sctag0.arbctl.inst_l2vuad_vld_c2,
               cmp_top.iop.sctag0.arbctl.inc_tag_ecc_cnt_c2,
               cmp_top.iop.sctag0.arbctl.data_ecc_active_c4,
               cmp_top.iop.ctu_sctag0_cmp_cken,
               cmp_top.iop.sctag0.arbctl.dbb_rst_l,
               cmp_top.iop.sctag0.arbctl.arbctl_inst_vld_c1_1,
               cmp_top.iop.sctag0.arbctl.arbctl_inst_vld_c2_6,
               cmp_top.iop.sctag0.arbctl.arbctl_inst_vld_px2,
               cmp_top.iop.sctag0.arbctl.arbctl_stall_c2,
               cmp_top.iop.sctag0.arbctl.mbsel_px2,
               cmp_top.iop.sctag0.arbctl.fbsel_px2,
               cmp_top.iop.sctag0.arbctl.snpsel_px2,
               cmp_top.iop.sctag0.arbctl.iq_arbctl_vbit_px2,
               cmp_top.iop.sctag0.arbctl.mbctl_arbctl_vld_px1,
               cmp_top.iop.sctag0.arbctl.mbsel_c1,
               cmp_top.iop.sctag0.arbctl.mbf_valid_px1,
               cmp_top.iop.sctag0.arbctl.wbctl_arbctl_full_px1);
    end
    if (l2x_n1 < 6 && (^cmp_top.iop.sctag1.tagctl.scdata_way_sel_c2) === 1'bx) begin
      l2x_n1 = l2x_n1 + 1;
      $display("L2X b1 t=%0t vld=%b rq=%b ad=%h way=%b unq=%b temp=%b hit=%b lru=%b ev=%b vlddp=%b tagsel=%b ivld=%b mbhit=%b",
               $time,
               cmp_top.iop.sctag1.pcx_sctag_data_px2[`PCX_VLD],
               cmp_top.iop.sctag1.pcx_sctag_data_px2[`PCX_RQ_HI:`PCX_RQ_LO],
               cmp_top.iop.sctag1.pcx_sctag_data_px2[`PCX_AD_HI:`PCX_AD_LO],
               cmp_top.iop.sctag1.tagctl.scdata_way_sel_c2,
               cmp_top.iop.sctag1.tagctl.way_sel_unqual_c2_n,
               cmp_top.iop.sctag1.tagctl.temp_way_sel_c2,
               cmp_top.iop.sctag1.tagctl.hit_way_vld_c2,
               cmp_top.iop.sctag1.tagctl.lru_way_sel_c3,
               cmp_top.iop.sctag1.tagctl.evict_unqual_vld_c3,
               cmp_top.iop.sctag1.tagctl.vuad_dp_valid_c2,
               cmp_top.iop.sctag1.tagctl.tag_way_sel_c2,
               cmp_top.iop.sctag1.tagctl.arbctl_waysel_inst_vld_c2,
               cmp_top.iop.sctag1.tagctl.mbctl_tagctl_hit_unqual_c2);
    end
    if (l2x_n2 < 6 && (^cmp_top.iop.sctag2.tagctl.scdata_way_sel_c2) === 1'bx) begin
      l2x_n2 = l2x_n2 + 1;
      $display("L2X b2 t=%0t vld=%b rq=%b ad=%h way=%b unq=%b temp=%b hit=%b lru=%b ev=%b vlddp=%b tagsel=%b ivld=%b mbhit=%b",
               $time,
               cmp_top.iop.sctag2.pcx_sctag_data_px2[`PCX_VLD],
               cmp_top.iop.sctag2.pcx_sctag_data_px2[`PCX_RQ_HI:`PCX_RQ_LO],
               cmp_top.iop.sctag2.pcx_sctag_data_px2[`PCX_AD_HI:`PCX_AD_LO],
               cmp_top.iop.sctag2.tagctl.scdata_way_sel_c2,
               cmp_top.iop.sctag2.tagctl.way_sel_unqual_c2_n,
               cmp_top.iop.sctag2.tagctl.temp_way_sel_c2,
               cmp_top.iop.sctag2.tagctl.hit_way_vld_c2,
               cmp_top.iop.sctag2.tagctl.lru_way_sel_c3,
               cmp_top.iop.sctag2.tagctl.evict_unqual_vld_c3,
               cmp_top.iop.sctag2.tagctl.vuad_dp_valid_c2,
               cmp_top.iop.sctag2.tagctl.tag_way_sel_c2,
               cmp_top.iop.sctag2.tagctl.arbctl_waysel_inst_vld_c2,
               cmp_top.iop.sctag2.tagctl.mbctl_tagctl_hit_unqual_c2);
    end
    if (l2x_n3 < 6 && (^cmp_top.iop.sctag3.tagctl.scdata_way_sel_c2) === 1'bx) begin
      l2x_n3 = l2x_n3 + 1;
      $display("L2X b3 t=%0t vld=%b rq=%b ad=%h way=%b unq=%b temp=%b hit=%b lru=%b ev=%b vlddp=%b tagsel=%b ivld=%b mbhit=%b",
               $time,
               cmp_top.iop.sctag3.pcx_sctag_data_px2[`PCX_VLD],
               cmp_top.iop.sctag3.pcx_sctag_data_px2[`PCX_RQ_HI:`PCX_RQ_LO],
               cmp_top.iop.sctag3.pcx_sctag_data_px2[`PCX_AD_HI:`PCX_AD_LO],
               cmp_top.iop.sctag3.tagctl.scdata_way_sel_c2,
               cmp_top.iop.sctag3.tagctl.way_sel_unqual_c2_n,
               cmp_top.iop.sctag3.tagctl.temp_way_sel_c2,
               cmp_top.iop.sctag3.tagctl.hit_way_vld_c2,
               cmp_top.iop.sctag3.tagctl.lru_way_sel_c3,
               cmp_top.iop.sctag3.tagctl.evict_unqual_vld_c3,
               cmp_top.iop.sctag3.tagctl.vuad_dp_valid_c2,
               cmp_top.iop.sctag3.tagctl.tag_way_sel_c2,
               cmp_top.iop.sctag3.tagctl.arbctl_waysel_inst_vld_c2,
               cmp_top.iop.sctag3.tagctl.mbctl_tagctl_hit_unqual_c2);
    end
    end
  // Probe K: who is oscillating at the freeze?
  integer ncmp_n = 0;
  always @(cmp_top.iop.cmp_gclk) begin
    if (ncmp_n < 600 && $time >= 6100000) begin
      ncmp_n = ncmp_n + 1;
      $display("NCMP t=%0t v=%b", $time, cmp_top.iop.cmp_gclk);
    end
  end
  integer njbus_n = 0;
  always @(cmp_top.iop.jbus_gclk) begin
    if (njbus_n < 600 && $time >= 6100000) begin
      njbus_n = njbus_n + 1;
      $display("NJBUS t=%0t v=%b", $time, cmp_top.iop.jbus_gclk);
    end
  end
  integer ndram_n = 0;
  always @(cmp_top.iop.dram_gclk) begin
    if (ndram_n < 600 && $time >= 6100000) begin
      ndram_n = ndram_n + 1;
      $display("NDRAM t=%0t v=%b", $time, cmp_top.iop.dram_gclk);
    end
  end
  integer npll_n = 0;
  always @(cmp_top.iop.ctu.u_pll.pll_clk_out) begin
    if (npll_n < 600 && $time >= 6100000) begin
      npll_n = npll_n + 1;
      $display("NPLL t=%0t v=%b", $time, cmp_top.iop.ctu.u_pll.pll_clk_out);
    end
  end
  integer nstclk_n = 0;
  always @(cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_clkgn.start_clk_cl) begin
    if (nstclk_n < 600 && $time >= 6100000) begin
      nstclk_n = nstclk_n + 1;
      $display("NSTCLK t=%0t v=%b", $time, cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_clkgn.start_clk_cl);
    end
  end
  integer ngrst_n = 0;
  always @(cmp_top.iop.cmp_grst_out_l) begin
    if (ngrst_n < 600 && $time >= 6100000) begin
      ngrst_n = ngrst_n + 1;
      $display("NGRST t=%0t v=%b", $time, cmp_top.iop.cmp_grst_out_l);
    end
  end
  integer ndcken_n = 0;
  always @(cmp_top.iop.ctu_ddr0_dram_cken) begin
    if (ndcken_n < 600 && $time >= 6100000) begin
      ndcken_n = ndcken_n + 1;
      $display("NDCKEN t=%0t v=%b", $time, cmp_top.iop.ctu_ddr0_dram_cken);
    end
  end
  integer nsync_n = 0;
  always @(cmp_top.iop.dram02.cmp_grst_l) begin
    if (nsync_n < 600 && $time >= 6100000) begin
      nsync_n = nsync_n + 1;
      $display("NSYNC t=%0t v=%b", $time, cmp_top.iop.dram02.cmp_grst_l);
    end
  end

  // Probe J: clock liveness (are the cluster clocks still running?)
  integer clk_n = 0;
  always @(posedge iop.cmp_gclk) begin
    clk_n = clk_n + 1;
    if (clk_n % 1000 == 0 && clk_n <= 40000)
      $display("CLKLIVE n=%0d t=%0t cken_sctag0=%b cken_sparc0=%b dram_cken=%b jbus_cken=%b",
        clk_n, $time,
        cmp_top.iop.sctag0.cluster_cken,
        cmp_top.iop.sparc0.cluster_cken,
        cmp_top.iop.ctu_ddr0_dram_cken,
        cmp_top.iop.ctu_iob_jbus_cken);
  end
`endif


`ifdef L2_STB_TRACE
integer stb_n;
integer stb_hb;
reg [31:0] stb_prev;
initial begin stb_n = 0; stb_hb = 0; stb_prev = 32'hx; end
always @(posedge cmp_top.iop.cmp_gclk) begin
  if ($time >= 5150000 && $time <= 5600000) begin
    stb_hb = stb_hb + 1;
    if ((stb_hb % 250) == 0)
       $display("STBH t=%0t vld=%b ack=%b e0=%b e1=%b",
                $time, cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_vld,
                cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_ack,
                cmp_top.iop.sparc0.lsu.lsu_stb_empty[0],
                cmp_top.iop.sparc0.lsu.lsu_stb_empty[1]);
    if ((({cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_vld[7:0],
           cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_ack[7:0],
           cmp_top.iop.sparc0.cpx_spc_data_cx2[143:140],
           cmp_top.iop.sparc0.cpx_spc_data_cx2[123],
           cmp_top.iop.sparc0.lsu.lsu_stb_empty[0],
           cmp_top.iop.sparc0.lsu.lsu_stb_empty[1]} !== stb_prev)) && (stb_n < 240)) begin
       stb_prev = {cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_vld[7:0],
                   cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_ack[7:0],
                   cmp_top.iop.sparc0.cpx_spc_data_cx2[143:140],
                   cmp_top.iop.sparc0.cpx_spc_data_cx2[123],
                   cmp_top.iop.sparc0.lsu.lsu_stb_empty[0],
                   cmp_top.iop.sparc0.lsu.lsu_stb_empty[1]};
       stb_n = stb_n + 1;
       $display("STB t=%0t vld=%b ack=%b empty0=%b empt1=%b cpx_t=%b cpx_v=%b",
                $time, cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_vld,
                cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_ack,
                cmp_top.iop.sparc0.lsu.lsu_stb_empty[0],
                cmp_top.iop.sparc0.lsu.lsu_stb_empty[1],
                cmp_top.iop.sparc0.cpx_spc_data_cx2[143:140],
                cmp_top.iop.sparc0.cpx_spc_data_cx2[123]);
    end
  end
end
`endif

// R6 (mem_img/mem_line known-red): trace the forced-ST_ACK acceptance
// path end to end - qctl2's combinational decode (type, cpuid match,
// squash), the DFQ admission/completion pulses (an ST_ACK reaches the
// STB dequeue only after traversing the DFQ: dfq_st_cmplt), the tid0
// ack pulse, and stb_ctl0's ack pointer / entry states / PCX-issue
// pointer.  Same window as the STB probe above.
`ifdef L2_STB_TRACE
integer stb2_n;
reg [79:0] stb2_prev;
initial begin stb2_n = 0; stb2_prev = 80'hx; end
always @(posedge cmp_top.iop.cmp_gclk) begin
   if ($time >= 5150000 && $time <= 5600000) begin
     if (({cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.cpx_st_ack_type,
           cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.cpx_local_st_ack_type,
           cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.squash_ack,
           cmp_top.iop.sparc0.lsu.cpx_st_ack_tid0,
           cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.cpx_pkt_thrd_sel,
           cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.dfq_wr_en,
           cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.vld_dfq_pkt,
           cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.dfq_st_cmplt,
           cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.stdq_active_e,
           cmp_top.iop.sparc0.lsu.lsu_st_ack_dq_stb[0],
           cmp_top.iop.sparc0.lsu.stb_ctl0.ack_vld,
           cmp_top.iop.sparc0.lsu.stb_ctl0.dec_ackptr,
           cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_vld,
           cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_ack,
           cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_io,
           cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_ced,
           cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_rst,
           cmp_top.iop.sparc0.lsu.stb_ctl0.stb_rd_for_pcx,
           cmp_top.iop.sparc0.lsu.stb_ctl0.stb_pcx_rptr,
           cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.const_cpuid} !== stb2_prev) && (stb2_n < 240)) begin
        stb2_prev = {cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.cpx_st_ack_type,
                     cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.cpx_local_st_ack_type,
                     cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.squash_ack,
                     cmp_top.iop.sparc0.lsu.cpx_st_ack_tid0,
                     cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.cpx_pkt_thrd_sel,
                     cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.dfq_wr_en,
                     cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.vld_dfq_pkt,
                     cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.dfq_st_cmplt,
                     cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.stdq_active_e,
                     cmp_top.iop.sparc0.lsu.lsu_st_ack_dq_stb[0],
                     cmp_top.iop.sparc0.lsu.stb_ctl0.ack_vld,
                     cmp_top.iop.sparc0.lsu.stb_ctl0.dec_ackptr,
                     cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_vld,
                     cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_ack,
                     cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_io,
                     cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_ced,
                     cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_rst,
                     cmp_top.iop.sparc0.lsu.stb_ctl0.stb_rd_for_pcx,
                     cmp_top.iop.sparc0.lsu.stb_ctl0.stb_pcx_rptr,
                     cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.const_cpuid};
        stb2_n = stb2_n + 1;
        $display("STB2 t=%0t dcd=%b loc=%b sq=%b tid0=%b tsel=%b wr=%b vldp=%b cmplt=%b stdq=%b dq0=%b ackv=%b aptr=%b svld=%b sack=%b io=%b ced=%b rst=%b rdfpcx=%b rptr=%b cpuid=%b",
                 $time,
                 cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.cpx_st_ack_type,
                 cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.cpx_local_st_ack_type,
                 cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.squash_ack,
                 cmp_top.iop.sparc0.lsu.cpx_st_ack_tid0,
                 cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.cpx_pkt_thrd_sel,
                 cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.dfq_wr_en,
                 cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.vld_dfq_pkt,
                 cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.dfq_st_cmplt,
                 cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.stdq_active_e,
                 cmp_top.iop.sparc0.lsu.lsu_st_ack_dq_stb[0],
                 cmp_top.iop.sparc0.lsu.stb_ctl0.ack_vld,
                 cmp_top.iop.sparc0.lsu.stb_ctl0.dec_ackptr,
                 cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_vld,
                 cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_ack,
                 cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_io,
                 cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_ced,
                 cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_rst,
                 cmp_top.iop.sparc0.lsu.stb_ctl0.stb_rd_for_pcx,
                 cmp_top.iop.sparc0.lsu.stb_ctl0.stb_pcx_rptr,
                 cmp_top.iop.sparc0.lsu.`LSUX_B2.qctl2.const_cpuid);
     end
   end
end
`endif


`ifdef L2_STB_TRACE
integer pcx_n;
reg [14:0] pcx_prev;
initial begin pcx_n = 0; pcx_prev = 15'hx; end
always @(posedge cmp_top.iop.cmp_gclk) begin
  if ($time >= 5150000 && $time <= 5600000) begin
    if (({cmp_top.iop.spc0_pcx_req_pq[4:0],
          cmp_top.iop.pcx_spc0_grant_px[4:0],
          cmp_top.iop.pcx_spc0_grant_px_buf1[4:0],
          cmp_top.iop.spc0_pcx_data_pa[123]} !== pcx_prev) && (pcx_n < 300)) begin
       pcx_prev = {cmp_top.iop.spc0_pcx_req_pq[4:0],
                   cmp_top.iop.pcx_spc0_grant_px[4:0],
                   cmp_top.iop.pcx_spc0_grant_px_buf1[4:0],
                   cmp_top.iop.spc0_pcx_data_pa[123]};
       pcx_n = pcx_n + 1;
       $display("PCXT t=%0t req=%b gr=%b grb=%b pa_v=%b",
                $time, cmp_top.iop.spc0_pcx_req_pq,
                cmp_top.iop.pcx_spc0_grant_px,
                cmp_top.iop.pcx_spc0_grant_px_buf1,
                cmp_top.iop.spc0_pcx_data_pa[123]);
    end
  end
end
`endif


`ifdef L2_STB_TRACE
integer hs_n;
reg [9:0] hs_prev;
initial begin hs_n = 0; hs_prev = 10'hx; end
always @(posedge cmp_top.iop.cmp_gclk) begin
  if ($time >= 5150000 && $time <= 5600000) begin
    if (({cmp_top.iop.sparc0.lsu.ifu_tlu_mb_inst_e,
          cmp_top.iop.sparc0.lsu_ifu_stallreq,
          cmp_top.iop.sparc0.ifu_tlu_flush_w,
          cmp_top.iop.sparc0.lsu_tlu_early_flush_w,
          cmp_top.iop.sparc0.lsu_ifu_flush_pipe_w,
          cmp_top.iop.sparc0.lsu_exu_flush_pipe_w} !== hs_prev) && (hs_n < 300)) begin
       hs_prev = {cmp_top.iop.sparc0.lsu.ifu_tlu_mb_inst_e,
                  cmp_top.iop.sparc0.lsu_ifu_stallreq,
                  cmp_top.iop.sparc0.ifu_tlu_flush_w,
                  cmp_top.iop.sparc0.lsu_tlu_early_flush_w,
                  cmp_top.iop.sparc0.lsu_ifu_flush_pipe_w,
                  cmp_top.iop.sparc0.lsu_exu_flush_pipe_w};
       hs_n = hs_n + 1;
       $display("HS t=%0t mbe=%b stallreq=%b iflush=%b tflush=%b lfl=%b efl=%b",
                $time, cmp_top.iop.sparc0.lsu.ifu_tlu_mb_inst_e,
                cmp_top.iop.sparc0.lsu_ifu_stallreq,
                cmp_top.iop.sparc0.ifu_tlu_flush_w,
                cmp_top.iop.sparc0.lsu_tlu_early_flush_w,
                cmp_top.iop.sparc0.lsu_ifu_flush_pipe_w,
                cmp_top.iop.sparc0.lsu_exu_flush_pipe_w);
    end
  end
end
`endif


`ifdef L2_STB_TRACE
integer ldp_n;
reg [3:0] ldp_prev;
initial begin ldp_n = 0; ldp_prev = 4'hx; end
always @(posedge cmp_top.iop.cmp_gclk) begin
  if ($time >= 5050000 && $time <= 5600000) begin
    if (({cmp_top.iop.sparc0.ifu_lsu_ld_inst_e,
          cmp_top.iop.sparc0.lsu_exu_ldst_miss_g2,
          cmp_top.iop.sparc0.lsu_exu_dfill_vld_g,
          cmp_top.iop.sparc0.lsu_ifu_stallreq} !== ldp_prev) && (ldp_n < 200)) begin
       ldp_prev = {cmp_top.iop.sparc0.ifu_lsu_ld_inst_e,
                   cmp_top.iop.sparc0.lsu_exu_ldst_miss_g2,
                   cmp_top.iop.sparc0.lsu_exu_dfill_vld_g,
                   cmp_top.iop.sparc0.lsu_ifu_stallreq};
       ldp_n = ldp_n + 1;
       $display("LDP t=%0t lde=%b miss=%b dfill=%b stall=%b",
                $time, cmp_top.iop.sparc0.ifu_lsu_ld_inst_e,
                cmp_top.iop.sparc0.lsu_exu_ldst_miss_g2,
                cmp_top.iop.sparc0.lsu_exu_dfill_vld_g,
                cmp_top.iop.sparc0.lsu_ifu_stallreq);
    end
  end
end
`endif


`ifdef L2_STB_TRACE
integer pkt_n;
initial pkt_n = 0;
always @(posedge cmp_top.iop.cmp_gclk) begin
  if ($time >= 5100000 && $time <= 5600000 && cmp_top.iop.spc0_pcx_data_pa[`PCX_VLD]) begin
    if (pkt_n < 300) begin
      pkt_n = pkt_n + 1;
      $display("PKT t=%0t dst=%b rq=%b ad=%h",
               $time, cmp_top.iop.spc0_pcx_req_pq,
               cmp_top.iop.spc0_pcx_data_pa[`PCX_RQ_HI:`PCX_RQ_LO],
               cmp_top.iop.spc0_pcx_data_pa[`PCX_AD_HI:`PCX_AD_LO]);
    end
  end
end
`endif


  //================================================================
  // +qserve : non-blocking, queue-driven CPX responder.
  //
  // The legacy boot_fetch_serve loop holds the core's CPX input for 8
  // cycles per fetch.  That blanks the bus for every L2 return
  // (LOAD_RET / ST_ACK) that lands inside the window, which is exactly
  // what stalls the L2 bring-up boot.  This responder decouples capture
  // from response generation: requests are captured every cycle and
  // responses are replayed from a small FIFO, so nothing is dropped and
  // the bus is released whenever the queue is empty.
  //
  // Rules:
  //   IFILL                -> IFILL_RET synthesised from the boot image
  //   LOAD, pa[39:32]==ff  -> LOAD_RET  synthesised from the boot image
  //   LOAD, other          -> not answered: the L2 (sctag) serves it
  //   STORE, pa[39:32]==ff -> recorded, IO store, synthesise ST_ACK
  //   STORE, other         -> recorded only: the L2 acks it
  //================================================================
  reg [144:0] q_pkt [0:31];
  // R11: per-entry CPX destination core.  CPX packets carry no cpuid field
  // (iop.h:120-121: only a 2-bit thread id) - core identity is implicit in
  // the physical CPX port, so the responder must remember WHICH core each
  // queued response belongs to.  The bit comes from PCX_CP[0] (cpuid bit 0)
  // of the request; single-core builds never set it, making the fifo
  // constant-0 and every behavior below bit-identical.
  reg         q_dest [0:31];
  reg [4:0]   q_head, q_tail;
  reg [5:0]   q_cnt;
  reg [3:0]   q_hold;
  reg         q_hold_core;   // core whose CPX input the current hold occupies

  // P0-3: overflow detection limit.  32 is the physical ring depth -
  // at that point the tail wraps onto unconsumed entries and the run
  // is corrupt whether or not the verdict says PASS.  The plusarg
  // exists ONLY so the regression can prove detection end-to-end
  // (+legacy_fifo_limit=2 forces the overflow path on ordinary
  // traffic); it never changes the ring or the drain mechanics.
  integer     q_limit;
  initial begin
    q_head = 3'd0; q_tail = 3'd0; q_cnt = 4'd0;
    q_hold = 4'd0;
    q_hold_core = 1'b0;
    q_limit = 32;
    if ($value$plusargs("legacy_fifo_limit=%d", q_limit)) begin
      if (q_limit < 1 || q_limit > 32) begin
        $display("[cmp_top_env] ERROR legacy_fifo_limit=%0d outside 1..32 - clamped to 32", q_limit);
        q_limit = 32;
      end else
        $display("[cmp_top_env] legacy_fifo_limit=%0d (test hook: overflow detection trips early)", q_limit);
    end
  end

  // R2-P0-2: the grant-based capture block calls q_push in BOTH modes,
  // but the legacy responder below only drains this ring when
  // !tb_lsu_on - in protocol mode the ring was written forever with no
  // consumer and the 3-bit pointers / 4-bit counter wrapped silently.
  // Gate the write on the legacy mode; trace, SCB, MMIO shadow and the
  // verdict all live outside q_push, so protocol mode keeps every
  // observation it had.
  task q_push2;
    input [144:0] pkt;
    input         dest;
    begin
`ifndef RTL_IOBDG
      if (!tb_lsu_on) begin
        if (q_cnt >= q_limit)
          // P0-3: mandatory failure - this line is in CMP_ERR_RE/
          // CMP_ERR_RE_NEG, so any lane that overflows is red even if
          // the diag verdict itself reads PASS.  At the physical limit
          // (32) the tail has already wrapped onto unconsumed entries;
          // with the test hook it trips early on healthy traffic.
          $display("[cmp_top_env] ERROR legacy drain FIFO full q_cnt=%0d limit=%0d t=%0t (overflow: oldest entries overwritten, run is corrupt)", q_cnt, q_limit, $time);
        // cpx_local_st_ack_type requires the CPX cpuid to match the
        // target core's const_cpuid (lsu_qctl2.v:2110) - without this a
        // fabricated ST_ACK routed to core1 is silently ignored.
        if (pkt[143:140] == 4'b0100)
          pkt[120:118] = {2'b0, dest};
        q_pkt[q_tail]  = pkt;
        q_dest[q_tail] = dest;
        q_tail = q_tail + 5'd1;
        q_cnt  = q_cnt + 6'd1;
      end
`endif
      // R31: in RTL_IOBDG mode there is no legacy response engine - the
      // real L2/IO path answers.  The capture half (boot_store_record at
      // the PCX snoop) still runs; only the fabricated-response queue is
      // compiled out, so a no-op here keeps the drain counters honest
      // instead of filling a queue nothing drains.
    end
  endtask

  function [144:0] q_mk_ifill;
    input [39:0] pa;
    input [1:0]  thr;
    reg [144:0] p;
    begin
      p = 145'b0;
      p[`CPX_VLD] = 1'b1;
      p[143:140]  = 4'b0001;              // IFILL_RET
      p[`CPX_NC]  = 1'b1;
      p[`CPX_TH_HI:`CPX_TH_LO] = thr;
      p[`CPX_IF4B] = 1'b1;                // one 4B instruction
      p[127:96] = 32'h0100_0000;
      p[95:64]  = 32'h0100_0000;
      p[63:32]  = 32'h0100_0000;
      p[31:0]   = 32'h0100_0000;
      case (pa[3:2])
        2'd0: p[127:96] = boot_prog_word(pa);
        2'd1: p[95:64]  = boot_prog_word(pa);
        2'd2: p[63:32]  = boot_prog_word(pa);
        2'd3: p[31:0]   = boot_prog_word(pa);
      endcase
      q_mk_ifill = p;
    end
  endfunction

  function [144:0] q_mk_load;
    input [39:0] pa;
    input [1:0]  thr;
    reg [144:0] p;
    begin
      p = 145'b0;
      p[`CPX_VLD] = 1'b1;
      p[143:140]  = 4'b0000;              // LOAD_RET
      p[`CPX_NC]  = 1'b1;
      p[`CPX_TH_HI:`CPX_TH_LO] = thr;
      // R4: an uncached 8B load takes its return data from the CPX
      // packet's 16B frame with the LOWEST address in the HIGHEST bits
      // - the same descending lane order as the IFILL_RET frame
      // (tb_lsu_protocol.v, R3.5 P0-1).  An 8B load at pa[3]=0 reads
      // p[127:64], at pa[3]=1 reads p[63:0]: fill both lanes so either
      // word alignment returns the right data.
      if (pa[39:12] == OSDEV_PAGE) begin
        // OS platform device registers (C6) shadow the mmio memory for
        // this one page.
        p[127:64] = osdev_read(pa);
        p[63:0]   = osdev_read(pa);
      end else begin
        p[127:64] = boot_mem_read(pa);
        p[63:0]   = boot_mem_read(pa);
      end
      q_mk_load = p;
    end
  endfunction

  function [144:0] q_mk_stack;
    input [1:0] thr;
    input [1:0] pkt_id;
    reg [144:0] p;
    begin
      p = 145'b0;
      p[`CPX_VLD] = 1'b1;
      p[143:140]  = 4'b0100;              // ST_ACK
      p[`CPX_TH_HI:`CPX_TH_LO] = thr;
      p[131:130] = pkt_id;
      q_mk_stack = p;
    end
  endfunction

  // ---- capture ----------------------------------------------------
  // P0-2: hold-while-VLD, commit-on-grant.  Measured protocol (probe,
  // identical in legacy and protocol modes): a packet rides
  // spc0_pcx_data_pa for exactly one cmp_gclk cycle (C0, VLD=1), the
  // source releases the bus combinationally when its grant lands, and the
  // per-destination grant pcx_spc0_grant_px[4:0] (bit i = destination i
  // accepted the packet) is readable exactly one cycle AFTER the bus
  // window (C1), one cycle before the delivery at the destination port
  // (C2).  So the packet must be HELD while it is on the bus and the
  // HELD copy committed at the grant: sampling the live bus at the grant
  // reads an empty bus (the earlier grant-triggered capture defect - Q
  // IFILL stayed 0 and legacy mode hung on its first IMISS), and the
  // still older VLD-edge trigger missed any request whose VLD stretch
  // carried no edge.  pk_vld_hold is the commit-exactly-once latch: it
  // clears on every commit unless a new packet is already on the bus the
  // same cycle, so back-to-back packets to the same destination - whose
  // grant bit stays high for two consecutive cycles - each commit exactly
  // once (a per-bit rising-edge detector would silently drop the second
  // commit; the once-latch already provides the dedup).  This block is
  // observation only in BOTH modes (scoreboard, MMIO shadow, verdict);
  // the legacy q_pkt responder below answers in legacy mode only and the
  // protocol responder (u_tb_lsu_protocol) answers in +tb_lsu_protocol
  // mode only.  R2-P0-2: q_push is gated on !tb_lsu_on, so in protocol
  // mode the legacy ring is not written at all (it used to fill and
  // wrap with no consumer; the responder is reset-gated off).
  reg [`PCX_WIDTH-1:0] pk_hold;
  reg                  pk_vld_hold;
  initial begin
    pk_hold     = {`PCX_WIDTH{1'b0}};
    pk_vld_hold = 1'b0;
  end

  always @(posedge cmp_top.iop.cmp_gclk) begin
    // hold the packet while it is on the bus
    if (cmp_top.iop.spc0_pcx_data_pa[`PCX_VLD] === 1'b1) begin
      pk_hold     <= cmp_top.iop.spc0_pcx_data_pa;
      pk_vld_hold <= 1'b1;
    end
    // commit the held copy when its grant lands (the bus is already
    // released by then, so only pk_hold still carries the packet)
    if (((|cmp_top.iop.pcx_spc0_grant_px) === 1'b1) &&
        (pk_vld_hold === 1'b1)) begin
      if (!$test$plusargs("oldserve")) begin
        // In realmem mode the bench only stands in for the JBus IO bridge:
        // it answers accesses in the uncached window PA[39]=1, which the
        // core routes to CPX dest 4 by design (ifu_ifqdp.v:413 destid =
        // {pa[39], pa[7:6]}, ifqctl.v:763 -> uncached).  Everything with
        // PA[39]=0 is cacheable and must be served by the real L2.
        if (pk_hold[`PCX_RQ_HI:`PCX_RQ_LO] == 5'b10000) begin
          $display("[cmp_top_env] Q IFILL  t=%0t pa=%h thr=%b",
                   $time, pk_hold[`PCX_AD_HI:`PCX_AD_LO],
                   pk_hold[`PCX_TH_HI:`PCX_TH_LO]);
          // cached-window ifill observability (round-63 kboot): L2-routed
          // kernel fetches never appear in the uncached stream, so a
          // boot that runs into cached memory goes dark.  Trace ifill
          // requests whose PA is below the uncached window boundary
          // in the kernel image range 0x400000..0x2000000 only - the
          // firmware's own cached-free execution makes this quiet
          // until the kernel starts, exactly the boot-progress signal
          // needed.  +trace_kif suppresses everything if absent.
          if ($test$plusargs("trace_kif") &&
              (pk_hold[`PCX_AD_HI:`PCX_AD_LO] >= 40'h0000400000) &&
              (pk_hold[`PCX_AD_HI:`PCX_AD_LO] <  40'h0002000000))
            $display("[cmp_top_env] K IFILL  t=%0t pa=%h thr=%b",
                     $time, pk_hold[`PCX_AD_HI:`PCX_AD_LO],
                     pk_hold[`PCX_TH_HI:`PCX_TH_LO]);
          if (!realmem_mode || (pk_hold[`PCX_AD_HI] === 1'b1))
            q_push2(q_mk_ifill(pk_hold[`PCX_AD_HI:`PCX_AD_LO],
                              pk_hold[`PCX_TH_HI:`PCX_TH_LO]),
                    pk_hold[`PCX_CP_LO]);
        end else if (pk_hold[`PCX_RQ_HI:`PCX_RQ_LO] == 5'b00000) begin
          if (pk_hold[`PCX_AD_HI] === 1'b1 &&
              ~pk_hold[`PCX_AD_HI-1] & pk_hold[`PCX_AD_HI-2]) begin
            // R14: L2-routed CSR space (pa[39:37]=101, i.e.
            // non_l2bnk = pa[39] & ~(~pa[38] & pa[37]) == 0 while
            // pa[39]=1, lsu_qctl1.v:1923) is served
            // exclusively by the real L2 in BOTH modes.  Fabricating
            // here double-answers (bench + real L2 completion): the
            // double ST_ACK over-runs the STB ack pointer, lsu_stbcnt
            // 4-bit-underflows to 15, the IFU parks the thread in
            // wm_stbwait forever (R14 legacy wedge t=15955500).
            $display("[cmp_top_env] Q LOAD   t=%0t pa=%h (L2 CSR window, left to L2)",
                     $time, pk_hold[`PCX_AD_HI:`PCX_AD_LO]);
          end else if (pk_hold[`PCX_AD_HI] === 1'b1) begin
            $display("[cmp_top_env] Q LOAD   t=%0t pa=%h (PROM, bench answers)",
                     $time, pk_hold[`PCX_AD_HI:`PCX_AD_LO]);
            q_push2(q_mk_load(pk_hold[`PCX_AD_HI:`PCX_AD_LO],
                             pk_hold[`PCX_TH_HI:`PCX_TH_LO]),
                    pk_hold[`PCX_CP_LO]);
          end else begin
            $display("[cmp_top_env] Q LOAD   t=%0t pa=%h -> left to L2",
                     $time, pk_hold[`PCX_AD_HI:`PCX_AD_LO]);
          end
        end else if ((pk_hold[`PCX_RQ_HI:`PCX_RQ_LO] == 5'b00001) ||
                     (pk_hold[`PCX_RQ_HI:`PCX_RQ_LO] == 5'b00111)) begin
          boot_store_record(pk_hold[`PCX_AD_HI:`PCX_AD_LO],
                            pk_hold[63:0],
                            pk_hold[`PCX_TH_HI:`PCX_TH_LO],
                            pk_hold[`PCX_SZ_HI:`PCX_SZ_LO]);
          if (pk_hold[`PCX_AD_HI] === 1'b1 &&
              ~pk_hold[`PCX_AD_HI-1] & pk_hold[`PCX_AD_HI-2]) begin
            // R14: CSR window stores are L2-exclusive (see the load case);
            // sctag_tagctl.v:1650 acks csr_wr as an ST_ACK itself.
            $display("[cmp_top_env] Q STORE  t=%0t pa=%h (L2 CSR window, left to L2)",
                     $time, pk_hold[`PCX_AD_HI:`PCX_AD_LO]);
          end else if (pk_hold[`PCX_AD_HI] === 1'b1) begin
            q_push2(q_mk_stack(pk_hold[`PCX_TH_HI:`PCX_TH_LO],
                              pk_hold[108:107]),
                    pk_hold[`PCX_CP_LO]);
          end else begin
            $display("[cmp_top_env] Q STL2  t=%0t pa=%h data=%h thr=%b",
                     $time, pk_hold[`PCX_AD_HI:`PCX_AD_LO],
                     pk_hold[63:0],
                     pk_hold[`CPX_TH_HI:`CPX_TH_LO]);
          end
        end else begin
          $display("[cmp_top_env] Q unhandled rq=%b pa=%h t=%0t",
                   pk_hold[`PCX_RQ_HI:`PCX_RQ_LO],
                   pk_hold[`PCX_AD_HI:`PCX_AD_LO], $time);
        end
      end
      // a new packet already on the bus keeps the hold valid; otherwise
      // this packet is done and must not commit twice
      if (cmp_top.iop.spc0_pcx_data_pa[`PCX_VLD] !== 1'b1)
        pk_vld_hold <= 1'b0;
    end
  end

`ifdef RTL_SPARC1
  // R11: exact core1 twin of the capture/commit block above.  sparc1 owns
  // its PCX output port (spc1_pcx_data_pa) and its grant return
  // (pcx_spc1_grant_px); the two ports are independent, so both cores can
  // have a packet in flight at once and each needs its own hold.  Queue
  // ordering across cores is irrelevant: per-core FIFO order is preserved
  // and coherence/ordering semantics live entirely in the L2.
  reg [`PCX_WIDTH-1:0] pk1_hold;
  reg                  pk1_vld_hold;
  initial begin
    pk1_hold     = {`PCX_WIDTH{1'b0}};
    pk1_vld_hold = 1'b0;
  end
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if (cmp_top.iop.spc1_pcx_data_pa[`PCX_VLD] === 1'b1) begin
      pk1_hold     <= cmp_top.iop.spc1_pcx_data_pa;
      pk1_vld_hold <= 1'b1;
    end
    if (((|cmp_top.iop.pcx_spc1_grant_px) === 1'b1) &&
        (pk1_vld_hold === 1'b1)) begin
      if (!$test$plusargs("oldserve")) begin
        if (pk1_hold[`PCX_RQ_HI:`PCX_RQ_LO] == 5'b10000) begin
          $display("[cmp_top_env] Q IFILL  t=%0t pa=%h thr=%b core=1",
                   $time, pk1_hold[`PCX_AD_HI:`PCX_AD_LO],
                   pk1_hold[`PCX_TH_HI:`PCX_TH_LO]);
          if (!realmem_mode || (pk1_hold[`PCX_AD_HI] === 1'b1))
            q_push2(q_mk_ifill(pk1_hold[`PCX_AD_HI:`PCX_AD_LO],
                              pk1_hold[`PCX_TH_HI:`PCX_TH_LO]),
                    pk1_hold[`PCX_CP_LO]);
        end else if (pk1_hold[`PCX_RQ_HI:`PCX_RQ_LO] == 5'b00000) begin
          if (pk1_hold[`PCX_AD_HI] === 1'b1 &&
              ~pk1_hold[`PCX_AD_HI-1] & pk1_hold[`PCX_AD_HI-2]) begin
            $display("[cmp_top_env] Q LOAD   t=%0t pa=%h (L2 CSR window, left to L2) core=1",
                     $time, pk1_hold[`PCX_AD_HI:`PCX_AD_LO]);
          end else if (pk1_hold[`PCX_AD_HI] === 1'b1) begin
            $display("[cmp_top_env] Q LOAD   t=%0t pa=%h (PROM, bench answers) core=1",
                     $time, pk1_hold[`PCX_AD_HI:`PCX_AD_LO]);
            q_push2(q_mk_load(pk1_hold[`PCX_AD_HI:`PCX_AD_LO],
                             pk1_hold[`PCX_TH_HI:`PCX_TH_LO]),
                    pk1_hold[`PCX_CP_LO]);
          end else begin
            $display("[cmp_top_env] Q LOAD   t=%0t pa=%h -> left to L2 core=1",
                     $time, pk1_hold[`PCX_AD_HI:`PCX_AD_LO]);
          end
        end else if ((pk1_hold[`PCX_RQ_HI:`PCX_RQ_LO] == 5'b00001) ||
                     (pk1_hold[`PCX_RQ_HI:`PCX_RQ_LO] == 5'b00111)) begin
          boot_store_record(pk1_hold[`PCX_AD_HI:`PCX_AD_LO],
                            pk1_hold[63:0],
                            pk1_hold[`PCX_TH_HI:`PCX_TH_LO],
                            pk1_hold[`PCX_SZ_HI:`PCX_SZ_LO]);
          if (pk1_hold[`PCX_AD_HI] === 1'b1 &&
              ~pk1_hold[`PCX_AD_HI-1] & pk1_hold[`PCX_AD_HI-2]) begin
            $display("[cmp_top_env] Q STORE  t=%0t pa=%h (L2 CSR window, left to L2) core=1",
                     $time, pk1_hold[`PCX_AD_HI:`PCX_AD_LO]);
          end else if (pk1_hold[`PCX_AD_HI] === 1'b1) begin
            q_push2(q_mk_stack(pk1_hold[`PCX_TH_HI:`PCX_TH_LO],
                              pk1_hold[108:107]),
                    pk1_hold[`PCX_CP_LO]);
          end else begin
            $display("[cmp_top_env] Q STL2  t=%0t pa=%h data=%h thr=%b core=1",
                     $time, pk1_hold[`PCX_AD_HI:`PCX_AD_LO],
                     pk1_hold[63:0],
                     pk1_hold[`CPX_TH_HI:`CPX_TH_LO]);
          end
        end else begin
          $display("[cmp_top_env] Q unhandled rq=%b pa=%h t=%0t core=1",
                   pk1_hold[`PCX_RQ_HI:`PCX_RQ_LO],
                   pk1_hold[`PCX_AD_HI:`PCX_AD_LO], $time);
        end
      end
      if (cmp_top.iop.spc1_pcx_data_pa[`PCX_VLD] !== 1'b1)
        pk1_vld_hold <= 1'b0;
    end
  end
`endif

  // ---- responder -------------------------------------------------

  // ST_ACK in-flight shadow.  The L2 request vector (sctagN_cpx_req_cq)
  // drops one cycle BEFORE its ST_ACK has crossed the CCX into
  // sparc0.cpx_spc_data_cx2, and q_idle_ct only watches the CPU-side CPX
  // vld.  Checking neither leaves a ~2 cycle hole in which the bench can
  // force an IFILL_RET on top of a real ST_ACK that is still in the CCX
  // pipeline; the forced rdy=1 makes the real sender think its packet was
  // consumed, so the ST_ACK is lost, stb_state_ack never sets and the STB
  // wedges (mem_2st / mem_sub).  Hold the bench off the CPX bus for a few
  // cycles after the L2 emits a ST_ACK (type=4) ONLY: the L2 drives idle
  // CPX packets almost every cycle, so gating on generic CPX activity
  // starves every boot IFILL response.  X is treated as inactive (===).
  // CPX transit shadow for sparc0-bound packets of ANY type.  The
  // request vector sctagN_cpx_req_cq[0] marks a packet destined to
  // sparc0 entering the crossbar; it drops before the packet finishes
  // crossing the CCX onto sparc0.cpx_spc_data_cx2.  Only ST_ACK was
  // shadowed historically (st_ack_busy above); data returns (LOAD_RET /
  // IFILL_RET, including atom-tagged CAS1 returns) crossed unprotected,
  // and a forced injection landing in that hole clobbered them: the
  // core then either never completes the load (wedge) or completes it
  // with the injected packet's data (corrupt rd).  Multi-thread CAS
  // traffic hits the hole constantly; single-thread cannot (the parked
  // thread generates no concurrent fetch pressure).
  reg [5:0] spc0_xit_busy;
  initial spc0_xit_busy = 6'b0;
  wire l2_to_spc0 =
        (cmp_top.iop.sctag0_cpx_req_cq[0] === 1'b1) ||
        (cmp_top.iop.sctag1_cpx_req_cq[0] === 1'b1);
  always @(posedge cmp_top.iop.cmp_gclk)
     spc0_xit_busy <= {spc0_xit_busy[4:0], l2_to_spc0};
  wire spc0_xit_gate = l2_to_spc0 || (spc0_xit_busy !== 6'b0);

`ifdef RTL_SPARC1
  // R11: same shadow for core1-bound CPX traffic.  CRITICAL for coherence:
  // the cross-core invalidation packets R11 exists to observe ARE
  // core1-bound ST_ACK-type CPX traffic (sctag broadcasts the store ack to
  // every other cpu whose directory bit is set, sctag_oqctl.v:723-731), so
  // a bench injection colliding with one would silently destroy exactly the
  // phenomenon under test.
  // Oracle R11-#4: extended to sctag2/3 as well - all four partitions
  // connect their CPX ports to the CCX in this build (iop.v:1516/1610/
  // 2303/2316), so the core1 shadow covers every possible source.  The
  // core0 shadow above is left at its frozen sctag0/1-only form: changing
  // it would perturb every single-core legacy baseline for a hole that
  // has never fired there; documented residual risk.
  reg [5:0] spc1_xit_busy;
  initial spc1_xit_busy = 6'b0;
  wire l2_to_spc1 =
        (cmp_top.iop.sctag0_cpx_req_cq[1] === 1'b1) ||
        (cmp_top.iop.sctag1_cpx_req_cq[1] === 1'b1) ||
        (cmp_top.iop.sctag2_cpx_req_cq[1] === 1'b1) ||
        (cmp_top.iop.sctag3_cpx_req_cq[1] === 1'b1);
  always @(posedge cmp_top.iop.cmp_gclk)
     spc1_xit_busy <= {spc1_xit_busy[4:0], l2_to_spc1};
  wire spc1_xit_gate = l2_to_spc1 || (spc1_xit_busy !== 6'b0);
`else
  // single-core build: constant 0, every gate below reduces to the frozen
  // single-core expression bit-for-bit.
  wire spc1_xit_gate = 1'b0;
`endif

`ifdef RTL_SPARC1
  wire spc1_core_cpx_idle = (cmp_top.iop.sparc1.cpx_spc_data_cx2[`CPX_VLD] !== 1'b1);
  // oracle R11-#4: dual-core legacy injection must also stay clear of
  // sctag2/3 CPX activity (they DO return packets to cores in this build).
  wire sctag23_cpx_idle = (cmp_top.iop.sctag2_cpx_req_cq === 8'b0) &&
                          (cmp_top.iop.sctag3_cpx_req_cq === 8'b0);
`else
  wire spc1_core_cpx_idle = 1'b1;
  wire sctag23_cpx_idle = 1'b1;
`endif

  // The transit shadow is ALWAYS ON: R9 proved the hole it closes is
  // not theoretical.  A 4-thread legacy mt_litmus run lost exactly one
  // CAS1 LOAD_RET this way: of 14 CAS1 completions observed at the L2
  // pipeline C9 stage, only 13 fill-consumed returns ever reached the
  // core - the missing one (thread 3, its mutex release) was replaced
  // on the wire by the forced IFILL injection the responder launched at
  // t=15321500, whose four-cycle type-1 hold covers exactly the cycle
  // the LOAD_RET crossed onto cpx_spc_data_cx2 (all 13 healthy
  // completions appear on the wire one cycle after C9; the injection
  // is in the run log at the exact loss cycle).  The thread still
  // restarted on the shadow-protected CAS2 store-ack and re-executed
  // the compare against the never-written %l2, trapping with the
  // pre-CAS swap operand 0.  With the shadow on, the same run passes
  // 4/4 threads and every one of the 22 CAS1 completions arrives on
  // the wire one cycle after its C9 hit.
  // Single-thread diags were structurally immune - a parked CAS thread
  // generates no concurrent fetch pressure, so no injection ever lands
  // in the transit window - which is why every pre-R9 legacy diag
  // stayed green.  Full mechanism analysis in DIAG_STATUS.md (R9).
  // +cpx_inject1c: present EVERY forced packet for exactly one cycle
  // - the core captures on every rdy cycle (lsu_qctl2 dfq_wr_en), so a
  // single-cycle pulse is the only duplication-free injection,
  // matching real CPX streaming.  Off by default: the 4-cycle hold is
  // part of the frozen legacy baselines and its duplication is
  // absorbed by the consumers (R6 finding, unchanged).
  reg cpx_inject1c;
  initial begin
    cpx_inject1c = $test$plusargs("cpx_inject1c") ? 1'b1 : 1'b0;
  end

  reg [3:0] st_ack_busy;
  initial st_ack_busy = 4'b0;
  wire l2_st_ack =
        (cmp_top.iop.sctag0_cpx_data_ca[`CPX_VLD] === 1'b1 &&
         cmp_top.iop.sctag0_cpx_data_ca[143:140] === 4'b0100) ||
        (cmp_top.iop.sctag1_cpx_data_ca[`CPX_VLD] === 1'b1 &&
         cmp_top.iop.sctag1_cpx_data_ca[143:140] === 4'b0100);
  always @(posedge cmp_top.iop.cmp_gclk)
     st_ack_busy <= {st_ack_busy[2:0], l2_st_ack};

  // The responder always block reads st_ack_busy (a non-blocking reg), so
  // it still sees 0 on the very cycle the L2 emits the ST_ACK.  mem_sub
  // forces its IFILL_RET on exactly that cycle; include the combinational
  // current-cycle value as well, otherwise that packet is still clobbered.
  wire st_ack_gate = l2_st_ack || (st_ack_busy !== 4'b0);
  // R13 (rewrite): the drain queue no longer force-overrides the core
  // CPX input.  Force injection was unfixably racy by construction:
  //   - a 4-cycle hold duplicates level-ingested packets (lsu_qctl2
  //     dfq_wr_en is level-based; R6 proved 4x duplicate ST_ACKs corrupt
  //     the store buffer);
  //   - a 1-cycle hold can miss conditional ingestion entirely
  //     (+cpx_inject1c experiment: receivers wedged in recv_poll);
  //   - either way the force window collides with real L2 packets in
  //     the cx/cx2/rpt-buf pipe (witnessed: CPX COLLISION core0
  //     rq=LOAD_RET, master wedged), and admission gates cannot cover
  //     the in-flight pipe without starving it.
  // The drain queue now transmits through the REAL CCX arbiter via the
  // IOB CPX port (io_cpx_req_cq / io_cpx_data_ca), exactly like the
  // proto responder (tb_lsu_protocol.v) whose handshake discipline is
  // mirrored here:
  //   * lcpx_req is a PER-CYCLE packet strobe, never held to grant
  //     (ccx_arb_srcq increments its queue every req cycle);
  //   * data lags req by exactly one cycle at the pin;
  //   * cpx_iob_grant_cx2 pulses once per granted packet.
  // Everything upstream is unchanged: q_push2 capture/fabrication of
  // PROM-window responses, queue order, por_busy POR sequencing.
`ifdef RTL_SPARC1
  localparam LCPX_OUTST_MAX = 2'd1;
`else
  localparam LCPX_OUTST_MAX = 2'd2;
`endif

  wire lcpx_gnt = (cmp_top.iop.cpx_iob_grant_cx2[0] === 1'b1)
`ifdef RTL_SPARC1
               || (cmp_top.iop.cpx_iob_grant_cx2[1] === 1'b1)
`endif
               ;
  // R13: the force injector's in-flight guards were not decorative.
  // The first legacy IPI run proved it: the sctag INT_RET for the
  // master's P1 interrupt was generated and GRANTED by the CCX arbiter
  // at t=10316500, and the unguarded lcpx engine injected the next
  // drain response at t=10317500 - the exact CPX destination window
  // the INT_RET was crossing.  The interrupt never reached the core
  // (zero tt-0x60 vector fetches, machine otherwise healthy).  The
  // real IOB streams with the same restraint the RTL masters have; the
  // bench must restore it here: never present a drain packet while any
  // sctag CPX request/grant or core-destined transit is in flight, and
  // hold off a few cycles afterwards for the cx/cx2/rpt-buf drain.
  // R13, final admission discipline: flow control only.  The INT_RET
  // window guard and hold-off were removed after probe evidence showed
  // they were never the mechanism (the receivers were dead before any
  // interrupt was sent in every run; the proto responder injects
  // through the same arbiter with zero guards and delivers cleanly).
  wire lcpx_do_pop = !tb_lsu_on && !$test$plusargs("oldserve") &&
                     (por_busy == 1'b0) && (q_cnt != 4'd0) &&
                     (lcpx_outst < LCPX_OUTST_MAX) &&
                     (cmp_top.iop.cpx_spc0_data_rdy_cx2_buf1 !== 1'b1)
`ifdef RTL_SPARC1
                  && (cmp_top.iop.cpx_spc1_data_rdy_cx2_buf1 !== 1'b1)
`endif
                     ;

  always @(posedge cmp_top.iop.cmp_gclk) begin
    if (!$test$plusargs("oldserve")) begin
      if (lcpx_do_pop) begin
`ifdef RTL_SPARC1
        lcpx_req   <= q_dest[q_head] ? 8'b0000_0010 : 8'b0000_0001;
`else
        lcpx_req   <= 8'b0000_0001;
`endif
        lcpx_stage <= q_pkt[q_head];
        q_head = q_head + 5'd1;
        q_cnt  = q_cnt - 6'd1;
        $display("[cmp_top_env] Q RESP   t=%0t rq=%b vld=%b",
                 $time, q_pkt[q_head-5'd1][143:140], q_pkt[q_head-5'd1][`CPX_VLD]);
      end else begin
        lcpx_req <= 8'b0;
      end
      lcpx_data <= lcpx_stage;
      if (lcpx_do_pop) begin
        if (lcpx_gnt && lcpx_outst != 2'd0)
          lcpx_outst <= lcpx_outst;
        else
          lcpx_outst <= lcpx_outst + 2'd1;
      end else if (lcpx_gnt && lcpx_outst != 2'd0) begin
        lcpx_outst <= lcpx_outst - 2'd1;
      end
    end
  end

  reg intr_trace;
  initial intr_trace = $test$plusargs("intr_trace") ? 1'b1 : 1'b0;
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if (intr_trace && (($time > 7200000) && ($time < 8300000) || ($time > 32000000) && ($time < 38000000))) begin
        $display("[INTRTR] t=%0t tick=%h cmp0=%h match=%b sft0=%b sftid=%h pil0=%h sftvld=%b ifum=%b thrd0traps=%b tl0=%h st0=%h si3=%b supven=%b anyif=%b force=%b ivlds=%b ivldd=%b ivlde=%b ivldm=%b killf=%b killd=%b kille=%b act=%b vlds=%b rbsd=%b rbse=%b",
          $time,
          cmp_top.iop.sparc0.tlu.tdp.true_tick[12:0],
          cmp_top.iop.sparc0.tlu.tdp.true_tickcmp0[12:0],
          cmp_top.iop.sparc0.tlu.tdp.tick_match,
          cmp_top.iop.sparc0.tlu.tdp.sftint0[0],
          cmp_top.iop.sparc0.tlu.tcl.sftint0_id,
          cmp_top.iop.sparc0.tlu.tcl.true_pil0,
          cmp_top.iop.sparc0.tlu.tcl.tlu_sftint_vld[0],
          cmp_top.iop.sparc0.ifu.fcl.ifu_tlu_sftint_m,
          cmp_top.iop.sparc0.tlu.tcl.thrd0_traps,
          cmp_top.iop.sparc0.tlu.tcl.trp_lvl0,
          cmp_top.iop.sparc0.ifu.swl.thrfsm0.thr_state,
          cmp_top.iop.sparc0.ifu.fcl.sftint_i3[0],
          cmp_top.iop.sparc0.ifu.fcl.supv_int_en_d1[0],
          cmp_top.iop.sparc0.ifu.fcl.any_intr_vec_f[0],
          cmp_top.iop.sparc0.ifu.fcl.force_intr_s,
          cmp_top.iop.sparc0.ifu.fcl.intr_vld_s,
          cmp_top.iop.sparc0.ifu.fcl.intr_vld_d,
          cmp_top.iop.sparc0.ifu.fcl.intr_vld_e,
          cmp_top.iop.sparc0.ifu.fcl.intr_vld_m,
          cmp_top.iop.sparc0.ifu.fcl.kill_intr_f,
          cmp_top.iop.sparc0.ifu.fcl.kill_intr_d,
          cmp_top.iop.sparc0.ifu.fcl.kill_intr_e,
          cmp_top.iop.sparc0.ifu.fcl.dtu_fcl_thr_active[0],
          cmp_top.iop.sparc0.ifu.fcl.valid_s,
          cmp_top.iop.sparc0.ifu.fcl.rb_stg_d,
          cmp_top.iop.sparc0.ifu.fcl.rb_stg_e);
      $display("[MONDO] t=%0t cmh0=%h cmt0=%h cmp0=%b mtrap0=%b hw0=%b tw0=%b sftvld0=%b qwe=%b qwm=%b qwg=%b rwm=%b rwg=%b flsh=%b",
          $time,
          cmp_top.iop.sparc0.tlu.tlu_hyperv.cpu_mondo0_head,
          cmp_top.iop.sparc0.tlu.tlu_hyperv.cpu_mondo0_tail,
          cmp_top.iop.sparc0.tlu.tlu_hyperv.tlu_cpu_mondo_cmp[0],
          cmp_top.iop.sparc0.tlu.tcl.tlu_cpu_mondo_trap[0],
          cmp_top.iop.sparc0.tlu.tlu_hyperv.cpu_mondo_head_wr_g[0],
          cmp_top.iop.sparc0.tlu.tlu_hyperv.cpu_mondo_tail_wr_g[0],
          cmp_top.iop.sparc0.tlu.tcl.tlu_sftint_vld[0],
          cmp_top.iop.sparc0.tlu.tlu_hyperv.asi_queue_write_pq_m,
          cmp_top.iop.sparc0.tlu.tlu_hyperv.asi_queue_write_m,
          cmp_top.iop.sparc0.tlu.tlu_hyperv.asi_queue_write_g,
          cmp_top.iop.sparc0.tlu.tlu_hyperv.asi_queue_rw_m,
          cmp_top.iop.sparc0.tlu.tlu_hyperv.asi_queue_rw_g,
          cmp_top.iop.sparc0.tlu.tlu_hyperv.local_flush_all_w);
    end
  end

`ifdef POR_TRACE
  // R11 debug: sample what actually arrives at each core's CPX input.
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if (cmp_top.iop.sparc0.cpx_spc_data_cx2[`CPX_VLD] === 1'b1)
      $display("[PORTR] t=%0t C0 cpx vld rq=%b thr12_8=%b",
               $time, cmp_top.iop.sparc0.cpx_spc_data_cx2[143:140],
               cmp_top.iop.sparc0.cpx_spc_data_cx2[12:8]);
`ifdef RTL_SPARC1
    if (cmp_top.iop.sparc1.cpx_spc_data_cx2[`CPX_VLD] === 1'b1)
      $display("[PORTR] t=%0t C1 cpx vld rq=%b thr12_8=%b",
               $time, cmp_top.iop.sparc1.cpx_spc_data_cx2[143:140],
               cmp_top.iop.sparc1.cpx_spc_data_cx2[12:8]);
`endif
  end
`endif

`ifdef L2_FILL_TRACE
  // Fill-path probes: does the DRAM data reach sctag0 and does tagctl
  // actually write it into the scbuf?  Paired with +l2trace model output.
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if (cmp_top.iop.sctag0.tagctl.scbuf_fbwr_wen_r2 !== 16'b0 ||
        cmp_top.iop.dram02_scbuf0_data_r2 !== 128'b0 ||
        cmp_top.iop.dram02_scbuf0_data_r2_buf3 !== 128'b0 ||
        cmp_top.iop.dram02_scbuf0_data_r2_d1 !== 128'b0)
      $display("[FILLP] t=%0t r2=%h buf3=%h d1=%h wen_r2=%h chunk_r1=%0d vld_r1=%b",
               $time, cmp_top.iop.dram02_scbuf0_data_r2,
               cmp_top.iop.dram02_scbuf0_data_r2_buf3,
               cmp_top.iop.dram02_scbuf0_data_r2_d1,
               cmp_top.iop.sctag0.tagctl.scbuf_fbwr_wen_r2,
               cmp_top.iop.sctag0.tagctl.dram_sctag_chunk_id_r1,
               cmp_top.iop.sctag0.tagctl.dram_sctag_data_vld_r1);
  end
`endif

`ifdef L2_MT_TRACE
  // Multi-thread bring-up probes: does each thread's POR reset packet reach
  // the TLU interrupt path, and does the IFU ever acknowledge it?
  reg [3:0] mt_prst_d, mt_rthr_d, mt_cpxq_d;
  reg       mt_cpxv_d, mt_rsti_d;
  initial begin
    mt_prst_d = 4'b0; mt_rthr_d = 4'b0; mt_cpxq_d = 4'b0;
    mt_cpxv_d = 1'b0; mt_rsti_d = 1'b0;
  end
  always @(posedge cmp_top.iop.cmp_gclk) begin
    mt_prst_d <= cmp_top.iop.sparc0.tlu.tlu_por_rstint_g;
    mt_rthr_d <= cmp_top.iop.sparc0.tlu_ifu_rstthr_i2;
    mt_cpxv_d <= cmp_top.iop.sparc0.lsu_tlu_cpx_vld;
    mt_cpxq_d <= cmp_top.iop.sparc0.lsu_tlu_cpx_req;
    mt_rsti_d <= cmp_top.iop.sparc0.ifu_tlu_rstint_m;
    if (cmp_top.iop.sparc0.tlu.tlu_por_rstint_g !== mt_prst_d)
      $display("[MT] t=%0t por_rstint_g=%b (tlu per-thread POR reset)",
               $time, cmp_top.iop.sparc0.tlu.tlu_por_rstint_g);
    if (cmp_top.iop.sparc0.lsu_tlu_cpx_vld === 1'b1 && mt_cpxv_d !== 1'b1)
      $display("[MT] t=%0t lsu_tlu_cpx req=%b", $time,
               cmp_top.iop.sparc0.lsu_tlu_cpx_req);
    if (cmp_top.iop.sparc0.tlu_ifu_rstthr_i2 !== mt_rthr_d)
      $display("[MT] t=%0t tlu_ifu_rstthr_i2=%b", $time,
               cmp_top.iop.sparc0.tlu_ifu_rstthr_i2);
    if (cmp_top.iop.sparc0.ifu_tlu_rstint_m !== mt_rsti_d)
      $display("[MT] t=%0t ifu_tlu_rstint_m=%b", $time,
               cmp_top.iop.sparc0.ifu_tlu_rstint_m);
  end
`endif

`ifdef L2_MT_TRACE
  // Multi-thread shared-L2 probes: which partition each request goes to,
  // whether the DRAM model returns data for it, and whether the L2 answers
  // the core.
  integer mt2_p0 = 0, mt2_p1 = 0;
  integer mt2_dv0 = 0, mt2_dv1 = 0, mt2_ak0 = 0, mt2_ak1 = 0;
  integer mt2_r0 = 0, mt2_r1 = 0;
  reg mt2_v0_d, mt2_v1_d, mt2_c0_d, mt2_c1_d;
  initial begin
    mt2_v0_d = 1'b0; mt2_v1_d = 1'b0; mt2_c0_d = 1'b0; mt2_c1_d = 1'b0;
  end
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if ($time >= 4500000) begin
      // inbound PCX requests, one print per packet
      if (cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_VLD] === 1'b1 &&
          mt2_v0_d !== 1'b1 && mt2_p0 < 16) begin
        mt2_p0 = mt2_p0 + 1;
        $display("[MT2] t=%0t p0 IN rq=%b ad=%h thr=%b", $time,
                 cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_RQ_HI:`PCX_RQ_LO],
                 cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_AD_HI:`PCX_AD_LO],
                 cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_TH_HI:`PCX_TH_LO]);
      end
      mt2_v0_d <= (cmp_top.iop.sctag0.pcx_sctag_data_px2[`PCX_VLD] === 1'b1);
      if (cmp_top.iop.sctag1.pcx_sctag_data_px2[`PCX_VLD] === 1'b1 &&
          mt2_v1_d !== 1'b1 && mt2_p1 < 16) begin
        mt2_p1 = mt2_p1 + 1;
        $display("[MT2] t=%0t p1 IN rq=%b ad=%h thr=%b", $time,
                 cmp_top.iop.sctag1.pcx_sctag_data_px2[`PCX_RQ_HI:`PCX_RQ_LO],
                 cmp_top.iop.sctag1.pcx_sctag_data_px2[`PCX_AD_HI:`PCX_AD_LO],
                 cmp_top.iop.sctag1.pcx_sctag_data_px2[`PCX_TH_HI:`PCX_TH_LO]);
      end
      mt2_v1_d <= (cmp_top.iop.sctag1.pcx_sctag_data_px2[`PCX_VLD] === 1'b1);
      // DRAM model data / ack
      if (cmp_top.iop.dram02_sctag0_data_vld_r0 === 1'b1 && mt2_dv0 < 24) begin
        mt2_dv0 = mt2_dv0 + 1;
        $display("[MT2] t=%0t p0 DRAM dv", $time);
      end
      if (cmp_top.iop.dram13_sctag1_data_vld_r0 === 1'b1 && mt2_dv1 < 24) begin
        mt2_dv1 = mt2_dv1 + 1;
        $display("[MT2] t=%0t p1 DRAM dv", $time);
      end
      if (cmp_top.iop.dram02_sctag0_rd_ack === 1'b1 && mt2_ak0 < 16) begin
        mt2_ak0 = mt2_ak0 + 1;
        $display("[MT2] t=%0t p0 DRAM rd_ack wr_ack=%b", $time,
                 cmp_top.iop.dram02_sctag0_wr_ack);
      end
      if (cmp_top.iop.dram13_sctag1_rd_ack === 1'b1 && mt2_ak1 < 16) begin
        mt2_ak1 = mt2_ak1 + 1;
        $display("[MT2] t=%0t p1 DRAM rd_ack wr_ack=%b", $time,
                 cmp_top.iop.dram13_sctag1_wr_ack);
      end
      // L2 -> core replies
      if (cmp_top.iop.sctag0_cpx_data_ca[`CPX_VLD] === 1'b1 &&
          mt2_c0_d !== 1'b1 && mt2_r0 < 16) begin
        mt2_r0 = mt2_r0 + 1;
        $display("[MT2] t=%0t p0 OUT rq=%b thr=%b", $time,
                 cmp_top.iop.sctag0_cpx_data_ca[`CPX_RQ_HI:`CPX_RQ_LO],
                 cmp_top.iop.sctag0_cpx_data_ca[`CPX_TH_HI:`CPX_TH_LO]);
      end
      mt2_c0_d <= (cmp_top.iop.sctag0_cpx_data_ca[`CPX_VLD] === 1'b1);
      if (cmp_top.iop.sctag1_cpx_data_ca[`CPX_VLD] === 1'b1 &&
          mt2_c1_d !== 1'b1 && mt2_r1 < 16) begin
        mt2_r1 = mt2_r1 + 1;
        $display("[MT2] t=%0t p1 OUT rq=%b thr=%b", $time,
                 cmp_top.iop.sctag1_cpx_data_ca[`CPX_RQ_HI:`CPX_RQ_LO],
                 cmp_top.iop.sctag1_cpx_data_ca[`CPX_TH_HI:`CPX_TH_LO]);
      end
      mt2_c1_d <= (cmp_top.iop.sctag1_cpx_data_ca[`CPX_VLD] === 1'b1);
    end
  end
`endif

`ifdef L2_MT_TRACE
  // Are the partitions *trying* to send to the core while the threads are
  // stuck?  cpx_req_cq is the sctag's request to the CPX concentrator.
  reg [7:0] mt3_q0_d, mt3_q1_d;
  integer mt3_n = 0;
  initial begin mt3_q0_d = 8'h0; mt3_q1_d = 8'h0; end
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if ($time >= 6500000 && mt3_n < 60) begin
      if (cmp_top.iop.sctag0_cpx_req_cq !== mt3_q0_d) begin
        mt3_q0_d <= cmp_top.iop.sctag0_cpx_req_cq;
        mt3_n = mt3_n + 1;
        $display("[MT3] t=%0t p0 req_cq=%b p1 req_cq=%b atom0=%b oqfull0=%b",
                 $time, cmp_top.iop.sctag0_cpx_req_cq,
                 cmp_top.iop.sctag1_cpx_req_cq,
                 cmp_top.iop.sctag0_cpx_atom_cq,
                 cmp_top.iop.sctag0.arbctl.oqctl_arbctl_full_px2);
      end
      if (cmp_top.iop.sctag1_cpx_req_cq !== mt3_q1_d) begin
        mt3_q1_d <= cmp_top.iop.sctag1_cpx_req_cq;
        mt3_n = mt3_n + 1;
        $display("[MT3] t=%0t (p1) req_cq=%b p0 req_cq=%b atom1=%b oqfull1=%b",
                 $time, cmp_top.iop.sctag1_cpx_req_cq,
                 cmp_top.iop.sctag0_cpx_req_cq,
                 cmp_top.iop.sctag1_cpx_atom_cq,
                 cmp_top.iop.sctag1.arbctl.oqctl_arbctl_full_px2);
      end
    end
  end
`endif

`ifdef L2_MT_TRACE
  // Miss-buffer side of the partitions: is the stuck load treated as a hit,
  // an MB hit, is the MB near full, does the store's 64B merge ever complete?
  reg [5:0] mt4_b0_d, mt4_b1_d;
  integer mt4_n = 0;
  wire [5:0] mt4_b0 = {cmp_top.iop.sctag0.arbctl.mbsel_px2,
                       cmp_top.iop.sctag0.mbctl_hit_c3,
                       cmp_top.iop.sctag0.mbctl_wr64_miss_comp_c3,
                       cmp_top.iop.sctag0.mbf_insert_c4,
                       cmp_top.iop.sctag0.mbf_delete_c4,
                       cmp_top.iop.sctag0.mbctl_arbctl_cnt12_px2_prev};
  wire [5:0] mt4_b1 = {cmp_top.iop.sctag1.arbctl.mbsel_px2,
                       cmp_top.iop.sctag1.mbctl_hit_c3,
                       cmp_top.iop.sctag1.mbctl_wr64_miss_comp_c3,
                       cmp_top.iop.sctag1.mbf_insert_c4,
                       cmp_top.iop.sctag1.mbf_delete_c4,
                       cmp_top.iop.sctag1.mbctl_arbctl_cnt12_px2_prev};
  initial begin mt4_b0_d = 6'b0; mt4_b1_d = 6'b0; end
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if ($time >= 6400000 && mt4_n < 140) begin
      if (mt4_b0 !== mt4_b0_d) begin
        mt4_b0_d <= mt4_b0;
        mt4_n = mt4_n + 1;
        $display("[MT4] t=%0t p0 mbsel=%b mhit=%b wr64=%b ins=%b del=%b nearfull=%b",
                 $time, mt4_b0[5], mt4_b0[4], mt4_b0[3], mt4_b0[2], mt4_b0[1], mt4_b0[0]);
      end
      if (mt4_b1 !== mt4_b1_d) begin
        mt4_b1_d <= mt4_b1;
        mt4_n = mt4_n + 1;
        $display("[MT4] t=%0t p1 mbsel=%b mhit=%b wr64=%b ins=%b del=%b nearfull=%b",
                 $time, mt4_b1[5], mt4_b1[4], mt4_b1[3], mt4_b1[2], mt4_b1[1], mt4_b1[0]);
      end
    end
  end
`endif

`ifdef L2_MT_TRACE
  // After the stuck load: does the partition ever ask DRAM for the line, and
  // is the fill buffer / miss buffer still holding something?
  integer mt5_n0 = 0, mt5_n1 = 0;
  reg mt5_r1_d, mt5_fb1_d;
  initial begin mt5_r1_d = 1'b0; mt5_fb1_d = 1'b0; end
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if ($time >= 6900000) begin
      if (cmp_top.iop.sctag1_dram13_rd_req_d1 === 1'b1 && mt5_r1_d !== 1'b1 &&
          mt5_n1 < 20) begin
        $display("[MT5] t=%0t p1 DRAM rd_req ad=%h id=%h", $time,
                 cmp_top.iop.sctag1_dram13_addr_d1,
                 cmp_top.iop.sctag1_dram13_rd_req_id_d1);
        mt5_n1 = mt5_n1 + 1;
      end
      mt5_r1_d <= (cmp_top.iop.sctag1_dram13_rd_req_d1 === 1'b1);
      if (cmp_top.iop.sctag0_dram02_rd_req_d1 === 1'b1 && mt5_n0 < 20) begin
        mt5_n0 = mt5_n0 + 1;
        $display("[MT5] t=%0t p0 DRAM rd_req ad=%h id=%h", $time,
                 cmp_top.iop.sctag0_dram02_addr_d1,
                 cmp_top.iop.sctag0_dram02_rd_req_id_d1);
      end
    end
  end
`endif

`ifdef L2_MT_TRACE
  // p1 miss-buffer state, cycle by cycle, across the store->load stall.
  // dram_pick_prev needs: no pick in flight, dram ack not pending, a free
  // fill-buffer entry, and at least one mb_dram_ready bit.  Print all of
  // them together so one of them being stuck is immediately visible.
  reg [63:0] mt6_d;
  integer mt6_n = 0;
  initial mt6_d = 64'h0;
  wire [63:0] mt6_v = { cmp_top.iop.sctag1.mbctl.mb_valid[15:0],
                        cmp_top.iop.sctag1.mbctl.mb_dram_ready[15:0],
                        cmp_top.iop.sctag1.mbctl.mb_rdma[15:0],
                        cmp_top.iop.sctag1.fbctl.fb_count[3:0],
                        cmp_top.iop.sctag1.fbctl.l2_bypass_mode_on_d1,
                        cmp_top.iop.sctag1.fbctl_mbctl_entry_avail,
                        cmp_top.iop.sctag1.mbctl.dram_ack_pend_state,
                        cmp_top.iop.sctag1.mbctl.dram_pick_prev,
                        cmp_top.iop.sctag1.mbctl.dram_pick,
                        cmp_top.iop.sctag1.mbctl.mbctl_hit_c2,
                        cmp_top.iop.sctag1.tagctl_miss_unqual_c2,
                        cmp_top.iop.sctag1.mbctl.dram_sctag_rd_ack_d1 };
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if ($time >= 6900000 && mt6_n < 90 && mt6_v !== mt6_d) begin
      mt6_d <= mt6_v;
      mt6_n = mt6_n + 1;
      $display("[MT6] t=%0t valid=%b dready=%b rdma=%b fbc=%h byp=%b avail=%b ackp=%b pickp=%b pick=%b mbhit=%b miss=%b ackd=%b",
               $time, mt6_v[59:44], mt6_v[43:28], mt6_v[27:12],
               mt6_v[11:8], mt6_v[7], mt6_v[6], mt6_v[5], mt6_v[4],
               mt6_v[3], mt6_v[2], mt6_v[1], mt6_v[0]);
    end
  end
`endif

`ifdef L2_FORCE_ON
  // EXPERIMENT: the L2 powers up with L2_control bit0 = 1, i.e. "L2 off"
  // (bypass) mode, in which the fill buffer is one entry deep and every
  // access goes to DRAM.  Nothing in the diag images ever clears it, so
  // every mem test so far ran in bypass mode.  Force the bit to 0 in both
  // sctag partitions to see how the tests behave with the L2 actually on.
  initial begin
    force cmp_top.iop.sctag0.csr.csr_l2_control_reg_0_l = 1'b1;
    force cmp_top.iop.sctag1.csr.csr_l2_control_reg_0_l = 1'b1;
  end
`endif

// P0-4: the R10/R11 divergence bridge that used to live here is gone.
// lsu.v now declares `wire lsu_dtlb_cam_real_e;` at module scope
// (portability fix, user-directed class), so Icarus, Verilator, Yosys
// and VCS all resolve the SAME net for the generate-scope driver and
// the module-scope cam-key consumer.  The historical record: lsu.v
// connected lsu_dctl's lsu_dtlb_cam_real_e output inside generate
// scope g_b4_n but consumed it at module scope without declaring the
// wire; VCS resolved the implicit net at module scope, iverilog left
// the consumer at z, x-poisoning every DTLB compare
// (cam_data[14:13]).  The bridge forced the module-scope net from
// the generate-scope driver.  Any regression of this fix shows up
// first in mmu_xlate, the only translation-on lane.
  // ------------------------------------------------------------------
  // round-14 tt78 discriminator probe (+tt78_probe, sctag1 UE victim
  // bank): the async ERR_RET leg end to end.  fb_uerr is the per-FBID
  // sticky uncorrectable-fill flag; clear_err_c3 is the fill-buffer-hit
  // clear that can consume it before fill decode; fbctl_dis_uerr_c3 is
  // the once-per-fill error admission; uerr_ack_c5/c7 the tagctl/oqctl
  // pipeline toward the CPX ERR_RET; ue_rep_i2 the core-side one-cycle
  // admission with its ifqadv gate.  Printed on ANY activity, not on a
  // fixed cadence - the events are a handful of cycles each.
  // ------------------------------------------------------------------
  reg tt78_probe;
  initial tt78_probe = $test$plusargs("tt78_probe") ? 1'b1 : 1'b0;
  reg [7:0] t78_fbu_d1, t78_clr_d1;
  reg       t78_dis_d1, t78_ack5_d1, t78_ack7_d1, t78_uerep_d1;
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if (tt78_probe) begin
      if (cmp_top.iop.sctag1.fbctl.fb_uerr !== t78_fbu_d1)
        $display("[cmp_top_env] T78 t=%0t sctag1 fb_uerr %b -> %b",
                 $time, t78_fbu_d1, cmp_top.iop.sctag1.fbctl.fb_uerr);
      if (cmp_top.iop.sctag1.fbctl.clear_err_c3 !== 8'b0 &&
          cmp_top.iop.sctag1.fbctl.clear_err_c3 !== t78_clr_d1)
        $display("[cmp_top_env] T78 t=%0t sctag1 clear_err_c3=%b fb_hit_vec_c3=%b hit=%b",
                 $time, cmp_top.iop.sctag1.fbctl.clear_err_c3,
                 cmp_top.iop.sctag1.fbctl.fb_hit_vec_c3,
                 cmp_top.iop.sctag1.fbctl.fbctl_hit_c3);
      if (cmp_top.iop.sctag1.fbctl.fbctl_dis_uerr_c3 !== t78_dis_d1)
        $display("[cmp_top_env] T78 t=%0t sctag1 fbctl_dis_uerr_c3=%b",
                 $time, cmp_top.iop.sctag1.fbctl.fbctl_dis_uerr_c3);
      if (cmp_top.iop.sctag1.tagctl.tagctl_uerr_ack_c5 !== t78_ack5_d1)
        $display("[cmp_top_env] T78 t=%0t sctag1 tagctl_uerr_ack_c5=%b nceen_d1=%b",
                 $time, cmp_top.iop.sctag1.tagctl.tagctl_uerr_ack_c5,
                 cmp_top.iop.sctag1.tagctl.error_nceen_d1);
      if (cmp_top.iop.sctag1.oqctl.uerr_ack_c7 !== t78_ack7_d1)
        $display("[cmp_top_env] T78 t=%0t sctag1 uerr_ack_c7=%b",
                 $time, cmp_top.iop.sctag1.oqctl.uerr_ack_c7);
      if (cmp_top.iop.sparc0.ifu.ifqctl.ue_rep_i2 !== t78_uerep_d1)
        $display("[cmp_top_env] T78 t=%0t core0 ue_rep_i2=%b ifqadv=%b cpxue=%b",
                 $time, cmp_top.iop.sparc0.ifu.ifqctl.ue_rep_i2,
                 cmp_top.iop.sparc0.ifu.ifqctl.ifc_inv_ifqadv_i2,
                 cmp_top.iop.sparc0.ifu.ifqctl.ifd_ifc_cpxue_i2);
      t78_fbu_d1  <= cmp_top.iop.sctag1.fbctl.fb_uerr;
      t78_clr_d1  <= cmp_top.iop.sctag1.fbctl.clear_err_c3;
      t78_dis_d1  <= cmp_top.iop.sctag1.fbctl.fbctl_dis_uerr_c3;
      t78_ack5_d1 <= cmp_top.iop.sctag1.tagctl.tagctl_uerr_ack_c5;
      t78_ack7_d1 <= cmp_top.iop.sctag1.oqctl.uerr_ack_c7;
      t78_uerep_d1 <= cmp_top.iop.sparc0.ifu.ifqctl.ue_rep_i2;
    end
  end

  //====================================================================
  // +iob_dbg (round 31): real-IO boot chain instrument.  Zero output
  // when the plusarg is absent - frozen-lane neutral.  Traces the CTU
  // wake-thread chain, iobdg firstthr packet, IOB PCX/CPX traffic, UCB
  // client activity and the SPI serial-ROM pins.  Config-independent:
  // meaningful in RTL_IOBDG builds; in the no-iobdg build the iobdg
  // probes read inactive/X and are simply noise-free because nothing
  // fires (the plusarg is never used there).
  //====================================================================
`ifdef RTL_IOBDG
  reg iob_dbg;
  initial iob_dbg = $test$plusargs("iob_dbg") ? 1'b1 : 1'b0;

  reg [13:0] iobd_ctrlsm_d1;
  reg        iobd_wake_d1, iobd_plllock_d1;
  initial begin
    iobd_ctrlsm_d1  = 14'b0;
    iobd_wake_d1    = 1'b0;
    iobd_plllock_d1 = 1'b0;
  end
  always @(posedge cmp_top.iop.jbus_gclk) begin
    if (iob_dbg) begin
      if (cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_ctrl.ctrlsm !== iobd_ctrlsm_d1)
        $display("[iobdbg] t=%0t ctrlsm %h -> %h", $time, iobd_ctrlsm_d1,
                 cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_ctrl.ctrlsm);
      iobd_ctrlsm_d1 <= cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_ctrl.ctrlsm;
      if (cmp_top.iop.ctu.ctu_clsp.pll_locked_jl !== iobd_plllock_d1)
        $display("[iobdbg] t=%0t pll_locked_jl %b -> %b", $time, iobd_plllock_d1,
                 cmp_top.iop.ctu.ctu_clsp.pll_locked_jl);
      iobd_plllock_d1 <= cmp_top.iop.ctu.ctu_clsp.pll_locked_jl;
      if (cmp_top.iop.ctu_iob_wake_thr !== iobd_wake_d1)
        $display("[iobdbg] t=%0t ctu_iob_wake_thr %b -> %b", $time, iobd_wake_d1,
                 cmp_top.iop.ctu_iob_wake_thr);
      iobd_wake_d1 <= cmp_top.iop.ctu_iob_wake_thr;
    end
  end

  // firstthr_int inside iobdg_ctrl + CPX packet emission
  always @(posedge cmp_top.iop.cmp_gclk) begin
    if (iob_dbg) begin
      if (cmp_top.iop.iobdg.iobdg_ctrl.firstthr_int_vld === 1'b1)
        $display("[iobdbg] t=%0t firstthr_int_vld thr=%h", $time,
                 cmp_top.iop.iobdg.iobdg_ctrl.firstthr_int_thr);
      if (cmp_top.iop.pcx_iob_data_rdy_px2 === 1'b1 &&
          cmp_top.iop.pcx_iob_data_px2[123] === 1'b1)
        $display("[iobdbg] t=%0t IOB PCX rq=%b pa=%h thr=%b", $time,
                 cmp_top.iop.pcx_iob_data_px2[122:118],
                 cmp_top.iop.pcx_iob_data_px2[103:64],
                 cmp_top.iop.pcx_iob_data_px2[`PCX_TH_HI:`PCX_TH_LO]);
      if (cmp_top.iop.iob_cpx_req_cq !== 8'b0)
        $display("[iobdbg] t=%0t IOB CPX req_cq=%h data139_136=%h", $time,
                 cmp_top.iop.iob_cpx_req_cq, cmp_top.iop.iob_cpx_data_ca[139:136]);
    end
  end

  // Deep chain-state sampler for stall forensics: periodic snapshot of
  // the SPI/UCB interface state through the boot window.  sck toggle
  // count exposes whether the serial clock runs at all; ssi_sm/if_sm
  // show where the handshake wedges.
  reg [31:0] iobd_sckcnt;
  reg [31:0] iobd_ssiclkcnt;
  initial begin
    iobd_sckcnt = 0;
    iobd_ssiclkcnt = 0;
  end
  always @(posedge ssi_sck_w) if (iob_dbg) iobd_sckcnt = iobd_sckcnt + 1;
  always @(posedge cmp_top.iop.jbi.u_ssi.u_sif.ctu_jbi_ssiclk_ff) if (iob_dbg) iobd_ssiclkcnt = iobd_ssiclkcnt + 1;
  initial begin
    if (iob_dbg) begin
      #36500000;
      repeat (120) begin
        #500000;
        $display("[iobdbg] t=%0t CHAIN ssi_sm=%b if_sm=%b sckcnt=%0d ssiclkcnt=%0d tout=%b toutcnt=%h ssien=%b porst=%b romstate=%0d bitcnt=%0d cyc_cnt=%h",
                 $time,
                 cmp_top.iop.jbi.u_ssi.u_sif.ssi_sm,
                 cmp_top.iop.jbi.u_ssi.u_ucbif.if_sm,
                 iobd_sckcnt, iobd_ssiclkcnt,
                 cmp_top.iop.jbi.u_ssi.u_sif.sif_ucbif_timeout,
                 cmp_top.iop.jbi.u_ssi.u_sif.timeout_cnt,
                 cmp_top.iop.ctu.ctu_clsp.u_ctu_clsp_clkgn.ssiclk_enable,
                 cmp_top.iop.ctu.io_pwron_rst_l,
                 u_spi_rom.state, u_spi_rom.bitcnt,
                 cmp_top.iop.jbi.u_ssi.u_sif.sck_cyc_cnt);
      end
    end
  end

  // UCB client traffic (oracle pass-1 gate: the outer condition was
  // neutered - print only when valid).
  always @(posedge cmp_top.iop.jbus_gclk) begin
    if (iob_dbg && cmp_top.iop.iob_clsp_vld === 1'b1)
      $display("[iobdbg] t=%0t UCB iob_clsp data=%b stall=%b", $time,
               cmp_top.iop.iob_clsp_data, cmp_top.iop.iob_clsp_stall);
  end

  // SPI serial-ROM pins: frame-level observation of the boot transport.
  // Log ssi activity in bursts: a hex capture of the last 40 mosi bits
  // with the rom model's state, enough to debug framing without a VCD.
  reg [39:0] iobd_mosi_hist;
  reg [39:0] iobd_miso_hist;
  initial begin
    iobd_mosi_hist = 40'b0;
    iobd_miso_hist = 40'b0;
  end
  always @(negedge ssi_sck_w) begin
    if (iob_dbg) begin
      iobd_mosi_hist = {iobd_mosi_hist[38:0], ssi_mosi_w};
      iobd_miso_hist = {iobd_miso_hist[38:0], ssi_miso_w};
      if (u_spi_rom.state == 3'd3)  // S_REQPAR: frame just captured
        $display("[iobdbg] t=%0t SPI frame rw=%b size=%b addr=%h",
                 $time, u_spi_rom.rw, u_spi_rom.size, u_spi_rom.addr);
      if (u_spi_rom.state == 3'd4 && u_spi_rom.bitcnt == 6'b0)
        $display("[iobdbg] t=%0t SPI data tx=%h", $time, u_spi_rom.tx_data);
    end
  end
  // UCB ssi client activity: IFILL acks returning up the chain
  always @(posedge cmp_top.iop.jbus_gclk) begin
    if (iob_dbg &&
        cmp_top.iop.jbi.u_ssi.u_ucbif.ucbif_ucb_ifill_ack_vld === 1'b1)
      $display("[iobdbg] t=%0t UCB ifill_ack data=%h", $time,
               cmp_top.iop.jbi.u_ssi.u_ucbif.ucbif_ucb_data_out);
    if (iob_dbg &&
        cmp_top.iop.jbi.u_ssi.u_ucbif.ucbif_ucb_ifill_nack_vld === 1'b1)
      $display("[iobdbg] t=%0t UCB ifill_NACK", $time);
  end
`endif

  //====================================================================
  // Round 31 pass 2: board-level SPI serial ROM.  In RTL_IOBDG mode the
  // core's boot fetches (PA[39:32]=8'hff == `SPI_CSR) route through the
  // real iobdg/c2i/UCB/jbi_ssi chain and terminate on the ssi pads -
  // measured: IOB PCX pa=fff0000020 at t=36628500 then silence without
  // a slave.  The ROM model speaks the exact jbi_ssi_sif protocol
  // (unit-proven 8/8 bit-exact against the silicon master).  Everything
  // inside this ifdef: the no-iobdg configuration is untouched.
  //====================================================================
`ifdef RTL_IOBDG
  wire ssi_mosi_w, ssi_sck_w, ssi_miso_w;
  spi_rom_model u_spi_rom (
    .sck  (ssi_sck_w),
    .mosi (ssi_mosi_w),
    .miso (ssi_miso_w)
  );
`endif

endmodule
