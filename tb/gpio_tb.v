//=============================================================================
// gpio_tb.v — self-checking testbench for rtl/gpio.v (Day 14)
// RV32I pipelined SoC (Vedas Rasmal, GHRCEM Pune)
//
// Checks: reset state (all pins inputs, latch/DIR/DATA_IN clear),
// staging DATA_OUT while pins are inputs (latch readback, gpio_out
// still masked to 0), DIR revealing exactly the output bits, atomic
// SET/CLEAR/TOGGLE touching only the bits written as 1 (including a
// write of 0 changing nothing), SET/CLEAR/TOGGLE reading as 0,
// switching a pin back to input hiding but keeping its latch bit,
// the two-flop input synchroniser measured in cycles (a pin change
// reaches DATA_IN exactly 2 edges later, not 1), DATA_IN reading
// output pins too, DATA_IN writes ignored, full-width alternating
// patterns, unmapped offsets, read_data gated by mem_read, and
// reset mid-run with the GPIO working again afterwards. Day 19
// adds the rising-edge interrupt: IRQ_EN/IRQ_STATUS readback,
// edge latency measured in cycles, a masked pin latching status
// without raising irq, falling edges latching nothing,
// write-1-to-clear draining the line, and enabling an already
// latched edge raising irq at once.
//=============================================================================

`timescale 1ns / 1ps

module gpio_tb;

    reg         clk = 1'b0;
    reg         rst = 1'b1;
    reg  [31:0] addr = 32'd0;
    reg  [31:0] write_data = 32'd0;
    reg         mem_write = 1'b0;
    reg         mem_read = 1'b0;
    wire [31:0] read_data;
    reg  [31:0] gpio_in = 32'd0;
    wire [31:0] gpio_out;
    wire [31:0] gpio_oe;
    wire        gpio_irq;

    gpio dut (
        .clk(clk), .rst(rst), .addr(addr), .write_data(write_data),
        .mem_write(mem_write), .mem_read(mem_read),
        .read_data(read_data),
        .gpio_in(gpio_in), .gpio_out(gpio_out), .gpio_oe(gpio_oe),
        .irq(gpio_irq)
    );

    always #5 clk = ~clk;   // 10 ns clock, as in the other testbenches

    integer total = 0;
    integer errors = 0;

    task check;
        input condition;
        input [8*64-1:0] name;
        begin
            total = total + 1;
            if (condition) begin
                $display("PASS: %0s", name);
            end else begin
                errors = errors + 1;
                $display("FAIL: %0s", name);
            end
        end
    endtask

    // ---- bus helpers (same shape as timer_tb.v) -------------------------------
    task bus_write;
        input [31:0] a;
        input [31:0] d;
        begin
            @(negedge clk);
            addr = a; write_data = d; mem_write = 1'b1;
            @(negedge clk);
            mem_write = 1'b0; addr = 32'd0; write_data = 32'd0;
        end
    endtask

    reg [31:0] rd;
    task bus_read;
        input [31:0] a;
        begin
            @(negedge clk);
            addr = a; mem_read = 1'b1;
            #1 rd = read_data;
            mem_read = 1'b0; addr = 32'd0;
        end
    endtask

    integer sync_cycles;

    initial begin
        // ---- reset / idle ---------------------------------------------------
        repeat (3) @(posedge clk);
        @(negedge clk); rst = 1'b0;
        bus_read(32'h00);
        check(rd === 32'd0, "DATA_OUT is 0 after reset");
        bus_read(32'h08);
        check(rd === 32'd0, "DIR is 0 after reset (all inputs)");
        bus_read(32'h04);
        check(rd === 32'd0, "DATA_IN is 0 after reset");
        check(gpio_out === 32'd0 && gpio_oe === 32'd0,
              "gpio_out and gpio_oe are 0 after reset");

        // ---- stage the latch while every pin is an input ----------------------
        bus_write(32'h00, 32'hA5A5_5A5A);
        bus_read(32'h00);
        check(rd === 32'hA5A5_5A5A, "DATA_OUT latch reads back staged value");
        check(gpio_out === 32'd0,
              "gpio_out stays 0 while DIR=0 (latch masked)");

        // ---- DIR reveals exactly the output bits --------------------------------
        bus_write(32'h08, 32'hFFFF_0000);   // top half outputs
        bus_read(32'h08);
        check(rd === 32'hFFFF_0000, "DIR reads back FFFF0000");
        check(gpio_oe === 32'hFFFF_0000, "gpio_oe follows DIR");
        check(gpio_out === 32'hA5A5_0000,
              "gpio_out is latch masked by DIR (A5A50000)");

        // ---- atomic SET / CLEAR / TOGGLE -----------------------------------------
        bus_write(32'h0C, 32'h0000_000F);   // SET low nibble
        bus_read(32'h00);
        check(rd === 32'hA5A5_5A5F, "SET sets only the bits written as 1");
        bus_write(32'h10, 32'hA000_0000);   // CLEAR top two set bits
        bus_read(32'h00);
        check(rd === 32'h05A5_5A5F, "CLEAR clears only the bits written as 1");
        bus_write(32'h14, 32'hFFFF_FFFF);   // TOGGLE everything
        bus_read(32'h00);
        check(rd === 32'hFA5A_A5A0, "TOGGLE flips every bit written as 1");
        bus_write(32'h0C, 32'd0);
        bus_write(32'h10, 32'd0);
        bus_write(32'h14, 32'd0);
        bus_read(32'h00);
        check(rd === 32'hFA5A_A5A0, "writing 0 to SET/CLEAR/TOGGLE changes nothing");
        bus_read(32'h0C);
        check(rd === 32'd0, "SET reads as 0 (write-only)");
        bus_read(32'h10);
        check(rd === 32'd0, "CLEAR reads as 0 (write-only)");
        bus_read(32'h14);
        check(rd === 32'd0, "TOGGLE reads as 0 (write-only)");
        check(gpio_out === 32'hFA5A_0000,
              "gpio_out tracks atomic ops through the DIR mask");

        // ---- back to input: hidden on the pin, kept in the latch -----------------
        bus_write(32'h08, 32'd0);
        check(gpio_out === 32'd0 && gpio_oe === 32'd0,
              "DIR=0 hides every output bit again");
        bus_read(32'h00);
        check(rd === 32'hFA5A_A5A0, "latch kept its value while pins are inputs");
        bus_write(32'h08, 32'hFFFF_FFFF);
        check(gpio_out === 32'hFA5A_A5A0,
              "DIR=all outputs reveals the kept latch exactly");

        // ---- input synchroniser: exactly 2 edges, measured ------------------------
        bus_write(32'h08, 32'd0);           // all inputs again
        @(negedge clk); gpio_in = 32'h1234_5678;
        sync_cycles = 0;
        // Poll DATA_IN combinationally after each edge until it matches.
        addr = 32'h04; mem_read = 1'b1;
        while (read_data !== 32'h1234_5678 && sync_cycles < 10) begin
            @(posedge clk); #1;
            sync_cycles = sync_cycles + 1;
        end
        mem_read = 1'b0; addr = 32'd0;
        $display("Measured input synchroniser latency: %0d cycles", sync_cycles);
        check(sync_cycles == 2,
              "pin change reaches DATA_IN exactly 2 edges later");
        bus_read(32'h04);
        check(rd === 32'h1234_5678, "DATA_IN reads the synchronised pins");

        // DATA_IN reads output pins too: direction does not gate it.
        bus_write(32'h08, 32'hFFFF_FFFF);
        bus_read(32'h04);
        check(rd === 32'h1234_5678, "DATA_IN still reads pins set as outputs");
        bus_write(32'h04, 32'hFFFF_FFFF);   // DATA_IN is read-only
        bus_read(32'h04);
        check(rd === 32'h1234_5678, "write to DATA_IN ignored");

        // ---- full-width patterns ---------------------------------------------------
        bus_write(32'h00, 32'hAAAA_AAAA);
        check(gpio_out === 32'hAAAA_AAAA, "alternating 1010 pattern on all 32 pins");
        bus_write(32'h14, 32'hFFFF_FFFF);
        check(gpio_out === 32'h5555_5555, "TOGGLE all gives alternating 0101 pattern");

        // ---- unmapped offsets + mem_read gating -------------------------------------
        bus_read(32'h20);
        check(rd === 32'd0, "unmapped offset 0x20 reads 0");
        bus_write(32'h20, 32'hFFFF_FFFF);
        bus_read(32'h00);
        check(rd === 32'h5555_5555, "write to unmapped offset ignored");
        @(negedge clk); addr = 32'h00; mem_read = 1'b0; #1;
        check(read_data === 32'd0, "read_data is 0 when mem_read is low");
        @(negedge clk); addr = 32'd0;

        // ---- rising-edge interrupt (Day 19) -----------------------------------
        // Start from known pins: every pin low, synchroniser and edge
        // history settled, any earlier latched edges cleared.
        @(negedge clk); gpio_in = 32'd0;
        repeat (4) @(posedge clk);
        bus_write(32'h1C, 32'hFFFF_FFFF);   // clear all latched edges
        bus_read(32'h1C);
        check(rd === 32'd0, "IRQ_STATUS clear after write-1-to-clear all");
        bus_read(32'h18);
        check(rd === 32'd0, "IRQ_EN is 0 before any enable write");
        check(gpio_irq === 1'b0, "irq low with no latched enabled edge");
        bus_write(32'h18, 32'h0000_0010);   // enable pin 4 only
        bus_read(32'h18);
        check(rd === 32'h0000_0010, "IRQ_EN reads back pin 4 enable");

        // Raise pin 4 (enabled) and pin 5 (masked) together; measure
        // how many edges until irq rises.
        @(negedge clk); gpio_in = 32'h0000_0030;
        sync_cycles = 0;
        while (gpio_irq !== 1'b1 && sync_cycles < 10) begin
            @(posedge clk); #1;
            sync_cycles = sync_cycles + 1;
        end
        $display("Measured GPIO edge-to-irq latency: %0d cycles", sync_cycles);
        check(sync_cycles == 3,
              "rising edge raises irq exactly 3 edges later");
        bus_read(32'h1C);
        check(rd === 32'h0000_0030,
              "IRQ_STATUS latched enabled and masked pins alike");

        // Falling edges latch nothing and clear nothing.
        @(negedge clk); gpio_in = 32'd0;
        repeat (4) @(posedge clk);
        bus_read(32'h1C);
        check(rd === 32'h0000_0030,
              "falling edges leave IRQ_STATUS latched");
        check(gpio_irq === 1'b1, "irq held by latched status, pins low");

        // Write-1-to-clear of the enabled pin drains the line even
        // though the masked pin's edge is still latched.
        bus_write(32'h1C, 32'd0);
        bus_read(32'h1C);
        check(rd === 32'h0000_0030,
              "writing 0 to IRQ_STATUS clears nothing");
        bus_write(32'h1C, 32'h0000_0010);
        bus_read(32'h1C);
        check(rd === 32'h0000_0020,
              "write-1-to-clear clears only the bits written as 1");
        check(gpio_irq === 1'b0,
              "irq falls once the enabled edge is cleared");

        // Enabling the already-latched masked edge raises irq at once.
        bus_write(32'h18, 32'h0000_0020);
        #1;
        check(gpio_irq === 1'b1,
              "enabling a latched edge raises irq immediately");
        bus_write(32'h1C, 32'h0000_0020);
        bus_read(32'h1C);
        check(rd === 32'd0 && gpio_irq === 1'b0,
              "clearing the last latched edge drains irq");

        // With IRQ_EN=0 an edge still latches for polling, no irq.
        bus_write(32'h18, 32'd0);
        @(negedge clk); gpio_in = 32'h0000_0020;
        repeat (4) @(posedge clk);
        bus_read(32'h1C);
        check(rd === 32'h0000_0020 && gpio_irq === 1'b0,
              "masked edge latches status without raising irq");
        @(negedge clk); gpio_in = 32'd0;
        repeat (4) @(posedge clk);
        bus_write(32'h1C, 32'hFFFF_FFFF);

        // ---- reset mid-run, then works again ------------------------------------------
        @(negedge clk); rst = 1'b1;
        @(posedge clk); #1;
        check(gpio_out === 32'd0 && gpio_oe === 32'd0,
              "reset mid-run makes every pin an input");
        @(negedge clk); rst = 1'b0;
        // Sample DATA_IN in this same half-cycle: a bus_read would wait
        // past a posedge and the synchroniser would already be refilling.
        addr = 32'h04; mem_read = 1'b1;
        #1 rd = read_data;
        mem_read = 1'b0; addr = 32'd0;
        check(rd === 32'd0, "DATA_IN clear after reset (synchroniser refilling)");
        bus_read(32'h00);
        check(rd === 32'd0, "DATA_OUT clear after mid-run reset");
        @(negedge clk); gpio_in = 32'h1234_5678;
        repeat (2) @(posedge clk);
        bus_read(32'h04);
        check(rd === 32'h1234_5678,
              "DATA_IN resynchronises to the pins 2 edges after reset");
        bus_write(32'h0C, 32'h0000_0001);   // SET pin 0
        bus_write(32'h08, 32'h0000_0001);   // pin 0 as output
        check(gpio_out === 32'h0000_0001 && gpio_oe === 32'h0000_0001,
              "GPIO works after reset (SET then DIR drives pin 0)");

        $display("GPIO TEST SUMMARY: %0d/%0d passed", total - errors, total);
        if (errors == 0) begin
            $display("ALL TESTS PASSED");
        end else begin
            $display("TESTS FAILED: %0d", errors);
            $fatal(1);
        end
        $finish;
    end

endmodule
