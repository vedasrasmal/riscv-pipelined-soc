//=============================================================================
// gpio_cpu_tb.v — GPIO wired into MEM test (Day 15).
// RV32I pipelined SoC.
//
// Runs tb/prog_gpio.asm on the pipelined CPU ONLY. The program stages
// DATA_OUT = 0x3C at 0x70000000 while every pin is still an input,
// reveals the low nibble with DIR = 0x0F, then changes single pins
// with the atomic SET/CLEAR/TOGGLE registers (0x3C -> 0xBC -> 0xB8
// -> 0x99), probes the write-only and unmapped offsets, writes the
// read-only DATA_IN, and does one plain RAM store/load. The
// testbench holds gpio_in = 0xA5 for the whole run. Checks:
//   - x20 = 0, x21 = 0 (DATA_OUT/DIR after reset)
//   - x22 = 0xA5 (DATA_IN: the synchronised pins)
//   - x23 = 0x3C (staged latch), x24 = 0x0F (DIR readback)
//   - x25 = 0x99 (latch after SET/CLEAR/TOGGLE), x26 = 0 (SET
//     write-only), x27 = 0 (unmapped offset), x28 = 0x99 (store
//     there ignored), x29 = 0xA5 (DATA_IN write ignored)
//   - x30 = 42 (plain RAM still works through the decode)
//   - pins: gpio_out stayed 0 while 0x3C was staged with DIR = 0
//     (masked, never a stale latch bit), and at the end
//     gpio_oe = 0x0F with gpio_out = 0x99 & 0x0F = 0x09
//   - D-cache counters = 1 hit / 1 miss: the ONLY load the cache may
//     see is the RAM load. Every GPIO load must bypass it — a cached
//     DATA_IN would never see a pin change.
//
// No differential check: the single-cycle CPU has no GPIO. The four
// old programs still run differentially in tb/cpu_pipelined_tb.v.
//
// Run from the repo root with Icarus Verilog:
//   iverilog -o sim/gpio_cpu_tb.vvp rtl/*.v tb/gpio_cpu_tb.v
//   vvp sim/gpio_cpu_tb.vvp
//=============================================================================

`timescale 1ns / 1ps

module gpio_cpu_tb;

    reg clk = 0;
    reg rst = 1;

    integer errors = 0;
    integer total  = 0;
    integer cycles = 0;

    // END_PC: the `end` label of prog_gpio.asm (see the asm listing).
    localparam [31:0] END_PC = 32'h0000006C;

    reg reached = 0;
    wire [31:0] gpio_out, gpio_oe;
    reg  staged_masked = 0;
    wire [31:0] dcache_hits, dcache_misses;

    riscv_cpu_pipelined #(.HEX_FILE("tb/prog_gpio.hex")) pipe (
        .clk(clk), .rst(rst),
        .icache_hits(), .icache_misses(),
        .dcache_hits(dcache_hits), .dcache_misses(dcache_misses),
        .uart_tx_line(), .uart_busy(),
        .spi_sclk(), .spi_mosi(), .spi_miso(1'b0),
        .spi_cs_n(), .spi_busy(),
        .timer_irq(),
        .gpio_in(32'h000000A5),
        .gpio_out(gpio_out), .gpio_oe(gpio_oe)
    );

    always #5 clk = ~clk;

    // While 0x3C is staged in the latch with DIR still 0, the pins
    // must show 0 — the mask, not the latch. (White-box peek at the
    // latch/DIR registers, same style as the register-file checks.)
    always @(posedge clk) begin
        #1;
        if (!rst && pipe.u_gpio.data_out_r === 32'h0000003C &&
            pipe.u_gpio.dir_r === 32'd0 && gpio_out === 32'd0 &&
            gpio_oe === 32'd0)
            staged_masked = 1;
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
        $display("=== GPIO in MEM test (prog_gpio, pipelined CPU only) ===");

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
            $fatal(1, "GPIO CPU test timed out");
        end
        $display("program reached end after %0d cycles", cycles);
        repeat (8) @(posedge clk);
        #1;

        $display("--- register read-backs ---");
        check32(pipe.u_regfile.regs[20], 32'h00, "x20 DATA_OUT before = 0");
        check32(pipe.u_regfile.regs[21], 32'h00, "x21 DIR before = 0");
        check32(pipe.u_regfile.regs[22], 32'hA5, "x22 DATA_IN = 0xA5");
        check32(pipe.u_regfile.regs[23], 32'h3C, "x23 staged DATA_OUT = 0x3C");
        check32(pipe.u_regfile.regs[24], 32'h0F, "x24 DIR readback = 0x0F");
        check32(pipe.u_regfile.regs[25], 32'h99, "x25 latch after SET/CLR/TOG");
        check32(pipe.u_regfile.regs[26], 32'h00, "x26 SET write-only = 0");
        check32(pipe.u_regfile.regs[27], 32'h00, "x27 unmapped offset = 0");
        check32(pipe.u_regfile.regs[28], 32'h99, "x28 unmapped store ignored");
        check32(pipe.u_regfile.regs[29], 32'hA5, "x29 DATA_IN write ignored");
        check32(pipe.u_regfile.regs[30], 32'd42, "x30 plain RAM load = 42");

        $display("--- pins / decode / cache bypass ---");
        check32({31'd0, staged_masked}, 32'd1, "gpio_out masked while staged");
        check32(gpio_oe,  32'h0F, "gpio_oe = DIR = 0x0F");
        check32(gpio_out, 32'h09, "gpio_out = latch & DIR = 0x09");
        check32(dcache_misses, 32'd1, "D-cache misses = 1 (RAM load only)");
        check32(dcache_hits,   32'd1, "D-cache hits = 1 (re-presentation)");

        $display("--------------------------------------------------");
        $display("GPIO CPU TEST SUMMARY: %0d/%0d passed", total - errors, total);
        if (errors == 0) begin
            $display("ALL TESTS PASSED");
            $finish;
        end else begin
            $display("%0d TEST(S) FAILED", errors);
            $fatal(1, "GPIO CPU testbench failed");
        end
    end

endmodule
