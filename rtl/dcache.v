//=============================================================================
// dcache.v — Direct-mapped data cache (64 lines x 1 word = 256 B)
// RV32I pipelined SoC (Vedas Rasmal, GHRCEM Pune)
//
// One line per index: 1 valid bit + 2-bit tag + 32-bit data.
//   index = addr[7:2]  (6 bits, 64 lines)
//   tag   = addr[9:8]  (2 bits; the data memory is 1 KiB, so the
//                        tag is the two address bits above the index)
//   hit   = valid[index] && tag[index] == addr[9:8]
//
// Write policy: write-through, no-write-allocate (see docs/design-log.md).
//   - Every store writes through to data_mem the same cycle, as before.
//   - If the addressed line is already cached, only the addressed
//     bytes of the cached word are updated (read-modify-write merge,
//     by funct3 and the byte offset). If it is not cached, the cache
//     is left alone — a store never allocates a line.
//   - data_mem therefore stays authoritative at all times, so the
//     differential check (full data-memory compare vs the single-cycle
//     CPU) still works with no cache flush.
//
// A load hit serves the cached word. A load miss refills the line from
// data_mem the same cycle (the refill word is also driven out through
// the load-extension logic, so the loaded value is never wrong, only
// slow): the CPU stalls the pipe one cycle and re-presents the load
// next cycle, when it hits. The refill itself is a synchronous write
// on the clock edge that ends the miss cycle.
//
// The cache stores whole words, but loads need byte/halfword extension
// by funct3 — that extension lives HERE, mirroring data_mem.v's case
// table (LB/LH/LW/LBU/LHU), so the CPU wiring is unchanged: the cache
// output is the already-extended load value, exactly as data_mem's
// read_data was. The duplication is deliberate and testable in one
// place.
//
// The miss penalty is MODELLED, not measured: data_mem is
// combinational in simulation, so a refill costs nothing in memory
// timing and the one-bubble stall is the only honest penalty available
// here. Do not claim it measures real memory latency.
//
// Counters: `hits` / `misses` count LOAD presentations only (one per
// cycle the CPU presents a load address, including the re-presentation
// after a miss). Stores are write-through and always complete the same
// cycle, so counting them would inflate the hit rate. They start at 0
// after reset, and hits + misses equals the number of load
// presentations.
//=============================================================================

`timescale 1ns / 1ps

module dcache (
    input  wire        clk,
    input  wire        rst,           // synchronous reset, active high
    input  wire [31:0] addr,          // byte address (ALU result)
    input  wire [31:0] write_data,    // store data (from rs2)
    input  wire [2:0]  funct3,        // load/store size + signedness
    input  wire        mem_write,     // 1 = store this cycle
    input  wire        mem_read,      // 1 = load this cycle
    input  wire [31:0] refill_word,   // raw word from data_mem at addr
    output wire [31:0] read_data,     // loaded value, already extended
    output wire        hit,
    output wire        miss,          // load miss (mem_read && !hit)
    output reg  [31:0] hits,          // load presentations that hit
    output reg  [31:0] misses         // load presentations that missed
);

    reg        valid [0:63];
    reg [1:0]  tag   [0:63];
    reg [31:0] data  [0:63];

    wire [5:0] index = addr[7:2];
    wire [1:0] addr_tag = addr[9:8];
    wire [1:0] byte_off = addr[1:0];

    assign hit  = valid[index] && (tag[index] == addr_tag);
    assign miss = mem_read && !hit;
    // On a miss the refill word is driven out the same cycle (through
    // the extension below), so the loaded value is always correct —
    // the CPU only pays a cycle, and the re-presentation hits.
    wire [31:0] load_word = hit ? data[index] : refill_word;

    // ---- combinational read, with size + sign/zero extension ------------
    // Mirrors data_mem.v's case table; mem_read gates the output to
    // zero when the CPU is not loading.
    reg [31:0] read_data_r;
    always @(*) begin
        if (!mem_read) begin
            read_data_r = 32'd0;
        end else begin
            case (funct3)
                // LB: sign-extend the selected byte.
                3'b000: begin
                    case (byte_off)
                        2'b00: read_data_r = {{24{load_word[7]}},  load_word[7:0]};
                        2'b01: read_data_r = {{24{load_word[15]}}, load_word[15:8]};
                        2'b10: read_data_r = {{24{load_word[23]}}, load_word[23:16]};
                        default: read_data_r = {{24{load_word[31]}}, load_word[31:24]};
                    endcase
                end
                // LH: sign-extend the selected halfword.
                3'b001: begin
                    case (byte_off)
                        2'b00:   read_data_r = {{16{load_word[15]}}, load_word[15:0]};
                        2'b10:   read_data_r = {{16{load_word[31]}}, load_word[31:16]};
                        default: read_data_r = 32'd0; // misaligned: not used
                    endcase
                end
                // LW: whole word.
                3'b010: read_data_r = load_word;
                // LBU: zero-extend the selected byte.
                3'b100: begin
                    case (byte_off)
                        2'b00: read_data_r = {24'd0, load_word[7:0]};
                        2'b01: read_data_r = {24'd0, load_word[15:8]};
                        2'b10: read_data_r = {24'd0, load_word[23:16]};
                        default: read_data_r = {24'd0, load_word[31:24]};
                    endcase
                end
                // LHU: zero-extend the selected halfword.
                3'b101: begin
                    case (byte_off)
                        2'b00:   read_data_r = {16'd0, load_word[15:0]};
                        2'b10:   read_data_r = {16'd0, load_word[31:16]};
                        default: read_data_r = 32'd0; // misaligned: not used
                    endcase
                end
                default: read_data_r = load_word;
            endcase
        end
    end
    assign read_data = read_data_r;

    integer i;
    initial begin
        for (i = 0; i < 64; i = i + 1)
            valid[i] = 1'b0;
        hits = 32'd0;
        misses = 32'd0;
    end

    always @(posedge clk) begin
        if (rst) begin
            for (i = 0; i < 64; i = i + 1)
                valid[i] <= 1'b0;
            hits   <= 32'd0;
            misses <= 32'd0;
        end else begin
            // Load: count the presentation; on a miss, refill the line
            // from data_mem (the re-presentation next cycle hits).
            if (mem_read) begin
                if (miss) begin
                    valid[index] <= 1'b1;
                    tag[index]   <= addr_tag;
                    data[index]  <= refill_word;
                    misses       <= misses + 32'd1;
                end else begin
                    hits <= hits + 32'd1;
                end
            end
            // Store to a cached line: merge only the addressed bytes
            // into the cached word (same byte rules as data_mem's
            // write). A store to an uncached line leaves the cache
            // alone — no-write-allocate.
            if (mem_write && hit) begin
                case (funct3)
                    // SB: write one byte.
                    3'b000, 3'b100: begin
                        case (byte_off)
                            2'b00: data[index][7:0]   <= write_data[7:0];
                            2'b01: data[index][15:8]  <= write_data[7:0];
                            2'b10: data[index][23:16] <= write_data[7:0];
                            default: data[index][31:24] <= write_data[7:0];
                        endcase
                    end
                    // SH: write one halfword.
                    3'b001, 3'b101: begin
                        case (byte_off)
                            2'b00: data[index][15:0]  <= write_data[15:0];
                            2'b10: data[index][31:16] <= write_data[15:0];
                            default: begin end // misaligned: not used
                        endcase
                    end
                    // SW: write the whole word.
                    default: data[index] <= write_data;
                endcase
            end
        end
    end

endmodule
