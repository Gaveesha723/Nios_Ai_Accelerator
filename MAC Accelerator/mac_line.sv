// ============================================================================
// mac_line.sv  -  One complete MAC pipeline line (= one neuron per cycle)
//                 multiplier stage  ->  pipelined balanced adder tree
// ----------------------------------------------------------------------------
// Interface contract (all inputs must be aligned in the SAME clock cycle):
//   in_valid : 1 when x_vec / w_vec hold a real neuron this cycle
//   in_tag   : sideband travelling with the data (e.g. {layer, neuron_idx})
//   x_vec    : P unsigned bytes, byte i at bits [8*i +: 8]  (input i)
//   w_vec    : P signed   bytes, byte i at bits [8*i +: 8]  (weight W[n][i])
// Output (LAT = 2 + ceil(log2(P)/PIPE_EVERY) cycles later; 8 for the defaults,
// one per cycle, same order):
//   out_valid, out_tag, out_sum = sum_i x[i]*w[i]   (signed, NO bias yet)
// The pipeline never stalls - whatever sits after it must accept every cycle.
// ============================================================================
module mac_line #(
    parameter P          = 64,
    parameter TAG_W      = 8,
    parameter PIPE_EVERY = 1
)(
    input  logic                              clk,
    input  logic                              rst_n,

    input  logic                              in_valid,
    input  logic [TAG_W-1:0]                  in_tag,
    input  logic [8*P-1:0]                    x_vec,
    input  logic [8*P-1:0]                    w_vec,

    output logic                              out_valid,
    output logic [TAG_W-1:0]                  out_tag,
    output logic signed [16+$clog2(P)-1:0]    out_sum
);

    logic                m_valid;
    logic [TAG_W-1:0]    m_tag;
    logic [16*P-1:0]     prod_vec;

    mult_stage #(.P(P), .TAG_W(TAG_W)) u_mult (
        .clk(clk), .rst_n(rst_n),
        .in_valid(in_valid), .in_tag(in_tag),
        .x_vec(x_vec), .w_vec(w_vec),
        .out_valid(m_valid), .out_tag(m_tag), .prod_vec(prod_vec)
    );

    adder_tree_pipe #(.P(P), .PROD_W(16), .TAG_W(TAG_W), .PIPE_EVERY(PIPE_EVERY)) u_tree (
        .clk(clk), .rst_n(rst_n),
        .in_valid(m_valid), .in_tag(m_tag), .prod_vec(prod_vec),
        .out_valid(out_valid), .out_tag(out_tag), .out_sum(out_sum)
    );

endmodule