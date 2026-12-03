//=============================================================================
// hazard_forwarding.v — Forwarding unit + hazard (load-use stall) unit
// RV32I pipelined SoC (Vedas Rasmal, GHRCEM Pune)
//
// Two small combinational units that keep the 5-stage pipeline correct
// (Harris & Harris structure):
//
//   - forwarding_unit: when the instruction in EX reads a register that
//     a newer instruction ahead of it in the pipe is about to write,
//     the ALU/store-data input takes the fresh value from EX/MEM or
//     MEM/WB instead of the stale value latched in ID/EX. EX/MEM
//     (the newest producer) wins over MEM/WB; x0 is never forwarded.
//     Encoding: 2'b00 = ID/EX value, 2'b01 = EX/MEM value,
//               2'b10 = MEM/WB value.
//   - hazard_unit: a load-use stall. A load's data is not ready until
//     MEM, so when the instruction in ID needs the register a load in
//     EX is fetching, the pipe stalls for one cycle: the PC and IF/ID
//     hold, and a bubble is flushed into ID/EX. Forwarding cannot save
//     this case — the stall is the correct fix, not a shortcut.
//
// The forwarding value itself is NOT produced here: the top level builds
// each stage's write-back value from its result_src mux (ALU result /
// loaded data / PC+4 / immediate), so a load in MEM forwards its freshly
// read data, and a JAL/JALR/LUI forwards its PC+4 or immediate.
//=============================================================================

`timescale 1ns / 1ps

// Forwarding unit: which stage supplies ALU input A (rs1) and B (rs2).
module forwarding_unit (
    input  wire [4:0] rs1_ex,       // rs1 of the instruction in EX
    input  wire [4:0] rs2_ex,       // rs2 of the instruction in EX
    input  wire       reg_write_mem,// EX/MEM instruction writes a register
    input  wire [4:0] rd_mem,       // its destination
    input  wire       reg_write_wb, // MEM/WB instruction writes a register
    input  wire [4:0] rd_wb,        // its destination
    output reg  [1:0] forward_a,    // 00 ID/EX, 01 EX/MEM, 10 MEM/WB
    output reg  [1:0] forward_b
);
    always @(*) begin
        // Default: use the values latched in ID/EX.
        forward_a = 2'b00;
        forward_b = 2'b00;
        // Newest producer first: EX/MEM beats MEM/WB.
        if (reg_write_mem && (rd_mem != 5'd0) && (rd_mem == rs1_ex))
            forward_a = 2'b01;
        else if (reg_write_wb && (rd_wb != 5'd0) && (rd_wb == rs1_ex))
            forward_a = 2'b10;
        if (reg_write_mem && (rd_mem != 5'd0) && (rd_mem == rs2_ex))
            forward_b = 2'b01;
        else if (reg_write_wb && (rd_wb != 5'd0) && (rd_wb == rs2_ex))
            forward_b = 2'b10;
    end
endmodule

// Hazard unit: stall the pipe for one cycle on a load-use hazard.
module hazard_unit (
    input  wire       mem_read_ex,  // instruction in EX is a load
    input  wire [4:0] rd_ex,        // its destination
    input  wire       uses_rs1_id,  // instruction in ID reads rs1
    input  wire [4:0] rs1_id,
    input  wire       uses_rs2_id,  // instruction in ID reads rs2
    input  wire [4:0] rs2_id,
    output wire       stall         // 1 = hold PC + IF/ID, bubble ID/EX
);
    assign stall = mem_read_ex && (rd_ex != 5'd0) &&
                   ((uses_rs1_id && (rd_ex == rs1_id)) ||
                    (uses_rs2_id && (rd_ex == rs2_id)));
endmodule
