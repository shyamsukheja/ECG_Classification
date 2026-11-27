`timescale 1ns / 1ps
// -----------------------------------------------------------------------------
// booth_pp_gen.v - radix-4 (modified) Booth partial products for the 16x16 multiplier
//
//   A : multiplicand, 17-bit signed  = {1'b0, activation}  (activation is unsigned)
//   B : multiplier,   16-bit signed  = weight (Q1.14)
//
// The SIGNED weight is Booth-encoded: 16 bits -> 8 groups -> 8 partial products.
// (Encoding the unsigned activation instead would need 9 groups.)
// Each partial product is 18 bits (A, 2A, -A, -2A need 17 + 1 bits).
// For negative digits the partial product is inverted and neg[i] = 1 adds the +1.
// -----------------------------------------------------------------------------
module booth_pp_gen (
    input  wire [16:0] A,
    input  wire [15:0] B,
    output wire [17:0] pp0, pp1, pp2, pp3, pp4, pp5, pp6, pp7,
    output wire [7:0]  neg
);
    wire [16:0] B_padded = {B, 1'b0};

    booth_decoder dec0 (.y(B_padded[2:0]),   .A(A), .pp(pp0), .sign(neg[0]));
    booth_decoder dec1 (.y(B_padded[4:2]),   .A(A), .pp(pp1), .sign(neg[1]));
    booth_decoder dec2 (.y(B_padded[6:4]),   .A(A), .pp(pp2), .sign(neg[2]));
    booth_decoder dec3 (.y(B_padded[8:6]),   .A(A), .pp(pp3), .sign(neg[3]));
    booth_decoder dec4 (.y(B_padded[10:8]),  .A(A), .pp(pp4), .sign(neg[4]));
    booth_decoder dec5 (.y(B_padded[12:10]), .A(A), .pp(pp5), .sign(neg[5]));
    booth_decoder dec6 (.y(B_padded[14:12]), .A(A), .pp(pp6), .sign(neg[6]));
    booth_decoder dec7 (.y(B_padded[16:14]), .A(A), .pp(pp7), .sign(neg[7]));
endmodule

// -----------------------------------------------------------------------------
// booth_decoder - one radix-4 Booth digit (same as the 8x8 design, 17-bit A)
//   y = {b[2i+1], b[2i], b[2i-1]}  ->  digit in {0, +1, +2, -1, -2}
// Note: A[16] is always 0 here (A = {0, activation}), so pp[17] always equals sign.
// -----------------------------------------------------------------------------
module booth_decoder (
    input  wire [2:0]  y,
    input  wire [16:0] A,
    output reg  [17:0] pp,
    output reg         sign
);
    always @(*) begin
        case (y)
            3'b000, 3'b111: begin pp = 18'b0;           sign = 1'b0; end   //  0
            3'b001, 3'b010: begin pp = {A[16], A};      sign = 1'b0; end   // +A
            3'b011:         begin pp = {A, 1'b0};       sign = 1'b0; end   // +2A
            3'b100:         begin pp = ~{A, 1'b0};      sign = 1'b1; end   // -2A (inverted)
            3'b101, 3'b110: begin pp = ~{A[16], A};     sign = 1'b1; end   // -A  (inverted)
            default:        begin pp = 18'b0;           sign = 1'b0; end
        endcase
    end
endmodule
