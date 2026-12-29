// 64 unsigned bytes, all visible simultaneously. Synchronous active-low reset.
module input_buffer (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         clear_valid,
    input  wire         wr_en,       // already accepted by the owner
    input  wire [3:0]   wr_idx,      // word index, NOT a byte address
    input  wire [31:0]  wr_data,
    input  wire [3:0]   wr_byteenable,
    output wire [511:0] pixel_bus,
    output wire         loaded
);
    reg [7:0] pixels [0:63];
    reg [63:0] byte_valid;
    integer b;
    always @(posedge clk) begin
        if (!rst_n || clear_valid) byte_valid <= 64'b0;
        else if (wr_en) begin
            for (b = 0; b < 4; b = b + 1) begin
                if (wr_byteenable[b]) begin
                    pixels[4*wr_idx+b] <= wr_data[8*b +: 8];
                    byte_valid[4*wr_idx+b] <= 1'b1;
                end
            end
        end
    end
    genvar i;
    generate for (i = 0; i < 64; i = i + 1) begin : pack
        assign pixel_bus[8*i +: 8] = pixels[i];
    end endgenerate
    assign loaded = &byte_valid;
endmodule
