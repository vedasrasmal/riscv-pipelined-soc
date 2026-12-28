# prog_gpio.asm — GPIO wired into MEM test (Day 15)
# Runs on the pipelined CPU only (tb/gpio_cpu_tb.v). The single-cycle
# CPU has no GPIO, so there is no differential check for this program.
#
# Driver pattern, exactly as documented on Day 14: stage DATA_OUT
# while the pins are still inputs, reveal the output bits with one
# DIR write, then change single pins with the atomic SET/CLEAR/
# TOGGLE registers (one store each, no load-modify-store). The
# testbench holds gpio_in = 0xA5 for the whole run, so DATA_IN must
# read 0xA5 once the two-flop synchroniser has filled (it has, long
# before the first DATA_IN load retires).
# Register read-backs:
#   x20 = DATA_OUT before (expect 0: reset latch)
#   x21 = DIR before (expect 0: every pin an input after reset)
#   x22 = DATA_IN (expect 0xA5: the pins the testbench is driving)
#   x23 = DATA_OUT after staging 0x3C (expect 0x3C, pins still masked)
#   x24 = DIR after writing 0x0F (expect 0x0F: low nibble outputs)
#   x25 = DATA_OUT after SET 0x80, CLEAR 0x04, TOGGLE 0x21
#         (0x3C | 0x80 = 0xBC, & ~0x04 = 0xB8, ^ 0x21 = 0x99)
#   x26 = SET read back (expect 0: write-only register)
#   x27 = unmapped offset 0x18 read (expect 0)
#   x28 = DATA_OUT after a store to 0x18 (expect 0x99: write ignored)
#   x29 = DATA_IN after a store to DATA_IN (expect 0xA5: read-only)
#   x30 = ordinary RAM load after a store (expect 42: the decode
#         must not break plain data memory)
# The pins are checked too: gpio_oe = 0x0F and gpio_out = 0x99 &
# 0x0F = 0x09 at the end, and gpio_out stayed 0 while 0x3C was
# staged with DIR = 0. The D-cache counters are checked as well:
# the only load the cache may ever see is the RAM load (1 miss + 1
# hit on re-presentation). Every GPIO load must bypass it — a
# cached DATA_IN would never see a pin change.

    lui x10, 0x70000         # GPIO base 0x70000000
    lw x20, 0x00(x10)        # DATA_OUT before: expect 0
    lw x21, 0x08(x10)        # DIR before: expect 0
    lw x22, 0x04(x10)        # DATA_IN: expect 0xA5 from the pads
    addi x12, x0, 60         # 0x3C
    sw x12, 0x00(x10)        # stage DATA_OUT = 0x3C, pins still inputs
    lw x23, 0x00(x10)        # DATA_OUT readback: expect 0x3C
    addi x13, x0, 15         # 0x0F
    sw x13, 0x08(x10)        # DIR = 0x0F: low nibble becomes outputs
    lw x24, 0x08(x10)        # DIR readback: expect 0x0F
    addi x14, x0, 128        # 0x80
    sw x14, 0x0C(x10)        # SET bit 7: latch 0x3C -> 0xBC
    addi x15, x0, 4          # 0x04
    sw x15, 0x10(x10)        # CLEAR bit 2: latch 0xBC -> 0xB8
    addi x16, x0, 33         # 0x21
    sw x16, 0x14(x10)        # TOGGLE bits 0,5: latch 0xB8 -> 0x99
    lw x25, 0x00(x10)        # DATA_OUT: expect 0x99
    lw x26, 0x0C(x10)        # SET is write-only: expect 0

    lw x27, 0x18(x10)        # unmapped offset: expect 0
    addi x17, x0, 255
    sw x17, 0x18(x10)        # ignored: must not disturb the latch
    lw x28, 0x00(x10)        # DATA_OUT still 0x99
    sw x17, 0x04(x10)        # DATA_IN is read-only: write ignored
    lw x29, 0x04(x10)        # DATA_IN still 0xA5

    addi x18, x0, 42
    sw x18, 64(x0)           # plain RAM store
    lw x30, 64(x0)           # plain RAM load: expect 42

end:
    jal x0, end
