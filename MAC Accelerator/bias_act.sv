// ============================================================================
// bias_act.sv (module bias_act_stage) - bias add + activation
// ----------------------------------------------------------------------------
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
//
// The bias ROM (module bias_rom) is generated into model_rom.sv by
// scripts/gen_accel_files.py from software/app/digit_model.h, so the biases
// can never differ from the ones the C code uses.
// ============================================================================

module bias_act_stage #(
    parameter SUM_W     = 22,
    parameter SHIFT     = 6              // output scaling: >> SHIFT
)(
    input  logic                     clk,
    input  logic                     rst_n,

    input  logic                     in_valid,
    input  logic [7:0]               in_tag,
    input  logic signed [SUM_W-1:0]  in_sum,

    output logic                     out_valid,
    output logic [7:0]               out_tag,
    output logic signed [31:0]       out_z,
    output logic [7:0]               out_hidden
);

    localparam ROUND = 1 << (SHIFT - 1);     // +32 for SHIFT = 6

    // stage 1: bias ROM read, delay the data by one cycle
    logic [31:0]             bias_raw;
    logic signed [31:0]      bias_q;
    logic signed [SUM_W-1:0] sum_d1;
    logic                    v_d1;
    logic [7:0]              t_d1;

    bias_rom u_bias (
        .clk (clk),
        .addr({in_tag[7], in_tag[5:0]}),
        .q   (bias_raw)
    );
    assign bias_q = $signed(bias_raw);

    always_ff @(posedge clk) begin
        if (!rst_n)
            v_d1 <= 1'b0;
        else
            v_d1 <= in_valid;

        sum_d1 <= in_sum;
        t_d1   <= in_tag;
    end

    // stage 2: addition of the bias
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

    // stage 3: activation (ReLU, round, shift, clamp to 255)
    logic signed [31:0] rnd, scaled;
    logic        [7:0]  hid_c;

    assign rnd    = z_d2 + ROUND;
    assign scaled = rnd >>> SHIFT;
    assign hid_c  = (z_d2 <= 0)     ? 8'd0   :
                    (scaled > 255)  ? 8'd255 :
                                      scaled[7:0];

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
