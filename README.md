# RV32I Pipelined SoC

A 5-stage pipelined RV32I system-on-chip in Verilog, with direct-mapped
caches, a memory-mapped 4x4 matrix-multiply accelerator, UART/SPI/timer/GPIO
peripherals, an interrupt controller fed by the timer, UART, SPI
and GPIO pin edges, and machine-mode trap entry that takes the
interrupt —
built up from a verified
single-cycle CPU.

## Status

Work in progress. The starting point is the finished single-cycle CPU from
[riscv-single-cycle-cpu](https://github.com/vedasrasmal/riscv-single-cycle-cpu)
(7 RTL modules, 174/174 checks pass), copied here unchanged as the baseline
the pipeline is built from.

| Piece | State |
|---|---|
| Single-cycle baseline (alu, control unit, regfile, memories, top CPU) | Done — copied unchanged from the verified CPU |
| Pipeline registers (IF/ID, ID/EX, EX/MEM, MEM/WB) | Done — 23/23 checks pass |
| Pipelined datapath (split + forwarding + hazard unit) | Done — 4 programs + differential vs single-cycle CPU, see below |
| Direct-mapped I-cache (64 lines x 1 word, 256 B, hit/miss counters) | Done — miss costs one bubble, loop hit rate measured, see below |
| Direct-mapped D-cache (64 lines x 1 word, 256 B, write-through, no-write-allocate, load counters) | Done — load miss costs one bubble, loop hit rate measured, see below |
| 4x4 matrix-multiply accelerator (memory-mapped, int8 + ReLU) | Done — standalone module + testbench, 4-cycle latency measured, see below |
| Custom matmul instruction (custom-0 opcode 0x0B) | Done — launch-and-wait `mmat`, status in rd, 17/17 checks pass, see below |
| UART TX (8N1, 10 cycles/bit in simulation) | Done — standalone 69/69, wired into MEM at 0x40000000 on Day 8, CPU test 13/13, see below |
| SPI master (mode 0, MSB first, 8-bit) | Done — standalone 32/32, wired into MEM at 0x50000000 on Day 11, CPU test 21/21, 80 cycles/byte measured, see below |
| End-to-end demo (stage A/B, `mmat`, print C in decimal over UART) | Done — 68/68 checks pass, 57 bytes verified on the wire, see below |
| 32-bit timer (count/compare, one-shot + auto-reload, maskable irq) | Done — standalone 33/33, COMPARE=10 fires in a measured 11 cycles, wired into MEM at 0x60000000 on Day 13, CPU test 14/14, see below |
| 32-bit GPIO (direction, atomic set/clear/toggle, synchronised inputs, rising-edge interrupt) | Done — standalone 48/48, input latency measured at 2 cycles, wired into MEM at 0x70000000 on Day 15, CPU test 16/16; rising-edge IRQ_EN/IRQ_STATUS on Day 19, edge-to-irq measured at 3 cycles, CPU test 17/17, see below |
| Interrupt controller (8 sources, latched pending, priority claim) | Done — standalone 50/50, latch latency measured at 1 cycle, wired into MEM at 0x90000000 on Day 17 (timer_irq on source 0), CPU test 18/18; UART tx_done on source 1 and SPI done on source 2 on Day 18, CPU test 18/18; GPIO rising edges on source 3 on Day 19, CPU test 17/17, see below |
| Trap entry + CSRs (mstatus/mtvec/mepc/mcause, csrrw/s/c, mret) | Done — Day 20, CPU test 21/21, mepc measured at the wait-loop head, see below |

Phase 3 (caches) is done — I-cache (Day 3) and D-cache (Day 4). Phase 4
(accelerator) is done — the accelerator module (Day 5) and the custom
matmul instruction wiring it to the CPU (Day 6). Phase 5 (peripherals)
is done as scoped — the UART TX module (Day 7, standalone) wired into
MEM with the SPI stub and cleaned-up address decode (Day 8). Day 9
closes the loop: one program stages two matrices, launches the
accelerator with `mmat`, reads the result back, and prints it over
the UART. Day 10 builds the SPI master as a standalone module (mode 0,
MSB first, full-duplex byte exchange checked against a behavioural
slave in the testbench) and Day 11 wires it into MEM at 0x50000000 in
place of the Day 8 stub: a CPU program polls STATUS, exchanges two
bytes through TXRX against the testbench slave, and the D-cache
counters prove every poll bypassed the cache. Phase 5 is now complete
with no stub left — UART and SPI both live in MEM. Day 12 builds a
32-bit timer as a standalone module (COUNT/CTRL/COMPARE/STATUS,
one-shot and auto-reload compare match, maskable irq flag), the same
standalone-then-wire order as the UART and SPI, and Day 13 wires it
into MEM at 0x60000000: a CPU program runs a one-shot compare match
by polling STATUS, the maskable `timer_irq` pin leaves the SoC, and
the D-cache counters prove every poll bypassed the cache. Day 14
builds a 32-bit GPIO as a standalone module (DATA_OUT/DATA_IN/DIR
plus atomic SET/CLEAR/TOGGLE, two-flop input synchroniser), the
same standalone-then-wire order, and Day 15 wires it into MEM at
0x70000000: a CPU program stages DATA_OUT while the pins are
inputs, reveals the output nibble with DIR, changes single pins
with SET/CLEAR/TOGGLE, and the D-cache counters prove every GPIO
load bypassed the cache. Day 16 builds an 8-source interrupt
controller as a standalone module (PENDING/ENABLE/CLAIM/CTRL/STATUS,
latched pending, per-source mask plus a global gate, priority claim
returning id+1), the same standalone-then-wire order, and Day 17
wires it into MEM at 0x90000000 with `timer_irq` on source 0, the
highest priority, and the single `irq` pin leaving the SoC: a CPU
program lets the timer match land in PENDING behind the closed
global gate, opens the gate, claims the interrupt, clears the
timer flag, and claims the re-latched level line a second time.
Day 18 claims two more sources — UART `tx_done` on source 1 and
SPI `done` on source 2 — and adds write-1-to-clear on STATUS
bit 1 in both peripherals, because until then those flags cleared
only when the next byte started, so a claimed level interrupt
could never drain: a CPU program starts a UART byte and an SPI
transfer back to back, waits until both are pending at once,
claims the UART first (source 1 outranks source 2), clears each
flag at its device, claims each re-latched line again, and ends
with PENDING/STATUS and both peripheral STATUS registers at 0.
Day 19 claims source 3 for GPIO rising edges: the GPIO latches a
rising edge of a synchronised pin into IRQ_STATUS (per-pin IRQ_EN
gates only the irq line, so edges can also be polled), holds the
line until software clears the edge write-1-to-clear, and a CPU
program claims the interrupt, clears the edge at the GPIO, and
claims the re-latched controller bit before it drains.
Day 20 takes the interrupt: `rtl/csr.v` holds mstatus (MIE/MPIE
only), mtvec (direct mode), mepc and mcause; csrrw/csrrs/csrrc
execute in MEM and write the old value to rd; when `irq` is high
and MIE is set, the EX/ID/IF instructions are killed, mepc takes
the oldest killed PC, mcause takes 0x8000000B (machine external
interrupt), MIE clears into MPIE, and the PC vectors to mtvec —
MEM/WB always complete, so the trap is precise. `mret` resolves
in EX, returns to mepc and restores MIE from MPIE. The handler
still claims through the controller and clears at the device:
Day 20 changes who calls the driver, not the drain contract.

## What is in this repo

- `rtl/` — Verilog sources. `csr.v` is the Day 20 work
  (mstatus/mtvec/mepc/mcause, trap entry state, mret restore),
  executed from MEM by the pipelined top; `irq_ctrl.v` is the Day 16 work
  (8-source interrupt controller, PENDING 0x00 / ENABLE 0x04 /
  CLAIM 0x08 / CTRL 0x0C / STATUS 0x10), wired into MEM at
  0x90000000 on Day 17 with `timer_irq` on source 0 and the `irq`
  pin leaving the SoC, with UART `tx_done` on source 1 and SPI
  `done` on source 2 since Day 18 (each cleared at the device by
  writing 1 to that peripheral's STATUS bit 1) and GPIO rising
  edges on source 3 since Day 19; `gpio.v` is the Day 14 work (32-bit
  GPIO, DATA_OUT 0x00 / DATA_IN 0x04 / DIR 0x08 / SET 0x0C /
  CLEAR 0x10 / TOGGLE 0x14, plus IRQ_EN 0x18 / IRQ_STATUS 0x1C
  since Day 19), wired into MEM at 0x70000000 on
  Day 15 with the pins leaving the SoC as `gpio_in` / `gpio_out` /
  `gpio_oe`; `timer.v` is the Day 12 work (32-bit
  timer, COUNT 0x00 / CTRL 0x04 / COMPARE 0x08 / STATUS 0x0C),
  wired into MEM at 0x60000000 on Day 13 with the irq pin leaving
  the SoC as `timer_irq`;
  `spi_master.v` is the Day 10 work (SPI
  master, mode 0, TXRX 0x00 / STATUS 0x04), wired into MEM at
  0x50000000 on Day 11 with the pins leaving the SoC as `spi_sclk` /
  `spi_mosi` / `spi_miso` / `spi_cs_n` / `spi_busy`;
  `uart_tx.v` is the Day 7 work (UART
  transmitter, 8N1, TX_DATA 0x00 / STATUS 0x04), wired into MEM at
  0x40000000 on Day 8 alongside the then-stub SPI window at 0x50000000 and
  the single `is_periph` decode in `riscv_cpu_pipelined.v`, which is
  also where the Day 6
  work lives (the accelerator at 0x80000000, the `mmat` launch and stall,
  the `is_mmat` bit through the pipeline registers);
  `matmul_accel.v` is the Day 5 work (memory-mapped 4x4 int8 matmul
  with ReLU, 16 parallel MACs, one k per cycle, 4-cycle latency);
  `dcache.v` is the Day 4 work (direct-mapped D-cache, 64 lines x 1
  word, write-through, no-write-allocate); `icache.v` is the Day 3 work
  (direct-mapped I-cache, 64 lines x 1 word); `riscv_cpu_pipelined.v`
  and `hazard_forwarding.v` are the Day 2 work; `pipeline_regs.v` is
  Day 1; the other seven files are the verified single-cycle baseline.
- `tb/` — self-checking testbenches, plus the assembler (`asm.py`) and
  the test programs (`.asm` + `.hex`; four differential programs plus
  `prog_matmul` for the custom instruction, `prog_uart` for the UART
  in MEM, `prog_spi` for the SPI master in MEM, `prog_timer` for the
  timer in MEM, `prog_gpio` for the GPIO in MEM, `prog_irq`,
  `prog_irq_src` and `prog_gpio_irq` for the interrupt controller
  in MEM, `prog_trap` for trap entry, and `prog_demo`
  for the end-to-end demo). Every check prints PASS
  or FAIL, and the run ends non-zero (`$fatal`) if anything fails.
  `tb/demo_e2e_tb.v` runs the Day 9 demo (`tb/prog_demo.asm`): the
  program stages A/B, launches `mmat`, reads C back, and prints it in
  decimal over the UART (repeated subtraction — no M extension). The
  testbench recomputes C from A and B itself, formats the expected
  byte stream with its own division/modulo conversion, decodes the
  wire, and compares all 57 bytes; the D-cache counters (16 hits /
  1 miss — the print routine's stack pops, nothing else) prove every
  STATUS poll and accelerator read bypassed the cache.
  `tb/matmul_accel_tb.v` tests the accelerator on its own: 32 cases
  (8 directed + 24 random) against a Python golden model
  (`tb/gen_matmul_vectors.py`, which writes the
  `tb/matmul_vectors_{a,b,c}.mem` files), plus start-while-busy,
  snapshot, C read-only, done-clear, unmapped-offset and reset
  checks. `tb/matmul_cpu_tb.v` tests the custom `mmat` instruction on
  the pipelined CPU only (`tb/prog_matmul.asm`, assembled by `tb/asm.py`,
  which also accepts the `mmat` mnemonic): two clean launches with C
  rows checked against the Python golden model, a busy launch that must
  report status 1 without corrupting the running result, the status
  forwarded to the very next instruction, and the measured MEM
  occupancy of 16 cycles. There is no differential check for this
  program — the single-cycle CPU has no accelerator.
  `tb/timer_tb.v` tests the timer on its own: one-shot match timing
  measured in cycles (COMPARE = 10 fires 11 edges after the enable
  write — 10 increments plus the match cycle), COUNT held at COMPARE
  with enable self-cleared, write-1-to-clear STATUS, irq masking
  with the match still latched, auto-reload COUNT sequence 0..4 at
  COMPARE = 4 sampled by back-to-back reads, COMPARE = 0 free-run
  with no match, exact COUNT write while enabled, 32-bit wraparound,
  unmapped offsets, and reset mid-run.
  `tb/timer_cpu_tb.v` tests the timer wired into the CPU
  (`tb/prog_timer.asm`): the driver sets COMPARE = 10, COUNT = 0 and
  CTRL = enable + irq_enable (one-shot), polls STATUS until the match
  latches, checks COUNT held at 10 with enable self-cleared, clears
  the match write-1-to-clear, and the testbench checks the
  `timer_irq` pin rose on the match and fell after the clear, plus
  D-cache counters (1 hit / 1 miss — the one plain RAM load) proving
  every poll bypassed the cache. `tb/gpio_tb.v` tests the GPIO on
  its own: staging DATA_OUT while pins are inputs (latch kept,
  `gpio_out` masked to 0), DIR revealing exactly the output bits,
  atomic SET/CLEAR/TOGGLE touching only the bits written as 1,
  switching back to input hiding but keeping the latch, the input
  synchroniser latency measured at exactly 2 cycles, DATA_IN
  reading output pins too, unmapped offsets, reset mid-run, and
  (Day 19) the rising-edge interrupt: edge-to-irq latency measured
  at exactly 3 cycles, a masked pin latching IRQ_STATUS without
  raising irq, falling edges latching nothing, write-1-to-clear
  draining the line, and enabling an already-latched edge raising
  irq at once.
  `tb/gpio_cpu_tb.v` tests the GPIO wired into the CPU
  (`tb/prog_gpio.asm`): the driver stages DATA_OUT = 0x3C while
  every pin is an input (the testbench checks `gpio_out` stayed
  masked to 0), reveals the low nibble with DIR = 0x0F, walks the
  latch 0x3C -> 0xBC -> 0xB8 -> 0x99 with SET/CLEAR/TOGGLE, reads
  DATA_IN = 0xA5 from the pins the testbench drives, and the
  testbench checks the final pins (`gpio_oe` = 0x0F, `gpio_out` =
  0x09) plus D-cache counters (1 hit / 1 miss — the one plain RAM
  load) proving every GPIO load bypassed the cache. `tb/irq_ctrl_tb.v`
  tests the interrupt controller on its own: pending latching while
  disabled, the per-source mask and global gate each holding `irq`
  low, CLAIM returning id+1 and clearing exactly that bit, the
  1-cycle latch latency measured in cycles, priority (lowest active
  index first), a pending-but-disabled source never claimed, a level
  source held high re-latching the cycle after its claim, unmapped
  offsets, and reset mid-run. `tb/irq_cpu_tb.v` tests the controller
  wired into the CPU (`tb/prog_irq.asm`): the driver unmasks source
  0 behind the closed global gate, starts a timer one-shot, reads
  STATUS = 0x001 after the match (active bit set, irq bit still 0),
  opens CTRL and reads STATUS = 0x101 on the very next load, claims
  1, clears the timer flag, claims the re-latched level line for 1
  again, then reads PENDING/STATUS = 0 and CLAIM on empty = 0; the
  testbench checks the `timer_irq` and SoC `irq` pins rose and fell
  again, plus D-cache counters (1 hit / 1 miss — the one plain RAM
  load) proving every controller load bypassed the cache.
  `tb/irq_src_cpu_tb.v` tests the Day 18 sources wired into the
  CPU (`tb/prog_irq_src.asm`): the driver unmasks sources 1 and 2,
  opens the global gate, starts a UART byte and an SPI transfer
  back to back, waits until both are pending (STATUS = 0x106),
  claims 2 (UART, source 1) before 3 (SPI, source 2) — priority
  proven end-to-end — clears each flag write-1-to-clear at its
  device, claims each re-latched level line again, then reads
  PENDING/STATUS = 0, CLAIM on empty = 0 and both peripheral
  STATUS registers = 0; the testbench checks the SoC `irq` pin
  rose and fell again, plus D-cache counters (0 hits / 0 misses —
  the program makes no RAM load) proving every peripheral load
  bypassed the cache. `tb/gpio_irq_cpu_tb.v` tests the Day 19
  source wired into the CPU (`tb/prog_gpio_irq.asm`): the driver
  unmasks source 3, opens the global gate, enables pin 4 in the
  GPIO, and the testbench raises pin 4 only after that enable
  write lands and holds it high; STATUS reads 0x108, CLAIM returns
  4, GPIO IRQ_STATUS reads 16, the edge is cleared
  write-1-to-clear at the GPIO, the re-latched controller bit is
  claimed for 4 again, then PENDING/STATUS = 0, CLAIM on empty =
  0, IRQ_STATUS = 0 and DATA_IN still reads 16 (only the latched
  edge was cleared, the pin never fell); the testbench checks the
  SoC `irq` pin rose and fell again, plus D-cache counters (0 hits
  / 0 misses) proving every peripheral load bypassed the cache.
  `tb/trap_cpu_tb.v` tests Day 20 trap entry wired into the CPU
  (`tb/prog_trap.asm`): the program programs mtvec to its handler,
  lets the timer match raise `irq` while MIE = 0 and polls STATUS
  to prove no trap is taken, sets MIE with csrrs, and spins in a
  wait loop; the handler claims source 0, clears the timer match,
  claims the re-latched line, and mrets back into the loop, which
  then exits and reads mcause = 0x8000000B, mepc inside the wait
  loop (measured at its head, 0x54), mstatus = 0x88 after mret,
  then clears MIE with csrrc and reads an unknown CSR as 0; the
  testbench checks the SoC `irq` pin rose and fell again, plus
  D-cache counters (0 hits / 0 misses).
  `tb/spi_master_tb.v` tests the SPI master on its own against a
  behavioural mode-0 slave that changes miso on falling sclk and
  captures mosi on rising sclk: full-duplex exchanges (0xA5/0x3C,
  0x00/0xFF, 0xFF/0x00), exactly 8 rising edges with cs_n low
  throughout, a measured 80-cycle transfer (16 half-periods x 5
  cycles — a simulation divider, no SPI clock rate claimed), a write
  while busy ignored, unmapped offsets, and reset mid-transfer.
  `tb/spi_cpu_tb.v` tests the SPI master wired into the CPU
  (`tb/prog_spi.asm`): the driver polls STATUS and exchanges 0xA5/0x3C
  then 0x5A/0x96 through TXRX against the testbench's behavioural
  mode-0 slave, exactly 8 rising sclk edges and a measured 80 cycles
  with cs_n low per transfer, unmapped offsets, and D-cache counters
  (1 hit / 1 miss — the one plain RAM load) proving every STATUS/TXRX
  poll bypassed the cache. `tb/uart_cpu_tb.v` tests the UART wired
  into the CPU (`tb/prog_uart.asm`): the driver polls STATUS and
  sends 'H', 'i', the testbench decodes the serial line itself, and
  the D-cache counters (1 hit / 1 miss — the one plain RAM load)
  prove every STATUS poll bypassed the cache; SPI TXRX reads 0
  before and during its first transfer. `tb/uart_tx_tb.v` tests the UART transmitter on its own: 0x41, 0x00
  and 0xFF frames checked bit by bit at mid-bit, a write while busy
  ignored with the running byte uncorrupted, STATUS busy/done flags,
  unmapped offsets reading 0, and reset mid-byte returning the line
  idle with the transmitter working again afterwards. Bit timing is
  10 cycles per bit in simulation (parameterised) — no baud rate is
  claimed.
  `tb/dcache_tb.v` tests the data cache on its own: first load misses,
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
# Pipeline registers only (23 checks)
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

# Custom mmat instruction only (pipelined CPU, no differential check:
# the single-cycle CPU has no accelerator)
iverilog -o sim/matmul_cpu_tb.vvp rtl/*.v tb/matmul_cpu_tb.v
vvp sim/matmul_cpu_tb.vvp

# UART transmitter only (standalone: 0x41/0x00/0xFF frames bit-checked,
# write-while-busy ignored, STATUS flags, unmapped offsets, reset)
iverilog -o sim/uart_tx_tb.vvp rtl/uart_tx.v tb/uart_tx_tb.v
vvp sim/uart_tx_tb.vvp

# UART wired into MEM (pipelined CPU: poll STATUS, send 'H' 'i', decode
# the wire, SPI TXRX probe, D-cache bypass counters)
iverilog -o sim/uart_cpu_tb.vvp rtl/*.v tb/uart_cpu_tb.v
vvp sim/uart_cpu_tb.vvp

# SPI master only (standalone: mode-0 slave in the testbench,
# full-duplex exchanges, write-while-busy ignored, reset mid-transfer)
iverilog -o sim/spi_master_tb.vvp rtl/spi_master.v tb/spi_master_tb.v
vvp sim/spi_master_tb.vvp

# SPI master wired into MEM (pipelined CPU: poll STATUS, exchange
# 0xA5/0x3C and 0x5A/0x96 through TXRX, D-cache bypass counters)
iverilog -o sim/spi_cpu_tb.vvp rtl/*.v tb/spi_cpu_tb.v
vvp sim/spi_cpu_tb.vvp

# Timer only (standalone: one-shot measured timing, auto-reload
# sequence, irq masking, write-1-to-clear, wraparound, reset mid-run)
iverilog -o sim/timer_tb.vvp rtl/timer.v tb/timer_tb.v
vvp sim/timer_tb.vvp

# Timer wired into MEM (pipelined CPU: one-shot COMPARE=10 match by
# polling STATUS, timer_irq pin, D-cache bypass counters)
iverilog -o sim/timer_cpu_tb.vvp rtl/*.v tb/timer_cpu_tb.v
vvp sim/timer_cpu_tb.vvp

# GPIO only (standalone: staged latch masked by DIR, atomic
# set/clear/toggle, 2-cycle input synchroniser, 3-cycle edge irq,
# reset mid-run)
iverilog -o sim/gpio_tb.vvp rtl/gpio.v tb/gpio_tb.v
vvp sim/gpio_tb.vvp

# GPIO wired into MEM (pipelined CPU: stage DATA_OUT, DIR reveal,
# atomic SET/CLEAR/TOGGLE, DATA_IN from the pads, D-cache bypass)
iverilog -o sim/gpio_cpu_tb.vvp rtl/*.v tb/gpio_cpu_tb.v
vvp sim/gpio_cpu_tb.vvp

# Interrupt controller only (standalone: latched pending, masks,
# priority claim, 1-cycle latch latency, held-high re-latch, reset)
iverilog -o sim/irq_ctrl_tb.vvp rtl/irq_ctrl.v tb/irq_ctrl_tb.v
vvp sim/irq_ctrl_tb.vvp

# Interrupt controller wired into MEM (pipelined CPU: timer match
# behind the closed gate, gate open, claim, re-latch, claim again,
# irq pin, D-cache bypass counters)
iverilog -o sim/irq_cpu_tb.vvp rtl/*.v tb/irq_cpu_tb.v
vvp sim/irq_cpu_tb.vvp

# UART/SPI interrupt sources (pipelined CPU: both pending at once,
# priority claim UART before SPI, write-1-to-clear at each device,
# re-latch claims, D-cache bypass counters)
iverilog -o sim/irq_src_cpu_tb.vvp rtl/*.v tb/irq_src_cpu_tb.v
vvp sim/irq_src_cpu_tb.vvp

# GPIO interrupt source (pipelined CPU: pin 4 rising edge claimed
# on source 3, cleared at the GPIO, re-latch claimed, D-cache bypass)
iverilog -o sim/gpio_irq_cpu_tb.vvp rtl/*.v tb/gpio_irq_cpu_tb.v
vvp sim/gpio_irq_cpu_tb.vvp

# Trap entry (pipelined CPU: mtvec handler, irq held off by MIE=0,
# csrrs sets MIE, handler claims/drains, mret, mcause/mepc readback)
iverilog -o sim/trap_cpu_tb.vvp rtl/*.v tb/trap_cpu_tb.v
vvp sim/trap_cpu_tb.vvp

# End-to-end demo (pipelined CPU: stage A/B, mmat, print C in decimal
# over the UART; testbench recomputes C and the expected byte stream
# itself and compares all 57 bytes off the wire)
iverilog -o sim/demo_e2e_tb.vvp rtl/*.v tb/demo_e2e_tb.v
vvp sim/demo_e2e_tb.vvp
```

Expected: the I-cache test prints a 63% hit rate (21 hits / 12 misses
over 33 fetch presentations before its reset check) and the D-cache test
prints a 59% hit rate (26 hits / 18 misses over 44 load presentations,
with its loop's second pass at 8/8 hits), and both end in
`ALL TESTS PASSED`; `PIPELINE REGS TEST SUMMARY: 23/23 passed`,
`ICACHE TEST SUMMARY: 139/139 passed`,
`DCACHE TEST SUMMARY: 201/201 passed`,
`MATMUL ACCEL TEST SUMMARY: 245/245 passed`,
`PIPELINED CPU TEST SUMMARY: 1232/1232 passed` and
`MMAT CPU TEST SUMMARY: 17/17 passed` and
`UART TX TEST SUMMARY: 69/69 passed` and
`UART CPU TEST SUMMARY: 13/13 passed` and
`DEMO E2E TEST SUMMARY: 68/68 passed` and
`SPI MASTER TEST SUMMARY: 32/32 passed` and
`SPI CPU TEST SUMMARY: 21/21 passed` and
`TIMER TEST SUMMARY: 33/33 passed` and
`TIMER CPU TEST SUMMARY: 14/14 passed` and
`GPIO TEST SUMMARY: 48/48 passed` and
`GPIO CPU TEST SUMMARY: 16/16 passed` and
`IRQ CTRL TEST SUMMARY: 50/50 passed` and
`IRQ CPU TEST SUMMARY: 18/18 passed` and
`IRQ SRC CPU TEST SUMMARY: 18/18 passed` and
`GPIO IRQ CPU TEST SUMMARY: 17/17 passed` and
`TRAP CPU TEST SUMMARY: 21/21 passed`, all ending in
`ALL TESTS PASSED`. The demo's 57 bytes on the wire are

```
C = relu(A*B)
7 0 15 23
116 98 0 101
0 9 38 0
94 0 0 127
```

and the wire is idle 6,201 cycles after reset — 5,700 of them the 57
hundred-cycle frames themselves (10 cycles/bit in simulation; no
baud rate claimed). The accelerator run also prints a measured
start-to-done latency of 4 cycles on every case. The mmat run also
prints the measured MEM occupancy of 16 cycles (6 + 6 + 4 — see
`docs/design-log.md` for why the busy launch is 4, not 5). The CPU run also prints the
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
  [0, 127] itself, so the CPU reads finished activations. It also has
  a custom matmul instruction in the RISC-V custom-0 opcode space:
  `mmat rd, x0, x0` launches a run straight from the pipeline and
  writes the launch status (0 = launched and done, 1 = ignored, the
  unit was busy) into rd; the driver still stages A/B and reads C back
  with ordinary SW/LW to the 0x80000000 window.
- Branch resolved in EX, JAL in ID (see `docs/design-log.md` for why).
- Out of scope for this version: M-extension, floating point, DMA, an
  operating system, and real FPGA board bring-up.

## Author

Vedas Rasmal — B.Tech ENTC, GHRCEM Pune. Built with Muse (Emma).
