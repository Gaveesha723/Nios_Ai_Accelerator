// 64 unsigned bytes, all visible simultaneously. Synchronous active-low reset.
module input_buffer (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         clear_valid,
    input  wire         wr_en,       // already accepted by the owner
    input  wire [3:0]   wr_idx,      // word index, NOT a byte address
    input  wire [31:0]  wr_data,    // 4 bytes of pixel data to write
    input  wire [3:0]   wr_byteenable, // which bytes of the word to write
    output wire [511:0] pixel_bus,
    output wire         loaded
);
    reg [7:0] pixels [0:63];
    reg [63:0] byte_valid;
    integer b;
    always @(posedge clk) begin
        if (!rst_n || clear_valid) byte_valid <= 64'b0; // Clear all valid bits on reset or when requested.
        else if (wr_en) begin // Write the 4 bytes of the word to the correct pixel indices, if enabled by the byteenable.
            for (b = 0; b < 4; b = b + 1) begin // In 1 clock cycle, we can write 4 bytes (1 word) at a time.
                if (wr_byteenable[b]) begin
                    pixels[4*wr_idx+b] <= wr_data[8*b +: 8]; // Write the byte to the correct pixel index.
                    byte_valid[4*wr_idx+b] <= 1'b1; // Mark this byte as valid.
                end
            end
        end
    end
    genvar i;
    generate for (i = 0; i < 64; i = i + 1) begin : pack
        assign pixel_bus[8*i +: 8] = pixels[i]; // Holds all the pixel values (64*8 = 512 bits), even if not valid yet.
    end endgenerate
    assign loaded = &byte_valid; // All 64 bytes have been written and are valid.
endmodule
