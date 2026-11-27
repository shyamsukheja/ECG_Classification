`timescale 1ns / 1ps
// =============================================================================
// top.v - Basys 3 top level of the ECG arrhythmia classifier
//
//   Laptop --UART--> uart_rx --> cmd_ctrl --> weight_ram   (weights)
//                                         --> ann_core     (96-bit frame -> class)
//   Laptop <--UART-- uart_tx <-- cmd_ctrl <-- ann_core     (class)
//                                seg_display <-- beat number + class letter
//
// Clock: the 100 MHz board clock is divided by 4 with a counter -> 25 MHz.
// Port names match basys3.xdc.
// =============================================================================
module top (
    input  wire       clk,         // 100 MHz board clock
    input  wire       btnC,        // centre button = reset
    input  wire       RsRx,        // UART from laptop
    output wire       RsTx,        // UART to laptop
    output wire [6:0] seg,         // 7-segment segments (active low)
    output wire       dp,          // 7-segment decimal point (kept off)
    output wire [3:0] an           // 7-segment digit enables (active low)
);
    // -------------------------------------------------------------------------
    // 1. Clock divider: 100 MHz / 4 = 25 MHz
    //    clk_div counts 0,1,2,3,0,... so its bit 1 is a 25 MHz square wave.
    // -------------------------------------------------------------------------
    reg [1:0] clk_div = 2'd0;
    always @(posedge clk)
        clk_div <= clk_div + 1;

    wire clk_25mhz = clk_div[1];

    // -------------------------------------------------------------------------
    // 2. Reset from the button, passed through 2 flip-flops (synchronised)
    // -------------------------------------------------------------------------
    reg btn_meta, reset;
    always @(posedge clk_25mhz) begin
        btn_meta <= btnC;
        reset    <= btn_meta;
    end

    // -------------------------------------------------------------------------
    // 3. UART receiver and transmitter (115200 baud)
    // -------------------------------------------------------------------------
    wire [7:0] rx_byte;
    wire       rx_byte_valid;
    wire [7:0] tx_byte;
    wire       tx_start;
    wire       tx_busy;

    uart_rx u_uart_rx (
        .clk(clk_25mhz), .reset(reset), .rx_pin(RsRx),
        .rx_byte(rx_byte), .rx_byte_valid(rx_byte_valid)
    );

    uart_tx u_uart_tx (
        .clk(clk_25mhz), .reset(reset), .tx_byte(tx_byte), .tx_start(tx_start),
        .tx_pin(RsTx), .tx_busy(tx_busy)
    );

    // -------------------------------------------------------------------------
    // 4. Weight memory (written by cmd_ctrl, read by the core)
    // -------------------------------------------------------------------------
    wire        ram_write_en;
    wire [11:0] ram_write_addr;
    wire [15:0] ram_write_data;
    wire [11:0] ram_read_addr;
    wire [15:0] ram_read_data;

    weight_ram u_weight_ram (
        .clk(clk_25mhz),
        .write_en(ram_write_en), .write_addr(ram_write_addr), .write_data(ram_write_data),
        .read_addr(ram_read_addr), .read_data(ram_read_data)
    );

    // -------------------------------------------------------------------------
    // 5. Classifier core
    // -------------------------------------------------------------------------
    wire [95:0] input_frame;
    wire        core_start, core_done;
    wire [2:0]  class_label;

    ann_core u_core (
        .clk(clk_25mhz), .reset(reset),
        .start(core_start), .input_frame(input_frame),
        .weight_addr(ram_read_addr), .weight_data(ram_read_data),
        .done(core_done), .class_label(class_label)
    );

    // -------------------------------------------------------------------------
    // 6. Command controller: understands the laptop's commands
    // -------------------------------------------------------------------------
    wire weights_loaded;
    wire beat_done;

    cmd_ctrl u_cmd_ctrl (
        .clk(clk_25mhz), .reset(reset),
        .rx_byte(rx_byte), .rx_byte_valid(rx_byte_valid),
        .tx_byte(tx_byte), .tx_start(tx_start), .tx_busy(tx_busy),
        .ram_write_en(ram_write_en), .ram_write_addr(ram_write_addr), .ram_write_data(ram_write_data),
        .input_frame(input_frame), .core_start(core_start),
        .core_done(core_done), .class_label(class_label),
        .weights_loaded(weights_loaded), .beat_done(beat_done)
    );

    // -------------------------------------------------------------------------
    // 7. 7-segment display: beat number + class letter
    // -------------------------------------------------------------------------
    seg_display u_display (
        .clk(clk_25mhz), .reset(reset),
        .weights_loaded(weights_loaded), .beat_done(beat_done), .class_label(class_label),
        .seg(seg), .an(an)
    );

    assign dp = 1'b1;   // decimal point off (active low)
endmodule
