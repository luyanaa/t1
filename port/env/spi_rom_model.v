// spi_rom_model.v - board-level SPI serial-ROM slave for the T1 boot path.
//
// Round 31 (IOB/UCB/clock-spine/boot-path force elimination).  In the real
// system the core's reset fetch (PA[39:32]=8'hff == `SPI_CSR, iop.h:73)
// routes PCX dest-4 -> iobdg c2i -> UCB IFILL_REQ -> jbi_ssi_ucbif ->
// jbi_ssi_sif, which bit-bangs a custom serial protocol on the ssi_mosi /
// ssi_sck / ssi_miso pads.  Nothing outside the chip terminates that link
// in simulation: without this model the first reset fetch hangs forever
// (measured: IOB PCX pa=fff0000020 at t=36628500 then silence).
//
// The protocol is NOT standard SPI flash; it is reverse-engineered from
// design/sys/iop/jbi/jbi_ssi/rtl/jbi_ssi_sif.v:
//
//   Request frame (mosi, MSB first, 32 bit periods + 1 parity period):
//     bit31      start bit (always 1 - first '1' after idle-zero)
//     bit30      rw   (1=read, 0=write)
//     bits29:28  size (00=1B 01=2B 10=4B 11=8B)
//     bits27:0   byte address (the low 28 bits of the PA)
//     then       parity bit (even parity over the 32 frame bits)
//
//   Slave response (miso):
//     ACK        one sck period high
//     DATA       size*8 bits, MSB first, big-endian byte order
//     PARITY     one bit chosen so XOR(ack, data, parity) == 0
//                (master accumulates miso XOR from first ACK detection
//                and requires the running parity to be zero at the end
//                of ACK_PAR - jbi_ssi_sif.v:534)
//
//   Timing: the master updates mosi shortly after the sck posedge and
//   samples miso once per sck period aligned to the posedge, so this
//   slave samples mosi and updates miso on the sck NEGEDGE - half a
//   period of setup in both directions.
//
// Content: a 4MB image shadowing the RED page exactly like boot_mem_red
// (indexed pa[21:3], high offsets wrap).  The bench preloads it through
// the write_word task from image_preload_write so the injection path and
// the real SPI path serve bit-identical bytes.
//
// Bench component - NOT part of the synthesizable export boundary.

`timescale 1ps/1ps

module spi_rom_model (
  sck, mosi, miso
);
  input  sck;
  input  mosi;
  output miso;

  localparam integer ROM_WORDS = 1 << 19;   // pa[21:3], 4 MB RED page
  reg [63:0] mem [0:ROM_WORDS-1];

  // ------------------------------------------------------------------
  // Slave protocol engine.  Everything keys off the sck negedge.
  // ------------------------------------------------------------------
  localparam S_IDLE   = 3'd0,
             S_REQ    = 3'd1,   // capturing the 32 request bits
             S_WDATA  = 3'd2,   // write frames: swallowing write data
             S_REQPAR = 3'd3,   // capturing the request parity bit
             S_ACK    = 3'd4,   // ack period (miso high)
             S_DATA   = 3'd5,   // shifting out read data
             S_ACKPAR = 3'd6;   // trailing parity bit

  reg [2:0]  state;
  reg [5:0]  bitcnt;      // bits captured/emitted within the current phase
  reg [31:0] req_shift;   // MSB-first capture: bit31 first
  reg        rw;
  reg [1:0]  size;
  reg [27:0] addr;
  reg [63:0] tx_data;     // read data being shifted out (MSB-first)
  reg [7:0]  tx_bits;     // number of data bits for this transfer
  reg        miso_r;

  assign miso = miso_r;

  // byte extraction, big-endian within the doubleword (lane 0 = [63:56])
  function [63:0] rom_extract;
    input [27:0] a;
    input [1:0]  sz;
    reg   [63:0] w;
    integer      i;
    reg   [63:0] r;
    begin
      w = mem[a[21:3]];
      r = 64'b0;
      case (sz)
        2'b00: r[63:56] = w[63 - 8*a[2:0] -: 8];                    // 1B
        2'b01: r[63:48] = w[63 - 8*{a[2:1],1'b0} -: 16];            // 2B
        2'b10: r[63:32] = a[2] ? w[31:0] : w[63:32];                // 4B
        default: r = w;                                             // 8B
      endcase
      rom_extract = r;
    end
  endfunction

  // preload interface - the bench writes whole image words
  task write_word;
    input [39:0] pa;
    input [63:0] val;
    begin
      mem[pa[21:3]] = val;
    end
  endtask

  // Content ownership is single-owner in the bench: boot_image_init calls
  // clear_all() and then preloads through write_word() from the SAME
  // initial block that zero-fills boot_mem_low/red, so there is no
  // undefined cross-initial ordering (oracle pass-1 gate finding).
  task clear_all;
    integer pi;
    begin
      for (pi = 0; pi < ROM_WORDS; pi = pi + 1)
        mem[pi] = 64'b0;
    end
  endtask

  initial begin
    state   = S_IDLE;
    bitcnt  = 6'b0;
    miso_r  = 1'b0;
    rw      = 1'b0;
    size    = 2'b0;
    addr    = 28'b0;
    tx_data = 64'b0;
    tx_bits = 8'b0;
  end

  // XOR of the low n bits of tx_data's transmitted field.  Data is
  // transmitted MSB-first from tx_data[63], so the transmitted bits are
  // tx_data[63 -: tx_bits].
  function data_xor;
    input [63:0] d;
    input [7:0]  n;
    integer      k;
    reg          x;
    begin
      x = 1'b0;
      for (k = 0; k < 64; k = k + 1)
        if (k < n) x = x ^ d[63-k];
      data_xor = x;
    end
  endfunction

  always @(negedge sck) begin
    case (state)
      // --------------------------------------------------------------
      S_IDLE: begin
        miso_r <= 1'b0;
        if (mosi === 1'b1) begin
          // start bit
          req_shift <= 32'h8000_0000;
          bitcnt    <= 6'd1;
          state     <= S_REQ;
        end
      end
      // --------------------------------------------------------------
      S_REQ: begin
        req_shift <= req_shift | ({31'b0, mosi} << (6'd31 - bitcnt));
        if (bitcnt == 6'd31) begin
          // final request bit (addr bit 0) captured this negedge.
          // req_shift[k] holds frame bit k (frame bit k == addr bit k
          // for k <= 27); frame bit 0 is on the wire now, so the full
          // address is frame bits 27..1 followed by the live bit.
          rw   <= req_shift[30];
          size <= req_shift[29:28];
          addr <= {req_shift[27:1], mosi};
          case (req_shift[29:28])
            2'b00: tx_bits <= 8'd8;
            2'b01: tx_bits <= 8'd16;
            2'b10: tx_bits <= 8'd32;
            default: tx_bits <= 8'd64;
          endcase
          if (req_shift[30]) begin
            state  <= S_REQPAR;
            bitcnt <= 6'b0;
          end else begin
            state  <= S_WDATA;  // swallow size*8 write bits first
            bitcnt <= 6'd0;     // first wdata bit arrives NEXT period
          end
        end else
          bitcnt <= bitcnt + 6'd1;
      end
      // --------------------------------------------------------------
      S_WDATA: begin
        // write-data phase: the master clocked out size*8 wdata bits
        // right after the request frame, before the request parity.
        // The ROM model is read-only (flash writes are out of scope);
        // the bits are counted so framing stays in sync.
        if (bitcnt == tx_bits - 1) begin
          bitcnt <= 6'b0;
          state  <= S_REQPAR;
        end else
          bitcnt <= bitcnt + 6'd1;
      end
      // --------------------------------------------------------------
      S_REQPAR: begin
        // request parity bit is on the wire now; we do not check it -
        // the bench ROM is trusted, and a corrupt frame would show up
        // as a wrong address, which the boot evidence would expose.
        // Prepare the response.
        tx_data <= rom_extract(addr, size);
        miso_r <= 1'b1;         // ACK period begins next sck period
        bitcnt <= 6'b0;
        state  <= S_ACK;
      end
      // --------------------------------------------------------------
      S_ACK: begin
        // the ACK period is ending
        if (rw) begin
          // read: drive the first data bit
          miso_r <= tx_data[63];
          bitcnt <= 6'd1;
          state <= S_DATA;
        end else begin
          // write: no data phase exists (master goes straight to
          // ACK_PAR); the trailing parity bit must make XOR(ack,par)=0
          // and the ack bit is 1, so the parity bit is 1.
          miso_r <= 1'b1;
          state  <= S_ACKPAR;
        end
      end
      // --------------------------------------------------------------
      S_DATA: begin
        if (bitcnt == tx_bits) begin
          // last data bit was on the wire this period; parity next
          miso_r <= 1'b1 ^ data_xor(tx_data, tx_bits);
          state  <= S_ACKPAR;
        end else begin
          miso_r <= tx_data[63 - bitcnt];
          bitcnt <= bitcnt + 6'd1;
        end
      end
      // --------------------------------------------------------------
      S_ACKPAR: begin
        miso_r <= 1'b0;
        state  <= S_IDLE;
        bitcnt <= 6'b0;
      end
      default: state <= S_IDLE;
    endcase
  end

endmodule
