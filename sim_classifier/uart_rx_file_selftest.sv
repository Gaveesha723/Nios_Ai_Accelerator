// Optional receive-model test; no Nios V system or FPGA libraries required.
`timescale 1ns/1ps
module uart_rx_file_selftest;
    reg clk = 0;
    reg rst_n = 0;
    reg fifo_rd = 0;
    wire fifo_EF, rfifo_full;
    wire [7:0] fifo_rdata;
    wire [5:0] rfifo_used;
    reg [7:0] expected [0:65535];
    reg [7:0] last_data;
    integer n = 0;
    integer fd, ch, i;
    always #10 clk = ~clk;
    altera_avalon_jtag_uart_sim_scfifo_r dut (.*);

    task automatic read_and_check(input integer index);
        begin
            while (fifo_EF) @(negedge clk);
            fifo_rd = 1;
            @(posedge clk);
            #1;
            if (fifo_rdata !== expected[index])
                $fatal(1, "Byte %0d: got %0h, expected %0h", index, fifo_rdata, expected[index]);
            @(negedge clk);
            fifo_rd = 0;
        end
    endtask

    initial begin
        fd = $fopen("digit_input.txt", "r");
        if (!fd) $fatal(1, "Missing input file");
        ch = $fgetc(fd);
        while (ch != -1) begin
            expected[n] = ch[7:0];
            n = n+1;
            ch = $fgetc(fd);
        end
        $fclose(fd);
        if (n < 80) $fatal(1, "Use the supplied full matrix for this self-test");
        if (expected[n-1] != 8'h0a) begin
            expected[n] = 8'h0a;
            n = n+1;
        end
        repeat (3) @(negedge clk);
        rst_n = 1;
        repeat (80) @(negedge clk);
        if (!rfifo_full || fifo_EF || rfifo_used !== 0)
            $fatal(1, "FIFO must hold 64 bytes and stop accepting more until a read");
        for (i=0; i<10; i=i+1) read_and_check(i);

        // A reset in the middle of an image must replay it from byte zero.
        rst_n = 0;
        repeat (3) @(negedge clk);
        if (!fifo_EF) $fatal(1, "Reset did not empty the FIFO");
        rst_n = 1;
        for (i=0; i<n; i=i+1) begin
            read_and_check(i);
            if (i % 7 == 0) repeat (4) @(negedge clk);
        end
        repeat (3) @(negedge clk);
        if (!fifo_EF || rfifo_full || rfifo_used !== 0)
            $fatal(1, "FIFO not empty after all bytes were consumed");
        last_data = fifo_rdata;
        fifo_rd = 1;
        repeat (3) @(negedge clk);
        if (fifo_rdata !== last_data || !fifo_EF)
            $fatal(1, "Reading an empty FIFO changed its state");
        fifo_rd = 0;
        $display("PASS: %0d bytes in order; full-buffer stall, reset/replay and empty reads checked", n);
        $finish;
    end
    initial begin
        #1000000;
        $fatal(1, "Receive self-test timed out");
    end
endmodule
