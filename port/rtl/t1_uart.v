// =====================================================================
// port/rtl/t1_uart.v - minimal synthesizable UART for the round-32 SoC.
//
// MMIO register discipline (see port/rtl/t1_iob.v for address decode):
//   word index 0 (offset 0x00) TXDATA  W: a write whose low byte lane is
//                                       strobed (wr_be[7]) starts a
//                                       transmit frame with wr_data[7:0].
//   word index 1 (offset 0x08) TXSTAT  R: {63'b0, 1'b0, tx_busy}
//   word index 2 (offset 0x10) RXDATA  R: {55'b0, 1'b0, rx_valid,
//                                       rx_byte[7:0]}; a read strobe
//                                       (rd_clr) clears rx_valid.
//   word index 3 (offset 0x18) RXSTAT  R: {63'b0, rx_valid}
//
// `wr_data` / `wr_be` use the big-endian byte-lane convention of the
// core's PCX store data: byte lane i occupies bits [63-8*i -: 8].
// Lane 7 is therefore the least-significant (value[7:0]) byte.
//
// Serial format: 1 start bit, 8 data bits LSB-first, 1 stop bit, idle
// high.  BIT_CLKS is a parameter (default 8 gclk cycles) so the
// loopback boot test stays short in simulation while remaining ordinary
// counter-divided logic that maps to real hardware.
//
// Round 37 UART CDC: rxd is an asynchronous single-bit input and is
// brought into clk through a 2-flop synchronizer (reset idle-high).
// The receiver FSM consumes only rxd_sync; RX_START_WAIT compensates
// the 2-cycle synchronizer latency so mid-bit sampling stays centered.
// The start bit is re-checked at its center before a frame is accepted.
// `irq` is the level RX-data-available source (rx_valid), cleared by an
// RXDATA read in t1_iob.
// =====================================================================

module t1_uart (
   input          clk,
   input          rst_l,

   input          wr_en,
   input  [1:0]   wr_addr,
   input  [63:0]  wr_data,
   input  [7:0]   wr_be,
   input          rd_clr,

   output [63:0]  txstat,
   output [63:0]  rxdata,
   output [63:0]  rxstat,

   input          rxd,
   output         txd,
   output         irq            // level: RX byte available
);

   parameter integer BIT_CLKS = 8;
   localparam integer SYNC_STAGES = 2;
   localparam integer RX_START_WAIT =
      (BIT_CLKS/2 > SYNC_STAGES + 1) ? (BIT_CLKS/2 - 1 - SYNC_STAGES) : 0;

   // ----------------------------------------------------------------
   // rxd 2-flop asynchronous input synchronizer (idle high)
   // ----------------------------------------------------------------
   reg rxd_meta, rxd_sync;
   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         rxd_meta <= 1'b1;
         rxd_sync <= 1'b1;
      end else begin
         rxd_meta <= rxd;
         rxd_sync <= rxd_meta;
      end
   end

   // ----------------------------------------------------------------
   // transmitter
   // ----------------------------------------------------------------
   localparam TX_IDLE  = 2'd0;
   localparam TX_START = 2'd1;
   localparam TX_DATA  = 2'd2;
   localparam TX_STOP  = 2'd3;

   reg [1:0]  tx_state;
   reg [7:0]  tx_byte;
   reg [2:0]  tx_bitcnt;
   reg [7:0]  tx_cnt;
   reg        txd_r;
   reg        tx_busy;

   wire tx_start = wr_en && (wr_addr == 2'd0) && wr_be[7];

   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         tx_state  <= TX_IDLE;
         tx_byte   <= 8'd0;
         tx_bitcnt <= 3'd0;
         tx_cnt    <= 8'd0;
         txd_r     <= 1'b1;
         tx_busy   <= 1'b0;
      end else if (tx_start) begin
         tx_byte   <= wr_data[7:0];
         tx_state  <= TX_START;
         tx_bitcnt <= 3'd0;
         tx_cnt    <= BIT_CLKS - 1;
         txd_r     <= 1'b0;          // start bit
         tx_busy   <= 1'b1;
      end else begin
         case (tx_state)
            TX_IDLE: begin
               txd_r   <= 1'b1;
               tx_busy <= 1'b0;
            end
            TX_START: begin
               if (tx_cnt == 8'd0) begin
                  tx_state  <= TX_DATA;
                  tx_bitcnt <= 3'd0;
                  txd_r     <= tx_byte[0];
                  tx_cnt    <= BIT_CLKS - 1;
               end else begin
                  tx_cnt <= tx_cnt - 8'd1;
               end
            end
            TX_DATA: begin
               if (tx_cnt == 8'd0) begin
                  if (tx_bitcnt == 3'd7) begin
                     tx_state <= TX_STOP;
                     txd_r    <= 1'b1;       // stop bit
                     tx_cnt   <= BIT_CLKS - 1;
                  end else begin
                     tx_bitcnt <= tx_bitcnt + 3'd1;
                     txd_r     <= tx_byte[tx_bitcnt + 3'd1];
                     tx_cnt    <= BIT_CLKS - 1;
                  end
               end else begin
                  tx_cnt <= tx_cnt - 8'd1;
               end
            end
            default: begin // TX_STOP
               if (tx_cnt == 8'd0) begin
                  tx_state <= TX_IDLE;
                  txd_r    <= 1'b1;
                  tx_busy  <= 1'b0;
               end else begin
                  tx_cnt <= tx_cnt - 8'd1;
               end
            end
         endcase
      end
   end

   assign txd = txd_r;

   // ----------------------------------------------------------------
   // receiver (sampled through the same clock: loopback in the SoC
   // bench, or a real pin in a larger system with a synchronizer).
   // ----------------------------------------------------------------
   localparam RX_IDLE  = 2'd0;
   localparam RX_START = 2'd1;
   localparam RX_DATA  = 2'd2;
   localparam RX_STOP  = 2'd3;

   reg [1:0]  rx_state;
   reg [7:0]  rx_shift;
   reg [2:0]  rx_bitcnt;
   reg [7:0]  rx_cnt;
   reg [7:0]  rx_byte_r;
   reg        rx_valid;

   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         rx_state  <= RX_IDLE;
         rx_shift  <= 8'd0;
         rx_bitcnt <= 3'd0;
         rx_cnt    <= 8'd0;
         rx_byte_r <= 8'd0;
         rx_valid  <= 1'b0;
      end else begin
         // Default: a read of RXDATA clears the pending byte.  Set
         // below if a new byte completes on this same edge.
         if (rd_clr)
            rx_valid <= 1'b0;

         case (rx_state)
            RX_IDLE: begin
               if (rxd_sync == 1'b0) begin
                  rx_state <= RX_START;
                  rx_cnt   <= RX_START_WAIT;
               end
            end
            RX_START: begin
               if (rx_cnt == 8'd0) begin
                  if (rxd_sync == 1'b0) begin
                     rx_state  <= RX_DATA;
                     rx_bitcnt <= 3'd0;
                     rx_cnt    <= BIT_CLKS - 1;
                  end else begin
                     rx_state <= RX_IDLE;   // glitch, not a start bit
                  end
               end else begin
                  rx_cnt <= rx_cnt - 8'd1;
               end
            end
            RX_DATA: begin
               if (rx_cnt == 8'd0) begin
                  rx_shift[rx_bitcnt] <= rxd_sync;
                  if (rx_bitcnt == 3'd7) begin
                     rx_state <= RX_STOP;
                     rx_cnt   <= BIT_CLKS - 1;
                  end else begin
                     rx_bitcnt <= rx_bitcnt + 3'd1;
                     rx_cnt    <= BIT_CLKS - 1;
                  end
               end else begin
                  rx_cnt <= rx_cnt - 8'd1;
               end
            end
            default: begin // RX_STOP
               if (rx_cnt == 8'd0) begin
                  rx_state <= RX_IDLE;
                  if (rxd_sync == 1'b1) begin
                     rx_byte_r <= rx_shift;
                     rx_valid  <= 1'b1;
                  end
               end else begin
                  rx_cnt <= rx_cnt - 8'd1;
               end
            end
         endcase
      end
   end

   assign txstat = {63'b0, tx_busy};
   assign rxdata = {55'b0, rx_valid, rx_byte_r};
   assign rxstat = {63'b0, rx_valid};
   assign irq    = rx_valid;

endmodule
