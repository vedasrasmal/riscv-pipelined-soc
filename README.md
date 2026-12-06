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
| Direct-mapped D-cache (64 lines x 1 word, 256 B, write-through, no-write-allocate, load counters) | Done — load miss costs one bubble, loop hit rate measured, see below |
| 4x4 matrix-multiply accelerator (memory-mapped, int8 + ReLU) | Done — standalone module + testbench, 4-cycle latency measured, see below |
| Custom matmul instruction (custom-0 opcode 0x0B) | Planned |
| UART TX + SPI master, SoC top level | Planned |
| End-to-end demo: tiny MLP inference on the accelerator | Planned |

Phase 3 (caches) is done — I-cache (Day 3) and D-cache (Day 4). Phase 4
(accelerator) is half done — the accelerator module (Day 5); the custom
matmul instruction is next.

## What is in this repo

- `rtl/` — Verilog sources. `matmul_accel.v` is the Day 5 work
  (memory-mapped 4x4 int8 matmul with ReLU, 16 parallel MACs, one k
  per cycle, 4-cycle latency); `dcache.v` is the Day 4 work
  (direct-mapped D-cache, 64 lines x 1 word, write-through,
  no-write-allocate); `icache.v` is the Day 3 work (direct-mapped
  I-cache, 64 lines x 1 word); `riscv_cpu_pipelined.v` and
  `hazard_forwarding.v` are the Day 2 work; `pipeline_regs.v` is Day 1;
  the other seven files are the verified single-cycle baseline.
- `tb/` — self-checking testbenches, plus the assembler (`asm.py`) and
  the four test programs (`.asm` + `.hex`). Every check prints PASS
  or FAIL, and the run ends non-zero (`$fatal`) if anything fails.
  `tb/matmul_accel_tb.v` tests the accelerator on its own: 32 cases
  (8 directed + 24 random) against a Python golden model
  (`tb/gen_matmul_vectors.py`, which writes the
  `tb/matmul_vectors_{a,b,c}.mem` files), plus start-while-busy,
  snapshot, C read-only, done-clear, unmapped-offset and reset
  checks. `tb/dcache_tb.v` tests the data cache on its own: first load misses,
  second hits, every load size with sign/zero extension, loop hit rate,
  tag eviction (word 0 vs word 64), byte/halfword store-load merge,
  no-write-allocate, and reset clearing the cache. `tb/icache_tb.v`
  tests the instruction cache the same way: first fetch misses,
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

# D-cache only (standalone: miss/hit, load sizes, loop hit rate, tag
# eviction, byte/halfword store-load merge, no-write-allocate, reset)
iverilog -o sim/dcache_tb.vvp rtl/dcache.v rtl/data_mem.v tb/dcache_tb.v
vvp sim/dcache_tb.vvp

# Matrix-multiply accelerator only (standalone: 32 cases vs the Python
# golden model, plus start-while-busy, snapshot, C read-only,
# done-clear, unmapped-offset and reset checks)
iverilog -o sim/matmul_accel_tb.vvp rtl/matmul_accel.v tb/matmul_accel_tb.v
vvp sim/matmul_accel_tb.vvp

# Full pipelined CPU: 4 programs, each checked against the expected
# values AND against the single-cycle CPU (differential, full register
# file + full data memory — 1,232 checks in total, including the two
# I-cache counter checks)
iverilog -o sim/cpu_pipelined_tb.vvp rtl/*.v tb/cpu_pipelined_tb.v
vvp sim/cpu_pipelined_tb.vvp
```

Expected: the I-cache test prints a 63% hit rate (21 hits / 12 misses
over 33 fetch presentations before its reset check) and the D-cache test
prints a 59% hit rate (26 hits / 18 misses over 44 load presentations,
with its loop's second pass at 8/8 hits), and both end in
`ALL TESTS PASSED`; `PIPELINE REGS TEST SUMMARY: 21/21 passed`,
`ICACHE TEST SUMMARY: 139/139 passed`,
`DCACHE TEST SUMMARY: 201/201 passed`,
`MATMUL ACCEL TEST SUMMARY: 245/245 passed` and
`PIPELINED CPU TEST SUMMARY: 1232/1232 passed`, all ending in
`ALL TESTS PASSED`. The accelerator run also prints a measured
start-to-done latency of 4 cycles on every case. The CPU run also prints the
I-cache counters per program; prog_branch must show a hit rate above
50% (its 3-instruction loop runs 5 times; measured 61%). It also prints
the D-cache counters per program (loads only): prog_arith 9 hits /
5 misses, prog_hazard 2/1, prog_branch and prog_lui 0/0 (no loads).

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
  It takes 4 cycles from start to done (measured in simulation, one k
  per cycle with 16 parallel MACs) and applies ReLU + saturation to
  [0, 127] itself, so the CPU reads finished activations. In Phase 4
  it also gets a custom matmul instruction in the RISC-V
  custom-0 opcode space, so a program can launch it straight from the
  register file.
- Branch resolved in EX, JAL in ID (see `docs/design-log.md` for why).
- Out of scope for this version: M-extension, floating point, DMA, an
  operating system, and real FPGA board bring-up.

## Author

Vedas Rasmal — B.Tech ENTC, GHRCEM Pune. Built with Muse (Emma).
