// ============================================================================
// post_mac.sv - everything after mac_line
//     bias add + activation  ->  hidden buffer (Dense 1)
//                            ->  argmax        (Dense 2)
//                            ->  raw-result memory (debug, both layers)
// ----------------------------------------------------------------------------
// tag format (set by the sequencer):  {layer, 1'b0, neuron_idx[5:0]}
//
// Latency: 3 cycles (bias_act_stage) + 1 (hidden buffer / argmax register).
//
// Debug read ports for the CPU (verification against the C reference):
//   dbg_addr -> dbg_z   : raw z (sum + bias) of any neuron, 1-cycle read
//                         address = {layer, idx}: 0..63 Dense 1, 64..73 Dense 2
//   dbg_hid_idx -> dbg_hid : hidden byte (combinational read)
// The bias ROM comes from the generated model_rom.sv (no BIAS_FILE any more).
// ============================================================================
module post_mac #(
    parameter SUM_W     = 22,
    parameter SHIFT     = 6,
    parameter NUM_OUT   = 10,
    parameter TIE_LAST  = 0
)(
    input  logic                     clk,
    input  logic                     rst_n,

    // from mac_line
    input  logic                     in_valid,
    input  logic [7:0]               in_tag,
    input  logic signed [SUM_W-1:0]  in_sum,

    // to the sequencer / input mux
    output logic [511:0]             hidden_bus,    // x_vec for Dense 2
    output logic                     l1_done,       // all 64 hidden values stored

    // final result
    output logic [3:0]               digit,
    output logic                     digit_valid,

    // debug reads
    input  logic [6:0]               dbg_addr,
    output logic signed [31:0]       dbg_z,
    input  logic [5:0]               dbg_hid_idx,
    output logic [7:0]               dbg_hid
);

    //  bias + activation path: 3 cycles
    logic               a_valid;
    logic [7:0]         a_tag;
    logic signed [31:0] a_z;
    logic [7:0]         a_hid;
    logic a_layer;           // select if its from dense 1 or dense 2

    bias_act_stage #(.SUM_W(SUM_W), .SHIFT(SHIFT)) u_act (
        .clk(clk), .rst_n(rst_n),
        .in_valid(in_valid), .in_tag(in_tag), .in_sum(in_sum),
        .out_valid(a_valid), .out_tag(a_tag), .out_z(a_z), .out_hidden(a_hid)
    );


    assign a_layer = a_tag[7];

    //Dense 1 results -> hidden buffer
    hidden_buffer u_hid (
        .clk(clk), .rst_n(rst_n),
        .wr_en  (a_valid && !a_layer),
        .wr_idx (a_tag[5:0]),
        .wr_data(a_hid),
        .hidden_bus(hidden_bus),
        .l1_done(l1_done),
        .rd_idx(dbg_hid_idx),
        .rd_data(dbg_hid)
    );

    // Dense 2 scores -> argmax
    argmax_unit #(.NUM_OUT(NUM_OUT), .TIE_LAST(TIE_LAST)) u_arg (
        .clk(clk), .rst_n(rst_n),
        .in_valid(a_valid && a_layer),
        .in_idx(a_tag[3:0]),
        .in_score(a_z),
        .digit(digit),
        .digit_valid(digit_valid)
    );

    // raw z memory for verification 
    logic signed [31:0] res_mem [0:127];

    always_ff @(posedge clk) begin
        if (a_valid)
            res_mem[{a_tag[7], a_tag[5:0]}] <= a_z;
        dbg_z <= res_mem[dbg_addr];
    end

endmodule