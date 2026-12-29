// Argmax logic from the supplied hidden_buffer.sv.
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