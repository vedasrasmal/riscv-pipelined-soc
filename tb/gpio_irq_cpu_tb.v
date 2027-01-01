//=============================================================================
// gpio_irq_cpu_tb.v — GPIO rising-edge interrupt source test (Day 19).
// RV32I pipelined SoC.
//
// Runs tb/prog_gpio_irq.asm on the pipelined CPU ONLY. Day 18 put
// UART tx_done on source 1 and SPI done on source 2; Day 19 claims
// source 3 for GPIO rising edges: the GPIO latches a rising edge
// of a synchronised pin into IRQ_STATUS and holds its irq line
// high until software clears the edge write-1-to-clear. The
// program unmasks source 3, opens the global gate, enables pin 4
// in the GPIO and polls the controller STATUS; this testbench
// raises pin 4 once it sees the GPIO IRQ_EN write land (so the
// edge is a real pin transition after enabling, not a level that
// was already there) and holds it high. Checks:
//   - x20 = 0 (PENDING after reset), x21 = 8 (ENABLE readback),
//     x22 = 16 (GPIO IRQ_EN readback)
//   - x23 = 0x108 (controller STATUS: active bit 3, irq bit 8 up)
//   - x24 = 4 (first CLAIM: source 3, id + 1)
//   - x25 = 16 (GPIO IRQ_STATUS: pin 4 edge latched at the device)
//   - x26 = 4 (second CLAIM: the held GPIO line re-latched in the
//     controller because the edge was cleared only after the
//     first claim — the Day 17/18 drain contract)
//   - x27 = 0 (PENDING drained), x28 = 0 (STATUS, irq down),
//     x29 = 0 (CLAIM on empty)
//   - x30 = 0 (GPIO IRQ_STATUS cleared), x31 = 16 (DATA_IN: pin 4
//     still high, only the latched edge was cleared)
//   - pins: the SoC irq pin rose while the edge was pending and
//     is low again at the end, with pin 4 still driven high
//   - D-cache counters = 0 hits / 0 misses: this program makes no
//     RAM load at all, so every peripheral load must have bypassed
//     the cache — a cached STATUS would never see the edge.
//
// No differential check: the single-cycle CPU has no interrupt
// controller or GPIO window. The four old programs still run
// differentially in tb/cpu_pipelined_tb.v.
//
// Run from the repo root with Icarus Verilog:
//   iverilog -o sim/gpio_irq_cpu_tb.vvp rtl/*.v tb/gpio_irq_cpu_tb.v
//   vvp sim/gpio_irq_cpu_tb.vvp
//=============================================================================

`timescale 1ns / 1ps

module gpio_irq_cpu_tb;

    reg clk = 0;
    reg rst = 1;

    integer errors = 0;
    integer total  = 0;
    integer cycles = 0;

    // END_PC: the `end` label of prog_gpio_irq.asm (see the asm listing).
    localparam [31:0] END_PC = 32'h00000060;

    reg reached = 0;
    wire irq;
    reg  irq_seen = 0;
    reg  [31:0] gpio_in = 32'd0;
    wire [31:0] dcache_hits, dcache_misses;

    riscv_cpu_pipelined #(.HEX_FILE("tb/prog_gpio_irq.hex")) pipe (
        .clk(clk), .rst(rst),
        .icache_hits(), .icache_misses(),
        .dcache_hits(dcache_hits), .dcache_misses(dcache_misses),
        .uart_tx_line(), .uart_busy(),
        .spi_sclk(), .spi_mosi(), .spi_miso(1'b0),
        .spi_cs_n(), .spi_busy(),
        .timer_irq(),
        .gpio_in(gpio_in),
        .gpio_out(), .gpio_oe(),
        .irq(irq)
    );

    always #5 clk = ~clk;

    // Raise pin 4 only after the program's GPIO IRQ_EN write has
    // landed, so the interrupt is caused by a pin transition that
    // happens after enabling. The pin then stays high: draining
    // must come from clearing the latched edge, not the level.
    initial begin
        wait (pipe.u_gpio.irq_en_r === 32'h0000_0010);
        @(negedge clk);
        gpio_in = 32'h0000_0010;
    end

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
        $display("=== GPIO IRQ source test (prog_gpio_irq, pipelined CPU only) ===");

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
            $fatal(1, "GPIO IRQ source test timed out");
        end
        $display("program reached end after %0d cycles", cycles);
        repeat (8) @(posedge clk);
        #1;

        $display("--- register read-backs ---");
        check32(pipe.u_regfile.regs[20], 32'h000, "x20 PENDING before = 0");
        check32(pipe.u_regfile.regs[21], 32'h008, "x21 ENABLE readback = 8");
        check32(pipe.u_regfile.regs[22], 32'h010, "x22 GPIO IRQ_EN readback = 16");
        check32(pipe.u_regfile.regs[23], 32'h108, "x23 STATUS GPIO pending = 0x108");
        check32(pipe.u_regfile.regs[24], 32'h004, "x24 first CLAIM GPIO = 4");
        check32(pipe.u_regfile.regs[25], 32'h010, "x25 GPIO IRQ_STATUS = 16");
        check32(pipe.u_regfile.regs[26], 32'h004, "x26 second CLAIM re-latched = 4");
        check32(pipe.u_regfile.regs[27], 32'h000, "x27 PENDING drained = 0");
        check32(pipe.u_regfile.regs[28], 32'h000, "x28 STATUS after = 0");
        check32(pipe.u_regfile.regs[29], 32'h000, "x29 CLAIM on empty = 0");
        check32(pipe.u_regfile.regs[30], 32'h000, "x30 GPIO IRQ_STATUS cleared = 0");
        check32(pipe.u_regfile.regs[31], 32'h010, "x31 DATA_IN pin 4 still high = 16");

        $display("--- pins / decode / cache bypass ---");
        check32({31'd0, irq_seen}, 32'd1, "SoC irq pin rose");
        check32({31'd0, irq},      32'd0, "SoC irq low at end, pin still high");
        check32(gpio_in,           32'h010, "pin 4 held high throughout drain");
        check32(dcache_misses, 32'd0, "D-cache misses = 0 (no RAM load)");
        check32(dcache_hits,   32'd0, "D-cache hits = 0 (no RAM load)");

        $display("--------------------------------------------------");
        $display("GPIO IRQ CPU TEST SUMMARY: %0d/%0d passed", total - errors, total);
        if (errors == 0) begin
            $display("ALL TESTS PASSED");
            $finish;
        end else begin
            $display("%0d TEST(S) FAILED", errors);
            $fatal(1, "GPIO IRQ source testbench failed");
        end
    end

endmodule
