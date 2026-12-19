`timescale 1ns/1ps

// SAMBER v0.4: Fixed-Table Wall #2 Hardware Auto-Crystallizer (Contract s5)
//
// Passively snoops Gear 3 scalar retirement from samber_c1_stove:
//   1. Captures loop body instructions in a fixed 16-entry buffer on pass #2.
//   2. On the 2nd taken backward BLT, stalls the stove cleanly with zero leaked
//      instructions and runs fixed-table safety & canonicalization analysis:
//      - Induction check (ADDI r_idx, r_idx, 1; invariant r_limit; rem >= 4)
//      - Affine LOAD/STORE address resolution + 2-comparator runtime alias guard
//      - MAP vs REDUCE_ADD classification + loop-carried dependency check
//      - Register-stripped greedy wiring into C/1's 6-slot, 3-stage Bay config
//      - Deterministic 64-bit structural Pattern ID (independent of regs/PC/addr)

module samber_c2_crystallizer #(
    parameter integer MIN_SPLIT_ITERS = 4,
    parameter integer PC_W            = 8,
    parameter integer BANK_W          = 10
) (
    input  wire              clk,
    input  wire              rst_n,

    // Enable snooping (disable while cluster is busy splitting/reheating)
    input  wire              enable,

    // Passive retirement tap from samber_c1_stove
    input  wire              ret_valid,
    input  wire [PC_W-1:0]   ret_pc,
    input  wire [31:0]       ret_inst,
    input  wire              ret_branch_taken,
    input  wire [PC_W-1:0]   ret_branch_target,
    output reg  [3:0]        reg_rd_addr,
    input  wire [31:0]       reg_rd_data,

    // Stall output to samber_c1_stove (asserted immediately on 2nd back-BLT)
    output wire              stall_stove,

    // Crystallizer result outputs
    output reg               crys_done,
    output reg               crys_ok,
    output reg  [2:0]        crys_reject_code,
    output reg               crys_mode,         // 0=MAP, 1=REDUCE_ADD
    output reg  [63:0]       crys_pattern_id,
    output reg  [63:0]       crys_bay_cfg,
    output reg  [7:0]        crys_op_count,
    output reg  [PC_W-1:0]   crys_loop_end_pc,

    // Extracted register bindings for C/2 split & commit
    output reg  [3:0]        crys_idx_reg,
    output reg  [3:0]        crys_limit_reg,
    output reg  [3:0]        crys_reduce_reg,
    output reg  [31:0]       crys_cur_idx,
    output reg  [31:0]       crys_limit_val,
    output reg  [31:0]       crys_rem_iters,
    output reg  [1:0]        crys_mem_cnt,
    output reg  [BANK_W+1:0] crys_mem0_base,
    output reg  [BANK_W+1:0] crys_mem1_base,
    output reg  [BANK_W+1:0] crys_out_base,
    output reg  [1:0]        crys_sc_cnt,
    output reg  [31:0]       crys_sc0,
    output reg  [31:0]       crys_sc1,
    output reg  [31:0]       crys_sc2
);

    localparam integer GADDR_W = BANK_W + 2;
    localparam [PC_W-1:0] PC_ONE  = {{(PC_W-1){1'b0}}, 1'b1};
    localparam [PC_W-1:0] PC_ZERO = {PC_W{1'b0}};

    // Reject codes
    localparam [2:0] REJ_NONE     = 3'd0;
    localparam [2:0] REJ_ALIAS    = 3'd1;
    localparam [2:0] REJ_DEP      = 3'd2;
    localparam [2:0] REJ_OVERFLOW = 3'd3;
    localparam [2:0] REJ_BAD_LOOP = 3'd4;
    localparam [2:0] REJ_TOO_FEW  = 3'd5;

    // Scalar ISA opcodes
    localparam [3:0] OP_HALT  = 4'h0;
    localparam [3:0] OP_LOAD  = 4'h1;
    localparam [3:0] OP_STORE = 4'h2;
    localparam [3:0] OP_ADD   = 4'h3;
    localparam [3:0] OP_SUB   = 4'h4;
    localparam [3:0] OP_MUL   = 4'h5;
    localparam [3:0] OP_XOR   = 4'h6;
    localparam [3:0] OP_ADDI  = 4'h7;
    localparam [3:0] OP_MULI  = 4'h8;
    localparam [3:0] OP_XORI  = 4'h9;
    localparam [3:0] OP_SHRI  = 4'hA;
    localparam [3:0] OP_SHLI  = 4'hB;
    localparam [3:0] OP_BLT     = 4'hC;
    localparam [3:0] OP_ALU_EXT = 4'hD;
    localparam [3:0] OP_BR_EXT  = 4'hE;
    localparam [3:0] OP_CTRL    = 4'hF;

    // Kitchen opcodes
    localparam [2:0] K_PASS_A = 3'd0;
    localparam [2:0] K_ADD    = 3'd1;
    localparam [2:0] K_SUB    = 3'd2;
    localparam [2:0] K_MUL    = 3'd3;
    localparam [2:0] K_XOR    = 3'd4;
    localparam [2:0] K_SHRI   = 3'd5;
    localparam [2:0] K_SHLI   = 3'd6;
    localparam [2:0] K_AND    = 3'd7;

    // Register symbolic kinds
    localparam [2:0] RK_INV  = 3'd0;
    localparam [2:0] RK_IDX  = 3'd1;
    localparam [2:0] RK_ADDR = 3'd2;
    localparam [2:0] RK_MEM  = 3'd3;
    localparam [2:0] RK_SLOT = 3'd4;

    localparam [2:0] ST_SNOOP    = 3'd0;
    localparam [2:0] ST_INIT     = 3'd1;
    localparam [2:0] ST_ANALYZE  = 3'd2;
    localparam [2:0] ST_FINALIZE   = 3'd3;
    localparam [2:0] ST_ALIAS_PREP = 3'd4;
    localparam [2:0] ST_INIT2      = 3'd5;
    localparam [2:0] ST_ALIAS_RD   = 3'd6;

    reg [2:0] state;

    // 16-entry capture buffer + 4-entry seen/rejected loop PC table
    reg [31:0]          cap_inst [0:15];
    reg [PC_W-1:0]      cap_pc   [0:15];
    reg [4:0]           cap_len;

    reg [3:0]           seen_valid;
    reg [3:0]           seen_rej;
    reg [4*PC_W-1:0]    seen_pc_flat; // 4 x PC_W-bit packed (avoids @* unpacked-array warning)
    reg [1:0]           seen_ptr;

    // Latched snapshot when triggering analysis
    reg [3:0]           body_len;
    reg [3:0]           step_idx;
    reg [31:0]          branch_inst_q;
    reg [PC_W-1:0]      branch_pc_q;
    reg [2:0]           rd_phase;

    // Analysis fixed tables (r0..r15)
    reg [2:0]  r_kind [0:15];
    reg [3:0]  r_sub  [0:15];
    reg [15:0] r_off  [0:15];
    reg [15:0] written_mask;
    reg [15:0] used_inv_mask;

    reg        ind_seen;
    reg        store_seen;
    reg        reduce_seen;
    reg        overflow_flag;
    reg        bad_loop_flag;

    reg [1:0]  mem_cnt_r;
    reg [3:0]  mem_base_r [0:1];
    reg [15:0] mem_off_r  [0:1];
    reg [31:0] mem_lo_r   [0:1];
    reg [31:0] mem_hi_r   [0:1];

    reg [3:0]  store_base_r;
    reg [15:0] store_off_r;
    reg [31:0] store_lo_r;
    reg [31:0] store_hi_r;
    reg [31:0] lim_m1;
    reg [31:0] mb0_val;
    reg [31:0] mb1_val;
    reg [31:0] sb_val;
    reg [2:0]  root_kind_r;
    reg [3:0]  root_sub_r;

    reg [1:0]  sc_cnt_r;
    reg [3:0]  sc_reg_r [0:2];

    reg        imm8_used;
    reg [7:0]  imm8_val;

    // 6-slot kitchen allocation
    reg [5:0]  slot_used;
    reg [8:0]  slot_desc [0:5];
    reg [7:0]  math_ops_r;

    // Combinational check: is current retired inst a 2nd backward BLT to a known loop?
    wire       ret_is_back_blt = enable && (state == ST_SNOOP) && ret_valid &&
                                 (ret_inst[31:28] == OP_BLT) && ret_branch_taken &&
                                 (ret_branch_target < ret_pc);
    reg        hit_seen_loop;
    reg        hit_rej_loop;
    integer    k;

    always @(*) begin
        hit_seen_loop = 1'b0;
        hit_rej_loop  = 1'b0;
        for (k = 0; k < 4; k = k + 1) begin
            if (seen_valid[k] && (seen_pc_flat[k*PC_W +: PC_W] == ret_branch_target)) begin
                hit_seen_loop = 1'b1;
                if (seen_rej[k]) hit_rej_loop = 1'b1;
            end
        end
    end

    wire trigger_crys = ret_is_back_blt && hit_seen_loop && !hit_rej_loop &&
                        (cap_len > 5'd0) && (cap_len <= 5'd15) &&
                        (cap_pc[0] == ret_branch_target);

    assign stall_stove = trigger_crys || (state != ST_SNOOP);

    // Helper: zero-DSP, zero-adder 64-bit structural Pattern ID hash of {mode, 64-bit bay_cfg} (register-free!)
    function [63:0] fnv1a_cfg;
        input        mode_bit;
        input [63:0] cfg;
        reg [63:0] h;
        begin
            h = cfg ^ {63'd0, mode_bit} ^ 64'hCBF2_9CE4_8422_2325;
            h = h ^ {h[50:0], h[63:51]} ^ {h[31:0], h[63:32]};
            h = h ^ {h[40:0], h[63:41]} ^ {h[16:0], h[63:17]};
            fnv1a_cfg = h;
        end
    endfunction

    // Helper: map 4-bit scalar ALU opcode to 3-bit kitchen slot opcode
    function [2:0] to_kit_op;
        input [3:0] sop;
        begin
            case (sop)
                OP_ADD, OP_ADDI: to_kit_op = K_ADD;
                OP_SUB:          to_kit_op = K_SUB;
                OP_MUL, OP_MULI: to_kit_op = K_MUL;
                OP_XOR, OP_XORI: to_kit_op = K_XOR;
                OP_SHRI:         to_kit_op = K_SHRI;
                OP_SHLI:         to_kit_op = K_SHLI;
                OP_ALU_EXT:      to_kit_op = K_AND;
                default:         to_kit_op = K_PASS_A;
            endcase
        end
    endfunction

    // Helper: compute earliest kitchen stage (0..3) at which an operand becomes available
    function [1:0] op_min_stage;
        input [2:0] kd;
        input [3:0] sb;
        begin
            if (kd == RK_MEM || kd == RK_INV) op_min_stage = 2'd0;
            else if (kd == RK_SLOT) begin
                if (sb < 4'd2)      op_min_stage = 2'd1; // Stage 0 output -> usable in Stage 1+
                else if (sb < 4'd4) op_min_stage = 2'd2; // Stage 1 output -> usable in Stage 2A/2B
                else                op_min_stage = 2'd3; // Stage 2A output -> usable ONLY in Stage 2B!
            end else begin
                op_min_stage = 2'd3;
            end
        end
    endfunction

    // Helper: encode operand source code for a target kitchen slot (0..5)
    function [3:0] encode_src; // {ok_bit, code[2:0]}
        input [2:0] target_slot;
        input [2:0] kd;
        input [3:0] sb;
        input [1:0] sc_slot;
        begin
            encode_src = 4'b0_000;
            if (target_slot < 3'd2) begin
                // Stage 0: 0=in0, 1=in1, 2=sc0, 3=sc1, 4=sc2, 5=imm32
                if (kd == RK_MEM)      encode_src = {1'b1, sb[0] ? 3'd1 : 3'd0};
                else if (kd == RK_INV) encode_src = {1'b1, 3'd2 + {1'b0, sc_slot}};
            end else if (target_slot < 3'd4) begin
                // Stage 1: 0=s0a, 1=s0b, 2=in0, 3=in1, 4=sc0, 5=sc1, 6=sc2, 7=imm
                if (kd == RK_SLOT && sb < 4'd2) encode_src = {1'b1, sb[0] ? 3'd1 : 3'd0};
                else if (kd == RK_MEM)          encode_src = {1'b1, sb[0] ? 3'd3 : 3'd2};
                else if (kd == RK_INV)          encode_src = {1'b1, 3'd4 + {1'b0, sc_slot}};
            end else if (target_slot == 3'd4) begin
                // Stage 2A: 0=s1a, 1=s1b, 2=s0a, 3=s0b, 4=sc0, 5=sc1, 6=sc2, 7=imm
                if (kd == RK_SLOT && sb >= 4'd2 && sb < 4'd4) encode_src = {1'b1, sb[0] ? 3'd1 : 3'd0};
                else if (kd == RK_SLOT && sb < 4'd2)          encode_src = {1'b1, sb[0] ? 3'd3 : 3'd2};
                else if (kd == RK_INV)                        encode_src = {1'b1, 3'd4 + {1'b0, sc_slot}};
            end else begin
                // Stage 2B: 0=s2a, 1=s1a, 2=s1b, 3=s0a, 4=sc0, 5=sc1, 6=sc2, 7=imm
                if (kd == RK_SLOT && sb == 4'd4)              encode_src = 4'b1_000;
                else if (kd == RK_SLOT && sb >= 4'd2 && sb < 4'd4) encode_src = {1'b1, sb[0] ? 3'd2 : 3'd1};
                else if (kd == RK_SLOT && sb == 4'd0)         encode_src = 4'b1_011;
                else if (kd == RK_INV)                        encode_src = {1'b1, 3'd4 + {1'b0, sc_slot}};
            end
        end
    endfunction

    // Sequential temporary vars inside ST_ANALYZE / ST_FINALIZE
    reg [31:0] cur_i;
    reg [3:0]  c_op, c_rd, c_rs1, c_rs2;
    reg [15:0] c_imm;
    reg [31:0] c_imm32;
    reg [31:0] t_cur_idx, t_lim_val, t_rem;
    reg [3:0]  idx_r, lim_r;
    reg [1:0]  min_s, sa_stg, sb_stg;
    reg        has_imm_op;
    reg        found_slot;
    reg [2:0]  chosen_slot;
    reg [1:0]  t_sc_a, t_sc_b, next_sc_cnt;
    reg [3:0]  enc_a, enc_b;
    reg        alias_hit;
    reg        dep_hit;
    reg [63:0] final_cfg;
    reg        final_out_sel;
    reg [2:0]  final_root_slot;
    reg [3:0]  pass_enc;
    integer    m, r, s;

    always @(posedge clk) begin
        if (!rst_n) begin
            state            <= ST_SNOOP;
            cap_len          <= 5'd0;
            seen_valid       <= 4'b0000;
            seen_rej         <= 4'b0000;
            seen_ptr         <= 2'd0;
            body_len         <= 4'd0;
            step_idx         <= 4'd0;
            branch_inst_q    <= 32'd0;
            branch_pc_q      <= PC_ZERO;
            branch_pc_q      <= PC_ZERO;
            reg_rd_addr      <= 4'd0;
            rd_phase         <= 3'd0;
            written_mask     <= 16'd0;
            used_inv_mask    <= 16'd0;
            ind_seen         <= 1'b0;
            store_seen       <= 1'b0;
            reduce_seen      <= 1'b0;
            overflow_flag    <= 1'b0;
            bad_loop_flag    <= 1'b0;
            mem_cnt_r        <= 2'd0;
            sc_cnt_r         <= 2'd0;
            imm8_used        <= 1'b0;
            imm8_val         <= 8'd0;
            slot_used        <= 6'd0;
            math_ops_r       <= 8'd0;
            store_base_r     <= 4'd0;
            store_off_r      <= 16'd0;
            store_lo_r       <= 32'd0;
            store_hi_r       <= 32'd0;
            lim_m1           <= 32'd0;
            mb0_val          <= 32'd0;
            mb1_val          <= 32'd0;
            sb_val           <= 32'd0;
            root_kind_r      <= RK_INV;
            root_sub_r       <= 4'd0;
            crys_done        <= 1'b0;
            crys_ok          <= 1'b0;
            crys_reject_code <= REJ_NONE;
            crys_mode        <= 1'b0;
            crys_pattern_id  <= 64'd0;
            crys_bay_cfg     <= 64'd0;
            crys_op_count    <= 8'd0;
            crys_loop_end_pc <= PC_ZERO;
            crys_idx_reg     <= 4'd0;
            crys_limit_reg   <= 4'd0;
            crys_reduce_reg  <= 4'd0;
            crys_cur_idx     <= 32'd0;
            crys_limit_val   <= 32'd0;
            crys_rem_iters   <= 32'd0;
            crys_mem_cnt     <= 2'd0;
            crys_mem0_base   <= {GADDR_W{1'b0}};
            crys_mem1_base   <= {GADDR_W{1'b0}};
            crys_out_base    <= {GADDR_W{1'b0}};
            crys_sc_cnt      <= 2'd0;
            crys_sc0         <= 32'd0;
            crys_sc1         <= 32'd0;
            crys_sc2         <= 32'd0;
            for (r = 0; r < 16; r = r + 1) begin
                cap_inst[r] <= 32'd0;
                cap_pc[r]   <= PC_ZERO;
                r_kind[r]   <= RK_INV;
                r_sub[r]    <= 4'd0;
                r_off[r]    <= 16'd0;
            end
            for (s = 0; s < 6; s = s + 1) slot_desc[s] <= 9'd0;
            seen_pc_flat <= {(4*PC_W){1'b0}};
            for (m = 0; m < 3; m = m + 1) sc_reg_r[m]  <= 4'd0;
            for (m = 0; m < 2; m = m + 1) begin
                mem_base_r[m] <= 4'd0;
                mem_off_r[m]  <= 16'd0;
                mem_lo_r[m]   <= 32'd0;
                mem_hi_r[m]   <= 32'd0;
            end
        end else begin
            crys_done <= 1'b0;

            case (state)
                ST_SNOOP: begin
                    if (enable && ret_valid) begin
                        if (trigger_crys) begin
                            body_len      <= cap_len[3:0];
                            branch_inst_q <= ret_inst;
                            branch_pc_q   <= ret_pc;
                            crys_idx_reg  <= ret_inst[23:20];
                            crys_limit_reg<= ret_inst[19:16];
                            reg_rd_addr   <= ret_inst[23:20];
                            rd_phase      <= 3'd0;
                            state         <= ST_INIT;
                        end else if (ret_is_back_blt) begin
                            // 1st time seeing this backward BLT (or already rejected): reset capture for pass #2
                            if (!hit_seen_loop) begin
                                seen_valid[seen_ptr]          <= 1'b1;
                                seen_rej[seen_ptr]            <= 1'b0;
                                seen_pc_flat[seen_ptr*PC_W +: PC_W] <= ret_branch_target;
                                seen_ptr                      <= seen_ptr + 2'd1;
                            end
                            cap_len <= 5'd0;
                        end else if (ret_branch_taken) begin
                            // Any other taken jump resets loop capture
                            cap_len <= 5'd0;
                        end else begin
                            if (cap_len < 5'd16) begin
                                cap_inst[cap_len[3:0]] <= ret_inst;
                                cap_pc[cap_len[3:0]]   <= ret_pc;
                                cap_len                <= cap_len + 5'd1;
                            end else begin
                                cap_len <= 5'd0;
                            end
                        end
                    end
                end

                ST_INIT: begin
                    // Pipelined 1-cycle registered external register read (idx_r, lim_r)
                    crys_loop_end_pc <= branch_pc_q + PC_ONE;
                    case (rd_phase)
                        3'd0: begin
                            reg_rd_addr <= branch_inst_q[19:16];
                            rd_phase    <= 3'd1;
                        end
                        3'd1: begin
                            crys_cur_idx <= reg_rd_data;
                            rd_phase     <= 3'd2;
                        end
                        default: begin
                            crys_limit_val <= reg_rd_data;
                            rd_phase       <= 3'd0;
                            state          <= ST_INIT2;
                        end
                    endcase
                end

                ST_INIT2: begin
                    // Stage 2: subtract & initialize analysis tables from registered operands
                    t_rem          = crys_limit_val - crys_cur_idx;
                    crys_rem_iters <= t_rem;
                    lim_m1         <= crys_limit_val - 32'd1;

                    if ($signed(t_rem) < MIN_SPLIT_ITERS) begin
                        crys_done        <= 1'b1;
                        crys_ok          <= 1'b0;
                        crys_reject_code <= REJ_TOO_FEW;
                        cap_len          <= 5'd0;
                        state            <= ST_SNOOP;
                    end else begin
                        for (r = 0; r < 16; r = r + 1) begin
                            r_kind[r] <= (r[3:0] == crys_idx_reg) ? RK_IDX : RK_INV;
                            r_sub[r]  <= r[3:0];
                            r_off[r]  <= 16'd0;
                        end
                        written_mask  <= 16'd0;
                        used_inv_mask <= 16'd0;
                        ind_seen      <= 1'b0;
                        store_seen    <= 1'b0;
                        reduce_seen   <= 1'b0;
                        overflow_flag <= 1'b0;
                        bad_loop_flag <= 1'b0;
                        mem_cnt_r     <= 2'd0;
                        sc_cnt_r      <= 2'd0;
                        imm8_used     <= 1'b0;
                        imm8_val      <= 8'd0;
                        slot_used     <= 6'd0;
                        math_ops_r    <= 8'd0;
                        step_idx      <= 4'd0;
                        for (s = 0; s < 6; s = s + 1) slot_desc[s] <= 9'd0;
                        state <= ST_ANALYZE;
                    end
                end

                ST_ANALYZE: begin
                    cur_i   = cap_inst[step_idx];
                    c_op    = cur_i[31:28];
                    c_rd    = cur_i[27:24];
                    c_rs1   = cur_i[23:20];
                    c_rs2   = cur_i[19:16];
                    c_imm   = cur_i[15:0];
                    c_imm32 = {{16{c_imm[15]}}, c_imm};

                    if (c_op == OP_BLT || c_op == OP_HALT) begin
                        bad_loop_flag <= 1'b1;
                    end else if (c_op == OP_ADDI && c_rd == crys_idx_reg) begin
                        if (c_rs1 != crys_idx_reg || c_imm != 16'd1 || ind_seen) begin
                            bad_loop_flag <= 1'b1;
                        end
                        ind_seen <= 1'b1;
                    end else if (c_op == OP_LOAD) begin
                        if (c_rd == crys_limit_reg || c_rd == crys_idx_reg) begin
                            bad_loop_flag <= 1'b1;
                        end else if (r_kind[c_rs1] != RK_ADDR || mem_cnt_r >= 2'd2) begin
                            if (r_kind[c_rs1] != RK_ADDR) bad_loop_flag <= 1'b1;
                            else overflow_flag <= 1'b1;
                        end else begin
                            written_mask[c_rd]          <= 1'b1;
                            used_inv_mask[r_sub[c_rs1]] <= 1'b1;
                            mem_base_r[mem_cnt_r[0]]    <= r_sub[c_rs1];
                            mem_off_r[mem_cnt_r[0]]     <= r_off[c_rs1] + c_imm;
                            r_kind[c_rd]                <= RK_MEM;
                            r_sub[c_rd]                 <= {3'd0, mem_cnt_r[0]};
                            mem_cnt_r                   <= mem_cnt_r + 2'd1;
                        end
                    end else if (c_op == OP_STORE) begin
                        if (r_kind[c_rs1] != RK_ADDR || store_seen) begin
                            bad_loop_flag <= 1'b1;
                        end else begin
                            store_seen                  <= 1'b1;
                            used_inv_mask[r_sub[c_rs1]] <= 1'b1;
                            store_base_r                <= r_sub[c_rs1];
                            store_off_r                 <= r_off[c_rs1] + c_imm;
                            root_kind_r                 <= r_kind[c_rs2];
                            root_sub_r                  <= r_sub[c_rs2];
                            if (r_kind[c_rs2] == RK_INV) used_inv_mask[r_sub[c_rs2]] <= 1'b1;
                        end
                    end else if (c_op == OP_ADD &&
                                 ((r_kind[c_rs1] == RK_INV && r_kind[c_rs2] == RK_IDX) ||
                                  (r_kind[c_rs2] == RK_INV && r_kind[c_rs1] == RK_IDX))) begin
                        // Affine address calculation: base + idx
                        written_mask[c_rd] <= 1'b1;
                        r_kind[c_rd]       <= RK_ADDR;
                        r_sub[c_rd]        <= (r_kind[c_rs1] == RK_INV) ? r_sub[c_rs1] : r_sub[c_rs2];
                        r_off[c_rd]        <= 16'd0;
                    end else if (c_op == OP_ADD && !store_seen &&
                                 ((r_kind[c_rs1] == RK_INV && r_sub[c_rs1] == c_rd && r_kind[c_rs2] != RK_INV && r_kind[c_rs2] != RK_IDX && r_kind[c_rs2] != RK_ADDR) ||
                                  (r_kind[c_rs2] == RK_INV && r_sub[c_rs2] == c_rd && r_kind[c_rs1] != RK_INV && r_kind[c_rs1] != RK_IDX && r_kind[c_rs1] != RK_ADDR))) begin
                        // Associative REDUCE_ADD accumulator update: r_acc = r_acc + expr
                        if (reduce_seen) begin
                            bad_loop_flag <= 1'b1;
                        end else begin
                            reduce_seen     <= 1'b1;
                            crys_reduce_reg <= c_rd;
                            written_mask[c_rd] <= 1'b1;
                            if (r_kind[c_rs1] == RK_INV && r_sub[c_rs1] == c_rd) begin
                                root_kind_r <= r_kind[c_rs2];
                                root_sub_r  <= r_sub[c_rs2];
                            end else begin
                                root_kind_r <= r_kind[c_rs1];
                                root_sub_r  <= r_sub[c_rs1];
                            end
                        end
                    end else begin
                        // Kitchen math op (ADD, SUB, MUL, XOR, ADDI, MULI, XORI, SHRI, SHLI, ALU_EXT:AND)
                        if (c_rd == crys_limit_reg || c_rd == crys_idx_reg ||
                            c_op == OP_BR_EXT || c_op == OP_CTRL ||
                            (c_op == OP_ALU_EXT && c_imm[3:0] != 4'd0)) begin
                            bad_loop_flag <= 1'b1;
                        end else begin
                            written_mask[c_rd] <= 1'b1;
                            math_ops_r         <= math_ops_r + 8'd1;
                            has_imm_op         = (c_op == OP_ADDI || c_op == OP_MULI || c_op == OP_XORI || c_op == OP_SHRI || c_op == OP_SHLI);

                            if (has_imm_op && (c_imm[15:8] != 8'd0 || (imm8_used && imm8_val != c_imm[7:0]))) begin
                                overflow_flag <= 1'b1;
                            end else begin
                                if (has_imm_op && !imm8_used) begin
                                    imm8_used <= 1'b1;
                                    imm8_val  <= c_imm[7:0];
                                end

                                // Resolve scalar slot indices (allocating lazily up to 3 scalars)
                                next_sc_cnt = sc_cnt_r;
                                t_sc_a = 2'd0;
                                t_sc_b = 2'd0;
                                if (r_kind[c_rs1] == RK_INV) begin
                                    used_inv_mask[r_sub[c_rs1]] <= 1'b1;
                                    if (next_sc_cnt > 2'd0 && sc_reg_r[0] == r_sub[c_rs1])      t_sc_a = 2'd0;
                                    else if (next_sc_cnt > 2'd1 && sc_reg_r[1] == r_sub[c_rs1]) t_sc_a = 2'd1;
                                    else if (next_sc_cnt > 2'd2 && sc_reg_r[2] == r_sub[c_rs1]) t_sc_a = 2'd2;
                                    else if (next_sc_cnt < 2'd3) begin
                                        t_sc_a = next_sc_cnt;
                                        sc_reg_r[next_sc_cnt] <= r_sub[c_rs1];
                                        next_sc_cnt = next_sc_cnt + 2'd1;
                                    end else begin
                                        overflow_flag <= 1'b1;
                                    end
                                end
                                if (!has_imm_op && r_kind[c_rs2] == RK_INV) begin
                                    used_inv_mask[r_sub[c_rs2]] <= 1'b1;
                                    if (next_sc_cnt > 2'd0 && sc_reg_r[0] == r_sub[c_rs2])      t_sc_b = 2'd0;
                                    else if (next_sc_cnt > 2'd1 && sc_reg_r[1] == r_sub[c_rs2]) t_sc_b = 2'd1;
                                    else if (next_sc_cnt > 2'd2 && sc_reg_r[2] == r_sub[c_rs2]) t_sc_b = 2'd2;
                                    else if (r_sub[c_rs2] == r_sub[c_rs1] && r_kind[c_rs1] == RK_INV) t_sc_b = t_sc_a;
                                    else if (next_sc_cnt < 2'd3) begin
                                        t_sc_b = next_sc_cnt;
                                        sc_reg_r[next_sc_cnt] <= r_sub[c_rs2];
                                        next_sc_cnt = next_sc_cnt + 2'd1;
                                    end else begin
                                        overflow_flag <= 1'b1;
                                    end
                                end
                                sc_cnt_r <= next_sc_cnt;

                                // Pick earliest valid free kitchen slot (0..5)
                                sa_stg = op_min_stage(r_kind[c_rs1], r_sub[c_rs1]);
                                sb_stg = has_imm_op ? 2'd0 : op_min_stage(r_kind[c_rs2], r_sub[c_rs2]);
                                min_s  = (sa_stg > sb_stg) ? sa_stg : sb_stg;

                                found_slot  = 1'b0;
                                chosen_slot = 3'd0;
                                for (s = 0; s < 6; s = s + 1) begin
                                    if (!found_slot && !slot_used[s] &&
                                        (!(c_op == OP_SHRI || c_op == OP_SHLI) || (s == 2 || s == 3)) &&
                                        ((s < 2 && min_s == 2'd0) ||
                                         (s >= 2 && s < 4 && min_s <= 2'd1) ||
                                         (s == 4 && min_s <= 2'd2) ||
                                         (s == 5 && min_s <= 2'd3))) begin
                                        enc_a = encode_src(s[2:0], r_kind[c_rs1], r_sub[c_rs1], t_sc_a);
                                        enc_b = has_imm_op ? {1'b1, (s < 2) ? 3'd5 : 3'd7}
                                                           : encode_src(s[2:0], r_kind[c_rs2], r_sub[c_rs2], t_sc_b);
                                        if (enc_a[3] && enc_b[3]) begin
                                            found_slot   = 1'b1;
                                            chosen_slot  = s[2:0];
                                            slot_used[s] <= 1'b1;
                                            slot_desc[s] <= {to_kit_op(c_op), enc_b[2:0], enc_a[2:0]};
                                            r_kind[c_rd] <= RK_SLOT;
                                            r_sub[c_rd]  <= {1'b0, s[2:0]};
                                        end
                                    end
                                end
                                if (!found_slot) begin
                                    overflow_flag <= 1'b1;
                                end
                            end
                        end
                    end

                    if ((step_idx + 4'd1) >= body_len) begin
                        reg_rd_addr <= mem_base_r[0];
                        rd_phase    <= 3'd0;
                        state       <= ST_ALIAS_RD;
                    end else begin
                        step_idx <= step_idx + 4'd1;
                    end
                end

                ST_ALIAS_RD: begin
                    // Pipelined 1-cycle registered read of base pointers & invariant scalars
                    case (rd_phase)
                        3'd0: begin reg_rd_addr <= mem_base_r[1]; rd_phase <= 3'd1; end
                        3'd1: begin mb0_val <= reg_rd_data; reg_rd_addr <= store_base_r; rd_phase <= 3'd2; end
                        3'd2: begin mb1_val <= reg_rd_data; reg_rd_addr <= sc_reg_r[0];  rd_phase <= 3'd3; end
                        3'd3: begin sb_val  <= reg_rd_data; reg_rd_addr <= sc_reg_r[1];  rd_phase <= 3'd4; end
                        3'd4: begin crys_sc0 <= (sc_cnt_r > 2'd0) ? reg_rd_data : 32'd0; reg_rd_addr <= sc_reg_r[2]; rd_phase <= 3'd5; end
                        3'd5: begin crys_sc1 <= (sc_cnt_r > 2'd1) ? reg_rd_data : 32'd0; rd_phase <= 3'd6; end
                        default: begin
                            crys_sc2 <= (sc_cnt_r > 2'd2) ? reg_rd_data : 32'd0;
                            rd_phase <= 3'd0;
                            state    <= ST_ALIAS_PREP;
                        end
                    endcase
                end

                ST_ALIAS_PREP: begin
                    // Dedicated alias-range address calculation stage from registered bases
                    mem_lo_r[0] <= mb0_val + {{16{mem_off_r[0][15]}}, mem_off_r[0]} + crys_cur_idx;
                    mem_hi_r[0] <= mb0_val + {{16{mem_off_r[0][15]}}, mem_off_r[0]} + lim_m1;
                    mem_lo_r[1] <= mb1_val + {{16{mem_off_r[1][15]}}, mem_off_r[1]} + crys_cur_idx;
                    mem_hi_r[1] <= mb1_val + {{16{mem_off_r[1][15]}}, mem_off_r[1]} + lim_m1;
                    store_lo_r  <= sb_val  + {{16{store_off_r[15]}},  store_off_r}  + crys_cur_idx;
                    store_hi_r  <= sb_val  + {{16{store_off_r[15]}},  store_off_r}  + lim_m1;
                    state       <= ST_FINALIZE;
                end

                ST_FINALIZE: begin
                    // Check 2-comparator runtime memory alias hazard FIRST
                    alias_hit = 1'b0;
                    if (store_seen) begin
                        for (m = 0; m < 2; m = m + 1) begin
                            if (m[1:0] < mem_cnt_r) begin
                                if ((store_lo_r <= mem_hi_r[m]) && (mem_lo_r[m] <= store_hi_r)) begin
                                    alias_hit = 1'b1;
                                end
                            end
                        end
                    end

                    // Loop-carried dependency: any written reg (except idx & reduce) read as ENTRY_INV
                    dep_hit = ((written_mask & used_inv_mask & ~(16'd1 << crys_idx_reg) &
                                (reduce_seen ? ~(16'd1 << crys_reduce_reg) : 16'hFFFF)) != 16'd0);

                    crys_done <= 1'b1;
                    cap_len   <= 5'd0;
                    state     <= ST_SNOOP;

                    if (alias_hit) begin
                        crys_ok          <= 1'b0;
                        crys_reject_code <= REJ_ALIAS;
                    end else if (bad_loop_flag || !ind_seen || (store_seen == reduce_seen)) begin
                        crys_ok          <= 1'b0;
                        crys_reject_code <= REJ_BAD_LOOP;
                    end else if (dep_hit) begin
                        crys_ok          <= 1'b0;
                        crys_reject_code <= REJ_DEP;
                    end else if (overflow_flag) begin
                        crys_ok          <= 1'b0;
                        crys_reject_code <= REJ_OVERFLOW;
                    end else begin
                        // Finalize 64-bit bay_cfg (routing root out of Stage 2A or 2B)
                        final_cfg = {1'b1, 1'b0, imm8_val,
                                     slot_desc[5], slot_desc[4], slot_desc[3],
                                     slot_desc[2], slot_desc[1], slot_desc[0]};
                        final_out_sel = 1'b0;
                        if (root_kind_r == RK_SLOT && root_sub_r == 4'd5) begin
                            final_out_sel = 1'b1;
                        end else if (root_kind_r == RK_SLOT && root_sub_r == 4'd4) begin
                            final_out_sel = 1'b0;
                        end else if (root_kind_r == RK_SLOT && root_sub_r < 4'd4) begin
                            if (!slot_used[4]) begin
                                pass_enc = encode_src(3'd4, root_kind_r, root_sub_r, 2'd0);
                                final_cfg[44:36] = {K_PASS_A, 3'd0, pass_enc[2:0]};
                                final_out_sel = 1'b0;
                            end else if (!slot_used[5]) begin
                                pass_enc = encode_src(3'd5, root_kind_r, root_sub_r, 2'd0);
                                final_cfg[53:45] = {K_PASS_A, 3'd0, pass_enc[2:0]};
                                final_out_sel = 1'b1;
                            end
                        end
                        final_cfg[62] = final_out_sel;

                        crys_ok          <= 1'b1;
                        crys_reject_code <= REJ_NONE;
                        crys_mode        <= reduce_seen ? 1'b1 : 1'b0;
                        crys_bay_cfg     <= final_cfg;
                        crys_pattern_id  <= fnv1a_cfg(reduce_seen ? 1'b1 : 1'b0, final_cfg);
                        crys_op_count    <= (math_ops_r < 8'd8) ? 8'd8 : math_ops_r;

                        crys_mem_cnt     <= mem_cnt_r;
                        crys_mem0_base   <= mem_cnt_r > 2'd0 ? (mb0_val[GADDR_W-1:0] + mem_off_r[0][GADDR_W-1:0]) : {GADDR_W{1'b0}};
                        crys_mem1_base   <= mem_cnt_r > 2'd1 ? (mb1_val[GADDR_W-1:0] + mem_off_r[1][GADDR_W-1:0]) : {GADDR_W{1'b0}};
                        crys_out_base    <= store_seen       ? (sb_val[GADDR_W-1:0]  + store_off_r[GADDR_W-1:0])  : {GADDR_W{1'b0}};

                        crys_sc_cnt      <= sc_cnt_r;
                    end

                    // Mark loop rejected in seen table if rejected
                    if (alias_hit || bad_loop_flag || !ind_seen || (store_seen == reduce_seen) || dep_hit || overflow_flag) begin
                        for (m = 0; m < 4; m = m + 1) begin
                            if (seen_valid[m] && (seen_pc_flat[m*PC_W +: PC_W] == cap_pc[0])) begin
                                seen_rej[m] <= 1'b1;
                            end
                        end
                    end
                end

                default: state <= ST_SNOOP;
            endcase
        end
    end

endmodule
