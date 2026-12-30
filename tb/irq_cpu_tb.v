//=============================================================================
// irq_cpu_tb.v — interrupt controller wired into MEM test (Day 17).
// RV32I pipelined SoC.
//
// Runs tb/prog_irq.asm on the pipelined CPU ONLY. The program unmasks
// source 0 at 0x90000000 while the global gate stays closed, starts
// a timer one-shot, and lets timer_irq land in PENDING behind the
// closed gate; then it opens CTRL, claims the interrupt, clears the
// timer match, claims the re-latched level line a second time, and
// does one plain RAM store/load. Checks:
//   - x20 = 0, x21 = 0 (PENDING/ENABLE after reset)
//   - x22 = 1 (ENABLE readback), x23 = 0 (CTRL gate closed)
//   - x24 = 0x001 (STATUS after match: active bit 0, irq bit 8 = 0
//     behind the closed global gate)
//   - x25 = 0x101 (STATUS after opening CTRL: irq up, no extra
//     cycle — the very next load sees it)
//   - x26 = 1 (first CLAIM, id+1), x27 = 1 (second CLAIM: the
//     level line re-latched because the timer flag was cleared
//     only after the first claim)
//   - x28 = 0 (PENDING drained), x29 = 0 (STATUS, irq down),
//     x30 = 0 (CLAIM on empty)
//   - x31 = 42 (plain RAM still works through the decode)
//   - pins: timer_irq rose on the match, the SoC irq pin rose once
//     the gate opened, and both are low again at the end
//   - D-cache counters = 1 hit / 1 miss: the ONLY load the cache may
//     see is the RAM load. Every timer/controller load must bypass
//     it — a cached PENDING or STATUS would never see the interrupt.
//
// No differential check: the single-cycle CPU has no interrupt
// controller. The four old programs still run differentially in
// tb/cpu_pipelined_tb.v.
//
// Run from the repo root with Icarus Verilog:
//   iverilog -o sim/irq_cpu_tb.vvp rtl/*.v tb/irq_cpu_tb.v
//   vvp sim/irq_cpu_tb.vvp
//=============================================================================

`timescale 1ns / 1ps

module irq_cpu_tb;

    reg clk = 0;
    reg rst = 1;

    integer errors = 0;
    integer total  = 0;
    integer cycles = 0;

    // END_PC: the `end` label of prog_irq.asm (see the asm listing).
    localparam [31:0] END_PC = 32'h00000074;

    reg reached = 0;
    wire timer_irq, irq;
    reg  timer_irq_seen = 0;
    reg  irq_seen = 0;
    wire [31:0] dcache_hits, dcache_misses;

    riscv_cpu_pipelined #(.HEX_FILE("tb/prog_irq.hex")) pipe (
        .clk(clk), .rst(rst),
        .icache_hits(), .icache_misses(),
        .dcache_hits(dcache_hits), .dcache_misses(dcache_misses),
        .uart_tx_line(), .uart_busy(),
        .spi_sclk(), .spi_mosi(), .spi_miso(1'b0),
        .spi_cs_n(), .spi_busy(),
        .timer_irq(timer_irq),
        .gpio_in(32'd0),
        .gpio_out(), .gpio_oe(),
        .irq(irq)
    );

    always #5 clk = ~clk;

    // The timer match must raise timer_irq, and opening the global
    // gate with the bit already pending must raise the SoC irq pin.
    always @(posedge clk) begin
        #1;
        if (!rst && timer_irq === 1'b1) timer_irq_seen = 1;
        if (!rst && irq === 1'b1)       irq_seen = 1;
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
        $display("=== IRQ controller in MEM test (prog_irq, pipelined CPU only) ===");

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
            $fatal(1, "IRQ CPU test timed out");
        end
        $display("program reached end after %0d cycles", cycles);
        repeat (8) @(posedge clk);
        #1;

        $display("--- register read-backs ---");
        check32(pipe.u_regfile.regs[20], 32'h000, "x20 PENDING before = 0");
        check32(pipe.u_regfile.regs[21], 32'h000, "x21 ENABLE before = 0");
        check32(pipe.u_regfile.regs[22], 32'h001, "x22 ENABLE readback = 1");
        check32(pipe.u_regfile.regs[23], 32'h000, "x23 CTRL before = 0");
        check32(pipe.u_regfile.regs[24], 32'h001, "x24 STATUS gated = 0x001");
        check32(pipe.u_regfile.regs[25], 32'h101, "x25 STATUS gate open = 0x101");
        check32(pipe.u_regfile.regs[26], 32'h001, "x26 first CLAIM = 1");
        check32(pipe.u_regfile.regs[27], 32'h001, "x27 second CLAIM re-latched = 1");
        check32(pipe.u_regfile.regs[28], 32'h000, "x28 PENDING drained = 0");
        check32(pipe.u_regfile.regs[29], 32'h000, "x29 STATUS after = 0");
        check32(pipe.u_regfile.regs[30], 32'h000, "x30 CLAIM on empty = 0");
        check32(pipe.u_regfile.regs[31], 32'd42,  "x31 plain RAM load = 42");

        $display("--- pins / decode / cache bypass ---");
        check32({31'd0, timer_irq_seen}, 32'd1, "timer_irq rose on match");
        check32({31'd0, irq_seen},       32'd1, "SoC irq pin rose");
        check32({31'd0, timer_irq},      32'd0, "timer_irq low at end");
        check32({31'd0, irq},            32'd0, "SoC irq low at end");
        check32(dcache_misses, 32'd1, "D-cache misses = 1 (RAM load only)");
        check32(dcache_hits,   32'd1, "D-cache hits = 1 (re-presentation)");

        $display("--------------------------------------------------");
        $display("IRQ CPU TEST SUMMARY: %0d/%0d passed", total - errors, total);
        if (errors == 0) begin
            $display("ALL TESTS PASSED");
            $finish;
        end else begin
            $display("%0d TEST(S) FAILED", errors);
            $fatal(1, "IRQ CPU testbench failed");
        end
    end

endmodule
