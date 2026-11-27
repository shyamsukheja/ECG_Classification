`timescale 1ns / 1ps
// =============================================================================
// weight_ram.v - memory for the 3717 weights and biases (16 bits each, Q1.14)
//
// Address map (same order as params_all.mem):
//   0    - 3071 : W1  layer-1 weights (32 neurons x 96 inputs)
//   3072 - 3103 : b1  layer-1 biases
//   3104 - 3615 : W2  layer-2 weights (16 x 32)
//   3616 - 3631 : b2
//   3632 - 3711 : W3  layer-3 weights (5 x 16)
//   3712 - 3716 : b3
//
// Write: from cmd_ctrl when the laptop sends weights (on the clock edge).
// Read : by the core, without a clock (data appears in the same cycle).
//        Because of this Vivado builds the memory from LUTs (LUTRAM).
// =============================================================================
module weight_ram (
    input  wire        clk,
    input  wire        write_en,
    input  wire [11:0] write_addr,
    input  wire [15:0] write_data,
    input  wire [11:0] read_addr,
    output wire [15:0] read_data
);
    reg [15:0] memory [0:3716];

    always @(posedge clk)
        if (write_en)
            memory[write_addr] <= write_data;

    assign read_data = memory[read_addr];
endmodule
