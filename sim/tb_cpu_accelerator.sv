`timescale 1ns/1ps
module tb_cpu_accelerator;
    reg clk = 0;
    always #10 clk = ~clk;
    reg rst_n = 0;
    wire mac_valid;
    wire [7:0] mac_tag;
    wire [511:0] pixels, weights;
    wire [31:0] sw_result;
    wire bus_read, bus_write;
    wire [5:0] bus_address;
    wire [31:0] bus_writedata, bus_readdata;
    wire [3:0] bus_byteenable;

    // Per-image status used by the file-input Questa runner.
    reg cpu_ready = 0, inference_active = 0;
    reg test_failed = 0;
    integer completed_images = 0, rejected_images = 0;
    reg [3:0] predicted_digit = 0;
    integer transfers = 0, pixel_writes = 0, result_reads = 0;
    reg [15:0] pixel_mask = 0;
    reg reading_result = 0;
    reg [511:0] loaded_pixels;
    reg [3:0] read_digit = 0;

    task automatic monitor_fail(input string reason);
        begin
            test_failed = 1;
            $fatal(1, "%s | ready=%b active=%b report=%08h byteenable=%h transfers=%0d pixel_writes=%0d pixel_mask=%04h addr=%0d wdata=%08h rdata=%08h",
                reason, cpu_ready, inference_active, sw_result, bus_byteenable,
                transfers, pixel_writes, pixel_mask, bus_address,
                bus_writedata, bus_readdata);
        end
    endtask

    niosv_system dut (
        .clk_clk(clk), .reset_reset_n(rst_n),
        .debug_mac_valid(mac_valid), .debug_mac_tag(mac_tag),
        .debug_pixels(pixels), .debug_weights(weights),
        .debug_sw_result(sw_result),
        .debug_bus_read(bus_read), .debug_bus_write(bus_write),
        .debug_bus_address(bus_address), .debug_bus_writedata(bus_writedata),
        .debug_bus_readdata(bus_readdata), .debug_bus_byteenable(bus_byteenable)
    );
    initial begin repeat(10) @(negedge clk); rst_n = 1; end
    // No idle timeout or $finish: the CPU may wait indefinitely for user input.
    always @(posedge clk) begin
        if (!rst_n) begin
            cpu_ready = 0;
            test_failed = 0;
            inference_active = 0;
            completed_images = 0;
            rejected_images = 0;
            transfers = 0;
            pixel_writes = 0;
            result_reads = 0;
            pixel_mask = 0;
            reading_result = 0;
        end else if (!test_failed) begin
            if (bus_write && bus_address == 2) begin
                case (bus_writedata)
                    32'h52445900: cpu_ready = 1;
                    32'h42555359: begin
                        if (inference_active) monitor_fail("Overlapping CPU requests");
                        inference_active = 1;
                        transfers = 0;
                        pixel_writes = 0;
                        result_reads = 0;
                        pixel_mask = 0;
                    end
                    32'h42414400: rejected_images = rejected_images + 1;
                    default: begin
                        if (bus_writedata[31:8] == 24'h444f4e) begin
                            if (!inference_active || transfers != 74 ||
                                pixel_writes != 16 || pixel_mask != 16'hffff ||
                                result_reads != 1 || bus_writedata[7:0] > 9 ||
                                bus_writedata[3:0] !== read_digit)
                                monitor_fail("Incomplete or inconsistent CPU inference");
                            predicted_digit = bus_writedata[3:0];
                            completed_images = completed_images + 1;
                            inference_active = 0;
                        end else if (bus_writedata[31:28] == 4'he)
                            monitor_fail($sformatf("CPU runtime error: %h",bus_writedata));
                    end
                endcase
            end
            if (bus_write && bus_address >= 16 && bus_address <= 31) begin
                if (!inference_active || bus_byteenable !== 4'hf)
                    monitor_fail("Unexpected CPU pixel write: BUSY marker missing or byteenable is not F");
                loaded_pixels[32*(bus_address-16) +: 32] = bus_writedata;
                pixel_mask[bus_address-16] = 1;
                pixel_writes = pixel_writes + 1;
            end
            if (mac_valid) begin
                if (!inference_active || transfers >= 74 || pixel_mask != 16'hffff)
                    monitor_fail("Unexpected MAC operand transfer");
                if (mac_tag !== (transfers < 64 ? transfers : 128+transfers-64))
                    monitor_fail("Feeder tag mismatch");
                if (transfers < 64 && pixels !== loaded_pixels)
                    monitor_fail("CPU image differs from MAC image");
                transfers = transfers + 1;
            end
            if (bus_read && bus_address == 4 && !reading_result) begin
                if (!inference_active || bus_readdata[31] !== 1'b1 || bus_readdata[3:0] > 9)
                    monitor_fail("CPU read an invalid prediction");
                read_digit = bus_readdata[3:0];
                result_reads = result_reads + 1;
            end
            reading_result = bus_read && bus_address == 4;
        end
    end
endmodule
