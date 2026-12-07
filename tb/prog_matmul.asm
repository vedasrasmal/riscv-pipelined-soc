# prog_matmul.asm — custom `mmat` instruction test (Day 6)
# Runs on the pipelined CPU only (tb/matmul_cpu_tb.v). The single-cycle
# CPU has no accelerator, so there is no differential check for this
# program: the expected C rows come from the Python golden model
# (tb/gen_matmul_vectors.py — cases 0 and 2).
#
# Case A: A = identity, B = mixed -> C = relu(B)
#   C rows: 03000700, 00000078, 02020202, 7f007f00
# Case B: A = B = all -128 -> C = all 127 (saturating)
#   C rows: 7f7f7f7f x 4
# Busy case: start a run with an SW to CTRL, then `mmat` while the unit
# is still busy -> status 1, and the running result is not corrupted.
#   C rows after it must still be 7f7f7f7f x 4.
# Forwarding check: `addi x6, x5, 0` right after the first mmat must see
# the status (0) forwarded from MEM, not a stale 0 from the ALU path.

# Base pointer to the accelerator window (0x80000000).
    lui x10, 0x80000

# --- Case A: stage A = identity ---
    addi x11, x0, 1          # A row 0 = 0x00000001
    sw x11, 0x10(x10)
    addi x11, x0, 256        # A row 1 = 0x00000100
    sw x11, 0x14(x10)
    lui x11, 0x00010         # A row 2 = 0x00010000
    sw x11, 0x18(x10)
    lui x11, 0x01000         # A row 3 = 0x01000000
    sw x11, 0x1C(x10)

# --- Case A: stage B = mixed ---
    lui x11, 0x039C0         # B row 0 = 0x039C07FB
    addi x11, x11, 2043
    sw x11, 0x20(x10)
    lui x11, 0x80010         # B row 1 = 0x8000FF78
    addi x11, x11, -136
    sw x11, 0x24(x10)
    lui x11, 0x02020         # B row 2 = 0x02020202
    addi x11, x11, 514
    sw x11, 0x28(x10)
    lui x11, 0x7F818         # B row 3 = 0x7F817F81
    addi x11, x11, -127
    sw x11, 0x2C(x10)

    mmat x5, x0, x0          # launch; x5 = status (expect 0)
    addi x6, x5, 0           # forwarding check: x6 must be 0
    lw x20, 0x30(x10)        # C row 0
    lw x21, 0x34(x10)        # C row 1
    lw x22, 0x38(x10)        # C row 2
    lw x23, 0x3C(x10)        # C row 3

# --- Case B: A = B = all -128 (row word 0x80808080) ---
    lui x12, 0x80808
    addi x12, x12, 128
    sw x12, 0x10(x10)
    sw x12, 0x14(x10)
    sw x12, 0x18(x10)
    sw x12, 0x1C(x10)
    sw x12, 0x20(x10)
    sw x12, 0x24(x10)
    sw x12, 0x28(x10)
    sw x12, 0x2C(x10)
    mmat x5, x0, x0          # launch; x5 = status (expect 0)
    lw x24, 0x30(x10)        # C row 0
    lw x25, 0x34(x10)        # C row 1
    lw x26, 0x38(x10)        # C row 2
    lw x27, 0x3C(x10)        # C row 3

# --- Busy case: start with an SW, then mmat while the unit runs ---
    addi x13, x0, 1
    sw x13, 0x00(x10)        # start (A/B still hold case B)
    mmat x7, x0, x0          # unit busy: x7 = status (expect 1)
    lw x28, 0x30(x10)        # C rows must still be case B's result
    lw x29, 0x34(x10)
    lw x30, 0x38(x10)
    lw x31, 0x3C(x10)

end:
    jal x0, end
