`timescale 1ns / 1ps
// =============================================================================
// uart_rx.v - UART receiver, 115200 baud, 8 data bits, no parity, 1 stop bit
//
// A byte on the wire:  idle(1) | start(0) | bit0 ... bit7 | stop(1)
// We wait for the start bit, move to the middle of each bit, and sample it.
// CLKS_PER_BIT = clock / baud rate = 25 MHz / 115200 = 217
// =============================================================================
module uart_rx #(
    parameter CLKS_PER_BIT = 217
)(
    input  wire       clk,
    input  wire       reset,
    input  wire       rx_pin,          // serial input from the laptop
    output reg  [7:0] rx_byte,         // the byte just received
    output reg        rx_byte_valid    // 1 for one clock when rx_byte is new
);
    localparam IDLE      = 2'd0,
               START_BIT = 2'd1,
               DATA_BITS = 2'd2,
               STOP_BIT  = 2'd3;

    reg [1:0]  state;
    reg [7:0]  clk_count;              // counts clocks inside one bit (0..216)
    reg [2:0]  bit_index;              // which data bit (0..7)
    reg [7:0]  shift_reg;              // data bits collected so far

    // rx_pin comes from outside the FPGA: pass it through two flip-flops first
    reg rx_meta, rx_sync;
    always @(posedge clk) begin
        rx_meta <= rx_pin;
        rx_sync <= rx_meta;
    end

    always @(posedge clk) begin
        rx_byte_valid <= 1'b0;                      // default: no new byte

        if (reset) begin
            state     <= IDLE;
            clk_count <= 0;
            bit_index <= 0;
        end else begin
            case (state)
            // wait for the line to go low (start bit)
            IDLE: begin
                if (rx_sync == 1'b0) begin
                    clk_count <= 0;
                    state     <= START_BIT;
                end
            end

            // go to the middle of the start bit and check it is still low
            START_BIT: begin
                if (clk_count == CLKS_PER_BIT/2 - 1) begin
                    clk_count <= 0;
                    bit_index <= 0;
                    state     <= (rx_sync == 1'b0) ? DATA_BITS : IDLE;
                end else
                    clk_count <= clk_count + 1;
            end

            // sample each data bit in its middle (LSB arrives first)
            DATA_BITS: begin
                if (clk_count == CLKS_PER_BIT - 1) begin
                    clk_count <= 0;
                    shift_reg <= {rx_sync, shift_reg[7:1]};
                    bit_index <= bit_index + 1;
                    if (bit_index == 7)
                        state <= STOP_BIT;
                end else
                    clk_count <= clk_count + 1;
            end

            // wait for the stop bit, then the byte is ready
            STOP_BIT: begin
                if (clk_count == CLKS_PER_BIT - 1) begin
                    clk_count     <= 0;
                    rx_byte       <= shift_reg;
                    rx_byte_valid <= 1'b1;
                    state         <= IDLE;
                end else
                    clk_count <= clk_count + 1;
            end
            endcase
        end
    end
endmodule
