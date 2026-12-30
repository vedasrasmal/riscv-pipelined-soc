# prog_irq.asm — interrupt controller wired into MEM test (Day 17)
# Runs on the pipelined CPU only (tb/irq_cpu_tb.v). The single-cycle
# CPU has no interrupt controller, so there is no differential check
# for this program.
#
# End-to-end driver pattern: the timer (0x60000000) raises timer_irq
# into source 0 of the controller (0x90000000). The global gate is
# still closed when the match lands, so the pending bit latches and
# STATUS shows the active set with irq held low; opening CTRL then
# raises irq with no extra cycle. CLAIM returns id+1 = 1 and clears
# the pending bit, but the timer match flag is still set, so the
# level line re-latches and a second CLAIM returns 1 again — the
# documented claim, clear-at-the-device contract. After the timer
# flag is cleared and the re-latched bit claimed, PENDING/STATUS
# read 0 and CLAIM on empty returns 0.
# Register read-backs:
#   x20 = PENDING before (expect 0)
#   x21 = ENABLE before (expect 0)
#   x22 = ENABLE readback (expect 1: source 0 unmasked)
#   x23 = CTRL before (expect 0: global gate closed)
#   x24 = STATUS after match, gate closed (expect 0x001: active
#         bit 0 set, irq bit 8 still 0)
#   x25 = STATUS after opening CTRL (expect 0x101: irq now up)
#   x26 = first CLAIM (expect 1: source 0, id+1)
#   x27 = second CLAIM (expect 1: level line re-latched because
#         the timer flag was cleared only after the first claim)
#   x28 = PENDING after (expect 0)
#   x29 = STATUS after (expect 0: irq back down)
#   x30 = CLAIM on empty (expect 0)
#   x31 = ordinary RAM load after a store (expect 42: the decode
#         must not break plain data memory)
# The D-cache counters are checked too: the only load the cache may
# ever see is the RAM load (1 miss + 1 hit on re-presentation).
# Every timer/controller load must bypass it — PENDING and STATUS
# must never be cached.

    lui x10, 0x90000         # interrupt controller base 0x90000000
    lui x17, 0x60000         # timer base 0x60000000
    lw x20, 0x00(x10)        # PENDING before: expect 0
    lw x21, 0x04(x10)        # ENABLE before: expect 0
    addi x12, x0, 1
    sw x12, 0x04(x10)        # ENABLE = 1 (source 0 unmasked)
    lw x22, 0x04(x10)        # ENABLE readback: expect 1
    lw x23, 0x0C(x10)        # CTRL before: expect 0 (gate closed)

    addi x13, x0, 10
    sw x13, 0x08(x17)        # timer COMPARE = 10
    sw x0, 0x00(x17)         # timer COUNT = 0
    addi x14, x0, 5          # timer CTRL: enable + irq_enable
    sw x14, 0x04(x17)        # start one-shot; timer_irq rises on match

wait1:
    lw x11, 0x0C(x17)        # timer STATUS
    andi x11, x11, 1         # match bit
    beq x11, x0, wait1
    lw x24, 0x10(x10)        # irq STATUS, gate closed: expect 0x001
    addi x15, x0, 1
    sw x15, 0x0C(x10)        # CTRL = 1: open the global gate
    lw x25, 0x10(x10)        # irq STATUS: expect 0x101 (irq up)
    lw x26, 0x08(x10)        # CLAIM: expect 1, clears pending bit 0
    sw x15, 0x0C(x17)        # clear timer match (write-1-to-clear)
    lw x27, 0x08(x10)        # CLAIM again: expect 1 (re-latched)
    lw x28, 0x00(x10)        # PENDING: expect 0
    lw x29, 0x10(x10)        # STATUS: expect 0 (irq down)
    lw x30, 0x08(x10)        # CLAIM on empty: expect 0

    addi x16, x0, 42
    sw x16, 64(x0)           # plain RAM store
    lw x31, 64(x0)           # plain RAM load: expect 42

end:
    jal x0, end
