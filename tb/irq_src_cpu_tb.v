//=============================================================================
// irq_src_cpu_tb.v — UART/SPI interrupt sources test (Day 18).
// RV32I pipelined SoC.
//
// Runs tb/prog_irq_src.asm on the pipelined CPU ONLY. Day 17 wired
// timer_irq into source 0 of the interrupt controller; Day 18
// claims source 1 for UART tx_done and source 2 for SPI done, and
// adds write-1-to-clear on STATUS bit 1 in both peripherals so a
// claimed level interrupt can be cleared at the device and drain
// (before Day 18, tx_done/done cleared only when the next byte
// started). The program unmasks sources 1 and 2, opens the global
// gate, starts a UART byte and an SPI transfer back to back, and
// waits until both are pending at once. Checks:
//   - x20 = 0 (PENDING after reset), x21 = 6 (ENABLE readback)
//   - x22 = 0x106 (STATUS with both pending: active bits 1 and 2,
//     irq bit 8 up)
//   - x23 = 2 (first CLAIM: UART source 1 outranks SPI source 2
//     with both pending — priority proven end-to-end, not just in
//     the standalone controller test)
//   - x24 = 2 (second CLAIM: the UART level line re-latched
//     because tx_done was cleared only after the first claim)
//   - x25 = 3 (third CLAIM: SPI source 2), x26 = 3 (its re-latch,
//     cleared at the device the same way)
//   - x27 = 0 (PENDING drained), x28 = 0 (STATUS, irq down),
//     x29 = 0 (CLAIM on empty)
//   - x30 = 0, x31 = 0 (UART/SPI STATUS: not busy, done cleared
//     by the write-1-to-clear stores)
//   - pins: the SoC irq pin rose while both sources were pending
//     and is low again at the end; uart_busy and spi_busy low
//   - D-cache counters = 0 hits / 0 misses: this program makes no
//     RAM load at all, so every peripheral load must have bypassed
//     the cache — a cached STATUS would never see either source.
//
// No differential check: the single-cycle CPU has no interrupt
// controller. The four old programs still run differentially in
// tb/cpu_pipelined_tb.v.
//
// Run from the repo root with Icarus Verilog:
//   iverilog -o sim/irq_src_cpu_tb.vvp rtl/*.v tb/irq_src_cpu_tb.v
//   vvp sim/irq_src_cpu_tb.vvp
//=============================================================================

`timescale 1ns / 1ps

module irq_src_cpu_tb;

    reg clk = 0;
    reg rst = 1;

    integer errors = 0;
    integer total  = 0;
    integer cycles = 0;

    // END_PC: the `end` label of prog_irq_src.asm (see the asm listing).
    localparam [31:0] END_PC = 32'h00000078;

    reg reached = 0;
    wire irq, uart_busy, spi_busy;
    reg  irq_seen = 0;
    wire [31:0] dcache_hits, dcache_misses;

    riscv_cpu_pipelined #(.HEX_FILE("tb/prog_irq_src.hex")) pipe (
        .clk(clk), .rst(rst),
        .icache_hits(), .icache_misses(),
        .dcache_hits(dcache_hits), .dcache_misses(dcache_misses),
        .uart_tx_line(), .uart_busy(uart_busy),
        .spi_sclk(), .spi_mosi(), .spi_miso(1'b0),
        .spi_cs_n(), .spi_busy(spi_busy),
        .timer_irq(),
        .gpio_in(32'd0),
        .gpio_out(), .gpio_oe(),
        .irq(irq)
    );

    always #5 clk = ~clk;

    // With sources 1 and 2 unmasked and the global gate open, the
    // first completion (SPI, 80 cycles) must raise the SoC irq pin.
    always @(posedge clk) begin
        #1;
        if (!rst && irq === 1'b1) irq_seen = 1;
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
        $display("=== IRQ sources test (prog_irq_src, pipelined CPU only) ===");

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
            $fatal(1, "IRQ sources test timed out");
        end
        $display("program reached end after %0d cycles", cycles);
        repeat (8) @(posedge clk);
        #1;

        $display("--- register read-backs ---");
        check32(pipe.u_regfile.regs[20], 32'h000, "x20 PENDING before = 0");
        check32(pipe.u_regfile.regs[21], 32'h006, "x21 ENABLE readback = 6");
        check32(pipe.u_regfile.regs[22], 32'h106, "x22 STATUS both pending = 0x106");
        check32(pipe.u_regfile.regs[23], 32'h002, "x23 first CLAIM UART = 2");
        check32(pipe.u_regfile.regs[24], 32'h002, "x24 second CLAIM re-latched = 2");
        check32(pipe.u_regfile.regs[25], 32'h003, "x25 third CLAIM SPI = 3");
        check32(pipe.u_regfile.regs[26], 32'h003, "x26 fourth CLAIM re-latched = 3");
        check32(pipe.u_regfile.regs[27], 32'h000, "x27 PENDING drained = 0");
        check32(pipe.u_regfile.regs[28], 32'h000, "x28 STATUS after = 0");
        check32(pipe.u_regfile.regs[29], 32'h000, "x29 CLAIM on empty = 0");
        check32(pipe.u_regfile.regs[30], 32'h000, "x30 UART STATUS cleared = 0");
        check32(pipe.u_regfile.regs[31], 32'h000, "x31 SPI STATUS cleared = 0");

        $display("--- pins / decode / cache bypass ---");
        check32({31'd0, irq_seen},  32'd1, "SoC irq pin rose");
        check32({31'd0, irq},       32'd0, "SoC irq low at end");
        check32({31'd0, uart_busy}, 32'd0, "uart_busy low at end");
        check32({31'd0, spi_busy},  32'd0, "spi_busy low at end");
        check32(dcache_misses, 32'd0, "D-cache misses = 0 (no RAM load)");
        check32(dcache_hits,   32'd0, "D-cache hits = 0 (no RAM load)");

        $display("--------------------------------------------------");
        $display("IRQ SRC CPU TEST SUMMARY: %0d/%0d passed", total - errors, total);
        if (errors == 0) begin
            $display("ALL TESTS PASSED");
            $finish;
        end else begin
            $display("%0d TEST(S) FAILED", errors);
            $fatal(1, "IRQ sources testbench failed");
        end
    end

endmodule
