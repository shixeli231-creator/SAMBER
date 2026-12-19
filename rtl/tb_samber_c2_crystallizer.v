`timescale 1ns/1ps
`default_nettype none

module tb_samber_c2_crystallizer;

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
    localparam [3:0] OP_BLT   = 4'hC;

    localparam [2:0] REJ_ALIAS = 3'd1;

    reg clk;
    reg rst_n;

    // IMEM & DMEM boot
    reg         imem_we;
    reg  [7:0]  imem_waddr;
    reg  [31:0] imem_wdata;
    reg         dmem_b_en;
    reg         dmem_b_we;
    reg  [9:0]  dmem_b_addr;
    reg  [31:0] dmem_b_wdata;
    wire [31:0] dmem_b_rdata;

    // Stove signals
    reg         start_en;
    wire        halted;
    wire [7:0]  imem_addr;
    wire [31:0] imem_rdata;
    wire        loc_en, loc_we;
    wire [9:0]  loc_addr;
    wire [31:0] loc_wdata, loc_rdata;
    wire        ret_valid, ret_branch_taken;
    wire [7:0]  ret_pc, ret_branch_target;
    wire [31:0] ret_inst;
    wire [3:0]  crys_raddr;
    wire [31:0] stove_rdata;
    reg  [31:0] crys_rdata_q;
    always @(posedge clk) crys_rdata_q <= stove_rdata;

    // Crystallizer outputs
    wire        stall_stove;
    wire        crys_done, crys_ok, crys_mode;
    wire [2:0]  crys_reject_code;
    wire [63:0] crys_pattern_id, crys_bay_cfg;
    wire [7:0]  crys_op_count, crys_loop_end_pc;
    wire [3:0]  crys_idx_reg, crys_limit_reg, crys_reduce_reg;
    wire [31:0] crys_cur_idx, crys_limit_val, crys_rem_iters;
    wire [1:0]  crys_mem_cnt, crys_sc_cnt;
    wire [11:0] crys_mem0_base, crys_mem1_base, crys_out_base;
    wire [31:0] crys_sc0, crys_sc1, crys_sc2;

    // Kitchen under test (fed directly from crys_bay_cfg!)
    reg         kit_load_swap;
    reg         kit_in_valid;
    reg  [31:0] kit_in0, kit_in1;
    wire        kit_out_valid;
    wire [31:0] kit_out_data;

    samber_imem u_imem (
        .clk     (clk),
        .wr_en   (imem_we),
        .wr_addr (imem_waddr),
        .wr_wdata(imem_wdata),
        .rd_addr (imem_addr),
        .rd_data (imem_rdata)
    );

    samber_dmem u_dmem (
        .clk    (clk),
        .a_en   (loc_en),
        .a_we   (loc_we),
        .a_addr (loc_addr),
        .a_wdata(loc_wdata),
        .a_rdata(loc_rdata),
        .b_en   (dmem_b_en),
        .b_we   (dmem_b_we),
        .b_addr (dmem_b_addr),
        .b_wdata(dmem_b_wdata),
        .b_rdata(dmem_b_rdata)
    );

    samber_c1_stove #(.CORE_ID(0)) u_stove (
        .clk              (clk),
        .rst_n            (rst_n),
        .start_en         (start_en),
        .start_pc         (8'd0),
        .stall_in         (stall_stove),
        .hijack_en        (1'b0),
        .hijack_pc        (8'd0),
        .hijack_we0       (1'b0),
        .hijack_waddr0    (4'd0),
        .hijack_wdata0    (32'd0),
        .hijack_we1       (1'b0),
        .hijack_waddr1    (4'd0),
        .hijack_wdata1    (32'd0),
        .hijack_add1      (1'b0),
        .running          (),
        .halted           (halted),
        .pc               (),
        .retired_count    (),
        .mem_err_flag     (),
        .imem_addr        (imem_addr),
        .imem_rdata       (imem_rdata),
        .loc_en           (loc_en),
        .loc_we           (loc_we),
        .loc_addr         (loc_addr),
        .loc_wdata        (loc_wdata),
        .loc_rdata        (loc_rdata),
        .rem_req_valid    (),
        .rem_req_ready    (1'b0),
        .rem_req_we       (),
        .rem_req_addr     (),
        .rem_req_wdata    (),
        .rem_resp_valid   (1'b0),
        .rem_resp_rdata   (32'd0),
        .rem_resp_err     (1'b0),
        .ret_valid        (ret_valid),
        .ret_pc           (ret_pc),
        .ret_inst         (ret_inst),
        .ret_branch_taken (ret_branch_taken),
        .ret_branch_target(ret_branch_target),
        .dbg_reg_addr     (crys_raddr),
        .dbg_reg_data     (stove_rdata)
    );

    samber_c2_crystallizer u_crys (
        .clk              (clk),
        .rst_n            (rst_n),
        .enable           (1'b1),
        .ret_valid        (ret_valid),
        .ret_pc           (ret_pc),
        .ret_inst         (ret_inst),
        .ret_branch_taken (ret_branch_taken),
        .ret_branch_target(ret_branch_target),
        .reg_rd_addr      (crys_raddr),
        .reg_rd_data      (crys_rdata_q),
        .stall_stove      (stall_stove),
        .crys_done        (crys_done),
        .crys_ok          (crys_ok),
        .crys_reject_code (crys_reject_code),
        .crys_mode        (crys_mode),
        .crys_pattern_id  (crys_pattern_id),
        .crys_bay_cfg     (crys_bay_cfg),
        .crys_op_count    (crys_op_count),
        .crys_loop_end_pc (crys_loop_end_pc),
        .crys_idx_reg     (crys_idx_reg),
        .crys_limit_reg   (crys_limit_reg),
        .crys_reduce_reg  (crys_reduce_reg),
        .crys_cur_idx     (crys_cur_idx),
        .crys_limit_val   (crys_limit_val),
        .crys_rem_iters   (crys_rem_iters),
        .crys_mem_cnt     (crys_mem_cnt),
        .crys_mem0_base   (crys_mem0_base),
        .crys_mem1_base   (crys_mem1_base),
        .crys_out_base    (crys_out_base),
        .crys_sc_cnt      (crys_sc_cnt),
        .crys_sc0         (crys_sc0),
        .crys_sc1         (crys_sc1),
        .crys_sc2         (crys_sc2)
    );

    samber_c1_kitchen u_kit (
        .clk           (clk),
        .rst_n         (rst_n),
        .bay_b_load_en (kit_load_swap),
        .bay_b_load_cfg(crys_bay_cfg),
        .bay_swap_en   (kit_load_swap),
        .bay_a_valid   (),
        .bay_b_valid   (),
        .in_valid      (kit_in_valid),
        .in0           (kit_in0),
        .in1           (kit_in1),
        .sc0           (crys_sc0),
        .sc1           (crys_sc1),
        .sc2           (crys_sc2),
        .out_valid     (kit_out_valid),
        .out_data      (kit_out_data),
        .busy          ()
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    initial begin
        #100000;
        $display("FAIL: watchdog timeout");
        $fatal(1);
    end

    function [31:0] ins;
        input [3:0]  op;
        input [3:0]  rd;
        input [3:0]  rs1;
        input [3:0]  rs2;
        input [15:0] imm;
        begin
            ins = {op, rd, rs1, rs2, imm};
        end
    endfunction

    integer pass_cnt, fail_cnt;

    task check32;
        input [31:0]  a, b;
        input [255:0] lbl;
        begin
            if (a === b) pass_cnt = pass_cnt + 1;
            else begin
                fail_cnt = fail_cnt + 1;
                $display("FAIL [%0s]: got 32'h%08h (%0d), exp 32'h%08h (%0d)", lbl, a, $signed(a), b, $signed(b));
                $fatal(1);
            end
        end
    endtask

    task check64;
        input [63:0]  a, b;
        input [255:0] lbl;
        begin
            if (a === b) pass_cnt = pass_cnt + 1;
            else begin
                fail_cnt = fail_cnt + 1;
                $display("FAIL [%0s]: got 64'h%016h, exp 64'h%016h", lbl, a, b);
                $fatal(1);
            end
        end
    endtask

    task write_imem;
        input [7:0]  addr;
        input [31:0] d;
        begin
            @(negedge clk);
            imem_we = 1'b1; imem_waddr = addr; imem_wdata = d;
            @(posedge clk);
            @(negedge clk);
            imem_we = 1'b0;
        end
    endtask

    task write_dmem;
        input [9:0]  addr;
        input [31:0] d;
        begin
            @(negedge clk);
            dmem_b_en = 1'b1; dmem_b_we = 1'b1; dmem_b_addr = addr; dmem_b_wdata = d;
            @(posedge clk);
            @(negedge clk);
            dmem_b_en = 1'b0; dmem_b_we = 1'b0;
        end
    endtask

    task reset_and_run_until_crys;
        begin
            @(negedge clk);
            rst_n = 1'b0;
            @(posedge clk);
            @(negedge clk);
            rst_n = 1'b1;
            start_en = 1'b1;
            @(posedge clk);
            @(negedge clk);
            start_en = 1'b0;
            while (crys_done !== 1'b1) begin
                @(posedge clk);
                #1;
            end
        end
    endtask

    reg [63:0] pat_a, cfg_a;
    reg [31:0] sh;

    initial begin
        pass_cnt = 0; fail_cnt = 0;
        rst_n = 1'b0; imem_we = 1'b0; imem_waddr = 8'd0; imem_wdata = 32'd0;
        dmem_b_en = 1'b0; dmem_b_we = 1'b0; dmem_b_addr = 10'd0; dmem_b_wdata = 32'd0;
        start_en = 1'b0; kit_load_swap = 1'b0; kit_in_valid = 1'b0;
        kit_in0 = 32'd0; kit_in1 = 32'd0;

        // ---------------------------------------------------------------------
        // Test 1: ProgA (r1..r8, 64 iters) -> crystallizes MAP + runs in Kitchen!
        // ---------------------------------------------------------------------
        write_imem(8'd0,  ins(OP_ADDI,  4'd1,  4'd0,  4'd0,  16'd0));
        write_imem(8'd1,  ins(OP_ADDI,  4'd2,  4'd0,  4'd0,  16'd100));
        write_imem(8'd2,  ins(OP_ADDI,  4'd3,  4'd0,  4'd0,  16'd200));
        write_imem(8'd3,  ins(OP_ADDI,  4'd4,  4'd0,  4'd0,  16'd0));
        write_imem(8'd4,  ins(OP_ADDI,  4'd5,  4'd0,  4'd0,  16'd64));
        write_imem(8'd5,  ins(OP_ADDI,  4'd6,  4'd0,  4'd0,  16'd3));
        write_imem(8'd6,  ins(OP_ADDI,  4'd7,  4'd0,  4'd0,  16'd5));
        write_imem(8'd7,  ins(OP_ADDI,  4'd8,  4'd0,  4'd0,  16'd42));
        // Loop start PC 8
        write_imem(8'd8,  ins(OP_ADD,   4'd10, 4'd1,  4'd4,  16'd0));
        write_imem(8'd9,  ins(OP_LOAD,  4'd10, 4'd10, 4'd0,  16'd0));
        write_imem(8'd10, ins(OP_ADD,   4'd11, 4'd2,  4'd4,  16'd0));
        write_imem(8'd11, ins(OP_LOAD,  4'd11, 4'd11, 4'd0,  16'd0));
        write_imem(8'd12, ins(OP_MUL,   4'd12, 4'd10, 4'd6,  16'd0));
        write_imem(8'd13, ins(OP_MUL,   4'd11, 4'd11, 4'd7,  16'd0));
        write_imem(8'd14, ins(OP_ADD,   4'd12, 4'd12, 4'd11, 16'd0));
        write_imem(8'd15, ins(OP_SHRI,  4'd10, 4'd10, 4'd0,  16'd2));
        write_imem(8'd16, ins(OP_XOR,   4'd12, 4'd12, 4'd10, 16'd0));
        write_imem(8'd17, ins(OP_ADD,   4'd12, 4'd12, 4'd8,  16'd0));
        write_imem(8'd18, ins(OP_ADD,   4'd14, 4'd3,  4'd4,  16'd0));
        write_imem(8'd19, ins(OP_STORE, 4'd0,  4'd14, 4'd12, 16'd0));
        write_imem(8'd20, ins(OP_ADDI,  4'd4,  4'd4,  4'd0,  16'd1));
        write_imem(8'd21, ins(OP_BLT,   4'd0,  4'd4,  4'd5,  16'd8));
        write_imem(8'd22, ins(OP_HALT,  4'd0,  4'd0,  4'd0,  16'd0));

        reset_and_run_until_crys();
        check32({31'd0, crys_ok},        32'd1,   "t1_ok");
        check32({31'd0, crys_mode},      32'd0,   "t1_map");
        check32(crys_rem_iters,          32'd62,  "t1_rem_62");
        check32({20'd0, crys_mem0_base}, 32'd0,   "t1_mem0");
        check32({20'd0, crys_mem1_base}, 32'd100, "t1_mem1");
        check32({20'd0, crys_out_base},  32'd200, "t1_out");
        check32(crys_sc0, 32'd3,  "t1_sc0");
        check32(crys_sc1, 32'd5,  "t1_sc1");
        check32(crys_sc2, 32'd42, "t1_sc2");
        pat_a = crys_pattern_id;
        cfg_a = crys_bay_cfg;

        // Plug auto-wired crys_bay_cfg directly into samber_c1_kitchen and test!
        @(negedge clk); kit_load_swap = 1'b1; @(posedge clk);
        @(negedge clk); kit_load_swap = 1'b0; kit_in_valid = 1'b1;
        kit_in0 = 32'hFFFF_FFF4; kit_in1 = 32'd98; // -12, 98
        @(posedge clk);
        @(negedge clk); kit_in_valid = 1'b0;
        repeat (4) @(posedge clk);
        #1;
        sh = $signed(32'hFFFF_FFF4) >>> 2;
        check32({31'd0, kit_out_valid}, 32'd1, "t1_kit_valid");
        check32(kit_out_data, (((32'hFFFF_FFF4 * 32'd3) + (32'd98 * 32'd5)) ^ sh) + 32'd42, "t1_kit_proga");

        // ---------------------------------------------------------------------
        // Test 2: ProgB (completely different regs r9..r15, diff PC & addrs)
        //         MUST yield IDENTICAL crys_pattern_id & crys_bay_cfg!
        // ---------------------------------------------------------------------
        write_imem(8'd0,  ins(OP_ADDI,  4'd15, 4'd0,  4'd0,  16'd99)); // extra preamble!
        write_imem(8'd1,  ins(OP_ADDI,  4'd9,  4'd0,  4'd0,  16'd400));
        write_imem(8'd2,  ins(OP_ADDI,  4'd10, 4'd0,  4'd0,  16'd500));
        write_imem(8'd3,  ins(OP_ADDI,  4'd11, 4'd0,  4'd0,  16'd600));
        write_imem(8'd4,  ins(OP_ADDI,  4'd12, 4'd0,  4'd0,  16'd0));
        write_imem(8'd5,  ins(OP_ADDI,  4'd4,  4'd0,  4'd0,  16'd64));
        write_imem(8'd6,  ins(OP_ADDI,  4'd1,  4'd0,  4'd0,  16'd7));
        write_imem(8'd7,  ins(OP_ADDI,  4'd2,  4'd0,  4'd0,  16'd9));
        write_imem(8'd8,  ins(OP_ADDI,  4'd3,  4'd0,  4'd0,  16'd100));
        // Loop start PC 9
        write_imem(8'd9,  ins(OP_ADD,   4'd13, 4'd9,  4'd12, 16'd0));
        write_imem(8'd10, ins(OP_LOAD,  4'd13, 4'd13, 4'd0,  16'd0));
        write_imem(8'd11, ins(OP_ADD,   4'd14, 4'd10, 4'd12, 16'd0));
        write_imem(8'd12, ins(OP_LOAD,  4'd14, 4'd14, 4'd0,  16'd0));
        write_imem(8'd13, ins(OP_MUL,   4'd15, 4'd13, 4'd1,  16'd0));
        write_imem(8'd14, ins(OP_MUL,   4'd14, 4'd14, 4'd2,  16'd0));
        write_imem(8'd15, ins(OP_ADD,   4'd15, 4'd15, 4'd14, 16'd0));
        write_imem(8'd16, ins(OP_SHRI,  4'd13, 4'd13, 4'd0,  16'd2));
        write_imem(8'd17, ins(OP_XOR,   4'd15, 4'd15, 4'd13, 16'd0));
        write_imem(8'd18, ins(OP_ADD,   4'd15, 4'd15, 4'd3,  16'd0));
        write_imem(8'd19, ins(OP_ADD,   4'd14, 4'd11, 4'd12, 16'd0));
        write_imem(8'd20, ins(OP_STORE, 4'd0,  4'd14, 4'd15, 16'd0));
        write_imem(8'd21, ins(OP_ADDI,  4'd12, 4'd12, 4'd0,  16'd1));
        write_imem(8'd22, ins(OP_BLT,   4'd0,  4'd12, 4'd4,  16'd9));
        write_imem(8'd23, ins(OP_HALT,  4'd0,  4'd0,  4'd0,  16'd0));

        reset_and_run_until_crys();
        check32({31'd0, crys_ok}, 32'd1, "t2_ok");
        check64(crys_pattern_id, pat_a,  "t2_same_pattern_id");
        check64(crys_bay_cfg,    cfg_a,  "t2_same_bay_cfg");

        // ---------------------------------------------------------------------
        // Test 3: ProgC (unsafe recurrence arr[i+1] = arr[i]*3 + 1) -> REJ_ALIAS!
        // ---------------------------------------------------------------------
        write_imem(8'd0,  ins(OP_ADDI,  4'd1,  4'd0,  4'd0,  16'd50));
        write_imem(8'd1,  ins(OP_ADDI,  4'd2,  4'd0,  4'd0,  16'd0));
        write_imem(8'd2,  ins(OP_ADDI,  4'd3,  4'd0,  4'd0,  16'd64));
        // Loop start PC 3
        write_imem(8'd3,  ins(OP_ADD,   4'd10, 4'd1,  4'd2,  16'd0));
        write_imem(8'd4,  ins(OP_LOAD,  4'd11, 4'd10, 4'd0,  16'd0));
        write_imem(8'd5,  ins(OP_MULI,  4'd11, 4'd11, 4'd0,  16'd3));
        write_imem(8'd6,  ins(OP_ADDI,  4'd11, 4'd11, 4'd0,  16'd1));
        write_imem(8'd7,  ins(OP_STORE, 4'd0,  4'd10, 4'd11, 16'd1)); // arr[i+1]
        write_imem(8'd8,  ins(OP_ADDI,  4'd2,  4'd2,  4'd0,  16'd1));
        write_imem(8'd9,  ins(OP_BLT,   4'd0,  4'd2,  4'd3,  16'd3));
        write_imem(8'd10, ins(OP_HALT,  4'd0,  4'd0,  4'd0,  16'd0));

        reset_and_run_until_crys();
        check32({31'd0, crys_ok},          32'd0,             "t3_rejected");
        check32({29'd0, crys_reject_code}, {29'd0, REJ_ALIAS},"t3_rej_alias");

        // ---------------------------------------------------------------------
        // Test 4: ProgD (REDUCE_ADD: r4 += (arr[i]^2) ^ 0x5A) -> crystallizes + Kitchen match!
        // ---------------------------------------------------------------------
        write_imem(8'd0,  ins(OP_ADDI, 4'd1,  4'd0,  4'd0,  16'd10));
        write_imem(8'd1,  ins(OP_ADDI, 4'd2,  4'd0,  4'd0,  16'd0));
        write_imem(8'd2,  ins(OP_ADDI, 4'd3,  4'd0,  4'd0,  16'd64));
        write_imem(8'd3,  ins(OP_ADDI, 4'd4,  4'd0,  4'd0,  16'd1000));
        // Loop start PC 4
        write_imem(8'd4,  ins(OP_ADD,  4'd10, 4'd1,  4'd2,  16'd0));
        write_imem(8'd5,  ins(OP_LOAD, 4'd11, 4'd10, 4'd0,  16'd0));
        write_imem(8'd6,  ins(OP_MUL,  4'd11, 4'd11, 4'd11, 16'd0));
        write_imem(8'd7,  ins(OP_XORI, 4'd11, 4'd11, 4'd0,  16'h005A));
        write_imem(8'd8,  ins(OP_ADD,  4'd4,  4'd4,  4'd11, 16'd0));
        write_imem(8'd9,  ins(OP_ADDI, 4'd2,  4'd2,  4'd0,  16'd1));
        write_imem(8'd10, ins(OP_BLT,  4'd0,  4'd2,  4'd3,  16'd4));
        write_imem(8'd11, ins(OP_HALT, 4'd0,  4'd0,  4'd0,  16'd0));

        reset_and_run_until_crys();
        check32({31'd0, crys_ok},        32'd1, "t4_ok");
        check32({31'd0, crys_mode},      32'd1, "t4_reduce_add");
        check32({28'd0, crys_reduce_reg},32'd4, "t4_reduce_r4");

        @(negedge clk); kit_load_swap = 1'b1; @(posedge clk);
        @(negedge clk); kit_load_swap = 1'b0; kit_in_valid = 1'b1;
        kit_in0 = 32'd17;
        @(posedge clk);
        @(negedge clk); kit_in_valid = 1'b0;
        repeat (4) @(posedge clk);
        #1;
        check32({31'd0, kit_out_valid}, 32'd1, "t4_kit_valid");
        check32(kit_out_data, (32'd17 * 32'd17) ^ 32'h0000_005A, "t4_kit_progd");

        $display("[PASS] tb_samber_c2_crystallizer: %0d checks passed, 0 failed (PatID=0x%016h)", pass_cnt, pat_a);
        $finish;
    end

endmodule

`default_nettype wire
