//=============================================================================
// pipeline_regs.v — Pipeline registers for the 5-stage pipelined RV32I SoC
// RV32I pipelined SoC (Vedas Rasmal, GHRCEM Pune)
//
// The four registers that split the single-cycle datapath into pipeline
// stages (Harris & Harris structure):
//
//   IF/ID  : fetched instruction + PC + PC+4
//   ID/EX  : decoded control + register-file outputs + immediate + addresses
//            + funct3 (branch compare in EX, load/store size in MEM)
//   EX/MEM : ALU result + store data + destination + control + funct3 + imm
//            (imm reaches WB so LUI can write it back) + is_mmat (the
//            custom matmul launch bit, carried so MEM knows to launch)
//   MEM/WB : loaded data + ALU result + destination + control + imm
//            + is_mmat + mmat_status (the launch status MEM decided:
//            0 = launched and completed, 1 = ignored, unit was busy)
//            + is_csr + csr_rdata (Day 20: the old CSR value a
//            csrrw/csrrs/csrrc read in MEM, on its way to rd)
//
// Day 20 also adds a valid bit to IF/ID and ID/EX: trap entry needs
// the PC of the oldest instruction it kills, and a bubble's PC field
// is 0, so without valid the top level cannot tell a real instruction
// at address 0 from a bubble. EX/MEM and MEM/WB need no valid bit:
// instructions there always complete, trap or not. The CSR fields
// (is_csr / is_mret / csr_addr, then the forwarded operand) ride the
// same path is_mmat took on Day 6.
//
// Every register has the same control discipline:
//   rst   (synchronous, active high) : outputs return to the bubble value
//   stall (1)                        : outputs hold their current value
//                                      (load-use stall, cache miss)
//   flush (1)                        : outputs return to the bubble value
//                                      (taken branch / jump in an earlier stage)
//
// Bubble values: IF/ID carries the NOP instruction 0x00000013 (ADDI x0,x0,0)
// with PC 0; the other three clear every control bit to 0, which makes the
// instruction do nothing as it flows down the pipe (no register write, no
// memory write, no branch).
//
// Run the testbench with Icarus Verilog:
//   iverilog -o sim/pipeline_regs_tb.vvp rtl/pipeline_regs.v tb/pipeline_regs_tb.v
//   vvp sim/pipeline_regs_tb.vvp
//=============================================================================

`timescale 1ns / 1ps

// IF/ID: instruction fetch to instruction decode.
module if_id_reg (
    input  wire        clk,
    input  wire        rst,        // synchronous reset, active high
    input  wire        stall,      // 1 = hold current outputs
    input  wire        flush,      // 1 = clear to bubble (NOP)
    input  wire [31:0] instr_in,  // fetched instruction
    input  wire [31:0] pc_in,     // PC of the fetched instruction
    input  wire [31:0] pc_plus4_in,
    input  wire        valid_in,   // 1 = a real fetched instruction
    output reg         valid_out,  // 0 = bubble (Day 20, trap entry)
    output reg  [31:0] instr_out,
    output reg  [31:0] pc_out,
    output reg  [31:0] pc_plus4_out
);
    always @(posedge clk) begin
        if (rst || flush) begin
            valid_out    <= 1'b0;
            instr_out    <= 32'h00000013; // NOP: ADDI x0, x0, 0
            pc_out       <= 32'd0;
            pc_plus4_out <= 32'd0;
        end else if (!stall) begin
            valid_out    <= valid_in;
            instr_out    <= instr_in;
            pc_out       <= pc_in;
            pc_plus4_out <= pc_plus4_in;
        end
        // stall: hold current outputs (no assignment)
    end
endmodule

// ID/EX: instruction decode to execute.
module id_ex_reg (
    input  wire        clk,
    input  wire        rst,
    input  wire        stall,
    input  wire        flush,      // 1 = turn this instruction into a bubble
    // control signals from the control unit
    input  wire        reg_write_in,
    input  wire        mem_write_in,
    input  wire        mem_read_in,
    input  wire        alu_src_in,
    input  wire        alu_a_pc_in,
    input  wire        branch_in,
    input  wire        jump_in,
    input  wire [1:0]  result_src_in,
    input  wire [3:0]  alu_ctrl_in,
    input  wire [2:0]  funct3_in, // carried to EX (branch compare) and
                                  // on to MEM (load/store size in data_mem)
    input  wire        is_mmat_in, // custom matmul launch (Day 6)
    input  wire        is_csr_in,  // csrrw/csrrs/csrrc (Day 20)
    input  wire        is_mret_in, // mret, decoded in ID (Day 20)
    input  wire [11:0] csr_addr_in,// CSR address, instr[31:20]
    input  wire        valid_in,   // 1 = real instruction, 0 = bubble
    // datapath values
    input  wire [31:0] read_data1_in,
    input  wire [31:0] read_data2_in,
    input  wire [31:0] imm_in,
    input  wire [4:0]  rs1_in,
    input  wire [4:0]  rs2_in,
    input  wire [4:0]  rd_in,
    input  wire [31:0] pc_in,
    input  wire [31:0] pc_plus4_in,
    output reg         reg_write_out,
    output reg         mem_write_out,
    output reg         mem_read_out,
    output reg         alu_src_out,
    output reg         alu_a_pc_out,
    output reg         branch_out,
    output reg         jump_out,
    output reg  [1:0]  result_src_out,
    output reg  [3:0]  alu_ctrl_out,
    output reg  [2:0]  funct3_out,
    output reg         is_mmat_out,
    output reg         is_csr_out,
    output reg         is_mret_out,
    output reg  [11:0] csr_addr_out,
    output reg         valid_out,
    output reg  [31:0] read_data1_out,
    output reg  [31:0] read_data2_out,
    output reg  [31:0] imm_out,
    output reg  [4:0]  rs1_out,
    output reg  [4:0]  rs2_out,
    output reg  [4:0]  rd_out,
    output reg  [31:0] pc_out,
    output reg  [31:0] pc_plus4_out
);
    always @(posedge clk) begin
        if (rst || flush) begin
            reg_write_out  <= 1'b0;
            mem_write_out  <= 1'b0;
            mem_read_out   <= 1'b0;
            alu_src_out    <= 1'b0;
            alu_a_pc_out   <= 1'b0;
            branch_out     <= 1'b0;
            jump_out       <= 1'b0;
            result_src_out <= 2'b00;
            alu_ctrl_out   <= 4'b0000;
            funct3_out     <= 3'b000;
            is_mmat_out    <= 1'b0;
            is_csr_out     <= 1'b0;
            is_mret_out    <= 1'b0;
            csr_addr_out   <= 12'd0;
            valid_out      <= 1'b0;
            read_data1_out <= 32'd0;
            read_data2_out <= 32'd0;
            imm_out        <= 32'd0;
            rs1_out        <= 5'd0;
            rs2_out        <= 5'd0;
            rd_out         <= 5'd0;
            pc_out         <= 32'd0;
            pc_plus4_out   <= 32'd0;
        end else if (!stall) begin
            reg_write_out  <= reg_write_in;
            mem_write_out  <= mem_write_in;
            mem_read_out   <= mem_read_in;
            alu_src_out    <= alu_src_in;
            alu_a_pc_out   <= alu_a_pc_in;
            branch_out     <= branch_in;
            jump_out       <= jump_in;
            result_src_out <= result_src_in;
            alu_ctrl_out   <= alu_ctrl_in;
            funct3_out     <= funct3_in;
            is_mmat_out    <= is_mmat_in;
            is_csr_out     <= is_csr_in;
            is_mret_out    <= is_mret_in;
            csr_addr_out   <= csr_addr_in;
            valid_out      <= valid_in;
            read_data1_out <= read_data1_in;
            read_data2_out <= read_data2_in;
            imm_out        <= imm_in;
            rs1_out        <= rs1_in;
            rs2_out        <= rs2_in;
            rd_out         <= rd_in;
            pc_out         <= pc_in;
            pc_plus4_out   <= pc_plus4_in;
        end
    end
endmodule

// EX/MEM: execute to memory access.
module ex_mem_reg (
    input  wire        clk,
    input  wire        rst,
    input  wire        stall,
    input  wire        flush,
    input  wire        reg_write_in,
    input  wire        mem_write_in,
    input  wire        mem_read_in,
    input  wire [1:0]  result_src_in,
    input  wire        is_mmat_in, // custom matmul launch (Day 6)
    input  wire        is_csr_in,  // CSR access executes in MEM (Day 20)
    input  wire [11:0] csr_addr_in,
    input  wire [31:0] csr_wdata_in, // forwarded rs1 operand
    input  wire        csr_rs1_zero_in, // rs1 = x0: rs/rc do not write
    input  wire [31:0] alu_result_in,
    input  wire [31:0] write_data_in, // store data (rs2 value)
    input  wire [2:0]  funct3_in,    // to MEM: load/store size in data_mem
    input  wire [31:0] imm_in,       // to WB: LUI writes back the immediate
    input  wire [4:0]  rd_in,
    input  wire [31:0] pc_plus4_in,
    output reg         reg_write_out,
    output reg         mem_write_out,
    output reg         mem_read_out,
    output reg  [1:0]  result_src_out,
    output reg         is_mmat_out,
    output reg         is_csr_out,
    output reg  [11:0] csr_addr_out,
    output reg  [31:0] csr_wdata_out,
    output reg         csr_rs1_zero_out,
    output reg  [31:0] alu_result_out,
    output reg  [31:0] write_data_out,
    output reg  [2:0]  funct3_out,
    output reg  [31:0] imm_out,
    output reg  [4:0]  rd_out,
    output reg  [31:0] pc_plus4_out
);
    always @(posedge clk) begin
        if (rst || flush) begin
            reg_write_out  <= 1'b0;
            mem_write_out  <= 1'b0;
            mem_read_out   <= 1'b0;
            result_src_out <= 2'b00;
            is_mmat_out    <= 1'b0;
            is_csr_out     <= 1'b0;
            csr_addr_out   <= 12'd0;
            csr_wdata_out  <= 32'd0;
            csr_rs1_zero_out <= 1'b0;
            alu_result_out <= 32'd0;
            write_data_out <= 32'd0;
            funct3_out     <= 3'b000;
            imm_out        <= 32'd0;
            rd_out         <= 5'd0;
            pc_plus4_out   <= 32'd0;
        end else if (!stall) begin
            reg_write_out  <= reg_write_in;
            mem_write_out  <= mem_write_in;
            mem_read_out   <= mem_read_in;
            result_src_out <= result_src_in;
            is_mmat_out    <= is_mmat_in;
            is_csr_out     <= is_csr_in;
            csr_addr_out   <= csr_addr_in;
            csr_wdata_out  <= csr_wdata_in;
            csr_rs1_zero_out <= csr_rs1_zero_in;
            alu_result_out <= alu_result_in;
            write_data_out <= write_data_in;
            funct3_out     <= funct3_in;
            imm_out        <= imm_in;
            rd_out         <= rd_in;
            pc_plus4_out   <= pc_plus4_in;
        end
    end
endmodule

// MEM/WB: memory access to write-back.
module mem_wb_reg (
    input  wire        clk,
    input  wire        rst,
    input  wire        stall,
    input  wire        flush,
    input  wire        reg_write_in,
    input  wire [1:0]  result_src_in,
    input  wire        is_mmat_in,    // custom matmul launch (Day 6)
    input  wire        mmat_status_in,// launch status from MEM:
                                      // 0 launched+done, 1 busy-ignored
    input  wire        is_csr_in,    // CSR access (Day 20)
    input  wire [31:0] csr_rdata_in, // old CSR value read in MEM
    input  wire [31:0] read_data_in,  // data loaded from memory
    input  wire [31:0] alu_result_in,
    input  wire [31:0] imm_in,        // LUI writes back the immediate
    input  wire [4:0]  rd_in,
    input  wire [31:0] pc_plus4_in,
    output reg         reg_write_out,
    output reg  [1:0]  result_src_out,
    output reg         is_mmat_out,
    output reg         mmat_status_out,
    output reg         is_csr_out,
    output reg  [31:0] csr_rdata_out,
    output reg  [31:0] read_data_out,
    output reg  [31:0] alu_result_out,
    output reg  [31:0] imm_out,
    output reg  [4:0]  rd_out,
    output reg  [31:0] pc_plus4_out
);
    always @(posedge clk) begin
        if (rst || flush) begin
            reg_write_out  <= 1'b0;
            result_src_out <= 2'b00;
            is_mmat_out    <= 1'b0;
            mmat_status_out <= 1'b0;
            is_csr_out     <= 1'b0;
            csr_rdata_out  <= 32'd0;
            read_data_out  <= 32'd0;
            alu_result_out <= 32'd0;
            imm_out        <= 32'd0;
            rd_out         <= 5'd0;
            pc_plus4_out   <= 32'd0;
        end else if (!stall) begin
            reg_write_out  <= reg_write_in;
            result_src_out <= result_src_in;
            is_mmat_out    <= is_mmat_in;
            mmat_status_out <= mmat_status_in;
            is_csr_out     <= is_csr_in;
            csr_rdata_out  <= csr_rdata_in;
            read_data_out  <= read_data_in;
            alu_result_out <= alu_result_in;
            imm_out        <= imm_in;
            rd_out         <= rd_in;
            pc_plus4_out   <= pc_plus4_in;
        end
    end
endmodule
