# RV32I Pipelined SoC

A 5-stage pipelined RV32I system-on-chip in Verilog, with direct-mapped
caches, a memory-mapped 4x4 matrix-multiply accelerator, and UART/SPI
peripherals — built up from a verified single-cycle CPU.

## Status

Work in progress. The starting point is the finished single-cycle CPU from
[riscv-single-cycle-cpu](https://github.com/vedasrasmal/riscv-single-cycle-cpu)
(7 RTL modules, 174/174 checks pass), copied here unchanged as the baseline
the pipeline is built from.

| Piece | State |
|---|---|
| Single-cycle baseline (alu, control unit, regfile, memories, top CPU) | Done — copied unchanged from the verified CPU |
| Pipeline registers (IF/ID, ID/EX, EX/MEM, MEM/WB) | Done — 21/21 checks pass |
| Pipelined datapath (split + forwarding + hazard unit) | Done — 4 programs + differential vs single-cycle CPU, see below |
| Direct-mapped I-cache (64 lines x 1 word, 256 B, hit/miss counters) | Done — miss costs one bubble, loop hit rate measured, see below |
| Direct-mapped D-cache | Planned |
| 4x4 matrix-multiply accelerator (memory-mapped) | Planned |
| UART TX + SPI master, SoC top level | Planned |
| End-to-end demo: tiny MLP inference on the accelerator | Planned |

## What is in this repo

- `rtl/` — Verilog sources. `icache.v` is the Day 3 work (direct-mapped
  I-cache, 64 lines x 1 word); `riscv_cpu_pipelined.v` and
  `hazard_forwarding.v` are the Day 2 work; `pipeline_regs.v` is Day 1;
  the other seven files are the verified single-cycle baseline.
- `tb/` — self-checking testbenches, plus the assembler (`asm.py`) and
  the four test programs (`.asm` + `.hex`). Every check prints PASS
  or FAIL, and the run ends non-zero (`$fatal`) if anything fails.
  `tb/icache_tb.v` tests the cache on its own: first fetch misses,
  re-fetch hits, tag eviction (word 0 vs word 64), loop hit rate,
  and reset clearing the cache.
- `docs/design-log.md` — the reasoning behind every non-obvious
  choice (branch in EX, JAL in ID, WB->ID forwarding, load-use stall).
- `sim/` — simulation outputs (ignored by git).

## How to run the tests

Needs Icarus Verilog 12.0.

```sh
# Pipeline registers only (21 checks)
iverilog -o sim/pipeline_regs_tb.vvp rtl/pipeline_regs.v tb/pipeline_regs_tb.v
vvp sim/pipeline_regs_tb.vvp

# I-cache only (standalone: miss/hit, tag eviction, loop hit rate, reset)
iverilog -o sim/icache_tb.vvp rtl/icache.v rtl/instr_mem.v tb/icache_tb.v
vvp sim/icache_tb.vvp

# Full pipelined CPU: 4 programs, each checked against the expected
# values AND against the single-cycle CPU (differential, full register
# file + full data memory — 1,232 checks in total, including the two
# I-cache counter checks)
iverilog -o sim/cpu_pipelined_tb.vvp rtl/*.v tb/cpu_pipelined_tb.v
vvp sim/cpu_pipelined_tb.vvp
```

Expected: the I-cache test prints a 63% hit rate (21 hits / 12 misses
over 33 fetch presentations before its reset check) and ends in
`ALL TESTS PASSED`; `PIPELINE REGS TEST SUMMARY: 21/21 passed` and
`PIPELINED CPU TEST SUMMARY: 1232/1232 passed`, both ending in
`ALL TESTS PASSED`. The CPU run also prints the
I-cache counters per program; prog_branch must show a hit rate above
50% (its 3-instruction loop runs 5 times; measured 61%).

## Design notes

- Pipeline structure follows Harris & Harris, *Digital Design and Computer
  Architecture* (RISC-V edition): IF / ID / EX / MEM / WB, with a forwarding
  unit and load-use stall.
- Every pipeline register has the same control discipline: synchronous
  active-high reset, `stall` holds the value, `flush` clears it to a bubble.
  The IF/ID bubble is the NOP instruction `0x00000013`; the other stages
  clear every control bit to 0.
- The accelerator is memory-mapped: the CPU writes two 4x4 int8
  matrices and a start bit to its registers, polls a done flag, and
  reads back the 4x4 result. A Python golden model checks the results.
  In Phase 4 it also gets a custom matmul instruction in the RISC-V
  custom-0 opcode space, so a program can launch it straight from the
  register file.
- Branch resolved in EX, JAL in ID (see `docs/design-log.md` for why).
- Out of scope for this version: M-extension, floating point, DMA, an
  operating system, and real FPGA board bring-up.

## Author

Vedas Rasmal — B.Tech ENTC, GHRCEM Pune. Built with Muse (Emma).
