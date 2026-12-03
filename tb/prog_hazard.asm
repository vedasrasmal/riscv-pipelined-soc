# prog_hazard.asm — directed hazard tests for the pipelined CPU.
# Expected final state (checked by tb/cpu_pipelined_tb.v):
#   x5=7  x6=14 (3-apart, WB->ID forwarding)  x7=14
#   x8=42  x9=42  x10=84 (load-use stall)  x11=99  x12=55  x13=1
#   x14=42  x15=77 (load feeding a branch, taken)  x16=3
#   x17=6 (1-apart)  x18=5  x19=6  x20=11 (2-apart)
#   mem[0]=42  mem[1]=99 (store data forwarded from EX/MEM)
#   mem[2]=55 (store data forwarded from MEM/WB)

    addi x5, x0, 7        # x5 = 7 (producer for the 3-apart test)
    addi x1, x0, 1        # filler
    addi x2, x0, 2        # filler
    add  x6, x5, x5       # 3-apart: x5 is in WB while this is in ID
    add  x7, x5, x5       # x7 = 14 (already written back by now)
    addi x8, x0, 42       # x8 = 42
    sw   x8, 0(x0)        # mem[0] = 42
    lw   x9, 0(x0)        # x9 = 42
    add  x10, x9, x9      # load-use: x10 = 84 (one stall bubble)
    addi x11, x0, 99      # x11 = 99
    sw   x11, 4(x0)       # store data 1-apart: mem[1] = 99
    addi x12, x0, 55      # x12 = 55
    addi x13, x0, 1       # filler
    sw   x12, 8(x0)       # store data 2-apart: mem[2] = 55
    lw   x14, 0(x0)       # x14 = 42
    beq  x14, x8, skip    # load feeding a branch: taken (42 == 42)
    addi x15, x0, 99      # skipped
skip:
    addi x15, x0, 77      # x15 = 77
    addi x16, x0, 3       # x16 = 3
    add  x17, x16, x16    # 1-apart: x17 = 6
    addi x18, x0, 5       # x18 = 5
    addi x19, x0, 6       # x19 = 6
    add  x20, x18, x19    # 2-apart: x20 = 11

end:
    jal  x0, end           # sit here forever; testbench stops at end
