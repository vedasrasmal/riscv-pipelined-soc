//=============================================================================
// timer.v — 32-bit timer / cycle counter with compare match
// RV32I pipelined SoC (Vedas Rasmal, GHRCEM Pune)
//
// Day 12 builds the timer as a standalone module, exactly as Day 7
// proved the UART transmitter and Day 10 the SPI master before each
// was wired into MEM. Wiring is the next step: base 0x60000000 (the
// next free addr[31:28] nibble after accelerator 0x8, UART 0x4 and
// SPI 0x5), gated by an is_timer decode in riscv_cpu_pipelined.v,
// with the irq pin leaving the SoC. There is no interrupt controller
// yet, so v1 drivers poll STATUS; irq is provided (and maskable) so
// the pin is ready when one arrives. Same bus style as uart_tx.v /
// spi_master.v so that wiring is a copy of the Day 8/11 pattern: clk,
// synchronous active-high rst, 32-bit addr (only addr[7:0] decoded),
// 32-bit write_data, mem_write, mem_read, 32-bit read_data, plus irq.
//
// Register map — offsets inside the timer window (base 0x60000000
// reserved for the wiring step; only addr[7:0] decoded here):
//   0x00  COUNT   — read the running count; write sets the count.
//   0x04  CTRL    — bit 0 enable, bit 1 auto_reload, bit 2 irq_enable.
//                   Readback returns the three bits. In one-shot mode
//                   (auto_reload = 0) enable self-clears on a match.
//   0x08  COMPARE — read/write the match value. COMPARE = 0 disables
//                   matching (the counter just free-runs), so enabling
//                   the timer at COUNT = 0 cannot match instantly.
//   0x0C  STATUS  — read-only bits except bit 0: bit 0 = match,
//                   latched when COUNT reaches COMPARE, cleared by
//                   writing 1 to it (write-1-to-clear; writing 0
//                   leaves it set); bit 1 = enable mirror.
//   anything else — read 0, writes ignored.
// Only word accesses are decoded — the driver must use SW/LW.
//
// Timing, stated exactly: while enabled, COUNT increments once per
// clock. The match is evaluated on the value COUNT already holds, so
// with COUNT = 0 and COMPARE = N (N > 0) the match latches N+1 clock
// edges after the enable write lands (N increments to reach N, then
// one match cycle). On the match edge one-shot mode holds COUNT at
// COMPARE and clears enable; auto_reload mode resets COUNT to 0 and
// keeps running, giving a match every N+1 cycles. COUNT wraps
// modulo 2^32 in free-run (COMPARE = 0) mode.
//
// Bus-write rule: a write to any mapped register freezes the timer
// for that one cycle (no increment, no match evaluation) — the
// write wins. That makes COUNT writes exact (the value written is
// the value read back next, even while enabled) and disabling exact
// (COUNT stops at the value it held). Reads never freeze it.
//
// irq = match & irq_enable, combinational from the latched flag, so
// masking never loses a match: STATUS still shows it, and unmasking
// later raises irq immediately. Reset clears every register.
//=============================================================================

`timescale 1ns / 1ps

module timer (
    input  wire        clk,
    input  wire        rst,           // synchronous reset, active high
    input  wire [31:0] addr,          // byte address; only addr[7:0] decoded
    input  wire [31:0] write_data,    // store data (driver uses SW)
    input  wire        mem_write,     // 1 = store this cycle
    input  wire        mem_read,      // 1 = load this cycle (gates read_data)
    output wire [31:0] read_data,     // loaded value (word)
    output wire        irq            // match & irq_enable
);

    reg [31:0] count_r;
    reg [31:0] compare_r;
    reg        enable_r;
    reg        auto_reload_r;
    reg        irq_enable_r;
    reg        match_r;

    wire [7:0] off = addr[7:0];
    wire mapped = (off == 8'h00) || (off == 8'h04) ||
                  (off == 8'h08) || (off == 8'h0C);

    assign irq = match_r & irq_enable_r;

    // ---- combinational read -------------------------------------------------
    // Mirrors uart_tx.v / spi_master.v: read_data is 0 when the CPU is
    // not loading, and for unmapped offsets.
    reg [31:0] read_data_r;
    always @(*) begin
        if (!mem_read) begin
            read_data_r = 32'd0;
        end else if (off == 8'h00) begin
            read_data_r = count_r;
        end else if (off == 8'h04) begin
            read_data_r = {29'd0, irq_enable_r, auto_reload_r, enable_r};
        end else if (off == 8'h08) begin
            read_data_r = compare_r;
        end else if (off == 8'h0C) begin
            read_data_r = {30'd0, enable_r, match_r};
        end else begin
            read_data_r = 32'd0;
        end
    end
    assign read_data = read_data_r;

    // ---- clocked: bus writes freeze the timer for that cycle ----------------
    always @(posedge clk) begin
        if (rst) begin
            count_r       <= 32'd0;
            compare_r     <= 32'd0;
            enable_r      <= 1'b0;
            auto_reload_r <= 1'b0;
            irq_enable_r  <= 1'b0;
            match_r       <= 1'b0;
        end else if (mem_write && mapped) begin
            // The write wins; no increment or match evaluation this cycle.
            case (off)
                8'h00: count_r   <= write_data;
                8'h04: begin
                    enable_r      <= write_data[0];
                    auto_reload_r <= write_data[1];
                    irq_enable_r  <= write_data[2];
                end
                8'h08: compare_r <= write_data;
                8'h0C: if (write_data[0]) match_r <= 1'b0;  // write-1-to-clear
                default: ;
            endcase
        end else if (enable_r) begin
            if ((compare_r != 32'd0) && (count_r == compare_r)) begin
                match_r <= 1'b1;
                if (auto_reload_r) begin
                    count_r <= 32'd0;
                end else begin
                    enable_r <= 1'b0;   // one-shot: hold COUNT at COMPARE
                end
            end else begin
                count_r <= count_r + 32'd1;   // wraps modulo 2^32
            end
        end
    end

endmodule
