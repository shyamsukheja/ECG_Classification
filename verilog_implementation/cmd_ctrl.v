`timescale 1ns / 1ps
// =============================================================================
// cmd_ctrl.v - understands the laptop's commands (replaces the paper's SPI)
//
// Commands (first byte = command letter):
//   'W' + 7434 bytes + 1 checksum byte
//        = 3717 weights, high byte first; checksum = sum of the 7434 bytes (mod 256)
//        reply: 'K' if the checksum is right, 'E' if not
//   'X' + 12 bytes
//        = one 96-bit frame (first byte holds frame bits 0..7, bit 0 in its MSB)
//        reply: 1 byte = class (0=N 1=S 2=V 3=F 4=Q)
// =============================================================================
module cmd_ctrl (
    input  wire        clk,
    input  wire        reset,
    // UART
    input  wire [7:0]  rx_byte,
    input  wire        rx_byte_valid,
    output reg  [7:0]  tx_byte,
    output reg         tx_start,
    input  wire        tx_busy,
    // weight RAM write port
    output reg         ram_write_en,
    output reg  [11:0] ram_write_addr,
    output reg  [15:0] ram_write_data,
    // classifier core
    output reg  [95:0] input_frame,
    output reg         core_start,
    input  wire        core_done,
    input  wire [2:0]  class_label,
    // to the display
    output reg         weights_loaded,
    output reg         beat_done           // 1-clock pulse after each classified beat
);
    localparam NUM_WEIGHT_BYTES = 2 * 3717;    // 7434

    localparam WAIT_CMD     = 3'd0,         // waiting for 'W' or 'X'
               LOAD_WEIGHTS = 3'd1,         // receiving the weight bytes
               CHECK_SUM    = 3'd2,         // receiving the checksum byte
               LOAD_FRAME   = 3'd3,         // receiving the 12 frame bytes
               RUN_CORE     = 3'd4,         // waiting for the classifier
               SEND_REPLY   = 3'd5;         // sending the 1-byte reply

    reg [2:0]  state;
    reg [12:0] byte_count;                  // bytes received in this command
    reg [7:0]  weight_high_byte;            // first byte of a 16-bit weight
    reg [7:0]  checksum;                    // running sum of the weight bytes

    always @(posedge clk) begin
        // these are 1-clock pulses
        ram_write_en <= 1'b0;
        core_start   <= 1'b0;
        tx_start     <= 1'b0;
        beat_done    <= 1'b0;

        if (reset) begin
            state          <= WAIT_CMD;
            weights_loaded <= 1'b0;
        end else begin
            case (state)
            // -----------------------------------------------------------------
            WAIT_CMD: begin
                byte_count <= 0;
                checksum   <= 0;
                if (rx_byte_valid && rx_byte == "W") begin
                    weights_loaded <= 1'b0;
                    state          <= LOAD_WEIGHTS;
                end else if (rx_byte_valid && rx_byte == "X")
                    state <= LOAD_FRAME;
            end

            // -----------------------------------------------------------------
            // even byte = high byte of a weight, odd byte = low byte -> write it
            LOAD_WEIGHTS: begin
                if (rx_byte_valid) begin
                    checksum <= checksum + rx_byte;
                    if (byte_count[0] == 1'b0)
                        weight_high_byte <= rx_byte;
                    else begin
                        ram_write_en   <= 1'b1;
                        ram_write_addr <= byte_count[12:1];          // weight number = byte_count / 2
                        ram_write_data <= {weight_high_byte, rx_byte};
                    end
                    byte_count <= byte_count + 1;
                    if (byte_count == NUM_WEIGHT_BYTES - 1)
                        state <= CHECK_SUM;
                end
            end

            // -----------------------------------------------------------------
            CHECK_SUM: begin
                if (rx_byte_valid) begin
                    if (rx_byte == checksum) begin
                        weights_loaded <= 1'b1;
                        tx_byte        <= "K";
                    end else
                        tx_byte        <= "E";
                    state <= SEND_REPLY;
                end
            end

            // -----------------------------------------------------------------
            // shift the 12 bytes in; the first byte ends up in bits [95:88]
            LOAD_FRAME: begin
                if (rx_byte_valid) begin
                    input_frame <= {input_frame[87:0], rx_byte};
                    byte_count  <= byte_count + 1;
                    if (byte_count == 11) begin
                        core_start <= 1'b1;
                        state      <= RUN_CORE;
                    end
                end
            end

            // -----------------------------------------------------------------
            RUN_CORE: begin
                if (core_done) begin
                    tx_byte   <= {5'd0, class_label};
                    beat_done <= 1'b1;
                    state     <= SEND_REPLY;
                end
            end

            // -----------------------------------------------------------------
            SEND_REPLY: begin
                if (!tx_busy) begin
                    tx_start <= 1'b1;
                    state    <= WAIT_CMD;
                end
            end

            default: state <= WAIT_CMD;
            endcase
        end
    end
endmodule
