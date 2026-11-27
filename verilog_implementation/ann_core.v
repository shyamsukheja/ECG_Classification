`timescale 1ns / 1ps
// =============================================================================
// ann_core.v - event-driven patient-specific ANN classifier (Zhao et al. 2020)
//
// Connects the parts of the paper's Fig. 8:
//
//                    top_fsm  (runs layer 1 -> 2 -> 3 -> max out)
//                  /    |     \
//            fsm_ca   fsm_nn   fsm_mo
//          (layer 1) (layer 2,3) (max out)
//                  \    |
//                  arith_unit  (shared multiplier + adder + accumulator + ReLU)
//                       |
//      activation memories: act32 (layer 1), act16 (layer 2), act5 (outputs)
//
// Network 96-32-16-5. Gives exactly the same results as forward_fixed_point()
// in the Python script step2_train_evaluate.py.
// Input frame: frame bit j is input_frame[95-j]
//   (bits 0-10 RR1, bits 11-21 RR2, bits 22-95 LC-ADC polarity bits)
// One classification takes 3,890 clock cycles = 155.6 us at 25 MHz.
// =============================================================================
module ann_core (
    input  wire               clk,
    input  wire               reset,
    input  wire               start,         // 1-clock pulse: input_frame is ready
    input  wire        [95:0] input_frame,
    output wire        [11:0] weight_addr,   // to weight_ram
    input  wire signed [15:0] weight_data,   // from weight_ram (same cycle)
    output wire               done,          // 1-clock pulse when class_label is ready
    output wire        [2:0]  class_label    // 0=N 1=S 2=V 3=F 4=Q
);
    // ---------------- top FSM ----------------
    wire ca_start, ca_done;
    wire nn_start, nn_done, nn_is_layer3;
    wire mo_start, mo_done;

    top_fsm u_top_fsm (
        .clk(clk), .reset(reset), .start(start), .done(done),
        .ca_start(ca_start), .ca_done(ca_done),
        .nn_start(nn_start), .nn_is_layer3(nn_is_layer3), .nn_done(nn_done),
        .mo_start(mo_start), .mo_done(mo_done)
    );

    // ---------------- layer 1: fsm_ca ----------------
    wire [11:0] ca_weight_addr;
    wire        ca_load, ca_acc_clear, ca_act_write;
    wire [4:0]  ca_act_index;

    fsm_ca u_fsm_ca (
        .clk(clk), .reset(reset), .start(ca_start),
        .input_frame(input_frame), .done(ca_done),
        .weight_addr(ca_weight_addr), .load_layer1(ca_load),
        .acc_clear(ca_acc_clear), .act_write(ca_act_write), .act_index(ca_act_index)
    );

    // ---------------- layers 2 and 3: fsm_nn ----------------
    wire [11:0] nn_weight_addr;
    wire [4:0]  nn_prev_act_index;
    wire        nn_use_bias, nn_load2, nn_load3, nn_acc_clear, nn_act_write;
    wire [3:0]  nn_act_index;

    fsm_nn u_fsm_nn (
        .clk(clk), .reset(reset), .start(nn_start),
        .is_layer3(nn_is_layer3), .done(nn_done),
        .weight_addr(nn_weight_addr), .prev_act_index(nn_prev_act_index), .use_bias(nn_use_bias),
        .load_layer2(nn_load2), .load_layer3(nn_load3),
        .acc_clear(nn_acc_clear), .act_write(nn_act_write), .act_index(nn_act_index)
    );

    // ---------------- activation memories ----------------
    reg [15:0] act32 [0:31];     // layer-1 outputs (32A)
    reg [15:0] act16 [0:15];     // layer-2 outputs (16A)
    reg [15:0] act5  [0:4];      // layer-3 outputs = class scores (5A)

    // ---------------- max out: fsm_mo ----------------
    wire [2:0] mo_score_index;

    fsm_mo u_fsm_mo (
        .clk(clk), .reset(reset), .start(mo_start),
        .score_index(mo_score_index), .score(act5[mo_score_index]),
        .done(mo_done), .class_label(class_label)
    );

    // ---------------- shared arithmetic unit ----------------
    // the idle FSM drives address 0, so the two addresses can simply be OR-ed
    assign weight_addr = ca_weight_addr | nn_weight_addr;

    // activation operand: previous layer's output, or 1.0 (16'h8000) for the bias
    wire [15:0] prev_activation = nn_is_layer3 ? act16[nn_prev_act_index[3:0]]
                                               : act32[nn_prev_act_index];
    wire [15:0] activation_in   = nn_use_bias ? 16'h8000 : prev_activation;

    wire [15:0] activation_out;

    arith_unit u_arith (
        .clk(clk), .reset(reset),
        .weight_in(weight_data), .activation_in(activation_in),
        .load_layer1(ca_load), .load_layer2(nn_load2), .load_layer3(nn_load3),
        .acc_clear(ca_acc_clear | nn_acc_clear),
        .activation_out(activation_out)
    );

    // ---------------- store finished neurons ----------------
    always @(posedge clk) begin
        if (ca_act_write)
            act32[ca_act_index] <= activation_out;
        if (nn_act_write && !nn_is_layer3)
            act16[nn_act_index] <= activation_out;
        if (nn_act_write && nn_is_layer3)
            act5[nn_act_index[2:0]] <= activation_out;
    end
endmodule
