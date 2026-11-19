module Nios_Ai_top (
    input logic       CLOCK_50,
    input logic [0:0] KEY
);

    niosv_system u_niosv_system (
        .clk_clk       (CLOCK_50),
        .reset_reset_n (KEY[0])
    );

endmodule