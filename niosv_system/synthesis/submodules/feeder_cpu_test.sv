// Complete classifier peripheral. The original component name and ports allow
// replacement in the user's existing Platform Designer system.
module feeder_cpu_test (
    input wire clk, reset,
    input wire [5:0] avs_address,
    input wire avs_read, avs_write,
    input wire [31:0] avs_writedata,
    input wire [3:0] avs_byteenable,
    output reg [31:0] avs_readdata,
    output wire avs_waitrequest,
    output wire mon_valid,
    output wire [7:0] mon_tag,
    output wire [511:0] mon_pixels, mon_weights,
    output reg [31:0] mon_sw_result,
    output wire mon_bus_read, mon_bus_write,
    output wire [5:0] mon_bus_address,
    output wire [31:0] mon_bus_writedata, mon_bus_readdata,
    output wire [3:0] mon_bus_byteenable
);
    wire rst_n = !reset;
    wire [31:0] feeder_readdata;
    wire score_read = avs_address >= 6'd32 && avs_address <= 6'd41;
    wire profile_register = (avs_address >= 6'd5 && avs_address <= 6'd15) ||
                            avs_address == 6'd42;
    wire local_register = avs_address == 6'd2 || avs_address == 6'd3 ||
                          avs_address == 6'd4 || score_read || profile_register;
    wire start_accepted;
    wire clear_flags = avs_write && avs_address == 0 &&
                       avs_byteenable[0] && avs_writedata[1];
    wire hidden_wr_en, hidden_wr_ready;
    wire [5:0] hidden_wr_idx;
    wire [7:0] hidden_wr_data;
    wire mac_out_valid;
    wire [7:0] mac_out_tag;
    wire signed [21:0] mac_sum;
    wire score_valid;
    wire [3:0] score_idx, digit;
    wire signed [31:0] score;
    wire digit_valid;
    wire pre_valid;
    wire [7:0] pre_tag;
    reg result_valid;
    reg [3:0] result_digit;
    reg signed [31:0] scores [0:9];

    // Clock-edge timestamps, not a sequential decomposition of the pipeline.
    // START acceptance is edge 0; all events below are sampled BEFORE NBA.
    // Dense windows: first MAC input acceptance -> last biased-result acceptance
    // at the activation/pass-through register input. Activation overlaps Dense 1.
    // Argmax: first score acceptance -> wrapper latches digit_valid.
    // A difference of one means one complete clock period (no inclusive +1).
    reg prof_running, prof_valid, prof_overflow;
    reg [31:0] prof_clock, prof_total;
    wire [31:0] prof_now = prof_clock + 32'd1;
    reg [31:0] prof_d1_start, prof_act_start, prof_d2_start, prof_arg_start;
    reg [31:0] prof_arg_last;
    reg [31:0] prof_dense1, prof_activation, prof_dense2, prof_argmax;
    reg [31:0] prof_dense1_latency, prof_activation_latency;
    reg [31:0] prof_dense2_latency, prof_argmax_tail;
    reg [7:0] prof_n_d1, prof_n_act, prof_n_d2, prof_n_arg;

    always @(posedge clk) begin
        if (reset || start_accepted) begin
            prof_running <= !reset;
            prof_valid <= 0;
            prof_overflow <= 0;
            prof_clock <= 0;
            prof_total <= 0;
            prof_d1_start <= 0;
            prof_act_start <= 0;
            prof_d2_start <= 0;
            prof_arg_start <= 0;
            prof_arg_last <= 0;
            prof_dense1 <= 0;
            prof_activation <= 0;
            prof_dense2 <= 0;
            prof_argmax <= 0;
            prof_dense1_latency <= 0;
            prof_activation_latency <= 0;
            prof_dense2_latency <= 0;
            prof_argmax_tail <= 0;
            prof_n_d1 <= 0;
            prof_n_act <= 0;
            prof_n_d2 <= 0;
            prof_n_arg <= 0;
        end else if (prof_running) begin
            prof_clock <= prof_now;
            if (&prof_clock) prof_overflow <= 1;
            if (mon_valid && mon_tag == 8'd0) prof_d1_start <= prof_now;
            if (mon_valid && mon_tag == 8'd128) prof_d2_start <= prof_now;
            if (pre_valid && !pre_tag[7]) begin
                prof_n_d1 <= prof_n_d1 + 1'b1;
                if (pre_tag == 0) begin
                    prof_act_start <= prof_now;
                    prof_dense1_latency <= prof_now - prof_d1_start;
                end
                if (pre_tag == 63) prof_dense1 <= prof_now - prof_d1_start;
            end
            if (hidden_wr_en && hidden_wr_ready) begin
                prof_n_act <= prof_n_act + 1'b1;
                if (hidden_wr_idx == 0)
                    prof_activation_latency <= prof_now - prof_act_start;
                if (hidden_wr_idx == 63)
                    prof_activation <= prof_now - prof_act_start;
            end
            if (pre_valid && pre_tag[7]) begin
                prof_n_d2 <= prof_n_d2 + 1'b1;
                if (pre_tag == 128)
                    prof_dense2_latency <= prof_now - prof_d2_start;
                if (pre_tag == 137) prof_dense2 <= prof_now - prof_d2_start;
            end
            if (score_valid) begin
                prof_n_arg <= prof_n_arg + 1'b1;
                if (score_idx == 0) prof_arg_start <= prof_now;
                if (score_idx == 9) prof_arg_last <= prof_now;
            end
            if (digit_valid) begin
                prof_running <= 0;
                prof_total <= prof_now;
                prof_argmax <= prof_now - prof_arg_start;
                prof_argmax_tail <= prof_now - prof_arg_last;
                prof_valid <= !prof_overflow && !(&prof_clock) &&
                    prof_n_d1 == 64 && prof_n_act == 64 &&
                    prof_n_d2 == 10 && prof_n_arg == 10;
            end
        end else if (clear_flags) begin
            // A clear while BUSY must not destroy the in-flight measurement.
            prof_valid <= 0;
        end
    end

    assign mon_bus_read = avs_read;
    assign mon_bus_write = avs_write;
    assign mon_bus_address = avs_address;
    assign mon_bus_writedata = avs_writedata;
    assign mon_bus_readdata = avs_readdata;
    assign mon_bus_byteenable = avs_byteenable;

    always @* begin
        avs_readdata = 0;
        if (avs_read) begin
            case (avs_address)
                6'd2: avs_readdata = mon_sw_result;
                6'd3: avs_readdata = 32'h46454544;
                6'd4: avs_readdata = {result_valid, 27'b0, result_digit};
                6'd5: avs_readdata = 32'h50524631; // PRF1 profiling ABI
                6'd6: avs_readdata = {29'b0, prof_overflow, prof_running, prof_valid};
                6'd7: avs_readdata = prof_total;
                6'd8: avs_readdata = prof_dense1;
                6'd9: avs_readdata = prof_activation;
                6'd10: avs_readdata = prof_dense2;
                6'd11: avs_readdata = prof_argmax;
                6'd12: avs_readdata = prof_dense1_latency;
                6'd13: avs_readdata = prof_activation_latency;
                6'd14: avs_readdata = prof_dense2_latency;
                6'd15: avs_readdata = prof_argmax_tail;
                6'd42: avs_readdata = {prof_n_arg, prof_n_d2, prof_n_act, prof_n_d1};
                default: begin
                    if (score_read)
                        avs_readdata = scores[avs_address - 6'd32];
                    else
                        avs_readdata = feeder_readdata;
                end
            endcase
        end
    end

    always @(posedge clk) begin
        if (reset) begin
            mon_sw_result <= 0;
            result_valid <= 0;
            result_digit <= 0;
        end else begin
            if (avs_write && avs_address == 6'd2 && (&avs_byteenable))
                mon_sw_result <= avs_writedata;
            if (start_accepted || clear_flags)
                result_valid <= 0;
            // A new completion wins over a concurrent clear-flags command.
            if (digit_valid) begin
                result_valid <= 1;
                result_digit <= digit;
            end
            if (score_valid)
                scores[score_idx] <= score;
        end
    end

    mac_feeder_mmio #(.ROM_DIR(".")) u_mmio (
        .clk(clk), .rst_n(rst_n), .avs_address(avs_address),
        .avs_write(avs_write && !local_register),
        .avs_read(avs_read && !local_register),
        .avs_writedata(avs_writedata), .avs_byteenable(avs_byteenable),
        .avs_readdata(feeder_readdata), .avs_waitrequest(avs_waitrequest),
        .start_accepted(start_accepted),
        .hidden_wr_en(hidden_wr_en), .hidden_wr_idx(hidden_wr_idx),
        .hidden_wr_data(hidden_wr_data), .hidden_wr_ready(hidden_wr_ready),
        .result_done(digit_valid), .mac_in_valid(mon_valid),
        .mac_in_tag(mon_tag), .mac_x_vec(mon_pixels), .mac_w_vec(mon_weights)
    );

    mac_line #(.P(64), .TAG_W(8), .PIPE_EVERY(1)) u_mac (
        .clk(clk), .rst_n(rst_n),
        .in_valid(mon_valid), .in_tag(mon_tag),
        .x_vec(mon_pixels), .w_vec(mon_weights),
        .out_valid(mac_out_valid), .out_tag(mac_out_tag), .out_sum(mac_sum)
    );

    post_mac u_post (
        .pre_valid(pre_valid), .pre_tag(pre_tag),
        .clk(clk), .rst_n(rst_n),
        .in_valid(mac_out_valid), .in_tag(mac_out_tag), .in_sum(mac_sum),
        .hidden_wr_en(hidden_wr_en), .hidden_wr_idx(hidden_wr_idx),
        .hidden_wr_data(hidden_wr_data),
        .score_valid(score_valid), .score_idx(score_idx), .score(score),
        .digit(digit), .digit_valid(digit_valid)
    );
endmodule
