//=============================================================================
// spi_master_tb.v — self-checking testbench for rtl/spi_master.v (Day 10)
// RV32I pipelined SoC (Vedas Rasmal, GHRCEM Pune)
//
// A behavioural mode-0 slave lives in this testbench: it presents its
// byte on miso MSB first, changing miso on falling sclk edges, and
// captures mosi on rising edges — the opposite edges from the master,
// so a master that sampled or shifted on the wrong edge fails here.
// Checks: reset/idle pin states, full-duplex byte exchange (0xA5 out /
// 0x3C in, then 0x00/0xFF and 0xFF/0x00), exactly 8 rising sclk edges
// per transfer with cs_n low throughout, measured transfer length in
// cycles, STATUS busy/done, TXRX readback, a write while busy ignored
// with the running byte uncorrupted, unmapped offsets, read_data gated
// by mem_read, and reset mid-transfer with the master working again.
//=============================================================================

`timescale 1ns / 1ps

module spi_master_tb;

    reg         clk = 1'b0;
    reg         rst = 1'b1;
    reg  [31:0] addr = 32'd0;
    reg  [31:0] write_data = 32'd0;
    reg         mem_write = 1'b0;
    reg         mem_read = 1'b0;
    wire [31:0] read_data;
    wire        sclk;
    wire        mosi;
    reg         miso = 1'b0;
    wire        cs_n;
    wire        busy;

    spi_master #(.HALF_CYCLES(5)) dut (
        .clk(clk), .rst(rst), .addr(addr), .write_data(write_data),
        .mem_write(mem_write), .mem_read(mem_read),
        .read_data(read_data), .sclk(sclk), .mosi(mosi), .miso(miso),
        .cs_n(cs_n), .busy(busy)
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

    // ---- behavioural mode-0 slave -------------------------------------------
    reg [7:0] slave_tx;        // byte the slave sends on miso
    reg [7:0] slave_rx;        // byte the slave captured on mosi
    integer   slave_bit;       // next miso bit index (7 down to 0)
    integer   rising_edges;    // sclk rising edges in this transfer
    reg       cs_low_throughout;

    // Present the MSB as soon as cs_n falls; advance on falling sclk.
    always @(negedge cs_n) begin
        slave_bit = 7;
        miso = slave_tx[7];
        slave_rx = 8'd0;
        rising_edges = 0;
        cs_low_throughout = 1'b1;
    end
    always @(negedge sclk) begin
        if (!cs_n && slave_bit > 0) begin
            slave_bit = slave_bit - 1;
            miso = slave_tx[slave_bit];
        end
    end
    always @(posedge sclk) begin
        if (!cs_n) begin
            slave_rx = {slave_rx[6:0], mosi};
            rising_edges = rising_edges + 1;
        end else begin
            cs_low_throughout = 1'b0;
        end
    end

    // ---- bus helpers ----------------------------------------------------------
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
            @(negedge clk);
            mem_read = 1'b0; addr = 32'd0;
        end
    endtask

    // Start a transfer and wait for done; returns cycles from the start
    // edge (cs_n fall) to the edge where busy drops.
    integer xfer_cycles;
    task run_transfer;
        input [7:0] tx_byte;
        input [7:0] slave_byte;
        integer guard;
        begin
            slave_tx = slave_byte;
            bus_write(32'h00, {24'd0, tx_byte});
            xfer_cycles = 0;
            guard = 0;
            while (busy && guard < 500) begin
                @(posedge clk);
                #1;
                xfer_cycles = xfer_cycles + 1;
                guard = guard + 1;
            end
        end
    endtask

    initial begin
        // ---- reset / idle ---------------------------------------------------
        repeat (3) @(posedge clk);
        @(negedge clk); rst = 1'b0;
        @(posedge clk); #1;
        check(sclk === 1'b0, "sclk idle low after reset (mode 0)");
        check(cs_n === 1'b1, "cs_n idle high after reset");
        check(busy === 1'b0, "busy low after reset");
        bus_read(32'h04);
        check(rd === 32'd0, "STATUS busy=0 done=0 after reset");
        bus_read(32'h00);
        check(rd === 32'd0, "TXRX reads 0 before first transfer");

        // ---- full-duplex exchange 0xA5 out / 0x3C in -------------------------
        run_transfer(8'hA5, 8'h3C);
        check(slave_rx === 8'hA5, "slave captured 0xA5 on mosi MSB first");
        check(rising_edges == 8, "exactly 8 rising sclk edges");
        check(cs_low_throughout === 1'b1, "cs_n low for every sclk edge");
        check(cs_n === 1'b1, "cs_n high again after transfer");
        check(sclk === 1'b0, "sclk back low after transfer");
        check(busy === 1'b0, "busy low after transfer");
        $display("Measured transfer length: %0d cycles (cs_n low)", xfer_cycles);
        check(xfer_cycles == 80, "transfer is 80 cycles (16 half-periods x 5)");
        bus_read(32'h00);
        check(rd === 32'h3C, "TXRX reads back received 0x3C");
        bus_read(32'h04);
        check(rd === 32'd2, "STATUS busy=0 done=1 after transfer");

        // ---- edge patterns ----------------------------------------------------
        run_transfer(8'h00, 8'hFF);
        check(slave_rx === 8'h00, "slave captured 0x00");
        bus_read(32'h00);
        check(rd === 32'hFF, "received 0xFF");
        run_transfer(8'hFF, 8'h00);
        check(slave_rx === 8'hFF, "slave captured 0xFF");
        bus_read(32'h00);
        check(rd === 32'h00, "received 0x00");

        // ---- write while busy is ignored --------------------------------------
        slave_tx = 8'h96;
        bus_write(32'h00, 32'h5A);
        check(busy === 1'b1, "busy high during transfer");
        bus_read(32'h04);
        check(rd === 32'd1, "STATUS busy=1 done=0 during transfer");
        bus_write(32'h00, 32'hFF);   // must be ignored
        begin : wait_done
            integer guard;
            guard = 0;
            while (busy && guard < 500) begin
                @(posedge clk); guard = guard + 1;
            end
        end
        check(slave_rx === 8'h5A, "write while busy ignored, 0x5A sent intact");
        bus_read(32'h00);
        check(rd === 32'h96, "received 0x96 despite busy write");

        // ---- unmapped offsets + mem_read gating --------------------------------
        bus_read(32'h08);
        check(rd === 32'd0, "unmapped offset 0x08 reads 0");
        bus_write(32'h08, 32'hFF);
        @(posedge clk); #1;
        check(busy === 1'b0 && cs_n === 1'b1, "write to unmapped offset ignored");
        @(negedge clk); addr = 32'h04; mem_read = 1'b0; #1;
        check(read_data === 32'd0, "read_data is 0 when mem_read is low");
        @(negedge clk); addr = 32'd0;

        // ---- reset mid-transfer, then works again ------------------------------
        slave_tx = 8'h12;
        bus_write(32'h00, 32'h34);
        repeat (20) @(posedge clk);
        check(busy === 1'b1, "busy high before mid-transfer reset");
        @(negedge clk); rst = 1'b1;
        @(posedge clk); #1;
        check(busy === 1'b0, "reset mid-transfer clears busy");
        check(cs_n === 1'b1, "reset mid-transfer raises cs_n");
        check(sclk === 1'b0, "reset mid-transfer drops sclk");
        @(negedge clk); rst = 1'b0;
        bus_read(32'h04);
        check(rd === 32'd0, "STATUS clear after reset");
        run_transfer(8'hC3, 8'h5A);
        check(slave_rx === 8'hC3, "master works after reset (0xC3 sent)");
        bus_read(32'h00);
        check(rd === 32'h5A, "master works after reset (0x5A received)");

        $display("SPI MASTER TEST SUMMARY: %0d/%0d passed", total - errors, total);
        if (errors == 0) begin
            $display("ALL TESTS PASSED");
        end else begin
            $fatal(1, "SPI master testbench failed");
        end
        $finish;
    end

endmodule
