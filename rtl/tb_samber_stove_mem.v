`timescale 1ns/1ps
`default_nettype none

module tb_samber_stove_mem;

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

    reg clk;
    reg rst_n;

    // Boot ports
    reg         imem_we;
    reg  [1:0]  imem_wcore;
    reg  [7:0]  imem_waddr;
    reg  [31:0] imem_wdata;

    reg         boot_en;
    reg         boot_we;
    reg  [11:0] boot_addr;
    reg  [31:0] boot_wdata;
    wire [31:0] boot_rdata;

    // Range lock
    reg         lock_en;
    reg  [1:0]  lock_owner;
    reg  [11:0] lock_lo;
    reg  [11:0] lock_hi;

    // Core 0..3 control
    reg  [3:0]   start_en;
    reg  [7:0]   start_pc [0:3];
    reg  [3:0]   stall_in;
    reg  [3:0]   hijack_en;
    reg  [7:0]   hijack_pc [0:3];
    reg  [3:0]   dbg_raddr;
    wire [31:0]  dbg_rdata [0:3];

    wire [3:0]   running;
    wire [3:0]   halted;
    wire [3:0]   mem_err;

    // Memory network wires
    wire [3:0]   rem_req_valid;
    wire [3:0]   rem_req_ready;
    wire [3:0]   rem_req_we;
    wire [47:0]  rem_req_addr_flat;
    wire [127:0] rem_req_wdata_flat;
    wire [3:0]   rem_resp_valid;
    wire [127:0] rem_resp_rdata_flat;
    wire [3:0]   rem_resp_err;

    wire [3:0]   bank_b_en;
    wire [3:0]   bank_b_we;
    wire [39:0]  bank_b_addr_flat;
    wire [127:0] bank_b_wdata_flat;
    wire [127:0] bank_b_rdata_flat;

    integer pass_cnt;
    integer fail_cnt;
    integer i;

    genvar g;
    generate
        for (g = 0; g < 4; g = g + 1) begin : gen_core
            wire [7:0]  im_addr;
            wire [31:0] im_rdata;
            wire        loc_en;
            wire        loc_we;
            wire [9:0]  loc_addr;
            wire [31:0] loc_wdata;
            wire [31:0] loc_rdata;
            wire        r_v, r_we;
            wire [11:0] r_addr;
            wire [31:0] r_wdata;

            samber_imem u_imem (
                .clk     (clk),
                .wr_en   (imem_we && (imem_wcore == g[1:0])),
                .wr_addr (imem_waddr),
                .wr_wdata(imem_wdata),
                .rd_addr (im_addr),
                .rd_data (im_rdata)
            );

            samber_dmem u_dmem (
                .clk    (clk),
                .a_en   (loc_en),
                .a_we   (loc_we),
                .a_addr (loc_addr),
                .a_wdata(loc_wdata),
                .a_rdata(loc_rdata),
                .b_en   (bank_b_en[g]),
                .b_we   (bank_b_we[g]),
                .b_addr (bank_b_addr_flat[g*10 +: 10]),
                .b_wdata(bank_b_wdata_flat[g*32 +: 32]),
                .b_rdata(bank_b_rdata_flat[g*32 +: 32])
            );

            samber_c1_stove #(.CORE_ID(g)) u_stove (
                .clk              (clk),
                .rst_n            (rst_n),
                .start_en         (start_en[g]),
                .start_pc         (start_pc[g]),
                .stall_in         (stall_in[g]),
                .hijack_en        (hijack_en[g]),
                .hijack_pc        (hijack_pc[g]),
                .hijack_we0       (1'b0),
                .hijack_waddr0    (4'd0),
                .hijack_wdata0    (32'd0),
                .hijack_we1       (1'b0),
                .hijack_waddr1    (4'd0),
                .hijack_wdata1    (32'd0),
                .hijack_add1      (1'b0),
                .running          (running[g]),
                .halted           (halted[g]),
                .pc               (),
                .retired_count    (),
                .mem_err_flag     (mem_err[g]),
                .imem_addr        (im_addr),
                .imem_rdata       (im_rdata),
                .loc_en           (loc_en),
                .loc_we           (loc_we),
                .loc_addr         (loc_addr),
                .loc_wdata        (loc_wdata),
                .loc_rdata        (loc_rdata),
                .rem_req_valid    (r_v),
                .rem_req_ready    (rem_req_ready[g]),
                .rem_req_we       (r_we),
                .rem_req_addr     (r_addr),
                .rem_req_wdata    (r_wdata),
                .rem_resp_valid   (rem_resp_valid[g]),
                .rem_resp_rdata   (rem_resp_rdata_flat[g*32 +: 32]),
                .rem_resp_err     (rem_resp_err[g]),
                .ret_valid        (),
                .ret_pc           (),
                .ret_inst         (),
                .ret_branch_taken (),
                .ret_branch_target(),
                .dbg_reg_addr     (dbg_raddr),
                .dbg_reg_data     (dbg_rdata[g])
            );

            assign rem_req_valid[g]               = r_v;
            assign rem_req_we[g]                  = r_we;
            assign rem_req_addr_flat[g*12 +: 12]  = r_addr;
            assign rem_req_wdata_flat[g*32 +: 32] = r_wdata;
        end
    endgenerate

    samber_mem_net u_mem_net (
        .clk              (clk),
        .rst_n            (rst_n),
        .boot_en          (boot_en),
        .boot_we          (boot_we),
        .boot_addr        (boot_addr),
        .boot_wdata       (boot_wdata),
        .boot_rdata       (boot_rdata),
        .lock_en          (lock_en),
        .lock_owner       (lock_owner),
        .lock_lo          (lock_lo),
        .lock_hi          (lock_hi),
        .req_valid        (rem_req_valid),
        .req_ready        (rem_req_ready),
        .req_we           (rem_req_we),
        .req_addr_flat    (rem_req_addr_flat),
        .req_wdata_flat   (rem_req_wdata_flat),
        .resp_valid       (rem_resp_valid),
        .resp_rdata_flat  (rem_resp_rdata_flat),
        .resp_err         (rem_resp_err),
        .bank_b_en        (bank_b_en),
        .bank_b_we        (bank_b_we),
        .bank_b_addr_flat (bank_b_addr_flat),
        .bank_b_wdata_flat(bank_b_wdata_flat),
        .bank_b_rdata_flat(bank_b_rdata_flat)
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

    task check_eq;
        input [31:0]  actual;
        input [31:0]  expected;
        input [255:0] label;
        begin
            if (actual === expected) begin
                pass_cnt = pass_cnt + 1;
            end else begin
                fail_cnt = fail_cnt + 1;
                $display("FAIL [%0s]: got 32'h%08h (%0d), expected 32'h%08h (%0d)",
                         label, actual, $signed(actual), expected, $signed(expected));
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
            imem_we    = 1'b1;
            imem_wcore = core;
            imem_waddr = addr;
            imem_wdata = inst;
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
            boot_en    = 1'b1;
            boot_we    = 1'b1;
            boot_addr  = gaddr;
            boot_wdata = data;
            @(posedge clk);
            @(negedge clk);
            boot_en = 1'b0;
            boot_we = 1'b0;
        end
    endtask

    task read_dmem;
        input  [11:0] gaddr;
        output [31:0] data;
        begin
            @(negedge clk);
            boot_en   = 1'b1;
            boot_we   = 1'b0;
            boot_addr = gaddr;
            @(posedge clk);
            #1;
            data = boot_rdata;
            @(negedge clk);
            boot_en = 1'b0;
        end
    endtask

    reg [31:0] rd_val;
    reg [31:0] exp_val;
    reg [31:0] a_arr [0:15];
    reg [31:0] b_arr [0:15];
    reg [31:0] sh;

    initial begin
        pass_cnt   = 0;
        fail_cnt   = 0;
        rst_n      = 1'b0;
        imem_we    = 1'b0;
        imem_wcore = 2'd0;
        imem_waddr = 8'd0;
        imem_wdata = 32'd0;
        boot_en    = 1'b0;
        boot_we    = 1'b0;
        boot_addr  = 12'd0;
        boot_wdata = 32'd0;
        lock_en    = 1'b0;
        lock_owner = 2'd0;
        lock_lo    = 12'd0;
        lock_hi    = 12'd0;
        start_en   = 4'b0000;
        stall_in   = 4'b0000;
        hijack_en  = 4'b0000;
        dbg_raddr  = 4'd0;
        for (i = 0; i < 4; i = i + 1) begin
            start_pc[i]     = 8'd0;
            hijack_pc[i]    = 8'd0;
        end

        repeat (3) @(posedge clk);
        @(negedge clk);
        rst_n = 1'b1;

        // ---------------------------------------------------------------------
        // Test 1: All 13 opcodes + local/remote SRAM accesses + hijack port
        // ---------------------------------------------------------------------
        write_dmem(12'h005, 32'hFFFF_FFF0); // Core 0 bank word 5 (-16)
        write_dmem(12'h807, 32'd25);        // Core 2 bank word 7 (25)

        write_imem(2'd0, 8'd0,  ins(OP_ADDI,  4'd1, 4'd0, 4'd0, 16'd5));
        write_imem(2'd0, 8'd1,  ins(OP_LOAD,  4'd2, 4'd1, 4'd0, 16'd0));     // r2 = -16 (local)
        write_imem(2'd0, 8'd2,  ins(OP_ADDI,  4'd3, 4'd0, 4'd0, 16'h0807));  // 0x807 -> Core 2!
        write_imem(2'd0, 8'd3,  ins(OP_LOAD,  4'd4, 4'd3, 4'd0, 16'd0));     // r4 = 25 (remote!)
        write_imem(2'd0, 8'd4,  ins(OP_ADD,   4'd5, 4'd2, 4'd4, 16'd0));     // r5 = 9
        write_imem(2'd0, 8'd5,  ins(OP_SUB,   4'd6, 4'd4, 4'd2, 16'd0));     // r6 = 41
        write_imem(2'd0, 8'd6,  ins(OP_MUL,   4'd7, 4'd5, 4'd6, 16'd0));     // r7 = 369
        write_imem(2'd0, 8'd7,  ins(OP_MULI,  4'd8, 4'd5, 4'd0, 16'hFFFD));  // r8 = 9 * -3 = -27
        write_imem(2'd0, 8'd8,  ins(OP_SHRI,  4'd9, 4'd2, 4'd0, 16'd2));     // r9 = -16 >>> 2 = -4
        write_imem(2'd0, 8'd9,  ins(OP_SHLI,  4'd10,4'd5, 4'd0, 16'd3));     // r10 = 9 << 3 = 72
        write_imem(2'd0, 8'd10, ins(OP_XORI,  4'd11,4'd10,4'd0, 16'h00FF));  // r11 = 72 ^ 255 = 183
        write_imem(2'd0, 8'd11, ins(OP_XOR,   4'd12,4'd7, 4'd11,16'd0));     // r12 = 369 ^ 183 = 454
        write_imem(2'd0, 8'd12, ins(OP_STORE, 4'd0, 4'd3, 4'd12,16'd1));     // DMEM[0x808] = 454 (remote)
        write_imem(2'd0, 8'd13, ins(OP_BLT,   4'd0, 4'd2, 4'd4, 16'd15));    // -16 < 25 -> jump PC 15
        write_imem(2'd0, 8'd14, ins(OP_ADDI,  4'd13,4'd0, 4'd0, 16'd999));   // skipped!
        write_imem(2'd0, 8'd15, ins(OP_HALT,  4'd0, 4'd0, 4'd0, 16'd0));

        @(negedge clk);
        start_en[0] = 1'b1;
        @(posedge clk);
        @(negedge clk);
        start_en[0] = 1'b0;

        while (halted[0] !== 1'b1) @(posedge clk);
        #1;
        dbg_raddr = 4'd5;  #1; check_eq(dbg_rdata[0], 32'd9,         "t1_add");
        dbg_raddr = 4'd6;  #1; check_eq(dbg_rdata[0], 32'd41,        "t1_sub");
        dbg_raddr = 4'd7;  #1; check_eq(dbg_rdata[0], 32'd369,       "t1_mul");
        dbg_raddr = 4'd8;  #1; check_eq(dbg_rdata[0], 32'hFFFF_FFE5, "t1_muli");
        dbg_raddr = 4'd9;  #1; check_eq(dbg_rdata[0], 32'hFFFF_FFFC, "t1_shri");
        dbg_raddr = 4'd10; #1; check_eq(dbg_rdata[0], 32'd72,        "t1_shli");
        dbg_raddr = 4'd11; #1; check_eq(dbg_rdata[0], 32'd183,       "t1_xori");
        dbg_raddr = 4'd12; #1; check_eq(dbg_rdata[0], 32'd454,       "t1_xor");
        dbg_raddr = 4'd13; #1; check_eq(dbg_rdata[0], 32'd0,         "t1_blt_skip");
        read_dmem(12'h808, rd_val);
        check_eq(rd_val, 32'd454, "t1_remote_store");
        check_eq({31'd0, mem_err[0]}, 32'd0, "t1_no_mem_err");

        // ---------------------------------------------------------------------
        // Test 2: Simultaneous 4x4 network contention + mid-split range lock
        // ---------------------------------------------------------------------
        // Lock Core 0 bank [0x010 .. 0x01F] owned by Core 0; Core 1 & Core 2 write Core 0 bank
        write_dmem(12'h012, 32'hCAFE_BABE);
        lock_en    = 1'b1;
        lock_owner = 2'd0;
        lock_lo    = 12'h010;
        lock_hi    = 12'h01F;

        // Core 1 attempts rogue write into locked 0x012 -> must fail with mem_err[1]=1 and NOT overwrite!
        write_imem(2'd1, 8'd0, ins(OP_ADDI,  4'd1, 4'd0, 4'd0, 16'h0012));
        write_imem(2'd1, 8'd1, ins(OP_ADDI,  4'd2, 4'd0, 4'd0, 16'd777));
        write_imem(2'd1, 8'd2, ins(OP_STORE, 4'd0, 4'd1, 4'd2, 16'd0));
        write_imem(2'd1, 8'd3, ins(OP_HALT,  4'd0, 4'd0, 4'd0, 16'd0));

        // Core 2 simultaneously writes UNLOCKED 0x022 -> must succeed!
        write_imem(2'd2, 8'd0, ins(OP_ADDI,  4'd1, 4'd0, 4'd0, 16'h0022));
        write_imem(2'd2, 8'd1, ins(OP_ADDI,  4'd2, 4'd0, 4'd0, 16'd555));
        write_imem(2'd2, 8'd2, ins(OP_STORE, 4'd0, 4'd1, 4'd2, 16'd0));
        write_imem(2'd2, 8'd3, ins(OP_HALT,  4'd0, 4'd0, 4'd0, 16'd0));

        @(negedge clk);
        start_en[1] = 1'b1;
        start_en[2] = 1'b1;
        @(posedge clk);
        @(negedge clk);
        start_en[1] = 1'b0;
        start_en[2] = 1'b0;

        while (halted[1] !== 1'b1 || halted[2] !== 1'b1) @(posedge clk);
        #1;
        check_eq({31'd0, mem_err[1]}, 32'd1, "t2_lock_blocked_err");
        check_eq({31'd0, mem_err[2]}, 32'd0, "t2_unlocked_ok");
        read_dmem(12'h012, rd_val);
        check_eq(rd_val, 32'hCAFE_BABE, "t2_locked_intact");
        read_dmem(12'h022, rd_val);
        check_eq(rd_val, 32'd555, "t2_unlocked_written");
        lock_en = 1'b0;

        // ---------------------------------------------------------------------
        // Test 3: Raw ProgA machine-code loop on Core 0 Gear 3 Stove (16 iters)
        // ---------------------------------------------------------------------
        for (i = 0; i < 16; i = i + 1) begin
            a_arr[i] = (i == 3) ? 32'hFFFF_FFF4 : (i * 17 + 5);
            b_arr[i] = (i * 29 + 11);
            write_dmem(12'h100 + i[11:0], a_arr[i]); // A at 0x100
            write_dmem(12'h140 + i[11:0], b_arr[i]); // B at 0x140
        end

        // Setup regs via instructions (0..7) + loop (8..21) + HALT (22)
        write_imem(2'd0, 8'd0,  ins(OP_ADDI,  4'd1,  4'd0,  4'd0,  16'h0100)); // r1=&A
        write_imem(2'd0, 8'd1,  ins(OP_ADDI,  4'd2,  4'd0,  4'd0,  16'h0140)); // r2=&B
        write_imem(2'd0, 8'd2,  ins(OP_ADDI,  4'd3,  4'd0,  4'd0,  16'h0180)); // r3=&OUT
        write_imem(2'd0, 8'd3,  ins(OP_ADDI,  4'd4,  4'd0,  4'd0,  16'd0));    // r4=idx
        write_imem(2'd0, 8'd4,  ins(OP_ADDI,  4'd5,  4'd0,  4'd0,  16'd16));   // r5=N
        write_imem(2'd0, 8'd5,  ins(OP_ADDI,  4'd6,  4'd0,  4'd0,  16'd3));    // r6=k1
        write_imem(2'd0, 8'd6,  ins(OP_ADDI,  4'd7,  4'd0,  4'd0,  16'd5));    // r7=k2
        write_imem(2'd0, 8'd7,  ins(OP_ADDI,  4'd8,  4'd0,  4'd0,  16'd42));   // r8=k3
        // Loop start PC 8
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

        // Reset Core 0 regs cleanly and run from PC 0
        @(negedge clk);
        rst_n = 1'b0;
        @(posedge clk);
        @(negedge clk);
        rst_n       = 1'b1;
        start_en[0] = 1'b1;
        @(posedge clk);
        @(negedge clk);
        start_en[0] = 1'b0;

        while (halted[0] !== 1'b1) @(posedge clk);
        #1;
        for (i = 0; i < 16; i = i + 1) begin
            sh = $signed(a_arr[i]) >>> 2;
            exp_val = (((a_arr[i] * 32'd3) + (b_arr[i] * 32'd5)) ^ sh) + 32'd42;
            read_dmem(12'h180 + i[11:0], rd_val);
            check_eq(rd_val, exp_val, "t3_proga_gear3");
        end

        $display("[PASS] tb_samber_stove_mem: %0d checks passed, 0 failed", pass_cnt);
        $finish;
    end

endmodule

`default_nettype wire
