# prog_trap.asm — trap entry + mret test (Day 20)
# Runs on the pipelined CPU only (tb/trap_cpu_tb.v). The
# single-cycle CPU has no CSR state or interrupt controller, so
# there is no differential check for this program.
#
# Days 16-19 claimed interrupt sources 0-3 but the CPU never took
# the irq pin; software polled STATUS and claimed. Day 20 vectors
# to a handler instead. This program proves the whole loop with
# the timer on source 0:
#   1. mtvec is programmed to the handler and read back.
#   2. The timer match lands and the controller raises irq while
#      mstatus.MIE is still 0 — the program polls STATUS, sees the
#      irq bit up, and is NOT trapped (the poll loop exiting at
#      all proves the handler did not drain it early).
#   3. csrrs sets MIE; the very next instructions are the wait
#      loop, and the trap kills one of them — mepc must point
#      back into that loop.
#   4. The handler claims source 0, reads the timer STATUS,
#      clears the match write-1-to-clear, claims the re-latched
#      level line a second time (the Day 17 drain contract,
#      unchanged inside a handler), and mrets.
#   5. Main resumes in the wait loop, sees the handler's claim
#      value, exits, and reads back mcause/mepc/mstatus.
# Register read-backs:
#   x20 = old mtvec (expect 0)
#   x21 = mtvec readback (expect the handler address)
#   x22 = old mstatus when MIE was set (expect 0)
#   x23 = 99 (handler ran; main wrote 7 before enabling MIE)
#   x24 = first CLAIM in handler (expect 1: source 0)
#   x18 = second CLAIM in handler (expect 1: re-latched line)
#   x19 = PENDING in handler after drain (expect 0)
#   x31 = timer STATUS in handler (expect 1: match latched)
#   x25 = mcause (expect 0x8000000B: external interrupt)
#   x26 = mepc (expect an address inside the wait loop)
#   x27 = mstatus after mret (expect 0x88: MIE and MPIE set)
#   x28 = PENDING after (expect 0)
#   x29 = controller STATUS after (expect 0: irq back down)
#   x30 = old mstatus on csrrc clearing MIE (expect 0x88)
#   x14 = mstatus after the clear (expect 0x80: MPIE only)
#   x13 = unknown CSR 0x7C0 read (expect 0: reads 0, documented)
#   x16 = wait-loop iterations (expect > 0: main made progress
#         before and after the trap; exact count is timing, so
#         the testbench checks nonzero, not a number)
# The D-cache counters are checked too: this program makes no RAM
# load at all, so hits and misses must both stay 0.

    lui x10, 0x90000         # interrupt controller base 0x90000000
    lui x17, 0x60000         # timer base 0x60000000
    addi x5, x0, 132         # handler address 0x84 (from listing)
    csrrw x20, mtvec, x5     # x20 = old mtvec (0), mtvec = handler
    csrrs x21, mtvec, x0     # x21 = mtvec readback, pure read
    addi x12, x0, 1
    sw x12, 0x04(x10)        # ENABLE = 1 (source 0 unmasked)
    sw x12, 0x0C(x10)        # CTRL = 1: open the global gate
    addi x13, x0, 5
    sw x13, 0x08(x17)        # timer COMPARE = 5
    sw x0, 0x00(x17)         # timer COUNT = 0
    addi x13, x0, 5
    sw x13, 0x04(x17)        # timer CTRL = enable + irq_enable

poll:
    lw x11, 0x10(x10)        # controller STATUS
    andi x11, x11, 256       # irq bit 8
    beq x11, x0, poll        # until irq is up (MIE still 0: no trap)

    addi x23, x0, 7          # marker: handler overwrites with 99
    addi x24, x0, 0          # claim flag, set by the handler
    addi x16, x0, 0          # wait-loop counter
    addi x15, x0, 8          # mstatus.MIE mask
    csrrs x22, mstatus, x15  # set MIE; x22 = old mstatus (0)

wait:
    addi x16, x16, 1
    bne x24, x0, done        # handler sets x24 = 1, then mret here
    jal x0, wait

done:
    csrrs x25, mcause, x0    # expect 0x8000000B
    csrrs x26, mepc, x0      # expect inside the wait loop
    csrrs x27, mstatus, x0   # expect 0x88 (MIE restored, MPIE set)
    lw x28, 0x00(x10)        # PENDING: expect 0
    lw x29, 0x10(x10)        # STATUS: expect 0 (irq down)
    csrrc x30, mstatus, x15  # clear MIE; x30 = old mstatus (0x88)
    csrrs x14, mstatus, x0   # expect 0x80 (MPIE only)
    csrrs x13, 0x7C0, x0     # unknown CSR: expect 0

end:
    jal x0, end

handler:
    addi x23, x0, 99         # prove the handler ran
    lw x24, 0x08(x10)        # CLAIM: expect 1 (source 0, timer)
    lw x31, 0x0C(x17)        # timer STATUS: expect 1 (match)
    sw x12, 0x0C(x17)        # clear match (write-1-to-clear)
    lw x18, 0x08(x10)        # CLAIM again: expect 1 (re-latched)
    lw x19, 0x00(x10)        # PENDING: expect 0 (drained)
    mret                     # return to mepc, MIE restored
