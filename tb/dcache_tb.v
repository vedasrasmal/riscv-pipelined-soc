//=============================================================================
// dcache_tb.v — Standalone test for the direct-mapped data cache.
// RV32I pipelined SoC.
//
// Drives loads and stores at the cache the way the CPU does (one
// presentation per cycle; a load miss is re-presented the next cycle,
// as the CPU's stall does) and checks the hit/miss flag, the extended
// load value, the write-through to data_mem, and the hit/miss counters
// on every presentation:
//
//   - first load of an address misses; the second load hits
//   - loads of every size (LB/LH/LW/LBU/LHU) with sign/zero extension
//   - a loop over 8 words: first pass misses, second pass hits
//     (second-pass hit rate must be above 50%)
//   - tag eviction (word 0 vs word 64: both index 0, tags 00 vs 01)
//   - a byte store to a cached line, then a byte load: the merged
//     value comes back, neighbours untouched (same for halfword)
//   - a store to an uncached address does NOT allocate: the next load
//     misses first, then hits; the stored value is returned (the
//     store wrote through to data_mem)
//   - stores move neither counter; reset clears the counters and the
//     valid bits (a cached address misses again after reset)
//   - hits + misses equals the number of load presentations
//
// The load-use stall + D-cache miss combination (no lost instruction)
// is covered by the full-CPU testbench: prog_hazard runs on the
// pipelined CPU and is compared register-for-register against the
// single-cycle CPU (differential check, tb/cpu_pipelined_tb.v).
//
// Expected values come from exp_mem, a model of data_mem preloaded
// with the same words the testbench writes into data_mem, and kept in
// sync by every store the testbench issues.
//
// Run from the repo root with Icarus Verilog:
//   iverilog -o sim/dcache_tb.vvp rtl/dcache.v rtl/data_mem.v tb/dcache_tb.v
//   vvp sim/dcache_tb.vvp
//=============================================================================

`timescale 1ns / 1ps

module dcache_tb;

    reg clk = 0;
    reg rst = 1;
    reg [31:0] addr_r = 32'd0;
    reg [31:0] wdata_r = 32'd0;
    reg [2:0]  funct3_r = 3'b010;
    reg        mem_write_r = 1'b0;
    reg        mem_read_r = 1'b0;

    integer errors = 0;
    integer total  = 0;
    integer presentations = 0; // load presentations since last reset
    integer exp_hits = 0;
    integer exp_misses = 0;
    integer i;
    integer hits_before, misses_before;

    // Model of data_mem, preloaded with the test words and kept in sync
    // by every store (mask-based merge, same byte rules as data_mem).
    reg [31:0] exp_mem [0:255];

    // ---- units under test (wired exactly as the CPU wires them) -----------
    wire [31:0] mem_raw_word;
    data_mem u_mem (
        .clk(clk),
        .addr(addr_r),
        .write_data(wdata_r),
        .funct3(funct3_r),
        .mem_write(mem_write_r),
        .mem_read(mem_read_r),
        .read_word(mem_raw_word)
    );

    wire [31:0] cache_rdata;
    wire cache_hit, cache_miss;
    wire [31:0] dut_hits, dut_misses;
    dcache u_cache (
        .clk(clk),
        .rst(rst),
        .addr(addr_r),
        .write_data(wdata_r),
        .funct3(funct3_r),
        .mem_write(mem_write_r),
        .mem_read(mem_read_r),
        .refill_word(mem_raw_word),
        .read_data(cache_rdata),
        .hit(cache_hit),
        .miss(cache_miss),
        .hits(dut_hits),
        .misses(dut_misses)
    );

    always #5 clk = ~clk;

    // ---- expected load value (extension of the modelled word) --------------
    function [31:0] expected_load;
        input [31:0] a;
        input [2:0] f3;
        reg [31:0] w;
        begin
            w = exp_mem[a[9:2]];
            case (f3)
                3'b000: begin // LB
                    case (a[1:0])
                        2'b00: expected_load = {{24{w[7]}},  w[7:0]};
                        2'b01: expected_load = {{24{w[15]}}, w[15:8]};
                        2'b10: expected_load = {{24{w[23]}}, w[23:16]};
                        default: expected_load = {{24{w[31]}}, w[31:24]};
                    endcase
                end
                3'b001: begin // LH
                    case (a[1:0])
                        2'b00:   expected_load = {{16{w[15]}}, w[15:0]};
                        2'b10:   expected_load = {{16{w[31]}}, w[31:16]};
                        default: expected_load = 32'd0;
                    endcase
                end
                3'b010: expected_load = w; // LW
                3'b100: begin // LBU
                    case (a[1:0])
                        2'b00: expected_load = {24'd0, w[7:0]};
                        2'b01: expected_load = {24'd0, w[15:8]};
                        2'b10: expected_load = {24'd0, w[23:16]};
                        default: expected_load = {24'd0, w[31:24]};
                    endcase
                end
                3'b101: begin // LHU
                    case (a[1:0])
                        2'b00:   expected_load = {16'd0, w[15:0]};
                        2'b10:   expected_load = {16'd0, w[31:16]};
                        default: expected_load = 32'd0;
                    endcase
                end
                default: expected_load = w;
            endcase
        end
    endfunction

    // ---- keep the model in sync with a store -------------------------------
    task model_store;
        input [31:0] a;
        input [2:0] f3;
        input [31:0] d;
        reg [7:0] idx;
        begin
            idx = a[9:2];
            case (f3)
                3'b000, 3'b100: begin // SB
                    case (a[1:0])
                        2'b00: exp_mem[idx] = (exp_mem[idx] & 32'hFFFFFF00) | {24'd0, d[7:0]};
                        2'b01: exp_mem[idx] = (exp_mem[idx] & 32'hFFFF00FF) | {16'd0, d[7:0], 8'd0};
                        2'b10: exp_mem[idx] = (exp_mem[idx] & 32'hFF00FFFF) | {8'd0, d[7:0], 16'd0};
                        default: exp_mem[idx] = (exp_mem[idx] & 32'h00FFFFFF) | {d[7:0], 24'd0};
                    endcase
                end
                3'b001, 3'b101: begin // SH
                    case (a[1:0])
                        2'b00: exp_mem[idx] = (exp_mem[idx] & 32'hFFFF0000) | {16'd0, d[15:0]};
                        2'b10: exp_mem[idx] = (exp_mem[idx] & 32'h0000FFFF) | {d[15:0], 16'd0};
                        default: begin end
                    endcase
                end
                default: exp_mem[idx] = d; // SW
            endcase
        end
    endtask

    // ---- reset the cache (and the TB's expected counters) ------------------
    task reset_cache;
        begin
            @(negedge clk);
            rst = 1;
            repeat (2) @(posedge clk);
            #1;
            total = total + 1;
            if (dut_hits !== 32'd0 || dut_misses !== 32'd0) begin
                errors = errors + 1;
                $display("FAIL reset: counters hits=%0d misses=%0d (expected 0/0)",
                         dut_hits, dut_misses);
            end else begin
                $display("PASS reset: counters 0/0");
            end
            @(negedge clk);
            rst = 0;
            exp_hits = 0;
            exp_misses = 0;
            presentations = 0;
        end
    endtask

    // ---- one load presentation ---------------------------------------------
    // Call 1 ns after a posedge (or just after reset release): drives
    // the load, checks the combinational hit/miss and the extended
    // value, then lets the clock edge refill / count, and checks the
    // counters. exp_hit: 1 = this address is cached already.
    task load;
        input [31:0] addr;
        input [2:0] f3;
        input exp_hit;
        reg [31:0] want;
        begin
            addr_r = addr;
            funct3_r = f3;
            mem_read_r = 1'b1;
            mem_write_r = 1'b0;
            #1;
            presentations = presentations + 1;
            want = expected_load(addr, f3);
            total = total + 1;
            if (cache_hit !== exp_hit) begin
                errors = errors + 1;
                $display("FAIL load addr %h f3=%b: hit=%b (expected %b)",
                         addr, f3, cache_hit, exp_hit);
            end else begin
                $display("PASS load addr %h f3=%b: %s, data=%h",
                         addr, f3, exp_hit ? "hit" : "miss", cache_rdata);
            end
            total = total + 1;
            if (cache_miss !== ~exp_hit) begin
                errors = errors + 1;
                $display("FAIL load addr %h f3=%b: miss=%b (expected %b)",
                         addr, f3, cache_miss, ~exp_hit);
            end
            total = total + 1;
            if (cache_rdata !== want) begin
                errors = errors + 1;
                $display("FAIL load addr %h f3=%b: data=%h (expected %h)",
                         addr, f3, cache_rdata, want);
            end
            if (exp_hit) exp_hits = exp_hits + 1;
            else         exp_misses = exp_misses + 1;
            @(posedge clk);
            #1;
            total = total + 1;
            if (dut_hits !== exp_hits || dut_misses !== exp_misses) begin
                errors = errors + 1;
                $display("FAIL load addr %h: counters hits=%0d misses=%0d (expected %0d/%0d)",
                         addr, dut_hits, dut_misses, exp_hits, exp_misses);
            end
        end
    endtask

    // ---- one store presentation --------------------------------------------
    // Drives the store, checks the line is cached exactly as expected
    // (exp_hit), then lets the clock edge write through and merge, and
    // checks that neither counter moved and that data_mem holds the
    // merged word (write-through). Updates the model.
    task store;
        input [31:0] addr;
        input [2:0] f3;
        input [31:0] d;
        input exp_hit;
        reg [31:0] h0, m0;
        begin
            addr_r = addr;
            funct3_r = f3;
            wdata_r = d;
            mem_write_r = 1'b1;
            mem_read_r = 1'b0;
            #1;
            h0 = dut_hits;
            m0 = dut_misses;
            total = total + 1;
            if (cache_hit !== exp_hit) begin
                errors = errors + 1;
                $display("FAIL store addr %h f3=%b: line cached=%b (expected %b)",
                         addr, f3, cache_hit, exp_hit);
            end else begin
                $display("PASS store addr %h f3=%b: line %s, data=%h",
                         addr, f3, exp_hit ? "cached (merge)" : "uncached (no alloc)", d);
            end
            @(posedge clk);
            #1;
            total = total + 1;
            if (dut_hits !== h0 || dut_misses !== m0) begin
                errors = errors + 1;
                $display("FAIL store addr %h: counters moved hits=%0d misses=%0d (was %0d/%0d)",
                         addr, dut_hits, dut_misses, h0, m0);
            end else begin
                $display("PASS store addr %h: counters unmoved (%0d/%0d)",
                         addr, dut_hits, dut_misses);
            end
            model_store(addr, f3, d);
            total = total + 1;
            if (u_mem.mem[addr[9:2]] !== exp_mem[addr[9:2]]) begin
                errors = errors + 1;
                $display("FAIL store addr %h: data_mem word=%h (expected %h)",
                         addr, u_mem.mem[addr[9:2]], exp_mem[addr[9:2]]);
            end else begin
                $display("PASS store addr %h: data_mem word=%h (write-through)",
                         addr, u_mem.mem[addr[9:2]]);
            end
        end
    endtask

    // ---- counters sanity for the group since the last reset -----------------
    task check_group;
        input [8*32-1:0] gname;
        begin
            total = total + 1;
            if (dut_hits + dut_misses !== presentations) begin
                errors = errors + 1;
                $display("FAIL %-24s: hits+misses=%0d, presentations=%0d",
                         gname, dut_hits + dut_misses, presentations);
            end else begin
                $display("PASS %-24s: hits=%0d misses=%0d presentations=%0d (rate %0d%%)",
                         gname, dut_hits, dut_misses, presentations,
                         (presentations == 0) ? 0 : (100 * dut_hits) / presentations);
            end
        end
    endtask

    // ---- stimulus -----------------------------------------------------------
    initial begin
        $display("=== direct-mapped D-cache test ===");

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

        // Preload data_mem (and the model) with distinctive words.
        // Byte 0x99 / 0xCC in word 2 and 0x80 in the halfword test give
        // sign-extension something to bite on.
        for (i = 0; i < 256; i = i + 1) begin
            exp_mem[i] = 32'd0;
            u_mem.mem[i] = 32'd0;
        end
        exp_mem[0]   = 32'h11223344; u_mem.mem[0]   = 32'h11223344;
        exp_mem[1]   = 32'h55667788; u_mem.mem[1]   = 32'h55667788;
        exp_mem[2]   = 32'h99AABBCC; u_mem.mem[2]   = 32'h99AABBCC;
        exp_mem[3]   = 32'hDDEEFF00; u_mem.mem[3]   = 32'hDDEEFF00;
        exp_mem[4]   = 32'h01020304; u_mem.mem[4]   = 32'h01020304;
        exp_mem[5]   = 32'h05060708; u_mem.mem[5]   = 32'h05060708;
        exp_mem[6]   = 32'h090A0B0C; u_mem.mem[6]   = 32'h090A0B0C;
        exp_mem[7]   = 32'h0D0E0F10; u_mem.mem[7]   = 32'h0D0E0F10;
        exp_mem[64]  = 32'hCAFEBABE; u_mem.mem[64]  = 32'hCAFEBABE;
        exp_mem[100] = 32'hDEADBEEF; u_mem.mem[100] = 32'hDEADBEEF;

        // ---- basic: first load misses, second hits; every load size -------
        $display("--- basic miss/hit + load sizes ---");
        load(32'h00000000, 3'b010, 1'b0); // LW word 0: miss
        load(32'h00000000, 3'b010, 1'b1); // LW word 0: hit
        load(32'h00000004, 3'b010, 1'b0); // LW word 1: miss
        load(32'h00000004, 3'b010, 1'b1); // LW word 1: hit
        load(32'h00000008, 3'b010, 1'b0); // LW word 2: miss (caches it)
        load(32'h00000008, 3'b000, 1'b1); // LB byte 0 (0xCC): -52
        load(32'h00000008, 3'b100, 1'b1); // LBU byte 0: 0xCC
        load(32'h0000000B, 3'b000, 1'b1); // LB byte 3 (0x99): -103
        load(32'h00000008, 3'b001, 1'b1); // LH bytes 0-1 (0xBBCC): negative
        load(32'h00000008, 3'b101, 1'b1); // LHU bytes 0-1: 0xBBCC
        load(32'h0000000A, 3'b001, 1'b1); // LH bytes 2-3 (0x99AA): negative
        check_group("basic");

        // ---- loop: 8 words twice; second pass must be above 50% hits -----
        $display("--- loop: 8 words, two passes ---");
        reset_cache;
        for (i = 0; i < 8; i = i + 1)
            load(i * 4, 3'b010, 1'b0); // first pass: 8 misses
        total = total + 1;
        if (dut_misses !== 8 || dut_hits !== 0) begin
            errors = errors + 1;
            $display("FAIL loop pass 1: hits=%0d misses=%0d (expected 0/8)",
                     dut_hits, dut_misses);
        end else begin
            $display("PASS loop pass 1: 0 hits / 8 misses");
        end
        hits_before = dut_hits;
        misses_before = dut_misses;
        for (i = 0; i < 8; i = i + 1)
            load(i * 4, 3'b010, 1'b1); // second pass: 8 hits
        total = total + 1;
        if ((dut_hits - hits_before) * 2 <=
            (dut_hits - hits_before) + (dut_misses - misses_before)) begin
            errors = errors + 1;
            $display("FAIL loop pass 2: %0d hits / %0d presentations, expected above 50%%",
                     dut_hits - hits_before,
                     (dut_hits - hits_before) + (dut_misses - misses_before));
        end else begin
            $display("PASS loop pass 2: %0d hits / %0d presentations (%0d%%)",
                     dut_hits - hits_before,
                     (dut_hits - hits_before) + (dut_misses - misses_before),
                     (100 * (dut_hits - hits_before)) /
                     ((dut_hits - hits_before) + (dut_misses - misses_before)));
        end
        check_group("loop");

        // ---- tag eviction: word 0 vs word 64 (index 0, tags 00 vs 01) -----
        $display("--- tag eviction ---");
        reset_cache;
        load(32'h00000000, 3'b010, 1'b0); // word 0: miss
        load(32'h00000000, 3'b010, 1'b1); // word 0: hit
        load(32'h00000100, 3'b010, 1'b0); // word 64: miss, evicts word 0
        load(32'h00000100, 3'b010, 1'b1); // word 64: hit
        load(32'h00000000, 3'b010, 1'b0); // word 0 was evicted: misses again
        load(32'h00000000, 3'b010, 1'b1); // word 0: hit
        check_group("eviction");

        // ---- byte store to a cached line, then byte load (merge) -----------
        $display("--- byte store/load merge ---");
        reset_cache;
        load(32'h00000008, 3'b010, 1'b0); // LW word 2: miss (caches 0x99AABBCC)
        store(32'h00000009, 3'b000, 32'h0000005A, 1'b1); // SB 0x5A to byte 1
        load(32'h00000009, 3'b000, 1'b1); // LB byte 1: 0x5A
        load(32'h00000008, 3'b010, 1'b1); // LW word 2: 0x99AA5ACC
        load(32'h00000008, 3'b000, 1'b1); // LB byte 0 (0xCC): neighbour kept
        check_group("byte merge");

        // ---- halfword store to a cached line, then halfword load -----------
        $display("--- halfword store/load merge ---");
        reset_cache;
        load(32'h0000000C, 3'b010, 1'b0); // LW word 3: miss (caches 0xDDEEFF00)
        store(32'h0000000C, 3'b001, 32'h00008001, 1'b1); // SH 0x8001, bytes 0-1
        load(32'h0000000C, 3'b001, 1'b1); // LH: 0xFFFF8001 (sign-extended)
        load(32'h0000000C, 3'b101, 1'b1); // LHU: 0x00008001
        load(32'h0000000C, 3'b010, 1'b1); // LW word 3: 0xDDEE8001 (top kept)
        check_group("halfword merge");

        // ---- no-write-allocate: store to an uncached address ---------------
        $display("--- no-write-allocate ---");
        reset_cache;
        store(32'h00000190, 3'b010, 32'h12345678, 1'b0); // SW word 100: no alloc
        load(32'h00000190, 3'b010, 1'b0); // LW word 100: misses first...
        load(32'h00000190, 3'b010, 1'b1); // ...then hits, returns stored value
        check_group("no-write-allocate");

        // ---- reset clears the cache: a cached address misses again ---------
        $display("--- reset clears cache ---");
        reset_cache;
        load(32'h00000000, 3'b010, 1'b0); // word 0: miss after reset
        check_group("reset");

        $display("--------------------------------------------------");
        $display("DCACHE TEST SUMMARY: %0d/%0d passed",
                 total - errors, total);
        if (errors == 0) begin
            $display("ALL TESTS PASSED");
            $finish;
        end else begin
            $display("%0d TEST(S) FAILED", errors);
            $fatal(1, "dcache testbench failed");
        end
    end

endmodule
