`timescale 1ns / 1ps
// Half adder and full adder used by dadda_tree.v (from the 8x8 design)

module ha (
    input  wire a, b,
    output wire s, cout
);
    assign s    = a ^ b;
    assign cout = a & b;
endmodule

module fa (
    input  wire a, b, cin,
    output wire s, cout
);
    assign s    = a ^ b ^ cin;
    assign cout = (a & b) | (cin & b) | (cin & a);
endmodule
