//=============================================================================
// gpio.v — 32-bit general-purpose I/O with atomic set/clear/toggle
// RV32I pipelined SoC (Vedas Rasmal, GHRCEM Pune)
//
// Day 14 builds the GPIO as a standalone module, exactly as Day 7
// proved the UART transmitter, Day 10 the SPI master and Day 12 the
// timer before each was wired into MEM. Day 15 is the wiring step:
// base 0x70000000 (the next free addr[31:28] nibble after
// accelerator 0x8, UART 0x4, SPI 0x5 and timer 0x6), gated by an
// is_gpio decode in riscv_cpu_pipelined.v, with the pins leaving the
// SoC. Same bus style as uart_tx.v / spi_master.v / timer.v so that
// wiring is a copy of the Day 8/11/13 pattern: clk, synchronous
// active-high rst, 32-bit addr (only addr[7:0] decoded), 32-bit
// write_data, mem_write, mem_read, 32-bit read_data.
//
// Register map — offsets inside the GPIO window (base 0x70000000;
// only addr[7:0] decoded here):
//   0x00  DATA_OUT — read/write the output latch. Writing it never
//                    changes DIR, so a value can be staged while the
//                    pins are still inputs and revealed by one DIR
//                    write later.
//   0x04  DATA_IN  — read-only: the synchronised pin levels (see
//                    below). Writes are ignored. Every pin is read,
//                    output pins included, so DATA_IN shows what is
//                    actually on the pins, not what was intended.
//   0x08  DIR      — read/write direction, 1 = output, 0 = input.
//   0x0C  SET      — write 1s to set those DATA_OUT bits; 0s leave
//                    bits alone. Reads as 0.
//   0x10  CLEAR    — write 1s to clear those DATA_OUT bits; 0s leave
//                    bits alone. Reads as 0.
//   0x14  TOGGLE   — write 1s to flip those DATA_OUT bits; 0s leave
//                    bits alone. Reads as 0.
//   0x18  IRQ_EN   — read/write per-pin rising-edge interrupt
//                    enable (Day 19). Gates only the irq line;
//                    IRQ_STATUS latches edges either way, so
//                    software can also poll for edges.
//   0x1C  IRQ_STATUS — latched rising edges on the synchronised
//                    pins, one bit per pin. Write 1s to clear
//                    those bits (write-1-to-clear); a new edge in
//                    the same cycle as a clear wins, so an edge
//                    is never lost to a racing clear.
//   anything else — read 0, writes ignored.
// Only word accesses are decoded — the driver must use SW/LW.
//
// SET/CLEAR/TOGGLE exist so one pin can change in a single store.
// The alternative — load DATA_OUT, modify, store back — is three
// instructions and a window where an interrupt handler (once one
// exists) touching another pin would be overwritten by the stale
// value. Each of these registers is the whole operation in one bus
// write, applied to exactly the bits written as 1.
//
// Pins: gpio_out is the latch masked by DIR (data_out & dir) and
// gpio_oe is DIR itself, for the pad ring to tristate input pins.
// The mask is deliberate: an input pin reads 0 on gpio_out, never a
// stale latch value, and no internal tristate is used. Switching a
// pin to output reveals its staged latch bit combinationally, the
// same cycle DIR lands; switching it back to input drives
// gpio_out to 0 while the latch keeps its value.
//
// Input synchroniser: gpio_in passes through two flops clocked by
// clk before DATA_IN can read it, so an asynchronous pin change
// reaches DATA_IN exactly 2 clock edges later (measured in
// tb/gpio_tb.v). Two flops is the standard minimum against
// metastability; it delays, it does not debounce — a bouncing
// switch still bounces in DATA_IN, just 2 cycles late. Reset
// clears the latch, DIR and both synchroniser flops, so after
// reset every pin is an input reading 0 until the synchroniser
// refills.
//
// Pin-change interrupt (Day 19): a rising edge is detected on the
// synchronised level (sync2 against its previous value, never on
// the raw pin, so a metastable first flop cannot fire it), latched
// into IRQ_STATUS, and the irq line is |(IRQ_STATUS & IRQ_EN).
// A pin raised at a negedge therefore reaches DATA_IN after 2
// edges and raises irq after 3 (measured in tb/gpio_tb.v): sync1,
// sync2, then the edge latch. Falling edges never latch. Because
// the latch is level-held until cleared, the driver contract is
// the Day 17/18 one: claim at the controller, clear IRQ_STATUS
// here, claim the re-latched controller bit, then it drains.
// Enabling a pin whose edge already latched raises irq at once —
// clear IRQ_STATUS before enabling if stale edges do not count.
// There is no falling-edge or level mode in v1, and no debounce:
// a bouncing switch latches its first rising edge and, if cleared
// mid-bounce, can latch again.
//=============================================================================

`timescale 1ns / 1ps

module gpio (
    input  wire        clk,
    input  wire        rst,           // synchronous reset, active high
    input  wire [31:0] addr,          // byte address; only addr[7:0] decoded
    input  wire [31:0] write_data,    // store data (driver uses SW)
    input  wire        mem_write,     // 1 = store this cycle
    input  wire        mem_read,      // 1 = load this cycle (gates read_data)
    output wire [31:0] read_data,     // loaded value (word)
    input  wire [31:0] gpio_in,       // pin levels from the pads
    output wire [31:0] gpio_out,      // latch masked by DIR, to the pads
    output wire [31:0] gpio_oe,       // 1 = pad drives gpio_out
    output wire        irq            // |(IRQ_STATUS & IRQ_EN) (Day 19)
);

    reg [31:0] data_out_r;
    reg [31:0] dir_r;
    reg [31:0] sync1_r;               // first synchroniser flop
    reg [31:0] sync2_r;               // second flop: what DATA_IN reads
    reg [31:0] sync2_prev_r;          // sync2 one cycle ago (edge detect)
    reg [31:0] irq_en_r;              // per-pin rising-edge enable
    reg [31:0] irq_status_r;          // latched rising edges, W1C

    wire [31:0] rising = sync2_r & ~sync2_prev_r;
    assign irq = |(irq_status_r & irq_en_r);

    wire [7:0] off = addr[7:0];

    assign gpio_out = data_out_r & dir_r;
    assign gpio_oe  = dir_r;

    // ---- combinational read -------------------------------------------------
    // Mirrors timer.v: read_data is 0 when the CPU is not loading, and
    // for unmapped offsets. SET/CLEAR/TOGGLE are write-only, read 0.
    reg [31:0] read_data_r;
    always @(*) begin
        if (!mem_read) begin
            read_data_r = 32'd0;
        end else if (off == 8'h00) begin
            read_data_r = data_out_r;
        end else if (off == 8'h04) begin
            read_data_r = sync2_r;
        end else if (off == 8'h08) begin
            read_data_r = dir_r;
        end else if (off == 8'h18) begin
            read_data_r = irq_en_r;
        end else if (off == 8'h1C) begin
            read_data_r = irq_status_r;
        end else begin
            read_data_r = 32'd0;
        end
    end
    assign read_data = read_data_r;

    // ---- clocked: latch, direction, atomic bit ops, synchroniser ------------
    always @(posedge clk) begin
        if (rst) begin
            data_out_r   <= 32'd0;
            dir_r        <= 32'd0;
            sync1_r      <= 32'd0;
            sync2_r      <= 32'd0;
            sync2_prev_r <= 32'd0;
            irq_en_r     <= 32'd0;
            irq_status_r <= 32'd0;
        end else begin
            sync1_r      <= gpio_in;
            sync2_r      <= sync1_r;
            sync2_prev_r <= sync2_r;
            // Edge latch with write-1-to-clear; a same-cycle edge
            // wins over the clear, as in uart_tx/spi_master (Day 18).
            if (mem_write && off == 8'h1C)
                irq_status_r <= (irq_status_r & ~write_data) | rising;
            else
                irq_status_r <= irq_status_r | rising;
            if (mem_write) begin
                case (off)
                    8'h00: data_out_r <= write_data;
                    8'h08: dir_r      <= write_data;
                    8'h0C: data_out_r <= data_out_r |  write_data;
                    8'h10: data_out_r <= data_out_r & ~write_data;
                    8'h14: data_out_r <= data_out_r ^  write_data;
                    8'h18: irq_en_r   <= write_data;
                    default: ;   // DATA_IN/IRQ_STATUS handled above, rest ignored
                endcase
            end
        end
    end

endmodule
