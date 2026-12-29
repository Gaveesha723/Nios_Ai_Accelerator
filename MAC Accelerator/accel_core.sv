// ============================================================================
// accel_core.sv - weight-stationary layer engine (Method D of the plan)
// ----------------------------------------------------------------------------
// Runs the WHOLE 64 -> 64 -> 10 MLP in hardware:
//   Dense 1 (64 neurons) -> bias + activation -> hidden buffer
//   Dense 2 (10 neurons) -> bias -> running argmax -> digit
// The CPU only supplies the 64-pixel image, pulses START and reads the digit.
//
// Datapath, one neuron row of P lanes per clock:
//
//      row/chunk  +------------+ 512b  +-------+ P*8b  +-----------------+
//   ------------->| weight_rom |------>| slice |------>|                 |
//   (sequencer)   +------------+       +-------+       |    mac_line     | sum
//                                                      |  P multipliers  |----+
//   image[511:0] -----+  +-------+ 512b +-------+ P*8b |  + adder tree   |    |
//                     +->|  mux  |----->| slice |----->|                 |    |
//   hidden_bus[511:0] -->| layer |      +-------+      +-----------------+    |
//         ^              +-------+                                            |
//         |       +---------------------------------------------------------+ |
//         |       | chunk accumulator (only when P < 64) -> post_mac:       |<+
//         +-------|   bias ROM, z = sum + bias, ReLU/round/clamp,           |
//                 |   hidden buffer (Dense 1), argmax (Dense 2), z memory   |
//                 +---------------------------------------------------------+
//
// P (lanes) must be a power of two from 2 to 64.  Each neuron takes
// CH = 64 / P clocks; P = 64 (default) computes one whole neuron per clock.
//
// Latency (P = 64, PIPE_EVERY = 1), counted from START:
//   ROM read 1 + multiplier 2 + adder tree 6 + bias/act 3 + buffer 1 = 13
//   Dense 1: 64 issue cycles + 13 to drain, then Dense 2: 10 + 13
//   -> about 100 clocks for a complete inference (2 us at 50 MHz).
//   The exact count is reported by the CYCLES register of nios_ai_accel.
//
// Tag carried with every row through mac_line (TAG_W = 10):
//   [9] last chunk of the neuron   [8] first chunk of the neuron
//   [7] layer (0 = Dense 1, 1 = Dense 2)   [6] 0   [5:0] neuron index
// Bits [7:0] are exactly the tag format post_mac expects.
// ============================================================================

module accel_core #(
    parameter int P          = 64,   // parallel multiplier lanes (2..64, power of 2)
    parameter int PIPE_EVERY = 1,    // adder-tree register spacing (see adder_tree.sv)
    parameter int TIE_LAST   = 0     // 0: first maximum wins, same as the C code
)(
    input  logic                clk,
    input  logic                rst_n,

    // control
    input  logic                start,        // one-cycle pulse; ignored while busy
    input  logic [511:0]        image,        // byte i = pixel i; hold stable while busy
    output logic                busy,
    output logic                done,         // one-cycle pulse when digit is final
    output logic [3:0]          digit,        // valid from 'done' until the next start

    // debug read-back (verification against the C reference)
    input  logic [6:0]          dbg_addr,     // 0..63 Dense 1 z, 64..73 Dense 2 z
    output logic signed [31:0]  dbg_z,        // valid one clock after dbg_addr
    input  logic [5:0]          dbg_hid_idx,
    output logic [7:0]          dbg_hid       // combinational
);

    // ------------------------------------------------------------------
    // Constants
    // ------------------------------------------------------------------
    localparam int N_IN   = 64;                         // inputs per neuron
    localparam int N_HID  = 64;                         // Dense 1 neurons
    localparam int N_OUT  = 10;                         // Dense 2 neurons
    localparam int CH     = N_IN / P;                   // chunks per neuron
    localparam int CH_W   = (CH > 1) ? $clog2(CH) : 1;
    localparam int TREE_W = 16 + $clog2(P);             // adder tree output width
    localparam int SUM_W  = 16 + $clog2(N_IN);          // full dot product: 22 bits
    localparam int TAG_W  = 10;
    localparam logic [6:0]      LAST_ROW_L1 = N_HID - 1;          // 63
    localparam logic [6:0]      LAST_ROW_L2 = N_HID + N_OUT - 1;  // 73
    localparam logic [CH_W-1:0] LAST_CHUNK  = CH - 1;

    // synthesis translate_off
    initial begin
        if (P < 2 || P > 64 || (P & (P - 1)) != 0)
            $fatal(1, "accel_core: P = %0d, must be 2, 4, 8, 16, 32 or 64", P);
    end
    // synthesis translate_on

    // ------------------------------------------------------------------
    // Sequencer
    // ------------------------------------------------------------------
    typedef enum logic [2:0] {
        S_IDLE  = 3'd0,
        S_L1    = 3'd1,     // issuing Dense 1 rows 0..63
        S_WAIT1 = 3'd2,     // waiting for the last hidden value (l1_done)
        S_L2    = 3'd3,     // issuing Dense 2 rows 64..73
        S_WAIT2 = 3'd4      // waiting for the argmax result
    } state_t;

    state_t          state;
    logic [6:0]      row;          // ROM row = neuron (0..73)
    logic [CH_W-1:0] chunk;        // which P-wide slice of the row
    logic            issue;        // a (row, chunk) is issued this cycle
    logic            last_chunk;
    logic            l1_done, digit_valid;

    assign issue      = (state == S_L1) || (state == S_L2);
    assign last_chunk = (CH == 1) ? 1'b1 : (chunk == LAST_CHUNK);
    assign busy       = (state != S_IDLE);
    assign done       = (state == S_WAIT2) && digit_valid;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            state <= S_IDLE;
            row   <= '0;
            chunk <= '0;
        end else begin
            case (state)
                S_IDLE: begin
                    if (start) begin
                        row   <= '0;
                        chunk <= '0;
                        state <= S_L1;
                    end
                end

                S_L1: begin
                    if (last_chunk) begin
                        chunk <= '0;
                        row   <= row + 7'd1;          // ends at 64 = first Dense 2 row
                        if (row == LAST_ROW_L1)
                            state <= S_WAIT1;
                    end else begin
                        chunk <= chunk + 1'b1;
                    end
                end

                // Dense 2 needs ALL 64 hidden values, so wait until the last
                // one is written into the hidden buffer.
                S_WAIT1: begin
                    if (l1_done)
                        state <= S_L2;
                end

                S_L2: begin
                    if (last_chunk) begin
                        chunk <= '0;
                        if (row == LAST_ROW_L2)
                            state <= S_WAIT2;
                        else
                            row <= row + 7'd1;
                    end else begin
                        chunk <= chunk + 1'b1;
                    end
                end

                S_WAIT2: begin
                    if (digit_valid)
                        state <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end

    // ------------------------------------------------------------------
    // Stage 1: weight ROM read (1 clock).  The row's control information
    // is delayed by the same clock so it lines up with rom_q.
    // ------------------------------------------------------------------
    logic [511:0]    rom_q;
    logic            s1_valid;
    logic [CH_W-1:0] s1_chunk;
    logic            s1_layer, s1_first, s1_last;
    logic [5:0]      s1_idx;

    weight_rom u_wrom (
        .clk (clk),
        .addr(row),
        .q   (rom_q)
    );

    always_ff @(posedge clk) begin
        if (!rst_n)
            s1_valid <= 1'b0;
        else
            s1_valid <= issue;

        s1_chunk <= chunk;
        s1_layer <= (state == S_L2);
        s1_idx   <= row[5:0];       // Dense 2 rows 64..73 -> neuron 0..9
        s1_first <= (chunk == '0);
        s1_last  <= last_chunk;
    end

    // ------------------------------------------------------------------
    // Operand selection: Dense 1 multiplies the image, Dense 2 the hidden
    // values.  Both stay constant while their layer runs (the image is
    // locked by nios_ai_accel while busy; hidden values are complete
    // before Dense 2 starts), so no copy is needed.
    // ------------------------------------------------------------------
    logic [511:0]   hidden_bus;
    logic [511:0]   x_full;
    logic [8*P-1:0] x_slice, w_slice;

    assign x_full = s1_layer ? hidden_bus : image;

    generate
        if (CH == 1) begin : g_full_row
            assign x_slice = x_full;
            assign w_slice = rom_q;
        end else begin : g_chunked
            assign x_slice = x_full[s1_chunk * (8 * P) +: (8 * P)];
            assign w_slice = rom_q [s1_chunk * (8 * P) +: (8 * P)];
        end
    endgenerate

    // ------------------------------------------------------------------
    // P parallel multipliers + pipelined adder tree
    // ------------------------------------------------------------------
    logic                     m_valid;
    logic [TAG_W-1:0]         m_tag;
    logic signed [TREE_W-1:0] m_sum;

    mac_line #(.P(P), .TAG_W(TAG_W), .PIPE_EVERY(PIPE_EVERY)) u_mac (
        .clk      (clk),
        .rst_n    (rst_n),
        .in_valid (s1_valid),
        .in_tag   ({s1_last, s1_first, s1_layer, 1'b0, s1_idx}),
        .x_vec    (x_slice),
        .w_vec    (w_slice),
        .out_valid(m_valid),
        .out_tag  (m_tag),
        .out_sum  (m_sum)
    );

    // ------------------------------------------------------------------
    // Chunk accumulator: adds the CH partial sums of one neuron.
    // P = 64 needs none (the tree already sums all 64 products).
    // Any partial sum of 64 products fits in SUM_W = 22 bits:
    //   |sum| <= 64 * 32640 = 2,088,960 < 2^21.
    // ------------------------------------------------------------------
    logic                    a_valid;
    logic [7:0]              a_tag;
    logic signed [SUM_W-1:0] a_sum;

    generate
        if (CH == 1) begin : g_no_acc
            assign a_valid = m_valid;
            assign a_tag   = m_tag[7:0];
            assign a_sum   = m_sum;                      // TREE_W == SUM_W here
        end else begin : g_acc
            logic signed [SUM_W-1:0] acc, acc_next, m_ext;

            assign m_ext    = {{(SUM_W - TREE_W){m_sum[TREE_W-1]}}, m_sum};
            assign acc_next = (m_tag[8] ? '0 : acc) + m_ext;   // [8] = first chunk

            always_ff @(posedge clk) begin
                if (!rst_n)
                    a_valid <= 1'b0;
                else
                    a_valid <= m_valid && m_tag[9];              // [9] = last chunk

                if (m_valid)
                    acc <= acc_next;
                a_sum <= acc_next;
                a_tag <= m_tag[7:0];
            end
        end
    endgenerate

    // ------------------------------------------------------------------
    // Bias, activation, hidden buffer, argmax, z memory (Buddhi's post_mac)
    // ------------------------------------------------------------------
    post_mac #(
        .SUM_W   (SUM_W),
        .SHIFT   (6),
        .NUM_OUT (N_OUT),
        .TIE_LAST(TIE_LAST)
    ) u_post (
        .clk        (clk),
        .rst_n      (rst_n),
        .in_valid   (a_valid),
        .in_tag     (a_tag),
        .in_sum     (a_sum),
        .hidden_bus (hidden_bus),
        .l1_done    (l1_done),
        .digit      (digit),
        .digit_valid(digit_valid),
        .dbg_addr   (dbg_addr),
        .dbg_z      (dbg_z),
        .dbg_hid_idx(dbg_hid_idx),
        .dbg_hid    (dbg_hid)
    );

endmodule
