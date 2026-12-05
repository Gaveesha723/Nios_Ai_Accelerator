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
// Pipeline (no stalls / no back-pressure - it is free-running):
//   REG_IN = 1 : cycle 1 = input registers, cycle 2 = product registers
//   REG_IN = 0 : only the product registers   (latency 1)
//   Quartus packs these registers into the multiplier block's own
//   input/output registers.
//
// valid and tag travel alongside the data with identical latency.
// ============================================================================
(* multstyle = "dsp" *)
module mult_stage #(
    parameter P      = 64,   // number of parallel lanes (terms per cycle)
    parameter TAG_W  = 8,    // width of the sideband tag
    parameter REG_IN = 1     // 1 = register multiplier inputs as well
)(
    input  wire                clk,
    input  wire                rst_n,      // synchronous, active low (valid only)

    input  wire                in_valid,
    input  wire [TAG_W-1:0]    in_tag,
    input  wire [8*P-1:0]      x_vec,      // byte i = input i  (UNSIGNED)
    input  wire [8*P-1:0]      w_vec,      // byte i = weight i (SIGNED, 2's comp)

    output reg                 out_valid,
    output reg  [TAG_W-1:0]    out_tag,
    output wire [16*P-1:0]     prod_vec    // 16-bit signed product per lane
);

    // ---- sideband (valid/tag) delay line ------------------------------------
    reg                v_q;
    reg [TAG_W-1:0]    t_q;
    always @(posedge clk) begin
        if (!rst_n) v_q <= 1'b0;
        else        v_q <= in_valid;
        t_q <= in_tag;
    end

    wire             v_m = REG_IN ? v_q : in_valid;
    wire [TAG_W-1:0] t_m = REG_IN ? t_q : in_tag;

    always @(posedge clk) begin
        if (!rst_n) out_valid <= 1'b0;
        else        out_valid <= v_m;
        out_tag <= t_m;
    end

    // ---- P multiplier lanes -------------------------------------------------
    genvar i;
    generate
        for (i = 0; i < P; i = i + 1) begin : lane
            wire [7:0] x_in = x_vec[8*i +: 8];
            wire [7:0] w_in = w_vec[8*i +: 8];

            reg  [7:0] x_q, w_q;                 // optional input registers
            always @(posedge clk) begin
                x_q <= x_in;
                w_q <= w_in;
            end
            wire [7:0] x_m = REG_IN ? x_q : x_in;
            wire [7:0] w_m = REG_IN ? w_q : w_in;

            wire signed [8:0]  xs   = {1'b0,   x_m};   // zero-extend (unsigned)
            wire signed [8:0]  ws   = {w_m[7], w_m};   // sign-extend (signed)
            wire signed [17:0] full = xs * ws;         // 9x9 signed multiply

            reg signed [15:0] p_q;                     // product register
            always @(posedge clk) p_q <= full[15:0];   // 16 bits are enough

            assign prod_vec[16*i +: 16] = p_q;
        end
    endgenerate

endmodule