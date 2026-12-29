// =====================================================================
// port/fpga/t1_soc_fpga_top.v - round-38 full-SoC FPGA top (Gowin
// Tang Mega 138K bring-up wrapper).
//
// Instantiates the real round-32..37 small SoC (t1_soc_top: `sparc`
// core + reset controller + t1_iob Boot ROM/UART/timer/IRQ + t1_axi_mem)
// with ECC_POLICY=ECC_NONE (low-cost FPGA bring-up; the on-chip memory
// stub has no stored-sideband ECC backend) and attaches a tiny
// synthesizable AXI4 line-RAM stub to the exported channel-0 AXI master
// boundary.  The boot self-test UART uses the internal TX->RX loopback
// until the firmware reports PASS; from then on the SoC RXD input is
// switched to the external board UART RX pin (P15) while TX always drives
// the external TX pin (N16), enabling the polling console/boot monitor.
// Three board buttons (G15/F15/G16, active-low) are exposed as gpio_in
// and mirrored to PMOD0 outputs for board GPIO bring-up.  The board UART
// uses 217 clocks/bit (115207 baud at the 25 MHz core clock, 0.006% from
// 115200).  Channel 1 is unused.
//
// LED map (Tang Mega 138K Pro Dock, active-low):
//   led[0] ~heartbeat[25]   ~1.3 s activity heartbeat at 25 MHz core_clk
//   led[1] ~soc_fatal        lit on IOB/AXI fail-stop
//   led[2] ~dram_read_err    lit on sticky DRAM read error
//   led[3] ~pass_seen        lit after status PASS (status word == 1)
//   led[4] ~fail_seen        lit after any status FAIL word
//   led[5] ~heartbeat[22]    ~6 Hz faster blink
//
// The AXI stub is deliberately small (32 x 64B lines, direct-mapped by
// address[10:6]); it exists to make the boot firmware's single DRAM
// line test executable on hardware and is NOT a full DDR controller.
// =====================================================================

module t1_soc_fpga_top #(
   parameter integer UART_BIT_CLKS = 217
) (
   input  wire        clk,
   input  wire        reset_l,
   input  wire        uart_rxd,
   output wire        uart_txd,
   input  wire [2:0]  gpio_in,
   output wire [2:0]  gpio_out,
   output wire [5:0]  led
);

   // Board 50 MHz input divided by 2 to a 25 MHz core/SoC clock.
   // (The T1 core mapped to the GW5AST-138 fabric closes at 25 MHz with
   // timing-driven placement; see port/FPGA_SOC_BUILD.md.)
   // clk_div_r toggles on the 50 MHz input; core_clk_r resamples it so
   // the BUFG-routed generated clock net (core_clk) has only clock-pin
   // loads and no feedback data load on the global clock network.
   // The divider is intentionally independent of reset_l: the board flow
   // converts async-reset FFs to synchronous reset (--sync-reset), so
   // core_clk must keep running while reset_l is low or the SoC can
   // neither assert nor release synchronous reset reliably (cold/hot
   // reset).  GSR/config gives the flops their 0 power-up state; the
   // simulation initial block provides the same 0 start.
   reg         clk_div_r;
   reg         core_clk_r;
   initial begin
      clk_div_r  = 1'b0;
      core_clk_r = 1'b0;
   end
   (* keep *) wire core_clk;
   assign core_clk = core_clk_r;
   always @(posedge clk) begin
      clk_div_r  <= ~clk_div_r;
      core_clk_r <= clk_div_r;
   end

   wire        uart_txd_i;
   wire        uart_rxd_soc;
   reg         pass_seen, fail_seen;
   wire        status_we;
   wire [63:0] status_word;
   wire [1:0]  status_tid;
   wire        dram_read_err;
   wire        soc_fatal;

   // ---------------- channel 0 AXI4 master -> line-RAM stub ----------
   wire [3:0]   m0_awid;
   wire [39:0]  m0_awaddr;
   wire [7:0]   m0_awlen;
   wire [2:0]   m0_awsize;
   wire [1:0]   m0_awburst;
   wire         m0_awvalid;
   wire         m0_awready;
   wire [127:0] m0_wdata;
   wire [15:0]  m0_wstrb;
   wire [27:0]  m0_wuser;
   wire         m0_wlast;
   wire         m0_wvalid;
   wire         m0_wready;
   wire [3:0]   m0_bid;
   wire [1:0]   m0_bresp;
   wire         m0_bvalid;
   wire         m0_bready;
   wire [3:0]   m0_arid;
   wire [39:0]  m0_araddr;
   wire [7:0]   m0_arlen;
   wire [2:0]   m0_arsize;
   wire [1:0]   m0_arburst;
   wire         m0_arvalid;
   wire         m0_arready;
   wire [3:0]   m0_rid;
   wire [127:0] m0_rdata;
   wire [27:0]  m0_ruser;
   wire [1:0]   m0_rresp;
   wire         m0_rlast;
   wire         m0_rvalid;
   wire         m0_rready;
   wire         m0_wr_fatal;
   wire         m0_wr_retry_event;
   wire         m0_addr_err;
   wire         m0_proto_err;
   wire         m0_wr_err;

   wire [27:0]  dram_scbuf0_ecc_r2;
   wire         dram_sctag0_mecc_err_r2;
   wire         dram_sctag0_secc_err_r2;

   // Boot self-test keeps the SoC UART in internal loopback; after firmware
   // PASS, use the external RX pin for the console.  TX always drives the
   // external board pin.  GPIO inputs are mirrored to PMOD0 outputs.
   assign uart_rxd_soc = pass_seen ? uart_rxd : uart_txd_i;
   assign uart_txd     = uart_txd_i;
   assign gpio_out     = gpio_in;

   t1_soc_top #(.ECC_POLICY(2), .UART_BIT_CLKS(UART_BIT_CLKS)) soc (
      .gclk                (core_clk),
      .reset_l             (reset_l),
      .uart_rxd            (uart_rxd_soc),
      .uart_txd            (uart_txd_i),
      .status_we           (status_we),
      .status_word         (status_word),
      .status_tid          (status_tid),
      .dram_read_err       (dram_read_err),
      .soc_fatal           (soc_fatal),

      .m0_awid             (m0_awid),
      .m0_awaddr           (m0_awaddr),
      .m0_awlen            (m0_awlen),
      .m0_awsize           (m0_awsize),
      .m0_awburst          (m0_awburst),
      .m0_awvalid          (m0_awvalid),
      .m0_awready          (m0_awready),
      .m0_wdata            (m0_wdata),
      .m0_wstrb            (m0_wstrb),
      .m0_wuser            (m0_wuser),
      .m0_wlast            (m0_wlast),
      .m0_wvalid           (m0_wvalid),
      .m0_wready           (m0_wready),
      .m0_bid              (m0_bid),
      .m0_bresp            (m0_bresp),
      .m0_bvalid           (m0_bvalid),
      .m0_bready           (m0_bready),
      .m0_arid             (m0_arid),
      .m0_araddr           (m0_araddr),
      .m0_arlen            (m0_arlen),
      .m0_arsize           (m0_arsize),
      .m0_arburst          (m0_arburst),
      .m0_arvalid          (m0_arvalid),
      .m0_arready          (m0_arready),
      .m0_rid              (m0_rid),
      .m0_rdata            (m0_rdata),
      .m0_ruser            (m0_ruser),
      .m0_rresp            (m0_rresp),
      .m0_rlast            (m0_rlast),
      .m0_rvalid           (m0_rvalid),
      .m0_rready           (m0_rready),
      .m0_wr_fatal         (m0_wr_fatal),
      .m0_wr_retry_event   (m0_wr_retry_event),
      .m0_addr_err         (m0_addr_err),
      .m0_proto_err        (m0_proto_err),
      .m0_wr_err           (m0_wr_err),

      .m1_awready          (1'b0),
      .m1_wready           (1'b0),
      .m1_bid              (4'b0),
      .m1_bresp            (2'b0),
      .m1_bvalid           (1'b0),
      .m1_arready          (1'b0),
      .m1_rid              (4'b0),
      .m1_rdata            (128'b0),
      .m1_ruser            (28'b0),
      .m1_rresp            (2'b0),
      .m1_rlast            (1'b0),
      .m1_rvalid           (1'b0),
      .m1_awid             (),
      .m1_awaddr           (),
      .m1_awlen            (),
      .m1_awsize           (),
      .m1_awburst          (),
      .m1_awvalid          (),
      .m1_wdata            (),
      .m1_wstrb            (),
      .m1_wuser            (),
      .m1_wlast            (),
      .m1_wvalid           (),
      .m1_bready           (),
      .m1_arid             (),
      .m1_araddr           (),
      .m1_arlen            (),
      .m1_arsize           (),
      .m1_arburst          (),
      .m1_arvalid          (),
      .m1_rready           (),
      .m1_wr_fatal         (),
      .m1_wr_retry_event   (),
      .m1_addr_err         (),
      .m1_proto_err        (),
      .m1_wr_err           ()
   );

   t1_soc_axi_ram u_ram (
      .clk        (core_clk),
      .rst_l      (reset_l),
      .awid       (m0_awid),
      .awaddr     (m0_awaddr),
      .awlen      (m0_awlen),
      .awsize     (m0_awsize),
      .awburst    (m0_awburst),
      .awvalid    (m0_awvalid),
      .awready    (m0_awready),
      .wdata      (m0_wdata),
      .wstrb      (m0_wstrb),
      .wuser      (m0_wuser),
      .wlast      (m0_wlast),
      .wvalid     (m0_wvalid),
      .wready     (m0_wready),
      .bid        (m0_bid),
      .bresp      (m0_bresp),
      .bvalid     (m0_bvalid),
      .bready     (m0_bready),
      .arid       (m0_arid),
      .araddr     (m0_araddr),
      .arlen      (m0_arlen),
      .arsize     (m0_arsize),
      .arburst    (m0_arburst),
      .arvalid    (m0_arvalid),
      .arready    (m0_arready),
      .rid        (m0_rid),
      .rdata      (m0_rdata),
      .ruser      (m0_ruser),
      .rresp      (m0_rresp),
      .rlast      (m0_rlast),
      .rvalid     (m0_rvalid),
      .rready     (m0_rready)
   );

   // ---------------- status latches + LEDs ---------------------------
   reg [25:0] heartbeat;
   always @(posedge core_clk or negedge reset_l) begin
      if (!reset_l) begin
         pass_seen  <= 1'b0;
         fail_seen  <= 1'b0;
      end else if (status_we) begin
         if (status_word == 64'h1)
            pass_seen <= 1'b1;
         else
            fail_seen <= 1'b1;
      end
   end
   always @(posedge core_clk or negedge reset_l) begin
      if (!reset_l) heartbeat <= 26'd0;
      else          heartbeat <= heartbeat + 26'd1;
   end

   assign led[0] = ~heartbeat[25];
   assign led[1] = ~soc_fatal;
   assign led[2] = ~dram_read_err;
   assign led[3] = ~pass_seen;
   assign led[4] = ~fail_seen;
   assign led[5] = ~heartbeat[22];

endmodule

// ---------------------------------------------------------------------
// Minimal synthesizable AXI4 slave for the full-SoC FPGA bring-up:
// 32 x 64-byte direct-mapped lines (address bits [10:6]), one read or
// write in flight, 4-beat INCR bursts, OKAY responses.  WUSER/RUSER are
// ignored (wrapper uses ECC_POLICY=ECC_NONE).
// ---------------------------------------------------------------------
module t1_soc_axi_ram (
   input              clk,
   input              rst_l,

   input      [3:0]   awid,
   input      [39:0]  awaddr,
   input      [7:0]   awlen,
   input      [2:0]   awsize,
   input      [1:0]   awburst,
   input              awvalid,
   output reg         awready,
   input      [127:0] wdata,
   input      [15:0]  wstrb,
   input      [27:0]  wuser,
   input              wlast,
   input              wvalid,
   output reg         wready,
   output reg [3:0]   bid,
   output reg [1:0]   bresp,
   output reg         bvalid,
   input              bready,
   input      [3:0]   arid,
   input      [39:0]  araddr,
   input      [7:0]   arlen,
   input      [2:0]   arsize,
   input      [1:0]   arburst,
   input              arvalid,
   output reg         arready,
   output reg [3:0]   rid,
   output [127:0]     rdata,
   output reg [27:0]  ruser,
   output reg [1:0]   rresp,
   output             rlast,
   output reg         rvalid,
   input              rready
);

   localparam integer LINES = 32;
   (* ram_style = "block" *) reg [511:0] mem [0:LINES-1];

   localparam [1:0] W_IDLE = 2'd0, W_DATA = 2'd1, W_RESP = 2'd2;
   localparam [1:0] R_IDLE = 2'd0, R_DATA = 2'd1;

   reg [1:0]   wstate, rstate;
   reg [4:0]   aw_line;
   reg [1:0]   wbeat, rbeat;
   reg [511:0] wshift;
   reg [511:0] rline;
   reg [4:0]   ar_line;
   reg [3:0]   ar_id;

   // Simple dual-port block-RAM read/write ports (one write at the last
   // W beat, one read at AR acceptance).  rline is the synchronous RAM
   // output register; rdata/rlast are selected combinationally from it
   // so the AXI beat timing matches the previous register-based stub.
   wire         mem_we    = (wstate == W_DATA) && wvalid && wready &&
                            (wlast || wbeat == 2'd3);
   wire [511:0] mem_wdata = {wshift[383:0], wdata};
   wire         mem_re    = (rstate == R_IDLE) && arvalid && arready;
   wire [4:0]   mem_raddr = araddr[10:6];

   always @(posedge clk) begin
      if (mem_we)
         mem[aw_line] <= mem_wdata;
      if (mem_re)
         rline <= mem[mem_raddr];
   end

   wire [127:0] rdata_w =
      (rbeat == 2'd0) ? rline[511:384] :
      (rbeat == 2'd1) ? rline[383:256] :
      (rbeat == 2'd2) ? rline[255:128] : rline[127:0];
   assign rdata = rdata_w;
   assign rlast = (rstate == R_DATA) && rvalid && (rbeat == 2'd3);

   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         wstate  <= W_IDLE;
         awready <= 1'b0;
         wready  <= 1'b0;
         bvalid  <= 1'b0;
         bresp   <= 2'b00;
         bid     <= 4'd0;
         aw_line <= 5'd0;
         wbeat   <= 2'd0;
         wshift  <= 512'd0;
      end else begin
         case (wstate)
           W_IDLE: begin
              awready <= 1'b1;
              wready  <= 1'b0;
              bvalid  <= 1'b0;
              if (awvalid && awready) begin
                 awready <= 1'b0;
                 wready  <= 1'b1;
                 aw_line <= awaddr[10:6];
                 wbeat   <= 2'd0;
                 wshift  <= 512'd0;
                 wstate  <= W_DATA;
              end
           end
           W_DATA: begin
              if (wvalid && wready) begin
                 wshift <= {wshift[383:0], wdata};
                 if (wlast || wbeat == 2'd3) begin
                    wready <= 1'b0;
                    bvalid <= 1'b1;
                    bresp  <= 2'b00;
                    bid    <= 4'd0;
                    wstate <= W_RESP;
                 end else begin
                    wbeat <= wbeat + 2'd1;
                 end
              end
           end
           default: begin // W_RESP
              if (bvalid && bready) begin
                 bvalid <= 1'b0;
                 wstate <= W_IDLE;
                 awready <= 1'b1;
              end
           end
         endcase
      end
   end

   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         rstate  <= R_IDLE;
         arready <= 1'b0;
         rvalid  <= 1'b0;
         rid     <= 4'd0;
         ruser   <= 28'd0;
         rresp   <= 2'b00;
         rbeat   <= 2'd0;
         ar_line <= 5'd0;
         ar_id   <= 4'd0;
      end else begin
         case (rstate)
           R_IDLE: begin
              arready <= 1'b1;
              rvalid  <= 1'b0;
              if (arvalid && arready) begin
                 arready <= 1'b0;
                 ar_line <= araddr[10:6];
                 ar_id   <= arid;
                 rbeat   <= 2'd0;
                 rid     <= arid;
                 ruser   <= 28'd0;
                 rresp   <= 2'b00;
                 rvalid  <= 1'b1;
                 rstate  <= R_DATA;
              end
           end
           default: begin // R_DATA
              if (rvalid && rready) begin
                 if (rbeat == 2'd3) begin
                    rvalid  <= 1'b0;
                    arready <= 1'b1;
                    rstate  <= R_IDLE;
                 end else begin
                    rbeat <= rbeat + 2'd1;
                    rvalid <= 1'b1;
                 end
              end
           end
         endcase
      end
   end

endmodule
