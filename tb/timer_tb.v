//=============================================================================
// timer_tb.v — self-checking testbench for rtl/timer.v (Day 12)
// RV32I pipelined SoC (Vedas Rasmal, GHRCEM Pune)
//
// Checks: reset state, disabled counter frozen, COMPARE/COUNT/CTRL
// readback, one-shot match timing measured in cycles (COMPARE = 10
// fires 11 edges after the enable write), COUNT held at COMPARE with
// enable self-cleared, write-0 does not clear STATUS but write-1
// does, irq masking (match latched, irq low, unmask raises it),
// auto-reload period (COUNT cycles 0..4 for COMPARE = 4, sampled by
// back-to-back COUNT reads), COMPARE = 0 free-run with no match,
// COUNT write while enabled exact, 32-bit wraparound, unmapped
// offsets, read_data gated by mem_read, and reset mid-run with the
// timer working again afterwards.
//=============================================================================

`timescale 1ns / 1ps

module timer_tb;

    reg         clk = 1'b0;
    reg         rst = 1'b1;
    reg  [31:0] addr = 32'd0;
    reg  [31:0] write_data = 32'd0;
    reg         mem_write = 1'b0;
    reg         mem_read = 1'b0;
    wire [31:0] read_data;
    wire        irq;

    timer dut (
        .clk(clk), .rst(rst), .addr(addr), .write_data(write_data),
        .mem_write(mem_write), .mem_read(mem_read),
        .read_data(read_data), .irq(irq)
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

    // ---- bus helpers (same shape as spi_master_tb.v) --------------------------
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
    // Sample within the same half-cycle: unlike spi_master_tb, a running
    // counter moves every posedge, so consecutive reads must be exactly
    // one cycle apart for the auto-reload sequence check to mean anything.
    task bus_read;
        input [31:0] a;
        begin
            @(negedge clk);
            addr = a; mem_read = 1'b1;
            #1 rd = read_data;
            mem_read = 1'b0; addr = 32'd0;
        end
    endtask

    integer i;
    integer fire_cycles;
    reg [31:0] prev_count;
    reg        seq_ok;

    initial begin
        // ---- reset / idle ---------------------------------------------------
        repeat (3) @(posedge clk);
        @(negedge clk); rst = 1'b0;
        bus_read(32'h00);
        check(rd === 32'd0, "COUNT is 0 after reset");
        bus_read(32'h04);
        check(rd === 32'd0, "CTRL is 0 after reset");
        bus_read(32'h08);
        check(rd === 32'd0, "COMPARE is 0 after reset");
        bus_read(32'h0C);
        check(rd === 32'd0, "STATUS match=0 enable=0 after reset");
        check(irq === 1'b0, "irq low after reset");

        // Disabled: COUNT must not move.
        repeat (10) @(posedge clk);
        bus_read(32'h00);
        check(rd === 32'd0, "COUNT frozen while disabled (10 cycles)");

        // ---- one-shot, COMPARE = 10, irq enabled ------------------------------
        bus_write(32'h08, 32'd10);          // COMPARE = 10
        bus_read(32'h08);
        check(rd === 32'd10, "COMPARE reads back 10");
        bus_write(32'h00, 32'd0);           // COUNT = 0
        bus_write(32'h04, 32'b101);         // enable + irq_enable, one-shot
        // Measure edges from the enable write to irq rising.
        fire_cycles = 0;
        while (!irq && fire_cycles < 100) begin
            @(posedge clk); #1;
            fire_cycles = fire_cycles + 1;
        end
        $display("Measured one-shot fire time: %0d cycles (COMPARE=10)",
                 fire_cycles);
        check(fire_cycles == 11,
              "one-shot fires 11 cycles after enable (10 increments + match)");
        check(irq === 1'b1, "irq high on match with irq_enable set");
        bus_read(32'h0C);
        check(rd === 32'd1, "STATUS match=1 enable=0 (one-shot self-cleared)");
        bus_read(32'h00);
        check(rd === 32'd10, "COUNT held at COMPARE after one-shot match");
        bus_read(32'h04);
        check(rd === 32'b100, "CTRL enable cleared, irq_enable kept");

        // Write-0 must not clear; write-1 must.
        bus_write(32'h0C, 32'd0);
        bus_read(32'h0C);
        check(rd === 32'd1, "writing 0 to STATUS leaves match set");
        bus_write(32'h0C, 32'd1);
        bus_read(32'h0C);
        check(rd === 32'd0, "write-1-to-clear clears match");
        check(irq === 1'b0, "irq drops after match cleared");

        // ---- irq masked: match latches, irq stays low, unmask raises it ------
        bus_write(32'h08, 32'd3);           // COMPARE = 3
        bus_write(32'h00, 32'd0);
        bus_write(32'h04, 32'b001);         // enable only, irq masked
        repeat (10) @(posedge clk);
        bus_read(32'h0C);
        check(rd === 32'd1, "masked match still latched in STATUS");
        check(irq === 1'b0, "irq low while masked despite match");
        bus_write(32'h04, 32'b100);         // unmask (enable stays 0)
        #1;
        check(irq === 1'b1, "unmasking raises irq from latched match");
        bus_write(32'h0C, 32'd1);           // clear match
        bus_write(32'h04, 32'd0);

        // ---- auto-reload, COMPARE = 4: COUNT cycles 0..4 ----------------------
        bus_write(32'h08, 32'd4);
        bus_write(32'h00, 32'd0);
        bus_write(32'h04, 32'b111);         // enable + auto_reload + irq
        bus_read(32'h00);
        prev_count = rd;
        seq_ok = 1'b1;
        // Back-to-back COUNT reads are one cycle apart, so consecutive
        // values must step +1 modulo 5 (0,1,2,3,4,0,...).
        for (i = 0; i < 12; i = i + 1) begin
            bus_read(32'h00);
            if (rd !== ((prev_count + 32'd1) % 32'd5)) seq_ok = 1'b0;
            prev_count = rd;
        end
        check(seq_ok, "auto-reload COUNT steps +1 mod 5 over 12 reads");
        bus_read(32'h0C);
        check(rd === 32'd3, "STATUS match=1 enable=1 in auto-reload");
        check(irq === 1'b1, "irq high in auto-reload after first match");
        bus_write(32'h04, 32'd0);           // disable: COUNT must freeze exact
        bus_read(32'h00);
        prev_count = rd;
        repeat (5) @(posedge clk);
        bus_read(32'h00);
        check(rd === prev_count, "COUNT frozen exact after disable");
        bus_write(32'h0C, 32'd1);

        // ---- COMPARE = 0 free-runs, never matches ------------------------------
        bus_write(32'h08, 32'd0);
        bus_write(32'h00, 32'd0);
        bus_write(32'h04, 32'b101);
        repeat (6) @(posedge clk);
        bus_read(32'h0C);
        check(rd === 32'd2, "COMPARE=0: enable=1 match=0 (no instant match)");
        bus_read(32'h00);
        check(rd > 32'd0, "COMPARE=0: COUNT free-running upward");
        bus_write(32'h04, 32'd0);

        // ---- COUNT write while enabled is exact --------------------------------
        bus_write(32'h04, 32'b001);         // enable, COMPARE still 0
        repeat (3) @(posedge clk);
        bus_write(32'h00, 32'd100);         // write wins over increment
        // Sample in the same half-cycle the write returns in, before the
        // next posedge increments the running counter past 100.
        addr = 32'h00; mem_read = 1'b1;
        #1 rd = read_data;
        mem_read = 1'b0; addr = 32'd0;
        check(rd === 32'd100, "COUNT write while enabled reads back exact");
        bus_write(32'h04, 32'd0);

        // ---- 32-bit wraparound ---------------------------------------------------
        bus_write(32'h00, 32'hFFFF_FFFE);
        bus_write(32'h04, 32'b001);
        repeat (3) @(posedge clk);          // FFFFFFFF -> 0 -> 1
        bus_write(32'h04, 32'd0);           // disable freezes that cycle
        bus_read(32'h00);
        check(rd === 32'd1, "COUNT wraps modulo 2^32 (FFFFFFFE + 3 = 1)");

        // ---- unmapped offsets + mem_read gating ----------------------------------
        bus_read(32'h10);
        check(rd === 32'd0, "unmapped offset 0x10 reads 0");
        bus_write(32'h10, 32'hFFFF_FFFF);
        bus_read(32'h04);
        check(rd === 32'd0, "write to unmapped offset ignored");
        @(negedge clk); addr = 32'h0C; mem_read = 1'b0; #1;
        check(read_data === 32'd0, "read_data is 0 when mem_read is low");
        @(negedge clk); addr = 32'd0;

        // ---- reset mid-run, then works again -------------------------------------
        bus_write(32'h08, 32'd1000);
        bus_write(32'h00, 32'd0);
        bus_write(32'h04, 32'b111);
        repeat (20) @(posedge clk);
        @(negedge clk); rst = 1'b1;
        @(posedge clk); #1;
        check(irq === 1'b0, "reset mid-run drops irq");
        @(negedge clk); rst = 1'b0;
        bus_read(32'h00);
        check(rd === 32'd0, "COUNT clear after mid-run reset");
        bus_read(32'h0C);
        check(rd === 32'd0, "STATUS clear after mid-run reset");
        bus_write(32'h08, 32'd2);
        bus_write(32'h04, 32'b101);
        fire_cycles = 0;
        while (!irq && fire_cycles < 100) begin
            @(posedge clk); #1;
            fire_cycles = fire_cycles + 1;
        end
        check(fire_cycles == 3, "timer works after reset (COMPARE=2, 3 cycles)");

        $display("TIMER TEST SUMMARY: %0d/%0d passed", total - errors, total);
        if (errors == 0) begin
            $display("ALL TESTS PASSED");
        end else begin
            $display("TESTS FAILED: %0d", errors);
            $fatal(1);
        end
        $finish;
    end

endmodule
