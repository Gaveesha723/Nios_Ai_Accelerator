// Sixteen parallel 74 x 32 ROMs: one complete neuron row per read.
module weight_rom_64 #(parameter ROM_DIR = "rom_hex") (
    input wire clk,
    input wire [6:0] addr,
    output wire [511:0] w_vec
);
    weight_rom_slice #(.HEXFILE({ROM_DIR, "/feeder_rom_w_0.hex"})) s0 (
        .clk(clk), .addr(addr), .q(w_vec[0 +: 32]));
    weight_rom_slice #(.HEXFILE({ROM_DIR, "/feeder_rom_w_1.hex"})) s1 (
        .clk(clk), .addr(addr), .q(w_vec[32 +: 32]));
    weight_rom_slice #(.HEXFILE({ROM_DIR, "/feeder_rom_w_2.hex"})) s2 (
        .clk(clk), .addr(addr), .q(w_vec[64 +: 32]));
    weight_rom_slice #(.HEXFILE({ROM_DIR, "/feeder_rom_w_3.hex"})) s3 (
        .clk(clk), .addr(addr), .q(w_vec[96 +: 32]));
    weight_rom_slice #(.HEXFILE({ROM_DIR, "/feeder_rom_w_4.hex"})) s4 (
        .clk(clk), .addr(addr), .q(w_vec[128 +: 32]));
    weight_rom_slice #(.HEXFILE({ROM_DIR, "/feeder_rom_w_5.hex"})) s5 (
        .clk(clk), .addr(addr), .q(w_vec[160 +: 32]));
    weight_rom_slice #(.HEXFILE({ROM_DIR, "/feeder_rom_w_6.hex"})) s6 (
        .clk(clk), .addr(addr), .q(w_vec[192 +: 32]));
    weight_rom_slice #(.HEXFILE({ROM_DIR, "/feeder_rom_w_7.hex"})) s7 (
        .clk(clk), .addr(addr), .q(w_vec[224 +: 32]));
    weight_rom_slice #(.HEXFILE({ROM_DIR, "/feeder_rom_w_8.hex"})) s8 (
        .clk(clk), .addr(addr), .q(w_vec[256 +: 32]));
    weight_rom_slice #(.HEXFILE({ROM_DIR, "/feeder_rom_w_9.hex"})) s9 (
        .clk(clk), .addr(addr), .q(w_vec[288 +: 32]));
    weight_rom_slice #(.HEXFILE({ROM_DIR, "/feeder_rom_w_10.hex"})) s10 (
        .clk(clk), .addr(addr), .q(w_vec[320 +: 32]));
    weight_rom_slice #(.HEXFILE({ROM_DIR, "/feeder_rom_w_11.hex"})) s11 (
        .clk(clk), .addr(addr), .q(w_vec[352 +: 32]));
    weight_rom_slice #(.HEXFILE({ROM_DIR, "/feeder_rom_w_12.hex"})) s12 (
        .clk(clk), .addr(addr), .q(w_vec[384 +: 32]));
    weight_rom_slice #(.HEXFILE({ROM_DIR, "/feeder_rom_w_13.hex"})) s13 (
        .clk(clk), .addr(addr), .q(w_vec[416 +: 32]));
    weight_rom_slice #(.HEXFILE({ROM_DIR, "/feeder_rom_w_14.hex"})) s14 (
        .clk(clk), .addr(addr), .q(w_vec[448 +: 32]));
    weight_rom_slice #(.HEXFILE({ROM_DIR, "/feeder_rom_w_15.hex"})) s15 (
        .clk(clk), .addr(addr), .q(w_vec[480 +: 32]));
endmodule
