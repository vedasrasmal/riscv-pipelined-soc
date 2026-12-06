//=============================================================================
// matmul_accel.v — Memory-mapped 4x4 int8 matrix-multiply accelerator
// RV32I pipelined SoC (Vedas Rasmal, GHRCEM Pune)
//
// Computes C = relu_sat(A x B) for two 4x4 int8 matrices: each output is
// the exact 32-bit signed sum of four int8 products, then ReLU (negatives
// become 0) and saturation at 127. The CPU (or the testbench) writes the
// matrices and a start bit, polls a done flag, and reads back the result.
//
// Register map — offsets inside the accelerator's window (the SoC address
// decoder, Phase 5, selects this module and passes the offset; only
// addr[7:0] is decoded here):
//   0x00  CTRL/STATUS — write bit 0 = 1 to start (only while idle; a
//                        start written while busy is ignored).
//                        Read: bit 0 = busy, bit 1 = done (done stays
//                        set until the next start, or reset).
//   0x10  A row 0     (write; read returns the stored row)
//   0x14  A row 1
//   0x18  A row 2
//   0x1C  A row 3
//   0x20  B row 0
//   0x24  B row 1
//   0x28  B row 2
//   0x2C  B row 3
//   0x30  C row 0     (read-only; writes are ignored)
//   0x34  C row 1
//   0x38  C row 2
//   0x3C  C row 3
//   anything else — read 0, writes ignored.
// A row word packs four int8 values, byte j of the row in bits [8j+7:8j]
// (row-major: word 0x10 is A[0][0..3], 0x14 is A[1][0..3], and so on).
// Only word accesses are decoded — the driver must use SW/LW. A byte or
// halfword access is treated as a word access; do not rely on it.
//
// Dataflow: 16 parallel MACs, one k per cycle. On start the matrices are
// snapshotted (so the CPU may stage the next pair while one runs — the
// running computation reads only the snapshot), the 16 accumulators are
// cleared, and each cycle adds A[i][k] * B[k][j] for all i, j at once.
// After the k = 3 cycle the accumulators hold the exact sums, the C rows
// are written with ReLU + saturation, done is set, and the unit is idle
// again. Start to done is 4 cycles (measured in tb/matmul_accel_tb.v).
// A 4-cycle latency is a modelled pipeline depth, not a measured memory
// timing — the matrices are registers, so there is no memory latency to
// measure. Do not claim it measures real hardware timing.
//
// Why one k per cycle instead of combinational single-cycle: a real MAC
// array takes cycles, and the busy/done handshake the CPU driver will
// poll is only meaningful if the unit is actually busy for a while.
// Four cycles is the smallest honest depth for a 4-deep dot product.
// Why snapshot A/B at start instead of reading the live registers:
// a write landing mid-run would otherwise mix old and new matrices in
// one result, with no way to tell from the outside.
//
// Counters: `ops` counts completed matmuls (32-bit, reset to 0). It is
// the only counter — a hit/miss counter has no meaning for a unit that
// always computes, and the latency is a fixed 4 cycles, not a
// distribution worth counting.
//=============================================================================

`timescale 1ns / 1ps

module matmul_accel (
    input  wire        clk,
    input  wire        rst,           // synchronous reset, active high
    input  wire [31:0] addr,          // byte address; only addr[7:0] decoded
    input  wire [31:0] write_data,    // store data (driver uses SW)
    input  wire        mem_write,     // 1 = store this cycle
    input  wire        mem_read,      // 1 = load this cycle (gates read_data)
    output wire [31:0] read_data,     // loaded value (word)
    output wire        busy,          // 1 while a matmul is running
    output wire        done,          // 1 when the last matmul finished
    output reg  [31:0] ops            // completed matmuls since reset
);

    // Matrices as flat 128-bit vectors: byte n (0..15) is element
    // [n/4][n%4]. Flat vectors (not byte arrays) so every byte is
    // reached with a plain variable part-select — no signed-memory or
    // memory part-select quirks for the simulator to trip on.
    reg [127:0] a_mat;  // staged A (CPU writes here)
    reg [127:0] b_mat;  // staged B
    reg [127:0] c_mat;  // result C (read-only to the bus)
    reg [127:0] a_lat;  // snapshot of A at launch
    reg [127:0] b_lat;  // snapshot of B at launch
    reg [31:0]  acc [0:15]; // signed 32-bit accumulators (two's complement)

    reg         state;       // 0 = IDLE, 1 = RUN
    reg [1:0]   k;           // dot-product step, 0..3
    reg         done_r;

    localparam IDLE = 1'b0;
    localparam RUN  = 1'b1;

    wire [7:0] off = addr[7:0];

    assign busy = (state == RUN);
    assign done = done_r;

    // ---- combinational read -------------------------------------------------
    // Mirrors dcache.v: read_data is 0 when the CPU is not loading.
    reg [31:0] read_data_r;
    always @(*) begin
        if (!mem_read) begin
            read_data_r = 32'd0;
        end else begin
            case (off)
                8'h00: read_data_r = {30'd0, done_r, (state == RUN)};
                8'h10: read_data_r = a_mat[31:0];
                8'h14: read_data_r = a_mat[63:32];
                8'h18: read_data_r = a_mat[95:64];
                8'h1C: read_data_r = a_mat[127:96];
                8'h20: read_data_r = b_mat[31:0];
                8'h24: read_data_r = b_mat[63:32];
                8'h28: read_data_r = b_mat[95:64];
                8'h2C: read_data_r = b_mat[127:96];
                8'h30: read_data_r = c_mat[31:0];
                8'h34: read_data_r = c_mat[63:32];
                8'h38: read_data_r = c_mat[95:64];
                8'h3C: read_data_r = c_mat[127:96];
                default: read_data_r = 32'd0;
            endcase
        end
    end
    assign read_data = read_data_r;

    // ---- ReLU + saturate to [0, 127] ---------------------------------------
    function [7:0] relu_sat;
        input signed [31:0] x;
        begin
            if (x < 32'sd0)
                relu_sat = 8'd0;
            else if (x > 32'sd127)
                relu_sat = 8'd127;
            else
                relu_sat = x[7:0];
        end
    endfunction

    // ---- clocked: bus writes + compute -------------------------------------
    integer n;
    reg [7:0]        a_b, b_b;       // one int8 operand pair (temporaries)
    reg signed [31:0] prod;          // one signed product (temporaries)
    reg [31:0]       acc_new;       // accumulator after this cycle's add
    reg [127:0]      c_next;        // next C, built on the k == 3 cycle
    always @(posedge clk) begin
        if (rst) begin
            a_mat  <= 128'd0;
            b_mat  <= 128'd0;
            c_mat  <= 128'd0;
            a_lat  <= 128'd0;
            b_lat  <= 128'd0;
            state  <= IDLE;
            k      <= 2'd0;
            done_r <= 1'b0;
            ops    <= 32'd0;
            for (n = 0; n < 16; n = n + 1)
                acc[n] <= 32'd0;
        end else begin
            // Bus writes. A start is accepted only while idle; a start
            // written while busy is ignored (poll done first).
            if (mem_write) begin
                case (off)
                    8'h00: begin
                        if (write_data[0] && (state == IDLE)) begin
                            a_lat  <= a_mat;
                            b_lat  <= b_mat;
                            for (n = 0; n < 16; n = n + 1)
                                acc[n] <= 32'd0;
                            k      <= 2'd0;
                            state  <= RUN;
                            done_r <= 1'b0;
                        end
                    end
                    8'h10: a_mat[31:0]   <= write_data;
                    8'h14: a_mat[63:32]  <= write_data;
                    8'h18: a_mat[95:64]  <= write_data;
                    8'h1C: a_mat[127:96] <= write_data;
                    8'h20: b_mat[31:0]   <= write_data;
                    8'h24: b_mat[63:32]  <= write_data;
                    8'h28: b_mat[95:64]  <= write_data;
                    8'h2C: b_mat[127:96] <= write_data;
                    // C rows (0x30-0x3C) and anything else: no case,
                    // so the write is ignored — C is read-only.
                    default: begin end
                endcase
            end
            // Compute: one k per cycle, all 16 outputs at once.
            // A[i][k] is byte (i*4 + k) of the snapshot; B[k][j] is
            // byte (k*4 + j). The products are exact (int8 x int8 fits
            // in 16 bits, accumulated in 32), so no rounding or
            // overflow can hide in the datapath.
            if (state == RUN) begin
                for (n = 0; n < 16; n = n + 1) begin
                    a_b = a_lat[8*((n/4)*4 + k) +: 8];
                    b_b = b_lat[8*(k*4 + (n%4)) +: 8];
                    prod = $signed({{24{a_b[7]}}, a_b})
                         * $signed({{24{b_b[7]}}, b_b});
                    acc_new = acc[n] + prod;
                    acc[n] <= acc_new;
                    if (k == 2'd3)
                        c_next[8*n +: 8] = relu_sat(acc_new);
                end
                if (k == 2'd3) begin
                    c_mat  <= c_next;
                    state  <= IDLE;
                    done_r <= 1'b1;
                    ops    <= ops + 32'd1;
                end else begin
                    k <= k + 2'd1;
                end
            end
        end
    end

endmodule
