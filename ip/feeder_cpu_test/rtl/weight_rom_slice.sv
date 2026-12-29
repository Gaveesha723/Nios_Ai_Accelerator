// One synchronous 74 x 32 ROM. No reset on the memory or output register.
module weight_rom_slice #(
    parameter HEXFILE = "rom_hex/rom_w_0.hex"
) (
    input  wire        clk,
    input  wire [6:0]  addr,
    output reg [31:0]  q
);
    (* romstyle = "M9K" *) reg [31:0] mem [0:73];
    initial $readmemh(HEXFILE, mem);
    always @(posedge clk) q <= mem[addr];
endmodule
