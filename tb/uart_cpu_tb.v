//=============================================================================
// uart_cpu_tb.v — UART wired into MEM test (Day 8).
// RV32I pipelined SoC.
//
// Runs tb/prog_uart.asm on the pipelined CPU ONLY. The program polls
// STATUS, writes 'H' then 'i' to TX_DATA, reads STATUS/TX_DATA back,
// probes the SPI window, and does one plain RAM store/load.
// This testbench decodes the serial line itself (8N1, 10 cycles/bit
// in simulation, sampled at mid-bit — no baud rate claimed) and
// checks:
//   - exactly 2 bytes on the wire: 0x48 ('H'), 0x69 ('i'), each with
//     a 0 start bit and a 1 stop bit
//   - x20 = 2 (STATUS after both bytes: busy=0, tx_done=1)
//   - x21 = 0 (TX_DATA is write-only)
//   - x22 = x23 = 0 (SPI TXRX reads 0 before/during its first
//     transfer; Day 11 wired the real master in place of the stub)
//   - x25 = 42 (plain RAM still works through the cleaned-up decode)
//   - D-cache counters = 1 hit / 1 miss: the ONLY load the cache may
//     see is the RAM load (miss, then hit on re-presentation). Every
//     STATUS poll and SPI read must bypass it — STATUS cached would
//     go stale and the poll loop would never see busy drop.
//   - uart_busy is 0 and the line idles high at the end
//
// No differential check: the single-cycle CPU has no UART. The four
// old programs still run differentially in tb/cpu_pipelined_tb.v.
//
// Run from the repo root with Icarus Verilog:
//   iverilog -o sim/uart_cpu_tb.vvp rtl/*.v tb/uart_cpu_tb.v
//   vvp sim/uart_cpu_tb.vvp
//=============================================================================

`timescale 1ns / 1ps

module uart_cpu_tb;

    reg clk = 0;
    reg rst = 1;

    integer errors = 0;
    integer total  = 0;
    integer cycles = 0;

    // END_PC: the `end` label of prog_uart.asm (see the asm listing).
    localparam [31:0] END_PC = 32'h00000060;

    reg reached = 0;
    wire tx_line, tx_busy;
    wire [31:0] dcache_hits, dcache_misses;

    riscv_cpu_pipelined #(.HEX_FILE("tb/prog_uart.hex")) pipe (
        .clk(clk), .rst(rst),
        .icache_hits(), .icache_misses(),
        .dcache_hits(dcache_hits), .dcache_misses(dcache_misses),
        .uart_tx_line(tx_line), .uart_busy(tx_busy),
        .spi_sclk(), .spi_mosi(), .spi_miso(1'b0),
        .spi_cs_n(), .spi_busy(),
        .gpio_in(32'd0)
    );

    always #5 clk = ~clk;

    // ---- serial decoder: 8N1, 100 ns/bit, sample at mid-bit ----------
    reg [7:0] rx_bytes [0:7];
    integer   rx_count = 0;
    integer   framing_errors = 0;
    reg       decoding = 0;
    integer   bi;
    reg [7:0] cur;

    always @(negedge tx_line) begin
        if (!rst && !decoding) begin
            decoding = 1;
            // Start bit runs 0..100 ns; mid of data bit 0 is 150 ns.
            #150;
            for (bi = 0; bi < 8; bi = bi + 1) begin
                cur[bi] = tx_line;
                #100;
            end
            // Now at mid stop bit (950 ns after the falling edge).
            if (tx_line !== 1'b1)
                framing_errors = framing_errors + 1;
            rx_bytes[rx_count] = cur;
            rx_count = rx_count + 1;
            #60; // past the stop bit before re-arming on the next edge
            decoding = 0;
        end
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
        $display("=== UART in MEM test (prog_uart, pipelined CPU only) ===");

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
            $fatal(1, "UART CPU test timed out");
        end
        $display("program reached end after %0d cycles", cycles);
        repeat (8) @(posedge clk);
        #1;

        $display("--- bytes on the wire ---");
        check32(rx_count, 32'd2, "exactly 2 bytes transmitted");
        check32({24'd0, rx_bytes[0]}, 32'h48, "byte 0 = 'H' (0x48)");
        check32({24'd0, rx_bytes[1]}, 32'h69, "byte 1 = 'i' (0x69)");
        check32(framing_errors, 32'd0, "stop bit = 1 on both frames");

        $display("--- register read-backs ---");
        check32(pipe.u_regfile.regs[20], 32'd2,  "x20 STATUS busy=0 done=1");
        check32(pipe.u_regfile.regs[21], 32'd0,  "x21 TX_DATA write-only");
        check32(pipe.u_regfile.regs[22], 32'd0,  "x22 SPI TXRX before = 0");
        check32(pipe.u_regfile.regs[23], 32'd0,  "x23 SPI TXRX mid-transfer = 0");
        check32(pipe.u_regfile.regs[25], 32'd42, "x25 plain RAM load = 42");

        $display("--- decode / cache bypass ---");
        check32(dcache_misses, 32'd1, "D-cache misses = 1 (RAM load only)");
        check32(dcache_hits,   32'd1, "D-cache hits = 1 (re-presentation)");
        check32({31'd0, tx_busy}, 32'd0, "uart_busy = 0 at end");
        check32({31'd0, tx_line}, 32'd1, "tx line idles high at end");

        $display("--------------------------------------------------");
        $display("UART CPU TEST SUMMARY: %0d/%0d passed", total - errors, total);
        if (errors == 0) begin
            $display("ALL TESTS PASSED");
            $finish;
        end else begin
            $display("%0d TEST(S) FAILED", errors);
            $fatal(1, "UART CPU testbench failed");
        end
    end

endmodule
