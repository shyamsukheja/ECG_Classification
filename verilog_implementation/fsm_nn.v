`timescale 1ns / 1ps
// =============================================================================
// fsm_nn.v - FSM for Normal Neurons = layers 2 and 3 (paper Sec. IV.D)
//
//   is_layer3 = 0 : layer 2, 16 neurons x 32 inputs (from 32A), result to 16A
//   is_layer3 = 1 : layer 3,  5 neurons x 16 inputs (from 16A), result to 5A
//
// For each neuron:
//   LOAD  : one (weight, activation) pair per cycle into S_Reg21/22 (layer 2)
//           or S_Reg31/32 (layer 3); then the bias, multiplied by activation 1.0
//   WAIT  : PIPE_WAIT cycles until the last product has reached the accumulator
//   STORE : write ReLU(accumulator) into 16A or 5A, clear the accumulator
//
// Layer 2: weights at 3104 + n*32 + j, biases at 3616 + n
// Layer 3: weights at 3632 + n*16 + j, biases at 3712 + n
// weight_addr is 0 while this FSM is idle, so it can be OR-ed with fsm_ca's address.
// =============================================================================
module fsm_nn (
    input  wire        clk,
    input  wire        reset,
    input  wire        start,
    input  wire        is_layer3,        // set by top_fsm before start
    output reg         done,
    output wire [11:0] weight_addr,
    output wire [4:0]  prev_act_index,   // which previous-layer activation to use
    output wire        use_bias,         // 1: multiply by 1.0 instead of an activation
    output wire        load_layer2,      // load S_Reg21 / S_Reg22
    output wire        load_layer3,      // load S_Reg31 / S_Reg32
    output wire        acc_clear,
    output wire        act_write,        // write ReLU(ACC) to 16A or 5A
    output wire [3:0]  act_index
);
    localparam PIPE_WAIT = 2;           // cycles for a value to pass A_Reg and reach the accumulator

    localparam IDLE  = 2'd0,
               LOAD  = 2'd1,
               WAIT  = 2'd2,
               STORE = 2'd3;

    // sizes and addresses of the selected layer
    wire [5:0]  num_inputs  = is_layer3 ? 6'd16     : 6'd32;
    wire [4:0]  num_neurons = is_layer3 ? 5'd5      : 5'd16;
    wire [11:0] weight_base = is_layer3 ? 12'd3632  : 12'd3104;
    wire [11:0] bias_base   = is_layer3 ? 12'd3712  : 12'd3616;

    reg [1:0]  state;
    reg [4:0]  neuron;
    reg [5:0]  input_idx;                // 0 .. num_inputs-1 = weights, num_inputs = bias
    reg [11:0] weight_ptr;
    reg [3:0]  wait_count;

    wire loading_bias = (input_idx == num_inputs);

    assign weight_addr    = (state == LOAD) ? (loading_bias ? bias_base + neuron : weight_ptr) : 12'd0;
    assign prev_act_index = input_idx[4:0];
    assign use_bias       = loading_bias;
    assign load_layer2    = (state == LOAD) && !is_layer3;
    assign load_layer3    = (state == LOAD) &&  is_layer3;
    assign acc_clear      = (state == STORE);
    assign act_write      = (state == STORE);
    assign act_index      = neuron[3:0];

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
                    neuron     <= 0;
                    input_idx  <= 0;
                    weight_ptr <= weight_base;
                    state      <= LOAD;
                end
            end

            LOAD: begin
                if (loading_bias) begin
                    wait_count <= 0;
                    state      <= WAIT;
                end else begin
                    weight_ptr <= weight_ptr + 1;
                    input_idx  <= input_idx + 1;
                end
            end

            WAIT: begin
                wait_count <= wait_count + 1;
                if (wait_count == PIPE_WAIT - 1)
                    state <= STORE;
            end

            STORE: begin
                if (neuron == num_neurons - 1) begin
                    done  <= 1'b1;
                    state <= IDLE;
                end else begin
                    neuron    <= neuron + 1;
                    input_idx <= 0;
                    state     <= LOAD;
                end
            end
            endcase
        end
    end
endmodule
