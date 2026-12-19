`timescale 1ns/1ps

// SAMBER v1.0: Uniform Pico-Style Gear 3 Scalar CPU Core ("Normal Stove")
//
// Full 21-instruction ISA (v0.3 13-op core + v0.5 extended ALU/branch/call/ret):
//   [31:28] opcode | [27:24] rd | [23:20] rs1 | [19:16] rs2 | [15:0] imm16
//
// v1.0 Silicon Optimization (zero architecture change):
//   - Register file stored as reset-free 1R/W distributed RAM (PicoRV32 style!)
//   - 1 single shared samber_alu32 instance (all arithmetic, shifts, addr, branches)
//   - Narrow hijack write ports (hijack_we0/1, waddr, wdata, add1) replace 528-wire bus
//   - Narrow 4-bit/32-bit debug/crystallizer read tap replaces 512-wire regs_flat

module samber_c1_stove #(
    parameter integer CORE_ID = 0,
    parameter integer PC_W    = 8,
    parameter integer BANK_W  = 10
) (
    input  wire              clk,
    input  wire              rst_n,

    // Control from external boot or C/2
    input  wire              start_en,
    input  wire [PC_W-1:0]   start_pc,
    input  wire              stall_in,
    input  wire              hijack_en,
    input  wire [PC_W-1:0]   hijack_pc,
    input  wire              hijack_we0,
    input  wire [3:0]        hijack_waddr0,
    input  wire [31:0]       hijack_wdata0,
    input  wire              hijack_we1,
    input  wire [3:0]        hijack_waddr1,
    input  wire [31:0]       hijack_wdata1,
    input  wire              hijack_add1,

    output reg               running,
    output reg               halted,
    output reg  [PC_W-1:0]   pc,
    output reg  [31:0]       retired_count,
    output reg               mem_err_flag,

    // Private IMEM fetch port
    output wire [PC_W-1:0]   imem_addr,
    input  wire [31:0]       imem_rdata,

    // Local DMEM Port A
    output wire              loc_en,
    output wire              loc_we,
    output wire [BANK_W-1:0] loc_addr,
    output wire [31:0]       loc_wdata,
    input  wire [31:0]       loc_rdata,

    // Remote 4x4 Memory Network port
    output reg               rem_req_valid,
    input  wire              rem_req_ready,
    output reg               rem_req_we,
    output reg  [BANK_W+1:0] rem_req_addr,
    output reg  [31:0]       rem_req_wdata,
    input  wire              rem_resp_valid,
    input  wire [31:0]       rem_resp_rdata,
    input  wire              rem_resp_err,

    // Passive retirement tap + narrow register read tap for C/2 Auto-Crystallizer
    output reg               ret_valid,
    output reg  [PC_W-1:0]   ret_pc,
    output reg  [31:0]       ret_inst,
    output reg               ret_branch_taken,
    output reg  [PC_W-1:0]   ret_branch_target,
    input  wire [3:0]        dbg_reg_addr,
    output wire [31:0]       dbg_reg_data
);

    localparam integer GADDR_W = BANK_W + 2;
    localparam [PC_W-1:0] PC_ONE  = {{(PC_W-1){1'b0}}, 1'b1};
    localparam [PC_W-1:0] PC_ZERO = {PC_W{1'b0}};

    localparam [3:0] OP_HALT    = 4'h0;
    localparam [3:0] OP_LOAD    = 4'h1;
    localparam [3:0] OP_STORE   = 4'h2;
    localparam [3:0] OP_ADD     = 4'h3;
    localparam [3:0] OP_SUB     = 4'h4;
    localparam [3:0] OP_MUL     = 4'h5;
    localparam [3:0] OP_XOR     = 4'h6;
    localparam [3:0] OP_ADDI    = 4'h7;
    localparam [3:0] OP_MULI    = 4'h8;
    localparam [3:0] OP_XORI    = 4'h9;
    localparam [3:0] OP_SHRI    = 4'hA;
    localparam [3:0] OP_SHLI    = 4'hB;
    localparam [3:0] OP_BLT     = 4'hC;
    localparam [3:0] OP_ALU_EXT = 4'hD; // imm16[3:0]: 0=AND,1=OR,2=SLT,3=SLL,4=SRA
    localparam [3:0] OP_BR_EXT  = 4'hE; // rd[2:0]: 0=BEQ,1=BNE,2=BGE
    localparam [3:0] OP_CTRL    = 4'hF; // imm16[15:14]: 00=JMP,01=CALL,10=RET

    localparam [3:0] ALU_PASS_A = 4'd0;
    localparam [3:0] ALU_ADD    = 4'd1;
    localparam [3:0] ALU_SUB    = 4'd2;
    localparam [3:0] ALU_XOR    = 4'd3;
    localparam [3:0] ALU_AND    = 4'd4;
    localparam [3:0] ALU_OR     = 4'd5;
    localparam [3:0] ALU_SRA    = 4'd6;
    localparam [3:0] ALU_SLL    = 4'd7;
    localparam [3:0] ALU_SLT    = 4'd8;

    localparam [2:0] ST_IDLE     = 3'd0;
    localparam [2:0] ST_EXEC     = 3'd1;
    localparam [2:0] ST_LOC_WAIT = 3'd2;
    localparam [2:0] ST_REM_REQ  = 3'd3;
    localparam [2:0] ST_REM_WAIT = 3'd4;
    localparam [2:0] ST_HALTED   = 3'd5;
    localparam [2:0] ST_MUL_WAIT = 3'd6;
    localparam [2:0] ST_HIJACK2  = 3'd7;

    localparam [1:0] MY_BANK = CORE_ID[1:0];

    reg [2:0]  state;

    // Reset-free register file so Yosys maps regs onto TRELLIS_DPR16X4 (like PicoRV32)
    reg [31:0] regs [0:15];
`ifndef SYNTHESIS
    integer ri;
    initial begin
        for (ri = 0; ri < 16; ri = ri + 1) regs[ri] = 32'd0;
    end
`endif

    // Latched fields for multi-cycle LOAD / STORE / MUL / HIJACK2
    reg [3:0]      lat_op;
    reg [3:0]      lat_rd;
    reg [PC_W-1:0] lat_pc;
    reg [31:0]     lat_inst;
    reg [31:0]     mul_a;
    reg [31:0]     mul_b;
    reg [3:0]      lat_hj_addr1;
    reg [31:0]     lat_hj_data1;
    reg            lat_hj_add1;

    assign imem_addr = pc;

    // Instruction decode
    wire [3:0]      op    = imem_rdata[31:28];
    wire [3:0]      rd    = imem_rdata[27:24];
    wire [3:0]      rs1   = imem_rdata[23:20];
    wire [3:0]      rs2   = imem_rdata[19:16];
    wire [15:0]     imm16 = imem_rdata[15:0];
    wire [31:0]     imm32 = {{16{imm16[15]}}, imm16};
    wire [PC_W-1:0] imm_pc    = imm16[PC_W-1:0];
    wire [PC_W-1:0] pc_plus1  = pc + PC_ONE;
    wire [PC_W-1:0] lpc_plus1 = lat_pc + PC_ONE;

    // Shared 2R/1W register file read ports (r0 hardwired to 0)
    wire [3:0]  rf_raddr_a = (state == ST_HIJACK2) ? lat_hj_addr1 :
                             ((state == ST_EXEC) && !stall_in) ? rs1 : dbg_reg_addr;
    wire [3:0]  rf_raddr_b = rs2;
    wire [31:0] rf_rdata_a = (rf_raddr_a == 4'd0) ? 32'd0 : regs[rf_raddr_a];
    wire [31:0] rf_rdata_b = (rf_raddr_b == 4'd0) ? 32'd0 : regs[rf_raddr_b];
    assign dbg_reg_data = rf_rdata_a;

    // Single shared uniform samber_alu32
    reg  [3:0]  alu_op;
    reg  [31:0] alu_a;
    reg  [31:0] alu_b;
    wire [31:0] alu_y;
    wire        alu_eq;
    wire        alu_lt;

    always @(*) begin
        alu_op = ALU_ADD;
        alu_a  = rf_rdata_a;
        alu_b  = rf_rdata_b;
        if (state == ST_HIJACK2) begin
            alu_op = lat_hj_add1 ? ALU_ADD : ALU_PASS_A;
            alu_a  = lat_hj_add1 ? rf_rdata_a : lat_hj_data1;
            alu_b  = lat_hj_data1;
        end else begin
            case (op)
                OP_LOAD,
                OP_STORE,
                OP_ADDI: begin alu_op = ALU_ADD; alu_b = imm32; end
                OP_ADD:  begin alu_op = ALU_ADD; alu_b = rf_rdata_b; end
                OP_SUB:  begin alu_op = ALU_SUB; alu_b = rf_rdata_b; end
                OP_XOR:  begin alu_op = ALU_XOR; alu_b = rf_rdata_b; end
                OP_XORI: begin alu_op = ALU_XOR; alu_b = imm32; end
                OP_SHRI: begin alu_op = ALU_SRA; alu_b = {27'd0, imm16[4:0]}; end
                OP_SHLI: begin alu_op = ALU_SLL; alu_b = {27'd0, imm16[4:0]}; end
                OP_BLT,
                OP_BR_EXT: begin alu_op = ALU_PASS_A; alu_b = rf_rdata_b; end
                OP_ALU_EXT: begin
                    case (imm16[3:0])
                        4'd0:    alu_op = ALU_AND;
                        4'd1:    alu_op = ALU_OR;
                        4'd2:    alu_op = ALU_SLT;
                        4'd3:    alu_op = ALU_SLL;
                        4'd4:    alu_op = ALU_SRA;
                        default: alu_op = ALU_PASS_A;
                    endcase
                end
                default: begin alu_op = ALU_ADD; alu_b = imm32; end
            endcase
        end
    end

    samber_alu32 #(.HAS_SHIFT(1), .HAS_CMP(1)) u_alu (
        .op    (alu_op),
        .a     (alu_a),
        .b     (alu_b),
        .y     (alu_y),
        .cmp_eq(alu_eq),
        .cmp_lt(alu_lt)
    );

    wire [GADDR_W-1:0] eff_g         = alu_y[GADDR_W-1:0];
    wire               is_local_bank = (eff_g[GADDR_W-1:BANK_W] == MY_BANK);
    wire               blt_taken     = alu_lt;
    wire               br_ext_taken  = (rd[2:0] == 3'd0) ? alu_eq :
                                       (rd[2:0] == 3'd1) ? !alu_eq :
                                       (rd[2:0] == 3'd2) ? !alu_lt :
                                                           1'b0;

    wire is_local_mem_op = (state == ST_EXEC) && !stall_in && !hijack_en &&
                           ((op == OP_LOAD) || (op == OP_STORE)) && is_local_bank;
    assign loc_en    = is_local_mem_op;
    assign loc_we    = is_local_mem_op && (op == OP_STORE);
    assign loc_addr  = eff_g[BANK_W-1:0];
    assign loc_wdata = rf_rdata_b;

    // Single write port into register file
    reg        rf_we;
    reg [3:0]  rf_waddr;
    reg [31:0] rf_wdata;

    always @(*) begin
        rf_we    = 1'b0;
        rf_waddr = 4'd0;
        rf_wdata = 32'd0;
        if (rst_n) begin
            if (hijack_en) begin
                rf_we    = hijack_we0;
                rf_waddr = hijack_waddr0;
                rf_wdata = hijack_wdata0;
            end else begin
                case (state)
                    ST_EXEC: begin
                        if (!stall_in) begin
                            case (op)
                                OP_ADD, OP_SUB, OP_XOR,
                                OP_ADDI, OP_XORI, OP_SHRI, OP_SHLI, OP_ALU_EXT: begin
                                    rf_we    = 1'b1;
                                    rf_waddr = rd;
                                    rf_wdata = alu_y;
                                end
                                OP_CTRL: begin
                                    if (imm16[15:14] == 2'b01) begin
                                        rf_we    = 1'b1;
                                        rf_waddr = rd;
                                        rf_wdata = {{(32-PC_W){1'b0}}, pc_plus1};
                                    end
                                end
                                default: rf_we = 1'b0;
                            endcase
                        end
                    end
                    ST_LOC_WAIT: begin
                        rf_we    = 1'b1;
                        rf_waddr = lat_rd;
                        rf_wdata = loc_rdata;
                    end
                    ST_REM_WAIT: begin
                        rf_we    = rem_resp_valid && !rem_resp_err && (lat_op == OP_LOAD);
                        rf_waddr = lat_rd;
                        rf_wdata = rem_resp_rdata;
                    end
                    ST_MUL_WAIT: begin
                        rf_we    = 1'b1;
                        rf_waddr = lat_rd;
                        rf_wdata = mul_a * mul_b;
                    end
                    ST_HIJACK2: begin
                        rf_we    = 1'b1;
                        rf_waddr = lat_hj_addr1;
                        rf_wdata = alu_y;
                    end
                    default: rf_we = 1'b0;
                endcase
            end
        end
    end

    always @(posedge clk) begin
        if (rf_we && (rf_waddr != 4'd0)) begin
            regs[rf_waddr] <= rf_wdata;
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            state             <= ST_IDLE;
            running           <= 1'b0;
            halted            <= 1'b0;
            pc                <= PC_ZERO;
            retired_count     <= 32'd0;
            mem_err_flag      <= 1'b0;
            rem_req_valid     <= 1'b0;
            rem_req_we        <= 1'b0;
            rem_req_addr      <= {GADDR_W{1'b0}};
            rem_req_wdata     <= 32'd0;
            ret_valid         <= 1'b0;
            ret_pc            <= PC_ZERO;
            ret_inst          <= 32'd0;
            ret_branch_taken  <= 1'b0;
            ret_branch_target <= PC_ZERO;
            lat_op            <= 4'd0;
            lat_rd            <= 4'd0;
            lat_pc            <= PC_ZERO;
            lat_inst          <= 32'd0;
            mul_a             <= 32'd0;
            mul_b             <= 32'd0;
            lat_hj_addr1      <= 4'd0;
            lat_hj_data1      <= 32'd0;
            lat_hj_add1       <= 1'b0;
        end else begin
            ret_valid        <= 1'b0;
            ret_branch_taken <= 1'b0;

            if (hijack_en) begin
                pc <= hijack_pc;
                if (hijack_we1) begin
                    lat_hj_addr1 <= hijack_waddr1;
                    lat_hj_data1 <= hijack_wdata1;
                    lat_hj_add1  <= hijack_add1;
                    state        <= ST_HIJACK2;
                end else begin
                    state <= ST_EXEC;
                end
            end else begin
                case (state)
                    ST_IDLE: begin
                        if (start_en) begin
                            pc            <= start_pc;
                            running       <= 1'b1;
                            halted        <= 1'b0;
                            retired_count <= 32'd0;
                            mem_err_flag  <= 1'b0;
                            state         <= ST_EXEC;
                        end
                    end

                    ST_EXEC: begin
                        if (!stall_in) begin
                            case (op)
                                OP_HALT: begin
                                    running       <= 1'b0;
                                    halted        <= 1'b1;
                                    retired_count <= retired_count + 32'd1;
                                    ret_valid     <= 1'b1;
                                    ret_pc        <= pc;
                                    ret_inst      <= imem_rdata;
                                    state         <= ST_HALTED;
                                end

                                OP_LOAD: begin
                                    lat_op   <= OP_LOAD;
                                    lat_rd   <= rd;
                                    lat_pc   <= pc;
                                    lat_inst <= imem_rdata;
                                    if (is_local_bank) begin
                                        state <= ST_LOC_WAIT;
                                    end else begin
                                        rem_req_valid <= 1'b1;
                                        rem_req_we    <= 1'b0;
                                        rem_req_addr  <= eff_g;
                                        rem_req_wdata <= 32'd0;
                                        state         <= ST_REM_REQ;
                                    end
                                end

                                OP_STORE: begin
                                    if (is_local_bank) begin
                                        pc            <= pc_plus1;
                                        retired_count <= retired_count + 32'd1;
                                        ret_valid     <= 1'b1;
                                        ret_pc        <= pc;
                                        ret_inst      <= imem_rdata;
                                    end else begin
                                        lat_op        <= OP_STORE;
                                        lat_rd        <= rd;
                                        lat_pc        <= pc;
                                        lat_inst      <= imem_rdata;
                                        rem_req_valid <= 1'b1;
                                        rem_req_we    <= 1'b1;
                                        rem_req_addr  <= eff_g;
                                        rem_req_wdata <= rf_rdata_b;
                                        state         <= ST_REM_REQ;
                                    end
                                end

                                OP_MUL: begin
                                    mul_a    <= rf_rdata_a;
                                    mul_b    <= rf_rdata_b;
                                    lat_rd   <= rd;
                                    lat_pc   <= pc;
                                    lat_inst <= imem_rdata;
                                    state    <= ST_MUL_WAIT;
                                end

                                OP_MULI: begin
                                    mul_a    <= rf_rdata_a;
                                    mul_b    <= imm32;
                                    lat_rd   <= rd;
                                    lat_pc   <= pc;
                                    lat_inst <= imem_rdata;
                                    state    <= ST_MUL_WAIT;
                                end

                                OP_ADD, OP_SUB, OP_XOR,
                                OP_ADDI, OP_XORI, OP_SHRI, OP_SHLI, OP_ALU_EXT: begin
                                    pc            <= pc_plus1;
                                    retired_count <= retired_count + 32'd1;
                                    ret_valid     <= 1'b1;
                                    ret_pc        <= pc;
                                    ret_inst      <= imem_rdata;
                                end

                                OP_BLT: begin
                                    pc                <= blt_taken ? imm_pc : pc_plus1;
                                    retired_count     <= retired_count + 32'd1;
                                    ret_valid         <= 1'b1;
                                    ret_pc            <= pc;
                                    ret_inst          <= imem_rdata;
                                    ret_branch_taken  <= blt_taken;
                                    ret_branch_target <= imm_pc;
                                end

                                OP_BR_EXT: begin
                                    pc                <= br_ext_taken ? imm_pc : pc_plus1;
                                    retired_count     <= retired_count + 32'd1;
                                    ret_valid         <= 1'b1;
                                    ret_pc            <= pc;
                                    ret_inst          <= imem_rdata;
                                    ret_branch_taken  <= br_ext_taken;
                                    ret_branch_target <= imm_pc;
                                end

                                OP_CTRL: begin
                                    if (imm16[15:14] == 2'b00 || imm16[15:14] == 2'b01) begin
                                        pc                <= imm_pc;
                                        ret_branch_taken  <= 1'b1;
                                        ret_branch_target <= imm_pc;
                                    end else if (imm16[15:14] == 2'b10) begin
                                        pc                <= rf_rdata_a[PC_W-1:0];
                                        ret_branch_taken  <= 1'b1;
                                        ret_branch_target <= rf_rdata_a[PC_W-1:0];
                                    end else begin
                                        pc <= pc_plus1;
                                    end
                                    retired_count <= retired_count + 32'd1;
                                    ret_valid     <= 1'b1;
                                    ret_pc        <= pc;
                                    ret_inst      <= imem_rdata;
                                end

                                default: begin
                                    running <= 1'b0;
                                    halted  <= 1'b1;
                                    state   <= ST_HALTED;
                                end
                            endcase
                        end
                    end

                    ST_LOC_WAIT: begin
                        pc            <= lpc_plus1;
                        retired_count <= retired_count + 32'd1;
                        ret_valid     <= 1'b1;
                        ret_pc        <= lat_pc;
                        ret_inst      <= lat_inst;
                        state         <= ST_EXEC;
                    end

                    ST_REM_REQ: begin
                        if (rem_req_ready) begin
                            rem_req_valid <= 1'b0;
                            state         <= ST_REM_WAIT;
                        end
                    end

                    ST_REM_WAIT: begin
                        if (rem_resp_valid) begin
                            if (rem_resp_err) mem_err_flag <= 1'b1;
                            pc            <= lpc_plus1;
                            retired_count <= retired_count + 32'd1;
                            ret_valid     <= 1'b1;
                            ret_pc        <= lat_pc;
                            ret_inst      <= lat_inst;
                            state         <= ST_EXEC;
                        end
                    end

                    ST_MUL_WAIT: begin
                        pc            <= lpc_plus1;
                        retired_count <= retired_count + 32'd1;
                        ret_valid     <= 1'b1;
                        ret_pc        <= lat_pc;
                        ret_inst      <= lat_inst;
                        state         <= ST_EXEC;
                    end

                    ST_HIJACK2: begin
                        state <= ST_EXEC;
                    end

                    ST_HALTED: begin
                        if (start_en) begin
                            pc            <= start_pc;
                            running       <= 1'b1;
                            halted        <= 1'b0;
                            retired_count <= 32'd0;
                            mem_err_flag  <= 1'b0;
                            state         <= ST_EXEC;
                        end
                    end

                    default: state <= ST_IDLE;
                endcase
            end
        end
    end

endmodule
