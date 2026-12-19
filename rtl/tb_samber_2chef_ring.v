`timescale 1ns/1ps
`default_nettype none

module tb_samber_2chef_ring;

    localparam [2:0] OP_PASS_A = 3'd0;
    localparam [2:0] OP_ADD    = 3'd1;
    localparam [2:0] OP_MUL    = 3'd3;
    localparam [2:0] OP_XOR    = 3'd4;
    localparam [2:0] OP_SHRI   = 3'd5;

    localparam [63:0] PAT_PROGA = 64'h59A2_FF63_3A6E_DDCC;
    localparam [63:0] PAT_PROGD = 64'h16E8_9C32_5FDF_3DAB;

    reg         clk;
    reg         rst_n;

    reg         boot_we;
    reg         boot_re;
    reg         boot_core;
    reg  [9:0]  boot_addr;
    reg  [31:0] boot_wdata;
    wire [31:0] boot_rdata;

    reg         recipe_wr_en;
    reg  [15:0] recipe_wr_ctx;
    reg  [63:0] recipe_wr_id;
    reg  [63:0] recipe_wr_cfg;

    reg         job_start;
    reg  [15:0] job_ctx;
    reg  [63:0] job_pat_id;
    reg  [7:0]  job_op_count;
    reg  [7:0]  job_slice_len;
    reg  [9:0]  job_a_base;
    reg  [9:0]  job_b_base;
    reg  [9:0]  job_out_base;
    reg  [31:0] job_sc0;
    reg  [31:0] job_sc1;
    reg  [31:0] job_sc2;

    wire        job_done;
    wire        job_busy;
    wire [31:0] job_merged_sum;
    wire [15:0] job_cycles;
    wire [7:0]  c0_kitchen_runs;
    wire [7:0]  c1_kitchen_runs;
    wire [7:0]  c0_reheat_hits;
    wire [7:0]  c1_reheat_hits;
    wire [7:0]  c1_hwy_recipe_hits;
    wire [1:0]  c0_dish_conf;
    wire [1:0]  c1_dish_conf;
    wire [3:0]  c1_recipe_used;

    integer pass_cnt;
    integer fail_cnt;
    integer i;

    samber_2chef_ring dut (
        .clk               (clk),
        .rst_n             (rst_n),
        .boot_we           (boot_we),
        .boot_re           (boot_re),
        .boot_core         (boot_core),
        .boot_addr         (boot_addr),
        .boot_wdata        (boot_wdata),
        .boot_rdata        (boot_rdata),
        .recipe_wr_en      (recipe_wr_en),
        .recipe_wr_ctx     (recipe_wr_ctx),
        .recipe_wr_id      (recipe_wr_id),
        .recipe_wr_cfg     (recipe_wr_cfg),
        .job_start         (job_start),
        .job_ctx           (job_ctx),
        .job_pat_id        (job_pat_id),
        .job_op_count      (job_op_count),
        .job_slice_len     (job_slice_len),
        .job_a_base        (job_a_base),
        .job_b_base        (job_b_base),
        .job_out_base      (job_out_base),
        .job_sc0           (job_sc0),
        .job_sc1           (job_sc1),
        .job_sc2           (job_sc2),
        .job_done          (job_done),
        .job_busy          (job_busy),
        .job_merged_sum    (job_merged_sum),
        .job_cycles        (job_cycles),
        .c0_kitchen_runs   (c0_kitchen_runs),
        .c1_kitchen_runs   (c1_kitchen_runs),
        .c0_reheat_hits    (c0_reheat_hits),
        .c1_reheat_hits    (c1_reheat_hits),
        .c1_hwy_recipe_hits(c1_hwy_recipe_hits),
        .c0_dish_conf      (c0_dish_conf),
        .c1_dish_conf      (c1_dish_conf),
        .c1_recipe_used    (c1_recipe_used)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    initial begin
        #200000;
        $display("FAIL: watchdog timeout");
        $fatal(1);
    end

    function [8:0] slot9;
        input [2:0] op;
        input [2:0] src_b;
        input [2:0] src_a;
        begin
            slot9 = {op, src_b, src_a};
        end
    endfunction

    function [63:0] pack_cfg;
        input       valid;
        input       out_sel;
        input [7:0] imm8;
        input [8:0] s2b;
        input [8:0] s2a;
        input [8:0] s1b;
        input [8:0] s1a;
        input [8:0] s0b;
        input [8:0] s0a;
        begin
            pack_cfg = {valid, out_sel, imm8, s2b, s2a, s1b, s1a, s0b, s0a};
        end
    endfunction

    function [31:0] gold_proga;
        input [31:0] a;
        input [31:0] b;
        input [31:0] k1;
        input [31:0] k2;
        input [31:0] k3;
        reg [31:0] sh;
        begin
            sh = $signed(a) >>> 2;
            gold_proga = (((a * k1) + (b * k2)) ^ sh) + k3;
        end
    endfunction

    function [31:0] gold_progd;
        input [31:0] a;
        begin
            gold_progd = (a * a) ^ 32'h0000_005A;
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

    task write_sram;
        input        core;
        input [9:0]  addr;
        input [31:0] data;
        begin
            @(negedge clk);
            boot_we    = 1'b1;
            boot_re    = 1'b0;
            boot_core  = core;
            boot_addr  = addr;
            boot_wdata = data;
            @(posedge clk);
            @(negedge clk);
            boot_we    = 1'b0;
        end
    endtask

    task read_sram;
        input         core;
        input  [9:0]  addr;
        output [31:0] data;
        begin
            @(negedge clk);
            boot_we   = 1'b0;
            boot_re   = 1'b1;
            boot_core = core;
            boot_addr = addr;
            @(posedge clk);
            #1;
            data      = boot_rdata;
            @(negedge clk);
            boot_re   = 1'b0;
        end
    endtask

    task seed_c0_recipe;
        input [15:0] ctx;
        input [63:0] pat_id;
        input [63:0] cfg;
        begin
            @(negedge clk);
            recipe_wr_en   = 1'b1;
            recipe_wr_ctx  = ctx;
            recipe_wr_id   = pat_id;
            recipe_wr_cfg  = cfg;
            @(posedge clk);
            @(negedge clk);
            recipe_wr_en   = 1'b0;
        end
    endtask

    task launch_and_wait;
        input [15:0] ctx;
        input [63:0] pat_id;
        input [7:0]  op_cnt;
        input [7:0]  slen;
        input [31:0] sc0;
        input [31:0] sc1;
        input [31:0] sc2;
        begin
            @(negedge clk);
            job_start     = 1'b1;
            job_ctx       = ctx;
            job_pat_id    = pat_id;
            job_op_count  = op_cnt;
            job_slice_len = slen;
            job_a_base    = 10'd0;
            job_b_base    = 10'd32;
            job_out_base  = 10'd64;
            job_sc0       = sc0;
            job_sc1       = sc1;
            job_sc2       = sc2;
            @(posedge clk);
            @(negedge clk);
            job_start = 1'b0;

            while (job_done !== 1'b1) begin
                @(posedge clk);
                #1;
            end
        end
    endtask

    reg [63:0] cfg_proga;
    reg [63:0] cfg_progd;
    reg [31:0] a_vals [0:15];
    reg [31:0] b_vals [0:15];
    reg [31:0] rd_tmp;
    reg [31:0] exp_sum;
    reg [31:0] exp_val;
    reg [15:0] cyc_cold;
    reg [15:0] cyc_reheat;
    reg [15:0] cyc_partial;

    initial begin
        pass_cnt      = 0;
        fail_cnt      = 0;
        rst_n         = 1'b0;
        boot_we       = 1'b0;
        boot_re       = 1'b0;
        boot_core     = 1'b0;
        boot_addr     = 10'd0;
        boot_wdata    = 32'd0;
        recipe_wr_en  = 1'b0;
        recipe_wr_ctx = 16'd0;
        recipe_wr_id  = 64'd0;
        recipe_wr_cfg = 64'd0;
        job_start     = 1'b0;
        job_ctx       = 16'd0;
        job_pat_id    = 64'd0;
        job_op_count  = 8'd0;
        job_slice_len = 8'd0;
        job_a_base    = 10'd0;
        job_b_base    = 10'd0;
        job_out_base  = 10'd0;
        job_sc0       = 32'd0;
        job_sc1       = 32'd0;
        job_sc2       = 32'd0;

        cfg_proga = pack_cfg(
            1'b1, 1'b1, 8'd2,
            slot9(OP_ADD,    3'd6, 3'd0),
            slot9(OP_XOR,    3'd1, 3'd0),
            slot9(OP_SHRI,   3'd7, 3'd2),
            slot9(OP_ADD,    3'd1, 3'd0),
            slot9(OP_MUL,    3'd3, 3'd1),
            slot9(OP_MUL,    3'd2, 3'd0)
        );

        cfg_progd = pack_cfg(
            1'b1, 1'b0, 8'h5A,
            slot9(OP_PASS_A, 3'd0, 3'd0),
            slot9(OP_PASS_A, 3'd0, 3'd0),
            slot9(OP_PASS_A, 3'd0, 3'd0),
            slot9(OP_XOR,    3'd7, 3'd0),
            slot9(OP_PASS_A, 3'd6, 3'd6),
            slot9(OP_MUL,    3'd0, 3'd0)
        );

        repeat (3) @(posedge clk);
        @(negedge clk);
        rst_n = 1'b1;

        // Seed 16 inputs across Core 0 SRAM (0..7) and Core 1 SRAM (8..15)
        for (i = 0; i < 16; i = i + 1) begin
            a_vals[i] = (i == 3) ? 32'hFFFF_FFF4 : (i * 17 + 5);
            b_vals[i] = (i * 29 + 11);
            if (i < 8) begin
                write_sram(1'b0, i[9:0],        a_vals[i]);
                write_sram(1'b0, 10'd32 + i[9:0], b_vals[i]);
            end else begin
                write_sram(1'b1, i[9:0] - 10'd8,        a_vals[i]);
                write_sram(1'b1, 10'd32 + i[9:0] - 10'd8, b_vals[i]);
            end
        end

        // ---------------------------------------------------------------------
        // Test 1: Cold split run (ProgA seeded on Core 0 ONLY -> Core 1 snoops Info Highway)
        // ---------------------------------------------------------------------
        seed_c0_recipe(16'h0001, PAT_PROGA, cfg_proga);
        launch_and_wait(16'h0001, PAT_PROGA, 8'd24, 8'd8, 32'd3, 32'd5, 32'd42);
        cyc_cold = job_cycles;

        exp_sum = 32'd0;
        for (i = 0; i < 16; i = i + 1) begin
            exp_val = gold_proga(a_vals[i], b_vals[i], 32'd3, 32'd5, 32'd42);
            exp_sum = exp_sum + exp_val;
            if (i < 8) read_sram(1'b0, 10'd64 + i[9:0], rd_tmp);
            else       read_sram(1'b1, 10'd64 + i[9:0] - 10'd8, rd_tmp);
            check_eq(rd_tmp, exp_val, "t1_sram_out");
        end
        check_eq(job_merged_sum,              exp_sum,  "t1_merged_sum");
        check_eq({24'd0, c1_hwy_recipe_hits}, 32'd1,    "t1_c1_hwy_hit");
        check_eq({28'd0, c1_recipe_used},     32'd1,    "t1_c1_rec_used");
        check_eq({24'd0, c0_kitchen_runs},    32'd1,    "t1_c0_kit_runs");
        check_eq({24'd0, c1_kitchen_runs},    32'd1,    "t1_c1_kit_runs");
        check_eq({30'd0, c0_dish_conf},       32'd1,    "t1_c0_conf_cool");
        check_eq({30'd0, c1_dish_conf},       32'd1,    "t1_c1_conf_cool");

        // ---------------------------------------------------------------------
        // Test 2: Exact repeat -> BOTH chefs hit Amber Piece Seals (Gear 1 Reheat!)
        // ---------------------------------------------------------------------
        launch_and_wait(16'h0001, PAT_PROGA, 8'd24, 8'd8, 32'd3, 32'd5, 32'd42);
        cyc_reheat = job_cycles;

        check_eq(job_merged_sum,           exp_sum, "t2_reheat_sum");
        check_eq({24'd0, c0_reheat_hits},  32'd1,   "t2_c0_reheat");
        check_eq({24'd0, c1_reheat_hits},  32'd1,   "t2_c1_reheat");
        check_eq({24'd0, c0_kitchen_runs}, 32'd1,   "t2_c0_kit_unchanged");
        check_eq({24'd0, c1_kitchen_runs}, 32'd1,   "t2_c1_kit_unchanged");
        check_eq({30'd0, c0_dish_conf},    32'd2,   "t2_c0_rewarmed");
        check_eq({30'd0, c1_dish_conf},    32'd2,   "t2_c1_rewarmed");
        if (cyc_reheat >= cyc_cold) begin
            $display("FAIL: Gear 1 reheat (%0d cyc) was not faster than cold (%0d cyc)", cyc_reheat, cyc_cold);
            $fatal(1);
        end
        pass_cnt = pass_cnt + 1;

        // ---------------------------------------------------------------------
        // Test 3: Partial repeat -> edit 1 word in Core 1 SRAM (a[10] = a_vals[10] + 100)
        //         Core 0 reheats; Core 1 detects stale Amber Seal and cooks fresh!
        // ---------------------------------------------------------------------
        a_vals[10] = 32'd999;
        write_sram(1'b1, 10'd2, a_vals[10]);

        launch_and_wait(16'h0001, PAT_PROGA, 8'd24, 8'd8, 32'd3, 32'd5, 32'd42);
        cyc_partial = job_cycles;

        exp_sum = 32'd0;
        for (i = 0; i < 16; i = i + 1) begin
            exp_val = gold_proga(a_vals[i], b_vals[i], 32'd3, 32'd5, 32'd42);
            exp_sum = exp_sum + exp_val;
        end
        read_sram(1'b1, 10'd66, rd_tmp); // out[10] is offset 64 + 2 in Core 1 SRAM
        check_eq(rd_tmp, gold_proga(a_vals[10], b_vals[10], 32'd3, 32'd5, 32'd42), "t3_c1_updated_out10");
        check_eq(job_merged_sum,           exp_sum, "t3_partial_sum");
        check_eq({24'd0, c0_reheat_hits},  32'd2,   "t3_c0_reheated");
        check_eq({24'd0, c1_reheat_hits},  32'd1,   "t3_c1_missed_stale");
        check_eq({24'd0, c0_kitchen_runs}, 32'd1,   "t3_c0_no_cook");
        check_eq({24'd0, c1_kitchen_runs}, 32'd2,   "t3_c1_cooked_fresh");
        check_eq({30'd0, c0_dish_conf},    32'd3,   "t3_c0_hot");
        check_eq({30'd0, c1_dish_conf},    32'd1,   "t3_c1_cool");

        // ---------------------------------------------------------------------
        // Test 4: Second recipe (ProgD) seeded on Core 0 ONLY -> Info Highway snoop + Bay B->A swap
        // ---------------------------------------------------------------------
        seed_c0_recipe(16'h0001, PAT_PROGD, cfg_progd);
        launch_and_wait(16'h0001, PAT_PROGD, 8'd16, 8'd8, 32'd0, 32'd0, 32'd0);

        exp_sum = 32'd0;
        for (i = 0; i < 16; i = i + 1) begin
            exp_val = gold_progd(a_vals[i]);
            exp_sum = exp_sum + exp_val;
            if (i < 8) read_sram(1'b0, 10'd64 + i[9:0], rd_tmp);
            else       read_sram(1'b1, 10'd64 + i[9:0] - 10'd8, rd_tmp);
            check_eq(rd_tmp, exp_val, "t4_progd_out");
        end
        check_eq(job_merged_sum,              exp_sum, "t4_progd_sum");
        check_eq({24'd0, c1_hwy_recipe_hits}, 32'd2,   "t4_c1_hwy_hit2");
        check_eq({28'd0, c1_recipe_used},     32'd2,   "t4_c1_rec_used2");

        $display("Cycles: Cold=%0d | Gear1_Reheat=%0d | Partial_1Reheat_1Cook=%0d",
                 cyc_cold, cyc_reheat, cyc_partial);
        $display("[PASS] tb_samber_2chef_ring: %0d checks passed, 0 failed", pass_cnt);
        $finish;
    end

endmodule

`default_nettype wire
