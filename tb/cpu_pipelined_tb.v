//=============================================================================
// cpu_pipelined_tb.v — Full-CPU test for the 5-stage pipelined CPU.
// RV32I pipelined SoC.
//
// Runs four programs on the pipelined CPU and checks the final register
// file and data memory against the expected values (the same values the
// single-cycle testbenches check):
//
//   prog_arith  — arithmetic, logic, shifts, compares, every load/store
//                 size (END_PC 0x78).
//   prog_branch — branches (all six kinds) and jumps JAL/JALR
//                 (END_PC 0x84).
//   prog_lui    — LUI/AUIPC, shifts, compares (END_PC 0x4C).
//   prog_hazard — directed hazard tests: 1/2/3-apart forwarding,
//                 load-use stall, forwarded store data, load feeding a
//                 branch (END_PC 0x5C).
//
// Differential check (the professional piece): each program also runs
// on the finished single-cycle CPU, and the full register file (x0-x31)
// and the full data memory (256 words) of the pipelined CPU must match
// the single-cycle CPU exactly. Any mismatch is a FAIL.
//
// The testbench waits until every pipelined CPU has reached its `end`
// label, then waits 8 more cycles so the pipeline drains (the last real
// instructions are still in flight when the `jal x0, end` is fetched),
// then checks.
//
// Run from the repo root with Icarus Verilog:
//   iverilog -o sim/cpu_pipelined_tb.vvp rtl/*.v tb/cpu_pipelined_tb.v
//   vvp sim/cpu_pipelined_tb.vvp
//=============================================================================

`timescale 1ns / 1ps

module cpu_pipelined_tb;

    reg clk = 0;
    reg rst = 1;

    integer errors = 0;
    integer total  = 0;
    integer cycles = 0;
    integer i;

    // Reached flags: a pipelined CPU's PC oscillates between `end` and
    // `end`+4 once it loops on `jal x0, end` (the fall-through word is
    // fetched, then flushed when the JAL resolves in ID), so "pc ==
    // END_PC right now" is not a stable test — latch the first sighting.
    reg reached_arith = 0;
    reg reached_branch = 0;
    reg reached_lui = 0;
    reg reached_hazard = 0;

    // ---- pipelined CPUs under test -----------------------------------------
    wire [31:0] arith_hits, arith_misses;
    wire [31:0] branch_hits, branch_misses;
    wire [31:0] lui_hits, lui_misses;
    wire [31:0] hazard_hits, hazard_misses;
    wire [31:0] arith_dhits, arith_dmisses;
    wire [31:0] branch_dhits, branch_dmisses;
    wire [31:0] lui_dhits, lui_dmisses;
    wire [31:0] hazard_dhits, hazard_dmisses;
    riscv_cpu_pipelined #(.HEX_FILE("tb/prog_arith.hex")) pipe_arith (
        .clk(clk), .rst(rst),
        .icache_hits(arith_hits), .icache_misses(arith_misses),
        .dcache_hits(arith_dhits), .dcache_misses(arith_dmisses),
        .gpio_in(32'd0)
    );
    riscv_cpu_pipelined #(.HEX_FILE("tb/prog_branch.hex")) pipe_branch (
        .clk(clk), .rst(rst),
        .icache_hits(branch_hits), .icache_misses(branch_misses),
        .dcache_hits(branch_dhits), .dcache_misses(branch_dmisses),
        .gpio_in(32'd0)
    );
    riscv_cpu_pipelined #(.HEX_FILE("tb/prog_lui.hex")) pipe_lui (
        .clk(clk), .rst(rst),
        .icache_hits(lui_hits), .icache_misses(lui_misses),
        .dcache_hits(lui_dhits), .dcache_misses(lui_dmisses),
        .gpio_in(32'd0)
    );
    riscv_cpu_pipelined #(.HEX_FILE("tb/prog_hazard.hex")) pipe_hazard (
        .clk(clk), .rst(rst),
        .icache_hits(hazard_hits), .icache_misses(hazard_misses),
        .dcache_hits(hazard_dhits), .dcache_misses(hazard_dmisses),
        .gpio_in(32'd0)
    );

    // ---- single-cycle golden models (same programs) -------------------------
    riscv_cpu #(.HEX_FILE("tb/prog_arith.hex")) gold_arith (
        .clk(clk), .rst(rst)
    );
    riscv_cpu #(.HEX_FILE("tb/prog_branch.hex")) gold_branch (
        .clk(clk), .rst(rst)
    );
    riscv_cpu #(.HEX_FILE("tb/prog_lui.hex")) gold_lui (
        .clk(clk), .rst(rst)
    );
    riscv_cpu #(.HEX_FILE("tb/prog_hazard.hex")) gold_hazard (
        .clk(clk), .rst(rst)
    );

    always #5 clk = ~clk;

    // ---- check tasks -------------------------------------------------------
    // dut_sel: 0 = arith, 1 = branch, 2 = lui, 3 = hazard.
    task check_reg;
        input [2:0]  dut_sel;
        input [4:0]  r;
        input [31:0] exp;
        input [8*32-1:0] tname;
        reg [31:0] got;
        begin
            total = total + 1;
            case (dut_sel)
                3'd0: got = pipe_arith.u_regfile.regs[r];
                3'd1: got = pipe_branch.u_regfile.regs[r];
                3'd2: got = pipe_lui.u_regfile.regs[r];
                default: got = pipe_hazard.u_regfile.regs[r];
            endcase
            if (got !== exp) begin
                errors = errors + 1;
                $display("FAIL %-32s : x%0d = %h (expected %h)",
                         tname, r, got, exp);
            end else begin
                $display("PASS %-32s : x%0d = %h", tname, r, exp);
            end
        end
    endtask

    task check_mem;
        input [2:0]  dut_sel;
        input [7:0]  word;
        input [31:0] exp;
        input [8*32-1:0] tname;
        reg [31:0] got;
        begin
            total = total + 1;
            case (dut_sel)
                3'd0: got = pipe_arith.u_dmem.mem[word];
                3'd1: got = pipe_branch.u_dmem.mem[word];
                3'd2: got = pipe_lui.u_dmem.mem[word];
                default: got = pipe_hazard.u_dmem.mem[word];
            endcase
            if (got !== exp) begin
                errors = errors + 1;
                $display("FAIL %-32s : mem[%0d] = %h (expected %h)",
                         tname, word, got, exp);
            end else begin
                $display("PASS %-32s : mem[%0d] = %h", tname, word, exp);
            end
        end
    endtask

    // Differential check: full register file + full data memory of the
    // pipelined CPU must equal the single-cycle golden model. Only
    // mismatches are printed; the summary counts the comparisons.
    task check_diff;
        input [2:0] dut_sel;
        input [8*32-1:0] tname;
        integer k;
        integer diff_errors;
        integer diff_total;
        reg [31:0] got_r, want_r, got_m, want_m;
        begin
            diff_errors = 0;
            diff_total = 0;
            for (k = 0; k < 32; k = k + 1) begin
                diff_total = diff_total + 1;
                case (dut_sel)
                    3'd0: begin
                        got_r = pipe_arith.u_regfile.regs[k];
                        want_r = gold_arith.u_regfile.regs[k];
                    end
                    3'd1: begin
                        got_r = pipe_branch.u_regfile.regs[k];
                        want_r = gold_branch.u_regfile.regs[k];
                    end
                    3'd2: begin
                        got_r = pipe_lui.u_regfile.regs[k];
                        want_r = gold_lui.u_regfile.regs[k];
                    end
                    default: begin
                        got_r = pipe_hazard.u_regfile.regs[k];
                        want_r = gold_hazard.u_regfile.regs[k];
                    end
                endcase
                if (got_r !== want_r) begin
                    diff_errors = diff_errors + 1;
                    $display("FAIL DIFF %-24s : x%0d pipe=%h gold=%h",
                             tname, k, got_r, want_r);
                end
            end
            for (k = 0; k < 256; k = k + 1) begin
                diff_total = diff_total + 1;
                case (dut_sel)
                    3'd0: begin
                        got_m = pipe_arith.u_dmem.mem[k];
                        want_m = gold_arith.u_dmem.mem[k];
                    end
                    3'd1: begin
                        got_m = pipe_branch.u_dmem.mem[k];
                        want_m = gold_branch.u_dmem.mem[k];
                    end
                    3'd2: begin
                        got_m = pipe_lui.u_dmem.mem[k];
                        want_m = gold_lui.u_dmem.mem[k];
                    end
                    default: begin
                        got_m = pipe_hazard.u_dmem.mem[k];
                        want_m = gold_hazard.u_dmem.mem[k];
                    end
                endcase
                if (got_m !== want_m) begin
                    diff_errors = diff_errors + 1;
                    $display("FAIL DIFF %-24s : mem[%0d] pipe=%h gold=%h",
                             tname, k, got_m, want_m);
                end
            end
            total = total + diff_total;
            errors = errors + diff_errors;
            $display("DIFF %-24s : %0d/%0d match",
                     tname, diff_total - diff_errors, diff_total);
        end
    endtask

    // ---- stimulus -----------------------------------------------------------
    initial begin
        $display("=== RV32I pipelined CPU test (4 programs + differential) ===");

        // Hold reset for two clocks, then let all CPUs run.
        repeat (2) @(posedge clk);
        #1 rst = 0;

        // Wait until every pipelined CPU has fetched its `end` label
        // at least once (see the reached-flag note above).
        while (!(reached_arith && reached_branch && reached_lui &&
                 reached_hazard) && cycles < 2000) begin
            @(posedge clk);
            #1;
            if (pipe_arith.pc === 32'h00000078) reached_arith = 1;
            if (pipe_branch.pc === 32'h00000084) reached_branch = 1;
            if (pipe_lui.pc === 32'h0000004C) reached_lui = 1;
            if (pipe_hazard.pc === 32'h0000005C) reached_hazard = 1;
            cycles = cycles + 1;
        end
        if (cycles >= 2000) begin
            $display("FAIL: pipelined CPUs did not reach end (reached arith=%b branch=%b lui=%b hazard=%b, pc arith=%h branch=%h lui=%h hazard=%h after %0d cycles)",
                     reached_arith, reached_branch, reached_lui,
                     reached_hazard, pipe_arith.pc, pipe_branch.pc,
                     pipe_lui.pc, pipe_hazard.pc, cycles);
            $fatal(1, "pipelined CPU test timed out");
        end
        $display("all programs reached end after %0d cycles", cycles);

        // Drain: the last real instructions are still in flight when
        // the `jal x0, end` is fetched (it writes x0, so looping on it
        // is harmless).
        repeat (8) @(posedge clk);
        #1;

        // ---- I-cache counters ------------------------------------------------
        // Every program must have missed at least once (the refill path
        // was exercised), and prog_branch — whose 3-instruction loop
        // runs 5 times — must hit more than it misses. The counters
        // also count the re-presentation after each miss and the
        // `jal x0, end` loop the CPUs sit in while the others finish,
        // so the rates are a whole-run measure, not a per-pass one.
        $display("--- I-cache counters (whole run) ---");
        $display("arith  : hits=%0d misses=%0d", arith_hits, arith_misses);
        $display("branch : hits=%0d misses=%0d", branch_hits, branch_misses);
        $display("lui    : hits=%0d misses=%0d", lui_hits, lui_misses);
        $display("hazard : hits=%0d misses=%0d", hazard_hits, hazard_misses);
        total = total + 1;
        if (arith_misses == 0 || branch_misses == 0 ||
            lui_misses == 0 || hazard_misses == 0) begin
            errors = errors + 1;
            $display("FAIL icache: a program never missed (refill path not exercised)");
        end else begin
            $display("PASS icache: every program missed at least once");
        end
        total = total + 1;
        if (branch_hits * 2 <= branch_hits + branch_misses) begin
            errors = errors + 1;
            $display("FAIL icache: branch hit rate %0d%% (hits=%0d, misses=%0d), expected above 50%%",
                     (100 * branch_hits) / (branch_hits + branch_misses),
                     branch_hits, branch_misses);
        end else begin
            $display("PASS icache: branch hit rate %0d%% (hits=%0d, misses=%0d)",
                     (100 * branch_hits) / (branch_hits + branch_misses),
                     branch_hits, branch_misses);
        end

        // ---- D-cache counters (display only — loads only, so the
        //      branch and lui programs, which do no loads, read 0/0) -----
        $display("--- D-cache counters (whole run, loads only) ---");
        $display("arith  : hits=%0d misses=%0d", arith_dhits, arith_dmisses);
        $display("branch : hits=%0d misses=%0d", branch_dhits, branch_dmisses);
        $display("lui    : hits=%0d misses=%0d", lui_dhits, lui_dmisses);
        $display("hazard : hits=%0d misses=%0d", hazard_dhits, hazard_dmisses);

        // ---- prog_arith: same expectations as tb/cpu_arith_tb.v ------------
        $display("--- prog_arith ---");
        check_reg(3'd0, 5'd3,  32'd35,         "arith x3 = 10+25");
        check_reg(3'd0, 5'd4,  32'd15,         "arith x4 = 25-10");
        check_reg(3'd0, 5'd5,  32'd3,          "arith x5 = 35&15");
        check_reg(3'd0, 5'd6,  32'd47,         "arith x6 = 35|15");
        check_reg(3'd0, 5'd7,  32'd44,         "arith x7 = 35^15");
        check_reg(3'd0, 5'd8,  32'd40,         "arith x8 = 10<<2");
        check_reg(3'd0, 5'd9,  32'd12,         "arith x9 = 25>>1");
        check_reg(3'd0, 5'd10, 32'hFFFFFFFC,   "arith x10 = -8>>1 = -4");
        check_reg(3'd0, 5'd11, 32'd1,          "arith x11 = SLT(10<25)");
        check_reg(3'd0, 5'd12, 32'd0,          "arith x12 = SLTU(25<10)");
        check_reg(3'd0, 5'd13, 32'd35,         "arith x13 = lw mem[0]");
        check_reg(3'd0, 5'd14, 32'd15,         "arith x14 = lw mem[4]");
        check_reg(3'd0, 5'd15, 32'd35,         "arith x15 = lb mem[8]");
        check_reg(3'd0, 5'd16, 32'd10,         "arith x16 = lbu mem[9]");
        check_reg(3'd0, 5'd17, 32'd35,         "arith x17 = lh mem[12]");
        check_reg(3'd0, 5'd18, 32'hFFFFFFFF,   "arith x18 = -1");
        check_reg(3'd0, 5'd19, 32'hFFFFFFFF,   "arith x19 = lb sign-extend");
        check_reg(3'd0, 5'd20, 32'd255,        "arith x20 = lbu zero-extend");
        check_reg(3'd0, 5'd21, 32'hFFFFFFFF,   "arith x21 = lh sign-extend");
        check_reg(3'd0, 5'd22, 32'd65535,      "arith x22 = lhu zero-extend");
        check_mem(3'd0, 8'd0, 32'd35,          "arith mem word 0 = 35");
        check_mem(3'd0, 8'd1, 32'd15,          "arith mem word 1 = 15");
        check_mem(3'd0, 8'd2, 32'h00000A23,    "arith mem word 2 = bytes");
        check_mem(3'd0, 8'd3, 32'd35,          "arith mem word 3 = 35");
        check_mem(3'd0, 8'd4, 32'd0,           "arith mem word 4 = 0");
        check_mem(3'd0, 8'd5, 32'hFFFFFFFF,    "arith mem word 5 = -1");

        // ---- prog_branch: same expectations as tb/cpu_branch_tb.v ----------
        $display("--- prog_branch ---");
        check_reg(3'd1, 5'd1,  32'd5,          "branch x1 counter = 5");
        check_reg(3'd1, 5'd2,  32'd5,          "branch x2 limit = 5");
        check_reg(3'd1, 5'd3,  32'd15,         "branch x3 sum = 15");
        check_reg(3'd1, 5'd4,  32'd7,          "branch x4 BEQ taken");
        check_reg(3'd1, 5'd5,  32'd8,          "branch x5 BNE not taken");
        check_reg(3'd1, 5'd6,  32'hFFFFFFFD,   "branch x6 = -3");
        check_reg(3'd1, 5'd7,  32'd2,          "branch x7 = 2");
        check_reg(3'd1, 5'd8,  32'd11,         "branch x8 BLT taken");
        check_reg(3'd1, 5'd9,  32'd12,         "branch x9 BLTU taken");
        check_reg(3'd1, 5'd10, 32'd13,         "branch x10 BGE taken");
        check_reg(3'd1, 5'd11, 32'd14,         "branch x11 BGEU taken");
        check_reg(3'd1, 5'd12, 32'h00000068,   "branch x12 JAL return addr");
        check_reg(3'd1, 5'd13, 32'd15,         "branch x13 after JAL");
        check_reg(3'd1, 5'd14, 32'h00000080,   "branch x14 JALR target addr");
        check_reg(3'd1, 5'd15, 32'h0000007C,   "branch x15 JALR return addr");
        check_reg(3'd1, 5'd16, 32'd16,         "branch x16 after JALR");

        // ---- prog_lui: same expectations as tb/cpu_lui_tb.v ----------------
        $display("--- prog_lui ---");
        check_reg(3'd2, 5'd1,  32'h12345678,   "lui x1 = 0x12345678");
        check_reg(3'd2, 5'd2,  32'h00000008,   "lui x2 = AUIPC address");
        check_reg(3'd2, 5'd3,  32'h34567800,   "lui x3 = x1 << 8");
        check_reg(3'd2, 5'd4,  32'h00123456,   "lui x4 = x1 >> 8 logical");
        check_reg(3'd2, 5'd5,  32'h00123456,   "lui x5 = x1 >> 8 arith (+ve)");
        check_reg(3'd2, 5'd6,  32'hFFFFFF00,   "lui x6 = -256");
        check_reg(3'd2, 5'd7,  32'hFFFFFFF0,   "lui x7 = -256 >> 4 = -16");
        check_reg(3'd2, 5'd8,  32'h0FFFFFF0,   "lui x8 = 0xFFFFFF00 >> 4");
        check_reg(3'd2, 5'd9,  32'd1,          "lui x9 = SLT(-256 < x1)");
        check_reg(3'd2, 5'd10, 32'd0,          "lui x10 = SLTU(x6 < x1)");
        check_reg(3'd2, 5'd11, 32'd0,          "lui x11 = SLT(x1 < x6)");
        check_reg(3'd2, 5'd12, 32'd1,          "lui x12 = SLTU(x1 < x6)");
        check_reg(3'd2, 5'd14, 32'h91A2B3C0,   "lui x14 = x1 << 3 (reg)");
        check_reg(3'd2, 5'd15, 32'h02468ACF,   "lui x15 = x1 >> 3 (reg)");
        check_reg(3'd2, 5'd16, 32'hFFFFFFE0,   "lui x16 = -256 >> 3 = -32");
        check_reg(3'd2, 5'd17, 32'hFFFFF000,   "lui x17 = LUI 0xFFFFF");
        check_reg(3'd2, 5'd18, 32'hFFFFEFFF,   "lui x18 = x17 - 1");

        // ---- prog_hazard: directed hazard tests ------------------------------
        $display("--- prog_hazard ---");
        check_reg(3'd3, 5'd5,  32'd7,          "hazard x5 = 7");
        check_reg(3'd3, 5'd6,  32'd14,         "hazard x6 3-apart = 14");
        check_reg(3'd3, 5'd7,  32'd14,         "hazard x7 = 14");
        check_reg(3'd3, 5'd8,  32'd42,         "hazard x8 = 42");
        check_reg(3'd3, 5'd9,  32'd42,         "hazard x9 = lw mem[0]");
        check_reg(3'd3, 5'd10, 32'd84,         "hazard x10 load-use = 84");
        check_reg(3'd3, 5'd11, 32'd99,         "hazard x11 = 99");
        check_reg(3'd3, 5'd12, 32'd55,         "hazard x12 = 55");
        check_reg(3'd3, 5'd13, 32'd1,          "hazard x13 = 1");
        check_reg(3'd3, 5'd14, 32'd42,         "hazard x14 = lw mem[0]");
        check_reg(3'd3, 5'd15, 32'd77,         "hazard x15 branch taken = 77");
        check_reg(3'd3, 5'd16, 32'd3,          "hazard x16 = 3");
        check_reg(3'd3, 5'd17, 32'd6,          "hazard x17 1-apart = 6");
        check_reg(3'd3, 5'd18, 32'd5,          "hazard x18 = 5");
        check_reg(3'd3, 5'd19, 32'd6,          "hazard x19 = 6");
        check_reg(3'd3, 5'd20, 32'd11,         "hazard x20 2-apart = 11");
        check_mem(3'd3, 8'd0, 32'd42,          "hazard mem word 0 = 42");
        check_mem(3'd3, 8'd1, 32'd99,          "hazard mem word 1 = 99");
        check_mem(3'd3, 8'd2, 32'd55,          "hazard mem word 2 = 55");

        // ---- differential: pipelined vs single-cycle, all four programs -----
        $display("--- differential vs single-cycle ---");
        check_diff(3'd0, "arith");
        check_diff(3'd1, "branch");
        check_diff(3'd2, "lui");
        check_diff(3'd3, "hazard");

        $display("--------------------------------------------------");
        $display("PIPELINED CPU TEST SUMMARY: %0d/%0d passed",
                 total - errors, total);
        if (errors == 0) begin
            $display("ALL TESTS PASSED");
            $finish;
        end else begin
            $display("%0d TEST(S) FAILED", errors);
            $fatal(1, "pipelined CPU testbench failed");
        end
    end

endmodule
