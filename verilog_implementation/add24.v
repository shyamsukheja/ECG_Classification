`timescale 1ns / 1ps
// -----------------------------------------------------------------------------
// add24.v - 24-bit accumulator adder, s = a + b (mod 2^24), Kogge-Stone
// -----------------------------------------------------------------------------
module add24 (
    input  wire [23:0] a,
    input  wire [23:0] b,
    output wire [23:0] s
);
    koggestone #(.size(24)) u_ksa (.a(a), .b(b), .cin(1'b0), .sum(s), .cout());
endmodule
