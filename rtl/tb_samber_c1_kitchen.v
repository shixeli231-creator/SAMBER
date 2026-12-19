`timescale 1ns/1ps
`default_nettype none

module tb_samber_c1_kitchen;

    // 3-bit slot opcodes (must match samber_c1_kitchen.v)
    localparam [2:0] OP_PASS_A = 3'd0;
    localparam [2:0] OP_ADD    = 3'd1;
    localparam [2:0] OP_SUB    = 3'd2;
    localparam [2:0] OP_MUL    = 3'd3;
    localparam [2:0] OP_XOR    = 3'd4;
    localparam [2:0] OP_SHRI   = 3'd5;
    localparam [2:0] OP_SHLI   = 3'd6;
    localparam [2:0] OP_AND    = 3'd7;

    reg         clk;
    reg         rst_n;
    reg         bay_b_load_en;
    reg  [63:0] bay_b_load_cfg;
    reg         bay_swap_en;
    wire        bay_a_valid;
    wire        bay_b_valid;

    reg         in_valid;
    reg  [31:0] in0;
    reg  [31:0] in1;
    reg  [31:0] sc0;
    reg  [31:0] sc1;
    reg  [31:0] sc2;

    wire        out_valid;
    wire [31:0] out_data;
    wire        busy;

    integer pass_cnt;
    integer fail_cnt;
    integer k;

    samber_c1_kitchen dut (
        .clk           (clk),
        .rst_n         (rst_n),
        .bay_b_load_en (bay_b_load_en),
        .bay_b_load_cfg(bay_b_load_cfg),
        .bay_swap_en   (bay_swap_en),
        .bay_a_valid   (bay_a_valid),
        .bay_b_valid   (bay_b_valid),
        .in_valid      (in_valid),
        .in0           (in0),
        .in1           (in1),
        .sc0           (sc0),
        .sc1           (sc1),
        .sc2           (sc2),
        .out_valid     (out_valid),
        .out_data      (out_data),
        .busy          (busy)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    // Watchdog timer
    initial begin
        #50000;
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
        reg [31:0] m1;
        reg [31:0] m2;
        reg [31:0] sh;
        begin
            m1 = a * k1;
            m2 = b * k2;
            sh = $signed(a) >>> 2;
            gold_proga = ((m1 + m2) ^ sh) + k3;
        end
    endfunction

    function [31:0] gold_progd;
        input [31:0] a;
        reg [31:0] sq;
        begin
            sq = a * a;
            gold_progd = sq ^ 32'h0000_005A;
        end
    endfunction

    task check1;
        input       actual;
        input       expected;
        input [255:0] label;
        begin
            if (actual === expected) begin
                pass_cnt = pass_cnt + 1;
            end else begin
                fail_cnt = fail_cnt + 1;
                $display("FAIL [%0s]: got %b, expected %b", label, actual, expected);
                $fatal(1);
            end
        end
    endtask

    task check32;
        input [31:0] actual;
        input [31:0] expected;
        input [255:0] label;
        begin
            if (actual === expected) begin
                pass_cnt = pass_cnt + 1;
            end else begin
                fail_cnt = fail_cnt + 1;
                $display("FAIL [%0s]: got 32'h%08h, expected 32'h%08h", label, actual, expected);
                $fatal(1);
            end
        end
    endtask

    // Real recipes from samber_crystallizer.mjs
    reg [63:0] cfg_proga;
    reg [63:0] cfg_progd;
    reg [63:0] cfg_ops;
    reg [31:0] exp_fifo [0:31];
    integer    wr_idx;
    integer    rd_idx;

    // Input vectors for Tests 2, 3, 4
    reg [31:0] vec_a [0:15];
    reg [31:0] vec_b [0:15];

    initial begin
        pass_cnt       = 0;
        fail_cnt       = 0;
        rst_n          = 1'b0;
        bay_b_load_en  = 1'b0;
        bay_b_load_cfg = 64'd0;
        bay_swap_en    = 1'b0;
        in_valid       = 1'b0;
        in0            = 32'd0;
        in1            = 32'd0;
        sc0            = 32'd0;
        sc1            = 32'd0;
        sc2            = 32'd0;
        wr_idx         = 0;
        rd_idx         = 0;

        // ProgA: ((in0*sc0 + in1*sc1) ^ (in0 >>> 2)) + sc2
        cfg_proga = pack_cfg(
            1'b1, 1'b1, 8'd2,
            slot9(OP_ADD,    3'd6, 3'd0), // S2B: s2a_comb + r2_sc2
            slot9(OP_XOR,    3'd1, 3'd0), // S2A: r_s1a ^ r_s1b
            slot9(OP_SHRI,   3'd7, 3'd2), // S1B: r1_in0 >>> r1_imm (2)
            slot9(OP_ADD,    3'd1, 3'd0), // S1A: r_s0a + r_s0b
            slot9(OP_MUL,    3'd3, 3'd1), // S0B: in1 * sc1
            slot9(OP_MUL,    3'd2, 3'd0)  // S0A: in0 * sc0
        );

        // ProgD: (in0 * in0) ^ 0x5A
        cfg_progd = pack_cfg(
            1'b1, 1'b0, 8'h5A,
            slot9(OP_PASS_A, 3'd0, 3'd0), // S2B unused
            slot9(OP_PASS_A, 3'd0, 3'd0), // S2A: r_s1a
            slot9(OP_PASS_A, 3'd0, 3'd0), // S1B unused
            slot9(OP_XOR,    3'd7, 3'd0), // S1A: r_s0a ^ r1_imm (0x5A)
            slot9(OP_PASS_A, 3'd6, 3'd6), // S0B unused
            slot9(OP_MUL,    3'd0, 3'd0)  // S0A: in0 * in0
        );

        // All remaining opcodes test: (((in0 - in1) << 3) & sc0)
        cfg_ops = pack_cfg(
            1'b1, 1'b0, 8'd3,
            slot9(OP_PASS_A, 3'd0, 3'd0),
            slot9(OP_AND,    3'd4, 3'd0), // S2A: r_s1a & r2_sc0
            slot9(OP_PASS_A, 3'd0, 3'd0),
            slot9(OP_SHLI,   3'd7, 3'd0), // S1A: r_s0a << r1_imm (3)
            slot9(OP_PASS_A, 3'd6, 3'd6),
            slot9(OP_SUB,    3'd1, 3'd0)  // S0A: in0 - in1
        );

        for (k = 0; k < 16; k = k + 1) begin
            vec_a[k] = (k == 3) ? 32'hFFFF_FFF0 :
                       (k == 7) ? 32'h8000_0004 :
                                  (k * 17 + 5);
            vec_b[k] = (k == 5) ? 32'hFFFF_FFD3 : (k * 29 + 11);
        end

        // ---------------------------------------------------------------------
        // Test 1: Reset & unconfigured Bay A guard
        // ---------------------------------------------------------------------
        in_valid = 1'b1;
        in0      = 32'h1234_5678;
        repeat (2) @(posedge clk);
        #1;
        check1(bay_a_valid, 1'b0, "t1_rst_bay_a_valid");
        check1(bay_b_valid, 1'b0, "t1_rst_bay_b_valid");
        check1(out_valid,   1'b0, "t1_rst_out_valid");
        check1(busy,        1'b0, "t1_rst_busy");
        check32(out_data,  32'd0, "t1_rst_out_data");

        // Release reset with Bay A still invalid -> in_valid must be ignored
        @(negedge clk);
        rst_n    = 1'b1;
        in_valid = 1'b1;
        in0      = 32'd99;
        repeat (4) begin
            @(posedge clk);
            #1;
            check1(out_valid, 1'b0, "t1_unconf_ignore");
            check1(busy,      1'b0, "t1_unconf_not_busy");
        end
        @(negedge clk);
        in_valid = 1'b0;

        // ---------------------------------------------------------------------
        // Test 2: Load ProgA into Bay B, swap into Bay A, stream 16 chunks
        // ---------------------------------------------------------------------
        @(negedge clk);
        bay_b_load_en  = 1'b1;
        bay_b_load_cfg = cfg_proga;
        @(posedge clk);
        #1;
        check1(bay_a_valid, 1'b0, "t2_pre_swap_a");
        check1(bay_b_valid, 1'b1, "t2_pre_swap_b");

        @(negedge clk);
        bay_b_load_en = 1'b0;
        bay_swap_en   = 1'b1;
        @(posedge clk);
        #1;
        check1(bay_a_valid, 1'b1, "t2_post_swap_a");
        check1(bay_b_valid, 1'b0, "t2_post_swap_b");

        @(negedge clk);
        bay_swap_en = 1'b0;
        sc0         = 32'd3;
        sc1         = 32'd5;
        sc2         = 32'd42;
        wr_idx      = 0;
        rd_idx      = 0;

        for (k = 0; k < 16; k = k + 1) begin
            in_valid = 1'b1;
            in0      = vec_a[k];
            in1      = vec_b[k];
            exp_fifo[wr_idx] = gold_proga(vec_a[k], vec_b[k], 32'd3, 32'd5, 32'd42);
            wr_idx   = wr_idx + 1;
            @(posedge clk);
            #1;
            if (k < 4) begin
                check1(out_valid, 1'b0, "t2_pipe_fill_wait");
            end else begin
                check1(out_valid, 1'b1, "t2_pipe_stream_v");
                check32(out_data, exp_fifo[rd_idx], "t2_proga_data");
                rd_idx = rd_idx + 1;
            end
            @(negedge clk);
        end
        // Drain remaining 4 chunks
        in_valid = 1'b0;
        repeat (4) begin
            @(posedge clk);
            #1;
            check1(out_valid, 1'b1, "t2_drain_v");
            check32(out_data, exp_fifo[rd_idx], "t2_proga_drain");
            rd_idx = rd_idx + 1;
            @(negedge clk);
        end
        @(posedge clk);
        #1;
        check1(out_valid, 1'b0, "t2_drained_idle");
        check1(busy,      1'b0, "t2_not_busy");

        // ---------------------------------------------------------------------
        // Test 3: Background Bay B prep + ZERO-BUBBLE 1-tick swap (ProgA -> ProgD)
        // ---------------------------------------------------------------------
        wr_idx = 0;
        rd_idx = 0;
        for (k = 0; k < 16; k = k + 1) begin
            @(negedge clk);
            bay_b_load_en  = (k == 2); // Silently load ProgD into Bay B mid-stream!
            bay_b_load_cfg = cfg_progd;
            bay_swap_en    = (k == 7); // Swap right after ProgA chunk 7 launches!
            in_valid       = 1'b1;
            if (k < 8) begin
                in0 = vec_a[k];
                in1 = vec_b[k];
                sc0 = 32'd7;
                sc1 = 32'd9;
                sc2 = 32'd100;
                exp_fifo[wr_idx] = gold_proga(vec_a[k], vec_b[k], 32'd7, 32'd9, 32'd100);
            end else begin
                in0 = vec_a[k - 8];
                in1 = 32'd0;
                exp_fifo[wr_idx] = gold_progd(vec_a[k - 8]);
            end
            wr_idx = wr_idx + 1;

            @(posedge clk);
            #1;
            if (k >= 4) begin
                check1(out_valid, 1'b1, "t3_zero_bubble_v");
                check32(out_data, exp_fifo[rd_idx], "t3_zero_bubble_d");
                rd_idx = rd_idx + 1;
            end
        end
        @(negedge clk);
        bay_swap_en = 1'b0;
        in_valid    = 1'b0;
        repeat (4) begin
            @(posedge clk);
            #1;
            check1(out_valid, 1'b1, "t3_drain_v");
            check32(out_data, exp_fifo[rd_idx], "t3_drain_d");
            rd_idx = rd_idx + 1;
            @(negedge clk);
        end

        // ---------------------------------------------------------------------
        // Test 4: Swap back without reloading -> ProgA preserved in Bay B!
        // ---------------------------------------------------------------------
        @(negedge clk);
        bay_swap_en = 1'b1;
        @(posedge clk);
        #1;
        check1(bay_a_valid, 1'b1, "t4_swap_back_a");
        check1(bay_b_valid, 1'b1, "t4_swap_back_b");

        @(negedge clk);
        bay_swap_en = 1'b0;
        in_valid    = 1'b1;
        in0         = 32'd25;
        in1         = 32'd14;
        sc0         = 32'd3;
        sc1         = 32'd5;
        sc2         = 32'd42;
        @(posedge clk);
        @(negedge clk);
        in_valid = 1'b0;
        repeat (4) @(posedge clk);
        #1;
        check1(out_valid, 1'b1, "t4_proga_reused_v");
        check32(out_data, gold_proga(32'd25, 32'd14, 32'd3, 32'd5, 32'd42), "t4_proga_reused_d");

        // ---------------------------------------------------------------------
        // Test 5: Simultaneous bay_b_load_en + bay_swap_en (SUB, SHLI, AND)
        //         + mid-run reset clears both bays and pipeline
        // ---------------------------------------------------------------------
        @(negedge clk);
        bay_b_load_en  = 1'b1;
        bay_b_load_cfg = cfg_ops;
        bay_swap_en    = 1'b1;
        @(posedge clk);
        #1;
        check1(bay_a_valid, 1'b1, "t5_loadswap_a");
        check1(bay_b_valid, 1'b1, "t5_loadswap_b");

        @(negedge clk);
        bay_b_load_en = 1'b0;
        bay_swap_en   = 1'b0;
        in_valid      = 1'b1;
        in0           = 32'd40;
        in1           = 32'd13;
        sc0           = 32'h0000_00F8;
        @(posedge clk);
        @(negedge clk);
        in_valid = 1'b0;
        repeat (4) @(posedge clk);
        #1;
        check1(out_valid, 1'b1, "t5_ops_v");
        check32(out_data, (((32'd40 - 32'd13) << 3) & 32'h0000_00F8), "t5_ops_d");

        // Mid-run reset clears both bays and output
        @(negedge clk);
        in_valid = 1'b1;
        @(posedge clk); // Load Stage 0
        @(negedge clk);
        rst_n = 1'b0;
        @(posedge clk);
        #1;
        check1(bay_a_valid, 1'b0, "t5_rst_a");
        check1(bay_b_valid, 1'b0, "t5_rst_b");
        check1(out_valid,   1'b0, "t5_rst_out_v");
        check1(busy,        1'b0, "t5_rst_busy");

        $display("[PASS] tb_samber_c1_kitchen: %0d checks passed, %0d failed", pass_cnt, fail_cnt);
        $finish;
    end

endmodule

`default_nettype wire
