`timescale 1ns / 1ps
// =============================================================================
// uart_tx.v - UART transmitter, 115200 baud, 8 data bits, no parity, 1 stop bit
//
// When tx_start is pulsed (and tx_busy is 0), the 10 bits
//   start(0) | bit0 ... bit7 | stop(1)
// are sent one after the other, each lasting CLKS_PER_BIT clocks.
// =============================================================================
module uart_tx #(
    parameter CLKS_PER_BIT = 217
)(
    input  wire       clk,
    input  wire       reset,
    input  wire [7:0] tx_byte,         // byte to send
    input  wire       tx_start,        // 1-clock pulse: start sending tx_byte
    output reg        tx_pin,          // serial output to the laptop
    output wire       tx_busy          // 1 while a byte is being sent
);
    reg [9:0]  frame_bits;             // the 10 bits still to send, LSB goes out first
    reg [3:0]  bits_left;              // how many bits are still to send
    reg [7:0]  clk_count;              // counts clocks inside one bit (0..216)

    assign tx_busy = (bits_left != 0);

    always @(posedge clk) begin
        if (reset) begin
            tx_pin    <= 1'b1;         // UART line is high when idle
            bits_left <= 0;
            clk_count <= 0;
        end else if (bits_left == 0) begin
            // idle: wait for a new byte
            tx_pin <= 1'b1;
            if (tx_start) begin
                frame_bits <= {1'b1, tx_byte, 1'b0};   // stop bit, data, start bit
                bits_left  <= 10;
                clk_count  <= 0;
            end
        end else begin
            // sending: put the current bit on the line for CLKS_PER_BIT clocks
            tx_pin <= frame_bits[0];
            if (clk_count == CLKS_PER_BIT - 1) begin
                clk_count  <= 0;
                frame_bits <= {1'b1, frame_bits[9:1]};  // move to the next bit
                bits_left  <= bits_left - 1;
            end else
                clk_count <= clk_count + 1;
        end
    end
endmodule
