//=============================================================================
// icache_tb.v — Standalone test for the direct-mapped instruction cache.
// RV32I pipelined SoC.
//
// Drives addresses at the cache the way the CPU does (one presentation
// per cycle; a miss is re-presented the next cycle, as the CPU's stall
// does) and checks the hit/miss flag, the instruction out, and the
// hit/miss counters on every presentation:
//
//   - first fetch of an address misses; the re-presentation hits
//   - two addresses sharing an index but with different tags (word 0
//     and word 64: both index 0, tags 00 vs 01) evict each other
//   - a loop over 8 words shows a hit rate above 50% on its second pass
//   - reset clears the counters and the valid bits (a cached address
//     misses again after reset)
//   - hits + misses equals the number of presentations
//
// Expected instructions come from tb/prog_arith.hex, loaded the same
// way instr_mem loads it (unwritten words read as NOP 0x00000013).
//
// Run from the repo root with Icarus Verilog:
//   iverilog -o sim/icache_tb.vvp rtl/icache.v rtl/instr_mem.v tb/icache_tb.v
//   vvp sim/icache_tb.vvp
//=============================================================================

`timescale 1ns / 1ps

module icache_tb;

    reg clk = 0;
    reg rst = 1;
    reg [31:0] addr_r = 32'd0;

    integer errors = 0;
    integer total  = 0;
    integer presentations = 0;
    integer exp_hits = 0;
    integer exp_misses = 0;
    integer i;

    // Expected program words (same load as instr_mem: NOP fill, then hex).
    reg [31:0] exp_mem [0:255];
    initial begin
        for (i = 0; i < 256; i = i + 1)
            exp_mem[i] = 32'h00000013;
        $readmemh("tb/prog_arith.hex", exp_mem);
    end

    // ---- units under test ---------------------------------------------------
    wire [31:0] imem_instr;
    instr_mem #(.HEX_FILE("tb/prog_arith.hex")) u_imem (
        .addr(addr_r),
        .instr(imem_instr)
    );

    wire [31:0] cache_instr;
    wire cache_hit, cache_miss;
    wire [31:0] dut_hits, dut_misses;
    icache u_cache (
        .clk(clk),
        .rst(rst),
        .addr(addr_r),
        .refill_instr(imem_instr),
        .instr(cache_instr),
        .hit(cache_hit),
        .miss(cache_miss),
        .hits(dut_hits),
        .misses(dut_misses)
    );

    always #5 clk = ~clk;

    // ---- one fetch presentation --------------------------------------------
    // Call just after a negedge (or just after the previous presentation
    // returned, 1 ns after a posedge): drives addr, checks the
    // combinational hit/miss and the instruction out, then lets the
    // clock edge refill / count, and checks the counters. exp_hit: 1 =
    // this address is cached already.
    task present;
        input [31:0] addr;
        input exp_hit;
        reg [31:0] want_instr;
        begin
            addr_r = addr;
            #1;
            presentations = presentations + 1;
            want_instr = exp_mem[addr[9:2]];
            total = total + 1;
            if (cache_hit !== exp_hit) begin
                errors = errors + 1;
                $display("FAIL addr %h: hit=%b (expected %b)",
                         addr, cache_hit, exp_hit);
            end else begin
                $display("PASS addr %h: %s", addr,
                         exp_hit ? "hit" : "miss");
            end
            total = total + 1;
            if (cache_miss !== ~exp_hit) begin
                errors = errors + 1;
                $display("FAIL addr %h: miss=%b (expected %b)",
                         addr, cache_miss, ~exp_hit);
            end
            total = total + 1;
            if (cache_instr !== want_instr) begin
                errors = errors + 1;
                $display("FAIL addr %h: instr=%h (expected %h)",
                         addr, cache_instr, want_instr);
            end
            if (exp_hit) exp_hits = exp_hits + 1;
            else         exp_misses = exp_misses + 1;
            @(posedge clk);
            #1;
            total = total + 1;
            if (dut_hits !== exp_hits || dut_misses !== exp_misses) begin
                errors = errors + 1;
                $display("FAIL addr %h: counters hits=%0d misses=%0d (expected %0d/%0d)",
                         addr, dut_hits, dut_misses, exp_hits, exp_misses);
            end
        end
    endtask

    // ---- stimulus -----------------------------------------------------------
    initial begin
        $display("=== direct-mapped I-cache test ===");

        // Hold reset for two clocks, then release it mid-cycle.
        repeat (2) @(posedge clk);
        @(negedge clk);
        rst = 0;
        #1;
        total = total + 1;
        if (dut_hits !== 32'd0 || dut_misses !== 32'd0) begin
            errors = errors + 1;
            $display("FAIL reset: counters hits=%0d misses=%0d (expected 0/0)",
                     dut_hits, dut_misses);
        end else begin
            $display("PASS reset: counters 0/0");
        end

        // First fetch misses, re-presentation hits.
        present(32'h00000000, 1'b0);
        present(32'h00000000, 1'b1);
        present(32'h00000004, 1'b0);
        present(32'h00000004, 1'b1);

        // Eviction: word 64 shares index 0 with word 0 but has tag 01.
        present(32'h00000100, 1'b0); // word 64 misses, evicts word 0
        present(32'h00000100, 1'b1);
        present(32'h00000000, 1'b0); // word 0 was evicted: misses again
        present(32'h00000000, 1'b1);

        // Loop over words 8..15: first pass misses, second pass hits.
        for (i = 8; i < 16; i = i + 1)
            present(i * 4, 1'b0);
        for (i = 8; i < 16; i = i + 1)
            present(i * 4, 1'b1);
        for (i = 8; i < 16; i = i + 1)
            present(i * 4, 1'b1); // second pass: all hits

        // A cached address survives the loop (flush must not corrupt it).
        present(32'h00000000, 1'b1);

        // Counters sanity: hits + misses == presentations (33 so far),
        // and the loop's second pass was 8/8 hits.
        total = total + 1;
        if (dut_hits + dut_misses !== presentations) begin
            errors = errors + 1;
            $display("FAIL counters: hits+misses=%0d, presentations=%0d",
                     dut_hits + dut_misses, presentations);
        end else begin
            $display("PASS counters: hits=%0d misses=%0d presentations=%0d",
                     dut_hits, dut_misses, presentations);
        end
        $display("hit rate overall: %0d%% (%0d hits / %0d presentations)",
                 (100 * dut_hits) / presentations, dut_hits, presentations);

        // Reset clears the cache: a cached address misses again.
        @(negedge clk);
        rst = 1;
        repeat (2) @(posedge clk);
        #1;
        total = total + 1;
        if (dut_hits !== 32'd0 || dut_misses !== 32'd0) begin
            errors = errors + 1;
            $display("FAIL reset2: counters hits=%0d misses=%0d (expected 0/0)",
                     dut_hits, dut_misses);
        end else begin
            $display("PASS reset2: counters cleared");
        end
        @(negedge clk);
        rst = 0;
        exp_hits = 0;
        exp_misses = 0;
        presentations = 0;
        present(32'h00000000, 1'b0);

        $display("--------------------------------------------------");
        $display("ICACHE TEST SUMMARY: %0d/%0d passed",
                 total - errors, total);
        if (errors == 0) begin
            $display("ALL TESTS PASSED");
            $finish;
        end else begin
            $display("%0d TEST(S) FAILED", errors);
            $fatal(1, "icache testbench failed");
        end
    end

endmodule
