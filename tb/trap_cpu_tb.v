//=============================================================================
// trap_cpu_tb.v — trap entry + mret test (Day 20).
// RV32I pipelined SoC.
//
// Runs tb/prog_trap.asm on the pipelined CPU ONLY. Days 16-19
// claimed interrupt sources 0-3 while software polled; Day 20
// takes the irq pin: csr.v holds mstatus/mtvec/mepc/mcause,
// csrrw/csrrs/csrrc execute in MEM, trap entry kills EX/ID/IF and
// vectors to mtvec, mret returns to mepc. The program programs
// mtvec to its handler, lets the timer match raise irq while
// MIE = 0 (polling STATUS to prove no trap is taken), sets MIE,
// and spins in a wait loop until the handler claims, drains and
// mrets back. Checks:
//   - x20 = 0 (old mtvec), x21 = 0x84 (mtvec readback = handler)
//   - x22 = 0 (old mstatus when MIE was set)
//   - x23 = 99 (handler ran; main had written 7)
//   - x24 = 1 (first CLAIM: source 0), x18 = 1 (second CLAIM:
//     the held timer line re-latched, Day 17 drain contract)
//   - x19 = 0 (PENDING drained in handler), x31 = 1 (timer
//     STATUS match latched when the handler read it)
//   - x25 = 0x8000000B (mcause: machine external interrupt)
//   - x26 = mepc inside the wait loop 0x54..0x5C (the trap
//     killed a wait-loop instruction and returned to it; the
//     exact instruction is timing, the range is the contract)
//   - x27 = 0x88 (mstatus after mret: MIE restored, MPIE set)
//   - x28 = 0 (PENDING after), x29 = 0 (STATUS after, irq down)
//   - x30 = 0x88 (old mstatus on csrrc), x14 = 0x80 (MIE cleared)
//   - x13 = 0 (unknown CSR reads 0)
//   - x16 != 0 (wait loop made progress around the trap)
//   - pins: the SoC irq pin rose and is low again at the end
//   - D-cache counters = 0 hits / 0 misses: no RAM load at all.
//
// No differential check: the single-cycle CPU has no CSR state or
// interrupt controller. The four old programs still run
// differentially in tb/cpu_pipelined_tb.v.
//
// Run from the repo root with Icarus Verilog:
//   iverilog -o sim/trap_cpu_tb.vvp rtl/*.v tb/trap_cpu_tb.v
//   vvp sim/trap_cpu_tb.vvp
//=============================================================================

`timescale 1ns / 1ps

module trap_cpu_tb;

    reg clk = 0;
    reg rst = 1;

    integer errors = 0;
    integer total  = 0;
    integer cycles = 0;

    // END_PC: the `end` label of prog_trap.asm (see the asm listing).
    localparam [31:0] END_PC = 32'h00000080;

    reg reached = 0;
    wire irq;
    reg  irq_seen = 0;
    wire [31:0] dcache_hits, dcache_misses;

    riscv_cpu_pipelined #(.HEX_FILE("tb/prog_trap.hex")) pipe (
        .clk(clk), .rst(rst),
        .icache_hits(), .icache_misses(),
        .dcache_hits(dcache_hits), .dcache_misses(dcache_misses),
        .uart_tx_line(), .uart_busy(),
        .spi_sclk(), .spi_mosi(), .spi_miso(1'b0),
        .spi_cs_n(), .spi_busy(),
        .timer_irq(),
        .gpio_in(32'd0),
        .gpio_out(), .gpio_oe(),
        .irq(irq)
    );

    always #5 clk = ~clk;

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
        $display("=== Trap entry test (prog_trap, pipelined CPU only) ===");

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
            $fatal(1, "Trap entry test timed out");
        end
        $display("program reached end after %0d cycles", cycles);
        repeat (8) @(posedge clk);
        #1;

        $display("--- register read-backs ---");
        check32(pipe.u_regfile.regs[20], 32'h000, "x20 old mtvec = 0");
        check32(pipe.u_regfile.regs[21], 32'h084, "x21 mtvec readback = handler 0x84");
        check32(pipe.u_regfile.regs[22], 32'h000, "x22 old mstatus on set MIE = 0");
        check32(pipe.u_regfile.regs[23], 32'h063, "x23 handler marker = 99");
        check32(pipe.u_regfile.regs[24], 32'h001, "x24 first CLAIM timer = 1");
        check32(pipe.u_regfile.regs[18], 32'h001, "x18 second CLAIM re-latched = 1");
        check32(pipe.u_regfile.regs[19], 32'h000, "x19 PENDING drained in handler = 0");
        check32(pipe.u_regfile.regs[31], 32'h001, "x31 timer STATUS in handler = 1");
        check32(pipe.u_regfile.regs[25], 32'h8000000B, "x25 mcause = external interrupt");
        // mepc: inside the wait loop (0x54 addi, 0x58 bne, 0x5C jal).
        total = total + 1;
        if (pipe.u_regfile.regs[26] >= 32'h54 &&
            pipe.u_regfile.regs[26] <= 32'h5C &&
            pipe.u_regfile.regs[26][1:0] == 2'b00) begin
            $display("PASS %-48s : %h", "x26 mepc inside wait loop 0x54..0x5C",
                     pipe.u_regfile.regs[26]);
        end else begin
            errors = errors + 1;
            $display("FAIL %-48s : got %h (expected 0x54..0x5C)",
                     "x26 mepc inside wait loop 0x54..0x5C",
                     pipe.u_regfile.regs[26]);
        end
        check32(pipe.u_regfile.regs[27], 32'h088, "x27 mstatus after mret = 0x88");
        check32(pipe.u_regfile.regs[28], 32'h000, "x28 PENDING after = 0");
        check32(pipe.u_regfile.regs[29], 32'h000, "x29 STATUS after = 0");
        check32(pipe.u_regfile.regs[30], 32'h088, "x30 old mstatus on csrrc = 0x88");
        check32(pipe.u_regfile.regs[14], 32'h080, "x14 mstatus MIE cleared = 0x80");
        check32(pipe.u_regfile.regs[13], 32'h000, "x13 unknown CSR read = 0");
        total = total + 1;
        if (pipe.u_regfile.regs[16] !== 32'd0) begin
            $display("PASS %-48s : %h", "x16 wait-loop iterations nonzero",
                     pipe.u_regfile.regs[16]);
        end else begin
            errors = errors + 1;
            $display("FAIL %-48s : got 0", "x16 wait-loop iterations nonzero");
        end

        $display("--- pins / cache bypass ---");
        check32({31'd0, irq_seen}, 32'd1, "SoC irq pin rose");
        check32({31'd0, irq},      32'd0, "SoC irq low at end");
        check32(dcache_misses, 32'd0, "D-cache misses = 0 (no RAM load)");
        check32(dcache_hits,   32'd0, "D-cache hits = 0 (no RAM load)");

        $display("--------------------------------------------------");
        $display("TRAP CPU TEST SUMMARY: %0d/%0d passed", total - errors, total);
        if (errors == 0) begin
            $display("ALL TESTS PASSED");
            $finish;
        end else begin
            $display("%0d TEST(S) FAILED", errors);
            $fatal(1, "Trap entry testbench failed");
        end
    end

endmodule
