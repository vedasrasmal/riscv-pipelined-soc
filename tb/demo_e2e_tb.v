//=============================================================================
// demo_e2e_tb.v — end-to-end demo test (Day 9).
// RV32I pipelined SoC.
//
// Runs tb/prog_demo.asm on the pipelined CPU ONLY: stage A/B into the
// accelerator window, launch with `mmat`, read C back, print it in
// decimal over the UART. This testbench is the independent check:
//
//   - It recomputes C from A and B itself (signed integer matmul,
//     ReLU, saturate to [0, 127]) — nothing is copied from the DUT.
//   - It formats the expected byte stream itself, converting to
//     decimal with division/modulo, while the program under test
//     uses repeated subtraction (the CPU has no M extension). Two
//     different conversions agreeing byte for byte is the point.
//   - It decodes the serial line itself (8N1, 10 cycles/bit in
//     simulation, sampled at mid-bit — no baud rate claimed) and
//     compares every received byte against the expected stream.
//   - It also checks the mmat status in x28, the C rows the program
//     read back into x20-x23, the stop bit on every frame, and the
//     D-cache counters: the only loads allowed to reach the cache
//     are the stack pops in print_dec (one address, plain RAM).
//     Every STATUS poll and accelerator read must bypass it.
//
// No differential check: the single-cycle CPU has neither the
// accelerator nor the UART. The four old programs still run
// differentially in tb/cpu_pipelined_tb.v.
//
// Run from the repo root with Icarus Verilog:
//   iverilog -o sim/demo_e2e_tb.vvp rtl/*.v tb/demo_e2e_tb.v
//   vvp sim/demo_e2e_tb.vvp
//=============================================================================

`timescale 1ns / 1ps

module demo_e2e_tb;

    reg clk = 0;
    reg rst = 1;

    integer errors = 0;
    integer total  = 0;
    integer cycles = 0;

    // No END_PC check: `end` sits right before the putc subroutine,
    // so fetch speculatively passes through the end address on the
    // final `jal ra, putc` long before the program is done. The
    // honest completion signal is the wire itself — every expected
    // byte decoded and the transmitter idle (with a timeout so a
    // hung program still fails instead of hanging the test).
    wire tx_line, tx_busy;
    wire [31:0] dcache_hits, dcache_misses;

    riscv_cpu_pipelined #(.HEX_FILE("tb/prog_demo.hex")) pipe (
        .clk(clk), .rst(rst),
        .icache_hits(), .icache_misses(),
        .dcache_hits(dcache_hits), .dcache_misses(dcache_misses),
        .uart_tx_line(tx_line), .uart_busy(tx_busy),
        .gpio_in(32'd0)
    );

    always #5 clk = ~clk;

    // ---- independent expected result ---------------------------------
    // A and B exactly as staged by prog_demo.asm (row-major).
    integer a_mat [0:15];
    integer b_mat [0:15];
    integer c_mat [0:15];
    reg [7:0] exp_bytes [0:127];
    integer   exp_len = 0;
    integer i, j, k, acc, v;

    task append_byte;
        input [7:0] b;
        begin
            exp_bytes[exp_len] = b;
            exp_len = exp_len + 1;
        end
    endtask

    // Decimal formatting by division/modulo — deliberately not the
    // repeated subtraction the program under test uses.
    task append_dec;
        input integer val;
        begin
            if (val >= 100) append_byte(8'd48 + (val / 100));
            if (val >= 10)  append_byte(8'd48 + ((val / 10) % 10));
            append_byte(8'd48 + (val % 10));
        end
    endtask

    initial begin
        a_mat[0]=3;   a_mat[1]=-2;  a_mat[2]=5;   a_mat[3]=1;
        a_mat[4]=40;  a_mat[5]=30;  a_mat[6]=-3;  a_mat[7]=2;
        a_mat[8]=-1;  a_mat[9]=6;   a_mat[10]=2;  a_mat[11]=-5;
        a_mat[12]=22; a_mat[13]=-4; a_mat[14]=3;  a_mat[15]=18;
        b_mat[0]=2;   b_mat[1]=0;   b_mat[2]=-1;  b_mat[3]=4;
        b_mat[4]=1;   b_mat[5]=3;   b_mat[6]=2;   b_mat[7]=-2;
        b_mat[8]=0;   b_mat[9]=-2;  b_mat[10]=5;  b_mat[11]=1;
        b_mat[12]=3;  b_mat[13]=1;  b_mat[14]=-3; b_mat[15]=2;

        for (i = 0; i < 4; i = i + 1)
            for (j = 0; j < 4; j = j + 1) begin
                acc = 0;
                for (k = 0; k < 4; k = k + 1)
                    acc = acc + a_mat[i*4+k] * b_mat[k*4+j];
                v = (acc < 0) ? 0 : (acc > 127) ? 127 : acc;
                c_mat[i*4+j] = v;
            end

        // Header "C = relu(A*B)\n"
        append_byte(8'd67);  // C
        append_byte(8'd32);  // space
        append_byte(8'd61);  // =
        append_byte(8'd32);  // space
        append_byte(8'd114); // r
        append_byte(8'd101); // e
        append_byte(8'd108); // l
        append_byte(8'd117); // u
        append_byte(8'd40);  // (
        append_byte(8'd65);  // A
        append_byte(8'd42);  // *
        append_byte(8'd66);  // B
        append_byte(8'd41);  // )
        append_byte(8'd10);  // newline
        for (i = 0; i < 4; i = i + 1) begin
            for (j = 0; j < 4; j = j + 1) begin
                if (j > 0) append_byte(8'd32); // space
                append_dec(c_mat[i*4+j]);
            end
            append_byte(8'd10); // newline
        end
    end

    // ---- serial decoder: 8N1, 100 ns/bit, sample at mid-bit ----------
    reg [7:0] rx_bytes [0:127];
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

    integer n;
    reg [31:0] exp_row;

    initial begin
        $display("=== End-to-end demo test (prog_demo, pipelined CPU only) ===");

        repeat (2) @(posedge clk);
        #1 rst = 0;

        // Wait for the full expected stream to arrive on the wire.
        // (If the program prints extra bytes this still exits, and
        // the byte-count check below fails as it should; if it
        // prints too few, the timeout exits and the checks fail on
        // the partial stream.)
        while (rx_count < exp_len && cycles < 30000) begin
            @(posedge clk);
            cycles = cycles + 1;
        end
        if (rx_count < exp_len) begin
            $display("FAIL: only %0d of %0d expected bytes after %0d cycles",
                     rx_count, exp_len, cycles);
        end
        $display("all %0d expected bytes received after %0d cycles",
                 rx_count, cycles);

        // The decoder records a byte at mid stop bit; give the frame
        // time to finish and the transmitter to go idle.
        while (tx_busy && cycles < 30000) begin
            @(posedge clk);
            cycles = cycles + 1;
        end
        repeat (8) @(posedge clk);
        #1;
        $display("wire idle after %0d cycles total", cycles);
        $display("D-cache counters: %0d hits / %0d misses",
                 dcache_hits, dcache_misses);

        $display("--- bytes on the wire vs independently computed stream ---");
        check32(rx_count, exp_len, "byte count = expected stream length");
        for (n = 0; n < exp_len; n = n + 1) begin
            total = total + 1;
            if (rx_bytes[n] !== exp_bytes[n]) begin
                errors = errors + 1;
                $display("FAIL byte %0d: got %h '%c' (expected %h '%c')",
                         n, rx_bytes[n], rx_bytes[n],
                         exp_bytes[n], exp_bytes[n]);
            end
        end
        $display("compared %0d bytes individually", exp_len);
        check32(framing_errors, 32'd0, "stop bit = 1 on every frame");

        $display("--- accelerator result read back by the program ---");
        check32(pipe.u_regfile.regs[28], 32'd0, "x28 mmat status = 0");
        for (i = 0; i < 4; i = i + 1) begin
            exp_row = (c_mat[i*4+3] << 24) | (c_mat[i*4+2] << 16) |
                      (c_mat[i*4+1] << 8)  |  c_mat[i*4+0];
            total = total + 1;
            if (pipe.u_regfile.regs[20+i] !== exp_row) begin
                errors = errors + 1;
                $display("FAIL C row %0d in x%0d: got %h (expected %h)",
                         i, 20+i, pipe.u_regfile.regs[20+i], exp_row);
            end else begin
                $display("PASS C row %0d in x%0d : %h", i, 20+i, exp_row);
            end
        end

        $display("--- decode / cache bypass / line state ---");
        check32(dcache_misses, 32'd1,
                "D-cache misses = 1 (stack address only)");
        // 16 print_dec calls pop ra from the same stack address:
        // the first pop misses and hits on re-presentation, the
        // other 15 hit — 16 hits, and no STATUS poll or accelerator
        // read ever reached the cache.
        check32(dcache_hits, 32'd16,
                "D-cache hits = 16 (16 stack pops)");
        check32({31'd0, tx_busy}, 32'd0, "uart_busy = 0 at end");
        check32({31'd0, tx_line}, 32'd1, "tx line idles high at end");

        $display("--------------------------------------------------");
        $display("DEMO E2E TEST SUMMARY: %0d/%0d passed", total - errors, total);
        if (errors == 0) begin
            $display("ALL TESTS PASSED");
            $finish;
        end else begin
            $display("%0d TEST(S) FAILED", errors);
            $fatal(1, "demo e2e testbench failed");
        end
    end

endmodule
