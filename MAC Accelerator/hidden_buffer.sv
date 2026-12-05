// ============================================================================
// hidden_buffer.sv - the 64 hidden values (Dense 1 outputs)
// ----------------------------------------------------------------------------
// 64 byte-wide registers, written one neuron at a time as the results come out
// of the activation stage, and read all at once through hidden_bus (this is
// the x_vec for Dense 2).  Byte i of hidden_bus = hidden[i].
//
// l1_done is a ONE-CYCLE pulse that goes high in the cycle in which the LAST
// hidden value (index 63) is already stored.  The sequencer must wait for it
// before it starts Dense 2 (every Dense 2 neuron needs all 64 hidden values).
// ============================================================================
module hidden_buffer #(
    parameter N = 64
)(
    input  logic                clk,
    input  logic                rst_n,

    input  logic                wr_en,
    input  logic [5:0]          wr_idx,
    input  logic [7:0]          wr_data,

    output logic [8*N-1:0]      hidden_bus,
    output logic                l1_done,

    input  logic [5:0]          rd_idx,         // debug read (CPU)
    output logic [7:0]          rd_data
);

    logic [7:0] hid [0:N-1];

    always_ff @(posedge clk) begin
        if (wr_en)
            hid[wr_idx] <= wr_data;
    end

    always_ff @(posedge clk) begin
        if (!rst_n)
            l1_done <= 1'b0;
        else
            l1_done <= wr_en && (wr_idx == N-1);
    end

    generate
        for (genvar i = 0; i < N; i = i + 1) begin : g
            assign hidden_bus[8*i +: 8] = hid[i];
        end
    endgenerate

    assign rd_data = hid[rd_idx];

endmodule