//=============================================================================
// riscv_cpu_pipelined.v — RV32I 5-stage pipelined CPU (top level)
// RV32I pipelined SoC (Vedas Rasmal, GHRCEM Pune)
//
// The finished single-cycle CPU (rtl/riscv_cpu.v) split into five stages
// (Harris & Harris structure). The single-cycle top is kept untouched as
// the reference / golden model for differential verification.
//
//   IF  : fetch through the direct-mapped I-cache (rtl/icache.v). A
//         miss refills from instruction memory the same cycle and
//         stalls the pipe one cycle; the re-fetch then hits. The PC is
//         the only sequential state in this top level; the stage
//         registers hold the rest.
//   ID  : decode, register-file read, immediate generation. JAL is
//         resolved HERE (its target needs no register), so a JAL costs
//         one flush of IF/ID only, not two.
//   EX  : ALU with forwarding, branch compare. Branches and JALR are
//         resolved here; a taken branch/JALR flushes IF/ID and ID/EX
//         (two instructions) and redirects the PC.
//   MEM : data memory access through the direct-mapped D-cache
//         (loads/stores, size from funct3). A load miss stalls the
//         pipe one cycle — PC, IF/ID, ID/EX and EX/MEM hold, MEM/WB
//         takes a bubble — and the re-presentation next cycle hits.
//         Stores are write-through and never stall.
//         The memory-mapped matmul accelerator lives at 0x80000000
//         (MEM stage, Day 6): loads/stores to that window bypass the
//         D-cache and data_mem entirely and talk to the accelerator
//         instead (a D-cache line there would go stale the moment the
//         accelerator writes C). The custom `mmat` instruction
//         (custom-0 opcode 0x0B) launches a run from MEM and stalls
//         the pipe the same wide way a load miss does, until the
//         accelerator reports done; rd gets the launch status
//         (0 = launched and done, 1 = ignored, unit was busy).
//         Day 8 completes the address decode: the UART transmitter
//         lives at 0x40000000 (TX_DATA/STATUS, driver polls STATUS
//         bit 0 before each SW) and 0x50000000 was reserved for SPI.
//         Day 11 wires the Day 10 SPI master (mode 0, TXRX/STATUS,
//         driver polls STATUS bit 0 before each SW) into that window
//         in place of the stub. Day 13 wires the Day 12 timer
//         (COUNT/CTRL/COMPARE/STATUS at 0x60000000, driver polls
//         STATUS bit 0 for the compare match; the maskable irq pin
//         leaves the SoC, ready for an interrupt controller). Day 15
//         wires the Day 14 GPIO (DATA_OUT/DATA_IN/DIR plus atomic
//         SET/CLEAR/TOGGLE at 0x70000000) the same way, with the
//         pins leaving the SoC as gpio_in/gpio_out/gpio_oe. Day 17
//         wires the Day 16 interrupt controller (PENDING/ENABLE/
//         CLAIM/CTRL/STATUS at 0x90000000) with timer_irq on
//         source 0, the highest priority, and the single irq pin
//         leaving the SoC. Day 18 claims two more sources: UART
//         tx_done on source 1 and SPI done on source 2, each a
//         level line the driver clears at the device by writing
//         1 to that peripheral's STATUS bit 1 (write-1-to-clear,
//         added the same day). Day 19 claims source 3 for GPIO
//         rising edges (per-pin IRQ_EN/IRQ_STATUS in the GPIO
//         window, edge latched at the device, cleared there
//         write-1-to-clear); sources 4-7 stay tied low.
//         Day 20 takes the irq: rtl/csr.v holds mstatus (MIE/MPIE),
//         mtvec (direct mode), mepc and mcause; csrrw/csrrs/csrrc
//         execute in MEM and write the old value to rd; when irq is
//         high and MIE is set, the instructions in EX/ID/IF are
//         killed, mepc takes the oldest killed PC (valid bits on
//         IF/ID and ID/EX tell a real instruction from a bubble),
//         mcause takes 0x8000000B, MIE clears into MPIE, and the PC
//         redirects to mtvec. MEM/WB always complete, so the trap
//         is precise. mret resolves in EX, redirects to mepc and
//         restores MIE from MPIE. The trap is deferred one cycle
//         while a CSR instruction is in MEM (so its write lands
//         first) and while the pipe is wide-stalled (the level irq
//         from the controller stays up, so nothing is lost).
//         Software still claims through the controller and clears
//         at the device inside the handler -- Day 20 changes who
//         calls the driver, not the drain contract.
//         Every peripheral window bypasses
//         the D-cache and data_mem for the same staleness reason
//         as the accelerator: STATUS must never be cached.
//   WB  : write-back mux (ALU result / loaded data / PC+4 / immediate),
//         plus the mmat status when the instruction in WB is an mmat.
//
// Hazard handling (see rtl/hazard_forwarding.v):
//   - Forwarding to EX from EX/MEM (newest) and MEM/WB, for ALU inputs
//     and store data. A load in MEM forwards its freshly read data.
//   - WB->ID forwarding: a producer already in WB while its consumer is
//     still in ID (exactly 3 instructions apart) would otherwise be
//     missed — the consumer latches its operands before the WB write
//     lands on the same clock edge, so the ID read takes the WB value.
//   - Load-use stall: one bubble when the instruction in ID needs a
//     register a load in EX is fetching. Forwarding cannot save that
//     case; the stall is the correct fix.
//   - JAL's jump never reaches EX: the ID/EX jump input is gated to
//     JALR only, so a jump in EX always means JALR and its target is
//     the ALU result (forwarded rs1 + imm) with bit 0 cleared.
//
// Gaps fixed here relative to the Day 1 pipeline registers (see
// docs/design-log.md): funct3 is carried ID/EX -> EX/MEM for the branch
// compare and the load/store size; the immediate is carried all the way
// to MEM/WB so LUI writes back its immediate instead of 0.
//
// Run the testbench with Icarus Verilog (from the repo root):
//   iverilog -o sim/cpu_pipelined_tb.vvp rtl/*.v tb/cpu_pipelined_tb.v
//   vvp sim/cpu_pipelined_tb.vvp
//=============================================================================

`timescale 1ns / 1ps

module riscv_cpu_pipelined #(
    parameter HEX_FILE = "tb/prog_arith.hex" // program to run
) (
    input  wire        clk,
    input  wire        rst,  // synchronous reset, active high (PC -> 0)
    output wire [31:0] icache_hits,   // I-cache hit count (fetch presentations)
    output wire [31:0] icache_misses, // I-cache miss count (fetch presentations)
    output wire [31:0] dcache_hits,   // D-cache hit count (load presentations)
    output wire [31:0] dcache_misses, // D-cache miss count (load presentations)
    output wire        uart_tx_line,  // UART serial line, idle high (Day 8)
    output wire        uart_busy,     // 1 while a byte is being sent
    output wire        spi_sclk,      // SPI clock, idle low, mode 0 (Day 11)
    output wire        spi_mosi,      // SPI master out, MSB first
    input  wire        spi_miso,      // SPI master in, sampled on rising sclk
    output wire        spi_cs_n,      // SPI chip select, active low
    output wire        spi_busy,      // 1 while a transfer is running
    output wire        timer_irq,     // timer match & irq_enable (Day 13)
    input  wire [31:0] gpio_in,       // GPIO pin levels from the pads (Day 15)
    output wire [31:0] gpio_out,      // GPIO latch masked by DIR, to the pads
    output wire [31:0] gpio_oe,       // 1 = pad drives gpio_out
    output wire        irq            // interrupt controller line (Day 17)
);

    // ---- program counter ---------------------------------------------------
    reg  [31:0] pc;
    wire [31:0] pc_plus4 = pc + 32'd4;

    // ---- instruction fetch -------------------------------------------------
    // The cache sits between the PC and the IF/ID register, replacing the
    // direct instr_mem connection. A miss refills from instr_mem the same
    // cycle and stalls the pipe one cycle (see `stall` below); the
    // re-fetch the next cycle hits, so the fetched instruction is never
    // wrong, only one cycle late.
    wire [31:0] imem_instr;
    instr_mem #(.HEX_FILE(HEX_FILE)) u_imem (
        .addr(pc),
        .instr(imem_instr)
    );

    wire        icache_hit, icache_miss;
    wire [31:0] if_instr;
    icache u_icache (
        .clk(clk),
        .rst(rst),
        .addr(pc),
        .refill_instr(imem_instr),
        .instr(if_instr),
        .hit(icache_hit),
        .miss(icache_miss),
        .hits(icache_hits),
        .misses(icache_misses)
    );

    // ---- pipeline control signals (computed below, used by the regs) ------
    wire        load_use_stall; // load-use stall (hazard unit)
    // An I-cache miss stalls the pipe exactly like a load-use stall:
    // the PC and IF/ID hold, and ID/EX takes a bubble. The miss
    // resolves in one cycle (the refill lands at the next clock edge),
    // so the stall can never stick: the same address hits on the
    // re-fetch.
    wire        stall_front = load_use_stall || icache_miss;
    // A D-cache load miss (MEM stage) is a WIDER stall than an I-cache
    // miss, and it must not be folded into the same signal. The load's
    // data is due in WB next cycle, so the miss freezes PC, IF/ID,
    // ID/EX and EX/MEM for one cycle and bubbles MEM/WB — the load is
    // re-presented next cycle and hits. ID/EX must HOLD here, not
    // flush: the instruction in EX has nowhere to go while EX/MEM is
    // holding the load, and a flush would lose it. That is the
    // difference from the load-use / I-cache stall, where the EX
    // instruction advances to MEM on the same clock edge the bubble
    // enters EX.
    // A wide stall also DEFERS every redirect/flush decision one cycle:
    // wide_stall has top priority in pc_next, and both register
    // flushes are gated off while it is high. The instructions are
    // still in place, so a taken branch or JAL re-fires next cycle, in
    // sync with its flush. Without the deferral, the PC would jump a
    // cycle early and the flush would discard the target instruction —
    // and a JAL held in ID would be lost when IF/ID flushes while
    // ID/EX is stalled.
    wire        dcache_hit, dcache_miss;
    wire        dcache_stall = dcache_miss;
    // The mmat launch stall (MEM stage, Day 6) is the same WIDE stall
    // as a D-cache load miss — same frozen pipe, same deferred flushes
    // — so both share one signal from here down. The two can never
    // coincide: an mmat is not a load, and a load never launches.
    wire        mmat_stall; // assigned in the MEM stage below
    wire        wide_stall = dcache_stall || mmat_stall;
    wire        stall = stall_front || wide_stall;
    wire        ex_taken;     // taken branch or JALR in EX
    wire        id_jal;       // JAL in ID (resolved in ID)
    wire [31:0] ex_target;    // branch / JALR target from EX
    wire [31:0] jal_target;   // JAL target from ID
    // Trap entry / mret (Day 20), assigned below where the CSR
    // state and the MEM stage are visible. trap_take kills the
    // EX/ID/IF instructions and redirects to mtvec; mret_take
    // (mret in EX) kills ID/IF and redirects to mepc. Both outrank
    // a branch/JAL redirect in the same cycle: the branch or JAL
    // is itself killed and re-executes after the return.
    wire        trap_take;
    wire        mret_take;
    wire [31:0] csr_mtvec, csr_mepc_eff;
    wire        flush_if_id = ex_taken || id_jal || trap_take || mret_take;
    // A stall bubbles ID/EX only while the ID instruction is being held
    // in ID (IF/ID stalling). When IF/ID is flushing instead — a JAL in
    // ID, or a taken branch in EX — the ID instruction's fate is already
    // decided by the jump/branch: a JAL must still advance to EX (it is
    // the instruction that writes the return address), and a wrong-path
    // instruction dies through ex_taken. Gating the stall term on
    // !flush_if_id is what saves the JAL: an I-cache miss on the
    // instruction behind a JAL must not turn the JAL itself into a
    // bubble. (A load-use stall can never coincide with a JAL in ID —
    // the hazard check is gated on registers the ID instruction reads,
    // and a JAL reads none — but a cache miss can, and did: without
    // this gate, prog_branch's `jal x12, skip7` was lost and x12 stayed
    // 0 instead of the return address.)
    // A D-cache stall never reaches this formula as a flush: the
    // ID/EX flush is gated off while wide_stall is high (see the
    // register below), so a load-use stall coinciding with a MEM miss
    // holds the EX instruction instead of flushing it away.
    wire        flush_id_ex = ex_taken || trap_take || mret_take ||
                              (stall_front && !flush_if_id);
    wire [31:0] pc_next = wide_stall ? pc :
                          trap_take ? csr_mtvec :
                          mret_take ? csr_mepc_eff :
                          ex_taken ? ex_target :
                          id_jal   ? jal_target :
                          stall_front ? pc :
                                     pc_plus4;

    // ---- IF/ID register ----------------------------------------------------
    wire [31:0] id_instr, id_pc, id_pc_plus4;
    wire        id_valid;
    if_id_reg u_if_id (
        .clk(clk), .rst(rst), .stall(stall),
        .flush(flush_if_id && !wide_stall), // a wide stall defers
        // the flush one cycle: IF/ID must hold the ID instruction while
        // the pipe is frozen (see the control-signals note above)
        .instr_in(if_instr), .pc_in(pc), .pc_plus4_in(pc_plus4),
        // Every fetch presentation is a real instruction (on an
        // I-cache miss the refill word is driven out the same cycle
        // and IF/ID stalls, so the held value is still that word);
        // valid only goes low when a flush makes a bubble.
        .valid_in(1'b1), .valid_out(id_valid),
        .instr_out(id_instr), .pc_out(id_pc), .pc_plus4_out(id_pc_plus4)
    );

    // ---- instruction decode (ID stage) -------------------------------------
    wire [6:0] id_opcode = id_instr[6:0];
    wire [4:0] id_rd     = id_instr[11:7];
    wire [2:0] id_funct3 = id_instr[14:12];
    wire [4:0] id_rs1    = id_instr[19:15];
    wire [4:0] id_rs2    = id_instr[24:20];
    wire [6:0] id_funct7 = id_instr[31:25];

    wire        id_reg_write, id_mem_write, id_mem_read;
    wire        id_alu_src, id_alu_a_pc, id_branch, id_jump;
    wire        id_is_mmat;
    wire        id_is_csr;
    // mret is decoded by exact encoding here, not in control_unit:
    // SYSTEM funct3 000 covers ecall/ebreak too, and only the full
    // word 0x30200073 is mret.
    wire        id_is_mret = (id_instr == 32'h30200073);
    wire [1:0]  id_result_src, id_alu_op;
    wire [2:0]  id_imm_src;
    wire [3:0]  id_alu_ctrl;

    control_unit u_control (
        .opcode(id_opcode),
        .funct3(id_funct3),
        .funct7(id_funct7),
        .reg_write(id_reg_write),
        .mem_write(id_mem_write),
        .mem_read(id_mem_read),
        .alu_src(id_alu_src),
        .alu_a_pc(id_alu_a_pc),
        .result_src(id_result_src),
        .branch(id_branch),
        .jump(id_jump),
        .alu_op(id_alu_op),
        .imm_src(id_imm_src),
        .alu_ctrl(id_alu_ctrl),
        .is_mmat(id_is_mmat),
        .is_csr(id_is_csr)
    );

    wire [31:0] id_imm;
    imm_gen u_immgen (
        .instr(id_instr),
        .imm_src(id_imm_src),
        .imm(id_imm)
    );

    // Which source registers does the instruction in ID actually read?
    // (JAL, LUI, AUIPC and mmat read none; gating the hazard check on
    // this avoids a spurious stall when their rs fields happen to match
    // a load's destination. mmat's rs1/rs2 are reserved x0 in v1, so
    // custom-0 is simply absent from both lists below.)
    wire id_uses_rs1 = (id_opcode == 7'b0110011) || // R-type
                       (id_opcode == 7'b0010011) || // I-type ALU
                       (id_opcode == 7'b0000011) || // load
                       (id_opcode == 7'b0100011) || // store
                       (id_opcode == 7'b1100011) || // branch
                       (id_opcode == 7'b1100111) || // JALR
                       (id_opcode == 7'b1110011);   // SYSTEM (CSR rs1;
                       // mret's rs1 field is x0, so it never stalls)
    wire id_uses_rs2 = (id_opcode == 7'b0110011) || // R-type
                       (id_opcode == 7'b0100011) || // store
                       (id_opcode == 7'b1100011);   // branch

    // JAL is resolved in ID: unconditional, target is PC + imm.
    assign id_jal = id_jump && (id_opcode == 7'b1101111);
    assign jal_target = id_pc + id_imm;

    // ---- register file (read in ID, written in WB) -------------------------
    wire [31:0] rf_rd1, rf_rd2;
    wire [31:0] wb_write_data; // write-back value (WB mux, defined below)
    wire        wb_reg_write;
    wire [4:0]  wb_rd;

    regfile u_regfile (
        .clk(clk),
        .reg_write(wb_reg_write),
        .rs1(id_rs1),
        .rs2(id_rs2),
        .rd(wb_rd),
        .write_data(wb_write_data),
        .read_data1(rf_rd1),
        .read_data2(rf_rd2)
    );

    // WB->ID forwarding: a producer in WB while its consumer is in ID
    // (3 instructions apart) is already gone by EX, so the ID read
    // takes the WB value directly. x0 is never forwarded.
    wire [31:0] id_rd1 = (wb_reg_write && (wb_rd != 5'd0) &&
                          (wb_rd == id_rs1)) ? wb_write_data : rf_rd1;
    wire [31:0] id_rd2 = (wb_reg_write && (wb_rd != 5'd0) &&
                          (wb_rd == id_rs2)) ? wb_write_data : rf_rd2;

    // ---- ID/EX register ----------------------------------------------------
    wire        ex_reg_write, ex_mem_write, ex_mem_read;
    wire        ex_alu_src, ex_alu_a_pc, ex_branch, ex_jump;
    wire        ex_is_mmat;
    wire        ex_is_csr, ex_is_mret, ex_valid;
    wire [11:0] ex_csr_addr;
    wire [1:0]  ex_result_src;
    wire [3:0]  ex_alu_ctrl;
    wire [2:0]  ex_funct3;
    wire [31:0] ex_rd1, ex_rd2, ex_imm, ex_pc, ex_pc_plus4;
    wire [4:0]  ex_rs1, ex_rs2, ex_rd;

    id_ex_reg u_id_ex (
        .clk(clk), .rst(rst), .stall(wide_stall),
        .flush(flush_id_ex && !wide_stall), // hold, don't flush, the
        // EX instruction while a MEM load miss or an mmat launch
        // freezes the pipe
        .reg_write_in(id_reg_write), .mem_write_in(id_mem_write),
        .mem_read_in(id_mem_read), .alu_src_in(id_alu_src),
        .alu_a_pc_in(id_alu_a_pc), .branch_in(id_branch),
        // JAL is resolved in ID; only JALR's jump reaches EX.
        .jump_in(id_jump && !id_jal),
        .result_src_in(id_result_src), .alu_ctrl_in(id_alu_ctrl),
        .funct3_in(id_funct3),
        .is_mmat_in(id_is_mmat),
        .is_csr_in(id_is_csr), .is_mret_in(id_is_mret),
        .csr_addr_in(id_instr[31:20]), .valid_in(id_valid),
        .read_data1_in(id_rd1), .read_data2_in(id_rd2),
        .imm_in(id_imm), .rs1_in(id_rs1), .rs2_in(id_rs2),
        .rd_in(id_rd), .pc_in(id_pc), .pc_plus4_in(id_pc_plus4),
        .reg_write_out(ex_reg_write), .mem_write_out(ex_mem_write),
        .mem_read_out(ex_mem_read), .alu_src_out(ex_alu_src),
        .alu_a_pc_out(ex_alu_a_pc), .branch_out(ex_branch),
        .jump_out(ex_jump), .result_src_out(ex_result_src),
        .alu_ctrl_out(ex_alu_ctrl), .funct3_out(ex_funct3),
        .is_mmat_out(ex_is_mmat),
        .is_csr_out(ex_is_csr), .is_mret_out(ex_is_mret),
        .csr_addr_out(ex_csr_addr), .valid_out(ex_valid),
        .read_data1_out(ex_rd1), .read_data2_out(ex_rd2),
        .imm_out(ex_imm), .rs1_out(ex_rs1), .rs2_out(ex_rs2),
        .rd_out(ex_rd), .pc_out(ex_pc), .pc_plus4_out(ex_pc_plus4)
    );

    // ---- hazard unit (load-use stall) --------------------------------------
    hazard_unit u_hazard (
        .mem_read_ex(ex_mem_read),
        .rd_ex(ex_rd),
        .uses_rs1_id(id_uses_rs1),
        .rs1_id(id_rs1),
        .uses_rs2_id(id_uses_rs2),
        .rs2_id(id_rs2),
        .stall(load_use_stall)
    );

    // ---- EX/MEM and MEM/WB registers (declared here: EX forwarding needs
    //      their write-back values, which are built from their outputs) -----
    wire        mem_reg_write, mem_mem_write, mem_mem_read;
    wire        mem_is_mmat;
    wire        mem_is_csr;
    wire [11:0] mem_csr_addr;
    wire [31:0] mem_csr_wdata;
    wire        mem_csr_rs1_zero;
    wire [31:0] csr_rdata; // old CSR value, read in MEM (Day 20)
    wire [1:0]  mem_result_src;
    wire [31:0] mem_alu_result, mem_write_data, mem_pc_plus4, mem_imm;
    wire [2:0]  mem_funct3;
    wire [4:0]  mem_rd;

    wire [31:0] wb_read_data, wb_alu_result, wb_pc_plus4, wb_imm;
    wire        wb_is_mmat, wb_mmat_status;
    wire        wb_is_csr;
    wire [31:0] wb_csr_rdata;
    wire [1:0]  wb_result_src;

    // Write-back value of the instruction in MEM: for a load this is the
    // data just read from memory (combinational in the MEM stage).
    // For an mmat it is the launch status, not the ALU result: a
    // consumer one instruction behind the mmat forwards from MEM while
    // the mmat is stalled there, so the status must already be right
    // here (mmat_busy_seen is latched in MEM, below) — forwarding the
    // ALU result (always 0 for mmat) would hand a busy launch a 0.
    wire [31:0] mem_wb_data = mem_is_csr ? csr_rdata :
                              mem_is_mmat ? {31'b0, mmat_busy_seen} :
                              (mem_result_src == 2'b01) ? dmem_read_data :
                              (mem_result_src == 2'b10) ? mem_pc_plus4 :
                              (mem_result_src == 2'b11) ? mem_imm :
                                                          mem_alu_result;
    // Write-back value of the instruction in WB (the WB mux). An mmat
    // writes back its launch status, which rides MEM/WB as one bit —
    // it is not hidden in a result_src code.
    assign wb_write_data = wb_is_csr ? wb_csr_rdata :
                           wb_is_mmat ? {31'b0, wb_mmat_status} :
                           (wb_result_src == 2'b01) ? wb_read_data :
                           (wb_result_src == 2'b10) ? wb_pc_plus4 :
                           (wb_result_src == 2'b11) ? wb_imm :
                                                      wb_alu_result;
    assign wb_reg_write = mem_wb_reg_write_int;
    assign wb_rd = mem_wb_rd_int;

    // Internal wires for the MEM/WB register's reg_write / rd, so the
    // forwarding muxes above can use them (declared before use in the
    // port list below via these wires).
    wire mem_wb_reg_write_int;
    wire [4:0] mem_wb_rd_int;

    // ---- forwarding unit ---------------------------------------------------
    wire [1:0] forward_a, forward_b;
    forwarding_unit u_forward (
        .rs1_ex(ex_rs1),
        .rs2_ex(ex_rs2),
        .reg_write_mem(mem_reg_write),
        .rd_mem(mem_rd),
        .reg_write_wb(mem_wb_reg_write_int),
        .rd_wb(mem_wb_rd_int),
        .forward_a(forward_a),
        .forward_b(forward_b)
    );

    // Forwarded EX operands. AUIPC takes the PC as ALU input A, so
    // forwarding only applies when alu_a_pc is 0.
    wire [31:0] fwd_a_val = (forward_a == 2'b01) ? mem_wb_data :
                            (forward_a == 2'b10) ? wb_write_data :
                                                   ex_rd1;
    wire [31:0] fwd_b_val = (forward_b == 2'b01) ? mem_wb_data :
                            (forward_b == 2'b10) ? wb_write_data :
                                                   ex_rd2;
    wire [31:0] alu_a = ex_alu_a_pc ? ex_pc : fwd_a_val;
    wire [31:0] alu_b = ex_alu_src  ? ex_imm : fwd_b_val;
    wire [31:0] alu_result;
    wire        alu_zero;

    alu u_alu (
        .a(alu_a),
        .b(alu_b),
        .alu_ctrl(ex_alu_ctrl),
        .result(alu_result),
        .zero(alu_zero)
    );

    // Branch decision in EX (same funct3 rule as the single-cycle CPU:
    // BEQ/BNE use the zero flag; BLT/BGE use SLT result bit 0;
    // BLTU/BGEU use SLTU result bit 0).
    reg ex_branch_taken;
    always @(*) begin
        case (ex_funct3)
            3'b000:  ex_branch_taken = alu_zero;        // BEQ
            3'b001:  ex_branch_taken = ~alu_zero;       // BNE
            3'b100:  ex_branch_taken = alu_result[0];  // BLT
            3'b101:  ex_branch_taken = ~alu_result[0]; // BGE
            3'b110:  ex_branch_taken = alu_result[0];  // BLTU
            3'b111:  ex_branch_taken = ~alu_result[0];// BGEU
            default: ex_branch_taken = 1'b0;
        endcase
    end

    // A jump in EX is always JALR (JAL was resolved in ID): its target
    // is the ALU result (forwarded rs1 + imm) with bit 0 cleared.
    assign ex_taken = (ex_branch && ex_branch_taken) || ex_jump;
    assign ex_target = ex_jump ? (alu_result & 32'hFFFFFFFE) :
                                 (ex_pc + ex_imm);

    // Store data is rs2, forwarded like ALU input B.
    wire [31:0] ex_store_data = fwd_b_val;

    // ---- EX/MEM register ---------------------------------------------------
    ex_mem_reg u_ex_mem (
        .clk(clk), .rst(rst), .stall(wide_stall), .flush(trap_take),
        // hold the missing load in MEM so it is re-presented next cycle;
        // hold an mmat in MEM the same way while it waits for done.
        // Day 20: a trap kills the EX instruction before it reaches
        // MEM, so it has no memory or CSR side effect and re-executes
        // whole after mret (trap_take implies !wide_stall, so flush
        // and stall never fight here).
        .reg_write_in(ex_reg_write), .mem_write_in(ex_mem_write),
        .mem_read_in(ex_mem_read), .result_src_in(ex_result_src),
        .is_mmat_in(ex_is_mmat),
        .is_csr_in(ex_is_csr), .csr_addr_in(ex_csr_addr),
        .csr_wdata_in(fwd_a_val), // forwarded rs1, like store data
        .csr_rs1_zero_in(ex_rs1 == 5'd0),
        .alu_result_in(alu_result), .write_data_in(ex_store_data),
        .funct3_in(ex_funct3), .imm_in(ex_imm),
        .rd_in(ex_rd), .pc_plus4_in(ex_pc_plus4),
        .reg_write_out(mem_reg_write), .mem_write_out(mem_mem_write),
        .mem_read_out(mem_mem_read), .result_src_out(mem_result_src),
        .is_mmat_out(mem_is_mmat),
        .is_csr_out(mem_is_csr), .csr_addr_out(mem_csr_addr),
        .csr_wdata_out(mem_csr_wdata),
        .csr_rs1_zero_out(mem_csr_rs1_zero),
        .alu_result_out(mem_alu_result), .write_data_out(mem_write_data),
        .funct3_out(mem_funct3), .imm_out(mem_imm),
        .rd_out(mem_rd), .pc_plus4_out(mem_pc_plus4)
    );

    // ---- data memory + D-cache (MEM stage) ---------------------------------
    // The D-cache sits between EX/MEM and data_mem, replacing the direct
    // u_dmem read connection. Stores still write through to data_mem
    // directly (same cycle, as before); the cache only mediates the read
    // path and merges a store into a cached line. data_mem's raw word
    // (read_word) is the refill source — its extended read_data cannot
    // give the whole word back, so that port is left unconnected here.
    //
    // Peripheral windows (Day 6 accelerator, Day 8 UART, Day 11 SPI,
    // Day 13 timer, Day 15 GPIO, Day 17 interrupt controller):
    // one decode on addr[31:28] selects the device, and every window
    // bypasses data_mem and the D-cache. The D-cache must never see
    // these addresses -- a cached C row or UART STATUS would go
    // stale the moment the device changes state -- so both are gated
    // off with is_periph and the read mux below selects the device.
    //   4'h8  matmul accelerator  0x80000000
    //   4'h4  UART transmitter    0x40000000
    //   4'h5  SPI master          0x50000000 (Day 11, was the Day 8 stub)
    //   4'h6  timer               0x60000000 (Day 13)
    //   4'h7  GPIO                0x70000000 (Day 15)
    //   4'h9  interrupt ctrl      0x90000000 (Day 17)
    wire        is_accel = (mem_alu_result[31:28] == 4'h8);
    wire        is_uart  = (mem_alu_result[31:28] == 4'h4);
    wire        is_spi   = (mem_alu_result[31:28] == 4'h5);
    wire        is_timer = (mem_alu_result[31:28] == 4'h6);
    wire        is_gpio  = (mem_alu_result[31:28] == 4'h7);
    wire        is_irq   = (mem_alu_result[31:28] == 4'h9);
    wire        is_periph = is_accel || is_uart || is_spi || is_timer ||
                            is_gpio || is_irq;
    wire [31:0] dmem_raw_word;
    data_mem u_dmem (
        .clk(clk),
        .addr(mem_alu_result),
        .write_data(mem_write_data),
        .funct3(mem_funct3),
        .mem_write(mem_mem_write && !is_periph),
        .mem_read(mem_mem_read && !is_periph),
        .read_word(dmem_raw_word)
    );

    wire [31:0] dcache_read_data;
    dcache u_dcache (
        .clk(clk),
        .rst(rst),
        .addr(mem_alu_result),
        .write_data(mem_write_data),
        .funct3(mem_funct3),
        .mem_write(mem_mem_write && !is_periph),
        .mem_read(mem_mem_read && !is_periph),
        .refill_word(dmem_raw_word),
        .read_data(dcache_read_data),
        .hit(dcache_hit),
        .miss(dcache_miss),
        .hits(dcache_hits),
        .misses(dcache_misses)
    );

    // ---- matmul accelerator + mmat launch (MEM stage, Day 6) --------------
    // An mmat in MEM launches the accelerator exactly like a store of
    // 1 to CTRL at 0x80000000 would, but only once per visit: the
    // launch pulse is gated on the accelerator being idle and on this
    // mmat not having launched (or seen busy) already. While the unit
    // runs, the pipe stalls the wide way (see wide_stall above); when
    // done is set the mmat advances to WB with its status. A second
    // mmat — or an SW start — issued while the unit is busy is NOT
    // relaunched: it stalls until done and reports status 1, and the
    // running result is untouched (the accelerator itself ignores a
    // start written while busy).
    //
    // The status is decided on the mmat's FIRST cycle in MEM and
    // latched in mmat_busy_seen: 0 means "I launched it", 1 means "it
    // was already busy". That latch is also what the MEM forwarding
    // mux (mem_wb_data, above) reports while the mmat is stalled.
    // done is deliberately NOT consulted until launched/busy_seen is
    // set: done stays 1 from a previous run after the unit goes idle,
    // so a stale done must never let a fresh mmat skip its launch.
    wire        accel_busy, accel_done;
    wire [31:0] accel_read_data;
    reg         mmat_launched;   // this mmat already fired its launch
    reg         mmat_busy_seen;  // this mmat arrived while unit was busy

    wire mmat_launch_pulse = mem_is_mmat && !mmat_launched &&
                             !mmat_busy_seen && !accel_busy;
    assign mmat_stall = mem_is_mmat &&
                        !((mmat_launched || mmat_busy_seen) && accel_done);

    matmul_accel u_accel (
        .clk(clk),
        .rst(rst),
        .addr(mem_is_mmat ? 32'h80000000 : mem_alu_result),
        .write_data(mem_is_mmat ? 32'd1 : mem_write_data),
        .mem_write((mem_mem_write && is_accel) || mmat_launch_pulse),
        .mem_read(mem_mem_read && is_accel),
        .read_data(accel_read_data),
        .busy(accel_busy),
        .done(accel_done),
        .ops()
    );

    // ---- UART transmitter (MEM stage, Day 8) ------------------------------
    // Same bus style as the accelerator: the driver polls STATUS
    // (0x04, bit 0 = busy) with LW and writes each byte to TX_DATA
    // (0x00) with SW. A write while busy is ignored by the module
    // itself, so no pipeline stall is needed here -- unlike mmat,
    // sending a byte is fire-and-poll, not launch-and-wait. The
    // serial line leaves the SoC as uart_tx_line.
    wire [31:0] uart_read_data;
    wire        uart_irq;
    uart_tx u_uart (
        .clk(clk),
        .rst(rst),
        .addr(mem_alu_result),
        .write_data(mem_write_data),
        .mem_write(mem_mem_write && is_uart),
        .mem_read(mem_mem_read && is_uart),
        .read_data(uart_read_data),
        .tx(uart_tx_line),
        .busy(uart_busy),
        .irq(uart_irq)
    );

    // ---- SPI master (MEM stage, Day 11) ----------------------------------
    // The Day 10 standalone master, wired exactly like the UART: the
    // driver polls STATUS (0x04, bit 0 = busy) with LW, writes each
    // byte to TXRX (0x00) with SW, and reads the received byte back
    // from TXRX once busy drops. A write while busy is ignored by the
    // module itself, so no pipeline stall is needed -- fire-and-poll,
    // not launch-and-wait. The pins leave the SoC as spi_*.
    wire [31:0] spi_read_data;
    wire        spi_irq;
    spi_master u_spi (
        .clk(clk),
        .rst(rst),
        .addr(mem_alu_result),
        .write_data(mem_write_data),
        .mem_write(mem_mem_write && is_spi),
        .mem_read(mem_mem_read && is_spi),
        .read_data(spi_read_data),
        .sclk(spi_sclk),
        .mosi(spi_mosi),
        .miso(spi_miso),
        .cs_n(spi_cs_n),
        .busy(spi_busy),
        .irq(spi_irq)
    );

    // ---- timer (MEM stage, Day 13) ---------------------------------------
    // The Day 12 standalone timer, wired exactly like the UART/SPI:
    // the driver writes COMPARE/COUNT/CTRL with SW and polls STATUS
    // bit 0 (match) with LW, clearing it write-1-to-clear. No
    // pipeline stall -- the timer counts in the background while the
    // CPU runs, which is the point of it. The maskable irq pin
    // leaves the SoC as timer_irq and, since Day 17, also feeds
    // source 0 of the interrupt controller below.
    wire [31:0] timer_read_data;
    timer u_timer (
        .clk(clk),
        .rst(rst),
        .addr(mem_alu_result),
        .write_data(mem_write_data),
        .mem_write(mem_mem_write && is_timer),
        .mem_read(mem_mem_read && is_timer),
        .read_data(timer_read_data),
        .irq(timer_irq)
    );

    // ---- GPIO (MEM stage, Day 15) ----------------------------------------
    // The Day 14 standalone GPIO, wired exactly like the UART/SPI/
    // timer: the driver stages DATA_OUT, sets DIR, then changes single
    // pins with the atomic SET/CLEAR/TOGGLE registers and reads the
    // synchronised pins back from DATA_IN, all with SW/LW. No
    // pipeline stall -- a pin write lands in one MEM cycle like every
    // other peripheral store. The pins leave the SoC as gpio_in /
    // gpio_out / gpio_oe for the pad ring to tristate input pins.
    wire [31:0] gpio_read_data;
    gpio u_gpio (
        .clk(clk),
        .rst(rst),
        .addr(mem_alu_result),
        .write_data(mem_write_data),
        .mem_write(mem_mem_write && is_gpio),
        .mem_read(mem_mem_read && is_gpio),
        .read_data(gpio_read_data),
        .gpio_in(gpio_in),
        .gpio_out(gpio_out),
        .gpio_oe(gpio_oe),
        .irq(gpio_irq)
    );

    // ---- interrupt controller (MEM stage, Day 17) ------------------------
    // The Day 16 standalone controller, wired exactly like the other
    // peripherals: ENABLE/CTRL with SW, PENDING/CLAIM/STATUS with LW.
    // timer_irq is source 0, the highest priority; since Day 18
    // UART tx_done is source 1 and SPI done is source 2; since
    // Day 19 GPIO rising edges are source 3, and sources 4-7 are
    // tied low until a later peripheral claims one, so PENDING
    // bits [7:4] can never set in this build.
    // No pipeline stall -- a
    // CLAIM load clears its pending bit on the edge ending its MEM
    // cycle, like every other peripheral access. The single irq pin
    // leaves the SoC and, since Day 20, also feeds trap entry below:
    // with mstatus.MIE set the CPU vectors to mtvec and the handler
    // claims through the controller exactly as polling software did.
    // Level semantics carry over: a
    // claimed timer interrupt whose match flag software has not
    // cleared re-latches into PENDING and is claimed again -- the
    // driver contract is claim, clear at the device, then continue.
    wire [31:0] irq_read_data;
    irq_ctrl u_irq (
        .clk(clk),
        .rst(rst),
        .addr(mem_alu_result),
        .write_data(mem_write_data),
        .mem_write(mem_mem_write && is_irq),
        .mem_read(mem_mem_read && is_irq),
        .read_data(irq_read_data),
        .irq_in({4'b0000, gpio_irq, spi_irq, uart_irq, timer_irq}),
        .irq(irq)
    );

    // ---- CSR state + trap entry / mret (Day 20) --------------------------
    // The CSR instruction executes here in MEM (see rtl/csr.v for why
    // MEM is the stage that makes back-to-back CSR ops and forwarding
    // simple). Trap entry is decided here too, where every input is
    // visible:
    //   trap_take = irq && MIE, deferred while a CSR instruction is
    //     in MEM (its write must land before the trap observes
    //     mtvec/mstatus/mepc) and while wide-stalled (the MEM
    //     instruction is being held; the controller's level irq
    //     stays up, so the trap is delayed, never dropped).
    //   trap_pc = the oldest killed instruction: EX if valid, else
    //     ID if valid, else the fetch PC. MEM/WB complete, so the
    //     handler returns to exactly the first instruction that did
    //     not execute.
    //   mret_take = mret in EX, gated off by a same-cycle trap (the
    //     mret is killed and re-executes after the nested return)
    //     and by wide_stall (the mret is held in EX and re-fires;
    //     without the gate the mstatus transform would repeat).
    wire csr_mie;
    wire [31:0] trap_pc = ex_valid ? ex_pc :
                          id_valid ? id_pc : pc;
    assign trap_take = irq && csr_mie && !wide_stall && !mem_is_csr;
    assign mret_take = ex_is_mret && !trap_take && !wide_stall;

    csr u_csr (
        .clk(clk),
        .rst(rst),
        .csr_en(mem_is_csr),
        .csr_addr(mem_csr_addr),
        .csr_funct3(mem_funct3),
        .csr_rs1_data(mem_csr_wdata),
        .csr_rs1_zero(mem_csr_rs1_zero),
        .csr_rdata(csr_rdata),
        .trap_take(trap_take),
        .trap_pc(trap_pc),
        .mret_take(mret_take),
        .mtvec_out(csr_mtvec),
        .mepc_eff(csr_mepc_eff),
        .mie(csr_mie)
    );

    // Loads from a peripheral window read that device, not the
    // D-cache. Stores never read, so the mux only matters for loads;
    // mmat never reads.
    wire [31:0] dmem_read_data = is_accel ? accel_read_data :
                                 is_uart  ? uart_read_data :
                                 is_spi   ? spi_read_data :
                                 is_timer ? timer_read_data :
                                 is_gpio  ? gpio_read_data :
                                 is_irq   ? irq_read_data :
                                            dcache_read_data;

    always @(posedge clk) begin
        if (rst) begin
            mmat_launched  <= 1'b0;
            mmat_busy_seen <= 1'b0;
        end else if (mem_is_mmat) begin
            if (mmat_launch_pulse)
                mmat_launched <= 1'b1;
            else if (accel_busy && !mmat_launched && !mmat_busy_seen)
                mmat_busy_seen <= 1'b1;
            // The mmat advances this edge (stall is low): clear both
            // latches so the next mmat starts clean.
            if (!mmat_stall) begin
                mmat_launched  <= 1'b0;
                mmat_busy_seen <= 1'b0;
            end
        end else begin
            mmat_launched  <= 1'b0;
            mmat_busy_seen <= 1'b0;
        end
    end

    // ---- MEM/WB register ---------------------------------------------------
    mem_wb_reg u_mem_wb (
        .clk(clk), .rst(rst), .stall(1'b0), .flush(wide_stall),
        // bubble MEM/WB on a load miss or an mmat stall: the data is
        // not valid yet, and it must not write back a wrong value
        .reg_write_in(mem_reg_write), .result_src_in(mem_result_src),
        .is_mmat_in(mem_is_mmat),
        .mmat_status_in(mmat_busy_seen),
        .is_csr_in(mem_is_csr), .csr_rdata_in(csr_rdata),
        .read_data_in(dmem_read_data), .alu_result_in(mem_alu_result),
        .imm_in(mem_imm), .rd_in(mem_rd), .pc_plus4_in(mem_pc_plus4),
        .reg_write_out(mem_wb_reg_write_int),
        .result_src_out(wb_result_src),
        .is_mmat_out(wb_is_mmat),
        .mmat_status_out(wb_mmat_status),
        .is_csr_out(wb_is_csr), .csr_rdata_out(wb_csr_rdata),
        .read_data_out(wb_read_data), .alu_result_out(wb_alu_result),
        .imm_out(wb_imm), .rd_out(mem_wb_rd_int),
        .pc_plus4_out(wb_pc_plus4)
    );

    // ---- PC register -------------------------------------------------------
    always @(posedge clk) begin
        if (rst)
            pc <= 32'd0;
        else
            pc <= pc_next;
    end

endmodule
