//=============================================================================
// matmul_cpu_tb.v — Custom `mmat` instruction test (Day 6).
// RV32I pipelined SoC.
//
// Runs tb/prog_matmul.asm on the pipelined CPU ONLY and checks:
//   - x5  = 0  (clean launch status, cases A and B)
//   - x6  = 0  (status forwarded to the very next instruction from MEM)
//   - x7  = 1  (busy-launch status: mmat issued while the unit runs)
//   - x20-x23 = case A C rows (identity x mixed, golden model)
//   - x24-x27 = case B C rows (all -128 x all -128 -> all 127)
//   - x28-x31 = case B C rows again (busy mmat must not corrupt them)
//   - accelerator ops = 3 (case A, case B, SW-started busy run — the
//     busy mmat must NOT have launched a fourth run)
//   - mmat MEM occupancy = 16 cycles, measured: 6 + 6 + 4
//       clean launch: 1 launch cycle + 4 compute cycles + 1 done cycle
//       busy launch:  4 cycles, not 5 — the mmat's own fetch missed
//       the I-cache, so it reached MEM one cycle later than the
//       SW-started run (the run was already one cycle in when the
//       mmat arrived: 1 cycle of compute already done, 3 left, then
//       the done cycle). The 4-cycle compute time is the
//       accelerator's own measured latency (Day 5); the extra cycles
//       are the pipeline presenting the launch and then presenting
//       done. They are reported as measured, not assumed.
//
// Note: compiling rtl/*.v also elaborates the uninstantiated
// single-cycle CPU as a root, which prints a benign $readmemh
// warning for its default tb/prog_arith.hex. It is not part of
// this test and nothing checks it.
//
// No differential check here: the single-cycle CPU has no accelerator,
// so its registers cannot match. The four old programs still run
// differentially in tb/cpu_pipelined_tb.v and must still pass.
//
// Run from the repo root with Icarus Verilog:
//   iverilog -o sim/matmul_cpu_tb.vvp rtl/*.v tb/matmul_cpu_tb.v
//   vvp sim/matmul_cpu_tb.vvp
//=============================================================================

`timescale 1ns / 1ps

module matmul_cpu_tb;

    reg clk = 0;
    reg rst = 1;

    integer errors = 0;
    integer total  = 0;
    integer cycles = 0;
    integer mmat_mem_cycles = 0;

    // END_PC: the `end` label of prog_matmul.asm (see the asm listing).
    localparam [31:0] END_PC = 32'h000000C4;

    reg reached = 0;

    riscv_cpu_pipelined #(.HEX_FILE("tb/prog_matmul.hex")) pipe (
        .clk(clk), .rst(rst),
        .icache_hits(), .icache_misses(),
        .dcache_hits(), .dcache_misses(),
        .gpio_in(32'd0)
    );

    always #5 clk = ~clk;

    // Count the cycles each mmat spends in MEM (launch + stall + done).
    // is_mmat_out is high for the whole visit, including the launch
    // cycle, so this is the occupancy, not just the stall.
    always @(posedge clk) begin
        if (!rst && pipe.u_ex_mem.is_mmat_out)
            mmat_mem_cycles = mmat_mem_cycles + 1;
    end

    task check_reg;
        input [4:0]  r;
        input [31:0] exp;
        input [8*40-1:0] tname;
        reg [31:0] got;
        begin
            total = total + 1;
            got = pipe.u_regfile.regs[r];
            if (got !== exp) begin
                errors = errors + 1;
                $display("FAIL %-40s : x%0d = %h (expected %h)",
                         tname, r, got, exp);
            end else begin
                $display("PASS %-40s : x%0d = %h", tname, r, exp);
            end
        end
    endtask

    initial begin
        $display("=== mmat instruction test (prog_matmul, pipelined CPU only) ===");

        repeat (2) @(posedge clk);
        #1 rst = 0;

        while (!reached && cycles < 2000) begin
            @(posedge clk);
            #1;
            if (pipe.pc === END_PC) reached = 1;
            cycles = cycles + 1;
        end
        if (!reached) begin
            $display("FAIL: pipelined CPU did not reach end (pc=%h after %0d cycles)",
                     pipe.pc, cycles);
            $fatal(1, "matmul CPU test timed out");
        end
        $display("program reached end after %0d cycles", cycles);

        // Drain: the last loads are still in flight when `jal x0, end`
        // is fetched.
        repeat (8) @(posedge clk);
        #1;

        $display("--- launch status ---");
        check_reg(5'd5, 32'd0, "mmat status clean launch = 0");
        check_reg(5'd6, 32'd0, "status forwarded 1-apart (addi x6) = 0");
        check_reg(5'd7, 32'd1, "mmat status busy launch = 1");

        $display("--- case A: identity x mixed ---");
        check_reg(5'd20, 32'h03000700, "C row 0 = relu(B) row 0");
        check_reg(5'd21, 32'h00000078, "C row 1 = relu(B) row 1");
        check_reg(5'd22, 32'h02020202, "C row 2 = relu(B) row 2");
        check_reg(5'd23, 32'h7F007F00, "C row 3 = relu(B) row 3");

        $display("--- case B: all -128 x all -128 ---");
        check_reg(5'd24, 32'h7F7F7F7F, "C row 0 = 127 (saturated)");
        check_reg(5'd25, 32'h7F7F7F7F, "C row 1 = 127 (saturated)");
        check_reg(5'd26, 32'h7F7F7F7F, "C row 2 = 127 (saturated)");
        check_reg(5'd27, 32'h7F7F7F7F, "C row 3 = 127 (saturated)");

        $display("--- busy case: result uncorrupted ---");
        check_reg(5'd28, 32'h7F7F7F7F, "C row 0 after busy mmat = 127");
        check_reg(5'd29, 32'h7F7F7F7F, "C row 1 after busy mmat = 127");
        check_reg(5'd30, 32'h7F7F7F7F, "C row 2 after busy mmat = 127");
        check_reg(5'd31, 32'h7F7F7F7F, "C row 3 after busy mmat = 127");

        $display("--- accelerator accounting ---");
        total = total + 1;
        if (pipe.u_accel.ops !== 32'd3) begin
            errors = errors + 1;
            $display("FAIL accelerator ops = %0d (expected 3: A, B, SW-started run)",
                     pipe.u_accel.ops);
        end else begin
            $display("PASS accelerator ops = 3 (busy mmat launched nothing)");
        end
        total = total + 1;
        if (mmat_mem_cycles !== 16) begin
            errors = errors + 1;
            $display("FAIL mmat MEM occupancy = %0d cycles (expected 16 = 6 + 6 + 4)",
                     mmat_mem_cycles);
        end else begin
            $display("PASS mmat MEM occupancy = 16 cycles (6 clean + 6 clean + 4 busy)");
        end

        $display("--------------------------------------------------");
        $display("MMAT CPU TEST SUMMARY: %0d/%0d passed",
                 total - errors, total);
        if (errors == 0) begin
            $display("ALL TESTS PASSED");
            $finish;
        end else begin
            $display("%0d TEST(S) FAILED", errors);
            $fatal(1, "matmul CPU testbench failed");
        end
    end

endmodule
