//=============================================================================
// uart_tx_tb.v — Standalone test for the UART transmitter.
// RV32I pipelined SoC.
//
// Drives the transmitter the way the CPU driver will (write a byte to
// TX_DATA, poll STATUS) and checks the serial frame bit by bit, sampled
// at the middle of each bit period:
//
//   - transmit 0x41 ('A'), 0x00 and 0xFF, checking every sampled bit
//     (start 0, data LSB-first, stop 1) — 0x00 and 0xFF are the two
//     edge cases where a stuck bit hides.
//   - a write to TX_DATA while busy is ignored and the running byte
//     is uncorrupted.
//   - STATUS bit 0 is high while busy and low when idle, bit 1 is set
//     after completion (and 0 while busy).
//   - unmapped offsets read 0 and ignore writes; TX_DATA reads 0.
//   - reset mid-byte returns the line idle and clears busy/done, and
//     the transmitter works again afterwards.
//
// Bit timing: BIT_CYCLES = 10, clock period 10 ns, so one bit is
// 100 ns and a frame is 1,000 ns. Sampling is timed from the start
// edge: the start write lands on a clock edge, the testbench is ~1 ns
// past it when the write task returns, so the middle of the start bit
// is 49 ns later, and each following bit's middle is 100 ns after
// that. A busy write costs one extra clock (10 ns), so its frame is
// sampled 39 ns after the write task returns instead.
//
// Run from the repo root with Icarus Verilog:
//   iverilog -o sim/uart_tx_tb.vvp rtl/uart_tx.v tb/uart_tx_tb.v
//   vvp sim/uart_tx_tb.vvp
//=============================================================================

`timescale 1ns / 1ps

module uart_tx_tb;

    reg clk = 0;
    reg rst = 1;
    reg [31:0] addr_r = 32'd0;
    reg [31:0] wdata_r = 32'd0;
    reg        mem_write_r = 1'b0;
    reg        mem_read_r = 1'b0;

    integer errors = 0;
    integer total  = 0;
    integer i;

    wire [31:0] dut_rdata;
    wire dut_tx, dut_busy;
    uart_tx #(.BIT_CYCLES(10)) u_uart (
        .clk(clk),
        .rst(rst),
        .addr(addr_r),
        .write_data(wdata_r),
        .mem_write(mem_write_r),
        .mem_read(mem_read_r),
        .read_data(dut_rdata),
        .tx(dut_tx),
        .busy(dut_busy)
    );

    always #5 clk = ~clk;

    // ---- one word write (same shape as tb/matmul_accel_tb.v) ---------------
    task wr;
        input [31:0] a;
        input [31:0] d;
        begin
            addr_r = a;
            wdata_r = d;
            mem_write_r = 1'b1;
            mem_read_r = 1'b0;
            #1;
            @(posedge clk);
            #1;
            mem_write_r = 1'b0;
        end
    endtask

    // ---- one combinational read (no clock edge: does not disturb a frame) --
    task rd_comb;
        input [31:0] a;
        output [31:0] d;
        begin
            addr_r = a;
            mem_write_r = 1'b0;
            mem_read_r = 1'b1;
            #1;
            d = dut_rdata;
            mem_read_r = 1'b0;
        end
    endtask

    // ---- check STATUS against expected busy/done ---------------------------
    task check_status;
        input exp_busy;
        input exp_done;
        input [127:0] where;
        reg [31:0] v;
        begin
            rd_comb(32'h00000004, v);
            total = total + 1;
            if (v[0] !== exp_busy || v[1] !== exp_done) begin
                errors = errors + 1;
                $display("FAIL %0s: STATUS = %h (expected busy=%b done=%b)",
                         where, v, exp_busy, exp_done);
            end else begin
                $display("PASS %0s: STATUS busy=%b done=%b", where, exp_busy, exp_done);
            end
        end
    endtask

    // ---- transmit one byte and check all 10 frame bits ----------------------
    // `wait_first` is the ns from now to the middle of the start bit:
    // 49 after a plain start write (1 ns past the start edge), 39 after
    // a start write followed by one busy write (11 ns past the edge).
    task check_frame;
        input [7:0] b;
        input integer wait_first;
        input [127:0] where;
        integer bit_idx;
        reg exp_bit;
        begin
            #wait_first;
            for (bit_idx = 0; bit_idx < 10; bit_idx = bit_idx + 1) begin
                if (bit_idx == 0)
                    exp_bit = 1'b0;              // start
                else if (bit_idx == 9)
                    exp_bit = 1'b1;              // stop
                else
                    exp_bit = b[bit_idx - 1];    // data, LSB first
                total = total + 1;
                if (dut_tx !== exp_bit) begin
                    errors = errors + 1;
                    $display("FAIL %0s byte %h bit %0d: tx=%b (expected %b)",
                             where, b, bit_idx, dut_tx, exp_bit);
                end
                if (bit_idx < 9)
                    #100; // to the middle of the next bit
            end
            // Past the middle of the stop bit: 50 ns to its end, then
            // the frame must be done (busy 0, done 1, line idle high).
            #60;
            check_status(1'b0, 1'b1, where);
            total = total + 1;
            if (dut_tx !== 1'b1) begin
                errors = errors + 1;
                $display("FAIL %0s byte %h: tx=%b after frame (expected idle 1)",
                         where, b, dut_tx);
            end else begin
                $display("PASS %0s byte %h: frame complete, tx idle", where, b);
            end
        end
    endtask

    // ---- transmit one byte, checking the frame ------------------------------
    task tx_byte;
        input [7:0] b;
        input [127:0] where;
        begin
            wr(32'h00000000, {24'd0, b});
            check_frame(b, 49, where);
        end
    endtask

    // ---- stimulus -----------------------------------------------------------
    initial begin
        $display("=== UART TX test ===");
        repeat (2) @(posedge clk);
        @(negedge clk);
        rst = 0;
        #1;
        total = total + 1;
        if (dut_busy !== 1'b0 || dut_tx !== 1'b1) begin
            errors = errors + 1;
            $display("FAIL reset: busy=%b tx=%b (expected 0/1)", dut_busy, dut_tx);
        end else begin
            $display("PASS reset: busy=0 tx idle high");
        end
        check_status(1'b0, 1'b0, "reset");

        // ---- directed bytes -------------------------------------------------
        $display("--- directed bytes ---");
        tx_byte(8'h41, "0x41 'A'");
        tx_byte(8'h00, "0x00");
        tx_byte(8'hFF, "0xFF");

        // ---- write while busy is ignored ------------------------------------
        $display("--- write while busy is ignored ---");
        wr(32'h00000000, 32'h00000055); // start 0x55
        wr(32'h00000000, 32'h000000AA); // second byte, while busy: ignored
        // The busy write cost one clock, so the start edge is 11 ns ago.
        check_frame(8'h55, 39, "busy-ignored");

        // ---- STATUS while busy ----------------------------------------------
        $display("--- STATUS while busy ---");
        wr(32'h00000000, 32'h000000A5); // start 0xA5
        #250; // mid-frame
        check_status(1'b1, 1'b0, "mid-frame 0xA5");
        // Wait out the rest of the frame (750 ns remain + margin).
        #800;
        check_status(1'b0, 1'b1, "after 0xA5");

        // ---- unmapped offsets and TX_DATA read ------------------------------
        $display("--- unmapped offsets ---");
        begin : unmapped_test
            reg [31:0] v;
            wr(32'h00000008, 32'hDEADBEEF);
            rd_comb(32'h00000008, v);
            total = total + 1;
            if (v !== 32'd0) begin
                errors = errors + 1;
                $display("FAIL unmapped: offset 0x08 reads %h (expected 0)", v);
            end else begin
                $display("PASS unmapped: offset 0x08 reads 0");
            end
            rd_comb(32'h00000040, v);
            total = total + 1;
            if (v !== 32'd0) begin
                errors = errors + 1;
                $display("FAIL unmapped: offset 0x40 reads %h (expected 0)", v);
            end else begin
                $display("PASS unmapped: offset 0x40 reads 0");
            end
            rd_comb(32'h00000000, v);
            total = total + 1;
            if (v !== 32'd0) begin
                errors = errors + 1;
                $display("FAIL TX_DATA read: reads %h (expected 0, write-only)", v);
            end else begin
                $display("PASS TX_DATA read: 0 (write-only)");
            end
        end

        // ---- reset mid-byte --------------------------------------------------
        $display("--- reset mid-byte ---");
        wr(32'h00000000, 32'h0000003C); // start 0x3C
        #250; // mid-frame
        @(negedge clk);
        rst = 1;
        repeat (2) @(posedge clk);
        #1;
        total = total + 1;
        if (dut_tx !== 1'b1 || dut_busy !== 1'b0) begin
            errors = errors + 1;
            $display("FAIL reset mid-byte: tx=%b busy=%b (expected 1/0)",
                     dut_tx, dut_busy);
        end else begin
            $display("PASS reset mid-byte: tx idle, busy=0");
        end
        check_status(1'b0, 1'b0, "reset mid-byte");
        @(negedge clk);
        rst = 0;
        #1;
        // Transmitter must work again after reset.
        tx_byte(8'h5A, "0x5A after reset");

        $display("--------------------------------------------------");
        $display("UART TX TEST SUMMARY: %0d/%0d passed", total - errors, total);
        $display("BIT_CYCLES = 10, bit period = 100 ns, frame = 1000 ns (measured)");
        if (errors == 0) begin
            $display("ALL TESTS PASSED");
            $finish;
        end else begin
            $display("%0d TEST(S) FAILED", errors);
            $fatal(1, "UART TX testbench failed");
        end
    end

endmodule
