`timescale 1ns / 1ps
// =============================================================================
// fsm_ca.v - FSM for Conditional Accumulation = layer 1 (paper Sec. IV.D)
//
// Layer 1 has 32 neurons, each with 96 binary inputs (the input frame).
// Because an input is only 0 or 1, no multiplication is needed:
//   input bit = 1  -> the weight is loaded into the arithmetic unit and added
//   input bit = 0  -> nothing is loaded (0 is added)
//
// For each neuron:
//   LOAD  : 96 cycles for the 96 weights, then 1 cycle for the bias
//   WAIT  : PIPE_WAIT cycles until the last value has reached the accumulator
//   STORE : write ReLU(accumulator) into activation memory 32A, clear the accumulator
//
// Weights of neuron n are at addresses n*96 ... n*96+95; its bias at 3072+n.
// weight_addr is 0 while this FSM is idle, so it can be OR-ed with fsm_nn's address.
// =============================================================================
module fsm_ca (
    input  wire        clk,
    input  wire        reset,
    input  wire        start,
    input  wire [95:0] input_frame,      // frame bit j is input_frame[95-j]
    output reg         done,
    output wire [11:0] weight_addr,
    output wire        load_layer1,      // load S_Reg1 in the arithmetic unit
    output wire        acc_clear,
    output wire        act_write,        // write ReLU(ACC) to 32A[act_index]
    output wire [4:0]  act_index
);
    localparam [11:0] BIAS1_BASE = 12'd3072;
    localparam NUM_NEURONS = 32;
    localparam NUM_INPUTS  = 96;

    localparam PIPE_WAIT = 2;           // cycles for a value to pass A_Reg and reach the accumulator

    localparam IDLE  = 2'd0,
               LOAD  = 2'd1,
               WAIT  = 2'd2,
               STORE = 2'd3;

    reg [1:0]  state;
    reg [5:0]  neuron;                   // 0 .. 31
    reg [6:0]  input_idx;                // 0 .. 95 = weights, 96 = bias
    reg [11:0] weight_ptr;               // address of the current weight
    reg [95:0] frame_copy;               // the frame, kept for every neuron
    reg [95:0] frame_shift;              // shifted left once per input; bit 95 = current input bit
    reg [3:0]  wait_count;

    wire loading_bias  = (input_idx == NUM_INPUTS);
    wire current_bit   = frame_shift[95];

    // outputs (decided by the current state)
    assign weight_addr = (state == LOAD) ? (loading_bias ? BIAS1_BASE + neuron : weight_ptr) : 12'd0;
    assign load_layer1 = (state == LOAD) && (loading_bias || current_bit);   // the "conditional" part
    assign acc_clear   = (state == STORE);
    assign act_write   = (state == STORE);
    assign act_index   = neuron[4:0];

    always @(posedge clk) begin
        if (reset) begin
            state      <= IDLE;
            done       <= 1'b0;
            neuron     <= 0;
            input_idx  <= 0;
            weight_ptr <= 0;
            wait_count <= 0;
        end else begin
            done <= 1'b0;

            case (state)
            IDLE: begin
                if (start) begin
                    frame_copy  <= input_frame;
                    frame_shift <= input_frame;
                    neuron      <= 0;
                    input_idx   <= 0;
                    weight_ptr  <= 0;
                    state       <= LOAD;
                end
            end

            LOAD: begin
                if (loading_bias) begin
                    wait_count <= 0;
                    state      <= WAIT;                     // bias was loaded this cycle
                end else begin
                    frame_shift <= {frame_shift[94:0], 1'b0}; // next input bit
                    weight_ptr  <= weight_ptr + 1;           // next weight
                    input_idx   <= input_idx + 1;
                end
            end

            WAIT: begin
                wait_count <= wait_count + 1;
                if (wait_count == PIPE_WAIT - 1)
                    state <= STORE;
            end

            STORE: begin
                if (neuron == NUM_NEURONS - 1) begin
                    done  <= 1'b1;                           // all 32 neurons finished
                    state <= IDLE;
                end else begin
                    neuron      <= neuron + 1;
                    input_idx   <= 0;
                    frame_shift <= frame_copy;               // same frame for the next neuron
                    state       <= LOAD;
                end
            end
            endcase
        end
    end
endmodule
