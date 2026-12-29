`timescale 1ns/1ps
// Direct Avalon RTL test. Actual CPU integration is tested by tb_cpu_accelerator.
module tb_accelerator;
    reg clk = 0;
    always #10 clk = ~clk;
    reg reset = 1;
    reg [5:0] avs_address = 0;
    reg avs_read = 0, avs_write = 0;
    reg [31:0] avs_writedata = 0;
    reg [3:0] avs_byteenable = 4'hf;
    wire [31:0] avs_readdata;
    wire avs_waitrequest;
    wire mon_valid;
    wire [7:0] mon_tag;
    wire [511:0] mon_pixels, mon_weights;
    wire [31:0] mon_sw_result;
    wire mon_bus_read, mon_bus_write;
    wire [5:0] mon_bus_address;
    wire [31:0] mon_bus_writedata, mon_bus_readdata;
    wire [3:0] mon_bus_byteenable;
    feeder_cpu_test dut(.*);

    reg [31:0] slice_words [0:73];
    integer weights [0:4735];
    reg [31:0] biases [0:127];
    reg [511:0] image_bus;
    integer hidden [0:63];
    integer expected_raw [0:73];
    integer expected_z [0:73];
    integer expected_digit;
    integer sent_count = 0, raw_count = 0, hidden_count = 0, score_count = 0;
    integer checks = 0;
    reg checking = 0;
    integer sample, neuron, lane, row, slice, byte_value, sum, seed = 29;
    reg [31:0] status, result;

    task write_word(input [5:0] address, input [31:0] value, input [3:0] enables);
        begin
            @(negedge clk);
            avs_address = address; avs_writedata = value;
            avs_byteenable = enables; avs_write = 1;
            @(negedge clk); avs_write = 0;
        end
    endtask
    task read_word(input [5:0] address, output [31:0] value);
        begin
            @(negedge clk); avs_address = address; avs_read = 1;
            #1; value = avs_readdata;
            @(negedge clk); avs_read = 0;
        end
    endtask

    always @(posedge clk) begin
        if (!reset && checking) begin
            if (mon_valid) begin
                if (sent_count >= 74) $fatal(1,"Too many operand transfers");
                if (mon_tag !== (sent_count < 64 ? sent_count : (128+sent_count-64)))
                    $fatal(1,"Operand tag mismatch row %0d",sent_count);
                for (integer j=0; j<64; j=j+1) begin
                    if ($signed(mon_weights[8*j +: 8]) != weights[sent_count*64+j])
                        $fatal(1,"Weight mismatch");
                    if (mon_pixels[8*j +: 8] !== (sent_count < 64 ?
                        image_bus[8*j +: 8] : hidden[j][7:0]))
                        $fatal(1,"Input mismatch row %0d lane %0d",sent_count,j);
                end
                sent_count = sent_count + 1;
            end
            if (dut.mac_out_valid) begin
                if (raw_count >= 74 || dut.mac_sum !== expected_raw[raw_count][21:0])
                    $fatal(1,"Raw dot product mismatch at %0d",raw_count);
                if (dut.mac_out_tag !== (raw_count < 64 ? raw_count : 128+raw_count-64))
                    $fatal(1,"MAC tag/data alignment mismatch");
                raw_count = raw_count + 1;
            end
            if (dut.hidden_wr_en) begin
                if (!dut.hidden_wr_ready || hidden_count >= 64)
                    $fatal(1,"Hidden feedback rejected or duplicated");
                if (dut.hidden_wr_idx !== hidden_count[5:0] ||
                    dut.hidden_wr_data !== hidden[hidden_count][7:0])
                    $fatal(1,"Hidden value mismatch at %0d",hidden_count);
                hidden_count = hidden_count + 1;
            end
            if (dut.score_valid) begin
                if (score_count >= 10 || dut.score_idx !== score_count[3:0] ||
                    dut.score !== expected_z[64+score_count])
                    $fatal(1,"Dense 2 score mismatch at %0d",score_count);
                score_count = score_count + 1;
            end
        end
    end

    initial begin
        $readmemh("feeder_bias.hex",biases);
        for (slice=0;slice<16;slice=slice+1) begin
            $readmemh($sformatf("feeder_rom_w_%0d.hex",slice),slice_words);
            for (row=0;row<74;row=row+1)
                for (lane=0;lane<4;lane=lane+1) begin
                    byte_value=(slice_words[row] >> (8*lane)) & 255;
                    weights[row*64+slice*4+lane]=byte_value<128 ? byte_value : byte_value-256;
                end
        end
        repeat(4) @(negedge clk);
        reset=0;
        read_word(3,result);
        if(result!==32'h46454544) $fatal(1,"Wrong peripheral ID");
        // Incomplete-image start must be rejected.
        write_word(0,6,15);
        write_word(16,0,15);
        write_word(0,1,15);
        read_word(1,status);
        if ((status & 32'h23)!==32'h20) $fatal(1,"Incomplete start not rejected");

        for (sample=0;sample<30;sample=sample+1) begin
            case (sample)
                0: image_bus = 0;
                1: image_bus = {64{8'hff}};
                2: begin
                    for(lane=0;lane<64;lane=lane+1) image_bus[8*lane +: 8]=lane;
                end
                3: image_bus = {32{16'hff00}};
                4: image_bus = 512'h0000000a0d040000000008100f0e000000000e02000a04000004070000090400000504000006050000060900000b020000000e0c0f0a00000000041010040000;
                5: image_bus = 512'h000000090d02000000000001100a0000000000001010000000000001101000000000000a100d00000000000c100c000000000010100a00000000010c10030000;
                6: image_bus = 512'h0003080b0f0e020000101010100d01000007050a10040000000000080f0000000000000a0b030100000000080d0a0d00000000060f100a00000000010f100300;
                7: image_bus = 512'h00050e1010090000000e0c0101070000000d0c040000000000030a100b000000000005100b00000000000d0d0004050000000f0c090f0d000000071010090000;
                8: image_bus = 512'h000008100000000000000c080000000000010f05000000000007101010100900000a08070c0e0200000e02020d040000000800080a0000000000000a00000000;
                9: image_bus = 512'h000004100e08000000010f02010e060000050b0000000100000808000004000000040f0c0e100400000001040210000000000300050c000000030c0e0c080000;
                10: image_bus = 512'h00040e100c010000000c0c080b0d010000090b040210040000000b101010070000000002081003000000000006100000000000000d0a00000000000a0d020000;
                11: image_bus = 512'h00000000040a00000000000007060000000104020f06040000000c100e0902000000010d020000000000070a0007010000040f04040e0000010e0c0d10060000;
                12: image_bus = 512'h0000010d0f0300000000040d030e00000000010f030c05000000000c0d0f020000020a10100100000004080a100500000000040e100800000000010d0d020000;
                13: image_bus = 512'h0000000a00000000000008060000000000030d010000000000070b0107060000000510101010030000030d0b100e0200000a08090e05000000070e0901000000;
                default: begin
                    for(lane=0;lane<64;lane=lane+1)
                        image_bus[8*lane +: 8]=$random(seed);
                end
            endcase
            for (neuron=0;neuron<64;neuron=neuron+1) begin
                sum=0;
                for(lane=0;lane<64;lane=lane+1)
                    sum=sum+image_bus[8*lane +: 8]*weights[neuron*64+lane];
                expected_raw[neuron]=sum;
                sum=sum+$signed(biases[neuron]);
                expected_z[neuron]=sum;
                hidden[neuron]=sum<=0 ? 0 : ((sum+32) >> 6);
                if(hidden[neuron]>255) hidden[neuron]=255;
            end
            expected_digit=0;
            for(neuron=0;neuron<10;neuron=neuron+1) begin
                sum=0;
                for(lane=0;lane<64;lane=lane+1)
                    sum=sum+hidden[lane]*weights[(64+neuron)*64+lane];
                expected_raw[64+neuron]=sum;
                expected_z[64+neuron]=sum+$signed(biases[64+neuron]);
                if(expected_z[64+neuron]>expected_z[64+expected_digit]) expected_digit=neuron;
            end
            write_word(0,6,15);
            for(lane=0;lane<16;lane=lane+1) begin
                if (sample==2) begin
                    // Four byte writes assemble one word, including valid-mask tracking.
                    for(row=0;row<4;row=row+1)
                        write_word(16+lane,image_bus[32*lane +: 32],1 << row);
                end else write_word(16+lane,image_bus[32*lane +: 32],15);
            end
            read_word(1,status);
            if ((status & 32'h23)!==2) $fatal(1,"Image not ready");
            sent_count=0;raw_count=0;hidden_count=0;score_count=0;checking=1;
            write_word(0,1,15);
            read_word(4,result);
            if (result[31]) $fatal(1,"Stale result-valid after START");
            if(sample==1) begin
                write_word(16,32'h12345678,15);
                read_word(1,status);
                if (!status[5]) $fatal(1,"Busy pixel write not rejected");
                write_word(0,2,15);
            end
            status=0;
            for(row=0;row<200 && !status[4];row=row+1) read_word(1,status);
            if (!status[4] || status[0] || status[5]) $fatal(1,"Incomplete inference/status error %h",status);
            read_word(4,result);
            if(result!==(32'h80000000 | expected_digit)) $fatal(1,"Wrong result %h",result);
            for(neuron=0;neuron<10;neuron=neuron+1) begin
                read_word(32+neuron,result);
                if(result!==expected_z[64+neuron]) $fatal(1,"CPU score read mismatch");
            end
            if(sent_count!=74 || raw_count!=74 || hidden_count!=64 || score_count!=10)
                $fatal(1,"Missing results");
            repeat(10) @(negedge clk);
            checking=0;
            checks=checks+1;
        end
        // Abort an active job, then check no delayed completion escapes reset.
        write_word(0,1,15);
        repeat(5) @(negedge clk);
        reset=1;
        repeat(4) @(negedge clk);
        reset=0;
        repeat(20) @(negedge clk);
        read_word(1,status);
        if(status!==0) $fatal(1,"Reset did not clear job");
        read_word(4,result);
        if(result!==0) $fatal(1,"Reset did not clear result");
        $display("PASS RTL: %0d complete images; all 2220 dot products, 1920 hidden values, 300 scores, tags and CPU readbacks match; protocol and reset checks passed.",checks);
        $finish;
    end
    initial begin #1000000; $fatal(1,"RTL timeout"); end
endmodule
