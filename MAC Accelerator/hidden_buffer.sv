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


// ============================================================================
// argmax_unit.sv - running arg-max over the Dense 2 scores
// ----------------------------------------------------------------------------
// The scores arrive one per cycle in order 0,1,...,NUM_OUT-1.  The unit keeps
// the best score and its index so far, so when the last score arrives the
// digit is already known (no separate argmax stage).
//
// Tie rule:  TIE_LAST = 0 -> the FIRST (lowest index) maximum wins   (score >  best)
//            TIE_LAST = 1 -> the LAST  (highest index) maximum wins  (score >= best)
// *** Make this match the argmax in your C code. ***
// ============================================================================
module argmax_unit #(
    parameter NUM_OUT  = 10,
    parameter TIE_LAST = 0
)(
    input  logic                clk,
    input  logic                rst_n,

    input  logic                in_valid,       // a Dense 2 score is present
    input  logic [3:0]          in_idx,         // neuron index 0..NUM_OUT-1
    input  logic signed [31:0]  in_score,

    output logic [3:0]          digit,
    output logic                digit_valid     // one-cycle pulse
);

    logic signed [31:0] best_score;
    logic [3:0]         best_idx;
    logic               take;

    always_comb begin
        if (in_idx == 4'd0)
            take = 1'b1;                        // first score of an inference
        else if (TIE_LAST)
            take = (in_score >= best_score);
        else
            take = (in_score >  best_score);
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            digit_valid <= 1'b0;
        end else begin
            digit_valid <= 1'b0;
            if (in_valid) begin
                if (take) begin
                    best_score <= in_score;
                    best_idx   <= in_idx;
                end
                if (in_idx == NUM_OUT - 1) begin
                    digit       <= take ? in_idx : best_idx;
                    digit_valid <= 1'b1;
                end
            end
        end
    end

endmodule