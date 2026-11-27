`timescale 1ns / 1ps
// =============================================================================
// arith_unit.v - the shared arithmetic unit (paper Fig. 9)
//
// All three layers use this ONE multiplier and ONE adder. It is a pipeline:
//
//   stage 1  S_Regs  : the operands loaded by the FSMs
//              s_reg1           layer-1 weight or bias            (fsm_ca)
//              s_reg21, s_reg22 layer-2 weight, activation        (fsm_nn, layer 2)
//              s_reg31, s_reg32 layer-3 weight, activation        (fsm_nn, layer 3)
//            A register that is not loaded becomes 0. Only one layer is active
//            at a time, so OR-ing the layer-2 and layer-3 registers simply
//            passes the active one to the multiplier (no multiplexer needed).
//
//   stage 2  A_Regs  : a_reg1 = layer-1 value in accumulator format
//                      a_reg2 = product in accumulator format
//
//   stage 3  ACC     : acc = acc + (a_reg1 | a_reg2)      (one of them is 0)
//
//   output           : ReLU(acc) as a 16-bit activation
//
// Number formats:
//   weights, biases : signed   Q1.14  (16 bit)  1 sign, 1 integer, 14 fraction bits
//   activations     : unsigned Q1.15  (16 bit)  1 integer, 15 fraction bits (0 .. <2)
//   product         : signed   Q2.29  (32 bit)
//   accumulator     : signed   Q7.16  (24 bit)  1 sign, 7 integer, 16 fraction bits
//
// Biases of layers 2/3 are multiplied by activation 1.0 (16'h8000):
//   (bias * 2^15) >>> 13 = bias << 2  -> exactly the same as adding the bias.
// =============================================================================
module arith_unit (
    input  wire               clk,
    input  wire               reset,
    input  wire signed [15:0] weight_in,       // from the weight RAM
    input  wire        [15:0] activation_in,   // previous-layer activation, or 1.0 for a bias
    input  wire               load_layer1,     // from fsm_ca
    input  wire               load_layer2,     // from fsm_nn (layer 2)
    input  wire               load_layer3,     // from fsm_nn (layer 3)
    input  wire               acc_clear,       // after a neuron is stored
    output wire        [15:0] activation_out   // ReLU(acc), unsigned Q1.15
);
    reg signed [23:0] acc;                     // the accumulator (Q7.16)

    // ---------------- stage 1: operand registers ----------------
    reg signed [15:0] s_reg1;
    reg signed [15:0] s_reg21, s_reg31;        // weights
    reg        [15:0] s_reg22, s_reg32;        // activations

    // OR sharing: the inactive layer's registers are 0
    wire signed [15:0] mult_weight     = s_reg21 | s_reg31;
    wire        [15:0] mult_activation = s_reg22 | s_reg32;

    wire signed [31:0] product;                // Q2.29
    mult16 u_mult (.a(mult_activation), .w(mult_weight), .p(product));

    // ---------------- stage 2 ----------------
    reg [23:0] a_reg1, a_reg2;

    // Q1.14 -> Q7.16: sign-extend by 6 bits and append 2 zero bits (= shift left by 2)
    wire [23:0] layer1_value  = {{6{s_reg1[15]}}, s_reg1, 2'b00};
    // Q2.29 -> Q7.16: arithmetic shift right by 13 (keep bits 31..13, sign-extend by 5)
    wire [23:0] product_value = {{5{product[31]}}, product[31:13]};

    // ---------------- stage 3: shared adder + accumulator ----------------
    wire [23:0] adder_input = a_reg1 | a_reg2;  // only one of them is non-zero
    wire [23:0] sum;
    add24 u_add (.a(acc), .b(adder_input), .s(sum));

    // ---------------- ReLU / activation MUX ----------------
    //   acc < 0      -> 0
    //   acc >= 2.0   -> largest activation (16'hFFFF)   [bits 22..17 hold the integer part >= 2]
    //   otherwise    -> acc in Q1.15 = acc bits 16..1
    wire acc_negative  = acc[23];
    wire acc_too_large = |acc[22:17];
    assign activation_out = acc_negative  ? 16'd0    :
                            acc_too_large ? 16'hFFFF :
                                            acc[16:1];

    always @(posedge clk) begin
        if (reset) begin
            s_reg1  <= 0;
            s_reg21 <= 0; s_reg22 <= 0;
            s_reg31 <= 0; s_reg32 <= 0;
            a_reg1  <= 0;
            a_reg2  <= 0;
            acc     <= 0;
        end else begin
            // stage 1: load the active layer's operands, everything else becomes 0
            s_reg1  <= load_layer1 ? weight_in     : 16'sd0;
            s_reg21 <= load_layer2 ? weight_in     : 16'sd0;
            s_reg22 <= load_layer2 ? activation_in : 16'd0;
            s_reg31 <= load_layer3 ? weight_in     : 16'sd0;
            s_reg32 <= load_layer3 ? activation_in : 16'd0;

            // stage 2
            a_reg1 <= layer1_value;
            a_reg2 <= product_value;

            // stage 3
            if (acc_clear)
                acc <= 0;
            else
                acc <= sum;
        end
    end
endmodule
