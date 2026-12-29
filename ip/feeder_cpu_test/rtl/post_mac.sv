// Dense 1 feedback writes the hidden bank already owned by the feeder.
// Dense 2 scores are retained by the wrapper and compared by argmax.
module post_mac #(
    parameter BIAS_FILE = "feeder_bias.hex"
) (
    input  wire clk, rst_n,
    input  wire in_valid,
    input  wire [7:0] in_tag,
    input  wire signed [21:0] in_sum,
    output wire pre_valid,
    output wire [7:0] pre_tag,
    output wire hidden_wr_en,
    output wire [5:0] hidden_wr_idx,
    output wire [7:0] hidden_wr_data,
    output wire score_valid,
    output wire [3:0] score_idx,
    output wire signed [31:0] score,
    output wire [3:0] digit,
    output wire digit_valid
);
    wire activated_valid;
    wire [7:0] activated_tag;

    bias_act_stage #(.SUM_W(22), .SHIFT(6), .BIAS_FILE(BIAS_FILE)) u_act (
        .clk(clk), .rst_n(rst_n),
        .in_valid(in_valid), .in_tag(in_tag), .in_sum(in_sum),
        .pre_valid(pre_valid), .pre_tag(pre_tag),
        .out_valid(activated_valid), .out_tag(activated_tag),
        .out_z(score), .out_hidden(hidden_wr_data)
    );

    assign hidden_wr_en = activated_valid && !activated_tag[7];
    assign hidden_wr_idx = activated_tag[5:0];
    assign score_valid = activated_valid && activated_tag[7];
    assign score_idx = activated_tag[3:0];

    argmax_unit #(.NUM_OUT(10), .TIE_LAST(0)) u_argmax (
        .clk(clk), .rst_n(rst_n),
        .in_valid(score_valid), .in_idx(score_idx), .in_score(score),
        .digit(digit), .digit_valid(digit_valid)
    );
endmodule
