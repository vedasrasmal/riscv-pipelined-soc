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
//   WB  : write-back mux (ALU result / loaded data / PC+4 / immediate).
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
    output wire [31:0] dcache_misses  // D-cache miss count (load presentations)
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
    // The stall also DEFERS every redirect/flush decision one cycle:
    // dcache_stall has top priority in pc_next, and both register
    // flushes are gated off while it is high. The instructions are
    // still in place, so a taken branch or JAL re-fires next cycle, in
    // sync with its flush. Without the deferral, the PC would jump a
    // cycle early and the flush would discard the target instruction —
    // and a JAL held in ID would be lost when IF/ID flushes while
    // ID/EX is stalled.
    wire        dcache_hit, dcache_miss;
    wire        dcache_stall = dcache_miss;
    wire        stall = stall_front || dcache_stall;
    wire        ex_taken;     // taken branch or JALR in EX
    wire        id_jal;       // JAL in ID (resolved in ID)
    wire [31:0] ex_target;    // branch / JALR target from EX
    wire [31:0] jal_target;   // JAL target from ID
    wire        flush_if_id = ex_taken || id_jal;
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
    // ID/EX flush is gated off while dcache_stall is high (see the
    // register below), so a load-use stall coinciding with a MEM miss
    // holds the EX instruction instead of flushing it away.
    wire        flush_id_ex = ex_taken || (stall_front && !flush_if_id);
    wire [31:0] pc_next = dcache_stall ? pc :
                          ex_taken ? ex_target :
                          id_jal   ? jal_target :
                          stall_front ? pc :
                                     pc_plus4;

    // ---- IF/ID register ----------------------------------------------------
    wire [31:0] id_instr, id_pc, id_pc_plus4;
    if_id_reg u_if_id (
        .clk(clk), .rst(rst), .stall(stall),
        .flush(flush_if_id && !dcache_stall), // a D-cache stall defers
        // the flush one cycle: IF/ID must hold the ID instruction while
        // the pipe is frozen (see the control-signals note above)
        .instr_in(if_instr), .pc_in(pc), .pc_plus4_in(pc_plus4),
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
        .alu_ctrl(id_alu_ctrl)
    );

    wire [31:0] id_imm;
    imm_gen u_immgen (
        .instr(id_instr),
        .imm_src(id_imm_src),
        .imm(id_imm)
    );

    // Which source registers does the instruction in ID actually read?
    // (JAL, LUI and AUIPC read none; gating the hazard check on this
    // avoids a spurious stall when their rs fields happen to match a
    // load's destination.)
    wire id_uses_rs1 = (id_opcode == 7'b0110011) || // R-type
                       (id_opcode == 7'b0010011) || // I-type ALU
                       (id_opcode == 7'b0000011) || // load
                       (id_opcode == 7'b0100011) || // store
                       (id_opcode == 7'b1100011) || // branch
                       (id_opcode == 7'b1100111);   // JALR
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
    wire [1:0]  ex_result_src;
    wire [3:0]  ex_alu_ctrl;
    wire [2:0]  ex_funct3;
    wire [31:0] ex_rd1, ex_rd2, ex_imm, ex_pc, ex_pc_plus4;
    wire [4:0]  ex_rs1, ex_rs2, ex_rd;

    id_ex_reg u_id_ex (
        .clk(clk), .rst(rst), .stall(dcache_stall),
        .flush(flush_id_ex && !dcache_stall), // hold, don't flush, the
        // EX instruction while a MEM load miss freezes the pipe
        .reg_write_in(id_reg_write), .mem_write_in(id_mem_write),
        .mem_read_in(id_mem_read), .alu_src_in(id_alu_src),
        .alu_a_pc_in(id_alu_a_pc), .branch_in(id_branch),
        // JAL is resolved in ID; only JALR's jump reaches EX.
        .jump_in(id_jump && !id_jal),
        .result_src_in(id_result_src), .alu_ctrl_in(id_alu_ctrl),
        .funct3_in(id_funct3),
        .read_data1_in(id_rd1), .read_data2_in(id_rd2),
        .imm_in(id_imm), .rs1_in(id_rs1), .rs2_in(id_rs2),
        .rd_in(id_rd), .pc_in(id_pc), .pc_plus4_in(id_pc_plus4),
        .reg_write_out(ex_reg_write), .mem_write_out(ex_mem_write),
        .mem_read_out(ex_mem_read), .alu_src_out(ex_alu_src),
        .alu_a_pc_out(ex_alu_a_pc), .branch_out(ex_branch),
        .jump_out(ex_jump), .result_src_out(ex_result_src),
        .alu_ctrl_out(ex_alu_ctrl), .funct3_out(ex_funct3),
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
    wire [1:0]  mem_result_src;
    wire [31:0] mem_alu_result, mem_write_data, mem_pc_plus4, mem_imm;
    wire [2:0]  mem_funct3;
    wire [4:0]  mem_rd;

    wire [31:0] wb_read_data, wb_alu_result, wb_pc_plus4, wb_imm;
    wire [1:0]  wb_result_src;

    // Write-back value of the instruction in MEM: for a load this is the
    // data just read from memory (combinational in the MEM stage).
    wire [31:0] mem_wb_data = (mem_result_src == 2'b01) ? dmem_read_data :
                              (mem_result_src == 2'b10) ? mem_pc_plus4 :
                              (mem_result_src == 2'b11) ? mem_imm :
                                                          mem_alu_result;
    // Write-back value of the instruction in WB (the WB mux).
    assign wb_write_data = (wb_result_src == 2'b01) ? wb_read_data :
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
        .clk(clk), .rst(rst), .stall(dcache_stall), .flush(1'b0),
        // hold the missing load in MEM so it is re-presented next cycle
        .reg_write_in(ex_reg_write), .mem_write_in(ex_mem_write),
        .mem_read_in(ex_mem_read), .result_src_in(ex_result_src),
        .alu_result_in(alu_result), .write_data_in(ex_store_data),
        .funct3_in(ex_funct3), .imm_in(ex_imm),
        .rd_in(ex_rd), .pc_plus4_in(ex_pc_plus4),
        .reg_write_out(mem_reg_write), .mem_write_out(mem_mem_write),
        .mem_read_out(mem_mem_read), .result_src_out(mem_result_src),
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
    wire [31:0] dmem_raw_word;
    data_mem u_dmem (
        .clk(clk),
        .addr(mem_alu_result),
        .write_data(mem_write_data),
        .funct3(mem_funct3),
        .mem_write(mem_mem_write),
        .mem_read(mem_mem_read),
        .read_word(dmem_raw_word)
    );

    wire [31:0] dmem_read_data;
    dcache u_dcache (
        .clk(clk),
        .rst(rst),
        .addr(mem_alu_result),
        .write_data(mem_write_data),
        .funct3(mem_funct3),
        .mem_write(mem_mem_write),
        .mem_read(mem_mem_read),
        .refill_word(dmem_raw_word),
        .read_data(dmem_read_data),
        .hit(dcache_hit),
        .miss(dcache_miss),
        .hits(dcache_hits),
        .misses(dcache_misses)
    );

    // ---- MEM/WB register ---------------------------------------------------
    mem_wb_reg u_mem_wb (
        .clk(clk), .rst(rst), .stall(1'b0), .flush(dcache_stall),
        // bubble MEM/WB on a load miss: the load's data is not valid
        // yet, and it must not write back a wrong value
        .reg_write_in(mem_reg_write), .result_src_in(mem_result_src),
        .read_data_in(dmem_read_data), .alu_result_in(mem_alu_result),
        .imm_in(mem_imm), .rd_in(mem_rd), .pc_plus4_in(mem_pc_plus4),
        .reg_write_out(mem_wb_reg_write_int),
        .result_src_out(wb_result_src),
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
