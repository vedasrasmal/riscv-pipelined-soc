//=============================================================================
// uart_tx.v — Simulation-only UART transmitter, TX only, no RX in v1
// RV32I pipelined SoC (Vedas Rasmal, GHRCEM Pune)
//
// The CPU will write bytes to it with ordinary SW instructions once Day 8
// wires it into MEM; Day 7 proves the transmitter on its own. Same bus
// style as matmul_accel.v so the Day 8 wiring is a copy of the Day 6
// pattern: clk, synchronous active-high rst, 32-bit addr (only addr[7:0]
// decoded), 32-bit write_data, mem_write, mem_read, 32-bit read_data,
// plus tx (serial line, idle high), busy, and (Day 18) irq, the
// level tx_done line feeding source 1 of the interrupt controller.
//
// Register map — offsets inside the UART window (base 0x40000000,
// reserved on Day 7, wired on Day 8; only addr[7:0] decoded here):
//   0x00  TX_DATA — write a byte to transmit (only write_data[7:0]
//                    used). Write-only: reads return 0.
//   0x04  STATUS  — bit 0 = busy (read-only, 1 while a byte is
//                    being sent), bit 1 = tx_done, latched since the
//                    last byte finished. tx_done clears three ways:
//                    starting a new byte, reset, and (Day 18)
//                    writing 1 to STATUS bit 1 (write-1-to-clear,
//                    writing 0 leaves it set) so an interrupt
//                    driver can clear it at the device after
//                    claiming source 1 of the interrupt controller.
//   anything else — read 0, writes ignored.
// Only word accesses are decoded — the driver must use SW/LW.
//
// Frame: standard 8N1 — 1 start bit (0), 8 data bits LSB first,
// 1 stop bit (1), line idle high. No parity, no flow control in v1.
//
// Bit timing: parameter BIT_CYCLES (default 10 clock cycles per bit in
// simulation). This is deliberately NOT a real baud rate: the SoC has
// no baud clock and no real UART clock in simulation, so the honest
// statement is "10 cycles per bit in simulation, parameterised" — do
// not claim 115200 baud anywhere.
//
// Busy behaviour, copied from the accelerator's start-while-busy rule:
// a write to TX_DATA while busy is ignored (the running byte is
// untouched) — the driver polls STATUS bit 0 first, exactly as the
// mmat driver polls the accelerator. A write while idle latches the
// byte, clears tx_done, sets busy, and starts the frame on the next
// clock edge (the start bit is driven on that edge). When the stop
// bit finishes, busy drops and tx_done sets. tx stays high while idle.
//=============================================================================

`timescale 1ns / 1ps

module uart_tx #(
    parameter BIT_CYCLES = 10
) (
    input  wire        clk,
    input  wire        rst,           // synchronous reset, active high
    input  wire [31:0] addr,          // byte address; only addr[7:0] decoded
    input  wire [31:0] write_data,    // store data (driver uses SW)
    input  wire        mem_write,     // 1 = store this cycle
    input  wire        mem_read,      // 1 = load this cycle (gates read_data)
    output wire [31:0] read_data,     // loaded value (word)
    output wire        tx,            // serial line, idle high
    output wire        busy,          // 1 while a byte is being sent
    output wire        irq            // tx_done level (Day 18)
);

    localparam IDLE = 1'b0;
    localparam SEND = 1'b1;

    reg         state;       // IDLE / SEND
    reg [7:0]   shift_reg;   // byte being sent
    reg [3:0]   bit_pos;     // 0 = start, 1..8 = data bits, 9 = stop
    reg [15:0]  cycle_cnt;   // clocks spent on the current bit
    reg         tx_r;
    reg         done_r;

    wire [7:0] off = addr[7:0];

    assign tx   = tx_r;
    assign busy = (state == SEND);
    assign irq  = done_r;

    // ---- combinational read -------------------------------------------------
    // Mirrors matmul_accel.v: read_data is 0 when the CPU is not loading,
    // and TX_DATA is write-only, so only STATUS (0x04) ever reads non-zero.
    reg [31:0] read_data_r;
    always @(*) begin
        if (!mem_read) begin
            read_data_r = 32'd0;
        end else if (off == 8'h04) begin
            read_data_r = {30'd0, done_r, (state == SEND)};
        end else begin
            read_data_r = 32'd0;
        end
    end
    assign read_data = read_data_r;

    // ---- clocked: bus writes + transmit ------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            state     <= IDLE;
            shift_reg <= 8'd0;
            bit_pos   <= 4'd0;
            cycle_cnt <= 16'd0;
            tx_r      <= 1'b1;
            done_r    <= 1'b0;
        end else begin
            // Write-1-to-clear tx_done (Day 18). Independent of the
            // transmit state machine, so a clear mid-frame cannot
            // disturb bit timing; the completion set below is the
            // later assignment, so a finish on the same edge wins
            // over a simultaneous clear and the event is not lost.
            if (mem_write && (off == 8'h04) && write_data[1])
                done_r <= 1'b0;
            // A write to TX_DATA while idle starts a frame; while busy
            // it is ignored and the running byte is untouched.
            if (mem_write && (off == 8'h00) && (state == IDLE)) begin
                shift_reg <= write_data[7:0];
                state     <= SEND;
                bit_pos   <= 4'd0;
                cycle_cnt <= 16'd0;
                tx_r      <= 1'b0;   // start bit, driven on this edge
                done_r    <= 1'b0;
            end else if (state == SEND) begin
                if (cycle_cnt == BIT_CYCLES - 1) begin
                    cycle_cnt <= 16'd0;
                    if (bit_pos == 4'd9) begin
                        // Stop bit finished: frame done.
                        state  <= IDLE;
                        tx_r   <= 1'b1;
                        done_r <= 1'b1;
                    end else begin
                        bit_pos <= bit_pos + 4'd1;
                        // Next bit: 9 is the stop bit (1), 1..8 are
                        // data bits LSB first (shift_reg[bit_pos]).
                        if (bit_pos + 4'd1 == 4'd9)
                            tx_r <= 1'b1;
                        else
                            tx_r <= shift_reg[bit_pos];
                    end
                end else begin
                    cycle_cnt <= cycle_cnt + 16'd1;
                end
            end
        end
    end

endmodule
