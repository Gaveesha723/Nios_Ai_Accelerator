// ============================================================================
// mult_stage.sv  -  Multiplier stage: P parallel uint8 x int8 multipliers
// ----------------------------------------------------------------------------
// Target : Cyclone IV E (DE2-115).  Each lane maps to one 9x9 signed
//          embedded multiplier (an 18x18 block holds two of them), so the
//          default P = 64 uses 32 of the 266 18x18 blocks on the EP4CE115.
//
// Per lane:   prod = x(unsigned 8b, 0..255)  *  w(signed 8b, -128..127)
//   x is zero-extended and w sign-extended to 9 bits so a 9x9 SIGNED
//   multiplier gives the exact result.
//   Range of prod: -32640 .. +32385  ->  fits in 16-bit signed.
//
// Pipeline (no stalls / no back-pressure - it is free-running), latency = 2:
//   cycle 1 = input registers   (x_q, w_q)
//   cycle 2 = product registers (p_q)
//   Quartus packs these registers into the multiplier block's own
//   input/output registers, so the multiply itself costs no logic elements.
//
// valid and tag travel alongside the data with identical latency.
//
// History: an earlier "Bug fix" commit removed the input registers (the
// duplicate "lane" generate block clashed).  That made the latency 1 while
// mac_line and tb_mac_line still assumed 2, so every testbench check failed.
// This version restores the two-stage pipeline the comments describe.
// ============================================================================

(* multstyle = "dsp" *)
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

    // ---- sideband: valid + tag, delayed by the same 2 cycles as the data --
    logic             v_q;
    logic [TAG_W-1:0] t_q;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            v_q       <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            v_q       <= in_valid;
            out_valid <= v_q;
        end
        t_q     <= in_tag;
        out_tag <= t_q;
    end

    // ---- P independent lanes ---------------------------------------------
    generate
        for (genvar i = 0; i < P; i = i + 1) begin : lane

            logic        [7:0]  x_q, w_q;      // input registers
            logic signed [8:0]  xs, ws;        // 9-bit signed operands
            logic signed [17:0] full;          // 9x9 signed product
            logic signed [15:0] p_q;           // product register

            // cycle 1: register the operands
            always_ff @(posedge clk) begin
                x_q <= x_vec[8*i +: 8];
                w_q <= w_vec[8*i +: 8];
            end

            // combinational 9x9 signed multiply
            assign xs   = $signed({1'b0, x_q});      // zero-extend pixel
            assign ws   = $signed({w_q[7], w_q});    // sign-extend weight
            assign full = xs * ws;

            // cycle 2: register the product (exact in 16 bits, see header)
            always_ff @(posedge clk) begin
                p_q <= full[15:0];
            end

            assign prod_vec[16*i +: 16] = p_q;

        end
    endgenerate

endmodule
