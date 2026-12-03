# Design log — RV32I pipelined SoC

Every non-obvious choice in this build, with its reasoning, so a reader
sees thinking, not copying. Newest entries first.

## Day 2 — pipelined datapath + forwarding + hazard unit (3 Dec 2026)

- **Branch in EX, JAL in ID.** A branch needs its operands, so it can
  only be resolved in EX, where forwarding makes them fresh; resolving
  it in ID would read stale registers. JAL needs no register at all
  (target is PC + imm), so resolving it in ID saves a cycle of flush:
  a JAL flushes one instruction (IF/ID), a taken branch flushes two
  (IF/ID and ID/EX).
- **JAL never reaches EX as a jump.** The ID/EX `jump` input is gated
  to JALR only. JAL still flows through the pipe (it must write its
  PC+4 return address in WB), but its jump flag is consumed in ID.
  That way a jump in EX always means JALR, whose target is the ALU
  result (forwarded rs1 + imm) with bit 0 cleared — no extra flag has
  to be carried through the pipeline registers.
- **WB->ID forwarding exists because EX forwarding alone misses the
  3-apart case.** Forwarding to EX catches producers 1–2 instructions
  ahead (they are in MEM/WB by the time the consumer reaches EX). A
  producer exactly 3 ahead is already in WB while its consumer is
  still in ID — and the consumer latches its operands on the same
  clock edge the WB write lands, so the ID read is stale. The fix is
  a mux on the ID read that takes the WB value when the WB
  destination matches rs1/rs2 (x0 excluded). A producer in MEM while
  the consumer is in ID needs no ID forwarding: it reaches WB exactly
  when the consumer reaches EX.
- **Load-use stall is one bubble, not a forwarding shortcut.** A
  load's data is not ready until MEM, so no forwarding path can give
  it to the adjacent consumer in time. The hazard unit holds the PC
  and IF/ID for one cycle and flushes a bubble into ID/EX; the
  consumer then reads the load's value through ordinary EX
  forwarding when the load is in WB.
- **The hazard check is gated on which registers the ID instruction
  actually reads.** JAL, LUI and AUIPC read no source register, so a
  load whose destination happens to equal their rs field must not
  stall the pipe. R-type, I-type ALU, loads, stores, branches and
  JALR read rs1; R-type, stores and branches read rs2.
- **funct3 and the immediate are carried, not recomputed.** The
  branch compare in EX needs funct3, data memory in MEM needs it for
  load/store size, and LUI needs its immediate in WB — so funct3
  rides ID/EX -> EX/MEM and the immediate rides all the way to
  MEM/WB. Without them, every LUI would write back 0 and every
  load/store would use the wrong size. This was a real gap in the
  Day 1 registers, found by checking the three existing test programs
  against the pipeline before writing Day 2.
- **A load in MEM forwards its freshly read data.** The EX/MEM
  write-back value is built from the result_src mux, so for a load it
  is the data-memory read data (combinational in the MEM stage), not
  the ALU result. A consumer in EX therefore gets a load's value a
  full cycle before it is written back.
- **Store data is forwarded like ALU input B.** A store's data is
  rs2, latched into ID/EX and carried to MEM — so it gets the same
  forwarding mux as the ALU's B input, in EX.
- **Differential verification starts here.** The testbench runs the
  same four programs on the finished single-cycle CPU and on the
  pipeline, and compares the full register file (x0–x31) and the full
  data memory (256 words). The pipeline must match the golden model
  exactly — a single wrong value is a FAIL, not a warning.

## Day 1 — pipeline registers (2 Dec 2026)

- Four registers split the datapath into IF/ID, ID/EX, EX/MEM, MEM/WB
  (Harris & Harris structure). Every register shares one control
  discipline: synchronous active-high reset, `stall` holds the value,
  `flush` clears it to a bubble. The IF/ID bubble is the NOP
  `0x00000013`; the other stages clear every control bit to 0, which
  makes the instruction a harmless no-op as it flows down.
- The single-cycle CPU is copied unchanged into this repo as the
  baseline and the golden model. It is never edited here; the
  pipeline is new code on top of it.
