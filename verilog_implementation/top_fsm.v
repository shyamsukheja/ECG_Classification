`timescale 1ns / 1ps
// =============================================================================
// top_fsm.v - Top FSM of the classifier (paper Fig. 8)
//
// Runs one classification step by step:
//   IDLE -> LAYER1 (fsm_ca) -> LAYER2 (fsm_nn) -> LAYER3 (fsm_nn) -> MAX_OUT (fsm_mo) -> IDLE
// Each sub-FSM is started with a start pulse and answers with a done pulse.
// =============================================================================
module top_fsm (
    input  wire clk,
    input  wire reset,
    input  wire start,           // from cmd_ctrl: a new frame is ready
    output reg  done,            // 1-clock pulse: the class is ready
    // handshakes with the three sub-FSMs
    output reg  ca_start,
    input  wire ca_done,
    output reg  nn_start,
    output reg  nn_is_layer3,    // 0: fsm_nn computes layer 2, 1: layer 3
    input  wire nn_done,
    output reg  mo_start,
    input  wire mo_done
);
    localparam IDLE    = 3'd0,
               LAYER1  = 3'd1,
               LAYER2  = 3'd2,
               LAYER3  = 3'd3,
               MAX_OUT = 3'd4;

    reg [2:0] state;

    always @(posedge clk) begin
        // start and done signals are 1-clock pulses
        ca_start <= 1'b0;
        nn_start <= 1'b0;
        mo_start <= 1'b0;
        done     <= 1'b0;

        if (reset) begin
            state        <= IDLE;
            nn_is_layer3 <= 1'b0;
        end else begin
            case (state)
            IDLE: begin
                if (start) begin
                    ca_start <= 1'b1;               // start layer 1
                    state    <= LAYER1;
                end
            end
            LAYER1: begin
                if (ca_done) begin
                    nn_is_layer3 <= 1'b0;
                    nn_start     <= 1'b1;           // start layer 2
                    state        <= LAYER2;
                end
            end
            LAYER2: begin
                if (nn_done) begin
                    nn_is_layer3 <= 1'b1;
                    nn_start     <= 1'b1;           // start layer 3
                    state        <= LAYER3;
                end
            end
            LAYER3: begin
                if (nn_done) begin
                    mo_start <= 1'b1;               // start max out
                    state    <= MAX_OUT;
                end
            end
            MAX_OUT: begin
                if (mo_done) begin
                    done  <= 1'b1;                  // class_label is valid now
                    state <= IDLE;
                end
            end
            default: state <= IDLE;
            endcase
        end
    end
endmodule
