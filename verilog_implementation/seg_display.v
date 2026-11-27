`timescale 1ns / 1ps
// =============================================================================
// seg_display.v - Basys 3 4-digit 7-segment display
//
//   before weights are loaded :  - - - -
//   after                     :  [beat number 000-999][class letter]
//                                e.g. 042u = beat 42, class V
//   letters: n = N, S = S, u = V, F = F, q = Q
//
// The 4 digits share the segment wires, so one digit is lit at a time and the
// digits are switched fast (about 380 times per second) - the eye sees all four.
// =============================================================================
module seg_display (
    input  wire       clk,
    input  wire       reset,
    input  wire       weights_loaded,
    input  wire       beat_done,         // 1-clock pulse per classified beat
    input  wire [2:0] class_label,
    output reg  [6:0] seg,               // segments a..g, active low (0 = on)
    output reg  [3:0] an                 // digit enables, active low, an[0] = rightmost
);
    // -------------------------------------------------------------------------
    // Beat number as three decimal digits, and the class of the last beat
    // -------------------------------------------------------------------------
    reg [3:0] ones, tens, hundreds;
    reg [2:0] last_class;
    reg       any_beat;                  // 1 after the first beat

    always @(posedge clk) begin
        if (reset || !weights_loaded) begin
            ones     <= 0;
            tens     <= 0;
            hundreds <= 0;
            any_beat <= 1'b0;
        end else if (beat_done) begin
            any_beat   <= 1'b1;
            last_class <= class_label;
            if (ones != 9)
                ones <= ones + 1;
            else begin
                ones <= 0;
                if (tens != 9)
                    tens <= tens + 1;
                else begin
                    tens     <= 0;
                    hundreds <= (hundreds == 9) ? 4'd0 : hundreds + 1;
                end
            end
        end
    end

    // -------------------------------------------------------------------------
    // Segment patterns (1 = segment on), bit order {g, f, e, d, c, b, a}
    // -------------------------------------------------------------------------
    localparam DASH = 7'b1000000;

    function [6:0] digit_pattern;
        input [3:0] digit;
        case (digit)
            4'd0: digit_pattern = 7'b0111111;
            4'd1: digit_pattern = 7'b0000110;
            4'd2: digit_pattern = 7'b1011011;
            4'd3: digit_pattern = 7'b1001111;
            4'd4: digit_pattern = 7'b1100110;
            4'd5: digit_pattern = 7'b1101101;
            4'd6: digit_pattern = 7'b1111101;
            4'd7: digit_pattern = 7'b0000111;
            4'd8: digit_pattern = 7'b1111111;
            4'd9: digit_pattern = 7'b1101111;
            default: digit_pattern = DASH;
        endcase
    endfunction

    function [6:0] letter_pattern;
        input [2:0] class_id;
        case (class_id)
            3'd0: letter_pattern = 7'b1010100;   // n  (N)
            3'd1: letter_pattern = 7'b1101101;   // S
            3'd2: letter_pattern = 7'b0011100;   // u  (V)
            3'd3: letter_pattern = 7'b1110001;   // F
            3'd4: letter_pattern = 7'b1100111;   // q  (Q)
            default: letter_pattern = DASH;
        endcase
    endfunction

    // -------------------------------------------------------------------------
    // Digit multiplexing: the top 2 bits of a free-running counter pick the digit
    // -------------------------------------------------------------------------
    reg [17:0] refresh_counter = 0;
    always @(posedge clk)
        refresh_counter <= refresh_counter + 1;

    wire [1:0] digit = refresh_counter[17:16];

    always @(*) begin
        an        = 4'b1111;             // all digits off ...
        an[digit] = 1'b0;                // ... except the selected one

        if (!weights_loaded)
            seg = ~DASH;
        else case (digit)
            2'd0:    seg = any_beat ? ~letter_pattern(last_class) : ~DASH;  // rightmost
            2'd1:    seg = ~digit_pattern(ones);
            2'd2:    seg = ~digit_pattern(tens);
            default: seg = ~digit_pattern(hundreds);                         // leftmost
        endcase
    end
endmodule
