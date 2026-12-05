// ============================================================================
// tb_mac_line.v - self-checking testbench for mac_line
// Run:  iverilog -g2005 -o sim tb_mac_line.v mac_line.v mult_stage.v \
//                adder_tree_pipe.v tree_level.v && vvp sim
// Override parameters, e.g.:  iverilog -g2005 -Ptb_mac_line.P=8 ...
// ============================================================================
`timescale 1ns/1ps
module tb_mac_line;
    parameter P          = 64;
    parameter REG_IN     = 1;
    parameter PIPE_EVERY = 1;
    parameter NTEST      = 250;     // < 256 so the 8-bit tag is unique
    localparam TAG_W     = 8;
    localparam SUM_W     = 16 + $clog2(P);
    localparam LEVELS    = $clog2(P);
    localparam LAT       = (REG_IN ? 2 : 1) + (LEVELS + PIPE_EVERY - 1) / PIPE_EVERY;

    reg clk = 0, rst_n = 0;
    always #10 clk = ~clk;                       // 50 MHz

    reg                 in_valid = 0;
    reg  [TAG_W-1:0]    in_tag   = 0;
    reg  [8*P-1:0]      x_vec    = 0, w_vec = 0;
    wire                out_valid;
    wire [TAG_W-1:0]    out_tag;
    wire signed [SUM_W-1:0] out_sum;

    mac_line #(.P(P), .TAG_W(TAG_W), .REG_IN(REG_IN), .PIPE_EVERY(PIPE_EVERY)) dut (
        .clk(clk), .rst_n(rst_n), .in_valid(in_valid), .in_tag(in_tag),
        .x_vec(x_vec), .w_vec(w_vec),
        .out_valid(out_valid), .out_tag(out_tag), .out_sum(out_sum));

    integer expected [0:255];
    integer issue_cyc [0:255];
    integer cyc = 0, n_issued = 0, n_checked = 0, errors = 0;
    always @(posedge clk) cyc <= cyc + 1;

    // ---- golden model: build one vector, return its dot product ------------
    // mode 0 random | 1 all max positive | 2 all max negative | 3 zeros | 4 mixed extremes
    integer i, xi, wi, acc, mode;
    task make_vector(input integer m);
        begin
            acc = 0;
            for (i = 0; i < P; i = i + 1) begin
                case (m)
                    1: begin xi = 255; wi = 127;  end
                    2: begin xi = 255; wi = -128; end
                    3: begin xi = 0;   wi = 0;    end
                    4: begin xi = (i%2) ? 255 : 0; wi = (i%3==0) ? -128 : 127; end
                    default: begin xi = $urandom % 256; wi = ($urandom % 256) - 128; end
                endcase
                x_vec[8*i +: 8] = xi[7:0];
                w_vec[8*i +: 8] = wi[7:0];
                acc = acc + xi * wi;
            end
        end
    endtask

    // ---- monitor: check every output against the golden value + latency ----
    always @(posedge clk) if (out_valid) begin
        n_checked = n_checked + 1;
        if (out_sum !== expected[out_tag]) begin
            errors = errors + 1;
            $display("MISMATCH tag %0d: got %0d expected %0d", out_tag, out_sum, expected[out_tag]);
        end
        if ((cyc - issue_cyc[out_tag]) !== LAT + 1) begin // monitor samples 1 clk after the output register updates
            errors = errors + 1;
            $display("LATENCY tag %0d: got %0d expected %0d", out_tag, cyc - issue_cyc[out_tag] - 1, LAT);
        end
    end

    integer t, gap;
    initial begin
        repeat (4) @(posedge clk);
        rst_n = 1;
        @(posedge clk);
        for (t = 0; t < NTEST; t = t + 1) begin
            // first few are directed edge cases, the rest random
            mode = (t < 5) ? (t % 5) + 1 : 0;
            if (mode == 5) mode = 0;
            make_vector(mode);
            in_tag    <= t[TAG_W-1:0];
            in_valid  <= 1'b1;
            expected[t]  = acc;
            issue_cyc[t] = cyc;
            n_issued = n_issued + 1;
            @(posedge clk);
            // random bubbles (valid = 0) between some vectors
            gap = ($urandom % 4 == 0) ? ($urandom % 3) + 1 : 0;
            if (gap > 0) begin
                in_valid <= 1'b0;
                x_vec <= {8*P{1'b1}}; w_vec <= {8*P{1'b1}};   // garbage while invalid
                repeat (gap) @(posedge clk);
            end
        end
        in_valid <= 1'b0;
        repeat (LAT + 6) @(posedge clk);
        $display("P=%0d REG_IN=%0d PIPE_EVERY=%0d  LAT=%0d  issued=%0d checked=%0d errors=%0d",
                 P, REG_IN, PIPE_EVERY, LAT, n_issued, n_checked, errors);
        if (errors == 0 && n_checked == n_issued) $display("PASS");
        else $display("FAIL");
        $finish;
    end
endmodule