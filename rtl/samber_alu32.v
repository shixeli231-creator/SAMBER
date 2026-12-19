`timescale 1ns/1ps

// SAMBER v1.0: Uniform Reusable 32-bit ALU / Shifter / Comparator
//
// Single shared datapath building block used by both samber_c1_stove and
// samber_c1_kitchen:
//   - 1 shared 32-bit add/sub carry chain (ADD / SUB)
//   - 1 optional bit-reversed 5-stage right barrel shifter (SRA / SLL)
//   - 1 optional equality / signed less-than comparator (BEQ / BNE / BGE / SLT)
//
// Ops:
//   0 = PASS_A   1 = ADD    2 = SUB    3 = XOR    4 = AND
//   5 = OR       6 = SRA    7 = SLL    8 = SLT

module samber_alu32 #(
    parameter integer HAS_SHIFT = 1,
    parameter integer HAS_CMP   = 1
) (
    input  wire [3:0]  op,
    input  wire [31:0] a,
    input  wire [31:0] b,
    output reg  [31:0] y,
    output wire        cmp_eq,
    output wire        cmp_lt
);

    localparam [3:0] ALU_PASS_A = 4'd0;
    localparam [3:0] ALU_ADD    = 4'd1;
    localparam [3:0] ALU_SUB    = 4'd2;
    localparam [3:0] ALU_XOR    = 4'd3;
    localparam [3:0] ALU_AND    = 4'd4;
    localparam [3:0] ALU_OR     = 4'd5;
    localparam [3:0] ALU_SRA    = 4'd6;
    localparam [3:0] ALU_SLL    = 4'd7;
    localparam [3:0] ALU_SLT    = 4'd8;

    // Shared 32-bit add/sub
    wire        is_sub  = (op == ALU_SUB);
    wire [31:0] add_res = a + (is_sub ? ~b : b) + {31'd0, is_sub};

    // Optional bit-reversed shared barrel shifter (pure-wire bit reversal for SLL)
    wire [31:0] sh_res;
    generate
        if (HAS_SHIFT != 0) begin : gen_shift
            function [31:0] rev32;
                input [31:0] x;
                integer k;
                begin
                    for (k = 0; k < 32; k = k + 1) begin
                        rev32[k] = x[31 - k];
                    end
                end
            endfunction

            wire        is_sll = (op == ALU_SLL);
            wire        fill_b = (op == ALU_SRA) ? a[31] : 1'b0;
            wire [31:0] sh_in  = is_sll ? rev32(a) : a;
            wire [31:0] sh_s0  = b[0] ? {fill_b, sh_in[31:1]}        : sh_in;
            wire [31:0] sh_s1  = b[1] ? {{2{fill_b}}, sh_s0[31:2]}   : sh_s0;
            wire [31:0] sh_s2  = b[2] ? {{4{fill_b}}, sh_s1[31:4]}   : sh_s1;
            wire [31:0] sh_s3  = b[3] ? {{8{fill_b}}, sh_s2[31:8]}   : sh_s2;
            wire [31:0] sh_s4  = b[4] ? {{16{fill_b}}, sh_s3[31:16]} : sh_s3;
            assign sh_res = is_sll ? rev32(sh_s4) : sh_s4;
        end else begin : gen_no_shift
            assign sh_res = a;
        end
    endgenerate

    // Optional comparator
    generate
        if (HAS_CMP != 0) begin : gen_cmp
            assign cmp_eq = (a == b);
            assign cmp_lt = ($signed(a) < $signed(b));
        end else begin : gen_no_cmp
            assign cmp_eq = 1'b0;
            assign cmp_lt = 1'b0;
        end
    endgenerate

    always @(*) begin
        case (op)
            ALU_PASS_A: y = a;
            ALU_ADD,
            ALU_SUB:    y = add_res;
            ALU_XOR:    y = a ^ b;
            ALU_AND:    y = a & b;
            ALU_OR:     y = a | b;
            ALU_SRA,
            ALU_SLL:    y = sh_res;
            ALU_SLT:    y = {31'd0, cmp_lt};
            default:    y = a;
        endcase
    end

endmodule
