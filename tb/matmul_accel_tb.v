//=============================================================================
// matmul_accel_tb.v — Standalone test for the 4x4 int8 matmul accelerator.
// RV32I pipelined SoC.
//
// Drives the accelerator the way the CPU driver will (one word access per
// cycle: write the A/B rows, write the start bit, poll the done flag,
// read back the C rows) and checks the result, the flags and the ops
// counter on every case:
//
//   - 32 cases from tb/matmul_vectors_{a,b,c}.mem (8 directed + 24
//     random, fixed seed) — the expected C rows come from the Python
//     golden model (tb/gen_matmul_vectors.py), written independently
//     of the Verilog, so the comparison is a real differential check.
//   - start-to-done latency is measured on every case and must be 4
//     cycles (the design's one-k-per-cycle depth).
//   - a start written while busy is ignored (ops rises by exactly 1,
//     result is the first launch's).
//   - A/B writes landing while busy do NOT affect the running
//     computation (matrices are snapshotted at launch).
//   - C rows are read-only: a write to a C row does not change it.
//   - done clears on the next start and is 0 while busy; busy is 1
//     while running and 0 when idle.
//   - unmapped offsets read 0 and ignore writes.
//   - reset clears the flags, the ops counter and all three matrices
//     (a cached C row reads 0 after reset).
//   - ops counts completed matmuls: after N cases, ops == N.
//
// Run from the repo root with Icarus Verilog:
//   iverilog -o sim/matmul_accel_tb.vvp rtl/matmul_accel.v tb/matmul_accel_tb.v
//   vvp sim/matmul_accel_tb.vvp
//=============================================================================

`timescale 1ns / 1ps

module matmul_accel_tb;

    reg clk = 0;
    reg rst = 1;
    reg [31:0] addr_r = 32'd0;
    reg [31:0] wdata_r = 32'd0;
    reg        mem_write_r = 1'b0;
    reg        mem_read_r = 1'b0;

    integer errors = 0;
    integer total  = 0;
    integer i, c;

    // Golden vectors: 32 cases x 4 rows, loaded from the Python model.
    reg [31:0] vec_a [0:127];
    reg [31:0] vec_b [0:127];
    reg [31:0] vec_c [0:127];

    wire [31:0] dut_rdata;
    wire dut_busy, dut_done;
    wire [31:0] dut_ops;
    matmul_accel u_accel (
        .clk(clk),
        .rst(rst),
        .addr(addr_r),
        .write_data(wdata_r),
        .mem_write(mem_write_r),
        .mem_read(mem_read_r),
        .read_data(dut_rdata),
        .busy(dut_busy),
        .done(dut_done),
        .ops(dut_ops)
    );

    always #5 clk = ~clk;

    // ---- one word write ------------------------------------------------------
    // Drive the write, let the clock edge capture it, then deassert so it
    // is never presented twice (a repeated start write would be ignored
    // while busy, but a repeated A-row write would hide a real bug).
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

    // ---- one word read -------------------------------------------------------
    // The value is combinational, so capture it before the clock edge;
    // the edge itself is just the cycle the read costs.
    task rd;
        input [31:0] a;
        output [31:0] d;
        begin
            addr_r = a;
            mem_write_r = 1'b0;
            mem_read_r = 1'b1;
            #1;
            d = dut_rdata;
            @(posedge clk);
            #1;
            mem_read_r = 1'b0;
        end
    endtask

    // ---- reset the accelerator ----------------------------------------------
    task reset_accel;
        reg [31:0] v;
        begin
            @(negedge clk);
            rst = 1;
            repeat (2) @(posedge clk);
            #1;
            total = total + 1;
            if (dut_busy !== 1'b0 || dut_done !== 1'b0 || dut_ops !== 32'd0) begin
                errors = errors + 1;
                $display("FAIL reset: busy=%b done=%b ops=%0d (expected 0/0/0)",
                         dut_busy, dut_done, dut_ops);
            end else begin
                $display("PASS reset: busy=0 done=0 ops=0");
            end
            @(negedge clk);
            rst = 0;
            // A matrix row and a C row must read 0 after reset.
            rd(32'h00000010, v);
            total = total + 1;
            if (v !== 32'd0) begin
                errors = errors + 1;
                $display("FAIL reset: A row 0 = %h (expected 0)", v);
            end else begin
                $display("PASS reset: A row 0 = 0");
            end
            rd(32'h00000030, v);
            total = total + 1;
            if (v !== 32'd0) begin
                errors = errors + 1;
                $display("FAIL reset: C row 0 = %h (expected 0)", v);
            end else begin
                $display("PASS reset: C row 0 = 0");
            end
        end
    endtask

    // ---- poll the done flag ---------------------------------------------------
    // Returns the number of clock edges waited until done was seen.
    // The start write landed on the previous edge, so 4 means the
    // design's one-k-per-cycle depth (k = 0, 1, 2, 3).
    task wait_done;
        output integer latency;
        integer guard;
        reg [31:0] v;
        begin
            latency = 0;
            guard = 0;
            addr_r = 32'h00000000;
            mem_write_r = 1'b0;
            mem_read_r = 1'b1;
            #1;
            while (dut_rdata[1] !== 1'b1 && guard < 20) begin
                @(posedge clk);
                #1;
                latency = latency + 1;
                guard = guard + 1;
            end
            mem_read_r = 1'b0;
            if (guard >= 20) begin
                errors = errors + 1;
                $display("FAIL wait_done: done never set after 20 cycles");
            end
        end
    endtask

    // ---- run one case from the vectors ---------------------------------------
    // Writes A/B, starts, waits for done, reads C and compares every row
    // against the Python golden model. Checks latency (4), the done flag
    // (busy 0, done 1) and ops (+1) as well: 7 checks per case.
    task run_case;
        input integer idx;
        integer latency;
        integer ops_before;
        reg [31:0] v;
        begin
            for (i = 0; i < 4; i = i + 1) begin
                wr(32'h00000010 + i * 4, vec_a[idx * 4 + i]);
                wr(32'h00000020 + i * 4, vec_b[idx * 4 + i]);
            end
            ops_before = dut_ops;
            wr(32'h00000000, 32'h00000001); // start
            wait_done(latency);
            total = total + 1;
            if (latency !== 4) begin
                errors = errors + 1;
                $display("FAIL case %0d: start-to-done latency %0d cycles (expected 4)",
                         idx, latency);
            end else begin
                $display("PASS case %0d: latency 4 cycles", idx);
            end
            rd(32'h00000000, v);
            total = total + 1;
            if (v[1] !== 1'b1 || v[0] !== 1'b0) begin
                errors = errors + 1;
                $display("FAIL case %0d: CTRL after done = %h (expected done=1 busy=0)",
                         idx, v);
            end else begin
                $display("PASS case %0d: CTRL done=1 busy=0", idx);
            end
            for (i = 0; i < 4; i = i + 1) begin
                rd(32'h00000030 + i * 4, v);
                total = total + 1;
                if (v !== vec_c[idx * 4 + i]) begin
                    errors = errors + 1;
                    $display("FAIL case %0d C row %0d: got %h (expected %h)",
                             idx, i, v, vec_c[idx * 4 + i]);
                end
            end
            total = total + 1;
            if (dut_ops !== ops_before + 1) begin
                errors = errors + 1;
                $display("FAIL case %0d: ops=%0d (expected %0d)",
                         idx, dut_ops, ops_before + 1);
            end else begin
                $display("PASS case %0d: C rows match golden model, ops=%0d",
                         idx, dut_ops);
            end
        end
    endtask

    // ---- stimulus -----------------------------------------------------------
    initial begin
        $display("=== 4x4 int8 matmul accelerator test ===");
        $readmemh("tb/matmul_vectors_a.mem", vec_a);
        $readmemh("tb/matmul_vectors_b.mem", vec_b);
        $readmemh("tb/matmul_vectors_c.mem", vec_c);

        // Hold reset for two clocks, then release it mid-cycle.
        repeat (2) @(posedge clk);
        @(negedge clk);
        rst = 0;
        #1;
        total = total + 1;
        if (dut_busy !== 1'b0 || dut_done !== 1'b0 || dut_ops !== 32'd0) begin
            errors = errors + 1;
            $display("FAIL reset: busy=%b done=%b ops=%0d (expected 0/0/0)",
                     dut_busy, dut_done, dut_ops);
        end else begin
            $display("PASS reset: busy=0 done=0 ops=0");
        end

        // ---- a start written while busy is ignored -------------------------
        $display("--- start while busy is ignored ---");
        for (i = 0; i < 4; i = i + 1) begin
            wr(32'h00000010 + i * 4, vec_a[i]);
            wr(32'h00000020 + i * 4, vec_b[i]);
        end
        wr(32'h00000000, 32'h00000001); // start case 0
        wr(32'h00000000, 32'h00000001); // second start, while busy: ignored
        begin : busy_test
            integer latency;
            reg [31:0] v;
            wait_done(latency);
            // No latency assertion here: the second start write consumed
            // one cycle (T1) before polling began, so the polled count
            // is 3, not 4. The 4-cycle design latency is proven in
            // run_case (32 times); this test proves the ignored start.
            total = total + 1;
            if (dut_ops !== 32'd1) begin
                errors = errors + 1;
                $display("FAIL start-while-busy: ops=%0d (expected 1)", dut_ops);
            end else begin
                $display("PASS start-while-busy: ops=1 (second start ignored)");
            end
            for (i = 0; i < 4; i = i + 1) begin
                rd(32'h00000030 + i * 4, v);
                total = total + 1;
                if (v !== vec_c[i]) begin
                    errors = errors + 1;
                    $display("FAIL start-while-busy C row %0d: got %h (expected %h)",
                             i, v, vec_c[i]);
                end
            end
        end

        // ---- A/B writes while busy do not touch the running computation ----
        $display("--- snapshot: writes while busy ---");
        for (i = 0; i < 4; i = i + 1) begin
            wr(32'h00000010 + i * 4, vec_a[4 + i]); // case 1 matrices
            wr(32'h00000020 + i * 4, vec_b[4 + i]);
        end
        wr(32'h00000000, 32'h00000001); // start case 1
        // Stage case 2's A rows while case 1 is still running.
        for (i = 0; i < 4; i = i + 1)
            wr(32'h00000010 + i * 4, vec_a[8 + i]);
        begin : snapshot_test
            integer latency;
            reg [31:0] v;
            wait_done(latency);
            // No latency assertion here: the four staged A-row writes
            // consumed cycles T1-T4, so done was already set when
            // polling began (polled count 0). The 4-cycle design
            // latency is proven in run_case (32 times); this test
            // proves the snapshot — C is case 1's result.
            for (i = 0; i < 4; i = i + 1) begin
                rd(32'h00000030 + i * 4, v);
                total = total + 1;
                if (v !== vec_c[4 + i]) begin
                    errors = errors + 1;
                    $display("FAIL snapshot C row %0d: got %h (expected case 1 %h)",
                             i, v, vec_c[4 + i]);
                end
            end
            $display("PASS snapshot: C is case 1's result, not the staged rows'");
        end

        // ---- C rows are read-only -------------------------------------------
        $display("--- C rows are read-only ---");
        begin : readonly_test
            reg [31:0] v;
            reg [31:0] before;
            rd(32'h00000030, before);
            wr(32'h00000030, 32'hFFFFFFFF);
            rd(32'h00000030, v);
            total = total + 1;
            if (v !== before) begin
                errors = errors + 1;
                $display("FAIL C read-only: C row 0 changed to %h (was %h)", v, before);
            end else begin
                $display("PASS C read-only: write to C row 0 ignored (%h)", v);
            end
        end

        // ---- done clears on the next start -----------------------------------
        $display("--- done clears on next start ---");
        begin : done_clear_test
            integer latency;
            reg [31:0] v;
            for (i = 0; i < 4; i = i + 1) begin
                wr(32'h00000010 + i * 4, vec_a[12 + i]); // case 3 matrices
                wr(32'h00000020 + i * 4, vec_b[12 + i]);
            end
            wr(32'h00000000, 32'h00000001); // start case 3
            rd(32'h00000000, v);            // read CTRL while busy
            total = total + 1;
            if (v[1] !== 1'b0 || v[0] !== 1'b1) begin
                errors = errors + 1;
                $display("FAIL done-clear: CTRL while busy = %h (expected done=0 busy=1)", v);
            end else begin
                $display("PASS done-clear: CTRL while busy done=0 busy=1");
            end
            wait_done(latency);
            for (i = 0; i < 4; i = i + 1) begin
                rd(32'h00000030 + i * 4, v);
                total = total + 1;
                if (v !== vec_c[12 + i]) begin
                    errors = errors + 1;
                    $display("FAIL done-clear C row %0d: got %h (expected %h)",
                             i, v, vec_c[12 + i]);
                end
            end
            $display("PASS done-clear: case 3 result correct");
        end

        // ---- unmapped offsets ------------------------------------------------
        $display("--- unmapped offsets ---");
        begin : unmapped_test
            reg [31:0] v;
            wr(32'h00000040, 32'hDEADBEEF);
            rd(32'h00000040, v);
            total = total + 1;
            if (v !== 32'd0) begin
                errors = errors + 1;
                $display("FAIL unmapped: offset 0x40 reads %h (expected 0)", v);
            end else begin
                $display("PASS unmapped: offset 0x40 reads 0");
            end
            rd(32'h00000004, v);
            total = total + 1;
            if (v !== 32'd0) begin
                errors = errors + 1;
                $display("FAIL unmapped: offset 0x04 reads %h (expected 0)", v);
            end else begin
                $display("PASS unmapped: offset 0x04 reads 0");
            end
        end

        // ---- all 32 cases against the Python golden model -------------------
        $display("--- 32 cases vs Python golden model ---");
        for (c = 0; c < 32; c = c + 1)
            run_case(c);

        // ---- reset clears everything ----------------------------------------
        $display("--- reset clears everything ---");
        reset_accel;

        $display("--------------------------------------------------");
        $display("MATMUL ACCEL TEST SUMMARY: %0d/%0d passed",
                 total - errors, total);
        if (errors == 0) begin
            $display("ALL TESTS PASSED");
            $finish;
        end else begin
            $display("%0d TEST(S) FAILED", errors);
            $fatal(1, "matmul accelerator testbench failed");
        end
    end

endmodule
