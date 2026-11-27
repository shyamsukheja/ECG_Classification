`timescale 1ns / 1ps
// =============================================================================
// fsm_mo.v - FSM for Max Out (paper Sec. IV.D)
//
// Reads the 5 output scores (activation memory 5A) one per cycle and keeps
// the largest. Its position is the class: 0=N 1=S 2=V 3=F 4=Q.
// On a tie the first one wins (same as numpy argmax).  Takes 5 cycles.
// =============================================================================
module fsm_mo (
    input  wire        clk,
    input  wire        reset,
    input  wire        start,
    output wire [2:0]  score_index,      // which score to read from 5A
    input  wire [15:0] score,            // 5A[score_index]
    output reg         done,
    output reg  [2:0]  class_label
);
    reg        running;
    reg [2:0]  index;
    reg [15:0] best_score;

    assign score_index = index;

    always @(posedge clk) begin
        if (reset) begin
            running     <= 1'b0;
            index       <= 0;
            best_score  <= 0;
            class_label <= 0;
            done        <= 1'b0;
        end else begin
            done <= 1'b0;

            if (!running) begin
                if (start) begin
                    running <= 1'b1;
                    index   <= 0;
                end
            end else begin
                // first score, or a strictly larger one -> new best
                if (index == 0 || score > best_score) begin
                    best_score  <= score;
                    class_label <= index;
                end

                if (index == 4) begin
                    running <= 1'b0;
                    done    <= 1'b1;
                end
                index <= index + 1;
            end
        end
    end
endmodule
