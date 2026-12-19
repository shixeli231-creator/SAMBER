`timescale 1ns/1ps

// SAMBER v1.0: Brick 4 — Uniform Lean C/1 Pre-Done Kitchen ("Bay A / Bay B")
//
// Zero port or timing changes vs v0.4.3 (5-stage II=1, zero-bubble Bay A<->B swap):
//   - Stage 0A: Operand MUX -> regs (breaks mux8 -> MULT18X18D critical path)
//   - Stage 0B: S0A, S0B with MUL (6 DSPs total) + samber_alu32 (HAS_SHIFT=0, HAS_CMP=0)
//   - Stage 1:  S1A, S1B with samber_alu32 (HAS_SHIFT=1, HAS_CMP=0) — shared barrel shifter
//   - Stage 2:  S2A with samber_alu32 (HAS_SHIFT=0, HAS_CMP=0)
//   - Stage 3:  S2B with samber_alu32 (HAS_SHIFT=0, HAS_CMP=0)
//   - Trimmed already-consumed config register bits & redundant 32-bit imm pipeline regs!

module samber_c1_kitchen (
    input  wire        clk,
    input  wire        rst_n,

    // Configuration bays (Bay B preload + 1-cycle swap into active Bay A)
    input  wire        bay_b_load_en,
    input  wire [63:0] bay_b_load_cfg,
    input  wire        bay_swap_en,
    output wire        bay_a_valid,
    output wire        bay_b_valid,

    // Streaming chunk inputs (1 chunk/cycle steady-state)
    input  wire        in_valid,
    input  wire [31:0] in0,
    input  wire [31:0] in1,
    input  wire [31:0] sc0,
    input  wire [31:0] sc1,
    input  wire [31:0] sc2,

    // Pipelined chunk output
    output reg         out_valid,
    output reg  [31:0] out_data,
    output wire        busy
);

    // Double-buffered recipe configuration bays
    reg [63:0] bay_a_cfg;
    reg [63:0] bay_b_cfg;

    // Stage 0A -> Stage 0B (carries full active cfg[62:0] down Stage 0)
    reg        r0_valid;
    reg [62:0] r0_cfg;
    reg [31:0] r0_s0a_a, r0_s0a_b, r0_s0b_a, r0_s0b_b;
    reg [31:0] r0_in0, r0_in1, r0_sc0, r0_sc1, r0_sc2;

    // Stage 0B -> Stage 1 (drops consumed [17:0]!)
    reg        r1_valid;
    reg [44:0] r1_cfg; // original cfg[62:18]
    reg [31:0] r_s0a, r_s0b, r1_in0, r1_in1, r1_sc0, r1_sc1, r1_sc2;

    // Stage 1 -> Stage 2 (drops consumed [35:18]!)
    reg        r2_valid;
    reg [26:0] r2_cfg; // original cfg[62:36]
    reg [31:0] r_s1a, r_s1b, r2_s0a, r2_s0b, r2_sc0, r2_sc1, r2_sc2;

    // Stage 2 -> Stage 3 (drops consumed [44:36]!)
    reg        r3_valid;
    reg [17:0] r3_cfg; // original cfg[62:45]
    reg [31:0] r_s2a, r3_s1a, r3_s1b, r3_s0a, r3_sc0, r3_sc1, r3_sc2;

    function [31:0] mux8;
        input [2:0]  sel;
        input [31:0] d0, d1, d2, d3, d4, d5, d6, d7;
        begin
            case (sel)
                3'd0:    mux8 = d0;
                3'd1:    mux8 = d1;
                3'd2:    mux8 = d2;
                3'd3:    mux8 = d3;
                3'd4:    mux8 = d4;
                3'd5:    mux8 = d5;
                3'd6:    mux8 = d6;
                default: mux8 = d7;
            endcase
        end
    endfunction

    // Map Kitchen 3-bit slot opcode to uniform samber_alu32 4-bit opcode
    function [3:0] k_to_alu;
        input [2:0] kop;
        begin
            case (kop)
                3'd0:    k_to_alu = 4'd0; // PASS_A
                3'd1:    k_to_alu = 4'd1; // ADD
                3'd2:    k_to_alu = 4'd2; // SUB
                3'd4:    k_to_alu = 4'd3; // XOR
                3'd5:    k_to_alu = 4'd6; // SRA
                3'd6:    k_to_alu = 4'd7; // SLL
                3'd7:    k_to_alu = 4'd4; // AND
                default: k_to_alu = 4'd0;
            endcase
        end
    endfunction

    // Stage 0A combinational operand selection (driven by Bay A)
    wire [31:0] s0_imm   = {24'd0, bay_a_cfg[61:54]};
    wire [8:0]  s0a_desc = bay_a_cfg[8:0];
    wire [8:0]  s0b_desc = bay_a_cfg[17:9];

    wire [31:0] s0a_op_a = mux8(s0a_desc[2:0], in0, in1, sc0, sc1, sc2, s0_imm, 32'd0, 32'd1);
    wire [31:0] s0a_op_b = mux8(s0a_desc[5:3], in0, in1, sc0, sc1, sc2, s0_imm, 32'd0, 32'd1);
    wire [31:0] s0b_op_a = mux8(s0b_desc[2:0], in0, in1, sc0, sc1, sc2, s0_imm, 32'd0, 32'd1);
    wire [31:0] s0b_op_b = mux8(s0b_desc[5:3], in0, in1, sc0, sc1, sc2, s0_imm, 32'd0, 32'd1);

    // Stage 0B: MUL (6 DSPs total) + uniform shift-free ALU32
    wire [31:0] s0a_alu_y, s0b_alu_y;
    wire        s0a_eq_un, s0a_lt_un, s0b_eq_un, s0b_lt_un;
    samber_alu32 #(.HAS_SHIFT(0), .HAS_CMP(0)) u_s0a_alu (
        .op(k_to_alu(r0_cfg[8:6])), .a(r0_s0a_a), .b(r0_s0a_b),
        .y(s0a_alu_y), .cmp_eq(s0a_eq_un), .cmp_lt(s0a_lt_un)
    );
    samber_alu32 #(.HAS_SHIFT(0), .HAS_CMP(0)) u_s0b_alu (
        .op(k_to_alu(r0_cfg[17:15])), .a(r0_s0b_a), .b(r0_s0b_b),
        .y(s0b_alu_y), .cmp_eq(s0b_eq_un), .cmp_lt(s0b_lt_un)
    );
    wire [31:0] s0a_comb = (r0_cfg[8:6]   == 3'd3) ? (r0_s0a_a * r0_s0a_b) : s0a_alu_y;
    wire [31:0] s0b_comb = (r0_cfg[17:15] == 3'd3) ? (r0_s0b_a * r0_s0b_b) : s0b_alu_y;

    // Stage 1: SHIFT-capable uniform ALU32 (S1A & S1B)
    wire [31:0] r1_imm   = {24'd0, r1_cfg[43:36]}; // original [61:54]
    wire [8:0]  s1a_desc = r1_cfg[8:0];            // original [26:18]
    wire [8:0]  s1b_desc = r1_cfg[17:9];           // original [35:27]
    wire [31:0] s1a_op_a = mux8(s1a_desc[2:0], r_s0a, r_s0b, r1_in0, r1_in1, r1_sc0, r1_sc1, r1_sc2, r1_imm);
    wire [31:0] s1a_op_b = mux8(s1a_desc[5:3], r_s0a, r_s0b, r1_in0, r1_in1, r1_sc0, r1_sc1, r1_sc2, r1_imm);
    wire [31:0] s1b_op_a = mux8(s1b_desc[2:0], r_s0a, r_s0b, r1_in0, r1_in1, r1_sc0, r1_sc1, r1_sc2, r1_imm);
    wire [31:0] s1b_op_b = mux8(s1b_desc[5:3], r_s0a, r_s0b, r1_in0, r1_in1, r1_sc0, r1_sc1, r1_sc2, r1_imm);

    wire [31:0] s1a_comb, s1b_comb;
    wire        s1a_eq_un, s1a_lt_un, s1b_eq_un, s1b_lt_un;
    samber_alu32 #(.HAS_SHIFT(1), .HAS_CMP(0)) u_s1a_alu (
        .op(k_to_alu(s1a_desc[8:6])), .a(s1a_op_a), .b(s1a_op_b),
        .y(s1a_comb), .cmp_eq(s1a_eq_un), .cmp_lt(s1a_lt_un)
    );
    samber_alu32 #(.HAS_SHIFT(1), .HAS_CMP(0)) u_s1b_alu (
        .op(k_to_alu(s1b_desc[8:6])), .a(s1b_op_a), .b(s1b_op_b),
        .y(s1b_comb), .cmp_eq(s1b_eq_un), .cmp_lt(s1b_lt_un)
    );

    // Stage 2: shift-free uniform ALU32 (S2A)
    wire [31:0] r2_imm   = {24'd0, r2_cfg[25:18]}; // original [61:54]
    wire [8:0]  s2a_desc = r2_cfg[8:0];            // original [44:36]
    wire [31:0] s2a_op_a = mux8(s2a_desc[2:0], r_s1a, r_s1b, r2_s0a, r2_s0b, r2_sc0, r2_sc1, r2_sc2, r2_imm);
    wire [31:0] s2a_op_b = mux8(s2a_desc[5:3], r_s1a, r_s1b, r2_s0a, r2_s0b, r2_sc0, r2_sc1, r2_sc2, r2_imm);
    wire [31:0] s2a_comb;
    wire        s2a_eq_un, s2a_lt_un;
    samber_alu32 #(.HAS_SHIFT(0), .HAS_CMP(0)) u_s2a_alu (
        .op(k_to_alu(s2a_desc[8:6])), .a(s2a_op_a), .b(s2a_op_b),
        .y(s2a_comb), .cmp_eq(s2a_eq_un), .cmp_lt(s2a_lt_un)
    );

    // Stage 3: shift-free uniform ALU32 (S2B)
    wire [31:0] r3_imm   = {24'd0, r3_cfg[16:9]};  // original [61:54]
    wire [8:0]  s2b_desc = r3_cfg[8:0];            // original [53:45]
    wire [31:0] s2b_op_a = mux8(s2b_desc[2:0], r_s2a, r3_s1a, r3_s1b, r3_s0a, r3_sc0, r3_sc1, r3_sc2, r3_imm);
    wire [31:0] s2b_op_b = mux8(s2b_desc[5:3], r_s2a, r3_s1a, r3_s1b, r3_s0a, r3_sc0, r3_sc1, r3_sc2, r3_imm);
    wire [31:0] s2b_comb;
    wire        s2b_eq_un, s2b_lt_un;
    samber_alu32 #(.HAS_SHIFT(0), .HAS_CMP(0)) u_s2b_alu (
        .op(k_to_alu(s2b_desc[8:6])), .a(s2b_op_a), .b(s2b_op_b),
        .y(s2b_comb), .cmp_eq(s2b_eq_un), .cmp_lt(s2b_lt_un)
    );

    assign bay_a_valid = bay_a_cfg[63];
    assign bay_b_valid = bay_b_cfg[63];
    assign busy        = r0_valid || r1_valid || r2_valid || r3_valid || out_valid;

    always @(posedge clk) begin
        if (!rst_n) begin
            bay_a_cfg <= 64'd0;
            bay_b_cfg <= 64'd0;
            r0_valid  <= 1'b0; r0_cfg <= 63'd0;
            r0_s0a_a <= 32'd0; r0_s0a_b <= 32'd0; r0_s0b_a <= 32'd0; r0_s0b_b <= 32'd0;
            r0_in0   <= 32'd0; r0_in1   <= 32'd0; r0_sc0   <= 32'd0; r0_sc1   <= 32'd0; r0_sc2 <= 32'd0;
            r1_valid  <= 1'b0; r1_cfg <= 45'd0;
            r_s0a    <= 32'd0; r_s0b    <= 32'd0; r1_in0   <= 32'd0; r1_in1   <= 32'd0;
            r1_sc0   <= 32'd0; r1_sc1   <= 32'd0; r1_sc2   <= 32'd0;
            r2_valid  <= 1'b0; r2_cfg <= 27'd0;
            r_s1a    <= 32'd0; r_s1b    <= 32'd0; r2_s0a   <= 32'd0; r2_s0b   <= 32'd0;
            r2_sc0   <= 32'd0; r2_sc1   <= 32'd0; r2_sc2   <= 32'd0;
            r3_valid  <= 1'b0; r3_cfg <= 18'd0;
            r_s2a    <= 32'd0; r3_s1a   <= 32'd0; r3_s1b   <= 32'd0; r3_s0a   <= 32'd0;
            r3_sc0   <= 32'd0; r3_sc1   <= 32'd0; r3_sc2   <= 32'd0;
            out_valid <= 1'b0;
            out_data  <= 32'd0;
        end else begin
            if (bay_swap_en && bay_b_load_en) begin
                bay_a_cfg <= bay_b_load_cfg;
                bay_b_cfg <= bay_a_cfg;
            end else if (bay_swap_en) begin
                bay_a_cfg <= bay_b_cfg;
                bay_b_cfg <= bay_a_cfg;
            end else if (bay_b_load_en) begin
                bay_b_cfg <= bay_b_load_cfg;
            end

            if (in_valid && bay_a_cfg[63]) begin
                r0_valid <= 1'b1;
                r0_cfg   <= bay_a_cfg[62:0];
                r0_s0a_a <= s0a_op_a;
                r0_s0a_b <= s0a_op_b;
                r0_s0b_a <= s0b_op_a;
                r0_s0b_b <= s0b_op_b;
                r0_in0   <= in0;
                r0_in1   <= in1;
                r0_sc0   <= sc0;
                r0_sc1   <= sc1;
                r0_sc2   <= sc2;
            end else begin
                r0_valid <= 1'b0;
            end

            if (r0_valid) begin
                r1_valid <= 1'b1;
                r1_cfg   <= r0_cfg[62:18];
                r_s0a    <= s0a_comb;
                r_s0b    <= s0b_comb;
                r1_in0   <= r0_in0;
                r1_in1   <= r0_in1;
                r1_sc0   <= r0_sc0;
                r1_sc1   <= r0_sc1;
                r1_sc2   <= r0_sc2;
            end else begin
                r1_valid <= 1'b0;
            end

            if (r1_valid) begin
                r2_valid <= 1'b1;
                r2_cfg   <= r1_cfg[44:18];
                r_s1a    <= s1a_comb;
                r_s1b    <= s1b_comb;
                r2_s0a   <= r_s0a;
                r2_s0b   <= r_s0b;
                r2_sc0   <= r1_sc0;
                r2_sc1   <= r1_sc1;
                r2_sc2   <= r1_sc2;
            end else begin
                r2_valid <= 1'b0;
            end

            if (r2_valid) begin
                r3_valid <= 1'b1;
                r3_cfg   <= r2_cfg[26:9];
                r_s2a    <= s2a_comb;
                r3_s1a   <= r_s1a;
                r3_s1b   <= r_s1b;
                r3_s0a   <= r2_s0a;
                r3_sc0   <= r2_sc0;
                r3_sc1   <= r2_sc1;
                r3_sc2   <= r2_sc2;
            end else begin
                r3_valid <= 1'b0;
            end

            if (r3_valid) begin
                out_valid <= 1'b1;
                out_data  <= r3_cfg[17] ? s2b_comb : r_s2a; // original cfg[62]
            end else begin
                out_valid <= 1'b0;
                out_data  <= 32'd0;
            end
        end
    end

endmodule
