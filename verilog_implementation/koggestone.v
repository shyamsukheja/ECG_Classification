`timescale 1ns / 1ps
// -----------------------------------------------------------------------------
// koggestone.v - parameterized Kogge-Stone adder (from the 8-bit design)
//   {cout, sum} = a + b + cin,  log2(size) prefix stages
//   size = 24 : accumulator adder (add24)
//   size = 32 : final adder of the multiplier (mult16)
// -----------------------------------------------------------------------------
module koggestone #(
    parameter size = 8
)(
    input  wire [size-1:0] a, b,
    input  wire            cin,
    output wire [size-1:0] sum,
    output wire            cout
);
    localparam STAGES = $clog2(size);

    wire [size-1:0] p [0:STAGES];
    wire [size-1:0] g [0:STAGES];

    assign p[0] = a ^ b;
    assign g[0][size-1:1] = a[size-1:1] & b[size-1:1];
    assign g[0][0]        = (a[0] & b[0]) | (cin & p[0][0]);

    // Prefix tree
    genvar i, stg;
    generate
        for (stg = 0; stg < STAGES; stg = stg + 1) begin : stg_loop
            localparam s = 1 << stg;
            for (i = 0; i < size; i = i + 1) begin : bit_loop
                if (i >= (s << 1)) begin : black
                    blackcell bc (.gi(g[stg][i]), .pi(p[stg][i]), .gprev(g[stg][i-s]),
                                  .pprev(p[stg][i-s]), .gout(g[stg+1][i]), .pout(p[stg+1][i]));
                end else if (i >= s) begin : grey
                    greycell gc (.gi(g[stg][i]), .pi(p[stg][i]), .gprev(g[stg][i-s]),
                                 .gout(g[stg+1][i]));
                    assign p[stg+1][i] = p[stg][i];      // prevent floating net
                end else begin : pass
                    assign g[stg+1][i] = g[stg][i];
                    assign p[stg+1][i] = p[stg][i];
                end
            end
        end
    endgenerate

    assign sum  = p[0] ^ {g[STAGES][size-2:0], cin};
    assign cout = g[STAGES][size-1];
endmodule

// --- Grey Cell ---
module greycell (
    input  wire gi, pi, gprev,
    output wire gout
);
    assign gout = gi | (pi & gprev);
endmodule

// --- Black Cell ---
module blackcell (
    input  wire gi, pi, gprev, pprev,
    output wire gout, pout
);
    assign gout = gi | (pi & gprev);
    assign pout = pi & pprev;
endmodule
