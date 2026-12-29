// Optional zero-wait-state, word-addressed Avalon-MM style register wrapper.
// Complete classifier result registers/argmax are intentionally not implemented.
// Single clock; read response is combinational (readLatency=0).
module mac_feeder_mmio #(parameter ROM_DIR = "rom_hex") (
    input wire clk, rst_n,
    input wire [5:0] avs_address,
    input wire avs_write, avs_read,
    input wire [31:0] avs_writedata,
    input wire [3:0] avs_byteenable,
    output reg [31:0] avs_readdata,
    output wire avs_waitrequest,
    output wire start_accepted,
    input wire hidden_wr_en,
    input wire [5:0] hidden_wr_idx,
    input wire [7:0] hidden_wr_data,
    output wire hidden_wr_ready,
    input wire result_done,
    output wire mac_in_valid,
    output wire [7:0] mac_in_tag,
    output wire [511:0] mac_x_vec, mac_w_vec
);
    // Byte offsets: CONTROL=0x00, STATUS=0x04, PIXELS=0x40..0x7c.
    wire control_write = avs_write && (avs_address == 0) && avs_byteenable[0];
    wire start = control_write && avs_writedata[0];
    wire clear_flags = control_write && avs_writedata[1];
    wire clear_pixels = control_write && avs_writedata[2];
    wire image_write = avs_write && (avs_address >= 16) && (avs_address <= 31);
    wire busy, pixels_ready, hidden_ready, done_pulse, feed_pulse, error;
    wire [2:0] state_debug;
    reg done_sticky, feed_sticky;
    wire [31:0] status_word = {21'b0, state_debug, 2'b0, error, done_sticky,
                               feed_sticky, hidden_ready, pixels_ready, busy};
    assign start_accepted = start && !busy && pixels_ready && !clear_pixels;
    assign avs_waitrequest = 1'b0;
    always @* begin
        avs_readdata = 0;
        if (avs_read && avs_address == 1) avs_readdata = status_word;
    end
    always @(posedge clk) begin
        if (!rst_n) begin done_sticky <= 0; feed_sticky <= 0; end
        else begin
            if (clear_flags || (start && !busy && pixels_ready && !clear_pixels)) begin
                done_sticky <= 0; feed_sticky <= 0;
            end else begin
                if (done_pulse) done_sticky <= 1;
                if (feed_pulse) feed_sticky <= 1;
            end
        end
    end
    mac_operand_feeder #(.ROM_DIR(ROM_DIR)) u_feeder (
        .clk(clk), .rst_n(rst_n), .start(start), .clear_pixels(clear_pixels),
        .clear_error(clear_flags), .pixel_wr_en(image_write),
        .pixel_wr_idx(avs_address[3:0]), .pixel_wr_data(avs_writedata),
        .pixel_wr_byteenable(avs_byteenable), .pixel_wr_ready(),
        .pixels_ready(pixels_ready), .hidden_wr_en(hidden_wr_en),
        .hidden_wr_idx(hidden_wr_idx), .hidden_wr_data(hidden_wr_data),
        .hidden_wr_ready(hidden_wr_ready), .hidden_ready(hidden_ready),
        .result_done(result_done), .busy(busy), .done(done_pulse),
        .feed_done(feed_pulse), .error(error), .state_debug(state_debug),
        .mac_in_valid(mac_in_valid), .mac_in_tag(mac_in_tag),
        .mac_x_vec(mac_x_vec), .mac_w_vec(mac_w_vec)
    );
endmodule
