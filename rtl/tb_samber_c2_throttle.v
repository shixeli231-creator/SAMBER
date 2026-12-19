`timescale 1ns/1ps
`default_nettype none

module tb_samber_c2_throttle;

    localparam integer MIN_RECIPE_OPS = 8;
    localparam integer MIN_FREEZE_OPS = 16;
    localparam integer HALF_CLK       = 5;

    localparam [1:0] PROBE_NONE    = 2'd0;
    localparam [1:0] PROBE_L1_ONLY = 2'd1;
    localparam [1:0] PROBE_ALL     = 2'd2;

    localparam [1:0] GEAR_IDLE      = 2'd0;
    localparam [1:0] GEAR_1_REHEAT  = 2'd1;
    localparam [1:0] GEAR_2_KITCHEN = 2'd2;
    localparam [1:0] GEAR_3_STOVE   = 2'd3;

    localparam [1:0] CONF_COLD = 2'd0;
    localparam [1:0] CONF_COOL = 2'd1;
    localparam [1:0] CONF_WARM = 2'd2;
    localparam [1:0] CONF_HOT  = 2'd3;

    reg        clk;
    reg        rst_n;
    reg        req_valid;
    reg        req_is_pure;
    reg  [7:0] req_op_count;
    wire [1:0] probe_mode;
    wire       dish_bypassed;
    wire       is_cold_sample;
    reg        fb_valid;
    reg        fb_hit;
    reg        res_valid;
    reg        res_is_pure;
    reg  [7:0] res_op_count;
    reg        res_fits_kitchen;
    reg        res_recipe_known;
    reg        res_dish_hit;
    wire [1:0] gear_sel;
    wire       freeze_recipe_en;
    wire       freeze_dish_en;
    wire       kitchen_overflow;
    wire [1:0] dish_conf;
    wire [2:0] cold_sample_cnt;

    integer        pass_cnt;
    integer        fail_cnt;
    integer        k;
    integer        fi;
    integer        oi;
    integer        vec_cnt;
    reg [2:0]      cur_cnt;
    reg [4:0]      flags;
    reg [7:0]      op_vals [0:8];
    reg [7:0]      cur_op;
    reg            g_g1;
    reg            g_g2;
    reg            g_g3;
    reg [1:0]      exp_gear;
    reg            exp_frz_rec;
    reg            exp_frz_dish;
    reg            exp_ovf;
    reg [8*64-1:0] lbl;

    samber_c2_throttle #(
        .MIN_RECIPE_OPS (MIN_RECIPE_OPS),
        .MIN_FREEZE_OPS (MIN_FREEZE_OPS)
    ) dut (
        .clk              (clk),
        .rst_n            (rst_n),
        .req_valid        (req_valid),
        .req_is_pure      (req_is_pure),
        .req_op_count     (req_op_count),
        .probe_mode       (probe_mode),
        .dish_bypassed    (dish_bypassed),
        .is_cold_sample   (is_cold_sample),
        .fb_valid         (fb_valid),
        .fb_hit           (fb_hit),
        .res_valid        (res_valid),
        .res_is_pure      (res_is_pure),
        .res_op_count     (res_op_count),
        .res_fits_kitchen (res_fits_kitchen),
        .res_recipe_known (res_recipe_known),
        .res_dish_hit     (res_dish_hit),
        .gear_sel         (gear_sel),
        .freeze_recipe_en (freeze_recipe_en),
        .freeze_dish_en   (freeze_dish_en),
        .kitchen_overflow (kitchen_overflow),
        .dish_conf        (dish_conf),
        .cold_sample_cnt  (cold_sample_cnt)
    );

    initial begin
        clk = 1'b0;
        forever #(HALF_CLK) clk = ~clk;
    end

    initial begin
        #100000;
        $display("[FAIL] tb_samber_c2_throttle: simulation timeout at t=%0t", $time);
        $fatal(1);
    end

    task clear_inputs;
        begin
            req_valid        = 1'b0;
            req_is_pure      = 1'b0;
            req_op_count     = 8'd0;
            fb_valid         = 1'b0;
            fb_hit           = 1'b0;
            res_valid        = 1'b0;
            res_is_pure      = 1'b0;
            res_op_count     = 8'd0;
            res_fits_kitchen = 1'b0;
            res_recipe_known = 1'b0;
            res_dish_hit     = 1'b0;
        end
    endtask

    task check_u1(input actual, input expected, input [8*64-1:0] msg, input [8*20-1:0] field);
        begin
            if (actual === expected) begin
                pass_cnt = pass_cnt + 1;
            end else begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] t=%0t %0s (%0s): exp=%b got=%b",
                         $time, msg, field, expected, actual);
                $fatal(1);
            end
        end
    endtask

    task check_u2(input [1:0] actual, input [1:0] expected,
                  input [8*64-1:0] msg, input [8*20-1:0] field);
        begin
            if (actual === expected) begin
                pass_cnt = pass_cnt + 1;
            end else begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] t=%0t %0s (%0s): exp=%0d (%b) got=%0d (%b)",
                         $time, msg, field, expected, expected, actual, actual);
                $fatal(1);
            end
        end
    endtask

    task check_u3(input [2:0] actual, input [2:0] expected,
                  input [8*64-1:0] msg, input [8*20-1:0] field);
        begin
            if (actual === expected) begin
                pass_cnt = pass_cnt + 1;
            end else begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] t=%0t %0s (%0s): exp=%0d (%b) got=%0d (%b)",
                         $time, msg, field, expected, expected, actual, actual);
                $fatal(1);
            end
        end
    endtask

    task check_stage_a(
        input [1:0]      exp_probe,
        input            exp_bypass,
        input            exp_sample,
        input [8*64-1:0] msg
    );
        begin
            check_u2(probe_mode,     exp_probe,  msg, "probe_mode");
            check_u1(dish_bypassed,  exp_bypass, msg, "dish_bypassed");
            check_u1(is_cold_sample, exp_sample, msg, "is_cold_sample");
        end
    endtask

    task check_state(
        input [1:0]      exp_conf,
        input [2:0]      exp_cnt,
        input [8*64-1:0] msg
    );
        begin
            check_u2(dish_conf,       exp_conf, msg, "dish_conf");
            check_u3(cold_sample_cnt, exp_cnt,  msg, "cold_sample_cnt");
        end
    endtask

    task check_stage_c(
        input [1:0]      exp_g,
        input            exp_fr,
        input            exp_fd,
        input            exp_ko,
        input [8*64-1:0] msg
    );
        begin
            check_u2(gear_sel,         exp_g,  msg, "gear_sel");
            check_u1(freeze_recipe_en, exp_fr, msg, "freeze_recipe_en");
            check_u1(freeze_dish_en,   exp_fd, msg, "freeze_dish_en");
            check_u1(kitchen_overflow, exp_ko, msg, "kitchen_overflow");
        end
    endtask

    task step_req(
        input            rv,
        input            rp,
        input [7:0]      ro,
        input            fv,
        input            fh,
        input [1:0]      exp_probe,
        input            exp_bypass,
        input            exp_sample,
        input [1:0]      exp_conf,
        input [2:0]      exp_cnt,
        input [8*64-1:0] msg
    );
        begin
            @(negedge clk);
            req_valid    = rv;
            req_is_pure  = rp;
            req_op_count = ro;
            fb_valid     = fv;
            fb_hit       = fh;
            #1;
            check_stage_a(exp_probe, exp_bypass, exp_sample, msg);
            @(posedge clk);
            #1;
            check_state(exp_conf, exp_cnt, msg);
        end
    endtask

    task step_fb(
        input            fv,
        input            fh,
        input [1:0]      exp_conf,
        input [2:0]      exp_cnt,
        input [8*64-1:0] msg
    );
        begin
            @(negedge clk);
            req_valid    = 1'b0;
            req_is_pure  = 1'b0;
            req_op_count = 8'd0;
            fb_valid     = fv;
            fb_hit       = fh;
            #1;
            check_stage_a(PROBE_NONE, 1'b0, 1'b0, msg);
            @(posedge clk);
            #1;
            check_state(exp_conf, exp_cnt, msg);
        end
    endtask

    initial begin
        pass_cnt = 0;
        fail_cnt = 0;
        vec_cnt  = 0;

        op_vals[0] = 8'd0;
        op_vals[1] = 8'd4;
        op_vals[2] = 8'd7;
        op_vals[3] = 8'd8;
        op_vals[4] = 8'd12;
        op_vals[5] = 8'd15;
        op_vals[6] = 8'd16;
        op_vals[7] = 8'd24;
        op_vals[8] = 8'd255;

        rst_n = 1'b0;
        clear_inputs();

        // ---------------------------------------------------------------------
        // Test 1: Reset with active inputs held during reset
        // ---------------------------------------------------------------------
        @(negedge clk);
        rst_n            = 1'b0;
        req_valid        = 1'b1;
        req_is_pure      = 1'b1;
        req_op_count     = 8'd24;
        fb_valid         = 1'b1;
        fb_hit           = 1'b0;
        res_valid        = 1'b1;
        res_is_pure      = 1'b1;
        res_op_count     = 8'd24;
        res_fits_kitchen = 1'b1;
        res_recipe_known = 1'b1;
        res_dish_hit     = 1'b1;
        @(posedge clk);
        #1;
        check_state(CONF_WARM, 3'd0, "T1 reset active with fb_hit=0");

        @(negedge clk);
        rst_n        = 1'b0;
        req_valid    = 1'b1;
        req_is_pure  = 1'b1;
        req_op_count = 8'd32;
        fb_valid     = 1'b1;
        fb_hit       = 1'b1;
        @(posedge clk);
        #1;
        check_state(CONF_WARM, 3'd0, "T1 reset active with fb_hit=1");

        @(negedge clk);
        rst_n = 1'b1;
        clear_inputs();
        #1;
        check_stage_a(PROBE_NONE, 1'b0, 1'b0, "T1 post-reset idle Stage A");
        check_stage_c(GEAR_IDLE, 1'b0, 1'b0, 1'b0, "T1 post-reset idle Stage C");
        @(posedge clk);
        #1;
        check_state(CONF_WARM, 3'd0, "T1 post-reset state");

        // ---------------------------------------------------------------------
        // Test 2: Stage A threshold & purity gating (at dish_conf = Warm = 2)
        // ---------------------------------------------------------------------
        step_req(1'b0, 1'b1, 8'd32,  1'b0, 1'b0, PROBE_NONE, 1'b0, 1'b0, CONF_WARM, 3'd0, "T2 req_valid=0 op=32");
        step_req(1'b1, 1'b0, 8'd32,  1'b0, 1'b0, PROBE_NONE, 1'b0, 1'b0, CONF_WARM, 3'd0, "T2 impure op=32");
        step_req(1'b1, 1'b1, 8'd0,   1'b0, 1'b0, PROBE_NONE, 1'b0, 1'b0, CONF_WARM, 3'd0, "T2 pure op=0");
        step_req(1'b1, 1'b1, 8'd7,   1'b0, 1'b0, PROBE_NONE, 1'b0, 1'b0, CONF_WARM, 3'd0, "T2 pure op=7");
        step_req(1'b1, 1'b1, 8'd8,   1'b0, 1'b0, PROBE_NONE, 1'b0, 1'b0, CONF_WARM, 3'd0, "T2 pure op=8");
        step_req(1'b1, 1'b1, 8'd15,  1'b0, 1'b0, PROBE_NONE, 1'b0, 1'b0, CONF_WARM, 3'd0, "T2 pure op=15");
        step_req(1'b1, 1'b1, 8'd16,  1'b0, 1'b0, PROBE_ALL,  1'b0, 1'b0, CONF_WARM, 3'd0, "T2 pure op=16");
        step_req(1'b1, 1'b1, 8'd24,  1'b0, 1'b0, PROBE_ALL,  1'b0, 1'b0, CONF_WARM, 3'd0, "T2 pure op=24");
        step_req(1'b1, 1'b1, 8'd255, 1'b0, 1'b0, PROBE_ALL,  1'b0, 1'b0, CONF_WARM, 3'd0, "T2 pure op=255");

        // ---------------------------------------------------------------------
        // Test 3: 2-bit saturating confidence transitions & fb_valid gating
        // ---------------------------------------------------------------------
        step_fb(1'b0, 1'b1, CONF_WARM, 3'd0, "T3 fb_valid=0 hit=1 at conf=2");
        step_fb(1'b0, 1'b0, CONF_WARM, 3'd0, "T3 fb_valid=0 hit=0 at conf=2");

        step_fb(1'b1, 1'b1, CONF_HOT,  3'd0, "T3 hit 2->3");
        step_req(1'b1, 1'b1, 8'd24, 1'b0, 1'b0, PROBE_ALL, 1'b0, 1'b0, CONF_HOT, 3'd0, "T3 probe at conf=3");
        step_fb(1'b1, 1'b1, CONF_HOT,  3'd0, "T3 hit 3->3 saturate");
        step_req(1'b1, 1'b1, 8'd24, 1'b0, 1'b0, PROBE_ALL, 1'b0, 1'b0, CONF_HOT, 3'd0, "T3 probe at conf=3 sat");

        step_fb(1'b1, 1'b0, CONF_WARM, 3'd0, "T3 miss 3->2");
        step_req(1'b1, 1'b1, 8'd24, 1'b0, 1'b0, PROBE_ALL, 1'b0, 1'b0, CONF_WARM, 3'd0, "T3 probe at conf=2");

        step_fb(1'b1, 1'b0, CONF_COOL, 3'd0, "T3 miss 2->1");
        step_fb(1'b0, 1'b1, CONF_COOL, 3'd0, "T3 fb_valid=0 hit=1 at conf=1");
        step_fb(1'b0, 1'b0, CONF_COOL, 3'd0, "T3 fb_valid=0 hit=0 at conf=1");
        step_req(1'b1, 1'b1, 8'd24, 1'b0, 1'b0, PROBE_L1_ONLY, 1'b0, 1'b0, CONF_COOL, 3'd0, "T3 probe at conf=1");
        step_req(1'b1, 1'b1, 8'd15, 1'b0, 1'b0, PROBE_NONE,    1'b0, 1'b0, CONF_COOL, 3'd0, "T3 inelig at conf=1");

        step_fb(1'b1, 1'b0, CONF_COLD, 3'd0, "T3 miss 1->0");
        step_req(1'b1, 1'b1, 8'd24, 1'b0, 1'b0, PROBE_NONE, 1'b1, 1'b0, CONF_COLD, 3'd1, "T3 probe at conf=0 bypassed");
        step_fb(1'b1, 1'b0, CONF_COLD, 3'd1, "T3 miss 0->0 saturate");
        step_fb(1'b0, 1'b1, CONF_COLD, 3'd1, "T3 fb_valid=0 hit=1 at conf=0");
        step_fb(1'b0, 1'b0, CONF_COLD, 3'd1, "T3 fb_valid=0 hit=0 at conf=0");

        // Return cleanly to (conf=0, cnt=0) for Test 4
        step_fb(1'b1, 1'b1, CONF_COOL, 3'd0, "T3->T4 clear cnt via hit");
        step_fb(1'b1, 1'b0, CONF_COLD, 3'd0, "T3->T4 back to cold");

        // ---------------------------------------------------------------------
        // Test 4: Cold-streak 1-in-8 sampling cadence & ineligible gating
        // ---------------------------------------------------------------------
        cur_cnt = 3'd0;
        for (k = 0; k < 16; k = k + 1) begin
            $sformat(lbl, "T4 cold req %0d (cnt=%0d)", k + 1, cur_cnt);
            if (cur_cnt == 3'd7) begin
                step_req(1'b1, 1'b1, 8'd24, 1'b0, 1'b0,
                         PROBE_L1_ONLY, 1'b0, 1'b1,
                         CONF_COLD, 3'd0, lbl);
            end else begin
                step_req(1'b1, 1'b1, 8'd24, 1'b0, 1'b0,
                         PROBE_NONE, 1'b1, 1'b0,
                         CONF_COLD, cur_cnt + 3'd1, lbl);
            end
            cur_cnt = cur_cnt + 3'd1;
        end

        // Advance cnt to 3, then confirm ineligible requests do not advance cnt
        step_req(1'b1, 1'b1, 8'd16, 1'b0, 1'b0, PROBE_NONE, 1'b1, 1'b0, CONF_COLD, 3'd1, "T4 adv cnt 0->1");
        step_req(1'b1, 1'b1, 8'd16, 1'b0, 1'b0, PROBE_NONE, 1'b1, 1'b0, CONF_COLD, 3'd2, "T4 adv cnt 1->2");
        step_req(1'b1, 1'b1, 8'd16, 1'b0, 1'b0, PROBE_NONE, 1'b1, 1'b0, CONF_COLD, 3'd3, "T4 adv cnt 2->3");

        step_req(1'b1, 1'b1, 8'd8,  1'b0, 1'b0, PROBE_NONE, 1'b0, 1'b0, CONF_COLD, 3'd3, "T4 inelig op=8 hold 3");
        step_req(1'b1, 1'b1, 8'd15, 1'b0, 1'b0, PROBE_NONE, 1'b0, 1'b0, CONF_COLD, 3'd3, "T4 inelig op=15 hold 3");
        step_req(1'b1, 1'b0, 8'd32, 1'b0, 1'b0, PROBE_NONE, 1'b0, 1'b0, CONF_COLD, 3'd3, "T4 inelig pure=0 hold 3");
        step_req(1'b0, 1'b1, 8'd32, 1'b0, 1'b0, PROBE_NONE, 1'b0, 1'b0, CONF_COLD, 3'd3, "T4 inelig valid=0 hold 3");

        // Advance cnt to 7, confirm ineligible requests neither sample nor advance cnt
        step_req(1'b1, 1'b1, 8'd16, 1'b0, 1'b0, PROBE_NONE, 1'b1, 1'b0, CONF_COLD, 3'd4, "T4 adv cnt 3->4");
        step_req(1'b1, 1'b1, 8'd16, 1'b0, 1'b0, PROBE_NONE, 1'b1, 1'b0, CONF_COLD, 3'd5, "T4 adv cnt 4->5");
        step_req(1'b1, 1'b1, 8'd16, 1'b0, 1'b0, PROBE_NONE, 1'b1, 1'b0, CONF_COLD, 3'd6, "T4 adv cnt 5->6");
        step_req(1'b1, 1'b1, 8'd16, 1'b0, 1'b0, PROBE_NONE, 1'b1, 1'b0, CONF_COLD, 3'd7, "T4 adv cnt 6->7");

        step_req(1'b1, 1'b1, 8'd15, 1'b0, 1'b0, PROBE_NONE, 1'b0, 1'b0, CONF_COLD, 3'd7, "T4 inelig op=15 at cnt=7");
        step_req(1'b1, 1'b0, 8'd32, 1'b0, 1'b0, PROBE_NONE, 1'b0, 1'b0, CONF_COLD, 3'd7, "T4 inelig pure=0 at cnt=7");
        step_req(1'b0, 1'b1, 8'd32, 1'b0, 1'b0, PROBE_NONE, 1'b0, 1'b0, CONF_COLD, 3'd7, "T4 inelig valid=0 at cnt=7");

        // Next eligible request triggers sample and wraps cnt to 0
        step_req(1'b1, 1'b1, 8'd24, 1'b0, 1'b0, PROBE_L1_ONLY, 1'b0, 1'b1, CONF_COLD, 3'd0, "T4 sample after hold");

        // ---------------------------------------------------------------------
        // Test 5: Re-warm & simultaneous fb_hit + cold req_valid priority
        // ---------------------------------------------------------------------
        // Cold-state miss simultaneously with eligible req: conf stays 0, cnt still advances
        step_req(1'b1, 1'b1, 8'd24, 1'b1, 1'b0, PROBE_NONE, 1'b1, 1'b0, CONF_COLD, 3'd1, "T5 cold miss + req adv 0->1");
        step_req(1'b1, 1'b1, 8'd24, 1'b0, 1'b0, PROBE_NONE, 1'b1, 1'b0, CONF_COLD, 3'd2, "T5 adv cnt 1->2");
        step_req(1'b1, 1'b1, 8'd24, 1'b0, 1'b0, PROBE_NONE, 1'b1, 1'b0, CONF_COLD, 3'd3, "T5 adv cnt 2->3");
        step_req(1'b1, 1'b1, 8'd24, 1'b0, 1'b0, PROBE_NONE, 1'b1, 1'b0, CONF_COLD, 3'd4, "T5 adv cnt 3->4");

        // Simultaneous fb_valid=1, fb_hit=1 and cold eligible req at cnt=4: hit priority resets cnt
        step_req(1'b1, 1'b1, 8'd24, 1'b1, 1'b1, PROBE_NONE, 1'b1, 1'b0, CONF_COOL, 3'd0, "T5 sim hit+req priority");

        // Confirm re-warmed behavior (conf=1 -> L1_ONLY) and cnt stays 0
        step_req(1'b1, 1'b1, 8'd24, 1'b0, 1'b0, PROBE_L1_ONLY, 1'b0, 1'b0, CONF_COOL, 3'd0, "T5 rewarmed probe L1");

        // Verify upward ramp 1->2->3
        step_fb(1'b1, 1'b1, CONF_WARM, 3'd0, "T5 ramp hit 1->2");
        step_fb(1'b1, 1'b1, CONF_HOT,  3'd0, "T5 ramp hit 2->3");

        // Drop back to cold and verify cold-state sample miss keeps conf=0
        step_fb(1'b1, 1'b0, CONF_WARM, 3'd0, "T5 drop 3->2");
        step_fb(1'b1, 1'b0, CONF_COOL, 3'd0, "T5 drop 2->1");
        step_fb(1'b1, 1'b0, CONF_COLD, 3'd0, "T5 drop 1->0");
        cur_cnt = 3'd0;
        for (k = 0; k < 7; k = k + 1) begin
            $sformat(lbl, "T5 cold pre-sample %0d", k + 1);
            step_req(1'b1, 1'b1, 8'd24, 1'b0, 1'b0, PROBE_NONE, 1'b1, 1'b0, CONF_COLD, cur_cnt + 3'd1, lbl);
            cur_cnt = cur_cnt + 3'd1;
        end
        step_req(1'b1, 1'b1, 8'd24, 1'b0, 1'b0, PROBE_L1_ONLY, 1'b0, 1'b1, CONF_COLD, 3'd0, "T5 cold sample at cnt=7");
        step_fb(1'b1, 1'b0, CONF_COLD, 3'd0, "T5 cold sample miss stays 0");

        // ---------------------------------------------------------------------
        // Test 6: Exhaustive Stage C truth table (32 flag combos x 9 ops = 288)
        // ---------------------------------------------------------------------
        flags = 5'd0;
        for (fi = 0; fi < 32; fi = fi + 1) begin
            for (oi = 0; oi < 9; oi = oi + 1) begin
                cur_op = op_vals[oi];
                @(negedge clk);
                req_valid        = 1'b0;
                req_is_pure      = 1'b0;
                req_op_count     = 8'd0;
                fb_valid         = 1'b0;
                fb_hit           = 1'b0;
                res_valid        = flags[4];
                res_is_pure      = flags[3];
                res_fits_kitchen = flags[2];
                res_recipe_known = flags[1];
                res_dish_hit     = flags[0];
                res_op_count     = cur_op;
                #1;

                g_g1 = flags[4] && flags[3] && (cur_op >= 8'd16) && flags[0];
                g_g2 = flags[4] && !g_g1 && flags[3] && (cur_op >= 8'd8) && flags[2] && flags[1];
                g_g3 = flags[4] && !g_g1 && !g_g2;

                if (g_g1)      exp_gear = GEAR_1_REHEAT;
                else if (g_g2) exp_gear = GEAR_2_KITCHEN;
                else if (g_g3) exp_gear = GEAR_3_STOVE;
                else           exp_gear = GEAR_IDLE;

                exp_frz_rec  = g_g3 && flags[3] && (cur_op >= 8'd8) && flags[2] && !flags[1];
                exp_frz_dish = (g_g2 || g_g3) && flags[3] && (cur_op >= 8'd16);
                exp_ovf      = g_g3 && flags[3] && (cur_op >= 8'd8) && !flags[2];

                $sformat(lbl, "T6 f=%b op=%0d", flags, cur_op);
                check_stage_c(exp_gear, exp_frz_rec, exp_frz_dish, exp_ovf, lbl);
                vec_cnt = vec_cnt + 1;

                @(posedge clk);
                #1;
                check_state(CONF_COLD, 3'd0, lbl);
            end
            flags = flags + 5'd1;
        end

        if (vec_cnt === 288) begin
            pass_cnt = pass_cnt + 1;
        end else begin
            fail_cnt = fail_cnt + 1;
            $display("[FAIL] T6 vector count: exp=288 got=%0d", vec_cnt);
            $fatal(1);
        end

        @(negedge clk);
        clear_inputs();
        #1;
        check_stage_c(GEAR_IDLE, 1'b0, 1'b0, 1'b0, "T6 clear idle");

        // ---------------------------------------------------------------------
        // Test 7: Mid-run synchronous reset from (conf=0, cnt=5)
        // ---------------------------------------------------------------------
        cur_cnt = 3'd0;
        for (k = 0; k < 5; k = k + 1) begin
            $sformat(lbl, "T7 adv cnt %0d->%0d", cur_cnt, cur_cnt + 3'd1);
            step_req(1'b1, 1'b1, 8'd24, 1'b0, 1'b0, PROBE_NONE, 1'b1, 1'b0, CONF_COLD, cur_cnt + 3'd1, lbl);
            cur_cnt = cur_cnt + 3'd1;
        end

        @(negedge clk);
        rst_n        = 1'b0;
        req_valid    = 1'b1;
        req_is_pure  = 1'b1;
        req_op_count = 8'd24;
        fb_valid     = 1'b1;
        fb_hit       = 1'b0;
        #1;
        // Must remain unchanged before posedge clk (synchronous reset)
        check_state(CONF_COLD, 3'd5, "T7 sync rst pre-posedge hold");
        @(posedge clk);
        #1;
        check_state(CONF_WARM, 3'd0, "T7 sync rst post-posedge");

        @(negedge clk);
        rst_n = 1'b1;
        clear_inputs();
        #1;
        check_stage_a(PROBE_NONE, 1'b0, 1'b0, "T7 post-rst idle A");
        check_stage_c(GEAR_IDLE, 1'b0, 1'b0, 1'b0, "T7 post-rst idle C");
        @(posedge clk);
        #1;
        check_state(CONF_WARM, 3'd0, "T7 post-rst hold");

        step_req(1'b1, 1'b1, 8'd24, 1'b0, 1'b0, PROBE_ALL, 1'b0, 1'b0, CONF_WARM, 3'd0, "T7 post-rst probe ALL");

        if (fail_cnt !== 0) begin
            $display("[FAIL] tb_samber_c2_throttle: %0d failed", fail_cnt);
            $fatal(1);
        end

        $display("[PASS] tb_samber_c2_throttle: %0d checks passed, 0 failed", pass_cnt);
        $finish;
    end

endmodule

`default_nettype wire
