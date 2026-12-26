# prog_timer.asm — timer wired into MEM test (Day 13)
# Runs on the pipelined CPU only (tb/timer_cpu_tb.v). The single-cycle
# CPU has no timer, so there is no differential check for this program.
#
# Driver pattern, exactly as documented on Day 12: poll STATUS bit 0
# (match) with LW; there is no interrupt controller yet, so the irq
# pin is checked by the testbench while the driver polls. One-shot:
#   COMPARE = 10, COUNT = 0, CTRL = 5 (enable + irq_enable)
#   poll until match, then COUNT must be held at 10 and enable must
#   have self-cleared; clear the match with write-1-to-clear.
# Register read-backs:
#   x20 = STATUS before (expect 0: no match, disabled)
#   x21 = COUNT before (expect 0)
#   x22 = COMPARE readback (expect 10)
#   x23 = STATUS after match (expect 1: match=1, enable mirror=0)
#   x24 = COUNT after match (expect 10: one-shot holds at COMPARE)
#   x25 = CTRL after match (expect 4: irq_enable only, enable cleared)
#   x26 = STATUS after write-1-to-clear (expect 0)
#   x27 = unmapped offset 0x10 read (expect 0)
#   x28 = STATUS after a store to 0x10 (expect 0: write ignored)
#   x29 = ordinary RAM load after a store (expect 42: the decode
#         must not break plain data memory)
# The D-cache counters are checked too: the only load the cache may
# ever see is the RAM load (1 miss + 1 hit on re-presentation). Every
# timer poll must bypass it — STATUS must never be cached.

    lui x10, 0x60000         # timer base 0x60000000
    lw x20, 0x0C(x10)        # STATUS before: expect 0
    lw x21, 0x00(x10)        # COUNT before: expect 0
    addi x12, x0, 10
    sw x12, 0x08(x10)        # COMPARE = 10
    lw x22, 0x08(x10)        # COMPARE readback: expect 10
    sw x0, 0x00(x10)         # COUNT = 0 (exact: write freezes timer)
    addi x13, x0, 5          # CTRL: enable + irq_enable, one-shot
    sw x13, 0x04(x10)        # start; match 11 cycles after this lands

wait1:
    lw x11, 0x0C(x10)        # STATUS
    andi x11, x11, 1         # match bit
    beq x11, x0, wait1
    lw x23, 0x0C(x10)        # STATUS: expect match=1, enable=0 -> 1
    lw x24, 0x00(x10)        # COUNT held at COMPARE: expect 10
    lw x25, 0x04(x10)        # CTRL: expect irq_enable only -> 4
    addi x14, x0, 1
    sw x14, 0x0C(x10)        # write-1-to-clear the match
    lw x26, 0x0C(x10)        # STATUS after clear: expect 0

    lw x27, 0x10(x10)        # unmapped offset: expect 0
    addi x15, x0, 255
    sw x15, 0x10(x10)        # ignored: must not disturb the timer
    lw x28, 0x0C(x10)        # STATUS still 0

    addi x16, x0, 42
    sw x16, 64(x0)           # plain RAM store
    lw x29, 64(x0)           # plain RAM load: expect 42

end:
    jal x0, end
