//=============================================================================
// timer_cpu_tb.v — timer wired into MEM test (Day 13).
// RV32I pipelined SoC.
//
// Runs tb/prog_timer.asm on the pipelined CPU ONLY. The program sets
// COMPARE = 10, COUNT = 0, CTRL = enable + irq_enable (one-shot) at
// 0x60000000, polls STATUS until the match latches, reads back the
// held COUNT and the self-cleared enable, clears the match with
// write-1-to-clear, probes an unmapped offset, and does one plain
// RAM store/load. Checks:
//   - x20 = 0, x21 = 0 (STATUS/COUNT before), x22 = 10 (COMPARE)
//   - x23 = 1 (STATUS after match: match=1, enable mirror=0)
//   - x24 = 10 (COUNT held at COMPARE in one-shot mode)
//   - x25 = 4 (CTRL: irq_enable only, enable self-cleared)
//   - x26 = 0 (STATUS after write-1-to-clear)
//   - x27 = 0 (unmapped offset), x28 = 0 (store there ignored)
//   - x29 = 42 (plain RAM still works through the decode)
//   - timer_irq pin: asserted while the match was latched and
//     irq_enable set (seen high at some point), low again at the end
//     after the driver cleared the match
//   - D-cache counters = 1 hit / 1 miss: the ONLY load the cache may
//     see is the RAM load. Every STATUS/COUNT poll must bypass it —
//     STATUS cached would go stale and the poll loop would never see
//     the match latch.
//
// No differential check: the single-cycle CPU has no timer. The four
// old programs still run differentially in tb/cpu_pipelined_tb.v.
//
// Run from the repo root with Icarus Verilog:
//   iverilog -o sim/timer_cpu_tb.vvp rtl/*.v tb/timer_cpu_tb.v
//   vvp sim/timer_cpu_tb.vvp
//=============================================================================

`timescale 1ns / 1ps

module timer_cpu_tb;

    reg clk = 0;
    reg rst = 1;

    integer errors = 0;
    integer total  = 0;
    integer cycles = 0;

    // END_PC: the `end` label of prog_timer.asm (see the asm listing).
    localparam [31:0] END_PC = 32'h00000064;

    reg reached = 0;
    wire timer_irq;
    reg  irq_seen = 0;
    wire [31:0] dcache_hits, dcache_misses;

    riscv_cpu_pipelined #(.HEX_FILE("tb/prog_timer.hex")) pipe (
        .clk(clk), .rst(rst),
        .icache_hits(), .icache_misses(),
        .dcache_hits(dcache_hits), .dcache_misses(dcache_misses),
        .uart_tx_line(), .uart_busy(),
        .spi_sclk(), .spi_mosi(), .spi_miso(1'b0),
        .spi_cs_n(), .spi_busy(),
        .timer_irq(timer_irq),
        .gpio_in(32'd0)
    );

    always #5 clk = ~clk;

    // The irq pin must rise while the match is latched (irq_enable is
    // set by the driver) and fall again once STATUS is cleared.
    always @(posedge clk) begin
        #1;
        if (!rst && timer_irq) irq_seen = 1;
    end

    task check32;
        input [31:0] got;
        input [31:0] exp;
        input [8*48-1:0] tname;
        begin
            total = total + 1;
            if (got !== exp) begin
                errors = errors + 1;
                $display("FAIL %-48s : got %h (expected %h)", tname, got, exp);
            end else begin
                $display("PASS %-48s : %h", tname, exp);
            end
        end
    endtask

    initial begin
        $display("=== Timer in MEM test (prog_timer, pipelined CPU only) ===");

        repeat (2) @(posedge clk);
        #1 rst = 0;

        while (!reached && cycles < 5000) begin
            @(posedge clk);
            #1;
            if (pipe.pc === END_PC) reached = 1;
            cycles = cycles + 1;
        end
        if (!reached) begin
            $display("FAIL: pipelined CPU did not reach end (pc=%h after %0d cycles)",
                     pipe.pc, cycles);
            $fatal(1, "Timer CPU test timed out");
        end
        $display("program reached end after %0d cycles", cycles);
        repeat (8) @(posedge clk);
        #1;

        $display("--- register read-backs ---");
        check32(pipe.u_regfile.regs[20], 32'd0,  "x20 STATUS before = 0");
        check32(pipe.u_regfile.regs[21], 32'd0,  "x21 COUNT before = 0");
        check32(pipe.u_regfile.regs[22], 32'd10, "x22 COMPARE readback = 10");
        check32(pipe.u_regfile.regs[23], 32'd1,  "x23 STATUS match=1 enable=0");
        check32(pipe.u_regfile.regs[24], 32'd10, "x24 COUNT held at COMPARE");
        check32(pipe.u_regfile.regs[25], 32'd4,  "x25 CTRL irq_enable only");
        check32(pipe.u_regfile.regs[26], 32'd0,  "x26 STATUS after W1C = 0");
        check32(pipe.u_regfile.regs[27], 32'd0,  "x27 unmapped offset = 0");
        check32(pipe.u_regfile.regs[28], 32'd0,  "x28 unmapped store ignored");
        check32(pipe.u_regfile.regs[29], 32'd42, "x29 plain RAM load = 42");

        $display("--- irq pin / decode / cache bypass ---");
        check32({31'd0, irq_seen},  32'd1, "timer_irq asserted on match");
        check32({31'd0, timer_irq}, 32'd0, "timer_irq low after clear");
        check32(dcache_misses, 32'd1, "D-cache misses = 1 (RAM load only)");
        check32(dcache_hits,   32'd1, "D-cache hits = 1 (re-presentation)");

        $display("--------------------------------------------------");
        $display("TIMER CPU TEST SUMMARY: %0d/%0d passed", total - errors, total);
        if (errors == 0) begin
            $display("ALL TESTS PASSED");
            $finish;
        end else begin
            $display("%0d TEST(S) FAILED", errors);
            $fatal(1, "Timer CPU testbench failed");
        end
    end

endmodule
