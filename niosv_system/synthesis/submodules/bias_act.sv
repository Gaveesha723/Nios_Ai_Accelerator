// Input  : the 22-bit raw dot product from mac_line, with valid and tag.
//          tag = {layer, 1'b0, neuron_idx[5:0]}   (layer 0 = Dense 1, 1 = Dense 2)
//
//   stage 1 : read the bias ROM (address taken from the tag) while the sum,
//             valid and tag are delayed one cycle so they line up with it
//   stage 2 : z = sum + bias                       (32-bit signed)
//   stage 3 : activation (same as the C code):
//                 z <= 0   ->  0
//                 else     ->  min((z + 32) >> 6, 255)
//
// Outputs (3 cycles after the input):
//   out_z      : raw z = sum + bias   (used as the SCORE for Dense 2, and for
//                                      debug/verification for both layers)
//   out_hidden : the uint8 hidden value (only meaningful when tag layer = 0)

module bias_act_stage #(
    parameter SUM_W     = 22,
    parameter SHIFT     = 6,             // output scaling: >> SHIFT
    parameter BIAS_FILE = "bias.hex"
)(
    input  logic                     clk,
    input  logic                     rst_n,

    input  logic                     in_valid,
    input  logic [7:0]               in_tag,
    input  logic signed [SUM_W-1:0]  in_sum,

    // Observation only: biased result at the activation input, no new register.
    output wire                      pre_valid,
    output wire [7:0]                pre_tag,
    output logic                     out_valid,
    output logic [7:0]               out_tag,
    output logic signed [31:0]       out_z,
    output logic [7:0]               out_hidden
);

    localparam ROUND = 1 << (SHIFT - 1);     // +32 for SHIFT = 6

    //stage 1: bias ROM read, delay the data by one cycle
    logic signed [31:0]      bias_q;
    logic signed [SUM_W-1:0] sum_d1;
    logic                    v_d1;
    logic [7:0]              t_d1;

    bias_rom #(.BIAS_FILE(BIAS_FILE)) u_bias (
        .clk (clk),
        .addr({in_tag[7], in_tag[5:0]}),
        .q   (bias_q)
    );

    always_ff @(posedge clk) begin
        if (!rst_n)
            v_d1 <= 1'b0;
        else
            v_d1 <= in_valid;

        sum_d1 <= in_sum;
        t_d1   <= in_tag;
    end

    //stage 2: addition of the bias 
    logic signed [31:0] z_d2;
    logic               v_d2;
    logic [7:0]         t_d2;

    always_ff @(posedge clk) begin
        if (!rst_n)
            v_d2 <= 1'b0;
        else
            v_d2 <= v_d1;

        z_d2 <= sum_d1 + bias_q;             // both signed -> sign-extended
        t_d2 <= t_d1;
    end

    assign pre_valid = v_d2;
    assign pre_tag = t_d2;

    //stage 3: activation (ReLU, round, shift, clamp to 255)
    logic signed [31:0] rnd, scaled;
    logic        [7:0]  hid_c;

    always_comb begin
        rnd    = z_d2 + ROUND;
        scaled = rnd >>> SHIFT;
        if (z_d2 <= 0)
            hid_c = 8'd0;
        else if (scaled > 255)
            hid_c = 8'd255;
        else
            hid_c = scaled[7:0];
    end

    always_ff @(posedge clk) begin
        if (!rst_n)
            out_valid <= 1'b0;
        else
            out_valid <= v_d2;

        out_tag    <= t_d2;
        out_z      <= z_d2;
        out_hidden <= hid_c;
    end

endmodule


module bias_rom #(
    parameter BIAS_FILE = "bias.hex"
)(
    input  logic        clk,
    input  logic [6:0]  addr,
    output logic [31:0] q
);

    (* romstyle = "M9K" *) logic [31:0] mem [0:127];

    initial $readmemh(BIAS_FILE, mem);

    always_ff @(posedge clk) begin
        q <= mem[addr];             // 1-cycle read latency
    end

endmodule
