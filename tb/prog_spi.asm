# prog_spi.asm — SPI master wired into MEM test (Day 11)
# Runs on the pipelined CPU only (tb/spi_cpu_tb.v). The single-cycle
# CPU has no SPI, so there is no differential check for this program:
# the testbench is a behavioural mode-0 slave (changes miso on falling
# sclk, captures mosi on rising sclk) and checks both directions.
#
# Driver pattern, exactly as documented on Day 10: poll STATUS bit 0
# (busy) with LW, write the byte to TXRX with SW, poll again, read the
# received byte back from TXRX. Two full-duplex exchanges:
#   send 0xA5, slave answers 0x3C  -> x22 = 0x3C
#   send 0x5A, slave answers 0x96  -> x24 = 0x96
# Plus:
#   x20 = STATUS before any transfer (expect 0: busy=0, done=0)
#   x21 = TXRX before any transfer (expect 0)
#   x23 = STATUS after the first transfer (expect 2: busy=0, done=1)
#   x26 = unmapped offset 0x08 read (expect 0)
#   x27 = STATUS after a store to 0x08 (expect 2: write ignored,
#         no new transfer started)
#   x25 = ordinary RAM load after a store (expect 0x2A: the decode
#         must not break plain data memory)
# The D-cache counters are checked too: the only load the cache may
# ever see is the RAM load (1 miss + 1 hit on re-presentation). Every
# STATUS/TXRX poll must bypass it — STATUS must never be cached.

    lui x10, 0x50000         # SPI base 0x50000000
    lw x20, 0x04(x10)        # STATUS before: expect 0
    lw x21, 0x00(x10)        # TXRX before: expect 0

wait1:
    lw x11, 0x04(x10)        # STATUS
    andi x11, x11, 1         # busy bit
    bne x11, x0, wait1
    addi x12, x0, 165        # 0xA5
    sw x12, 0x00(x10)        # TXRX: start transfer 1

wait2:
    lw x11, 0x04(x10)
    andi x11, x11, 1
    bne x11, x0, wait2
    lw x22, 0x00(x10)        # received byte 1: expect 0x3C
    lw x23, 0x04(x10)        # STATUS: expect busy=0, done=1 -> 2

wait3:
    lw x11, 0x04(x10)
    andi x11, x11, 1
    bne x11, x0, wait3
    addi x12, x0, 90         # 0x5A
    sw x12, 0x00(x10)        # TXRX: start transfer 2

wait4:
    lw x11, 0x04(x10)
    andi x11, x11, 1
    bne x11, x0, wait4
    lw x24, 0x00(x10)        # received byte 2: expect 0x96

    lw x26, 0x08(x10)        # unmapped offset: expect 0
    addi x14, x0, 255
    sw x14, 0x08(x10)        # ignored: must not start a transfer
    lw x27, 0x04(x10)        # STATUS still 2 (done, not busy)

    addi x15, x0, 42         # 0x2A
    sw x15, 64(x0)           # plain RAM store
    lw x25, 64(x0)           # plain RAM load: expect 42

end:
    jal x0, end
