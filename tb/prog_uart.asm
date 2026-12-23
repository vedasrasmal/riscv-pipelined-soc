# prog_uart.asm — UART wired into MEM test (Day 8)
# Runs on the pipelined CPU only (tb/uart_cpu_tb.v). The single-cycle
# CPU has no UART, so there is no differential check for this program:
# the testbench decodes the serial line itself (8N1, 10 cycles/bit in
# simulation — no baud rate claimed) and checks the bytes.
#
# Driver pattern, exactly as documented on Day 7: poll STATUS bit 0
# (busy) with LW, write the byte to TX_DATA with SW, repeat. Then:
#   x20 = STATUS after both bytes (expect 2: busy=0, tx_done=1)
#   x21 = TX_DATA read back (expect 0: write-only)
#   x22 = SPI TXRX read at 0x50000000 (expect 0: no transfer yet;
#         Day 11 wired the real master in place of the Day 8 stub)
#   x23 = SPI TXRX read right after a store there (expect 0: the
#         store starts a transfer, TXRX still holds the last
#         received byte until it completes)
#   x25 = ordinary RAM load after a store (expect 0x2A: the cleaned-up
#         decode must not break plain data memory)
# The D-cache counters are checked too: the only load the cache may
# ever see is the RAM load (1 miss + 1 hit on re-presentation). Every
# STATUS/SPI poll must bypass it — STATUS must never be cached.

    lui x10, 0x40000         # UART base 0x40000000

wait1:
    lw x11, 0x04(x10)        # STATUS
    andi x11, x11, 1         # busy bit
    bne x11, x0, wait1
    addi x12, x0, 72         # 'H'
    sw x12, 0x00(x10)        # TX_DATA

wait2:
    lw x11, 0x04(x10)
    andi x11, x11, 1
    bne x11, x0, wait2
    addi x12, x0, 105        # 'i'
    sw x12, 0x00(x10)

wait3:
    lw x11, 0x04(x10)
    andi x11, x11, 1
    bne x11, x0, wait3
    lw x20, 0x04(x10)        # STATUS: expect busy=0, tx_done=1 -> 2
    lw x21, 0x00(x10)        # TX_DATA is write-only: expect 0

    lui x13, 0x50000         # SPI base 0x50000000
    lw x22, 0x00(x13)        # TXRX before any transfer: expect 0
    addi x14, x0, 85
    sw x14, 0x00(x13)        # starts a transfer (miso tied 0 in the tb)
    lw x23, 0x00(x13)        # mid-transfer TXRX: still expect 0

    addi x24, x0, 42         # 0x2A
    sw x24, 64(x0)           # plain RAM store
    lw x25, 64(x0)           # plain RAM load: expect 42

end:
    jal x0, end
