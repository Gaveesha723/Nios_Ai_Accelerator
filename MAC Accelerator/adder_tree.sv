// ============================================================================
// adder_tree.sv (module adder_tree_pipe)  -  Pipelined balanced reduction tree
// ----------------------------------------------------------------------------
// Sums P signed PROD_W-bit values into one SUM_W-bit value, SUM_W =
// PROD_W + log2(P)   (P=64, PROD_W=16  ->  22 bits).
//
//   * P must be a power of two (2,4,8,...,64,...).
//   * Level l has P>>l values of PROD_W+l bits (widths grow 1 bit per level).
//   * PIPE_EVERY = 1 : register after every level   (fastest clock)
//     PIPE_EVERY = 2 : register after every 2nd level (fewer flip-flops,
//                      lower latency).  The last level is always registered.
//   * LATENCY (cycles in -> out) = ceil(log2(P) / PIPE_EVERY)
//   * Free-running pipeline: no stalls, one result per cycle.
// ============================================================================
module adder_tree_pipe #(
    parameter P          = 64,
    parameter PROD_W     = 16,
    parameter TAG_W      = 8,
    parameter PIPE_EVERY = 1
)(
    input  logic                              clk,
    input  logic                              rst_n,

    input  logic                              in_valid,
    input  logic [TAG_W-1:0]                  in_tag,
    input  logic [P*PROD_W-1:0]               prod_vec,   // P signed values

    output logic                              out_valid,
    output logic [TAG_W-1:0]                  out_tag,
    output logic signed [PROD_W+$clog2(P)-1:0] out_sum
);

    localparam LEVELS  = $clog2(P);
    localparam SUM_W   = PROD_W + LEVELS;
    localparam SLOT    = P * SUM_W;              // bus slot per level
    localparam LATENCY = (LEVELS + PIPE_EVERY - 1) / PIPE_EVERY;

    // One wide bus: slot l holds the (packed) values entering level l.
    logic [(LEVELS+1)*SLOT-1:0]   bus;
    logic [LEVELS:0]              vbus;
    logic [(LEVELS+1)*TAG_W-1:0]  tbus;

    // level 0 = the products
    assign bus[0 +: P*PROD_W]             = prod_vec;
    assign bus[P*PROD_W +: SLOT-P*PROD_W] = '0;
    assign vbus[0]                        = in_valid;
    assign tbus[0 +: TAG_W]               = in_tag;

    generate
        for (genvar l = 0; l < LEVELS; l = l + 1) begin : lvl
            localparam N_IN    = P >> l;     // left shift = divide by 2 to get the number of inputs at this level
            localparam W_IN    = PROD_W + l; // width of inputs at this level
            localparam N_OUT   = N_IN / 2;   // number of outputs at this level
            localparam W_OUT   = W_IN + 1;   // width of outputs at this level
            localparam REG_OUT = (((l + 1) % PIPE_EVERY) == 0) || (l == LEVELS - 1); // check if this level should be registered

            tree_level #(
                .N_IN   (N_IN),
                .W_IN   (W_IN),
                .TAG_W  (TAG_W),
                .REG_OUT(REG_OUT)
            ) u (
                .clk      (clk),
                .rst_n    (rst_n),
                .in_valid (vbus[l]),
                .in_tag   (tbus[l*TAG_W +: TAG_W]),
                .din      (bus[l*SLOT +: N_IN*W_IN]),
                .out_valid(vbus[l+1]),
                .out_tag  (tbus[(l+1)*TAG_W +: TAG_W]),
                .dout     (bus[(l+1)*SLOT +: N_OUT*W_OUT])
            );

            // tie off the unused upper bits of the next slot
            assign bus[(l+1)*SLOT + N_OUT*W_OUT +: SLOT-N_OUT*W_OUT] = '0;
        end
    endgenerate

    assign out_valid = vbus[LEVELS];
    assign out_tag   = tbus[LEVELS*TAG_W +: TAG_W];
    assign out_sum   = bus[LEVELS*SLOT +: SUM_W];

endmodule

// ============================================================================
// tree_level.sv  -  One level of the balanced adder tree
// ----------------------------------------------------------------------------
// Adds neighbouring pairs:  N_IN values of W_IN bits  ->  N_IN/2 values of
// W_IN+1 bits (one extra bit, so the add can never overflow).
// REG_OUT = 1 : results are registered (adds 1 cycle of latency)
// REG_OUT = 0 : purely combinational (valid/tag pass straight through)
// ============================================================================
module tree_level #(
    parameter N_IN    = 64,   // number of input values (must be even)
    parameter W_IN    = 16,   // width of each input value (signed)
    parameter TAG_W   = 8,
    parameter REG_OUT = 1
)(
    input  logic                         clk,
    input  logic                         rst_n,

    input  logic                         in_valid,
    input  logic [TAG_W-1:0]             in_tag,
    input  logic [N_IN*W_IN-1:0]         din,

    output logic                         out_valid,
    output logic [TAG_W-1:0]             out_tag,
    output logic [(N_IN/2)*(W_IN+1)-1:0] dout
);

    generate
        for (genvar i = 0; i < N_IN/2; i = i + 1) begin : add

            logic signed [W_IN-1:0] a, b;
            logic signed [W_IN:0]   s;

            // continuous assigns (same logic as an always_comb block, but
            // also accepted by Icarus Verilog for quick open-source checks)
            assign a = din[(2*i)   * W_IN +: W_IN];
            assign b = din[(2*i+1) * W_IN +: W_IN];
            assign s = a + b;                      // operands sign-extended

            if (REG_OUT) begin : r
                logic signed [W_IN:0] q;
                always_ff @(posedge clk) begin
                    q <= s;
                end
                assign dout[i*(W_IN+1) +: (W_IN+1)] = q;
            end else begin : c
                assign dout[i*(W_IN+1) +: (W_IN+1)] = s;
            end

        end

        if (REG_OUT) begin : sb_r
            logic             v_q;
            logic [TAG_W-1:0] t_q;
            always_ff @(posedge clk) begin
                if (!rst_n)
                    v_q <= 1'b0;
                else
                    v_q <= in_valid;

                t_q <= in_tag;
            end
            assign out_valid = v_q;
            assign out_tag   = t_q;
        end else begin : sb_c
            assign out_valid = in_valid;
            assign out_tag   = in_tag;
        end
    endgenerate

endmodule