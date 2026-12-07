//=============================================================================
// pipeline_regs_tb.v — Self-checking testbench for the pipeline registers
// RV32I pipelined SoC.
//
// Every case checks the register outputs against expected values. Any
// mismatch prints FAIL and is counted; at the end a summary is printed and
// the simulation exits non-zero ($fatal) if anything failed.
//
// Covered: reset to bubble, normal advance, stall holds the value, flush
// clears to bubble, and back-to-back instructions overwrite cleanly.
//
// Run with Icarus Verilog:
//   iverilog -o sim/pipeline_regs_tb.vvp rtl/pipeline_regs.v tb/pipeline_regs_tb.v
//   vvp sim/pipeline_regs_tb.vvp
//=============================================================================

`timescale 1ns / 1ps

module pipeline_regs_tb;

    reg         clk = 0;
    reg         rst;
    reg         stall;
    reg         flush;

    integer errors = 0;
    integer total  = 0;

    // ---- IF/ID signals ----------------------------------------------------
    reg  [31:0] if_instr_in, if_pc_in, if_pc4_in;
    wire [31:0] if_instr_out, if_pc_out, if_pc4_out;

    if_id_reg if_id (
        .clk(clk), .rst(rst), .stall(stall), .flush(flush),
        .instr_in(if_instr_in), .pc_in(if_pc_in), .pc_plus4_in(if_pc4_in),
        .instr_out(if_instr_out), .pc_out(if_pc_out), .pc_plus4_out(if_pc4_out)
    );

    // ---- ID/EX signals ----------------------------------------------------
    reg         id_reg_write, id_mem_write, id_mem_read, id_alu_src;
    reg         id_alu_a_pc, id_branch, id_jump;
    reg         id_is_mmat;
    reg  [1:0]  id_result_src;
    reg  [3:0]  id_alu_ctrl;
    reg  [2:0]  id_funct3_in;
    reg  [31:0] id_rd1_in, id_rd2_in, id_imm_in, id_pc_in, id_pc4_in;
    reg  [4:0]  id_rs1_in, id_rs2_in, id_rd_in;
    wire        id_reg_write_o, id_mem_write_o, id_mem_read_o, id_alu_src_o;
    wire        id_alu_a_pc_o, id_branch_o, id_jump_o;
    wire        id_is_mmat_o;
    wire [1:0]  id_result_src_o;
    wire [3:0]  id_alu_ctrl_o;
    wire [2:0]  id_funct3_o;
    wire [31:0] id_rd1_o, id_rd2_o, id_imm_o, id_pc_o, id_pc4_o;
    wire [4:0]  id_rs1_o, id_rs2_o, id_rd_o;

    id_ex_reg id_ex (
        .clk(clk), .rst(rst), .stall(stall), .flush(flush),
        .reg_write_in(id_reg_write), .mem_write_in(id_mem_write),
        .mem_read_in(id_mem_read), .alu_src_in(id_alu_src),
        .alu_a_pc_in(id_alu_a_pc), .branch_in(id_branch), .jump_in(id_jump),
        .result_src_in(id_result_src), .alu_ctrl_in(id_alu_ctrl),
        .funct3_in(id_funct3_in),
        .is_mmat_in(id_is_mmat),
        .read_data1_in(id_rd1_in), .read_data2_in(id_rd2_in),
        .imm_in(id_imm_in), .rs1_in(id_rs1_in), .rs2_in(id_rs2_in),
        .rd_in(id_rd_in), .pc_in(id_pc_in), .pc_plus4_in(id_pc4_in),
        .reg_write_out(id_reg_write_o), .mem_write_out(id_mem_write_o),
        .mem_read_out(id_mem_read_o), .alu_src_out(id_alu_src_o),
        .alu_a_pc_out(id_alu_a_pc_o), .branch_out(id_branch_o),
        .jump_out(id_jump_o), .result_src_out(id_result_src_o),
        .alu_ctrl_out(id_alu_ctrl_o), .funct3_out(id_funct3_o),
        .is_mmat_out(id_is_mmat_o),
        .read_data1_out(id_rd1_o), .read_data2_out(id_rd2_o),
        .imm_out(id_imm_o), .rs1_out(id_rs1_o), .rs2_out(id_rs2_o),
        .rd_out(id_rd_o), .pc_out(id_pc_o), .pc_plus4_out(id_pc4_o)
    );

    // ---- EX/MEM signals ---------------------------------------------------
    reg         ex_reg_write, ex_mem_write, ex_mem_read;
    reg         ex_is_mmat;
    reg  [1:0]  ex_result_src;
    reg  [31:0] ex_alu_in, ex_wd_in, ex_pc4_in, ex_imm_in;
    reg  [2:0]  ex_funct3_in;
    reg  [4:0]  ex_rd_in;
    wire        ex_reg_write_o, ex_mem_write_o, ex_mem_read_o;
    wire        ex_is_mmat_o;
    wire [1:0]  ex_result_src_o;
    wire [31:0] ex_alu_o, ex_wd_o, ex_pc4_o, ex_imm_o;
    wire [2:0]  ex_funct3_o;
    wire [4:0]  ex_rd_o;

    ex_mem_reg ex_mem (
        .clk(clk), .rst(rst), .stall(stall), .flush(flush),
        .reg_write_in(ex_reg_write), .mem_write_in(ex_mem_write),
        .mem_read_in(ex_mem_read), .result_src_in(ex_result_src),
        .is_mmat_in(ex_is_mmat),
        .alu_result_in(ex_alu_in), .write_data_in(ex_wd_in),
        .funct3_in(ex_funct3_in), .imm_in(ex_imm_in),
        .rd_in(ex_rd_in), .pc_plus4_in(ex_pc4_in),
        .reg_write_out(ex_reg_write_o), .mem_write_out(ex_mem_write_o),
        .mem_read_out(ex_mem_read_o), .result_src_out(ex_result_src_o),
        .is_mmat_out(ex_is_mmat_o),
        .alu_result_out(ex_alu_o), .write_data_out(ex_wd_o),
        .funct3_out(ex_funct3_o), .imm_out(ex_imm_o),
        .rd_out(ex_rd_o), .pc_plus4_out(ex_pc4_o)
    );

    // ---- MEM/WB signals ---------------------------------------------------
    reg         wb_reg_write;
    reg         wb_is_mmat, wb_mmat_status;
    reg  [1:0]  wb_result_src;
    reg  [31:0] wb_rdata_in, wb_alu_in, wb_pc4_in, wb_imm_in;
    reg  [4:0]  wb_rd_in;
    wire        wb_reg_write_o;
    wire        wb_is_mmat_o, wb_mmat_status_o;
    wire [1:0]  wb_result_src_o;
    wire [31:0] wb_rdata_o, wb_alu_o, wb_pc4_o, wb_imm_o;
    wire [4:0]  wb_rd_o;

    mem_wb_reg mem_wb (
        .clk(clk), .rst(rst), .stall(stall), .flush(flush),
        .reg_write_in(wb_reg_write), .result_src_in(wb_result_src),
        .is_mmat_in(wb_is_mmat), .mmat_status_in(wb_mmat_status),
        .read_data_in(wb_rdata_in), .alu_result_in(wb_alu_in),
        .imm_in(wb_imm_in),
        .rd_in(wb_rd_in), .pc_plus4_in(wb_pc4_in),
        .reg_write_out(wb_reg_write_o), .result_src_out(wb_result_src_o),
        .is_mmat_out(wb_is_mmat_o), .mmat_status_out(wb_mmat_status_o),
        .read_data_out(wb_rdata_o), .alu_result_out(wb_alu_o),
        .imm_out(wb_imm_o), .rd_out(wb_rd_o), .pc_plus4_out(wb_pc4_o)
    );

    // 10 ns clock.
    always #5 clk = ~clk;

    // ---- check tasks ------------------------------------------------------
    task check_if_id;
        input [31:0] exp_instr, exp_pc, exp_pc4;
        input [8*48-1:0] tname;
        begin
            total = total + 1;
            if (if_instr_out !== exp_instr || if_pc_out !== exp_pc ||
                if_pc4_out !== exp_pc4) begin
                errors = errors + 1;
                $display("FAIL IF/ID %0s: got instr=%h pc=%h pc4=%h, want instr=%h pc=%h pc4=%h",
                         tname, if_instr_out, if_pc_out, if_pc4_out,
                         exp_instr, exp_pc, exp_pc4);
            end else begin
                $display("PASS IF/ID %0s", tname);
            end
        end
    endtask

    task check_id_ex;
        input exp_rw, exp_mw, exp_mr, exp_asrc, exp_apc, exp_br, exp_j;
        input [1:0] exp_rsrc;
        input [3:0] exp_actrl;
        input [2:0] exp_f3;
        input [31:0] exp_rd1, exp_rd2, exp_imm, exp_pc, exp_pc4;
        input [4:0] exp_rs1, exp_rs2, exp_rd;
        input [8*48-1:0] tname;
        begin
            total = total + 1;
            if (id_reg_write_o !== exp_rw || id_mem_write_o !== exp_mw ||
                id_mem_read_o !== exp_mr || id_alu_src_o !== exp_asrc ||
                id_alu_a_pc_o !== exp_apc || id_branch_o !== exp_br ||
                id_jump_o !== exp_j || id_result_src_o !== exp_rsrc ||
                id_alu_ctrl_o !== exp_actrl || id_funct3_o !== exp_f3 ||
                id_rd1_o !== exp_rd1 ||
                id_rd2_o !== exp_rd2 || id_imm_o !== exp_imm ||
                id_rs1_o !== exp_rs1 || id_rs2_o !== exp_rs2 ||
                id_rd_o !== exp_rd || id_pc_o !== exp_pc ||
                id_pc4_o !== exp_pc4) begin
                errors = errors + 1;
                $display("FAIL ID/EX %0s", tname);
                $display("  got  rw=%b mw=%b mr=%b asrc=%b apc=%b br=%b j=%b rsrc=%b actrl=%b f3=%b",
                         id_reg_write_o, id_mem_write_o, id_mem_read_o,
                         id_alu_src_o, id_alu_a_pc_o, id_branch_o, id_jump_o,
                         id_result_src_o, id_alu_ctrl_o, id_funct3_o);
                $display("  got  rd1=%h rd2=%h imm=%h rs1=%0d rs2=%0d rd=%0d pc=%h pc4=%h",
                         id_rd1_o, id_rd2_o, id_imm_o,
                         id_rs1_o, id_rs2_o, id_rd_o, id_pc_o, id_pc4_o);
            end else begin
                $display("PASS ID/EX %0s", tname);
            end
        end
    endtask

    task check_ex_mem;
        input exp_rw, exp_mw, exp_mr;
        input [1:0] exp_rsrc;
        input [31:0] exp_alu, exp_wd, exp_pc4, exp_imm;
        input [2:0] exp_f3;
        input [4:0] exp_rd;
        input [8*48-1:0] tname;
        begin
            total = total + 1;
            if (ex_reg_write_o !== exp_rw || ex_mem_write_o !== exp_mw ||
                ex_mem_read_o !== exp_mr || ex_result_src_o !== exp_rsrc ||
                ex_alu_o !== exp_alu || ex_wd_o !== exp_wd ||
                ex_funct3_o !== exp_f3 || ex_imm_o !== exp_imm ||
                ex_rd_o !== exp_rd || ex_pc4_o !== exp_pc4) begin
                errors = errors + 1;
                $display("FAIL EX/MEM %0s: got rw=%b mw=%b mr=%b rsrc=%b alu=%h wd=%h f3=%b imm=%h rd=%0d pc4=%h",
                         tname, ex_reg_write_o, ex_mem_write_o, ex_mem_read_o,
                         ex_result_src_o, ex_alu_o, ex_wd_o, ex_funct3_o,
                         ex_imm_o, ex_rd_o, ex_pc4_o);
            end else begin
                $display("PASS EX/MEM %0s", tname);
            end
        end
    endtask

    task check_mem_wb;
        input exp_rw;
        input [1:0] exp_rsrc;
        input [31:0] exp_rdata, exp_alu, exp_pc4, exp_imm;
        input [4:0] exp_rd;
        input [8*48-1:0] tname;
        begin
            total = total + 1;
            if (wb_reg_write_o !== exp_rw || wb_result_src_o !== exp_rsrc ||
                wb_rdata_o !== exp_rdata || wb_alu_o !== exp_alu ||
                wb_imm_o !== exp_imm ||
                wb_rd_o !== exp_rd || wb_pc4_o !== exp_pc4) begin
                errors = errors + 1;
                $display("FAIL MEM/WB %0s: got rw=%b rsrc=%b rdata=%h alu=%h imm=%h rd=%0d pc4=%h",
                         tname, wb_reg_write_o, wb_result_src_o,
                         wb_rdata_o, wb_alu_o, wb_imm_o, wb_rd_o, wb_pc4_o);
            end else begin
                $display("PASS MEM/WB %0s", tname);
            end
        end
    endtask

    // Drive all inputs to a known idle value.
    task drive_idle;
        begin
            if_instr_in = 32'd0; if_pc_in = 32'd0; if_pc4_in = 32'd0;
            id_reg_write = 0; id_mem_write = 0; id_mem_read = 0;
            id_alu_src = 0; id_alu_a_pc = 0; id_branch = 0; id_jump = 0;
            id_is_mmat = 0;
            id_result_src = 0; id_alu_ctrl = 0; id_funct3_in = 0;
            id_rd1_in = 0; id_rd2_in = 0; id_imm_in = 0;
            id_rs1_in = 0; id_rs2_in = 0; id_rd_in = 0;
            id_pc_in = 0; id_pc4_in = 0;
            ex_reg_write = 0; ex_mem_write = 0; ex_mem_read = 0;
            ex_is_mmat = 0;
            ex_result_src = 0; ex_alu_in = 0; ex_wd_in = 0;
            ex_funct3_in = 0; ex_imm_in = 0;
            ex_rd_in = 0; ex_pc4_in = 0;
            wb_reg_write = 0; wb_result_src = 0;
            wb_is_mmat = 0; wb_mmat_status = 0;
            wb_rdata_in = 0; wb_alu_in = 0; wb_imm_in = 0;
            wb_rd_in = 0; wb_pc4_in = 0;
        end
    endtask

    // ---- stimulus ---------------------------------------------------------
    initial begin
        rst = 1; stall = 0; flush = 0;
        drive_idle();

        // Reset: every register comes out as a bubble.
        @(posedge clk); #1;
        check_if_id(32'h00000013, 32'd0, 32'd0, "reset clears to NOP");
        check_id_ex(0,0,0,0,0,0,0, 2'b00, 4'b0000, 3'b000,
                    32'd0, 32'd0, 32'd0, 32'd0, 32'd0,
                    5'd0, 5'd0, 5'd0, "reset clears control and data");
        check_ex_mem(0,0,0, 2'b00, 32'd0, 32'd0, 32'd0, 32'd0, 3'b000, 5'd0, "reset clears");
        check_mem_wb(0, 2'b00, 32'd0, 32'd0, 32'd0, 32'd0, 5'd0, "reset clears");

        rst = 0;

        // IF/ID: advance one instruction (ADD x5, x1, x2).
        if_instr_in = 32'h002082B3; if_pc_in = 32'h100; if_pc4_in = 32'h104;
        @(posedge clk); #1;
        check_if_id(32'h002082B3, 32'h100, 32'h104, "advance latches instruction");

        // IF/ID: stall holds the old instruction while inputs change.
        if_instr_in = 32'h004100B3; if_pc_in = 32'h104; if_pc4_in = 32'h108;
        stall = 1;
        @(posedge clk); #1;
        check_if_id(32'h002082B3, 32'h100, 32'h104, "stall holds old instruction");
        stall = 0;
        @(posedge clk); #1;
        check_if_id(32'h004100B3, 32'h104, 32'h108, "stall release latches new instruction");

        // IF/ID: back-to-back advance overwrites cleanly.
        if_instr_in = 32'h0062A233; if_pc_in = 32'h108; if_pc4_in = 32'h10C;
        @(posedge clk); #1;
        check_if_id(32'h0062A233, 32'h108, 32'h10C, "next instruction overwrites");

        // IF/ID: flush turns it into a NOP bubble.
        flush = 1;
        @(posedge clk); #1;
        check_if_id(32'h00000013, 32'd0, 32'd0, "flush clears to NOP");
        flush = 0;

        // ID/EX: advance one decoded ADD (rd x5, rs1 x1 = 7, rs2 x2 = 5).
        // funct3 = 000 (ADD) is carried through for the branch compare.
        id_reg_write = 1; id_mem_write = 0; id_mem_read = 0;
        id_alu_src = 0; id_alu_a_pc = 0; id_branch = 0; id_jump = 0;
        id_result_src = 2'b00; id_alu_ctrl = 4'b0000; // ADD
        id_funct3_in = 3'b000;
        id_rd1_in = 32'd7; id_rd2_in = 32'd5; id_imm_in = 32'd0;
        id_rs1_in = 5'd1; id_rs2_in = 5'd2; id_rd_in = 5'd5;
        id_pc_in = 32'h100; id_pc4_in = 32'h104;
        @(posedge clk); #1;
        check_id_ex(1,0,0,0,0,0,0, 2'b00, 4'b0000, 3'b000,
                    32'd7, 32'd5, 32'd0, 32'h100, 32'h104,
                    5'd1, 5'd2, 5'd5, "advance latches control and data");

        // ID/EX: stall holds while inputs change to a load.
        // funct3 = 010 (LW) is carried for the load size in MEM.
        id_reg_write = 1; id_mem_write = 0; id_mem_read = 1;
        id_alu_src = 1; id_alu_ctrl = 4'b0000;
        id_funct3_in = 3'b010;
        id_rd1_in = 32'd100; id_imm_in = 32'd8; id_rd_in = 5'd6;
        stall = 1;
        @(posedge clk); #1;
        check_id_ex(1,0,0,0,0,0,0, 2'b00, 4'b0000, 3'b000,
                    32'd7, 32'd5, 32'd0, 32'h100, 32'h104,
                    5'd1, 5'd2, 5'd5, "stall holds decoded instruction");
        stall = 0;
        @(posedge clk); #1;
        check_id_ex(1,0,1,1,0,0,0, 2'b00, 4'b0000, 3'b010,
                    32'd100, 32'd5, 32'd8, 32'h100, 32'h104,
                    5'd1, 5'd2, 5'd6, "stall release latches load");

        // ID/EX: flush turns it into a bubble (no register write).
        flush = 1;
        @(posedge clk); #1;
        check_id_ex(0,0,0,0,0,0,0, 2'b00, 4'b0000, 3'b000,
                    32'd0, 32'd0, 32'd0, 32'd0, 32'd0,
                    5'd0, 5'd0, 5'd0, "flush clears to bubble");
        flush = 0;

        // EX/MEM: advance an ALU result (7 + 5 = 12, rd x5).
        // funct3 = 000, imm = 0x12345000 (an LUI immediate in flight).
        ex_reg_write = 1; ex_mem_write = 0; ex_mem_read = 0;
        ex_result_src = 2'b00; ex_alu_in = 32'd12; ex_wd_in = 32'd5;
        ex_funct3_in = 3'b000; ex_imm_in = 32'h12345000;
        ex_rd_in = 5'd5; ex_pc4_in = 32'h104;
        @(posedge clk); #1;
        check_ex_mem(1,0,0, 2'b00, 32'd12, 32'd5, 32'h104, 32'h12345000,
                     3'b000, 5'd5, "advance latches ALU result");

        // EX/MEM: stall holds while inputs change to a store.
        ex_reg_write = 0; ex_mem_write = 1; ex_alu_in = 32'd200;
        ex_wd_in = 32'd99; ex_rd_in = 5'd0;
        ex_funct3_in = 3'b010; ex_imm_in = 32'h0;
        stall = 1;
        @(posedge clk); #1;
        check_ex_mem(1,0,0, 2'b00, 32'd12, 32'd5, 32'h104, 32'h12345000,
                     3'b000, 5'd5, "stall holds ALU result");
        stall = 0;
        @(posedge clk); #1;
        check_ex_mem(0,1,0, 2'b00, 32'd200, 32'd99, 32'h104, 32'h0,
                     3'b010, 5'd0, "stall release latches store");

        // EX/MEM: flush clears.
        flush = 1;
        @(posedge clk); #1;
        check_ex_mem(0,0,0, 2'b00, 32'd0, 32'd0, 32'd0, 32'd0,
                     3'b000, 5'd0, "flush clears");
        flush = 0;

        // MEM/WB: advance a loaded value (rd x6 = 0xDEADBEEF).
        // imm = 0x12345000 rides along for an LUI in flight.
        wb_reg_write = 1; wb_result_src = 2'b01;
        wb_rdata_in = 32'hDEADBEEF; wb_alu_in = 32'd108;
        wb_imm_in = 32'h12345000;
        wb_rd_in = 5'd6; wb_pc4_in = 32'h108;
        @(posedge clk); #1;
        check_mem_wb(1, 2'b01, 32'hDEADBEEF, 32'd108, 32'h108, 32'h12345000,
                     5'd6, "advance latches loaded value");

        // MEM/WB: stall holds while inputs change.
        wb_reg_write = 1; wb_result_src = 2'b00;
        wb_rdata_in = 32'd0; wb_alu_in = 32'd12; wb_rd_in = 5'd5;
        wb_imm_in = 32'h0;
        stall = 1;
        @(posedge clk); #1;
        check_mem_wb(1, 2'b01, 32'hDEADBEEF, 32'd108, 32'h108, 32'h12345000,
                     5'd6, "stall holds loaded value");
        stall = 0;
        @(posedge clk); #1;
        check_mem_wb(1, 2'b00, 32'd0, 32'd12, 32'h108, 32'h0,
                     5'd5, "stall release latches ALU result");

        // MEM/WB: flush clears.
        flush = 1;
        @(posedge clk); #1;
        check_mem_wb(0, 2'b00, 32'd0, 32'd0, 32'd0, 32'd0, 5'd0,
                     "flush clears");
        flush = 0;

        // is_mmat rides ID/EX -> EX/MEM -> MEM/WB, and mmat_status
        // rides MEM/WB only (Day 6). Drive all three with the bit set.
        id_is_mmat = 1; ex_is_mmat = 1;
        wb_is_mmat = 1; wb_mmat_status = 1;
        @(posedge clk); #1;
        total = total + 1;
        if (id_is_mmat_o !== 1'b1 || ex_is_mmat_o !== 1'b1 ||
            wb_is_mmat_o !== 1'b1 || wb_mmat_status_o !== 1'b1) begin
            errors = errors + 1;
            $display("FAIL is_mmat/status: got id=%b ex=%b wb=%b status=%b, want 1 1 1 1",
                     id_is_mmat_o, ex_is_mmat_o, wb_is_mmat_o,
                     wb_mmat_status_o);
        end else begin
            $display("PASS is_mmat/status ride through all three registers");
        end

        // Flush clears the mmat bits too (a flushed mmat must not
        // launch anything or write a status back).
        flush = 1;
        @(posedge clk); #1;
        total = total + 1;
        if (id_is_mmat_o !== 1'b0 || ex_is_mmat_o !== 1'b0 ||
            wb_is_mmat_o !== 1'b0 || wb_mmat_status_o !== 1'b0) begin
            errors = errors + 1;
            $display("FAIL is_mmat/status flush: got id=%b ex=%b wb=%b status=%b, want 0 0 0 0",
                     id_is_mmat_o, ex_is_mmat_o, wb_is_mmat_o,
                     wb_mmat_status_o);
        end else begin
            $display("PASS is_mmat/status flush clears to 0");
        end
        flush = 0;

        // ---- summary -------------------------------------------------------
        $display("--------------------------------------------------");
        $display("PIPELINE REGS TEST SUMMARY: %0d/%0d passed", total - errors, total);
        if (errors == 0) begin
            $display("ALL TESTS PASSED");
            $finish;
        end else begin
            $display("%0d TEST(S) FAILED", errors);
            $fatal(1, "pipeline regs testbench failed");
        end
    end

endmodule
