//=============================================================================
// icache.v — Direct-mapped instruction cache (64 lines x 1 word = 256 B)
// RV32I pipelined SoC (Vedas Rasmal, GHRCEM Pune)
//
// One line per index: 1 valid bit + 2-bit tag + 32-bit instruction.
//   index = addr[7:2]  (6 bits, 64 lines)
//   tag   = addr[9:8]  (2 bits; the instruction memory is 1 KiB, so the
//                        tag is the two address bits above the index)
//   hit   = valid[index] && tag[index] == addr[9:8]
//
// A hit serves the instruction from the cache. A miss refills the line
// from instruction memory the same cycle — the refill instruction is
// also driven out combinationally, so the fetch is never wrong, only
// slow: the CPU stalls one cycle (the miss costs one bubble, the same
// shape as the load-use stall) and re-fetches the same address next
// cycle, when it hits. The refill itself is a synchronous write on the
// clock edge that ends the miss cycle.
//
// Why 64 lines / 256 bytes: the whole instruction memory is only 1 KiB,
// so a 256-byte cache still covers a quarter of it, and the tag logic
// stays trivial (2 bits). The I-cache comes before the D-cache because
// every instruction fetches, while loads/stores are rarer in the test
// programs — so this is the first place a hit rate shows up.
//
// The miss penalty is MODELLED, not measured: instr_mem is
// combinational in simulation, so a refill costs nothing in memory
// timing and the one-bubble stall is the only honest penalty available
// here. Do not claim it measures real memory latency.
//
// Counters: `hits` / `misses` count fetch presentations (one per cycle
// the CPU presents an address, including the re-presentation after a
// miss and re-presentations during a load-use stall). They start at 0
// after reset, and hits + misses equals the number of presentations.
//=============================================================================

`timescale 1ns / 1ps

module icache (
    input  wire        clk,
    input  wire        rst,           // synchronous reset, active high
    input  wire [31:0] addr,          // byte address (the PC)
    input  wire [31:0] refill_instr,  // instruction memory output
    output wire [31:0] instr,         // fetched instruction
    output wire        hit,
    output wire        miss,
    output reg  [31:0] hits,          // fetch presentations that hit
    output reg  [31:0] misses         // fetch presentations that missed
);

    reg        valid [0:63];
    reg [1:0]  tag   [0:63];
    reg [31:0] data  [0:63];

    wire [5:0] index = addr[7:2];
    wire [1:0] addr_tag = addr[9:8];

    assign hit  = valid[index] && (tag[index] == addr_tag);
    assign miss = ~hit;
    // On a miss the refill instruction is driven out the same cycle,
    // so the fetch value is always correct — the CPU only pays a cycle.
    assign instr = hit ? data[index] : refill_instr;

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
        end else if (miss) begin
            valid[index] <= 1'b1;
            tag[index]   <= addr_tag;
            data[index]  <= refill_instr;
            misses       <= misses + 32'd1;
        end else begin
            hits <= hits + 32'd1;
        end
    end

endmodule
