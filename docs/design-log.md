# Design log — RV32I pipelined SoC

Every non-obvious choice in this build, with its reasoning, so a reader
sees thinking, not copying. Newest entries first.

## Day 20 — trap entry for irq (2 Jan 2027)

- **The CPU finally takes the interrupt.** Days 16-19 claimed
  sources 0-3 while software polled and claimed; Day 20 adds the
  smallest honest trap path: `rtl/csr.v` with mstatus, mtvec,
  mepc and mcause, csrrw/csrrs/csrrc, trap entry on `irq`, and
  `mret`. Only MIE (bit 3) and MPIE (bit 7) of mstatus exist —
  one privilege mode means no MPP to store. mtvec is direct mode
  only (low two bits masked on write, so a vectored base cannot
  be programmed by accident), mepc's low two bits are masked
  (IALIGN = 32), and mcause is written by hardware as
  0x8000000B: interrupt, cause 11, machine external — the `irq`
  pin is the aggregated external line, the role a PLIC output
  plays. The immediate CSR forms and ecall/ebreak stay NOPs, a
  named scope cut; unknown CSR addresses read 0 and ignore
  writes, stated in the module header rather than silent.
- **CSR instructions execute in MEM, like mmat and the
  peripherals.** That one choice removes every new hazard: the
  rs1 operand arrives already forwarded (EX forwarding for
  producers 1-2 ahead, WB->ID for 3), the old value is read
  combinationally in MEM and rides MEM/WB to rd, back-to-back
  CSR ops see each other's writes because the older has left MEM
  before the younger enters it, and a consumer one behind
  forwards the read value from MEM. No stall is added anywhere.
  The operand and address ride new pipeline-register fields on
  the same path `is_mmat` took on Day 6; funct3 was already
  carried to MEM. `mret` is decoded by exact encoding
  (0x30200073) in the top level, since SYSTEM funct3 000 also
  covers ecall/ebreak.
- **The trap is precise at the EX boundary.** When `irq` is high
  and MIE is set, EX/ID/IF are killed and MEM/WB complete, so
  mepc is the oldest killed PC and the handler returns to
  exactly the first instruction that did not execute. That needs
  valid bits on IF/ID and ID/EX — a bubble's PC field is 0, and
  without valid the top cannot tell a bubble from a real
  instruction at address 0. A killed branch/JAL/CSR op has no
  side effect (none has reached MEM) and re-executes whole
  after `mret`; trap outranks their redirects in the same cycle.
  Two deferrals, both lossless because the controller's `irq` is
  a level: while a CSR instruction is in MEM (its write to
  mtvec/mstatus/mepc must land before the trap observes it) and
  while wide-stalled (a held load/mmat in MEM must not be
  flushed). `mret` resolves in EX like a branch, is gated off by
  a same-cycle trap and by wide_stall (else the mstatus
  transform would repeat while held), and observes a same-cycle
  MEM CSR write to mepc/mstatus through forwarding in csr.v —
  `csrw mepc` immediately before `mret` needs no software nop.
- **The drain contract is unchanged inside the handler.** Claim
  at the controller, clear at the device, claim the re-latched
  level line, then `mret` with MIE restored from MPIE. Day 20
  changes who calls the driver, not how it drains; a handler
  that returns with the source still high is simply trapped
  again at the return instruction, which is correct.
- **Verification: 21/21 on the new CPU testbench**
  (`tb/trap_cpu_tb.v` running `tb/prog_trap.asm`, program
  reached end in a measured 88 cycles): mtvec programmed and
  read back (0x84), timer match raising `irq` behind MIE = 0
  with the poll loop proving no trap was taken, csrrs setting
  MIE, handler marker 99 over main's 7, CLAIM = 1, timer STATUS
  = 1 in the handler, re-latch CLAIM = 1, PENDING drained,
  mcause = 0x8000000B, mepc measured at 0x54 (the wait-loop
  head — the trap deferred while csrrs was in MEM, then killed
  the loop's first instruction, which re-executed after mret),
  mstatus = 0x88 after mret, csrrc clearing MIE to 0x80, unknown
  CSR reading 0, the SoC `irq` pin rose and fell, and D-cache
  counters 0 hits / 0 misses. All older suites still pass:
  pipeline regs 23/23, I-cache 139/139, D-cache 201/201, matmul
  standalone 245/245, full CPU 1232/1232, mmat CPU 17/17, UART
  TX standalone 69/69, UART CPU 13/13, SPI standalone 32/32, SPI
  CPU 21/21, timer standalone 33/33, timer CPU 14/14, GPIO
  standalone 48/48, GPIO CPU 16/16, irq standalone 50/50, irq
  CPU 18/18, irq sources 18/18, GPIO irq 17/17, demo 68/68.
  Next candidates: a second privilege mode is out of scope;
  nearer wins are exception traps (illegal instruction, ecall)
  on the same path, or claiming sources 4-7 as peripherals grow.

## Day 19 — GPIO rising-edge interrupt source (1 Jan 2027)

- **Source 3 is claimed for GPIO pin edges, the next peripheral
  in build order.** The GPIO grows IRQ_EN (0x18, per-pin enable)
  and IRQ_STATUS (0x1C, latched rising edges, write-1-to-clear),
  and its `irq` output is `|(IRQ_STATUS & IRQ_EN)`, wired to
  source 3 of the Day 16 controller below timer/UART/SPI;
  sources 4-7 stay tied low. The output is an internal wire in
  the top level, so no older CPU testbench changes.
- **The edge is detected on the synchronised level, never the
  raw pin.** Rising is `sync2 & ~sync2_prev`, so the first
  synchroniser flop — the one that can go metastable — cannot
  fire the interrupt, and DATA_IN and the edge detector always
  agree about the pin level. The cost is one extra cycle: a pin
  raised at a negedge reaches DATA_IN after 2 edges and raises
  `irq` after a measured 3 (sync1, sync2, edge latch). Falling
  edges never latch, and there is no debounce: a bouncing switch
  latches its first rising edge and can latch again if cleared
  mid-bounce, which the module header states plainly.
- **IRQ_EN gates only the line; IRQ_STATUS always latches.**
  Software can poll IRQ_STATUS for edges with interrupts masked,
  the same poll-first order as every other peripheral here. The
  consequence is stated, not hidden: enabling a pin whose edge
  already latched raises `irq` immediately, so a driver that
  does not want stale edges clears IRQ_STATUS before enabling —
  both behaviours are checked in the standalone testbench. A
  same-cycle edge wins over a write-1-to-clear, as with the
  Day 18 completion flags, so an edge is never lost to a racing
  clear. The drain contract is the Day 17/18 one: claim at the
  controller, clear the edge at the GPIO, claim the re-latched
  controller bit, then it drains — even with the pin still high,
  because what is held is the latched edge, not the level.
- **Verification: GPIO standalone 48/48** (34 before, 14 new
  edge checks: IRQ_EN/IRQ_STATUS readback, edge-to-irq latency
  measured at exactly 3 cycles, enabled and masked pins latching
  together, falling edges leaving the latch held, write-0
  clearing nothing, write-1-to-clear draining the line while a
  masked edge stays latched, enabling a latched edge raising
  `irq` at once, and a fully masked edge latching for polling)
  **and 17/17 on the new CPU testbench**
  (`tb/gpio_irq_cpu_tb.v` running `tb/prog_gpio_irq.asm`,
  program reached end in a measured 53 cycles): the testbench
  raises pin 4 only after the program's IRQ_EN write lands and
  holds it high, STATUS = 0x108 with the edge pending, first
  CLAIM = 4, GPIO IRQ_STATUS = 16, edge cleared at the device,
  second CLAIM = 4 for the re-latched line, PENDING/STATUS
  drained to 0, CLAIM on empty = 0, IRQ_STATUS = 0 with DATA_IN
  still 16, the SoC `irq` pin rose and fell, and D-cache
  counters 0 hits / 0 misses proving every peripheral load
  bypassed the cache. All older suites still pass: pipeline
  regs 23/23, I-cache 139/139, D-cache 201/201, matmul
  standalone 245/245, full CPU 1232/1232, mmat CPU 17/17, UART
  TX standalone 69/69, UART CPU 13/13, SPI standalone 32/32, SPI
  CPU 21/21, timer standalone 33/33, timer CPU 14/14, GPIO CPU
  16/16, irq standalone 50/50, irq CPU 18/18, irq sources
  18/18, demo 68/68. Next candidate: trap entry for `irq` (the
  CPU still does not take it) — sources 0-3 are now all claimed
  by real peripherals.

## Day 18 — UART and SPI interrupt sources (31 Dec 2026)

- **Sources 1 and 2 are claimed, in the order the peripherals
  were built.** UART `tx_done` feeds source 1 and SPI `done`
  feeds source 2 of the Day 16 controller, below the timer on
  source 0, so with several sources pending the claim order is
  timer, then UART, then SPI. Each peripheral grows an `irq`
  output that is simply its done flag as a level line, exactly
  like `timer_irq` is the timer's match flag behind its mask;
  sources 3-7 stay tied low. The new outputs are internal wires
  in the top level, so no older testbench changes.
- **Write-1-to-clear had to land in the same part, or the
  sources could never drain.** Before Day 18, `tx_done`/`done`
  cleared only when the next byte started (or on reset). Wired
  into a level-sensitive controller as-is, the first completed
  byte would re-latch into PENDING after every claim forever —
  the Day 17 re-latch behaviour with no way out. So STATUS bit 1
  in both peripherals is now write-1-to-clear, the same contract
  as the timer's STATUS bit 0: writing 1 clears the flag,
  writing 0 leaves it set, and old drivers that never write
  STATUS are unaffected (the register was read-only, so no
  existing program could depend on the write being ignored in a
  way that changes its result — and the full regression proves
  none did). The clear is independent of the transmit/transfer
  state machine, so a clear mid-frame cannot disturb bit timing,
  and the completion set is the later assignment in the always
  block, so a finish on the same edge as a clear wins and the
  event is never lost.
- **Verification: 18/18 on the new testbench**
  (`tb/irq_src_cpu_tb.v` running `tb/prog_irq_src.asm`, program
  reached end in a measured 157 cycles): PENDING reset state,
  ENABLE readback = 6, a UART byte and an SPI transfer started
  back to back (SPI finishes first, 80 cycles against the UART
  frame's 100) both pending at once with STATUS = 0x106, first
  CLAIM = 2 proving source 1 outranks source 2 end-to-end
  through the CPU, the UART flag cleared write-1-to-clear at
  the device, second CLAIM = 2 for the re-latched level line,
  then CLAIM = 3 and 3 again for the SPI the same way,
  PENDING/STATUS drained to 0, CLAIM on empty = 0, both
  peripheral STATUS registers read back 0, the SoC `irq` pin
  rose and fell, and D-cache counters 0 hits / 0 misses (the
  program makes no RAM load) proving every peripheral load
  bypassed the cache. All older suites still pass: pipeline
  regs 23/23, I-cache 139/139, D-cache 201/201, matmul
  standalone 245/245, full CPU 1232/1232, mmat CPU 17/17, UART
  TX standalone 69/69, UART CPU 13/13, SPI standalone 32/32, SPI
  CPU 21/21, timer standalone 33/33, timer CPU 14/14, GPIO
  standalone 34/34, GPIO CPU 16/16, irq standalone 50/50, irq
  CPU 18/18, demo 68/68. Next candidate: trap entry for `irq`
  (the CPU still does not take it), or a GPIO edge source on
  source 3.

## Day 17 — interrupt controller wired into MEM (30 Dec 2026)

- **The Day 16 controller is wired in exactly like every peripheral
  before it.** An `is_irq` decode on addr[31:28] = 4'h9 joins
  `is_periph`, so loads/stores to 0x90000000 bypass data_mem and
  the D-cache (a cached PENDING or STATUS would never see the
  interrupt), the read mux gains one arm, and `irq_ctrl` is
  instantiated in MEM with `timer_irq` on source 0 — the highest
  priority — and the single `irq` pin leaving the SoC. Sources
  1-7 are tied low until a later peripheral claims one, so PENDING
  bits [7:1] can never set in this build. The new top-level port
  is an output only, so every older testbench compiles untouched.
- **The CPU still does not take the interrupt.** There is no trap
  entry, no CSR state, no mepc/mcause — that is a deliberate scope
  cut, stated in the RTL header. Software claims through the
  controller (CLAIM returns id+1 and clears the bit on the edge
  ending the load's MEM cycle) and the `irq` pin is observed, not
  taken. Wiring the pin to a trap path is the natural next step,
  but it changes the pipeline, so it gets its own day.
- **Verification: 18/18 on the new testbench** (`tb/irq_cpu_tb.v`
  running `tb/prog_irq.asm`, program reached end in a measured 69
  cycles): PENDING/ENABLE/CTRL reset state, ENABLE readback, the
  timer match landing in PENDING behind the closed global gate
  (STATUS = 0x001, active bit set, irq bit 0), opening CTRL and
  reading STATUS = 0x101 on the very next load (irq rises with no
  extra cycle once the bit is latched), first CLAIM = 1, second
  CLAIM = 1 again because the level line re-latched while the
  timer flag was still set — the documented claim,
  clear-at-the-device contract, now proven end-to-end through the
  CPU — then PENDING/STATUS drained to 0, CLAIM on empty = 0,
  plain RAM load = 42, `timer_irq` and SoC `irq` pins rose and
  fell, and D-cache counters 1 hit / 1 miss (the RAM load only)
  proving every controller load bypassed the cache. All older
  suites still pass: pipeline regs 23/23, I-cache 139/139,
  D-cache 201/201, matmul standalone 245/245, full CPU 1232/1232,
  mmat CPU 17/17, UART TX standalone 69/69, UART CPU 13/13, SPI
  standalone 32/32, SPI CPU 21/21, timer standalone 33/33, timer
  CPU 14/14, GPIO standalone 34/34, GPIO CPU 16/16, irq standalone
  50/50, demo 68/68. Next candidates: trap entry for `irq`, or a
  second interrupt source (UART/SPI/GPIO) on sources 1-3.

## Day 16 — interrupt controller standalone (29 Dec 2026)

- **The interrupt controller is the next part, in the same order
  every peripheral before it was built.** Day 16 proves
  `rtl/irq_ctrl.v` standalone and reserves 0x90000000 (the next
  free addr[31:28] nibble after accelerator 0x8, UART 0x4, SPI
  0x5, timer 0x6, GPIO 0x7) for the wiring step, which is next:
  an `is_irq` decode in MEM, `timer_irq` on source 0, and the
  single `irq` pin leaving the SoC. The CPU and every older
  testbench are untouched, so this is one tested part. Until now
  every driver polls — STATUS in the timer, DATA_IN in the GPIO —
  because `timer_irq` had nowhere to go; this is the block it was
  waiting for. What the CPU does with `irq` (trap entry, CSR
  state) is deliberately not decided here: the controller only
  has to present one honest line and a claim path.
- **Eight level sources, latched pending, claim clears.** PENDING
  0x00 / ENABLE 0x04 / CLAIM 0x08 / CTRL 0x0C / STATUS 0x10. A
  pending bit sets on any edge where its `irq_in` line is high,
  enabled or not, so masking never loses an interrupt — the same
  promise the timer's latched match flag makes. CLAIM is the only
  clear path: reading it returns id+1 of the highest-priority
  pending-and-enabled source (lowest index wins, so the timer on
  source 0 outranks everything later) and clears that bit on the
  edge ending the read. id+1 makes 0 mean "nothing to claim"
  without a separate valid bit. A pending-but-disabled source is
  never claimed and never cleared by CLAIM.
- **Two gates, both closed at reset.** Per-source ENABLE plus a
  CTRL global_enable, and `irq` is combinational from the latched
  state: global & |(PENDING & ENABLE). Reset clears all three
  registers, so no irq can leave the controller until software
  has set ENABLE and then opened the gate; unmasking an
  already-pending source raises irq immediately, with no extra
  cycle. STATUS snapshots the active set (PENDING & ENABLE) with
  the irq bit, so a driver can see why the line is up in one load.
- **Level semantics are stated, not hidden.** The claim clear
  wins over the pending latch on the claim edge even if the line
  is still high, and a line software has not cleared at the
  device — `timer_irq` stays high until the timer's STATUS is
  cleared — re-latches into PENDING on the very next edge and
  will be claimed again. The controller cannot tell "still
  asserted" from "asserted again" and does not pretend to; the
  driver contract is claim, clear at the device, then re-enable.
  Holding `mem_read` on CLAIM claims one source per cycle; the
  contract is a single LW.
- **Verification: 50/50 on the new testbench**
  (`tb/irq_ctrl_tb.v`): reset state, pending latching while
  disabled, each gate holding irq low on its own, STATUS active
  set with and without the irq bit, CLAIM id+1 clearing exactly
  one bit, ENABLE/CTRL readback width, latch latency measured at
  exactly 1 cycle (irq low before the latch edge, high on it),
  priority with sources 2 and 5 pending together, CLAIM on empty,
  disabled source skipped and kept, unmask raising irq at once,
  held-high source re-latching the cycle after its claim,
  read-only and unmapped offsets, `mem_read` gating, reset
  mid-run and working again. All older suites still pass:
  pipeline regs 23/23, I-cache 139/139, D-cache 201/201, matmul
  standalone 245/245, full CPU 1232/1232, mmat CPU 17/17, UART TX
  standalone 69/69, UART CPU 13/13, SPI standalone 32/32, SPI CPU
  21/21, timer standalone 33/33, timer CPU 14/14, GPIO standalone
  34/34, GPIO CPU 16/16, demo 68/68. Next: wire the controller
  into MEM at 0x90000000 with `timer_irq` on source 0.

## Day 15 — GPIO wired into MEM (28 Dec 2026)

- **The Day 14 GPIO now sits in MEM at 0x70000000**, gated by a new
  `is_gpio` decode (addr[31:28] = 4'h7) folded into the existing
  `is_periph` signal, exactly the Day 8/11/13 pattern:
  DATA_OUT/DATA_IN/DIR/SET/CLEAR/TOGGLE bypass the D-cache and
  data_mem, because a cached DATA_IN would never see a pin change.
  No pipeline stall — a pin write lands in one MEM cycle like every
  other peripheral store, and the atomic registers keep their
  one-store promise from the CPU side too.
- **The pins leave the SoC as `gpio_in` / `gpio_out` / `gpio_oe`.**
  `gpio_in` is the first wide input port on the top level, so every
  older testbench now ties it to 0 explicitly instead of leaving a
  floating input feeding the synchroniser — the one place the
  named-port "leave it unconnected" trick from `timer_irq` does not
  carry over, because that was an output.
- **Verification: 16/16 on the new testbench** (`tb/gpio_cpu_tb.v`,
  program `tb/prog_gpio.asm`, reached end in a measured 54 cycles):
  DATA_OUT/DIR after reset, DATA_IN = 0xA5 from the pads, staged
  latch 0x3C with `gpio_out` checked masked to 0 while DIR = 0,
  DIR = 0x0F reveal, latch walked 0x3C -> 0xBC -> 0xB8 -> 0x99 by
  SET/CLEAR/TOGGLE, SET write-only, unmapped offset read/write
  ignored, DATA_IN write ignored, plain RAM load, final pins
  `gpio_oe` = 0x0F / `gpio_out` = 0x09, and D-cache counters
  1 hit / 1 miss (the RAM load only) proving every GPIO load
  bypassed the cache. All older suites still pass: pipeline regs
  23/23, I-cache 139/139, D-cache 201/201, matmul standalone
  245/245, full CPU 1232/1232, mmat CPU 17/17, UART TX standalone
  69/69, UART CPU 13/13, SPI standalone 32/32, SPI CPU 21/21, timer
  standalone 33/33, timer CPU 14/14, GPIO standalone 34/34, demo
  68/68. Next candidate: an interrupt controller to take
  `timer_irq`.

## Day 14 — 32-bit GPIO standalone (27 Dec 2026)

- **GPIO is the next peripheral, in the same order UART, SPI and
  the timer were built.** Day 14 proves `rtl/gpio.v` standalone and
  reserves 0x70000000 (the next free addr[31:28] nibble after
  accelerator 0x8, UART 0x4, SPI 0x5, timer 0x6) for the wiring
  step, which is next: an `is_gpio` decode in MEM and the pins
  leaving the SoC. The CPU and every older testbench are untouched,
  so this is one tested part. Until now the SoC could talk serial
  and time things but could not simply drive or read a pin — the
  LED/button/relay case every other peripheral assumes.
- **Atomic SET/CLEAR/TOGGLE, not just DATA_OUT.** DATA_OUT 0x00 /
  DATA_IN 0x04 / DIR 0x08 is the minimum GPIO; SET 0x0C, CLEAR
  0x10 and TOGGLE 0x14 (write 1s to act on those bits, 0s leave
  them alone, read as 0) let one pin change in a single store
  instead of load-modify-store — three instructions and a window
  where another writer's pin change would be overwritten by the
  stale value. That window matters once an interrupt controller
  takes `timer_irq`, so the registers arrive before it does.
- **The latch and the pins are different things, on purpose.**
  `gpio_out` is the latch masked by DIR and `gpio_oe` is DIR, so
  an input pin shows 0 on `gpio_out`, never a stale latch bit, and
  no internal tristate is used. A value can be staged in DATA_OUT
  while pins are inputs and revealed by one DIR write; switching
  back to input hides the bit but keeps the latch. DATA_IN reads
  every pin including outputs, so it shows what is on the pins,
  not what was intended.
- **Inputs are synchronised, latency measured.** `gpio_in` passes
  through two flops before DATA_IN reads it, so a pin change
  reaches DATA_IN exactly 2 clock edges later — measured in the
  testbench, including that it is not 1. Two flops is the standard
  minimum against metastability; it delays, it does not debounce.
  No pin-change interrupt in v1: drivers poll DATA_IN, the same
  poll-first order as the timer's STATUS.
- **Verification: 34/34 on the new testbench** (`tb/gpio_tb.v`):
  reset state, staged latch masked while DIR=0, DIR revealing
  exactly the output bits, SET/CLEAR/TOGGLE touching only bits
  written as 1 (writing 0 changes nothing, all three read as 0),
  input/output switching keeping the latch, synchroniser latency
  measured at 2 cycles, DATA_IN reading output pins and ignoring
  writes, full-width alternating patterns, unmapped offsets,
  `mem_read` gating, reset mid-run and working again. All older
  suites still pass: pipeline regs 23/23, I-cache 139/139, D-cache
  201/201, matmul standalone 245/245, full CPU 1232/1232, mmat CPU
  17/17, UART TX standalone 69/69, UART CPU 13/13, SPI standalone
  32/32, SPI CPU 21/21, timer standalone 33/33, timer CPU 14/14,
  demo 68/68. Next: wire the GPIO into MEM at 0x70000000.

## Day 13 — timer wired into MEM (26 Dec 2026)

- **The Day 12 timer now sits in MEM at 0x60000000**, gated by a new
  `is_timer` decode (addr[31:28] = 4'h6) folded into the existing
  `is_periph` signal, exactly the Day 8/11 pattern: COUNT/CTRL/
  COMPARE/STATUS bypass the D-cache and data_mem, because a cached
  STATUS would go stale and the poll loop would never see the match
  latch. No pipeline stall — the timer counts in the background
  while the CPU runs, which is the point of it; the driver polls.
- **The irq pin leaves the SoC as `timer_irq`, observed not taken.**
  There is still no interrupt controller, so nothing in the CPU
  reacts to it yet. Exporting it now means the pin, the mask bit and
  the latched match are all proven end to end before a controller
  exists to consume them; older testbenches are untouched because
  the new port is simply left unconnected there (named ports).
- **Verification: 14/14 on the new testbench** (`tb/timer_cpu_tb.v`,
  program `tb/prog_timer.asm`, reached end in a measured 61 cycles):
  STATUS/COUNT before, COMPARE readback, one-shot match by polling,
  COUNT held at COMPARE = 10, enable self-cleared with irq_enable
  kept (CTRL = 4), write-1-to-clear, unmapped offset read/write
  ignored, plain RAM load, `timer_irq` asserted on the match and low
  after the clear, and D-cache counters 1 hit / 1 miss (the RAM load
  only) proving every timer poll bypassed the cache. All older
  suites still pass: pipeline regs 23/23, I-cache 139/139, D-cache
  201/201, matmul standalone 245/245, full CPU 1232/1232, mmat CPU
  17/17, UART TX standalone 69/69, UART CPU 13/13, SPI standalone
  32/32, SPI CPU 21/21, timer standalone 33/33, demo 68/68. Next
  candidates: an interrupt controller to take `timer_irq`, or a
  GPIO window at the next free nibble.

## Day 12 — 32-bit timer standalone (25 Dec 2026)

- **A timer is the next peripheral, in the same order UART and SPI
  were built.** Day 12 proves `rtl/timer.v` standalone and reserves
  0x60000000 (the next free addr[31:28] nibble after accelerator
  0x8, UART 0x4, SPI 0x5) for the wiring step, which is next: an
  `is_timer` decode in MEM and the irq pin leaving the SoC. The CPU
  and every older testbench are untouched, so this is one tested
  part. A timer is what the SoC needs to time anything — UART/SPI
  transfers, accelerator runs, delays without burning a known
  number of NOPs — and its compare-match flag is the first
  interrupt-shaped signal in the design.
- **Poll first, irq pin ready.** There is no interrupt controller
  yet, so v1 drivers poll STATUS bit 0; the maskable `irq` output
  (`match & irq_enable`, combinational from the latched flag) exists
  so the pin is ready when a controller arrives. Masking never
  loses a match: STATUS still latches it, and unmasking later
  raises irq immediately — checked in the testbench.
- **Register discipline matches the other peripherals.** COUNT
  0x00 (read running count, write sets it), CTRL 0x04 (enable /
  auto_reload / irq_enable, readback included), COMPARE 0x08,
  STATUS 0x0C (match write-1-to-clear, enable mirror), unmapped
  offsets read 0 and ignore writes, `read_data` gated by `mem_read`.
  COMPARE = 0 disables matching so enabling at COUNT = 0 cannot
  match instantly; free-run wraps modulo 2^32.
- **Timing is stated, not implied.** The match is evaluated on the
  value COUNT already holds, so COUNT = 0 with COMPARE = N fires
  N+1 edges after the enable write (N increments, then the match
  cycle) — measured 11 cycles at COMPARE = 10. One-shot mode holds
  COUNT at COMPARE and self-clears enable; auto_reload resets COUNT
  to 0 on the match edge, a match every N+1 cycles (COUNT sequence
  0..4 at COMPARE = 4, sampled by back-to-back reads one cycle
  apart). A write to any mapped register freezes the timer for that
  one cycle — the write wins — so COUNT writes and disabling are
  exact even while running.
- **Verification: 33/33 on the new testbench** (`tb/timer_tb.v`):
  reset state, disabled freeze, one-shot measured timing, held
  COUNT and self-cleared enable, write-0 vs write-1-to-clear, irq
  masking and unmask-raises, auto-reload sequence, COMPARE = 0
  free-run, exact COUNT write while enabled, 32-bit wraparound,
  unmapped offsets, `mem_read` gating, reset mid-run and working
  again. All older suites still pass: pipeline regs 23/23, I-cache
  139/139, D-cache 201/201, matmul standalone 245/245, full CPU
  1232/1232, mmat CPU 17/17, UART TX standalone 69/69, UART CPU
  13/13, SPI standalone 32/32, SPI CPU 21/21, demo 68/68. Next:
  wire the timer into MEM at 0x60000000.

## Day 11 — SPI master wired into MEM (19 Dec 2026)

- **The stub is gone.** The Day 10 master now sits in MEM at
  0x50000000, gated by the existing `is_spi` decode, exactly the way
  Day 8 wired the UART: driver polls STATUS bit 0 with LW, writes the
  byte to TXRX with SW, reads the received byte back from TXRX. No
  pipeline stall — a write while busy is ignored by the module, so
  SPI is fire-and-poll like the UART, not launch-and-wait like
  `mmat`. The pins leave the SoC as `spi_sclk` / `spi_mosi` /
  `spi_miso` / `spi_cs_n` / `spi_busy`; older testbenches that never
  touch SPI leave them unconnected, and the UART test ties miso low.
- **The UART program's SPI probe changed meaning, not expectation.**
  Its store to 0x50000000 used to be ignored by the stub; now it
  starts a real transfer. TXRX still reads 0 before and during that
  first transfer (the received byte only lands on completion), so
  x22/x23 expectations are unchanged and only the comments moved.
- **Verification: 21/21 on the new testbench** (`tb/spi_cpu_tb.v`,
  program `tb/prog_spi.asm`, reached end in 212 cycles): two
  full-duplex exchanges driven by the CPU (0xA5 out / 0x3C in, then
  0x5A / 0x96) against the behavioural mode-0 slave, exactly 8 rising
  sclk edges per transfer with cs_n low throughout, measured 80
  cycles with cs_n low per transfer, STATUS/TXRX before and after,
  unmapped offset read/write, plain RAM load, and D-cache counters
  1 hit / 1 miss proving every STATUS/TXRX poll bypassed the cache.
  All older suites still pass: pipeline regs 23/23, I-cache 139/139,
  D-cache 201/201, matmul standalone 245/245, full CPU 1232/1232,
  mmat CPU 17/17, UART TX standalone 69/69, UART CPU 13/13, SPI
  standalone 32/32, demo 68/68. Phase 5 (peripherals) is complete
  with no stub left.

## Day 10 — SPI master standalone, mode 0 (18 Dec 2026)

- **SPI stops being only a stub window, in the same order UART did.**
  Day 7 proved the UART transmitter standalone and Day 8 wired it
  into MEM; Day 10 proves the SPI master standalone (`rtl/spi_master.v`)
  and leaves the 0x50000000 MEM window as the Day 8 stub until the
  wiring step. The CPU, its decode and every older testbench are
  untouched, so this is one tested part, not a datapath change.
- **Mode 0 only, stated plainly.** CPOL=0, CPHA=0: sclk idles low,
  cs_n idles high, mosi presents the MSB on the start edge, miso is
  sampled on rising sclk and mosi advances on falling sclk, MSB
  first, one byte per cs_n assertion. No CPOL/CPHA configuration and
  no multi-byte framing in v1 — a configurable master would be
  surface area nothing in this SoC can exercise yet.
- **Same register discipline as the UART.** TXRX at 0x00 (write starts
  a transfer, read returns the last received byte), STATUS at 0x04
  (busy/done), unmapped offsets read 0 and ignore writes, a write
  while busy is ignored with the running byte untouched, and the
  received byte only lands in TXRX when the transfer completes, so a
  mid-transfer read never sees a half-shifted value.
- **The testbench slave uses the opposite edges.** It changes miso on
  falling sclk and captures mosi on rising sclk, so a master sampling
  or shifting on the wrong edge fails instead of agreeing with
  itself. Measured: 80 cycles per byte with cs_n low (16 half-periods
  x 5 cycles, parameterised `HALF_CYCLES` — a simulation divider, no
  SPI clock rate claimed), exactly 8 rising edges per transfer.
- **Verification: 32/32 on the new testbench** (`tb/spi_master_tb.v`):
  reset/idle pin states, full-duplex exchanges 0xA5/0x3C, 0x00/0xFF
  and 0xFF/0x00, STATUS flags, write-while-busy, unmapped offsets,
  mem_read gating, reset mid-transfer and working again after it.
  All older suites still pass unchanged: pipeline regs 23/23, I-cache
  139/139, D-cache 201/201, matmul standalone 245/245, full CPU
  1232/1232, mmat CPU 17/17, UART TX standalone 69/69, UART CPU
  13/13, demo 68/68. Next: wire the master into MEM at 0x50000000 in
  place of the stub, with a CPU program driving it.

## Day 9 — end-to-end demo: matmul in, decimal out over UART (17 Dec 2026)

- **One program exercises the whole SoC.** `tb/prog_demo.asm` stages
  A and B into the accelerator window, launches the run with `mmat`,
  reads the four C rows back, and prints them in decimal over the
  UART, polling STATUS busy before every TX_DATA write. It prints a
  header plus the 4x4 result — 57 bytes. This is one matmul+ReLU
  layer end to end, not a multi-layer MLP, and the README says so.
- **The expected stream is computed, not copied.** The testbench
  recomputes C from A and B with its own signed matmul + ReLU +
  saturation, formats the expected bytes with division/modulo, and
  compares them against the bytes it decodes off the wire. The
  program converts decimal by repeated subtraction because the CPU
  has no M extension and therefore no divide; two different
  conversions agreeing on all 57 bytes is a real check, not a
  transcription. The matrices were chosen to exercise the semantics:
  six raw negatives ReLU to 0, one raw 135 saturates to 127, and the
  rest span one, two and three digits.
- **A real stack, in plain RAM.** `print_dec` calls `putc`, so it
  pushes `ra` at the top of the 1 KiB data memory instead of parking
  it in a spare register. That makes the D-cache counters a proof,
  not a decoration: 16 hits / 1 miss — the 16 stack pops at one
  address (first pop misses and hits on re-presentation, the other
  15 hit) — while every STATUS poll and accelerator read bypassed
  the cache, exactly as the Day 8 decode intends.
- **Completion is judged on the wire, not on PC.** The first version
  of the testbench waited for PC to reach the `end` label and
  checked 56 of 57 bytes with the last frame still in flight: `end`
  sits immediately before the `putc` subroutine, so fetch
  speculatively passes through the end address on the final
  `jal ra, putc` while the program still has a frame to send. The
  testbench now waits for every expected byte to be decoded and the
  transmitter to go idle, with a timeout so a hung program fails
  instead of hanging the test.
- **The demo found an assembler bug.** `tb/asm.py` parsed the shift
  amount as a signed 5-bit immediate, rejecting every shift by 16 or
  more; no earlier program shifted that far, so it never fired.
  Extracting byte lanes 2 and 3 of a C row (`srli` by 16 and 24)
  hit it immediately. The field is unsigned 0..31; the fix is one
  argument, and the previously assembled hex files are byte-identical
  after it.
- **Measured:** 57 bytes on the wire, idle 6,201 cycles after reset —
  5,700 of those are the 57 hundred-cycle frames (10 cycles/bit in
  simulation, parameterised; still no baud rate claimed). `mmat`
  status 0, C rows read back match the independently computed rows.
- **Verification: 68/68 on the new testbench** (`tb/demo_e2e_tb.v`):
  byte count, all 57 bytes individually, stop bit on every frame,
  mmat status, four C rows, D-cache counters 16/1, line idle high
  with busy=0 at the end. All older suites still pass unchanged:
  pipeline regs 23/23, I-cache 139/139, D-cache 201/201, matmul
  standalone 245/245, full CPU 1232/1232, mmat CPU 17/17, UART TX
  standalone 69/69, UART CPU 13/13. SPI remains the named scope cut —
  the stub window is untouched.

## Day 8 — UART wired into MEM, SPI stub, cleaned-up decode (12 Dec 2026)

- **One decode, three windows, one bypass rule.** MEM now decodes
  `addr[31:28]` once: `4'h8` matmul accelerator (0x80000000), `4'h4`
  UART (0x40000000), `4'h5` SPI stub (0x50000000). A single
  `is_periph` gates data_mem and the D-cache off for all three, and
  the read mux picks the device. The Day 6 `is_accel`-only gating is
  gone — a UART STATUS cached in the D-cache would go stale exactly
  like an accelerator C row, and the poll loop would never see busy
  drop. The test proves the bypass with counters, not prose: after a
  program full of STATUS polls, D-cache hits/misses are 1/1 — the
  single plain RAM load, nothing else ever reached the cache.
- **UART is fire-and-poll, not launch-and-wait.** Unlike `mmat`, a
  TX_DATA store does not stall the pipe: the module itself ignores a
  write while busy, so the driver polls STATUS bit 0 with LW before
  each SW. The serial line and busy flag leave the SoC top as
  `uart_tx_line` / `uart_busy`. Bit timing stays 10 cycles/bit in
  simulation, parameterised — still no baud rate claimed.
- **SPI is a stub, and says so.** The 0x50000000 window decodes and
  reads 0, writes are ignored, there is no module behind it. SPI was
  named the scope cut if GATE prep squeezed; reserving the window now
  means a real master later drops in without moving any other
  address. Nothing in the README or this log claims SPI works.
- **Verification: 13/13 on the new testbench** (`tb/uart_cpu_tb.v`,
  `tb/prog_uart.asm`): the testbench decodes the wire itself (8N1,
  mid-bit sampling) and gets exactly 'H' then 'i' with correct stop
  bits; STATUS reads back busy=0/tx_done=1, TX_DATA reads 0, the SPI
  stub reads 0 before and after a store, a plain RAM store/load
  still returns 42 through the new decode, D-cache counters are 1/1,
  and the line idles high with busy=0 at the end. Program reaches
  `end` in 250 cycles, most of them the two 100-cycle frames the
  poll loops wait out. All older suites still pass unchanged:
  pipeline regs 23/23, I-cache 139/139, D-cache 201/201, matmul
  standalone 245/245, full CPU 1232/1232, mmat CPU 17/17, UART TX
  standalone 69/69.
- **Phase 5 is done as scoped** (UART in, SPI stubbed). Next: Day 9,
  the end-to-end demo — tiny MLP inference on the accelerator with
  results printed over the UART.

## Day 7 — UART TX, standalone module (8 Dec 2026)

- **The transmitter is a standalone module first; the CPU wiring
  comes tomorrow.** `rtl/uart_tx.v` is wired to nothing yet — no CPU,
  cache, accelerator, assembler or existing testbench changes in
  this push, so the full-CPU test still runs 1232/1232 untouched.
  Day 8 wires it into MEM (with the SPI stub and the cleaned-up
  address decode); Day 9 is the end-to-end demo. SPI is the named
  scope cut if GATE prep squeezes.
- **Same bus style as the accelerator, on purpose.** `clk`,
  synchronous active-high `rst`, 32-bit `addr` (only `addr[7:0]`
  decoded), `write_data`, `mem_write`, `mem_read`, combinational
  `read_data`, plus `tx` and `busy`. The Day 8 wiring copies the
  Day 6 pattern with an `is_uart` decode, so the module's interface
  is the accelerator's interface with different registers.
- **Register map: TX_DATA 0x00 (write-only), STATUS 0x04
  (read-only).** STATUS bit 0 = `busy`, bit 1 = `tx_done`, latched
  since the last byte finished (cleared by starting a new byte, and
  by reset). TX_DATA reads 0; unmapped offsets read 0 and ignore
  writes. Only word accesses are decoded — the driver must use
  SW/LW, exactly as for the accelerator.
- **Frame: standard 8N1** — 1 start bit (0), 8 data bits LSB first,
  1 stop bit (1), line idle high. No parity, no flow control in v1.
- **Bit timing is 10 cycles per bit in simulation, parameterised
  (`BIT_CYCLES`), and is NOT a baud rate.** The SoC has no baud
  clock and no real UART clock in simulation, so no baud figure is
  claimed anywhere — not 115200, not any other number. A frame is
  10 bits x 10 cycles = 100 cycles; measured in the testbench as
  1,000 ns at a 10 ns clock.
- **Write-while-busy is ignored, copied from the accelerator's
  start-while-busy rule.** A write to TX_DATA while a byte is being
  sent leaves the running byte untouched — the driver polls STATUS
  bit 0 first, exactly as the `mmat` driver polls the accelerator.
  A write while idle latches the byte, clears `tx_done`, sets
  `busy`, and drives the start bit on that same clock edge.
- **Address-map decision, fixed now, wired on Day 8:** UART window
  base `0x40000000` (`addr[31:28] == 4'h4`); SPI stub base
  `0x50000000` (`4'h5`), reserved here, not built here. The UART
  window must be gated off from data_mem and the D-cache exactly
  like the accelerator window is, and the MEM read mux must pick
  UART data for UART-window loads — a D-cache must never cache
  UART STATUS, for the same staleness reason as the accelerator's
  C rows.
- **Verification: 69/69 on the new testbench**
  (`tb/uart_tx_tb.v`): 0x41 ('A'), 0x00 and 0xFF, every frame bit
  sampled at mid-bit (start 0, data LSB-first, stop 1); write-while-
  busy ignored with the running 0x55 frame uncorrupted; STATUS
  busy=1/done=0 mid-frame and busy=0/done=1 after; unmapped
  offsets and TX_DATA read 0; reset mid-byte returns the line idle
  and clears busy/done, and 0x5A transmits correctly afterwards.
  All older suites still pass unchanged: pipeline regs 23/23,
  I-cache 139/139, D-cache 201/201, matmul standalone 245/245,
  full CPU 1232/1232, mmat CPU 17/17.
- **Phase 5 has started.** Next: Day 8 wires UART into MEM.

## Day 6 — custom matmul instruction (7 Dec 2026)

- **The plan's phrase hid a real problem: two 4x4 int8 matrices are
  128 bits each, and one R-type instruction carries only two 32-bit
  source registers.** Any design pretending `mmat rd, rs1, rs2` passes
  two matrices through rs1/rs2 is wrong on its face. So `mmat` is a
  **launch-and-wait instruction, not a data-carrying one**: the driver
  stages A/B with ordinary SW to the accelerator window, `mmat`
  launches the run and stalls the pipeline until it is done, and the
  driver reads C back with ordinary LW. That is still a real,
  measurable benefit over the SW-only driver: one instruction replaces
  the start-write plus the poll loop, and the pipeline stall is
  exactly the accelerator's measured latency — no polling, no wasted
  cycles.
- **Encoding (R-type, custom-0): opcode 0x0B, funct3 000, funct7
  0000000. rs1/rs2 are reserved and must be x0 in v1** — the
  assembler rejects anything else, and the README and this log say so
  plainly instead of dressing it up. rd receives the launch status:
  0 = launched and completed, 1 = start ignored because the unit was
  busy. The status is what makes rd a real destination instead of a
  dummy. Any other funct3/funct7 under 0x0B is a NOP.
- **Address decode (minimal Phase 5): accelerator base 0x80000000.**
  In MEM, an access with `addr[31:28] == 4'h8` goes to the
  accelerator, NOT to the D-cache or data_mem. The bypass is not
  cosmetic: a D-cache line on the accelerator window would go stale
  the moment the accelerator writes C, and a store to the window must
  never land in data_mem either. Only `addr[7:0]` is decoded inside
  the module, exactly the Day 5 map.
- **Launch is a one-shot pulse, and the stall is the D-cache stall's
  shape.** When `mmat` is in MEM and the accelerator is idle, the
  launch is driven for exactly one cycle as a store of 1 to CTRL —
  gated on "not yet launched this visit", so a launch never
  re-fires on a stalled cycle and re-snapshots mid-run. While the
  unit runs, the pipe freezes the wide way (PC, IF/ID, ID/EX, EX/MEM
  hold, MEM/WB bubbles) and defers every redirect/flush one cycle,
  copying the D-cache miss discipline, not reinventing it.
- **A stale `done` must never skip a launch.** `done` stays 1 from a
  previous run after the unit goes idle, so the stall logic only
  consults `done` once the launch/busy decision for this visit is
  latched (`mmat_launched` / `mmat_busy_seen`). Without that, a fresh
  `mmat` arriving after a completed run would sail straight to WB
  having launched nothing.
- **A busy `mmat` reports 1 and launches nothing.** If the unit is
  busy when the `mmat` arrives (started by an earlier SW to CTRL),
  it stalls until done and advances with status 1; the running
  result is untouched, because the accelerator itself ignores a
  start written while busy. `ops` proves it: 3 completed runs in the
  test program (two `mmat` launches + one SW start), not 4.
- **The status is forwarded correctly from MEM, not just from WB.**
  The first version of the forwarding mux handed a consumer the ALU
  result for an `mmat` in MEM — always 0 — which would have lied
  about a busy launch to the very next instruction. `mem_wb_data`
  now selects the latched status bit for an `mmat` in MEM, and the
  WB mux selects the status bit carried through MEM/WB (its own
  1-bit field, not a hidden `result_src` code). The test proves it
  with `addi x6, x5, 0` immediately after an `mmat`.
- **The single-cycle CPU shares the decoder, so it is not a NOP
  there — and that is fine.** The control unit is one module used by
  both CPUs; the single-cycle CPU leaves `is_mmat` unconnected, so
  an `mmat` there only writes the ALU result (0, since rs1/rs2 are
  x0) to rd and never launches anything. That is why `prog_matmul`
  runs on the pipelined CPU only, with no differential check — the
  four old programs still run differentially and must still pass.
- **Measured MEM occupancy: 16 cycles (6 + 6 + 4), not the 17 the
  Day 6 spec guessed.** A clean launch spends 6 cycles in MEM: 1
  launch cycle + 4 compute cycles + 1 cycle presenting done. The
  busy launch spends 4, not 5: this program's `mmat` fetch missed
  the I-cache, so it reached MEM one cycle later than the SW-started
  run — the run was already one cycle in when it arrived. The
  number is program-specific and is asserted as measured, with the
  reason written here, not as a universal constant.
- **Verification: 17/17 on the new testbench** (`tb/matmul_cpu_tb.v`,
  `tb/prog_matmul.asm`): status 0 on both clean launches, status 1
  on the busy launch, status forwarded 1-apart, C rows matching the
  Python golden model for both cases (identity x mixed, all -128 x
  all -128 saturating to 127), C rows uncorrupted by the busy
  attempt, `ops` = 3, MEM occupancy 16. All older suites still pass
  unchanged: pipeline regs 23/23 (two new checks: `is_mmat` and
  status ride through and flush clear), I-cache 139/139, D-cache
  201/201, matmul standalone 245/245, full CPU 1232/1232 with
  differential 288/288 on all four programs.
- **Phase 4 is done.** The fuller alternative — a memory-sequencer
  `mmat` taking A/B/C base addresses in rs1/rs2/rd and doing 8 loads
  + 4 stores around the accelerator — is named in the Day 6 spec as
  the v2 instruction and deferred, not bolted on: it needs a
  multi-cycle MEM sequencer and its own differential story. Next:
  Phase 5 peripherals (UART/SPI — SPI is the named scope cut if GATE
  prep squeezes).

## Day 5 — 4x4 int8 matrix-multiply accelerator, memory-mapped (6 Dec 2026)

- **The accelerator is a standalone module first; the custom instruction
  comes tomorrow.** `rtl/matmul_accel.v` is wired to nothing yet — no
  CPU changes in this push, so the full-CPU test still runs 1232/1232
  untouched. The custom matmul instruction (custom-0 opcode 0x0B)
  lands with the decoder + assembler support as its own piece; bolting
  it onto the same day would have hidden which half a failure came from.
- **Register map, word accesses only.** CTRL/STATUS at 0x00 (write
  bit 0 to start; read bit 0 = busy, bit 1 = done), A rows at
  0x10–0x1C, B rows at 0x20–0x2C, C rows at 0x30–0x3C, one row per word,
  byte j of the row in bits [8j+7:8j]. C is read-only (writes ignored);
  unmapped offsets read 0. The driver must use SW/LW — byte/halfword
  accesses are not decoded, and pretending otherwise would be a trap
  for the Phase 6 driver. Only `addr[7:0]` is decoded: the SoC address
  decoder (Phase 5) selects this module and passes the offset.
- **16 parallel MACs, one k per cycle; start-to-done is 4 cycles,
  measured.** Each cycle adds A[i][k] * B[k][j] for all 16 outputs at
  once; after the k = 3 cycle the accumulators hold the exact sums and
  the C rows are written. The 4-cycle latency is a modelled pipeline
  depth, not a memory timing — the matrices are registers, so there is
  no memory latency to measure. A single-cycle combinational compute
  would have been simpler, but then busy/done — the handshake the CPU
  driver will poll — would be meaningless, and a real MAC array takes
  cycles. Four is the smallest honest depth for a 4-deep dot product.
- **ReLU + saturation live in the unit, not in the CPU driver.** The
  plan's frozen scope said "plus ReLU in the CPU-side driver program",
  but this push puts it in the accelerator: C[i][j] =
  min(max(sum, 0), 127), so the CPU reads finished activations
  straight out of the C rows and the Phase 6 MLP driver is just
  load–launch–poll–read. The cost is one small function in the
  accelerator; the alternative would have made every driver program
  re-implement clamping and risked one of them forgetting it.
- **Matrices are snapshotted at launch.** A/B writes landing mid-run
  go to the staged registers only; the running computation reads the
  snapshot taken on the start edge. Without the snapshot, a write
  landing in cycle k = 2 would mix old and new matrices in one result
  with no way to tell from the outside. The snapshot also means the
  CPU may stage the next pair while one runs — hand double-buffering,
  for free.
- **Matrices are flat 128-bit vectors, not byte arrays.** Byte n of a
  matrix is bits [8n+7:8n] of one 128-bit register, so every byte is
  reached with a plain variable part-select. A `reg signed [7:0]`
  array would have leaned on signed-memory and memory part-select
  behaviour that simulators disagree on; the flat vector has no such
  corner. Accumulators are a plain 32-bit array holding two's
  complement values — exact, since int8 x int8 fits in 16 bits and
  four of them in 18, so the 32-bit sum can never overflow.
- **One counter: `ops`, completed matmuls.** A hit/miss counter has no
  meaning for a unit that always computes, and the latency is a fixed
  4 cycles, not a distribution worth counting. `ops` is what the
  driver and the Phase 6 demo actually need (how many matmuls ran).
- **Verification: 32 cases against a Python golden model (245/245).**
  `tb/gen_matmul_vectors.py` (stdlib only, fixed seed) writes 8
  directed cases — identity (ReLU on B's negatives), zero matrix,
  (-128)x(-128) saturating to 127, 127x(-128) going to ReLU 0,
  127x127 saturating, 1x1 and (-1)x(-1) giving 4, 100x2 saturating —
  plus 24 random full-range cases, each checked row-by-row in
  `tb/matmul_accel_tb.v` against the independently written Python
  model. The testbench also proves: a start written while busy is
  ignored (ops rises by exactly 1), staged writes during a run do
  not corrupt it, C rows are read-only, done clears on the next
  start, unmapped offsets read 0, and reset clears the flags, the
  counter and all three matrices. Measured: every case takes 4
  cycles from start to done.
- **Phase 4 is half done.** The accelerator module is in and measured.
  Next: the custom matmul instruction (custom-0 opcode 0x0B) wiring
  it to the CPU — done on Day 6 (see above), closing Phase 4 — then
  Phase 5 peripherals (UART/SPI — SPI is the named scope cut if GATE
  prep squeezes).

## Day 4 — direct-mapped data cache (5 Dec 2026)

- **64 lines x 1 word = 256 bytes, same as the I-cache.** The whole
  data memory is only 1 KiB, so a 256-byte cache still covers a quarter
  of it and the tag logic stays trivial (index `addr[7:2]`, tag
  `addr[9:8]`). The D-cache comes second because loads and stores are
  rarer than fetches in the test programs — so this is the second place
  a hit rate shows up. Measured on the whole CPU run (loads only):
  arith 9 hits / 5 misses (14 presentations), hazard 2/1, branch and
  lui 0/0 (they do no loads). The standalone cache test shows a loop's
  second pass at 8/8 hits (100%) and 59% overall (26/44).
- **Write-through, no-write-allocate — chosen so data_mem stays
  authoritative.** Every store writes through to `data_mem` the same
  cycle, as before; if the line is already cached, only the addressed
  bytes of the cached word are updated (read-modify-write merge, by
  funct3 and byte offset); if it is not cached, the cache is left
  alone. That keeps the differential check working with no cache
  flush: the full data memory can still be compared against the
  single-cycle CPU at any moment. A write-back cache would need dirty
  bits, eviction write-backs and a flush before the compare — out of
  scope for one day, and a named v2 if ever wanted.
- **A MEM miss stalls four registers, not one — and that is the main
  new logic.** An I-cache miss stalls IF only (PC holds, ID/EX takes
  a bubble) because the fetch is re-done. A D-cache load miss happens
  in MEM, one stage later: the load's data is due in WB next cycle,
  so the miss must freeze PC, IF/ID, ID/EX and EX/MEM for one cycle
  and bubble MEM/WB — otherwise the load would write back a wrong
  (zero) value. And ID/EX must HOLD, not flush: the instruction in EX
  has nowhere to go while EX/MEM is holding the load, so a flush
  would lose it. That is the difference from the load-use / I-cache
  stall, where the EX instruction advances to MEM on the same clock
  edge the bubble enters EX.
- **The stall also defers every redirect/flush decision one cycle.**
  `dcache_stall` has top priority in `pc_next`, and both register
  flushes are gated off while it is high. The instructions are still
  in place, so a taken branch or JAL re-fires next cycle, in sync
  with its flush. Without the deferral, the PC would jump a cycle
  early and the flush would discard the target instruction — and a
  JAL held in ID would be lost when IF/ID flushes while ID/EX is
  stalled. A load-use stall coinciding with a MEM miss is the sharpest
  form of this: the flush is suppressed and the EX instruction is
  held, and the ordinary load-use stall proceeds the next cycle.
  The four repo programs never actually produce that coincidence (a
  single load's use-stall and its MEM miss are one cycle apart, and
  cold I-cache fetches put a bubble between consecutive loads), so it
  was verified with a scratch loop probe instead: the loop warms the
  I-cache and advances the base register, so the second iteration's
  loads flow adjacently onto a cold D-cache line — the load-use stall
  and the D-cache stall coincided for exactly 1 cycle, and the full
  register file + data memory still matched the golden model
  (290/290). The probe is scratch, not in the repo.
- **Counters count loads only.** Stores are write-through and always
  complete the same cycle, so counting them would inflate the hit
  rate. `hits + misses` equals the number of load presentations (a
  load that misses is presented twice: one miss, then the
  re-presentation hits). Both counters start at 0 after reset.
- **Load size/extension lives in the cache module, duplicating
  data_mem's table on purpose.** The cache stores whole words, but
  loads need byte/halfword extension by funct3 — so the extension is
  done inside `dcache.v`, mirroring `data_mem.v`'s case table, and the
  CPU wiring is unchanged: the cache output is the already-extended
  load value, exactly as `dmem_read_data` was. The duplication is
  deliberate and testable in one place, not a copy that drifted.
- **The refill needs data_mem's raw word, so data_mem gained a
  `read_word` output.** The extended `read_data` cannot give the
  whole word back, and the refill must fill the entire line. The new
  port is one wire plus one assign; the single-cycle CPU leaves it
  unconnected, so the golden model is untouched.
- **Phase 3 (caches) is done.** I-cache (Day 3) and D-cache (Day 4)
  are both in, both measured. Phase 4 (accelerator — custom matmul
  instruction) is next.

## Day 3 — direct-mapped instruction cache (4 Dec 2026)

- **64 lines x 1 word = 256 bytes.** The whole instruction memory is
  only 1 KiB, so a 256-byte cache still covers a quarter of it, and the
  tag logic stays trivial (2 bits: index `addr[7:2]`, tag `addr[9:8]`).
  A bigger cache would add tag bits without adding coverage that the
  test programs could show.
- **A miss costs exactly one bubble, and the penalty is modelled, not
  measured.** `instr_mem` is combinational in simulation, so a refill
  costs nothing in memory timing. On a miss the refill instruction is
  driven out the same cycle (the fetch is never wrong, only slow),
  the line is written at the clock edge, and the pipe stalls one cycle
  — the same shape as the load-use stall, reusing its signals: the PC
  and IF/ID hold, ID/EX takes a bubble, and the re-fetch next cycle
  hits. Do not claim the stall measures real memory latency.
- **The I-cache comes before the D-cache.** Every instruction fetches;
  loads and stores are rarer in the test programs, so this is the
  first place a hit rate shows up. Measured on the whole CPU run:
  branch 61% (57 hits / 35 misses), arith 60/32, lui 71/21, hazard
  67/25. The standalone cache test shows 63% over 33 presentations
  (21 hits / 12 misses), including a loop's second pass at 8/8 hits.
- **A miss on the instruction behind a JAL must not kill the JAL.**
  Found by the differential test, not by reasoning: with the first
  wiring, `flush_id_ex = ex_taken || stall` turned
  `jal x12, skip7` into a bubble whenever its following fetch missed,
  so x12 stayed 0 instead of the return address (the only failure in
  the run: 1230/1232). The JAL survives a flush of IF/ID only because
  ID/EX latches it on the same clock edge — and the stall was blocking
  that latch. The fix is `flush_id_ex = ex_taken || (stall &&
  !flush_if_id)`: a stall bubbles ID/EX only while the ID instruction
  is being held in ID; when IF/ID is flushing, the jump/branch logic
  has already decided the ID instruction's fate. A load-use stall can
  never coincide with a JAL in ID (the hazard check is gated on
  registers the ID instruction reads, and a JAL reads none), which is
  why this only showed up once the cache added a stall that fires
  regardless of the ID instruction.
- **Counters count fetch presentations, not distinct instructions.**
  Every cycle the CPU presents an address counts once — including the
  re-presentation after a miss and re-presentations during a load-use
  stall — so `hits + misses` equals the number of presentations. A
  first fetch therefore contributes one miss and one hit (miss, then
  the re-fetch hits); a repeat fetch contributes one hit.
- **A flush never corrupts the cache.** A taken branch or jump may
  refill a line for an address that never executes (the fall-through
  fetch); the line is a real program address, so caching it is
  harmless, and the counters count it like any other presentation.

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
