// ============================================================================
// tb_mac_line.sv - self-checking testbench for mac_line
// Run from the "MAC Accelerator" folder.
// Icarus:  iverilog -g2012 -o sim tb_mac_line.sv mac_line.sv Mult_stage.sv \
//                  adder_tree.sv && vvp sim
//   Override parameters, e.g.:  iverilog -g2012 -Ptb_mac_line.P=8 ...
// Questa:  vlog -sv tb_mac_line.sv mac_line.sv Mult_stage.sv adder_tree.sv
//          vsim -c tb_mac_line -gP=64 -do "run -all; quit"
// Expected last line: PASS   (try -gP=16, -gP=8, -gPIPE_EVERY=2 as well)
// ============================================================================
`timescale 1ns/1ps
module tb_mac_line;
    parameter P          = 64;
    parameter PIPE_EVERY = 1;
    parameter NTEST      = 250;     // < 256 so the 8-bit tag is unique
    localparam TAG_W     = 8;
    localparam SUM_W     = 16 + $clog2(P);
    localparam LEVELS    = $clog2(P);
    localparam LAT       = 2 + (LEVELS + PIPE_EVERY - 1) / PIPE_EVERY;

    logic clk   = 1'b0;
    logic rst_n = 1'b0;
    always #10 clk = ~clk;                       // 50 MHz

    logic                   in_valid = 1'b0;
    logic [TAG_W-1:0]       in_tag   = '0;
    logic [8*P-1:0]         x_vec    = '0;
    logic [8*P-1:0]         w_vec    = '0;
    logic                   out_valid;
    logic [TAG_W-1:0]       out_tag;
    logic signed [SUM_W-1:0] out_sum;

    mac_line #(.P(P), .TAG_W(TAG_W), .PIPE_EVERY(PIPE_EVERY)) dut (
        .clk(clk), .rst_n(rst_n), .in_valid(in_valid), .in_tag(in_tag),
        .x_vec(x_vec), .w_vec(w_vec),
        .out_valid(out_valid), .out_tag(out_tag), .out_sum(out_sum));

    logic signed [31:0] expected  [0:255];
    logic signed [31:0] issue_cyc [0:255];
    logic signed [31:0] cyc = 0, n_issued = 0, n_checked = 0, errors = 0;
    always @(posedge clk) cyc <= cyc + 1;

    // ---- golden model: build one vector, leave its dot product in acc ------
    // mode 0 random | 1 all max positive | 2 all max negative | 3 zeros | 4 mixed extremes
    logic signed [31:0] i, xi, wi, acc, mode;
    task make_vector(input logic signed [31:0] m);
        begin
            acc = 0;
            for (i = 0; i < P; i = i + 1) begin
                case (m)
                    1: begin xi = 255; wi = 127;  end
                    2: begin xi = 255; wi = -128; end
                    3: begin xi = 0;   wi = 0;    end
                    4: begin xi = (i % 2) ? 255 : 0; wi = (i % 3 == 0) ? -128 : 127; end
                    default: begin xi = $urandom % 256; wi = ($urandom % 256) - 128; end
                endcase
                x_vec[8*i +: 8] = xi[7:0];
                w_vec[8*i +: 8] = wi[7:0];
                acc = acc + xi * wi;
            end
        end
    endtask

    // ---- monitor: check every output against the golden value + latency ----
    // (sampled one clock after the output register updates, hence LAT + 1)
    always @(posedge clk) if (out_valid) begin
        n_checked = n_checked + 1;
        if (out_sum !== expected[out_tag]) begin
            errors = errors + 1;
            $display("MISMATCH tag %0d: got %0d expected %0d", out_tag, out_sum, expected[out_tag]);
        end
        if ((cyc - issue_cyc[out_tag]) !== LAT + 1) begin
            errors = errors + 1;
            $display("LATENCY tag %0d: got %0d expected %0d", out_tag, cyc - issue_cyc[out_tag] - 1, LAT);
        end
    end

    logic signed [31:0] t, gap;
    initial begin
        repeat (4) @(posedge clk);
        rst_n = 1'b1;
        @(posedge clk);
        for (t = 0; t < NTEST; t = t + 1) begin
            // first few are directed edge cases, the rest random
            mode = (t < 4) ? t + 1 : 0;
            make_vector(mode);
            in_tag       <= t[TAG_W-1:0];
            in_valid     <= 1'b1;
            expected[t]  = acc;
            issue_cyc[t] = cyc;
            n_issued     = n_issued + 1;
            @(posedge clk);
            // random bubbles (valid = 0) between some vectors
            gap = ($urandom % 4 == 0) ? ($urandom % 3) + 1 : 0;
            if (gap > 0) begin
                in_valid <= 1'b0;
                x_vec <= '1;                 // garbage while invalid
                w_vec <= '1;
                repeat (gap) @(posedge clk);
            end
        end
        in_valid <= 1'b0;
        repeat (LAT + 6) @(posedge clk);
        $display("P=%0d PIPE_EVERY=%0d  LAT=%0d  issued=%0d checked=%0d errors=%0d",
                 P, PIPE_EVERY, LAT, n_issued, n_checked, errors);
        if (errors == 0 && n_checked == n_issued) $display("PASS");
        else                                       $display("FAIL");
        $finish;
    end
endmodule