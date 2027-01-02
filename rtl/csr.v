//=============================================================================
// csr.v — Machine-mode CSR state for trap entry (Day 20)
// RV32I pipelined SoC (Vedas Rasmal, GHRCEM Pune)
//
// Days 16-19 built the interrupt controller and claimed sources
// 0-3 (timer, UART, SPI, GPIO edges), but the CPU never took the
// irq pin: software polled and claimed through the controller.
// Day 20 closes that loop with the smallest honest trap path:
// four machine CSRs, the three register-form CSR instructions,
// trap entry on irq, and mret.
//
//   mstatus 0x300  only MIE (bit 3) and MPIE (bit 7) exist; every
//                  other bit reads 0 and ignores writes. MPP is not
//                  stored: this core has one privilege mode (M), so
//                  there is nowhere for a trap to come FROM.
//   mtvec   0x305  trap handler base, direct mode only: the low
//                  two bits are masked off on write, so a vectored
//                  base can never be programmed by accident.
//   mepc    0x341  return address; low two bits masked on write
//                  (IALIGN = 32, instructions are 4-byte aligned).
//   mcause  0x342  written by hardware on trap entry as
//                  0x8000000B (interrupt, cause 11 = machine
//                  external interrupt — the irq pin is the
//                  aggregated external line from irq_ctrl, the
//                  same role a PLIC output plays). Software may
//                  also write it, as the privileged spec allows.
//
// CSR instructions execute in MEM, like the mmat launch and the
// peripheral accesses, and that choice is what makes the
// semantics simple: the operand rs1 arrives already forwarded
// (EX forwarding covers producers 1-2 ahead, WB->ID covers 3),
// the old value is read combinationally in MEM and rides MEM/WB
// to rd, and back-to-back CSR instructions see each other's
// writes because the older one has left MEM before the younger
// enters it. A consumer one instruction behind a CSR op forwards
// the read value from MEM, so no new stall is needed anywhere.
//
// Write rules (privileged spec): csrrw always writes; csrrs and
// csrrc with rs1 = x0 do not write (that is how a pure read,
// csrr, is encoded). The immediate forms (csrrwi/si/ci) are not
// decoded — control_unit leaves them as NOPs, a named scope cut.
// Unknown CSR addresses read 0 and ignore writes; there is no
// illegal-instruction trap in this core yet, so that is the
// honest behaviour available, and it is documented rather than
// silent.
//
// Trap entry and mret are decided by the top level (it owns the
// pipeline flushes); this module only updates state when told:
//   trap_take : mepc <- trap_pc, mcause <- 0x8000000B,
//               MPIE <- MIE, MIE <- 0.
//   mret_take : MIE <- MPIE, MPIE <- 1. (The PC redirect to mepc
//               is the top level's job, using mepc_eff below.)
// The top level never raises trap_take in the same cycle as a
// CSR instruction in MEM (it defers the trap one cycle instead),
// so a csrw mtvec/mstatus/mepc always lands before the trap that
// observes it. mret CAN coincide with a CSR write in MEM (the
// mret is in EX, one instruction younger): program order says
// the CSR write is older, so the mstatus transform below reads
// the value being written this cycle, and mepc_eff forwards a
// same-cycle mepc write to the mret redirect. csrw mepc
// immediately before mret therefore returns to the new address,
// with no software nop required.
//=============================================================================

`timescale 1ns / 1ps

module csr (
    input  wire        clk,
    input  wire        rst,          // synchronous reset, active high
    // CSR instruction in MEM (csrrw/csrrs/csrrc)
    input  wire        csr_en,       // a CSR instruction is in MEM
    input  wire [11:0] csr_addr,     // instr[31:20]
    input  wire [2:0]  csr_funct3,   // 001 rw, 010 rs, 011 rc
    input  wire [31:0] csr_rs1_data, // forwarded rs1 value
    input  wire        csr_rs1_zero, // rs1 field is x0 (no write rs/rc)
    output wire [31:0] csr_rdata,    // old CSR value, to rd via MEM/WB
    // trap entry / return, decided by the top level
    input  wire        trap_take,    // irq taken this cycle
    input  wire [31:0] trap_pc,      // oldest killed instruction's PC
    input  wire        mret_take,    // mret resolved in EX this cycle
    output wire [31:0] mtvec_out,    // handler base (direct mode)
    output wire [31:0] mepc_eff,     // mepc incl. same-cycle MEM write
    output wire        mie           // mstatus.MIE, gates trap entry
);

    localparam CSR_MSTATUS = 12'h300;
    localparam CSR_MTVEC   = 12'h305;
    localparam CSR_MEPC    = 12'h341;
    localparam CSR_MCAUSE  = 12'h342;

    reg [31:0] mstatus_r; // only bits 7 (MPIE) and 3 (MIE) ever set
    reg [31:0] mtvec_r;
    reg [31:0] mepc_r;
    reg [31:0] mcause_r;

    assign mie       = mstatus_r[3];
    assign mtvec_out = mtvec_r;

    // ---- read mux ----------------------------------------------------------
    assign csr_rdata = (csr_addr == CSR_MSTATUS) ? mstatus_r :
                       (csr_addr == CSR_MTVEC)   ? mtvec_r :
                       (csr_addr == CSR_MEPC)    ? mepc_r :
                       (csr_addr == CSR_MCAUSE)  ? mcause_r :
                                                   32'd0;

    // ---- write value -------------------------------------------------------
    // csrrw always writes; csrrs/csrrc with rs1 = x0 are pure reads.
    wire csr_write = csr_en &&
                     ((csr_funct3 == 3'b001) ||
                      (((csr_funct3 == 3'b010) || (csr_funct3 == 3'b011)) &&
                       !csr_rs1_zero));
    wire [31:0] csr_new_raw = (csr_funct3 == 3'b001) ? csr_rs1_data :
                              (csr_funct3 == 3'b010) ? (csr_rdata | csr_rs1_data) :
                                                       (csr_rdata & ~csr_rs1_data);
    // Per-CSR write masks: mstatus keeps MIE/MPIE only, mtvec and
    // mepc are 4-byte aligned, mcause is fully writable.
    wire [31:0] csr_new = (csr_addr == CSR_MSTATUS) ? (csr_new_raw & 32'h0000_0088) :
                          (csr_addr == CSR_MTVEC)   ? (csr_new_raw & 32'hFFFF_FFFC) :
                          (csr_addr == CSR_MEPC)    ? (csr_new_raw & 32'hFFFF_FFFC) :
                                                      csr_new_raw;

    // Effective values including a same-cycle MEM CSR write, for an
    // mret resolving in EX behind that write (program order: the
    // write is older, so mret must observe it).
    assign mepc_eff = (csr_write && (csr_addr == CSR_MEPC)) ? csr_new
                                                            : mepc_r;
    wire [31:0] mstatus_eff =
        (csr_write && (csr_addr == CSR_MSTATUS)) ? csr_new : mstatus_r;

    // ---- state -------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            mstatus_r <= 32'd0; // MIE = 0: no trap until software opts in
            mtvec_r   <= 32'd0;
            mepc_r    <= 32'd0;
            mcause_r  <= 32'd0;
        end else begin
            // CSR instruction write (MEM). Unknown addresses match
            // no case arm and are ignored.
            if (csr_write) begin
                case (csr_addr)
                    CSR_MSTATUS: mstatus_r <= csr_new;
                    CSR_MTVEC:   mtvec_r   <= csr_new;
                    CSR_MEPC:    mepc_r    <= csr_new;
                    CSR_MCAUSE:  mcause_r  <= csr_new;
                    default: ;
                endcase
            end
            // Trap entry. The top level defers this while a CSR
            // instruction is in MEM, so it never races the write
            // above; MPIE/MIE here read the settled mstatus.
            if (trap_take) begin
                mepc_r         <= trap_pc;
                mcause_r       <= 32'h8000_000B; // external interrupt
                mstatus_r[7]   <= mstatus_r[3];  // MPIE <- MIE
                mstatus_r[3]   <= 1'b0;          // MIE  <- 0
            end
            // mret: restore MIE from MPIE (the effective value, in
            // case a csrw mstatus is in MEM this same cycle) and
            // set MPIE, per the privileged spec. The top level
            // gates mret_take off while trap_take is high, so the
            // two transforms never fight over mstatus.
            if (mret_take) begin
                mstatus_r <= {24'd0, 1'b1, 3'd0, mstatus_eff[7], 3'd0};
            end
        end
    end

endmodule
