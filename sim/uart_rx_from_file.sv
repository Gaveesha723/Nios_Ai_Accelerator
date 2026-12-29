// Simulation-only replacement for the receive stub shipped with this project.
// Compile AFTER the generated files into the Questa library jtag_uart_0.
// Do not add this file to the Quartus synthesis project.
`timescale 1ns/1ps
module altera_avalon_jtag_uart_sim_scfifo_r #(
    parameter FIFO_WIDTH = 8,
    parameter RD_WIDTHU = 6,
    parameter HEX_READ_DEPTH_STR = 64
) (
    input wire clk,
    input wire fifo_rd,
    input wire rst_n,
    output wire fifo_EF,
    output reg [FIFO_WIDTH-1:0] fifo_rdata,
    output wire rfifo_full,
    output wire [RD_WIDTHU-1:0] rfifo_used
);
    localparam integer DEPTH = HEX_READ_DEPTH_STR;
    localparam integer MAX_BYTES = 65536;
    reg [7:0] stimulus [0:MAX_BYTES-1];
    reg [FIFO_WIDTH-1:0] queue_mem [0:DEPTH-1];
    integer length = 0;
    integer next_byte = 0;
    integer read_ptr = 0;
    integer write_ptr = 0;
    integer count = 0;
    integer fd;
    integer ch;
    reg consumed_reported = 0;

    wire take = fifo_rd && (count > 0);
    // A read can free a slot on the same clock edge as a new arrival.
    wire put_byte = (next_byte < length) && ((count < DEPTH) || take);

    assign fifo_EF = (count == 0);
    assign rfifo_full = (count == DEPTH);
    // Just like scfifo, the separate full flag distinguishes full from empty
    // when a power-of-two depth wraps the used-count field to zero.
    assign rfifo_used = count;

    initial begin
        fifo_rdata = 0;
        if (FIFO_WIDTH != 8 || DEPTH < 2 || DEPTH > (2**RD_WIDTHU))
            $fatal(1, "Unsupported UART FIFO parameters");
        fd = $fopen("digit_input.txt", "r");
        if (fd == 0)
            $fatal(1, "Cannot open digit_input.txt in the simulation working directory");
        ch = $fgetc(fd);
        while (ch != -1) begin
            if (length >= MAX_BYTES-1)
                $fatal(1, "digit_input.txt is too large");
            stimulus[length] = ch[7:0];
            length = length + 1;
            ch = $fgetc(fd);
        end
        $fclose(fd);
        if (length == 0)
            $fatal(1, "digit_input.txt is empty");
        // getchar-based parsers need a delimiter after the final number.
        if (stimulus[length-1] != 8'h0a) begin
            stimulus[length] = 8'h0a;
            length = length + 1;
        end
        $display("[UART RX] Loaded %0d ASCII bytes from digit_input.txt", length);
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            read_ptr <= 0;
            write_ptr <= 0;
            count <= 0;
            next_byte <= 0;
            fifo_rdata <= 0;
            consumed_reported <= 0;
        end else begin
            // Non-showahead FIFO: the requested byte appears after this edge,
            // matching the real FIFO's registered read output.
            if (take) begin
                fifo_rdata <= queue_mem[read_ptr];
                read_ptr <= (read_ptr == DEPTH-1) ? 0 : read_ptr+1;
            end
            if (put_byte) begin
                queue_mem[write_ptr] <= stimulus[next_byte];
                write_ptr <= (write_ptr == DEPTH-1) ? 0 : write_ptr+1;
                next_byte <= next_byte+1;
            end
            case ({put_byte,take})
                2'b10: count <= count+1;
                2'b01: count <= count-1;
                default: count <= count;
            endcase
            if (!consumed_reported && next_byte == length && count == 0) begin
                $display("[UART RX] CPU-side reader has consumed all stimulus bytes");
                consumed_reported <= 1;
            end
        end
    end
endmodule
