//=============================================================================
// irq_ctrl.v — 8-source interrupt controller (PLIC-lite)
// RV32I pipelined SoC (Vedas Rasmal, GHRCEM Pune)
//
// Day 16 builds the interrupt controller as a standalone module, the
// same standalone-then-wire order as the UART (Day 7/8), SPI
// (Day 10/11), timer (Day 12/13) and GPIO (Day 14/15). The wiring
// step is next: base 0x90000000 (the next free addr[31:28] nibble
// after accelerator 0x8, UART 0x4, SPI 0x5, timer 0x6, GPIO 0x7),
// gated by an is_irq decode in MEM, with timer_irq on source 0 —
// the highest priority — and the single irq pin leaving the SoC.
// Until then drivers still poll, exactly as they do today; this
// module only has to be right on its own. Same bus style as
// timer.v / gpio.v so the wiring is a copy of the earlier pattern:
// clk, synchronous active-high rst, 32-bit addr (only addr[7:0]
// decoded), 32-bit write_data, mem_write, mem_read, 32-bit
// read_data, plus irq_in[7:0] and irq.
//
// Register map — offsets inside the window (base 0x90000000 reserved
// for the wiring step; only addr[7:0] decoded here):
//   0x00  PENDING — read-only latched pending bits [7:0]. A bit
//                   sets on any clock edge where its irq_in line is
//                   high, whether or not the source is enabled, so
//                   masking never loses an interrupt. Writes are
//                   ignored; CLAIM is the only clear path.
//   0x04  ENABLE  — read/write per-source mask bits [7:0].
//   0x08  CLAIM   — read-only. Reading returns (id + 1) of the
//                   highest-priority source that is pending AND
//                   enabled (lowest index wins; source 0 is the
//                   highest priority), or 0 when there is none.
//                   The read itself claims: on the clock edge that
//                   ends the read cycle, that source's pending bit
//                   clears. Writes are ignored.
//   0x0C  CTRL    — bit 0 global_enable, read/write. Reset to 0, so
//                   no irq can leave the controller until software
//                   has set up ENABLE and then opened the gate.
//   0x10  STATUS  — read-only snapshot: bits [7:0] = PENDING &
//                   ENABLE (the active set), bit 8 = irq.
//   anything else — read 0, writes ignored.
// Only word accesses are decoded — the driver must use SW/LW.
//
// Timing, stated exactly: irq_in is sampled on the clock edge, so a
// source asserted between edges shows in PENDING after the next
// edge (1-cycle latch latency) and irq, which is combinational
// from the latched state — irq = global_enable & |(PENDING &
// ENABLE) — rises on that same edge, never before it. Unmasking a
// source that is already pending (or opening the global gate)
// raises irq combinationally, with no extra cycle.
//
// Claim semantics, stated exactly: the claim clear wins over the
// pending latch on the edge that ends the CLAIM read, even if the
// source line is still high. A level source that software has not
// cleared at the device (timer_irq stays high until STATUS is
// cleared in the timer) therefore re-latches into PENDING on the
// very next edge and will be claimed again — the controller cannot
// distinguish "still asserted" from "asserted again", and does not
// pretend to. Holding mem_read on CLAIM for several cycles claims
// one source per cycle; the driver contract is a single LW.
// A CLAIM read with nothing pending-and-enabled returns 0 and
// clears nothing, and a pending-but-disabled source is never
// claimed and never cleared by CLAIM.
//
// Reset clears PENDING, ENABLE and CTRL, so irq is 0 after reset
// even if a source line is held high; the held line re-latches
// into PENDING on the first edge after reset releases.
//=============================================================================

`timescale 1ns / 1ps

module irq_ctrl (
    input  wire        clk,
    input  wire        rst,           // synchronous reset, active high
    input  wire [31:0] addr,          // byte address; only addr[7:0] decoded
    input  wire [31:0] write_data,    // store data (driver uses SW)
    input  wire        mem_write,     // 1 = store this cycle
    input  wire        mem_read,      // 1 = load this cycle (gates read_data)
    output wire [31:0] read_data,     // loaded value (word)
    input  wire [7:0]  irq_in,        // level-sensitive interrupt sources
    output wire        irq            // global_enable & |(pending & enable)
);

    reg [7:0] pending_r;
    reg [7:0] enable_r;
    reg       global_enable_r;

    wire [7:0] off = addr[7:0];
    wire [7:0] active = pending_r & enable_r;

    assign irq = global_enable_r & (|active);

    // ---- priority encoder: lowest active index wins -------------------------
    // claim_id is id+1 so that 0 unambiguously means "nothing to claim".
    reg [3:0] claim_id;
    always @(*) begin
        if      (active[0]) claim_id = 4'd1;
        else if (active[1]) claim_id = 4'd2;
        else if (active[2]) claim_id = 4'd3;
        else if (active[3]) claim_id = 4'd4;
        else if (active[4]) claim_id = 4'd5;
        else if (active[5]) claim_id = 4'd6;
        else if (active[6]) claim_id = 4'd7;
        else if (active[7]) claim_id = 4'd8;
        else                claim_id = 4'd0;
    end

    wire claim_read = mem_read && (off == 8'h08) && (claim_id != 4'd0);
    wire [7:0] claim_bit = claim_read ? (8'd1 << (claim_id - 4'd1)) : 8'd0;

    // ---- combinational read -------------------------------------------------
    // Mirrors timer.v / gpio.v: read_data is 0 when the CPU is not
    // loading, and for unmapped offsets.
    reg [31:0] read_data_r;
    always @(*) begin
        if (!mem_read) begin
            read_data_r = 32'd0;
        end else if (off == 8'h00) begin
            read_data_r = {24'd0, pending_r};
        end else if (off == 8'h04) begin
            read_data_r = {24'd0, enable_r};
        end else if (off == 8'h08) begin
            read_data_r = {28'd0, claim_id};
        end else if (off == 8'h0C) begin
            read_data_r = {31'd0, global_enable_r};
        end else if (off == 8'h10) begin
            read_data_r = {23'd0, irq, active};
        end else begin
            read_data_r = 32'd0;
        end
    end
    assign read_data = read_data_r;

    // ---- clocked: pending latch, claim clear, register writes ---------------
    always @(posedge clk) begin
        if (rst) begin
            pending_r       <= 8'd0;
            enable_r        <= 8'd0;
            global_enable_r <= 1'b0;
        end else begin
            // Latch every asserted source; a claim on this edge
            // clears its bit even if the line is still high (the
            // line re-latches next edge if software has not
            // cleared it at the device).
            pending_r <= (pending_r | irq_in) & ~claim_bit;
            if (mem_write) begin
                case (off)
                    8'h04: enable_r        <= write_data[7:0];
                    8'h0C: global_enable_r <= write_data[0];
                    default: ;   // PENDING/CLAIM/STATUS/unmapped: ignored
                endcase
            end
        end
    end

endmodule
