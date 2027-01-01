# prog_gpio_irq.asm — GPIO rising-edge interrupt source test (Day 19)
# Runs on the pipelined CPU only (tb/gpio_irq_cpu_tb.v). The
# single-cycle CPU has no interrupt controller or GPIO window, so
# there is no differential check for this program.
#
# Day 18 claimed sources 1 (UART) and 2 (SPI); Day 19 claims
# source 3 for GPIO rising edges. The GPIO latches a rising edge
# of a synchronised pin into IRQ_STATUS (0x7000001C) and raises
# its irq line while an enabled latched edge is uncleared. This
# program unmasks source 3, opens the global gate, enables pin 4
# in the GPIO, and waits for the testbench to raise pin 4. Then
# it claims the interrupt, clears the edge at the GPIO
# (write-1-to-clear), and claims the controller bit that
# re-latched while the GPIO line was still high — the Day 17/18
# drain contract, now for a pin edge instead of a completion flag.
# Register read-backs:
#   x20 = PENDING before (expect 0)
#   x21 = controller ENABLE readback (expect 8: source 3 unmasked)
#   x22 = GPIO IRQ_EN readback (expect 16: pin 4 enabled)
#   x23 = controller STATUS with GPIO pending (expect 0x108:
#         active bit 3 set, irq bit 8 up behind the open gate)
#   x24 = first CLAIM (expect 4: source 3, id + 1)
#   x25 = GPIO IRQ_STATUS (expect 16: pin 4 edge latched)
#   x26 = second CLAIM (expect 4: re-latched level line, cleared
#         at the GPIO only after the first claim)
#   x27 = PENDING after (expect 0)
#   x28 = controller STATUS after (expect 0: irq back down)
#   x29 = CLAIM on empty (expect 0)
#   x30 = GPIO IRQ_STATUS after (expect 0: edge cleared)
#   x31 = GPIO DATA_IN (expect 16: pin 4 still high — the edge
#         latched, the level itself never went away)
# The D-cache counters are checked too: this program makes no RAM
# load at all, so hits and misses must both stay 0 — every load
# here is a peripheral load and must bypass the cache.

    lui x10, 0x90000         # interrupt controller base 0x90000000
    lui x17, 0x70000         # GPIO base 0x70000000
    lw x20, 0x00(x10)        # PENDING before: expect 0
    addi x12, x0, 8
    sw x12, 0x04(x10)        # ENABLE = 8 (source 3 unmasked)
    lw x21, 0x04(x10)        # ENABLE readback: expect 8
    addi x15, x0, 1
    sw x15, 0x0C(x10)        # CTRL = 1: open the global gate
    addi x13, x0, 16
    sw x13, 0x18(x17)        # GPIO IRQ_EN = 16 (pin 4 rising edge)
    lw x22, 0x18(x17)        # IRQ_EN readback: expect 16

wait1:
    lw x11, 0x10(x10)        # controller STATUS
    andi x11, x11, 8         # active bit 3
    bne x11, x12, wait1      # until the GPIO edge is pending
    lw x23, 0x10(x10)        # STATUS: expect 0x108 (irq up)
    lw x24, 0x08(x10)        # CLAIM: expect 4 (source 3)
    lw x25, 0x1C(x17)        # GPIO IRQ_STATUS: expect 16
    sw x13, 0x1C(x17)        # clear pin 4 edge (write-1-to-clear)
    lw x26, 0x08(x10)        # CLAIM again: expect 4 (re-latched)
    lw x27, 0x00(x10)        # PENDING: expect 0
    lw x28, 0x10(x10)        # STATUS: expect 0 (irq down)
    lw x29, 0x08(x10)        # CLAIM on empty: expect 0
    lw x30, 0x1C(x17)        # GPIO IRQ_STATUS: expect 0
    lw x31, 0x04(x17)        # GPIO DATA_IN: expect 16 (pin still high)

end:
    jal x0, end
