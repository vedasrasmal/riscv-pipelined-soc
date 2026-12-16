# prog_demo.asm — end-to-end demo (Day 9)
# Runs on the pipelined CPU only (tb/demo_e2e_tb.v). The single-cycle
# CPU has neither the accelerator nor the UART, so there is no
# differential check for this program: the testbench computes the
# expected result from A and B itself (signed matmul, ReLU, saturate
# to [0, 127]), formats the expected byte stream with its own decimal
# conversion, and compares it against the bytes it decodes off the
# UART wire (8N1, 10 cycles/bit in simulation — no baud rate claimed).
#
# What the program does, start to finish on the SoC:
#   1. Stages A and B into the accelerator window at 0x80000000
#      (one row per word, byte lane = column, little-endian).
#   2. Launches the run with the custom `mmat` instruction and keeps
#      the launch status in x28 (expect 0: launched and done).
#   3. Reads the four C rows back into x20-x23.
#   4. Prints the result over the UART at 0x40000000, polling STATUS
#      bit 0 (busy) before every TX_DATA write, exactly the Day 7/8
#      driver pattern. Decimal conversion is repeated subtraction —
#      the CPU has no M extension, so there is no divide to use.
#
#   A = [  3  -2   5   1 ]      B = [ 2  0 -1  4 ]
#       [ 40  30  -3   2 ]          [ 1  3  2 -2 ]
#       [ -1   6   2  -5 ]          [ 0 -2  5  1 ]
#       [ 22  -4   3  18 ]          [ 3  1 -3  2 ]
#
# Expected C = relu(A*B) saturated to [0, 127] (raw 135 in the last
# element saturates to 127; six raw negatives ReLU to 0), printed as:
#
#   C = relu(A*B)
#   7 0 15 23
#   116 98 0 101
#   0 9 38 0
#   94 0 0 127
#
# Register convention for this program:
#   x10 = accelerator base, x11 = UART base (never clobbered)
#   x12 = argument to putc / print_dec (char / value 0..127)
#   x20-x23 = C rows, x28 = mmat status (checked by the testbench)
#   sp  = stack in plain RAM (top of the 1 KiB data memory);
#         print_dec pushes ra because it calls putc.
# putc clobbers x5 only. print_dec clobbers x5, x6, x7, x12, x29, x30.

    addi sp, x0, 1024        # stack top: end of 1 KiB data memory
    lui x10, 0x80000         # accelerator base 0x80000000
    lui x11, 0x40000         # UART base 0x40000000

# --- stage A (offsets 0x10-0x1C) ---
    lui x13, 0x01060         # A row 0 = 0x0105FE03 = [3, -2, 5, 1]
    addi x13, x13, -509
    sw x13, 0x10(x10)
    lui x13, 0x02FD2         # A row 1 = 0x02FD1E28 = [40, 30, -3, 2]
    addi x13, x13, -472
    sw x13, 0x14(x10)
    lui x13, 0xFB020         # A row 2 = 0xFB0206FF = [-1, 6, 2, -5]
    addi x13, x13, 1791
    sw x13, 0x18(x10)
    lui x13, 0x12040         # A row 3 = 0x1203FC16 = [22, -4, 3, 18]
    addi x13, x13, -1002
    sw x13, 0x1C(x10)

# --- stage B (offsets 0x20-0x2C) ---
    lui x13, 0x04FF0         # B row 0 = 0x04FF0002 = [2, 0, -1, 4]
    addi x13, x13, 2
    sw x13, 0x20(x10)
    lui x13, 0xFE020         # B row 1 = 0xFE020301 = [1, 3, 2, -2]
    addi x13, x13, 769
    sw x13, 0x24(x10)
    lui x13, 0x01060         # B row 2 = 0x0105FE00 = [0, -2, 5, 1]
    addi x13, x13, -512
    sw x13, 0x28(x10)
    lui x13, 0x02FD0         # B row 3 = 0x02FD0103 = [3, 1, -3, 2]
    addi x13, x13, 259
    sw x13, 0x2C(x10)

    mmat x28, x0, x0         # launch + wait; x28 = status (expect 0)
    lw x20, 0x30(x10)        # C row 0
    lw x21, 0x34(x10)        # C row 1
    lw x22, 0x38(x10)        # C row 2
    lw x23, 0x3C(x10)        # C row 3

# --- header: "C = relu(A*B)\n" (no data segment in this assembler,
#     so the string is unrolled one addi + call per character) ---
    addi x12, x0, 67         # 'C'
    jal ra, putc
    addi x12, x0, 32         # ' '
    jal ra, putc
    addi x12, x0, 61         # '='
    jal ra, putc
    addi x12, x0, 32         # ' '
    jal ra, putc
    addi x12, x0, 114        # 'r'
    jal ra, putc
    addi x12, x0, 101        # 'e'
    jal ra, putc
    addi x12, x0, 108        # 'l'
    jal ra, putc
    addi x12, x0, 117        # 'u'
    jal ra, putc
    addi x12, x0, 40         # '('
    jal ra, putc
    addi x12, x0, 65         # 'A'
    jal ra, putc
    addi x12, x0, 42         # '*'
    jal ra, putc
    addi x12, x0, 66         # 'B'
    jal ra, putc
    addi x12, x0, 41         # ')'
    jal ra, putc
    addi x12, x0, 10         # '\n'
    jal ra, putc

# --- row 0 (x20): four decimals, space-separated, newline ---
    andi x12, x20, 255
    jal ra, print_dec
    addi x12, x0, 32
    jal ra, putc
    srli x12, x20, 8
    andi x12, x12, 255
    jal ra, print_dec
    addi x12, x0, 32
    jal ra, putc
    srli x12, x20, 16
    andi x12, x12, 255
    jal ra, print_dec
    addi x12, x0, 32
    jal ra, putc
    srli x12, x20, 24
    andi x12, x12, 255
    jal ra, print_dec
    addi x12, x0, 10
    jal ra, putc

# --- row 1 (x21) ---
    andi x12, x21, 255
    jal ra, print_dec
    addi x12, x0, 32
    jal ra, putc
    srli x12, x21, 8
    andi x12, x12, 255
    jal ra, print_dec
    addi x12, x0, 32
    jal ra, putc
    srli x12, x21, 16
    andi x12, x12, 255
    jal ra, print_dec
    addi x12, x0, 32
    jal ra, putc
    srli x12, x21, 24
    andi x12, x12, 255
    jal ra, print_dec
    addi x12, x0, 10
    jal ra, putc

# --- row 2 (x22) ---
    andi x12, x22, 255
    jal ra, print_dec
    addi x12, x0, 32
    jal ra, putc
    srli x12, x22, 8
    andi x12, x12, 255
    jal ra, print_dec
    addi x12, x0, 32
    jal ra, putc
    srli x12, x22, 16
    andi x12, x12, 255
    jal ra, print_dec
    addi x12, x0, 32
    jal ra, putc
    srli x12, x22, 24
    andi x12, x12, 255
    jal ra, print_dec
    addi x12, x0, 10
    jal ra, putc

# --- row 3 (x23) ---
    andi x12, x23, 255
    jal ra, print_dec
    addi x12, x0, 32
    jal ra, putc
    srli x12, x23, 8
    andi x12, x12, 255
    jal ra, print_dec
    addi x12, x0, 32
    jal ra, putc
    srli x12, x23, 16
    andi x12, x12, 255
    jal ra, print_dec
    addi x12, x0, 32
    jal ra, putc
    srli x12, x23, 24
    andi x12, x12, 255
    jal ra, print_dec
    addi x12, x0, 10
    jal ra, putc

end:
    jal x0, end

# putc: send the byte in x12. Polls STATUS busy (bit 0) first — a
# TX_DATA write while busy is ignored by the module, so the poll is
# what makes back-to-back characters safe. Clobbers x5.
putc:
    lw x5, 0x04(x11)         # STATUS
    andi x5, x5, 1           # busy bit
    bne x5, x0, putc
    sw x12, 0x00(x11)        # TX_DATA
    jalr x0, 0(ra)

# print_dec: print the value in x12 (0..127, the accelerator's output
# range) in decimal with no leading zeros. Repeated subtraction
# stands in for the divide this CPU does not have. Pushes ra on the
# stack because it calls putc. Clobbers x5, x6, x7, x12, x29, x30.
print_dec:
    addi sp, sp, -4
    sw ra, 0(sp)
    addi x29, x12, 0         # x29 = remaining value
    addi x30, x0, 0          # x30 = printed-a-digit flag
    addi x7, x0, 100
    blt x29, x7, pd_tens     # value < 100: no hundreds digit
    sub x29, x29, x7         # at most one hundreds digit (max 127)
    addi x12, x0, 49         # '1'
    jal ra, putc
    addi x30, x0, 1
pd_tens:
    addi x6, x0, 0           # x6 = tens digit
    addi x7, x0, 10
pd_tens_loop:
    blt x29, x7, pd_tens_done
    sub x29, x29, x7
    addi x6, x6, 1
    jal x0, pd_tens_loop
pd_tens_done:
    bne x30, x0, pd_tens_print  # hundreds printed: tens always shown
    beq x6, x0, pd_ones         # leading zero: skip the tens digit
pd_tens_print:
    addi x12, x6, 48         # '0' + digit
    jal ra, putc
pd_ones:
    addi x12, x29, 48        # x29 is now the ones digit
    jal ra, putc
    lw ra, 0(sp)
    addi sp, sp, 4
    jalr x0, 0(ra)
