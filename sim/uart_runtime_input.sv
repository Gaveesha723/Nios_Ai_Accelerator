`timescale 1ns/1ps
// Simulation-only replacement for the disabled RX model supplied by Quartus.
// Compiled into jtag_uart_0 AFTER the vendor compilation by our .do script.
// No generated source file or synthesizable UART/accelerator RTL is modified.
// The host queues one ASCII frame in uart_rx_frame.txt and toggles uart_submit.
// The unmodified UART register logic consumes bytes through fifo_rd as usual.
module altera_avalon_jtag_uart_sim_scfifo_r #(
    parameter FIFO_WIDTH = 8,
    parameter RD_WIDTHU = 6,
    parameter HEX_READ_DEPTH_STR = 64
) (
    input wire clk, fifo_rd, rst_n,
    output wire fifo_EF,
    output reg [FIFO_WIDTH-1:0] fifo_rdata,
    output wire rfifo_full,
    output wire [RD_WIDTHU-1:0] rfifo_used
);
    reg [7:0] host_bytes [0:1023];
    integer pending = 0, head = 0;
    integer fd, c, n;
    reg seen_submit = 0;
    wire [31:0] visible_count = pending >= HEX_READ_DEPTH_STR ?
                                HEX_READ_DEPTH_STR : pending;
    assign fifo_EF = pending == 0;
    assign rfifo_full = pending >= HEX_READ_DEPTH_STR;
    assign rfifo_used = visible_count[RD_WIDTHU-1:0];
    assign tb_cpu_accelerator.uart_rx_pending = pending;
    assign tb_cpu_accelerator.uart_loaded_toggle = seen_submit;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pending <= 0;
            head <= 0;
            fifo_rdata <= 0;
            seen_submit <= 0;
        end else if (tb_cpu_accelerator.uart_submit != seen_submit) begin
            if (pending != 0) $fatal(1, "Previous UART frame has not drained");
            fd = $fopen("uart_rx_frame.txt", "r");
            if (!fd) $fatal(1, "Cannot open runtime UART frame file");
            n = 0;
            c = $fgetc(fd);
            while (c != -1) begin
                if (n >= 1024) $fatal(1, "Runtime UART frame exceeds 1024 bytes");
                host_bytes[n] = c[7:0];
                n = n + 1;
                c = $fgetc(fd);
            end
            $fclose(fd);
            if (n == 0) $fatal(1, "Runtime UART frame is empty");
            head <= 0;
            pending <= n;
            seen_submit <= tb_cpu_accelerator.uart_submit;
        end else if (fifo_rd && pending != 0) begin
            // Normal (non-show-ahead) FIFO: output registers on the read edge.
            fifo_rdata <= host_bytes[head];
            head <= head + 1;
            pending <= pending - 1;
        end
    end
endmodule
