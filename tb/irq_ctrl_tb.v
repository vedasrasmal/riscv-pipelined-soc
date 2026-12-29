//=============================================================================
// irq_ctrl_tb.v — self-checking testbench for rtl/irq_ctrl.v (Day 16)
// RV32I pipelined SoC (Vedas Rasmal, GHRCEM Pune)
//
// Checks: reset state (PENDING/ENABLE/CTRL/STATUS/CLAIM clear, irq
// low), a source latching into PENDING while disabled with irq held
// low, ENABLE without the global gate still holding irq low while
// STATUS shows the active set, opening the global gate raising irq,
// CLAIM returning id+1 and clearing exactly that pending bit, the
// 1-cycle latch latency measured in cycles (irq rises on the edge
// that latches PENDING, not before), priority (lowest active index
// claimed first, irq held by the lower-priority source), CLAIM on
// empty returning 0, a pending-but-disabled source never claimed or
// cleared by CLAIM and unmasking it raising irq immediately, a
// level source held high re-latching the cycle after its claim
// (claim clear wins on the claim edge), ENABLE/CTRL readback width,
// writes to PENDING/CLAIM/STATUS ignored, unmapped offsets,
// read_data gated by mem_read, and reset mid-run with the
// controller working again afterwards.
//=============================================================================

`timescale 1ns / 1ps

module irq_ctrl_tb;

    reg         clk = 1'b0;
    reg         rst = 1'b1;
    reg  [31:0] addr = 32'd0;
    reg  [31:0] write_data = 32'd0;
    reg         mem_write = 1'b0;
    reg         mem_read = 1'b0;
    wire [31:0] read_data;
    reg  [7:0]  irq_in = 8'd0;
    wire        irq;

    irq_ctrl dut (
        .clk(clk), .rst(rst), .addr(addr), .write_data(write_data),
        .mem_write(mem_write), .mem_read(mem_read),
        .read_data(read_data),
        .irq_in(irq_in), .irq(irq)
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

    // ---- bus helpers (same shape as gpio_tb.v) --------------------------------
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

    // A CLAIM read must span the clock edge: the id is read
    // combinationally during the cycle and the pending bit clears
    // on the edge that ends it, exactly as a CPU LW in MEM would.
    task claim_read;
        begin
            @(negedge clk);
            addr = 32'h08; mem_read = 1'b1;
            #1 rd = read_data;
            @(posedge clk);
            @(negedge clk);
            mem_read = 1'b0; addr = 32'd0;
        end
    endtask

    // Assert sources for exactly one latch edge, then drop them.
    task pulse_sources;
        input [7:0] src;
        begin
            @(negedge clk); irq_in = src;
            @(posedge clk);
            @(negedge clk); irq_in = 8'd0;
        end
    endtask

    initial begin
        // ---- reset / idle ---------------------------------------------------
        repeat (3) @(posedge clk);
        @(negedge clk); rst = 1'b0;
        bus_read(32'h00);
        check(rd === 32'd0, "PENDING is 0 after reset");
        bus_read(32'h04);
        check(rd === 32'd0, "ENABLE is 0 after reset");
        bus_read(32'h0C);
        check(rd === 32'd0, "CTRL global_enable is 0 after reset");
        bus_read(32'h10);
        check(rd === 32'd0, "STATUS is 0 after reset");
        bus_read(32'h08);
        check(rd === 32'd0, "CLAIM is 0 with nothing pending");
        check(irq === 1'b0, "irq is low after reset");

        // ---- pending latches while disabled; gates hold irq low ------------
        pulse_sources(8'b0000_0100);   // source 2
        bus_read(32'h00);
        check(rd === 32'h04, "source 2 latched into PENDING while disabled");
        check(irq === 1'b0, "irq held low while source disabled");
        bus_write(32'h04, 32'h04);     // ENABLE source 2, global still off
        check(irq === 1'b0, "irq held low while global gate closed");
        bus_read(32'h10);
        check(rd === 32'h04, "STATUS shows active set, irq bit still 0");
        bus_write(32'h0C, 32'h01);     // open the global gate
        check(irq === 1'b1, "opening global gate raises irq at once");
        bus_read(32'h10);
        check(rd === 32'h104, "STATUS shows active set with irq bit set");
        claim_read;
        check(rd === 32'd3, "CLAIM returns id+1 for source 2");
        bus_read(32'h00);
        check(rd === 32'd0, "CLAIM cleared the pending bit");
        check(irq === 1'b0, "irq falls after the only source is claimed");

        // ---- register widths --------------------------------------------------
        bus_write(32'h04, 32'hFFFF_FFFF);
        bus_read(32'h04);
        check(rd === 32'hFF, "ENABLE readback is the low 8 bits only");
        bus_write(32'h0C, 32'hFFFF_FFFE);
        bus_read(32'h0C);
        check(rd === 32'd0, "CTRL readback is bit 0 only");
        bus_write(32'h0C, 32'h01);

        // ---- latch latency measured: irq rises on the latch edge -----------
        @(negedge clk); irq_in = 8'b0000_0001;   // source 0, enabled, gate open
        #1 check(irq === 1'b0, "irq still low before the latch edge");
        @(posedge clk); #1;
        check(irq === 1'b1, "irq rises on the edge that latches PENDING");
        @(negedge clk); irq_in = 8'd0;
        claim_read;
        check(rd === 32'd1, "CLAIM returns 1 for source 0");

        // ---- priority: lowest active index first ------------------------------
        pulse_sources(8'b0010_0100);   // sources 5 and 2 together
        check(irq === 1'b1, "irq high with two sources pending");
        claim_read;
        check(rd === 32'd3, "source 2 claimed before source 5");
        bus_read(32'h00);
        check(rd === 32'h20, "only the claimed pending bit cleared");
        check(irq === 1'b1, "irq held by the lower-priority source");
        claim_read;
        check(rd === 32'd6, "source 5 claimed next");
        check(irq === 1'b0, "irq falls when the active set empties");
        claim_read;
        check(rd === 32'd0, "CLAIM on empty returns 0");

        // ---- pending-but-disabled is never claimed ----------------------------
        bus_write(32'h04, 32'h00);
        pulse_sources(8'b0000_1000);   // source 3
        bus_read(32'h00);
        check(rd === 32'h08, "source 3 pending while disabled");
        claim_read;
        check(rd === 32'd0, "CLAIM skips a disabled source");
        bus_read(32'h00);
        check(rd === 32'h08, "CLAIM did not clear the disabled source");
        bus_write(32'h04, 32'h08);     // unmask source 3
        check(irq === 1'b1, "unmasking a pending source raises irq at once");
        claim_read;
        check(rd === 32'd4, "source 3 claimed after unmasking");

        // ---- level source held high re-latches after its claim ---------------
        bus_write(32'h04, 32'hFF);
        @(negedge clk); irq_in = 8'b0000_0010;   // source 1, held high
        @(posedge clk);
        claim_read;
        check(rd === 32'd2, "held-high source 1 claimed");
        // Sample PENDING in the same half-cycle as the claim edge:
        // one more edge with the line held high re-latches it.
        addr = 32'h00; mem_read = 1'b1;
        #1 rd = read_data;
        mem_read = 1'b0; addr = 32'd0;
        check(rd === 32'd0, "claim clear wins on the claim edge");
        @(posedge clk); #1;            // line still high: re-latch
        bus_read(32'h00);
        check(rd === 32'h02, "held-high source re-latches next cycle");
        @(negedge clk); irq_in = 8'd0;
        claim_read;
        check(rd === 32'd2, "source 1 claimed again after re-latch");
        bus_read(32'h00);
        check(rd === 32'd0, "pending stays clear once the line drops");

        // ---- read-only registers and unmapped offsets -------------------------
        pulse_sources(8'b0001_0000);   // source 4
        bus_write(32'h00, 32'h00);
        bus_read(32'h00);
        check(rd === 32'h10, "write to PENDING ignored");
        bus_write(32'h08, 32'hFF);
        bus_write(32'h10, 32'h00);
        bus_read(32'h00);
        check(rd === 32'h10, "writes to CLAIM and STATUS ignored");
        bus_read(32'h14);
        check(rd === 32'd0, "unmapped offset reads 0");
        bus_write(32'h14, 32'hFF);
        bus_read(32'h04);
        check(rd === 32'hFF, "unmapped write ignored, ENABLE unchanged");
        @(negedge clk); addr = 32'h00; mem_read = 1'b0;
        #1 check(read_data === 32'd0, "read_data gated by mem_read");
        addr = 32'd0;
        claim_read;
        check(rd === 32'd5, "source 4 claimed, pending drained");

        // ---- reset mid-run ------------------------------------------------------
        pulse_sources(8'b1100_0000);   // sources 7 and 6
        check(irq === 1'b1, "irq high before reset");
        @(negedge clk); rst = 1'b1;
        @(posedge clk);
        @(negedge clk); rst = 1'b0;
        bus_read(32'h00);
        check(rd === 32'd0, "PENDING cleared by reset");
        bus_read(32'h04);
        check(rd === 32'd0, "ENABLE cleared by reset");
        bus_read(32'h0C);
        check(rd === 32'd0, "CTRL cleared by reset");
        check(irq === 1'b0, "irq low after reset");
        bus_write(32'h04, 32'h01);
        bus_write(32'h0C, 32'h01);
        pulse_sources(8'b0000_0001);
        check(irq === 1'b1, "controller works again after reset");
        claim_read;
        check(rd === 32'd1, "source 0 claimed after reset");

        $display("IRQ CTRL TEST SUMMARY: %0d/%0d passed", total - errors, total);
        if (errors == 0) begin
            $display("ALL TESTS PASSED");
        end else begin
            $display("TESTS FAILED: %0d", errors);
            $fatal(1, "irq_ctrl_tb failed");
        end
        $finish;
    end

endmodule
