//=============================================================================
// spi_master.v — SPI master, mode 0, 8-bit transfers, MSB first
// RV32I pipelined SoC (Vedas Rasmal, GHRCEM Pune)
//
// Day 10 proved the master on its own, exactly as Day 7 proved the UART
// transmitter before Day 8 wired it into MEM. Day 11 wires it into MEM
// at 0x50000000 (reserved as a stub since Day 8) in
// riscv_cpu_pipelined.v, gated by is_spi, with the pins leaving the SoC
// as spi_sclk / spi_mosi / spi_miso / spi_cs_n / spi_busy. Same bus
// style as uart_tx.v / matmul_accel.v so that wiring is a copy of the
// Day 8 pattern: clk, synchronous active-high rst, 32-bit addr (only
// addr[7:0] decoded), 32-bit write_data, mem_write, mem_read, 32-bit
// read_data, plus the SPI pins sclk / mosi / miso / cs_n, busy, and
// (Day 18) irq, the level done line feeding source 2 of the
// interrupt controller.
//
// Register map — offsets inside the SPI window (base 0x50000000,
// reserved on Day 8, wired in on Day 11; only addr[7:0] decoded here):
//   0x00  TXRX   — write a byte to start a transfer (only
//                  write_data[7:0] used); read returns the byte
//                  received during the last completed transfer
//                  (0 before the first one, and after reset).
//   0x04  STATUS — bit 0 = busy (read-only, 1 while a transfer is
//                  running), bit 1 = done, latched since the last
//                  transfer finished. done clears three ways:
//                  starting a new transfer, reset, and (Day 18)
//                  writing 1 to STATUS bit 1 (write-1-to-clear,
//                  writing 0 leaves it set) so an interrupt
//                  driver can clear it at the device after
//                  claiming source 2 of the interrupt controller.
//   anything else — read 0, writes ignored.
// Only word accesses are decoded — the driver must use SW/LW.
//
// Mode 0 (CPOL=0, CPHA=0): sclk idles low, cs_n idles high. On the
// start edge cs_n falls and mosi presents the MSB; miso is sampled on
// each rising sclk edge and mosi advances on each falling edge, MSB
// first. After the 8th falling edge cs_n rises, busy drops and done
// sets. One byte per cs_n assertion — no multi-byte framing in v1,
// and no CPOL/CPHA configuration: mode 0 only, stated plainly.
//
// Bit timing: parameter HALF_CYCLES (default 5 clock cycles per sclk
// half-period, so one byte takes 16 x 5 = 80 cycles with cs_n low).
// This is a simulation divider, not a claimed SPI clock rate — the
// SoC has no board clock to divide yet.
//
// Busy behaviour, copied from the UART/accelerator rule: a write to
// TXRX while busy is ignored (the running transfer is untouched) —
// the driver polls STATUS bit 0 first. Reset mid-transfer returns
// sclk low, cs_n high, busy/done clear, and the master works again.
//=============================================================================

`timescale 1ns / 1ps

module spi_master #(
    parameter HALF_CYCLES = 5
) (
    input  wire        clk,
    input  wire        rst,           // synchronous reset, active high
    input  wire [31:0] addr,          // byte address; only addr[7:0] decoded
    input  wire [31:0] write_data,    // store data (driver uses SW)
    input  wire        mem_write,     // 1 = store this cycle
    input  wire        mem_read,      // 1 = load this cycle (gates read_data)
    output wire [31:0] read_data,     // loaded value (word)
    output wire        sclk,          // SPI clock, idle low (mode 0)
    output wire        mosi,          // master out, MSB first
    input  wire        miso,          // master in, sampled on rising sclk
    output wire        cs_n,          // chip select, active low
    output wire        busy,          // 1 while a transfer is running
    output wire        irq            // done level (Day 18)
);

    localparam IDLE = 1'b0;
    localparam RUN  = 1'b1;

    reg         state;       // IDLE / RUN
    reg [7:0]   tx_reg;      // byte being sent
    reg [7:0]   rx_reg;      // byte received in the last transfer
    reg [7:0]   rx_shift;    // bits arriving in the running transfer
    reg [2:0]   bit_idx;     // 0..7, current bit (MSB first)
    reg         phase;       // 0 = sclk low half, 1 = sclk high half
    reg [15:0]  cycle_cnt;   // clocks spent in the current half-period
    reg         sclk_r;
    reg         mosi_r;
    reg         cs_n_r;
    reg         done_r;

    wire [7:0] off = addr[7:0];

    assign sclk = sclk_r;
    assign mosi = mosi_r;
    assign cs_n = cs_n_r;
    assign busy = (state == RUN);
    assign irq  = done_r;

    // ---- combinational read -------------------------------------------------
    // Mirrors uart_tx.v: read_data is 0 when the CPU is not loading.
    // TXRX reads back the last received byte; STATUS is busy/done.
    reg [31:0] read_data_r;
    always @(*) begin
        if (!mem_read) begin
            read_data_r = 32'd0;
        end else if (off == 8'h00) begin
            read_data_r = {24'd0, rx_reg};
        end else if (off == 8'h04) begin
            read_data_r = {30'd0, done_r, (state == RUN)};
        end else begin
            read_data_r = 32'd0;
        end
    end
    assign read_data = read_data_r;

    // ---- clocked: bus writes + transfer -------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            state     <= IDLE;
            tx_reg    <= 8'd0;
            rx_reg    <= 8'd0;
            rx_shift  <= 8'd0;
            bit_idx   <= 3'd0;
            phase     <= 1'b0;
            cycle_cnt <= 16'd0;
            sclk_r    <= 1'b0;
            mosi_r    <= 1'b0;
            cs_n_r    <= 1'b1;
            done_r    <= 1'b0;
        end else begin
            // Write-1-to-clear done (Day 18). Independent of the
            // transfer state machine, so a clear mid-transfer
            // cannot disturb sclk timing; the completion set below
            // is the later assignment, so a finish on the same edge
            // wins over a simultaneous clear and the event is not
            // lost.
            if (mem_write && (off == 8'h04) && write_data[1])
                done_r <= 1'b0;
            // A write to TXRX while idle starts a transfer; while busy
            // it is ignored and the running byte is untouched.
            if (mem_write && (off == 8'h00) && (state == IDLE)) begin
                tx_reg    <= write_data[7:0];
                rx_shift  <= 8'd0;
                state     <= RUN;
                bit_idx   <= 3'd0;
                phase     <= 1'b0;
                cycle_cnt <= 16'd0;
                sclk_r    <= 1'b0;
                mosi_r    <= write_data[7];   // MSB first, valid before
                                              // the first rising edge
                cs_n_r    <= 1'b0;
                done_r    <= 1'b0;
            end else if (state == RUN) begin
                if (cycle_cnt == HALF_CYCLES - 1) begin
                    cycle_cnt <= 16'd0;
                    if (phase == 1'b0) begin
                        // Rising edge: sample miso (mode 0).
                        sclk_r <= 1'b1;
                        phase  <= 1'b1;
                        rx_shift <= {rx_shift[6:0], miso};
                    end else begin
                        // Falling edge: advance mosi, or finish.
                        sclk_r <= 1'b0;
                        phase  <= 1'b0;
                        if (bit_idx == 3'd7) begin
                            state  <= IDLE;
                            rx_reg <= rx_shift;
                            cs_n_r <= 1'b1;
                            mosi_r <= 1'b0;
                            done_r <= 1'b1;
                        end else begin
                            bit_idx <= bit_idx + 3'd1;
                            mosi_r  <= tx_reg[3'd6 - bit_idx];
                        end
                    end
                end else begin
                    cycle_cnt <= cycle_cnt + 16'd1;
                end
            end
        end
    end

endmodule
