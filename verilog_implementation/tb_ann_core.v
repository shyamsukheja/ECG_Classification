`timescale 1ns/1ps
// tb_ann_core.v - runs the 30 % test beats of one record through the classifier
// and prints the confusion matrix and the accuracy (Verilog and Python).
module tb_ann_core;
    localparam MAXV = 4096;

    reg clk = 1'b0;
    always #20 clk = ~clk;                  // 25 MHz

    reg reset = 1'b1, start = 1'b0;
    reg [95:0] frame = 96'd0;

    // weight memory (same as weight_ram on the board)
    reg  [15:0] wmem [0:3716];
    wire [11:0] weight_addr;
    wire [15:0] weight_data = wmem[weight_addr];

    wire       done;
    wire [2:0] class_label;

    ann_core dut (
        .clk(clk), .reset(reset), .start(start), .input_frame(frame),
        .weight_addr(weight_addr), .weight_data(weight_data),
        .done(done), .class_label(class_label)
    );

    // test files from step2_train_evaluate.py (verilog_models/rec_<id>/)
    reg [95:0] xin    [0:MAXV-1];   // test_inputs.mem  : beat frames
    reg [3:0]  target [0:MAXV-1];   // test_targets.mem : true class
    reg [3:0]  python [0:MAXV-1];   // test_labels.mem  : Python model class

    reg [8*400-1:0] dir, f_w, f_x, f_t, f_p;
    integer k, t, p, nbeats, hw_ok, py_ok, cycles;
    integer conf [0:4][0:4];        // [true class][Verilog class]

    initial begin
        if (!$value$plusargs("MODEL_DIR=%s", dir)) dir = "C:/Users/shyam/Downloads/verilog_models/rec_208";
        $sformat(f_w, "%0s/params_all.mem",   dir);
        $sformat(f_x, "%0s/test_inputs.mem",  dir);
        $sformat(f_t, "%0s/test_targets.mem", dir);
        $sformat(f_p, "%0s/test_labels.mem",  dir);
        $readmemh(f_w, wmem);
        $readmemb(f_x, xin);
        $readmemh(f_t, target);
        $readmemh(f_p, python);

        for (t = 0; t < 5; t = t + 1)
            for (p = 0; p < 5; p = p + 1)
                conf[t][p] = 0;
        hw_ok = 0; py_ok = 0; nbeats = 0;

        repeat (5) @(posedge clk);
        reset = 1'b0;

        k = 0;
        while (k < MAXV && (^xin[k]) !== 1'bx) begin
            // send one beat
            @(posedge clk) begin frame <= xin[k]; start <= 1'b1; end
            @(posedge clk) start <= 1'b0;

            // wait for the class
            cycles = 0;
            while (!done) begin
                @(posedge clk);
                cycles = cycles + 1;
            end

            conf[target[k]][class_label] = conf[target[k]][class_label] + 1;
            if (class_label == target[k]) hw_ok = hw_ok + 1;
            if (python[k]   == target[k]) py_ok = py_ok + 1;
            nbeats = nbeats + 1;
            k = k + 1;
        end

        if (nbeats == 0) $display("ERROR: no test beats read from %0s", f_x);
        else begin
            $display("");
            $display("Record folder : %0s", dir);
            $display("Test beats    : %0d", nbeats);
            $display("");
            $display("Confusion matrix (rows = true class, columns = Verilog output)");
            $display("        N     S     V     F     Q");
            $display("  N %5d %5d %5d %5d %5d", conf[0][0], conf[0][1], conf[0][2], conf[0][3], conf[0][4]);
            $display("  S %5d %5d %5d %5d %5d", conf[1][0], conf[1][1], conf[1][2], conf[1][3], conf[1][4]);
            $display("  V %5d %5d %5d %5d %5d", conf[2][0], conf[2][1], conf[2][2], conf[2][3], conf[2][4]);
            $display("  F %5d %5d %5d %5d %5d", conf[3][0], conf[3][1], conf[3][2], conf[3][3], conf[3][4]);
            $display("  Q %5d %5d %5d %5d %5d", conf[4][0], conf[4][1], conf[4][2], conf[4][3], conf[4][4]);
            $display("");
            $display("Verilog accuracy : %0d / %0d = %0d.%02d %%", hw_ok, nbeats,
                     hw_ok * 100 / nbeats, (hw_ok * 10000 / nbeats) % 100);
            $display("Python accuracy  : %0d / %0d = %0d.%02d %%", py_ok, nbeats,
                     py_ok * 100 / nbeats, (py_ok * 10000 / nbeats) % 100);
            $display("Clock cycles     : %0d per beat (%0d ns at 25 MHz)", cycles, cycles * 40);
        end
        $finish;
    end
endmodule
