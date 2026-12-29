// ============================================================================
// tb_nios_ai_accel.sv - self-checking system testbench for the accelerator
// ----------------------------------------------------------------------------
// Drives the Avalon-MM slave exactly as the Nios V driver does:
//   write 16 image words -> write START+token -> poll STATUS -> read results
// and checks EVERY intermediate value (74 raw z sums, 64 hidden values) and
// the digit against golden_vectors.svh, which scripts/gen_accel_files.py
// computes with a bit-exact copy of predict_digit() from classifier.c
// ("raw equality first", Report 1 section 13).
//
// Also checks: INFO register, image read-back, byte enables, image writes
// and START ignored while busy, reset in the middle of a run, back-to-back runs.
//
// Questa (from the project root):   do sim_accel/run_accel_tb.do
//   or by hand in "MAC Accelerator":
//     vlog -sv Mult_stage.sv adder_tree.sv mac_line.sv model_rom.sv bias_act.sv \
//              hidden_buffer.sv post_mac.sv accel_core.sv nios_ai_accel.sv tb_nios_ai_accel.sv
//     vsim -c tb_nios_ai_accel -gP=64 -do "run -all; quit"
// Icarus (from "MAC Accelerator"):
//     iverilog -g2012 -Ptb_nios_ai_accel.P=64 -o tb_accel tb_nios_ai_accel.sv \
//        nios_ai_accel.sv accel_core.sv post_mac.sv hidden_buffer.sv bias_act.sv \
//        model_rom.sv mac_line.sv Mult_stage.sv adder_tree.sv && vvp tb_accel
// Last line is "TB PASS" or "TB FAIL".
// ============================================================================
`timescale 1ns/1ps

module tb_nios_ai_accel;

    parameter int P          = 64;
    parameter int PIPE_EVERY = 1;

    // register byte offsets (same as nios_ai_accel.sv / nios_ai_accel.h)
    localparam int R_IMAGE  = 'h000;
    localparam int R_CTRL   = 'h040;
    localparam int R_STATUS = 'h044;
    localparam int R_RESULT = 'h048;
    localparam int R_CYCLES = 'h04C;
    localparam int R_INFO   = 'h050;
    localparam int R_Z      = 'h200;
    localparam int R_HID    = 'h400;

    `include "golden_vectors.svh"

    // ------------------------------------------------------------------
    // Clock, reset, DUT
    // ------------------------------------------------------------------
    logic clk = 1'b0;
    always #10 clk = ~clk;                       // 50 MHz, same as the board

    logic        reset_n = 1'b0;
    logic [8:0]  address = '0;
    logic        read = 1'b0, write = 1'b0;
    logic [31:0] writedata = '0;
    logic [3:0]  byteenable = 4'hF;
    logic [31:0] readdata;

    nios_ai_accel #(.P(P), .PIPE_EVERY(PIPE_EVERY)) dut (
        .clk              (clk),
        .reset_n          (reset_n),
        .avs_s0_address   (address),
        .avs_s0_read      (read),
        .avs_s0_readdata  (readdata),
        .avs_s0_write     (write),
        .avs_s0_writedata (writedata),
        .avs_s0_byteenable(byteenable)
    );

    // ------------------------------------------------------------------
    // Avalon-MM master tasks (fixed read latency 2, like the hw.tcl says)
    // ------------------------------------------------------------------
    task automatic bus_write(input int byte_addr, input logic [31:0] data,
                             input logic [3:0] be = 4'hF);
        @(negedge clk);
        address    = 9'(byte_addr >> 2);
        writedata  = data;
        byteenable = be;
        write      = 1'b1;
        @(negedge clk);
        write      = 1'b0;
        byteenable = 4'hF;
    endtask

    task automatic bus_read(input int byte_addr, output logic [31:0] data);
        @(negedge clk);
        address = 9'(byte_addr >> 2);
        read    = 1'b1;
        @(posedge clk);                          // edge 1: read accepted
        @(negedge clk);
        read    = 1'b0;
        @(posedge clk);                          // edge 2: readdata registered
        #1 data = readdata;
    endtask

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------
    int errors = 0;
    int checks = 0;
    logic [7:0] token = 8'd0;

    task automatic check(input bit ok, input string what);
        checks++;
        if (!ok) begin
            errors++;
            if (errors <= 40) $display("  ERROR: %s", what);
        end
    endtask

    task automatic load_image(input logic [511:0] img);
        for (int k = 0; k < 16; k++)
            bus_write(R_IMAGE + 4 * k, img[32 * k +: 32]);
    endtask

    // START with a new token and poll until that token is reported done
    task automatic run_and_wait(output logic [3:0] digit, output logic [31:0] cyc);
        logic [31:0] st;
        int polls;
        token = token + 8'd1;
        bus_write(R_CTRL, {16'd0, token, 8'h01});
        polls = 0;
        do begin
            bus_read(R_STATUS, st);
            polls++;
        end while (!(st[1] && st[15:8] == token) && polls < 5000);
        if (polls >= 5000) begin
            $display("  ERROR: timeout waiting for token %0d (STATUS=%h)", token, st);
            errors++;
        end
        digit = st[19:16];
        bus_read(R_CYCLES, cyc);
    endtask

    // compare every intermediate value of vector v
    task automatic check_vector(input int v, input logic [3:0] digit, input logic [31:0] cyc);
        logic [31:0] d;
        int bad_z = 0, bad_h = 0;
        for (int k = 0; k < 74; k++) begin
            bus_read(R_Z + 4 * k, d);
            if ($signed(d) !== gv_z[v * 74 + k]) begin
                bad_z++;
                if (bad_z <= 3)
                    $display("  z[%0d] = %0d, expected %0d", k, $signed(d), gv_z[v * 74 + k]);
            end
        end
        for (int i = 0; i < 64; i++) begin
            bus_read(R_HID + 4 * i, d);
            if (d[7:0] !== gv_hid[v * 64 + i] || d[31:8] !== 24'd0) begin
                bad_h++;
                if (bad_h <= 3)
                    $display("  hidden[%0d] = %0d, expected %0d", i, d, gv_hid[v * 64 + i]);
            end
        end
        bus_read(R_RESULT, d);
        check(d[3:0] === gv_digit[v] && d[31:4] === 28'd0, $sformatf("RESULT register of vector %0d", v));
        check(digit === gv_digit[v], $sformatf("STATUS digit of vector %0d", v));
        check(bad_z == 0, $sformatf("%0d raw z mismatches in vector %0d", bad_z, v));
        check(bad_h == 0, $sformatf("%0d hidden mismatches in vector %0d", bad_h, v));
        $display("%s vector %2d  %-38s digit %0d (expected %0d)  %0d cycles",
                 (bad_z == 0 && bad_h == 0 && digit === gv_digit[v]) ? "PASS" : "FAIL",
                 v, gv_label[v], digit, gv_digit[v], cyc);
    endtask

    // ------------------------------------------------------------------
    // Test sequence
    // ------------------------------------------------------------------
    logic [31:0] d, cyc, cyc_first, st;
    logic [3:0]  dig;

    initial begin
        gv_load();
        $display("=== tb_nios_ai_accel: P = %0d, PIPE_EVERY = %0d, %0d golden vectors ===",
                 P, PIPE_EVERY, GV_N);

        repeat (5) @(posedge clk);
        reset_n = 1'b1;
        repeat (2) @(posedge clk);

        // --- 1. INFO and idle STATUS ------------------------------------
        bus_read(R_INFO, d);
        check(d === {16'h4E41, 8'(P), 8'h01}, $sformatf("INFO = %h", d));
        bus_read(R_STATUS, st);
        check(st[1:0] === 2'b00, $sformatf("STATUS after reset = %h", st));

        // --- 2. every golden vector, all intermediates ----------------------
        cyc_first = 0;
        for (int v = 0; v < GV_N; v++) begin
            load_image(gv_image[v]);
            run_and_wait(dig, cyc);
            if (v == 0) cyc_first = cyc;
            check(cyc == cyc_first, $sformatf("cycle count changed: %0d vs %0d", cyc, cyc_first));
            check_vector(v, dig, cyc);
        end

        // --- 3. image read-back + byte enables ------------------------------
        load_image(gv_image[0]);
        bus_write(R_IMAGE + 4, 32'hAABBCCDD, 4'b0101);      // bytes 0 and 2 only
        bus_read(R_IMAGE + 4, d);
        check(d === {gv_image[0][63:56], 8'hBB, gv_image[0][47:40], 8'hDD},
              $sformatf("byte-enable write: IMAGE[1] = %h", d));
        bus_read(R_IMAGE, d);
        check(d === gv_image[0][31:0], "IMAGE[0] read-back");

        // --- 4. image writes and a second START are ignored while busy ------
        load_image(gv_image[3]);
        token = token + 8'd1;
        bus_write(R_CTRL, {16'd0, token, 8'h01});
        bus_write(R_IMAGE, 32'hFFFF_FFFF);                     // must be ignored
        bus_write(R_CTRL, {16'd0, token + 8'd50, 8'h01});      // must be ignored
        bus_read(R_STATUS, st);
        check(st[0] === 1'b1, "BUSY set during a run");
        check(st[1] === 1'b0, "DONE cleared by START");
        do bus_read(R_STATUS, st); while (!st[1]);
        check(st[15:8] === token, $sformatf("token after ignored START = %0d, expected %0d", st[15:8], token));
        bus_read(R_IMAGE, d);
        check(d === gv_image[3][31:0], "IMAGE write while busy was ignored");
        bus_read(R_CYCLES, cyc);
        check_vector(3, st[19:16], cyc);
        repeat (200) @(posedge clk);
        bus_read(R_STATUS, st);
        check(st[1:0] === 2'b10, "no second run was started");

        // --- 5. reset in the middle of a run, then a clean run -------------
        load_image(gv_image[5]);
        bus_write(R_CTRL, {16'd0, 8'd99, 8'h01});
        repeat (30) @(posedge clk);
        reset_n = 1'b0;
        repeat (3) @(posedge clk);
        reset_n = 1'b1;
        bus_read(R_STATUS, st);
        check(st[1:0] === 2'b00, "STATUS after mid-run reset");
        token = 8'd0;
        load_image(gv_image[7]);
        run_and_wait(dig, cyc);
        check_vector(7, dig, cyc);

        // --- 6. back-to-back runs without reading results in between -------
        for (int v = 10; v < 13; v++) begin
            load_image(gv_image[v]);
            run_and_wait(dig, cyc);
            check(dig === gv_digit[v], $sformatf("back-to-back vector %0d digit", v));
        end

        $display("--------------------------------------------------------------");
        $display("P = %0d: %0d clocks per inference (START to DONE), %0d checks, %0d errors",
                 P, cyc_first, checks, errors);
        if (errors == 0) $display("TB PASS");
        else             $display("TB FAIL");
        $finish;
    end

    // watchdog
    initial begin
        #50ms;
        $display("TB FAIL: watchdog timeout");
        $finish;
    end

endmodule
