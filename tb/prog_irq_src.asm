# prog_irq_src.asm — UART/SPI interrupt sources test (Day 18)
# Runs on the pipelined CPU only (tb/irq_src_cpu_tb.v). The
# single-cycle CPU has no interrupt controller, so there is no
# differential check for this program.
#
# Day 17 wired timer_irq into source 0 of the controller at
# 0x90000000; Day 18 claims source 1 for UART tx_done and source 2
# for SPI done, each a level line cleared at the device by writing
# 1 to that peripheral's STATUS bit 1 (write-1-to-clear, also new
# on Day 18 — before it, tx_done/done could only be cleared by
# starting the next byte, so a claimed interrupt could never
# drain). This program unmasks sources 1 and 2, opens the global
# gate, starts a UART byte and an SPI transfer back to back, and
# waits until BOTH are pending at once (SPI finishes first: 80
# cycles against the UART frame's 100). With both pending, CLAIM
# must return the UART first (source 1 outranks source 2), then —
# after the UART flag is cleared at the device and the re-latched
# level line claimed again, the Day 17 contract — the SPI, then
# its re-latch the same way. Finally PENDING/STATUS read 0, CLAIM
# on empty returns 0, and both peripheral STATUS registers read 0
# (busy low, done cleared by the write-1-to-clear stores).
# Register read-backs:
#   x20 = PENDING before (expect 0)
#   x21 = ENABLE readback (expect 6: sources 1 and 2 unmasked)
#   x22 = STATUS with both pending (expect 0x106: active bits 1
#         and 2 set, irq bit 8 up behind the open gate)
#   x23 = first CLAIM (expect 2: source 1 UART wins priority)
#   x24 = second CLAIM (expect 2: level line re-latched because
#         tx_done was cleared only after the first claim)
#   x25 = third CLAIM (expect 3: source 2 SPI)
#   x26 = fourth CLAIM (expect 3: SPI done re-latched the same way)
#   x27 = PENDING after (expect 0)
#   x28 = STATUS after (expect 0: irq back down)
#   x29 = CLAIM on empty (expect 0)
#   x30 = UART STATUS after (expect 0: not busy, tx_done cleared)
#   x31 = SPI STATUS after (expect 0: not busy, done cleared)
# The D-cache counters are checked too: this program makes no RAM
# load at all, so hits and misses must both stay 0 — every load
# here is a peripheral load and must bypass the cache.

    lui x10, 0x90000         # interrupt controller base 0x90000000
    lui x17, 0x40000         # UART base 0x40000000
    lui x18, 0x50000         # SPI base 0x50000000
    lw x20, 0x00(x10)        # PENDING before: expect 0
    addi x12, x0, 6
    sw x12, 0x04(x10)        # ENABLE = 6 (sources 1 and 2 unmasked)
    lw x21, 0x04(x10)        # ENABLE readback: expect 6
    addi x15, x0, 1
    sw x15, 0x0C(x10)        # CTRL = 1: open the global gate

    addi x13, x0, 65         # 'A'
    sw x13, 0x00(x17)        # UART TX_DATA: frame starts, 100 cycles
    addi x14, x0, 165        # 0xA5
    sw x14, 0x00(x18)        # SPI TXRX: transfer starts, 80 cycles

wait1:
    lw x11, 0x10(x10)        # irq STATUS
    andi x11, x11, 6         # active bits 1 and 2
    addi x12, x0, 6
    bne x11, x12, wait1      # until both UART and SPI are pending
    lw x22, 0x10(x10)        # STATUS: expect 0x106 (irq up)
    lw x23, 0x08(x10)        # CLAIM: expect 2 (UART, source 1)
    addi x15, x0, 2
    sw x15, 0x04(x17)        # clear UART tx_done (write-1-to-clear)
    lw x24, 0x08(x10)        # CLAIM again: expect 2 (re-latched)
    lw x25, 0x08(x10)        # CLAIM: expect 3 (SPI, source 2)
    sw x15, 0x04(x18)        # clear SPI done (write-1-to-clear)
    lw x26, 0x08(x10)        # CLAIM again: expect 3 (re-latched)
    lw x27, 0x00(x10)        # PENDING: expect 0
    lw x28, 0x10(x10)        # STATUS: expect 0 (irq down)
    lw x29, 0x08(x10)        # CLAIM on empty: expect 0
    lw x30, 0x04(x17)        # UART STATUS: expect 0
    lw x31, 0x04(x18)        # SPI STATUS: expect 0

end:
    jal x0, end
