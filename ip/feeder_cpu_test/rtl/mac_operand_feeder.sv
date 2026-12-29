// Data supplier for mac_line(P=64,TAG_W=8); contains NO arithmetic pipeline.
// Dense 1 -> wait for all activated hidden writes -> Dense 2 -> wait result_done.
// All ports share clk. Synchronous active-low reset aborts the current job.
module mac_operand_feeder #(
    parameter ROM_DIR = "rom_hex"
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         start,           // one clock pulse, only accepted when idle/loaded
    input  wire         clear_pixels,    // invalidate image while idle
    input  wire         clear_error,
    input  wire         pixel_wr_en,
    input  wire [3:0]   pixel_wr_idx,
    input  wire [31:0]  pixel_wr_data,
    input  wire [3:0]   pixel_wr_byteenable,
    output wire         pixel_wr_ready,
    output wire         pixels_ready,
    // Later bias/activation stage supplies these 64 unsigned hidden bytes.
    input  wire         hidden_wr_en,
    input  wire [5:0]   hidden_wr_idx,
    input  wire [7:0]   hidden_wr_data,
    output wire         hidden_wr_ready,
    output wire         hidden_ready,
    // Later score/argmax stage pulses after the complete inference is finished.
    input  wire         result_done,
    output wire         busy,
    output reg          done,            // one-cycle COMPLETE-INFERENCE pulse
    output reg          feed_done,       // one-cycle pulse after last Dense 2 input accepted
    output reg          error,           // sticky protocol error; rejected commands do not write
    output wire [2:0]   state_debug,
    output reg          mac_in_valid,
    output reg [7:0]    mac_in_tag,
    output wire [511:0] mac_x_vec,
    output wire [511:0] mac_w_vec
);
    localparam IDLE=3'd0, FEED_L1=3'd1, WAIT_HIDDEN=3'd2,
               FEED_L2=3'd3, DRAIN_FEED=3'd4, WAIT_RESULT=3'd5;
    reg [2:0] state;
    reg [6:0] row;
    reg layer_d;
    wire issuing = (state == FEED_L1) || (state == FEED_L2);
    // Keep unused addresses within the physical ROM's bounds.
    wire [6:0] rom_addr = issuing ? row : 7'd0;
    wire [511:0] pixel_bus;
    wire [511:0] hidden_bus;
    reg [7:0] hidden [0:63];
    reg [63:0] hidden_valid;
    wire start_ok = start && (state == IDLE) && pixels_ready &&
                    !pixel_wr_en && !clear_pixels;
    wire clear_ok = clear_pixels && (state == IDLE) && !start && !pixel_wr_en;
    assign busy = (state != IDLE);
    assign state_debug = state;
    assign pixel_wr_ready = rst_n && (state == IDLE) && !start && !clear_pixels;
    assign hidden_wr_ready = rst_n &&
        ((state == FEED_L1) || (state == WAIT_HIDDEN)) && !hidden_valid[hidden_wr_idx];
    assign hidden_ready = &hidden_valid;
    input_buffer u_pixels (
        .clk(clk), .rst_n(rst_n), .clear_valid(clear_ok),
        .wr_en(pixel_wr_en && pixel_wr_ready), .wr_idx(pixel_wr_idx),
        .wr_data(pixel_wr_data), .wr_byteenable(pixel_wr_byteenable),
        .pixel_bus(pixel_bus), .loaded(pixels_ready)
    );
    genvar i;
    generate for (i = 0; i < 64; i = i + 1) begin : pack_hidden
        assign hidden_bus[8*i +: 8] = hidden[i];
    end endgenerate
    weight_rom_64 #(.ROM_DIR(ROM_DIR)) u_weights (
        .clk(clk), .addr(rom_addr), .w_vec(mac_w_vec));
    assign mac_x_vec = layer_d ? hidden_bus : pixel_bus;

    always @(posedge clk) begin
        if (!rst_n) begin
            state <= IDLE;
            row <= 0;
            layer_d <= 0;
            mac_in_valid <= 0;
            mac_in_tag <= 0;
            hidden_valid <= 0;
            done <= 0;
            feed_done <= 0;
            error <= 0;
        end else begin
            done <= 0;
            feed_done <= 0;
            // These registers and the synchronous ROM update on the SAME edge.
            // The MAC consumes their aligned values on the following edge.
            mac_in_valid <= issuing;
            if (issuing) begin
                layer_d <= (state == FEED_L2);
                // Rows 64..73 have low six bits 0..9.
                mac_in_tag <= {(state == FEED_L2), 1'b0, row[5:0]};
            end
            if (clear_error) error <= 0;
            if ((start && !start_ok) || (clear_pixels && !clear_ok) ||
                (pixel_wr_en && !pixel_wr_ready) ||
                (hidden_wr_en && !hidden_wr_ready) ||
                (result_done && state != WAIT_RESULT)) error <= 1;

            if (hidden_wr_en && hidden_wr_ready) begin
                hidden[hidden_wr_idx] <= hidden_wr_data;
                hidden_valid[hidden_wr_idx] <= 1'b1;
            end
            case (state)
                IDLE: if (start_ok) begin
                    hidden_valid <= 0;
                    row <= 0;
                    state <= FEED_L1;
                end
                FEED_L1: if (row == 63) state <= WAIT_HIDDEN;
                         else row <= row + 1'b1;
                WAIT_HIDDEN: if (hidden_ready && !mac_in_valid) begin
                    row <= 64;
                    state <= FEED_L2;
                end
                FEED_L2: if (row == 73) state <= DRAIN_FEED;
                         else row <= row + 1'b1;
                DRAIN_FEED: begin
                    // mac_in_valid/tag still describe row 73 at this edge.
                    feed_done <= 1;
                    state <= WAIT_RESULT;
                end
                WAIT_RESULT: if (result_done) begin
                    done <= 1;
                    state <= IDLE;
                end
                default: begin state <= IDLE; error <= 1; end
            endcase
        end
    end
endmodule
