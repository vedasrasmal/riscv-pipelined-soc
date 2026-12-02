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
| Pipelined datapath (split + forwarding + hazard unit) | Next |
| Direct-mapped I-cache and D-cache | Planned |
| 4x4 matrix-multiply accelerator (memory-mapped) | Planned |
| UART TX + SPI master, SoC top level | Planned |
| End-to-end demo: tiny MLP inference on the accelerator | Planned |

## What is in this repo

- `rtl/` — Verilog sources. `pipeline_regs.v` is the new work; the other
  seven files are the verified single-cycle baseline.
- `tb/` — self-checking testbenches. Every check prints PASS or FAIL, and the
  run ends non-zero (`$fatal`) if anything fails.
- `sim/` — simulation outputs (ignored by git).

## How to run the tests

Needs Icarus Verilog 12.0.

```sh
iverilog -o sim/pipeline_regs_tb.vvp rtl/pipeline_regs.v tb/pipeline_regs_tb.v
vvp sim/pipeline_regs_tb.vvp
```

Expected: `PIPELINE REGS TEST SUMMARY: 21/21 passed` and `ALL TESTS PASSED`.

## Design notes

- Pipeline structure follows Harris & Harris, *Digital Design and Computer
  Architecture* (RISC-V edition): IF / ID / EX / MEM / WB, with a forwarding
  unit and load-use stall.
- Every pipeline register has the same control discipline: synchronous
  active-high reset, `stall` holds the value, `flush` clears it to a bubble.
  The IF/ID bubble is the NOP instruction `0x00000013`; the other stages
  clear every control bit to 0.
- The accelerator is memory-mapped, not a new instruction: the CPU writes
  two 4x4 int8 matrices and a start bit to its registers, polls a done flag,
  and reads back the 4x4 result. A Python golden model checks the results.
- Out of scope for this version: M-extension, floating point, DMA, an
  operating system, and real FPGA board bring-up.

## Author

Vedas Rasmal — B.Tech ENTC, GHRCEM Pune. Built with Muse (Emma).
