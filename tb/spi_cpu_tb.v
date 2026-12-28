//=============================================================================
// spi_cpu_tb.v — SPI master wired into MEM test (Day 11).
// RV32I pipelined SoC.
//
// Runs tb/prog_spi.asm on the pipelined CPU ONLY. The program polls
// STATUS, exchanges two bytes through TXRX at 0x50000000, probes an
// unmapped offset, and does one plain RAM store/load. A behavioural
// mode-0 slave lives in this testbench — it presents its byte on miso
// MSB first, changing miso on falling sclk, and captures mosi on
// rising sclk (the opposite edges from the master, as in
// tb/spi_master_tb.v) — and answers 0x3C to the first transfer and
// 0x96 to the second. Checks:
//   - exactly 2 transfers (cs_n assertions), 8 rising sclk edges each,
//     cs_n low for every edge, 80 cycles with cs_n low per transfer
//     (16 half-periods x 5 cycles — a simulation divider, no SPI
//     clock rate claimed)
//   - the slave captured 0xA5 then 0x5A on mosi, MSB first
//   - x20 = 0, x21 = 0 (STATUS/TXRX before any transfer)
//   - x22 = 0x3C, x24 = 0x96 (received bytes read back from TXRX)
//   - x23 = 2 (STATUS after transfer 1: busy=0, done=1)
//   - x26 = 0 (unmapped offset), x27 = 2 (store there ignored)
//   - x25 = 42 (plain RAM still works through the decode)
//   - D-cache counters = 1 hit / 1 miss: the ONLY load the cache may
//     see is the RAM load. Every STATUS/TXRX poll must bypass it —
//     STATUS cached would go stale and the poll loop would never see
//     busy drop.
//   - spi_busy = 0, sclk low, cs_n high at the end
//
// No differential check: the single-cycle CPU has no SPI. The four
// old programs still run differentially in tb/cpu_pipelined_tb.v.
//
// Run from the repo root with Icarus Verilog:
//   iverilog -o sim/spi_cpu_tb.vvp rtl/*.v tb/spi_cpu_tb.v
//   vvp sim/spi_cpu_tb.vvp
//=============================================================================

`timescale 1ns / 1ps

module spi_cpu_tb;

    reg clk = 0;
    reg rst = 1;

    integer errors = 0;
    integer total  = 0;
    integer cycles = 0;

    // END_PC: the `end` label of prog_spi.asm (see the asm listing).
    localparam [31:0] END_PC = 32'h00000074;

    reg reached = 0;
    wire sclk, mosi, cs_n, spi_busy;
    reg  miso = 0;
    wire [31:0] dcache_hits, dcache_misses;

    riscv_cpu_pipelined #(.HEX_FILE("tb/prog_spi.hex")) pipe (
        .clk(clk), .rst(rst),
        .icache_hits(), .icache_misses(),
        .dcache_hits(dcache_hits), .dcache_misses(dcache_misses),
        .uart_tx_line(), .uart_busy(),
        .spi_sclk(sclk), .spi_mosi(mosi), .spi_miso(miso),
        .spi_cs_n(cs_n), .spi_busy(spi_busy),
        .gpio_in(32'd0)
    );

    always #5 clk = ~clk;

    // ---- behavioural mode-0 slave -----------------------------------
    // Answers 0x3C to transfer 1 and 0x96 to transfer 2.
    reg [7:0] slave_tx;
    reg [7:0] slave_rx [0:1];   // bytes captured on mosi
    integer   slave_bit;         // next miso bit index (7 down to 0)
    integer   transfers = 0;     // cs_n assertions
    integer   rising_edges [0:1];
    integer   cs_low_cycles [0:1];
    reg       cs_low_throughout = 1;

    // Present the MSB as soon as cs_n falls; advance on falling sclk.
    always @(negedge cs_n) begin
        if (!rst) begin
            slave_tx = (transfers == 0) ? 8'h3C : 8'h96;
            slave_bit = 7;
            miso = slave_tx[7];
            slave_rx[transfers] = 8'd0;
            rising_edges[transfers] = 0;
            cs_low_cycles[transfers] = 0;
            transfers = transfers + 1;
        end
    end
    always @(negedge sclk) begin
        if (!cs_n && slave_bit > 0) begin
            slave_bit = slave_bit - 1;
            miso = slave_tx[slave_bit];
        end
    end
    always @(posedge sclk) begin
        if (!cs_n) begin
            slave_rx[transfers-1] = {slave_rx[transfers-1][6:0], mosi};
            rising_edges[transfers-1] = rising_edges[transfers-1] + 1;
        end else begin
            cs_low_throughout = 0;
        end
    end
    // Count whole clock cycles with cs_n low, sampled after each edge
    // settles — the measured transfer length in cycles.
    always @(posedge clk) begin
        #1;
        if (!rst && !cs_n && transfers > 0)
            cs_low_cycles[transfers-1] = cs_low_cycles[transfers-1] + 1;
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
        $display("=== SPI in MEM test (prog_spi, pipelined CPU only) ===");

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
            $fatal(1, "SPI CPU test timed out");
        end
        $display("program reached end after %0d cycles", cycles);
        repeat (8) @(posedge clk);
        #1;

        $display("--- transfers on the pins ---");
        check32(transfers, 32'd2, "exactly 2 transfers (cs_n assertions)");
        check32({24'd0, slave_rx[0]}, 32'hA5, "slave captured 0xA5 on mosi");
        check32({24'd0, slave_rx[1]}, 32'h5A, "slave captured 0x5A on mosi");
        check32(rising_edges[0], 32'd8, "transfer 1: 8 rising sclk edges");
        check32(rising_edges[1], 32'd8, "transfer 2: 8 rising sclk edges");
        check32({31'd0, cs_low_throughout}, 32'd1, "cs_n low for every sclk edge");
        $display("Measured cs_n low: %0d cycles (transfer 1), %0d cycles (transfer 2)",
                 cs_low_cycles[0], cs_low_cycles[1]);
        check32(cs_low_cycles[0], 32'd80, "transfer 1 cs_n low 80 cycles");
        check32(cs_low_cycles[1], 32'd80, "transfer 2 cs_n low 80 cycles");

        $display("--- register read-backs ---");
        check32(pipe.u_regfile.regs[20], 32'd0,  "x20 STATUS before = 0");
        check32(pipe.u_regfile.regs[21], 32'd0,  "x21 TXRX before = 0");
        check32(pipe.u_regfile.regs[22], 32'h3C, "x22 received byte 1 = 0x3C");
        check32(pipe.u_regfile.regs[23], 32'd2,  "x23 STATUS busy=0 done=1");
        check32(pipe.u_regfile.regs[24], 32'h96, "x24 received byte 2 = 0x96");
        check32(pipe.u_regfile.regs[26], 32'd0,  "x26 unmapped offset = 0");
        check32(pipe.u_regfile.regs[27], 32'd2,  "x27 unmapped store ignored");
        check32(pipe.u_regfile.regs[25], 32'd42, "x25 plain RAM load = 42");

        $display("--- decode / cache bypass ---");
        check32(dcache_misses, 32'd1, "D-cache misses = 1 (RAM load only)");
        check32(dcache_hits,   32'd1, "D-cache hits = 1 (re-presentation)");
        check32({31'd0, spi_busy}, 32'd0, "spi_busy = 0 at end");
        check32({31'd0, sclk}, 32'd0, "sclk idles low at end (mode 0)");
        check32({31'd0, cs_n}, 32'd1, "cs_n idles high at end");

        $display("--------------------------------------------------");
        $display("SPI CPU TEST SUMMARY: %0d/%0d passed", total - errors, total);
        if (errors == 0) begin
            $display("ALL TESTS PASSED");
            $finish;
        end else begin
            $display("%0d TEST(S) FAILED", errors);
            $fatal(1, "SPI CPU testbench failed");
        end
    end

endmodule
