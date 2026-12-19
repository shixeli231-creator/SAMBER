`timescale 1ns/1ps
`default_nettype none

module tb_samber_4core_top;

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

    reg         clk;
    reg         rst_n;
    reg         imem_we;
    reg  [1:0]  imem_wcore;
    reg  [7:0]  imem_waddr;
    reg  [31:0] imem_wdata;
    reg         dmem_boot_en;
    reg         dmem_boot_we;
    reg  [11:0] dmem_boot_addr;
    reg  [31:0] dmem_boot_wdata;
    wire [31:0] dmem_boot_rdata;

    reg  [3:0]  core_start;
    reg  [7:0]  core_start_pc0, core_start_pc1, core_start_pc2, core_start_pc3;
    wire [3:0]  core_halted, core_running;
    wire [31:0]  dbg_reg_data;
    wire [7:0]  crys_ok_count, crys_rej_count;
    wire [2:0]  last_reject_code;
    wire [63:0] last_pattern_id;
    wire [7:0]  hwy_bcast_count, ring_hop_count, direct_ret_count;
    wire [31:0] kitchen_runs_packed, reheat_hits_packed;
    wire [7:0]  dish_conf_packed;

    samber_4core_top dut (
        .clk                (clk),
        .rst_n              (rst_n),
        .imem_we            (imem_we),
        .imem_wcore         (imem_wcore),
        .imem_waddr         (imem_waddr),
        .imem_wdata         (imem_wdata),
        .dmem_boot_en       (dmem_boot_en),
        .dmem_boot_we       (dmem_boot_we),
        .dmem_boot_addr     (dmem_boot_addr),
        .dmem_boot_wdata    (dmem_boot_wdata),
        .dmem_boot_rdata    (dmem_boot_rdata),
        .core_start         (core_start),
        .core_start_pc0     (core_start_pc0),
        .core_start_pc1     (core_start_pc1),
        .core_start_pc2     (core_start_pc2),
        .core_start_pc3     (core_start_pc3),
        .core_halted        (core_halted),
        .core_running       (core_running),
        .dbg_core_sel       (2'd0),
        .dbg_reg_addr       (4'd4),
        .dbg_reg_data       (dbg_reg_data),
        .crys_ok_count      (crys_ok_count),
        .crys_rej_count     (crys_rej_count),
        .last_reject_code   (last_reject_code),
        .last_pattern_id    (last_pattern_id),
        .hwy_bcast_count    (hwy_bcast_count),
        .ring_hop_count     (ring_hop_count),
        .direct_ret_count   (direct_ret_count),
        .kitchen_runs_packed(kitchen_runs_packed),
        .reheat_hits_packed (reheat_hits_packed),
        .dish_conf_packed   (dish_conf_packed)
    );

    // =========================================================================
    // Standalone 1-Core Scalar Baseline (same C/1 Stove, no C/2, no splitting)
    // =========================================================================
    reg         b_imem_we;
    reg  [7:0]  b_imem_waddr;
    reg  [31:0] b_imem_wdata;
    wire [7:0]  b_imem_raddr;
    wire [31:0] b_imem_rdata;

    reg         b_boot_en;
    reg         b_boot_we;
    reg  [9:0]  b_boot_addr;
    reg  [31:0] b_boot_wdata;
    wire [31:0] b_boot_rdata;

    reg         b_start_en;
    wire        b_running, b_halted, b_mem_err;
    wire [7:0]  b_pc;
    wire [31:0] b_retired;
    wire        b_loc_en, b_loc_we;
    wire [9:0]  b_loc_addr;
    wire [31:0] b_loc_wdata, b_loc_rdata;
    wire        b_rem_req_v, b_rem_req_we;
    wire [11:0] b_rem_addr;
    wire [31:0] b_rem_wdata;
    wire        b_ret_v, b_ret_bt;
    wire [7:0]  b_ret_pc, b_ret_btgt;
    wire [31:0] b_ret_inst;
    wire [31:0]  b_dbg_reg_data;

    samber_imem u_base_imem (
        .clk     (clk),
        .wr_en   (b_imem_we),
        .wr_addr (b_imem_waddr),
        .wr_wdata(b_imem_wdata),
        .rd_addr (b_imem_raddr),
        .rd_data (b_imem_rdata)
    );

    samber_dmem u_base_dmem (
        .clk    (clk),
        .a_en   (b_loc_en),
        .a_we   (b_loc_we),
        .a_addr (b_loc_addr),
        .a_wdata(b_loc_wdata),
        .a_rdata(b_loc_rdata),
        .b_en   (b_boot_en),
        .b_we   (b_boot_we),
        .b_addr (b_boot_addr),
        .b_wdata(b_boot_wdata),
        .b_rdata(b_boot_rdata)
    );

    samber_c1_stove #(.CORE_ID(0)) u_base_stove (
        .clk              (clk),
        .rst_n            (rst_n),
        .start_en         (b_start_en),
        .start_pc         (8'd0),
        .stall_in         (1'b0),
        .hijack_en        (1'b0),
        .hijack_pc        (8'd0),
        .hijack_we0       (1'b0),
        .hijack_waddr0    (4'd0),
        .hijack_wdata0    (32'd0),
        .hijack_we1       (1'b0),
        .hijack_waddr1    (4'd0),
        .hijack_wdata1    (32'd0),
        .hijack_add1      (1'b0),
        .running          (b_running),
        .halted           (b_halted),
        .pc               (b_pc),
        .retired_count    (b_retired),
        .mem_err_flag     (b_mem_err),
        .imem_addr        (b_imem_raddr),
        .imem_rdata       (b_imem_rdata),
        .loc_en           (b_loc_en),
        .loc_we           (b_loc_we),
        .loc_addr         (b_loc_addr),
        .loc_wdata        (b_loc_wdata),
        .loc_rdata        (b_loc_rdata),
        .rem_req_valid    (b_rem_req_v),
        .rem_req_ready    (1'b0),
        .rem_req_we       (b_rem_req_we),
        .rem_req_addr     (b_rem_addr),
        .rem_req_wdata    (b_rem_wdata),
        .rem_resp_valid   (1'b0),
        .rem_resp_rdata   (32'd0),
        .rem_resp_err     (1'b0),
        .ret_valid        (b_ret_v),
        .ret_pc           (b_ret_pc),
        .ret_inst         (b_ret_inst),
        .ret_branch_taken (b_ret_bt),
        .ret_branch_target(b_ret_btgt),
        .dbg_reg_addr     (4'd4),
        .dbg_reg_data     (b_dbg_reg_data)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    initial begin
        #1000000;
        $display("FAIL: watchdog timeout");
        $fatal(1);
    end

    function [31:0] ins;
        input [3:0]  op, rd, rs1, rs2;
        input [15:0] imm;
        begin
            ins = {op, rd, rs1, rs2, imm};
        end
    endfunction

    function [31:0] gold_proga;
        input [31:0] a, b, k1, k2, k3;
        reg [31:0] sh;
        begin
            sh = $signed(a) >>> 2;
            gold_proga = (((a * k1) + (b * k2)) ^ sh) + k3;
        end
    endfunction

    integer pass_cnt, fail_cnt, i;

    task check32;
        input [31:0]  actual, expected;
        input [255:0] lbl;
        begin
            if (actual === expected) pass_cnt = pass_cnt + 1;
            else begin
                fail_cnt = fail_cnt + 1;
                $display("FAIL [%0s]: got 32'h%08h (%0d), expected 32'h%08h (%0d)",
                         lbl, actual, $signed(actual), expected, $signed(expected));
                $fatal(1);
            end
        end
    endtask

    task check64;
        input [63:0]  actual, expected;
        input [255:0] lbl;
        begin
            if (actual === expected) pass_cnt = pass_cnt + 1;
            else begin
                fail_cnt = fail_cnt + 1;
                $display("FAIL [%0s]: got 64'h%016h, expected 64'h%016h", lbl, actual, expected);
                $fatal(1);
            end
        end
    endtask

    task write_imem;
        input [1:0]  core;
        input [7:0]  addr;
        input [31:0] inst;
        begin
            @(negedge clk);
            imem_we = 1'b1; imem_wcore = core; imem_waddr = addr; imem_wdata = inst;
            @(posedge clk);
            @(negedge clk);
            imem_we = 1'b0;
        end
    endtask

    task write_dmem;
        input [11:0] gaddr;
        input [31:0] data;
        begin
            @(negedge clk);
            dmem_boot_en = 1'b1; dmem_boot_we = 1'b1;
            dmem_boot_addr = gaddr; dmem_boot_wdata = data;
            @(posedge clk);
            @(negedge clk);
            dmem_boot_en = 1'b0; dmem_boot_we = 1'b0;
        end
    endtask

    task read_dmem;
        input  [11:0] gaddr;
        output [31:0] data;
        begin
            @(negedge clk);
            dmem_boot_en = 1'b1; dmem_boot_we = 1'b0; dmem_boot_addr = gaddr;
            @(posedge clk);
            #1;
            data = dmem_boot_rdata;
            @(negedge clk);
            dmem_boot_en = 1'b0;
        end
    endtask

    task base_write_imem;
        input [7:0]  addr;
        input [31:0] inst;
        begin
            @(negedge clk);
            b_imem_we = 1'b1; b_imem_waddr = addr; b_imem_wdata = inst;
            @(posedge clk);
            @(negedge clk);
            b_imem_we = 1'b0;
        end
    endtask

    task base_write_dmem;
        input [9:0]  addr;
        input [31:0] data;
        begin
            @(negedge clk);
            b_boot_en = 1'b1; b_boot_we = 1'b1; b_boot_addr = addr; b_boot_wdata = data;
            @(posedge clk);
            @(negedge clk);
            b_boot_en = 1'b0; b_boot_we = 1'b0;
        end
    endtask

    task base_read_dmem;
        input  [9:0]  addr;
        output [31:0] data;
        begin
            @(negedge clk);
            b_boot_en = 1'b1; b_boot_we = 1'b0; b_boot_addr = addr;
            @(posedge clk);
            #1;
            data = b_boot_rdata;
            @(negedge clk);
            b_boot_en = 1'b0;
        end
    endtask

    task base_start_and_wait;
        output integer elapsed;
        begin
            elapsed = 0;
            @(negedge clk);
            b_start_en = 1'b1;
            @(posedge clk);
            @(negedge clk);
            b_start_en = 1'b0;
            while (b_halted !== 1'b1) begin
                @(posedge clk);
                elapsed = elapsed + 1;
            end
            #1;
        end
    endtask

    task load_progb_imem;
        input [1:0]  core;
        input [11:0] a_base;
        input [11:0] b_base;
        input [11:0] out_base;
        input [15:0] k1;
        input [15:0] k2;
        input [15:0] k3;
        begin
            write_imem(core, 8'd0,  ins(OP_ADDI,  4'd15, 4'd0,  4'd0,  16'd0));
            write_imem(core, 8'd1,  ins(OP_ADDI,  4'd9,  4'd0,  4'd0,  {4'd0, a_base}));
            write_imem(core, 8'd2,  ins(OP_ADDI,  4'd10, 4'd0,  4'd0,  {4'd0, b_base}));
            write_imem(core, 8'd3,  ins(OP_ADDI,  4'd11, 4'd0,  4'd0,  {4'd0, out_base}));
            write_imem(core, 8'd4,  ins(OP_ADDI,  4'd12, 4'd0,  4'd0,  16'd0));
            write_imem(core, 8'd5,  ins(OP_ADDI,  4'd4,  4'd0,  4'd0,  16'd64));
            write_imem(core, 8'd6,  ins(OP_ADDI,  4'd1,  4'd0,  4'd0,  k1));
            write_imem(core, 8'd7,  ins(OP_ADDI,  4'd2,  4'd0,  4'd0,  k2));
            write_imem(core, 8'd8,  ins(OP_ADDI,  4'd3,  4'd0,  4'd0,  k3));
            // Loop start PC 9
            write_imem(core, 8'd9,  ins(OP_ADD,   4'd13, 4'd9,  4'd12, 16'd0));
            write_imem(core, 8'd10, ins(OP_LOAD,  4'd13, 4'd13, 4'd0,  16'd0));
            write_imem(core, 8'd11, ins(OP_ADD,   4'd14, 4'd10, 4'd12, 16'd0));
            write_imem(core, 8'd12, ins(OP_LOAD,  4'd14, 4'd14, 4'd0,  16'd0));
            write_imem(core, 8'd13, ins(OP_MUL,   4'd15, 4'd13, 4'd1,  16'd0));
            write_imem(core, 8'd14, ins(OP_MUL,   4'd14, 4'd14, 4'd2,  16'd0));
            write_imem(core, 8'd15, ins(OP_ADD,   4'd15, 4'd15, 4'd14, 16'd0));
            write_imem(core, 8'd16, ins(OP_SHRI,  4'd13, 4'd13, 4'd0,  16'd2));
            write_imem(core, 8'd17, ins(OP_XOR,   4'd15, 4'd15, 4'd13, 16'd0));
            write_imem(core, 8'd18, ins(OP_ADD,   4'd15, 4'd15, 4'd3,  16'd0));
            write_imem(core, 8'd19, ins(OP_ADD,   4'd14, 4'd11, 4'd12, 16'd0));
            write_imem(core, 8'd20, ins(OP_STORE, 4'd0,  4'd14, 4'd15, 16'd0));
            write_imem(core, 8'd21, ins(OP_ADDI,  4'd12, 4'd12, 4'd0,  16'd1));
            write_imem(core, 8'd22, ins(OP_BLT,   4'd0,  4'd12, 4'd4,  16'd9));
            write_imem(core, 8'd23, ins(OP_HALT,  4'd0,  4'd0,  4'd0,  16'd0));
        end
    endtask

    task start_core_and_wait;
        input  [1:0]  core;
        input  [7:0]  spc;
        output integer elapsed;
        begin
            elapsed = 0;
            @(negedge clk);
            if (core == 2'd0)      core_start_pc0 = spc;
            else if (core == 2'd1) core_start_pc1 = spc;
            else if (core == 2'd2) core_start_pc2 = spc;
            else                   core_start_pc3 = spc;
            core_start[core] = 1'b1;
            @(posedge clk);
            @(negedge clk);
            core_start[core] = 1'b0;

            while (core_halted[core] !== 1'b1) begin
                @(posedge clk);
                elapsed = elapsed + 1;
            end
            #1;
        end
    endtask

    reg [31:0] a_t1 [0:63];
    reg [31:0] b_t1 [0:63];
    reg [31:0] a_t3 [0:63];
    reg [31:0] b_t3 [0:63];
    reg [31:0] c_rec [0:64];
    reg [31:0] d_arr [0:63];
    reg [31:0] rd_tmp, exp_acc;
    reg [63:0] pat_proga;
    reg [31:0] kit_before, reh_before;
    integer    cyc_t1, cyc_t2, cyc_t3, cyc_t4, cyc_t5;
    integer    cyc_base_proga, cyc_base_progd;

    initial begin
        pass_cnt = 0; fail_cnt = 0;
        rst_n = 1'b0; imem_we = 1'b0; imem_wcore = 2'd0; imem_waddr = 8'd0; imem_wdata = 32'd0;
        dmem_boot_en = 1'b0; dmem_boot_we = 1'b0; dmem_boot_addr = 12'd0; dmem_boot_wdata = 32'd0;
        core_start = 4'b0000;
        core_start_pc0 = 8'd0; core_start_pc1 = 8'd0; core_start_pc2 = 8'd0; core_start_pc3 = 8'd0;
        b_imem_we = 1'b0; b_imem_waddr = 8'd0; b_imem_wdata = 32'd0;
        b_boot_en = 1'b0; b_boot_we = 1'b0; b_boot_addr = 10'd0; b_boot_wdata = 32'd0;
        b_start_en = 1'b0;

        repeat (3) @(posedge clk);
        @(negedge clk);
        rst_n = 1'b1;

        // =====================================================================
        // T1: ProgA (Core 0, 64 items) -> Auto-Crystallizes, splits 4-way ring!
        // =====================================================================
        for (i = 0; i < 64; i = i + 1) begin
            a_t1[i] = (i == 3) ? 32'hFFFF_FFF4 : (i * 17 + 5);
            b_t1[i] = i * 29 + 11;
            write_dmem(12'h000 + i[11:0], a_t1[i]); // Core 0 bank A
            write_dmem(12'h100 + i[11:0], b_t1[i]); // Core 0 bank B
        end

        write_imem(2'd0, 8'd0,  ins(OP_ADDI,  4'd1,  4'd0,  4'd0,  16'h0000));
        write_imem(2'd0, 8'd1,  ins(OP_ADDI,  4'd2,  4'd0,  4'd0,  16'h0100));
        write_imem(2'd0, 8'd2,  ins(OP_ADDI,  4'd3,  4'd0,  4'd0,  16'h0200));
        write_imem(2'd0, 8'd3,  ins(OP_ADDI,  4'd4,  4'd0,  4'd0,  16'd0));
        write_imem(2'd0, 8'd4,  ins(OP_ADDI,  4'd5,  4'd0,  4'd0,  16'd64));
        write_imem(2'd0, 8'd5,  ins(OP_ADDI,  4'd6,  4'd0,  4'd0,  16'd3));
        write_imem(2'd0, 8'd6,  ins(OP_ADDI,  4'd7,  4'd0,  4'd0,  16'd5));
        write_imem(2'd0, 8'd7,  ins(OP_ADDI,  4'd8,  4'd0,  4'd0,  16'd42));
        write_imem(2'd0, 8'd8,  ins(OP_ADD,   4'd10, 4'd1,  4'd4,  16'd0));
        write_imem(2'd0, 8'd9,  ins(OP_LOAD,  4'd10, 4'd10, 4'd0,  16'd0));
        write_imem(2'd0, 8'd10, ins(OP_ADD,   4'd11, 4'd2,  4'd4,  16'd0));
        write_imem(2'd0, 8'd11, ins(OP_LOAD,  4'd11, 4'd11, 4'd0,  16'd0));
        write_imem(2'd0, 8'd12, ins(OP_MUL,   4'd12, 4'd10, 4'd6,  16'd0));
        write_imem(2'd0, 8'd13, ins(OP_MUL,   4'd11, 4'd11, 4'd7,  16'd0));
        write_imem(2'd0, 8'd14, ins(OP_ADD,   4'd12, 4'd12, 4'd11, 16'd0));
        write_imem(2'd0, 8'd15, ins(OP_SHRI,  4'd10, 4'd10, 4'd0,  16'd2));
        write_imem(2'd0, 8'd16, ins(OP_XOR,   4'd12, 4'd12, 4'd10, 16'd0));
        write_imem(2'd0, 8'd17, ins(OP_ADD,   4'd12, 4'd12, 4'd8,  16'd0));
        write_imem(2'd0, 8'd18, ins(OP_ADD,   4'd14, 4'd3,  4'd4,  16'd0));
        write_imem(2'd0, 8'd19, ins(OP_STORE, 4'd0,  4'd14, 4'd12, 16'd0));
        write_imem(2'd0, 8'd20, ins(OP_ADDI,  4'd4,  4'd4,  4'd0,  16'd1));
        write_imem(2'd0, 8'd21, ins(OP_BLT,   4'd0,  4'd4,  4'd5,  16'd8));
        write_imem(2'd0, 8'd22, ins(OP_HALT,  4'd0,  4'd0,  4'd0,  16'd0));

        start_core_and_wait(2'd0, 8'd0, cyc_t1);

        for (i = 0; i < 64; i = i + 1) begin
            read_dmem(12'h200 + i[11:0], rd_tmp);
            check32(rd_tmp, gold_proga(a_t1[i], b_t1[i], 32'd3, 32'd5, 32'd42), "t1_proga_out");
        end
        check32({24'd0, crys_ok_count}, 32'd1, "t1_crys_cnt");
        pat_proga = last_pattern_id;
        if (ring_hop_count == 8'd0 || hwy_bcast_count == 8'd0 || direct_ret_count < 8'd3) begin
            $display("FAIL [t1_fabric]: ring=%0d bcast=%0d ret=%0d", ring_hop_count, hwy_bcast_count, direct_ret_count);
            $fatal(1);
        end
        pass_cnt = pass_cnt + 1;

        // =====================================================================
        // T2: ProgB on Core 0 (diff regs r9..r15, brand-new output buf 0x500, SAME data)
        //     -> Same PatID + 4/4 Gear 1 Amber Seal Reheat (0 kitchen runs!)
        // =====================================================================
        for (i = 0; i < 64; i = i + 1) begin
            write_dmem(12'h400 + i[11:0], a_t1[i]); // Core 1 bank A copy
            write_dmem(12'h480 + i[11:0], b_t1[i]); // Core 1 bank B copy
        end
        load_progb_imem(2'd0, 12'h400, 12'h480, 12'h500, 16'd3, 16'd5, 16'd42);

        kit_before = kitchen_runs_packed;
        reh_before = reheat_hits_packed;
        start_core_and_wait(2'd0, 8'd0, cyc_t2);

        check64(last_pattern_id, pat_proga, "t2_same_patid");
        check32(kitchen_runs_packed, kit_before, "t2_zero_kitchen_runs");
        check32({24'd0, reheat_hits_packed[7:0]   - reh_before[7:0]},   32'd1, "t2_c0_reheat");
        check32({24'd0, reheat_hits_packed[15:8]  - reh_before[15:8]},  32'd1, "t2_c1_reheat");
        check32({24'd0, reheat_hits_packed[23:16] - reh_before[23:16]}, 32'd1, "t2_c2_reheat");
        check32({24'd0, reheat_hits_packed[31:24] - reh_before[31:24]}, 32'd1, "t2_c3_reheat");
        for (i = 0; i < 64; i = i + 1) begin
            read_dmem(12'h500 + i[11:0], rd_tmp);
            check32(rd_tmp, gold_proga(a_t1[i], b_t1[i], 32'd3, 32'd5, 32'd42), "t2_reheat_out");
        end

        // =====================================================================
        // T3: ProgB on Core 2 (diff regs r9..r15, fresh data in Core 2 SRAM)
        //     -> Same PatID + 4-way split (2->0->1->3) + Info Highway!
        // =====================================================================
        for (i = 0; i < 64; i = i + 1) begin
            a_t3[i] = i * 31 + 99;
            b_t3[i] = i * 41 + 19;
            write_dmem(12'h800 + i[11:0], a_t3[i]);
            write_dmem(12'h900 + i[11:0], b_t3[i]);
        end
        load_progb_imem(2'd2, 12'h800, 12'h900, 12'hA00, 16'd7, 16'd9, 16'd100);

        start_core_and_wait(2'd2, 8'd0, cyc_t3);

        check64(last_pattern_id, pat_proga, "t3_same_patid");
        for (i = 0; i < 64; i = i + 1) begin
            read_dmem(12'hA00 + i[11:0], rd_tmp);
            check32(rd_tmp, gold_proga(a_t3[i], b_t3[i], 32'd7, 32'd9, 32'd100), "t3_progb_out");
        end

        // =====================================================================
        // T4: ProgC on Core 0 (arr[i+1] = arr[i]*3 + 1) -> REJ_ALIAS, safe Gear 3!
        // =====================================================================
        c_rec[0] = 32'd7;
        write_dmem(12'h300, c_rec[0]);
        for (i = 0; i < 64; i = i + 1) c_rec[i + 1] = c_rec[i] * 32'd3 + 32'd1;

        write_imem(2'd0, 8'd0,  ins(OP_ADDI,  4'd1,  4'd0,  4'd0,  16'h0300));
        write_imem(2'd0, 8'd1,  ins(OP_ADDI,  4'd2,  4'd0,  4'd0,  16'd0));
        write_imem(2'd0, 8'd2,  ins(OP_ADDI,  4'd3,  4'd0,  4'd0,  16'd64));
        write_imem(2'd0, 8'd3,  ins(OP_ADD,   4'd10, 4'd1,  4'd2,  16'd0));
        write_imem(2'd0, 8'd4,  ins(OP_LOAD,  4'd11, 4'd10, 4'd0,  16'd0));
        write_imem(2'd0, 8'd5,  ins(OP_MULI,  4'd11, 4'd11, 4'd0,  16'd3));
        write_imem(2'd0, 8'd6,  ins(OP_ADDI,  4'd11, 4'd11, 4'd0,  16'd1));
        write_imem(2'd0, 8'd7,  ins(OP_STORE, 4'd0,  4'd10, 4'd11, 16'd1));
        write_imem(2'd0, 8'd8,  ins(OP_ADDI,  4'd2,  4'd2,  4'd0,  16'd1));
        write_imem(2'd0, 8'd9,  ins(OP_BLT,   4'd0,  4'd2,  4'd3,  16'd3));
        write_imem(2'd0, 8'd10, ins(OP_HALT,  4'd0,  4'd0,  4'd0,  16'd0));

        start_core_and_wait(2'd0, 8'd0, cyc_t4);

        check32({24'd0, crys_rej_count},   32'd1,             "t4_rej_cnt");
        check32({29'd0, last_reject_code}, {29'd0, REJ_ALIAS},"t4_rej_alias");
        for (i = 0; i <= 64; i = i + 1) begin
            read_dmem(12'h300 + i[11:0], rd_tmp);
            check32(rd_tmp, c_rec[i], "t4_progc_safe");
        end

        // =====================================================================
        // T5: ProgD on Core 0 (r4 += (arr[i]^2) ^ 0x5A) -> Auto REDUCE_ADD!
        // =====================================================================
        exp_acc = 32'd1000;
        for (i = 0; i < 64; i = i + 1) begin
            d_arr[i] = i * 7 + 3;
            write_dmem(12'hC00 + i[11:0], d_arr[i]); // Core 3 SRAM bank!
            exp_acc = exp_acc + ((d_arr[i] * d_arr[i]) ^ 32'h0000_005A);
        end

        write_imem(2'd0, 8'd0,  ins(OP_ADDI, 4'd1,  4'd0,  4'd0,  16'h0C00));
        write_imem(2'd0, 8'd1,  ins(OP_ADDI, 4'd2,  4'd0,  4'd0,  16'd0));
        write_imem(2'd0, 8'd2,  ins(OP_ADDI, 4'd3,  4'd0,  4'd0,  16'd64));
        write_imem(2'd0, 8'd3,  ins(OP_ADDI, 4'd4,  4'd0,  4'd0,  16'd1000));
        write_imem(2'd0, 8'd4,  ins(OP_ADD,  4'd10, 4'd1,  4'd2,  16'd0));
        write_imem(2'd0, 8'd5,  ins(OP_LOAD, 4'd11, 4'd10, 4'd0,  16'd0));
        write_imem(2'd0, 8'd6,  ins(OP_MUL,  4'd11, 4'd11, 4'd11, 16'd0));
        write_imem(2'd0, 8'd7,  ins(OP_XORI, 4'd11, 4'd11, 4'd0,  16'h005A));
        write_imem(2'd0, 8'd8,  ins(OP_ADD,  4'd4,  4'd4,  4'd11, 16'd0));
        write_imem(2'd0, 8'd9,  ins(OP_ADDI, 4'd2,  4'd2,  4'd0,  16'd1));
        write_imem(2'd0, 8'd10, ins(OP_BLT,  4'd0,  4'd2,  4'd3,  16'd4));
        write_imem(2'd0, 8'd11, ins(OP_HALT, 4'd0,  4'd0,  4'd0,  16'd0));

        start_core_and_wait(2'd0, 8'd0, cyc_t5);

        check32(dbg_reg_data, exp_acc, "t5_reduce_r4");
        check32({24'd0, crys_ok_count},   32'd4,   "t5_crys_cnt_4");

        // =====================================================================
        // Baseline: Standalone 1-Core Scalar CPU (exact same ProgA & ProgD code)
        // =====================================================================
        for (i = 0; i < 64; i = i + 1) begin
            base_write_dmem(10'h000 + i[9:0], a_t1[i]);
            base_write_dmem(10'h100 + i[9:0], b_t1[i]);
        end
        base_write_imem(8'd0,  ins(OP_ADDI,  4'd1,  4'd0,  4'd0,  16'h0000));
        base_write_imem(8'd1,  ins(OP_ADDI,  4'd2,  4'd0,  4'd0,  16'h0100));
        base_write_imem(8'd2,  ins(OP_ADDI,  4'd3,  4'd0,  4'd0,  16'h0200));
        base_write_imem(8'd3,  ins(OP_ADDI,  4'd4,  4'd0,  4'd0,  16'd0));
        base_write_imem(8'd4,  ins(OP_ADDI,  4'd5,  4'd0,  4'd0,  16'd64));
        base_write_imem(8'd5,  ins(OP_ADDI,  4'd6,  4'd0,  4'd0,  16'd3));
        base_write_imem(8'd6,  ins(OP_ADDI,  4'd7,  4'd0,  4'd0,  16'd5));
        base_write_imem(8'd7,  ins(OP_ADDI,  4'd8,  4'd0,  4'd0,  16'd42));
        base_write_imem(8'd8,  ins(OP_ADD,   4'd10, 4'd1,  4'd4,  16'd0));
        base_write_imem(8'd9,  ins(OP_LOAD,  4'd10, 4'd10, 4'd0,  16'd0));
        base_write_imem(8'd10, ins(OP_ADD,   4'd11, 4'd2,  4'd4,  16'd0));
        base_write_imem(8'd11, ins(OP_LOAD,  4'd11, 4'd11, 4'd0,  16'd0));
        base_write_imem(8'd12, ins(OP_MUL,   4'd12, 4'd10, 4'd6,  16'd0));
        base_write_imem(8'd13, ins(OP_MUL,   4'd11, 4'd11, 4'd7,  16'd0));
        base_write_imem(8'd14, ins(OP_ADD,   4'd12, 4'd12, 4'd11, 16'd0));
        base_write_imem(8'd15, ins(OP_SHRI,  4'd10, 4'd10, 4'd0,  16'd2));
        base_write_imem(8'd16, ins(OP_XOR,   4'd12, 4'd12, 4'd10, 16'd0));
        base_write_imem(8'd17, ins(OP_ADD,   4'd12, 4'd12, 4'd8,  16'd0));
        base_write_imem(8'd18, ins(OP_ADD,   4'd14, 4'd3,  4'd4,  16'd0));
        base_write_imem(8'd19, ins(OP_STORE, 4'd0,  4'd14, 4'd12, 16'd0));
        base_write_imem(8'd20, ins(OP_ADDI,  4'd4,  4'd4,  4'd0,  16'd1));
        base_write_imem(8'd21, ins(OP_BLT,   4'd0,  4'd4,  4'd5,  16'd8));
        base_write_imem(8'd22, ins(OP_HALT,  4'd0,  4'd0,  4'd0,  16'd0));

        base_start_and_wait(cyc_base_proga);
        for (i = 0; i < 64; i = i + 1) begin
            base_read_dmem(10'h200 + i[9:0], rd_tmp);
            check32(rd_tmp, gold_proga(a_t1[i], b_t1[i], 32'd3, 32'd5, 32'd42), "base_proga_out");
        end

        for (i = 0; i < 64; i = i + 1) base_write_dmem(10'h000 + i[9:0], d_arr[i]);
        base_write_imem(8'd0,  ins(OP_ADDI, 4'd1,  4'd0,  4'd0,  16'h0000));
        base_write_imem(8'd1,  ins(OP_ADDI, 4'd2,  4'd0,  4'd0,  16'd0));
        base_write_imem(8'd2,  ins(OP_ADDI, 4'd3,  4'd0,  4'd0,  16'd64));
        base_write_imem(8'd3,  ins(OP_ADDI, 4'd4,  4'd0,  4'd0,  16'd1000));
        base_write_imem(8'd4,  ins(OP_ADD,  4'd10, 4'd1,  4'd2,  16'd0));
        base_write_imem(8'd5,  ins(OP_LOAD, 4'd11, 4'd10, 4'd0,  16'd0));
        base_write_imem(8'd6,  ins(OP_MUL,  4'd11, 4'd11, 4'd11, 16'd0));
        base_write_imem(8'd7,  ins(OP_XORI, 4'd11, 4'd11, 4'd0,  16'h005A));
        base_write_imem(8'd8,  ins(OP_ADD,  4'd4,  4'd4,  4'd11, 16'd0));
        base_write_imem(8'd9,  ins(OP_ADDI, 4'd2,  4'd2,  4'd0,  16'd1));
        base_write_imem(8'd10, ins(OP_BLT,  4'd0,  4'd2,  4'd3,  16'd4));
        base_write_imem(8'd11, ins(OP_HALT, 4'd0,  4'd0,  4'd0,  16'd0));

        base_start_and_wait(cyc_base_progd);
        check32(b_dbg_reg_data, exp_acc, "base_progd_r4");

        $display("1-Core Scalar Baseline Cycles (local SRAM): ProgA_Map64=%0d | ProgD_Reduce64=%0d",
                 cyc_base_proga, cyc_base_progd);
        $display("4-Core RTL Cycles: T1_ColdMap64=%0d | T2_Gear1_AmberReheat=%0d | T3_Core2_FreshMap64=%0d | T4_AliasGuard_Gear3=%0d | T5_AutoReduce64=%0d",
                 cyc_t1, cyc_t2, cyc_t3, cyc_t4, cyc_t5);
        $display("Speedup vs 1-Core Baseline: T1_ColdMap=%.2fx | T2_AmberReheat=%.2fx | T3_Core2Fresh=%.2fx | T5_AutoReduce=%.2fx",
                 (1.0 * cyc_base_proga) / cyc_t1,
                 (1.0 * cyc_base_proga) / cyc_t2,
                 (1.0 * cyc_base_proga) / cyc_t3,
                 (1.0 * cyc_base_progd) / cyc_t5);
        $display("Fabric Telemetry: RingHops=%0d | HwyBcasts=%0d | DirectReturns=%0d | CrysOK=%0d | CrysRej=%0d",
                 ring_hop_count, hwy_bcast_count, direct_ret_count, crys_ok_count, crys_rej_count);
        $display("[PASS] tb_samber_4core_top: %0d checks passed, 0 failed", pass_cnt);
        $finish;
    end

endmodule

`default_nettype wire
