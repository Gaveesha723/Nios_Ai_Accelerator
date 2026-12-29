// ============================================================================
// nios_ai_accel.sv - Avalon-MM slave wrapper around accel_core
//                    (top level of the Platform Designer component)
// ----------------------------------------------------------------------------
// Register map (byte offsets from the component's base address; the Nios V
// system places it at 0x8000_1000, inside the uncached peripheral region):
//
//   0x000-0x03C  IMAGE[0..15]  RW  64 pixels, 4 per word, little-endian:
//                                  pixel 4k+j is byte j of IMAGE[k].
//                                  Writes are ignored while BUSY.
//   0x040        CTRL          W   bit 0 = START (ignored while BUSY)
//                                  bits [15:8] = TOKEN, echoed in STATUS when
//                                  this run finishes
//   0x044        STATUS        R   bit 0      BUSY
//                                  bit 1      DONE (cleared by START)
//                                  bits 15:8  TOKEN of the last finished run
//                                  bits 19:16 predicted DIGIT
//   0x048        RESULT        R   bits 3:0   predicted DIGIT
//   0x04C        CYCLES        R   clocks from START to DONE of the last run
//   0x050        INFO          R   0x4E41_PP_01: 'NA' magic, PP = lanes (P),
//                                  01 = register map version
//   0x200-0x324  Z[0..73]      R   raw z = sum + bias (signed 32 bit)
//                                  Z[n] at 0x200 + 4n : Dense 1 neuron n
//                                  Z[64+k] = 0x300 + 4k : Dense 2 score k
//   0x400-0x4FC  HIDDEN[0..63] R   hidden value i (uint8) at 0x400 + 4i
//
// Why the TOKEN: the CPU's AXI data port may reorder a read after an earlier
// write.  Polling "DONE" alone could then see DONE = 1 from the PREVIOUS
// image.  Polling until STATUS.TOKEN equals the token written with START
// is safe whatever the ordering.  The driver (nios_ai_accel.h) does this.
//
// Avalon timing: fixed read latency 2 (no waitrequest), so the Z memory can
// be read straight from its M9K block; writes take one clock.
// ============================================================================

module nios_ai_accel #(
    parameter int P          = 64,
    parameter int PIPE_EVERY = 1
)(
    input  logic        clk,
    input  logic        reset_n,

    // Avalon-MM slave "s0" (word addressing, 2 KB span)
    input  logic [8:0]  avs_s0_address,
    input  logic        avs_s0_read,
    output logic [31:0] avs_s0_readdata,
    input  logic        avs_s0_write,
    input  logic [31:0] avs_s0_writedata,
    input  logic [3:0]  avs_s0_byteenable
);

    localparam logic [6:0] A_CTRL   = 7'd16;    // 0x040
    localparam logic [6:0] A_STATUS = 7'd17;    // 0x044
    localparam logic [6:0] A_RESULT = 7'd18;    // 0x048
    localparam logic [6:0] A_CYCLES = 7'd19;    // 0x04C
    localparam logic [6:0] A_INFO   = 7'd20;    // 0x050
    localparam logic [7:0]  P_BYTE    = P;
    localparam logic [31:0] INFO_WORD = {16'h4E41, P_BYTE, 8'h01};

    // ------------------------------------------------------------------
    // Address decode
    // ------------------------------------------------------------------
    logic is_reg, is_z, is_hid;
    assign is_reg = (avs_s0_address[8:7] == 2'b00);      // 0x000-0x1FC
    assign is_z   = (avs_s0_address[8:7] == 2'b01);      // 0x200-0x3FC
    assign is_hid =  avs_s0_address[8];                  // 0x400-0x7FC

    // ------------------------------------------------------------------
    // Core
    // ------------------------------------------------------------------
    logic               core_busy, core_done;
    logic [3:0]         core_digit;
    logic [31:0]        img_w [0:15];         // IMAGE[0..15]
    logic [511:0]       image;                // the same bits, flattened for the core
    logic signed [31:0] dbg_z;
    logic [7:0]         dbg_hid;
    logic               start;

    assign start = avs_s0_write && is_reg && (avs_s0_address[6:0] == A_CTRL)
                   && avs_s0_byteenable[0] && avs_s0_writedata[0] && !core_busy;

    generate
        for (genvar k = 0; k < 16; k++) begin : g_img
            assign image[32 * k +: 32] = img_w[k];
        end
    endgenerate

    accel_core #(.P(P), .PIPE_EVERY(PIPE_EVERY)) u_core (
        .clk        (clk),
        .rst_n      (reset_n),
        .start      (start),
        .image      (image),
        .busy       (core_busy),
        .done       (core_done),
        .digit      (core_digit),
        .dbg_addr   (avs_s0_address[6:0]),
        .dbg_z      (dbg_z),
        .dbg_hid_idx(avs_s0_address[5:0]),
        .dbg_hid    (dbg_hid)
    );

    // ------------------------------------------------------------------
    // Writable state
    // ------------------------------------------------------------------
    logic        done_flag;
    logic [7:0]  token_run, token_done;
    logic [31:0] cycles;

    always_ff @(posedge clk) begin
        if (!reset_n) begin
            for (int k = 0; k < 16; k++)
                img_w[k] <= '0;
            done_flag  <= 1'b0;
            token_run  <= '0;
            token_done <= '0;
            cycles     <= '0;
        end else begin
            // image words: byte-enable aware, locked while the core runs
            if (avs_s0_write && is_reg && (avs_s0_address[6:4] == 3'b000) && !core_busy) begin
                for (int b = 0; b < 4; b++)
                    if (avs_s0_byteenable[b])
                        img_w[avs_s0_address[3:0]][b * 8 +: 8] <= avs_s0_writedata[b * 8 +: 8];
            end

            if (start) begin
                done_flag <= 1'b0;
                token_run <= avs_s0_writedata[15:8];
                cycles    <= '0;
            end else if (core_busy) begin
                cycles    <= cycles + 32'd1;
            end

            if (core_done) begin
                done_flag  <= 1'b1;
                token_done <= token_run;
            end
        end
    end

    // ------------------------------------------------------------------
    // Read path, fixed latency 2
    //   edge 1: register the selected register / hidden byte
    //           (post_mac registers dbg_z on the same edge)
    //   edge 2: final readdata multiplexer
    // ------------------------------------------------------------------
    logic [31:0] reg_word, rd1_reg;
    logic [1:0]  rd1_sel;                  // 0 = register, 1 = z, 2 = hidden
    logic [7:0]  rd1_hid;

    always_comb begin
        reg_word = 32'd0;
        if (avs_s0_address[6:4] == 3'b000)
            reg_word = img_w[avs_s0_address[3:0]];
        else
            case (avs_s0_address[6:0])
                A_STATUS: reg_word = {12'd0, core_digit, token_done, 6'd0, done_flag, core_busy};
                A_RESULT: reg_word = {28'd0, core_digit};
                A_CYCLES: reg_word = cycles;
                A_INFO:   reg_word = INFO_WORD;
                default:  reg_word = 32'd0;
            endcase
    end

    always_ff @(posedge clk) begin
        rd1_reg <= reg_word;
        rd1_hid <= dbg_hid;
        rd1_sel <= is_hid ? 2'd2 : (is_z ? 2'd1 : 2'd0);

        case (rd1_sel)
            2'd1:    avs_s0_readdata <= dbg_z;
            2'd2:    avs_s0_readdata <= {24'd0, rd1_hid};
            default: avs_s0_readdata <= rd1_reg;
        endcase
    end

endmodule
