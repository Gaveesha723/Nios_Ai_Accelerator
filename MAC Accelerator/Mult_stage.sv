// ============================================================================
// mult_stage.v  -  Multiplier stage: P parallel uint8 x int8 multipliers
// ----------------------------------------------------------------------------
// Target : Cyclone IV E (DE2-115).  Each lane maps to one 9x9 signed
//          embedded multiplier (an 18x18 block holds two of them).
//
// Per lane:   prod = x(unsigned 8b, 0..255)  *  w(signed 8b, -128..127)
//   x is zero-extended and w sign-extended to 9 bits so a 9x9 SIGNED
//   multiplier gives the exact result.
//   Range of prod: -32640 .. +32385  ->  fits in 16-bit signed.
//
// Pipeline (no stalls / no back-pressure - it is free-running), latency = 2:
//   cycle 1 = input registers (x_q, w_q)
//   cycle 2 = product registers (p_q)
//   Quartus packs these registers into the multiplier block's own
//   input/output registers.
//
// valid and tag travel alongside the data with identical latency.
// ============================================================================

module mult_stage #(
    parameter P     = 64,
    parameter TAG_W = 8
)(
    input  logic                 clk,
    input  logic                 rst_n,
    input  logic                 in_valid,
    input  logic [TAG_W-1:0]     in_tag,

    input  logic [8*P-1:0]       x_vec,
    input  logic [8*P-1:0]       w_vec,

    output logic                 out_valid,
    output logic [TAG_W-1:0]     out_tag,
    output logic [16*P-1:0]      prod_vec
);

    logic v_q;
    logic [TAG_W-1:0] t_q;

    always_ff @(posedge clk) begin
        if (!rst_n)
            v_q <= 1'b0;
        else
            v_q <= in_valid;

        t_q <= in_tag;
    end

    always_ff @(posedge clk) begin
        if (!rst_n)
            out_valid <= 1'b0;
        else
            out_valid <= v_q;

        out_tag <= t_q;
    end

    generate
        for (genvar i = 0; i < P; i = i + 1) begin : lane

            logic [7:0] x_q, w_q;
            logic signed [8:0] xs, ws;
            logic signed [17:0] full;
            logic signed [15:0] p_q;

            always_ff @(posedge clk) begin
                x_q <= x_vec[8*i +: 8];
                w_q <= w_vec[8*i +: 8];
            end

            always_comb begin
                xs = $signed({1'b0, x_q});
                ws = $signed({w_q[7], w_q});
                full = xs * ws;
            end

            always_ff @(posedge clk) begin
                p_q <= full[15:0];
            end

            assign prod_vec[16*i +: 16] = p_q;

        end
    endgenerate

    generate
        for (genvar i = 0; i < P; i = i + 1) begin : lane

            logic [7:0] x_in, w_in;
            logic signed [8:0] xs, ws;
            logic signed [17:0] full;
            logic signed [15:0] p_q;

            // Combinational multiplication
            always_comb begin
                x_in = x_vec[8*i +: 8];
                w_in = w_vec[8*i +: 8];
                xs = $signed({1'b0, x_in});
                ws = $signed({w_in[7], w_in});
                full = xs * ws;
            end

            always_ff @(posedge clk) begin
                p_q <= full[15:0];
            end

            assign prod_vec[16*i +: 16] = p_q;

        end
    endgenerate

endmodule
