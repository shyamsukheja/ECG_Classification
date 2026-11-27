`timescale 1ns / 1ps
// -----------------------------------------------------------------------------
// mult16.v - 16x16 radix-4 Booth multiplier with Dadda reduction (combinational)
//   p = a * w     a: unsigned 16-bit activation (UQ1.15)
//                 w: signed   16-bit weight     (Q1.14)
//                 p: signed   32-bit product    (Q2.29)
//
//   booth_pp_gen : 8 partial products (the signed weight is Booth-encoded)
//   dadda_tree   : 8 partial products -> 2 rows (4 Dadda stages)
//   koggestone   : 32-bit final adder
//
// The true product always fits in 32 signed bits (|a| < 2^16, |w| <= 2^15),
// so all arithmetic is done modulo 2^32. No '*' operator -> no DSP blocks.
// -----------------------------------------------------------------------------
module mult16 (
    input  wire        [15:0] a,
    input  wire signed [15:0] w,
    output wire signed [31:0] p
);
    wire [17:0] pp0, pp1, pp2, pp3, pp4, pp5, pp6, pp7;
    wire [7:0]  neg;
    wire [31:0] row_sum, row_carry;

    // Partial product generation
    booth_pp_gen u_gen (
        .A({1'b0, a}), .B(w),
        .pp0(pp0), .pp1(pp1), .pp2(pp2), .pp3(pp3),
        .pp4(pp4), .pp5(pp5), .pp6(pp6), .pp7(pp7),
        .neg(neg)
    );

    // Partial product reduction
    dadda_tree u_tree (
        .pp0(pp0), .pp1(pp1), .pp2(pp2), .pp3(pp3),
        .pp4(pp4), .pp5(pp5), .pp6(pp6), .pp7(pp7),
        .neg(neg), .sum(row_sum), .carry(row_carry)
    );

    // Final addition
    koggestone #(.size(32)) u_ksa (
        .a(row_sum), .b(row_carry), .cin(1'b0), .sum(p), .cout()
    );
endmodule
