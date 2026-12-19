`timescale 1ns/1ps
`default_nettype none

module tb_samber_l1_fridge;

    localparam integer ENTRIES  = 8;
    localparam integer TAG_W    = 64;
    localparam integer CTX_W    = 16;
    localparam integer DATA_W   = 64;
    localparam integer COUNT_W  = $clog2(ENTRIES) + 1;
    localparam integer HALF_CLK = 5;

    localparam [CTX_W-1:0]  CTX_MAIN = 16'h0010;
    localparam [CTX_W-1:0]  CTX_FIFO = 16'h0100;
    localparam [TAG_W-1:0]  TAG_A    = 64'h0000_0000_0000_0000;
    localparam [DATA_W-1:0] DATA_A   = 64'hFFFF_FFFF_FFFF_FFFF;
    localparam [TAG_W-1:0]  TAG_B    = 64'hFFFF_FFFF_FFFF_FFFF;
    localparam [DATA_W-1:0] DATA_B   = 64'h0000_0000_0000_0000;
    localparam [TAG_W-1:0]  TAG_C    = 64'hA5A5_5A5A_1234_5678;
    localparam [DATA_W-1:0] DATA_C   = 64'h8000_0000_0000_0001;
    localparam [TAG_W-1:0]  TAG_Z    = 64'h0BAD_F00D_0000_0000;
    localparam [TAG_W-1:0]  TAG_ISO  = 64'hDEAD_BEEF_0000_0001;
    localparam [DATA_W-1:0] DATA_C1  = 64'h1111_1111_1111_1111;
    localparam [DATA_W-1:0] DATA_C2  = 64'h2222_2222_2222_2222;
    localparam [TAG_W-1:0]  TAG_FWD1 = 64'h5555_AAAA_0000_0002;
    localparam [TAG_W-1:0]  TAG_FWD2 = 64'h5555_AAAA_0000_0003;
    localparam [TAG_W-1:0]  TAG_RST  = 64'hCAFE_BABE_1234_5678;
    localparam [DATA_W-1:0] DATA_RST = 64'hDEAD_C0DE_FEED_FACE;

    reg                clk, rst_n;
    reg                wr_en, rd_en, snoop_en;
    reg  [CTX_W-1:0]   wr_ctx, rd_ctx, snoop_ctx;
    reg  [TAG_W-1:0]   wr_tag, rd_tag, snoop_tag;
    reg  [DATA_W-1:0]  wr_data;
    wire               rd_valid, rd_hit, snoop_valid, snoop_hit;
    wire [DATA_W-1:0]  rd_data, snoop_data;
    wire [COUNT_W-1:0] used_count;

    integer          pass_cnt, fail_cnt, i;
    reg [8*64-1:0]   lbl;
    reg [TAG_W-1:0]  e_tag  [0:11];
    reg [DATA_W-1:0] e_data [0:11];

    samber_l1_fridge #(
        .ENTRIES (ENTRIES),
        .TAG_W   (TAG_W),
        .CTX_W   (CTX_W),
        .DATA_W  (DATA_W)
    ) dut (
        .clk         (clk),
        .rst_n       (rst_n),
        .wr_en       (wr_en),
        .wr_ctx      (wr_ctx),
        .wr_tag      (wr_tag),
        .wr_data     (wr_data),
        .rd_en       (rd_en),
        .rd_ctx      (rd_ctx),
        .rd_tag      (rd_tag),
        .rd_valid    (rd_valid),
        .rd_hit      (rd_hit),
        .rd_data     (rd_data),
        .snoop_en    (snoop_en),
        .snoop_ctx   (snoop_ctx),
        .snoop_tag   (snoop_tag),
        .snoop_valid (snoop_valid),
        .snoop_hit   (snoop_hit),
        .snoop_data  (snoop_data),
        .used_count  (used_count)
    );

    initial begin
        clk = 1'b0;
        forever #(HALF_CLK) clk = ~clk;
    end

    initial begin
        #100000;
        $display("[FAIL] tb_samber_l1_fridge: simulation timeout at t=%0t", $time);
        $fatal(1);
    end

    task check_bit(input actual, input expected, input [8*64-1:0] msg, input [8*16-1:0] field);
        begin
            if (actual === expected) pass_cnt = pass_cnt + 1;
            else begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] t=%0t %0s (%0s): exp=%b got=%b", $time, msg, field, expected, actual);
                $fatal(1);
            end
        end
    endtask

    task check_data(input [DATA_W-1:0] actual, input [DATA_W-1:0] expected,
                    input [8*64-1:0] msg, input [8*16-1:0] field);
        begin
            if (actual === expected) pass_cnt = pass_cnt + 1;
            else begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] t=%0t %0s (%0s): exp=0x%016h got=0x%016h",
                         $time, msg, field, expected, actual);
                $fatal(1);
            end
        end
    endtask

    task check_cnt(input [COUNT_W-1:0] actual, input [COUNT_W-1:0] expected, input [8*64-1:0] msg);
        begin
            if (actual === expected) pass_cnt = pass_cnt + 1;
            else begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] t=%0t %0s (used_count): exp=%0d (%b) got=%0d (%b)",
                         $time, msg, expected, expected, actual, actual);
                $fatal(1);
            end
        end
    endtask

    task check_all(
        input exp_rv, input exp_rh, input [DATA_W-1:0] exp_rd,
        input exp_sv, input exp_sh, input [DATA_W-1:0] exp_sd,
        input [COUNT_W-1:0] exp_cnt, input [8*64-1:0] msg
    );
        begin
            check_bit (rd_valid,    exp_rv,  msg, "rd_valid");
            check_bit (rd_hit,      exp_rh,  msg, "rd_hit");
            check_data(rd_data,     exp_rd,  msg, "rd_data");
            check_bit (snoop_valid, exp_sv,  msg, "snoop_valid");
            check_bit (snoop_hit,   exp_sh,  msg, "snoop_hit");
            check_data(snoop_data,  exp_sd,  msg, "snoop_data");
            check_cnt (used_count,  exp_cnt, msg);
        end
    endtask

    // Drive inputs on negedge clk, sample #1 after posedge clk
    task step_cycle(
        input w_en, input [CTX_W-1:0] w_ctx, input [TAG_W-1:0] w_tag, input [DATA_W-1:0] w_data,
        input r_en, input [CTX_W-1:0] r_ctx, input [TAG_W-1:0] r_tag,
        input s_en, input [CTX_W-1:0] s_ctx, input [TAG_W-1:0] s_tag
    );
        begin
            @(negedge clk);
            rst_n     = 1'b1;
            wr_en     = w_en; wr_ctx    = w_ctx; wr_tag    = w_tag; wr_data = w_data;
            rd_en     = r_en; rd_ctx    = r_ctx; rd_tag    = r_tag;
            snoop_en  = s_en; snoop_ctx = s_ctx; snoop_tag = s_tag;
            @(posedge clk);
            #1;
        end
    endtask

    task do_wr(input [CTX_W-1:0] c, input [TAG_W-1:0] t, input [DATA_W-1:0] d);
        step_cycle(1'b1, c, t, d, 1'b0, 16'h0, 64'h0, 1'b0, 16'h0, 64'h0);
    endtask

    task do_rd(input [CTX_W-1:0] c, input [TAG_W-1:0] t);
        step_cycle(1'b0, 16'h0, 64'h0, 64'h0, 1'b1, c, t, 1'b0, 16'h0, 64'h0);
    endtask

    task do_sn(input [CTX_W-1:0] c, input [TAG_W-1:0] t);
        step_cycle(1'b0, 16'h0, 64'h0, 64'h0, 1'b0, 16'h0, 64'h0, 1'b1, c, t);
    endtask

    task do_rs(input [CTX_W-1:0] rc, input [TAG_W-1:0] rt,
               input [CTX_W-1:0] sc, input [TAG_W-1:0] st);
        step_cycle(1'b0, 16'h0, 64'h0, 64'h0, 1'b1, rc, rt, 1'b1, sc, st);
    endtask

    task do_idle;
        step_cycle(1'b0, 16'h0, 64'h0, 64'h0, 1'b0, 16'h0, 64'h0, 1'b0, 16'h0, 64'h0);
    endtask

    task apply_reset_with_traffic(
        input integer cycles, input [CTX_W-1:0] ctx, input [TAG_W-1:0] tag,
        input [DATA_W-1:0] data, input [8*64-1:0] msg
    );
        integer c;
        begin
            for (c = 0; c < cycles; c = c + 1) begin
                @(negedge clk);
                rst_n     = 1'b0;
                wr_en     = 1'b1; wr_ctx    = ctx; wr_tag    = tag; wr_data = data;
                rd_en     = 1'b1; rd_ctx    = ctx; rd_tag    = tag;
                snoop_en  = 1'b1; snoop_ctx = ctx; snoop_tag = tag;
                @(posedge clk);
                #1;
                check_all(1'b0, 1'b0, 64'h0, 1'b0, 1'b0, 64'h0, 4'd0, msg);
            end
        end
    endtask

    initial begin
        pass_cnt = 0; fail_cnt = 0;
        rst_n = 1'b0; wr_en = 1'b0; rd_en = 1'b0; snoop_en = 1'b0;
        wr_ctx = 16'h0; wr_tag = 64'h0; wr_data = 64'h0;
        rd_ctx = 16'h0; rd_tag = 64'h0; snoop_ctx = 16'h0; snoop_tag = 64'h0;

        // Test 1: Reset (with active traffic) & empty miss
        apply_reset_with_traffic(2, 16'h00AA, TAG_RST, DATA_RST, "T1 reset wins");
        do_rd(16'h00AA, TAG_RST);
        check_all(1'b1, 1'b0, 64'h0, 1'b0, 1'b0, 64'h0, 4'd0, "T1 empty rd miss on rst tag");
        do_idle;
        check_all(1'b0, 1'b0, 64'h0, 1'b0, 1'b0, 64'h0, 4'd0, "T1 idle clears rd_valid");
        do_sn(16'h00AA, TAG_RST);
        check_all(1'b0, 1'b0, 64'h0, 1'b1, 1'b0, 64'h0, 4'd0, "T1 empty snoop miss");

        // Test 2: Basic write, hit, miss & 64-bit payload integrity
        do_wr(CTX_MAIN, TAG_A, DATA_A);
        check_all(1'b0, 1'b0, 64'h0, 1'b0, 1'b0, 64'h0, 4'd1, "T2 write A (all-1s data)");
        do_wr(CTX_MAIN, TAG_B, DATA_B);
        check_all(1'b0, 1'b0, 64'h0, 1'b0, 1'b0, 64'h0, 4'd2, "T2 write B (all-0s data)");
        do_wr(CTX_MAIN, TAG_C, DATA_C);
        check_all(1'b0, 1'b0, 64'h0, 1'b0, 1'b0, 64'h0, 4'd3, "T2 write C (mixed 64b)");

        // Strict 1-cycle registered latency on rd (must not assert before posedge)
        @(negedge clk);
        wr_en = 1'b0; snoop_en = 1'b0; rd_en = 1'b1; rd_ctx = CTX_MAIN; rd_tag = TAG_A;
        #1; check_bit(rd_valid, 1'b0, "T2 rd pre-posedge", "rd_valid");
        @(posedge clk); #1;
        check_all(1'b1, 1'b1, DATA_A, 1'b0, 1'b0, 64'h0, 4'd3, "T2 rd hit A");

        do_rd(CTX_MAIN, TAG_B);
        check_all(1'b1, 1'b1, DATA_B, 1'b0, 1'b0, 64'h0, 4'd3, "T2 rd hit B");
        do_rd(CTX_MAIN, TAG_C);
        check_all(1'b1, 1'b1, DATA_C, 1'b0, 1'b0, 64'h0, 4'd3, "T2 rd hit C");

        // Strict 1-cycle registered latency on snoop (must not assert before posedge)
        @(negedge clk);
        wr_en = 1'b0; rd_en = 1'b0; snoop_en = 1'b1; snoop_ctx = CTX_MAIN; snoop_tag = TAG_A;
        #1; check_bit(snoop_valid, 1'b0, "T2 snoop pre-posedge", "snoop_valid");
        @(posedge clk); #1;
        check_all(1'b0, 1'b0, 64'h0, 1'b1, 1'b1, DATA_A, 4'd3, "T2 snoop hit A");

        do_sn(CTX_MAIN, TAG_B);
        check_all(1'b0, 1'b0, 64'h0, 1'b1, 1'b1, DATA_B, 4'd3, "T2 snoop hit B");
        do_sn(CTX_MAIN, TAG_C);
        check_all(1'b0, 1'b0, 64'h0, 1'b1, 1'b1, DATA_C, 4'd3, "T2 snoop hit C");

        do_rs(CTX_MAIN, TAG_C ^ 64'h0000_0000_0000_0001, CTX_MAIN, TAG_C ^ 64'h8000_0000_0000_0000);
        check_all(1'b1, 1'b0, 64'h0, 1'b1, 1'b0, 64'h0, 4'd3, "T2 unknown tag miss LSB/MSB");

        // Test 3: Cross-context isolation (no leakage)
        do_wr(16'h0001, TAG_ISO, DATA_C1);
        check_all(1'b0, 1'b0, 64'h0, 1'b0, 1'b0, 64'h0, 4'd4, "T3 write ctx=1");
        do_wr(16'h0002, TAG_ISO, DATA_C2);
        check_all(1'b0, 1'b0, 64'h0, 1'b0, 1'b0, 64'h0, 4'd5, "T3 write ctx=2");
        do_rs(16'h0001, TAG_ISO, 16'h0001, TAG_ISO);
        check_all(1'b1, 1'b1, DATA_C1, 1'b1, 1'b1, DATA_C1, 4'd5, "T3 read/snoop ctx=1");
        do_rs(16'h0002, TAG_ISO, 16'h0002, TAG_ISO);
        check_all(1'b1, 1'b1, DATA_C2, 1'b1, 1'b1, DATA_C2, 4'd5, "T3 read/snoop ctx=2");
        do_rs(16'h0003, TAG_ISO, 16'h8001, TAG_ISO);
        check_all(1'b1, 1'b0, 64'h0, 1'b1, 1'b0, 64'h0, 4'd5, "T3 ctx=3 and ctx=8001 miss");

        // Test 4: Simultaneous independent rd_* + snoop_*
        do_rs(CTX_MAIN, TAG_A, CTX_MAIN, TAG_Z);
        check_all(1'b1, 1'b1, DATA_A, 1'b1, 1'b0, 64'h0, 4'd5, "T4 rd hit A, snoop miss Z");
        do_rs(CTX_MAIN, TAG_Z, CTX_MAIN, TAG_B);
        check_all(1'b1, 1'b0, 64'h0, 1'b1, 1'b1, DATA_B, 4'd5, "T4 rd miss Z, snoop hit B");
        do_rs(16'h0001, TAG_ISO, 16'h0002, TAG_ISO);
        check_all(1'b1, 1'b1, DATA_C1, 1'b1, 1'b1, DATA_C2, 4'd5, "T4 both hit distinct ctx");
        do_rs(CTX_MAIN, TAG_C, CTX_MAIN, TAG_C);
        check_all(1'b1, 1'b1, DATA_C, 1'b1, 1'b1, DATA_C, 4'd5, "T4 both hit same entry C");

        // Test 5: Write-first forwarding (new & overwrite, plus ctx isolation)
        step_cycle(1'b1, 16'h0055, TAG_FWD1, 64'hF0F0_0F0F_1357_2468,
                   1'b1, 16'h0055, TAG_FWD1, 1'b1, 16'h0055, TAG_FWD1);
        check_all(1'b1, 1'b1, 64'hF0F0_0F0F_1357_2468,
                  1'b1, 1'b1, 64'hF0F0_0F0F_1357_2468, 4'd6, "T5 fwd brand-new rd+snoop");

        step_cycle(1'b1, 16'h0055, TAG_FWD2, 64'h9999_8888_7777_6666,
                   1'b1, 16'h0056, TAG_FWD2, 1'b1, 16'h0054, TAG_FWD2);
        check_all(1'b1, 1'b0, 64'h0, 1'b1, 1'b0, 64'h0, 4'd7, "T5 no cross-ctx forwarding");

        step_cycle(1'b1, 16'h0055, TAG_FWD1, 64'hCAFE_0000_BABE_9999,
                   1'b1, 16'h0055, TAG_FWD1, 1'b1, 16'h0055, TAG_FWD1);
        check_all(1'b1, 1'b1, 64'hCAFE_0000_BABE_9999,
                  1'b1, 1'b1, 64'hCAFE_0000_BABE_9999, 4'd7, "T5 fwd overwrite rd+snoop");

        step_cycle(1'b1, CTX_MAIN, TAG_C, 64'h0000_1234_5678_9ABC,
                   1'b1, CTX_MAIN, TAG_C, 1'b0, 16'h0, 64'h0);
        check_all(1'b1, 1'b1, 64'h0000_1234_5678_9ABC, 1'b0, 1'b0, 64'h0, 4'd7, "T5 fwd rd only");

        do_rs(16'h0055, TAG_FWD1, CTX_MAIN, TAG_C);
        check_all(1'b1, 1'b1, 64'hCAFE_0000_BABE_9999,
                  1'b1, 1'b1, 64'h0000_1234_5678_9ABC, 4'd7, "T5 overwritten data persisted");

        // Test 6: Duplicate-ID in-place update & no count growth
        do_wr(16'h0055, TAG_FWD1, 64'h0000_0000_AAAA_0001);
        check_all(1'b0, 1'b0, 64'h0, 1'b0, 1'b0, 64'h0, 4'd7, "T6 dup overwrite 1");
        do_wr(16'h0055, TAG_FWD1, 64'h0000_0000_AAAA_0002);
        check_all(1'b0, 1'b0, 64'h0, 1'b0, 1'b0, 64'h0, 4'd7, "T6 dup overwrite 2");
        do_wr(16'h0055, TAG_FWD1, 64'h0000_0000_AAAA_0003);
        check_all(1'b0, 1'b0, 64'h0, 1'b0, 1'b0, 64'h0, 4'd7, "T6 dup overwrite 3");
        do_rs(16'h0055, TAG_FWD1, 16'h0055, TAG_FWD1);
        check_all(1'b1, 1'b1, 64'h0000_0000_AAAA_0003,
                  1'b1, 1'b1, 64'h0000_0000_AAAA_0003, 4'd7, "T6 latest dup payload");

        // Test 7: Full-capacity fill & FIFO eviction wrap-around
        apply_reset_with_traffic(2, CTX_FIFO, TAG_RST, DATA_RST, "T7 reset");
        for (i = 0; i < 12; i = i + 1) begin
            e_tag[i]  = 64'h7000_0000_0000_0000 | {32'h0, i[31:0]};
            e_data[i] = 64'hD000_0000_0000_005A ^ {i[31:0], 24'h0, i[7:0]};
        end
        for (i = 0; i < ENTRIES; i = i + 1) begin
            do_wr(CTX_FIFO, e_tag[i], e_data[i]);
            $sformat(lbl, "T7 fill E%0d", i);
            check_all(1'b0, 1'b0, 64'h0, 1'b0, 1'b0, 64'h0, i[COUNT_W-1:0] + 4'd1, lbl);
        end

        // Overwrite E0 (twice) and E3 in place: must not bump used_count or repl_ptr
        e_data[0] = 64'hE0E0_E0E0_FFFF_0001;
        do_wr(CTX_FIFO, e_tag[0], e_data[0]);
        check_all(1'b0, 1'b0, 64'h0, 1'b0, 1'b0, 64'h0, 4'd8, "T7 overwrite E0 #1");
        e_data[0] = 64'hE0E0_E0E0_FFFF_0002;
        do_wr(CTX_FIFO, e_tag[0], e_data[0]);
        check_all(1'b0, 1'b0, 64'h0, 1'b0, 1'b0, 64'h0, 4'd8, "T7 overwrite E0 #2");
        e_data[3] = 64'hE3E3_E3E3_ABCD_0003;
        do_wr(CTX_FIFO, e_tag[3], e_data[3]);
        check_all(1'b0, 1'b0, 64'h0, 1'b0, 1'b0, 64'h0, 4'd8, "T7 overwrite E3");

        // Insert E8 -> evicts E0; E1..E8 stay intact (including updated E3)
        do_wr(CTX_FIFO, e_tag[8], e_data[8]);
        check_all(1'b0, 1'b0, 64'h0, 1'b0, 1'b0, 64'h0, 4'd8, "T7 insert E8");
        do_rs(CTX_FIFO, e_tag[0], CTX_FIFO, e_tag[0]);
        check_all(1'b1, 1'b0, 64'h0, 1'b1, 1'b0, 64'h0, 4'd8, "T7 E0 evicted");
        for (i = 1; i <= 8; i = i + 1) begin
            do_rs(CTX_FIFO, e_tag[i], CTX_FIFO, e_tag[i]);
            $sformat(lbl, "T7 post-E8 hit E%0d", i);
            check_all(1'b1, 1'b1, e_data[i], 1'b1, 1'b1, e_data[i], 4'd8, lbl);
        end

        // Insert E9 -> evicts E1; E2..E9 stay intact
        do_wr(CTX_FIFO, e_tag[9], e_data[9]);
        check_all(1'b0, 1'b0, 64'h0, 1'b0, 1'b0, 64'h0, 4'd8, "T7 insert E9");
        do_rs(CTX_FIFO, e_tag[0], CTX_FIFO, e_tag[1]);
        check_all(1'b1, 1'b0, 64'h0, 1'b1, 1'b0, 64'h0, 4'd8, "T7 E0/E1 evicted");
        for (i = 2; i <= 9; i = i + 1) begin
            do_rs(CTX_FIFO, e_tag[i], CTX_FIFO, e_tag[i]);
            $sformat(lbl, "T7 post-E9 hit E%0d", i);
            check_all(1'b1, 1'b1, e_data[i], 1'b1, 1'b1, e_data[i], 4'd8, lbl);
        end

        // Insert E10 with write-first forwarding -> evicts E2
        step_cycle(1'b1, CTX_FIFO, e_tag[10], e_data[10],
                   1'b1, CTX_FIFO, e_tag[10], 1'b0, 16'h0, 64'h0);
        check_all(1'b1, 1'b1, e_data[10], 1'b0, 1'b0, 64'h0, 4'd8, "T7 insert E10 fwd");
        do_rs(CTX_FIFO, e_tag[2], CTX_FIFO, e_tag[10]);
        check_all(1'b1, 1'b0, 64'h0, 1'b1, 1'b1, e_data[10], 4'd8, "T7 E2 evicted, E10 stored");

        // Test 8: Back-to-back streaming + idle gap + mid-run reset
        step_cycle(1'b1, CTX_FIFO, e_tag[11], e_data[11],
                   1'b1, CTX_FIFO, e_tag[4], 1'b1, CTX_FIFO, e_tag[9]);
        check_all(1'b1, 1'b1, e_data[4], 1'b1, 1'b1, e_data[9], 4'd8, "T8 wr E11 rd E4 sn E9");
        do_rs(CTX_FIFO, e_tag[11], CTX_FIFO, e_tag[3]);
        check_all(1'b1, 1'b1, e_data[11], 1'b1, 1'b0, 64'h0, 4'd8, "T8 rd E11 sn E3 evicted");
        step_cycle(1'b0, 16'h0, 64'h0, 64'h0,
                   1'b1, CTX_FIFO, e_tag[10], 1'b0, CTX_FIFO, e_tag[10]);
        check_all(1'b1, 1'b1, e_data[10], 1'b0, 1'b0, 64'h0, 4'd8, "T8 rd hit, snoop disabled");
        step_cycle(1'b0, 16'h0, 64'h0, 64'h0,
                   1'b0, CTX_FIFO, e_tag[11], 1'b1, CTX_FIFO, e_tag[11]);
        check_all(1'b0, 1'b0, 64'h0, 1'b1, 1'b1, e_data[11], 4'd8, "T8 rd disabled, snoop hit");
        do_idle;
        check_all(1'b0, 1'b0, 64'h0, 1'b0, 1'b0, 64'h0, 4'd8, "T8 full idle gap");

        // Brief mid-run reset with active traffic wipes all entries
        apply_reset_with_traffic(1, CTX_FIFO, e_tag[11], 64'hBEEF_BEEF_BEEF_BEEF, "T8 mid-run rst");
        do_rs(CTX_FIFO, e_tag[11], CTX_FIFO, e_tag[4]);
        check_all(1'b1, 1'b0, 64'h0, 1'b1, 1'b0, 64'h0, 4'd0, "T8 post-reset miss");

        // Verify clean recovery after mid-run reset
        do_wr(16'h00FF, 64'h1234_5678_9ABC_DEF0, 64'h0FED_CBA9_8765_4321);
        check_all(1'b0, 1'b0, 64'h0, 1'b0, 1'b0, 64'h0, 4'd1, "T8 post-reset write");
        do_rd(16'h00FF, 64'h1234_5678_9ABC_DEF0);
        check_all(1'b1, 1'b1, 64'h0FED_CBA9_8765_4321, 1'b0, 1'b0, 64'h0, 4'd1, "T8 post-reset hit");

        // Test 9: Filing-cabinet drawer partitioning & alphabetical slot ordering (k0 < k1)
        apply_reset_with_traffic(1, 16'h0077, TAG_RST, DATA_RST, "T9 reset");

        // Insert 2 keys into drawer 2 (low 2 bits == 2'b10) in REVERSE order: large then small
        do_wr(16'h0077, 64'hCCCC_0000_0000_0002, 64'h0000_0000_0000_00C2);
        check_all(1'b0, 1'b0, 64'h0, 1'b0, 1'b0, 64'h0, 4'd1, "T9 d2 insert large");
        do_wr(16'h0077, 64'h1111_0000_0000_0002, 64'h0000_0000_0000_0012);
        check_all(1'b0, 1'b0, 64'h0, 1'b0, 1'b0, 64'h0, 4'd2, "T9 d2 insert small");
        check_bit((dut.k0[2] < dut.k1[2]), 1'b1, "T9 d2 alphabetical after reverse insert", "k0<k1");
        do_rs(16'h0077, 64'h1111_0000_0000_0002, 16'h0077, 64'hCCCC_0000_0000_0002);
        check_all(1'b1, 1'b1, 64'h0000_0000_0000_0012,
                  1'b1, 1'b1, 64'h0000_0000_0000_00C2, 4'd2, "T9 d2 both entries hit");

        // Bystander in drawer 0 (low 2 bits == 2'b00) must stay untouched
        do_wr(16'h0077, 64'h8888_0000_0000_0000, 64'h0000_0000_0000_0080);
        check_all(1'b0, 1'b0, 64'h0, 1'b0, 1'b0, 64'h0, 4'd3, "T9 d0 bystander insert");

        // Insert 3rd (middle) key into drawer 2 -> evicts oldest (0xCCCC...), keeps {0x1111..., 0x5555...} sorted
        do_wr(16'h0077, 64'h5555_0000_0000_0002, 64'h0000_0000_0000_0052);
        check_all(1'b0, 1'b0, 64'h0, 1'b0, 1'b0, 64'h0, 4'd3, "T9 d2 insert middle (evict oldest)");
        check_bit((dut.k0[2] < dut.k1[2]), 1'b1, "T9 d2 alphabetical after eviction", "k0<k1");
        do_rs(16'h0077, 64'hCCCC_0000_0000_0002, 16'h0077, 64'h5555_0000_0000_0002);
        check_all(1'b1, 1'b0, 64'h0,
                  1'b1, 1'b1, 64'h0000_0000_0000_0052, 4'd3, "T9 d2 oldest evicted, middle hit");
        do_rs(16'h0077, 64'h1111_0000_0000_0002, 16'h0077, 64'h8888_0000_0000_0000);
        check_all(1'b1, 1'b1, 64'h0000_0000_0000_0012,
                  1'b1, 1'b1, 64'h0000_0000_0000_0080, 4'd3, "T9 d2 survivor & d0 bystander intact");

        if (fail_cnt !== 0) begin
            $display("[FAIL] tb_samber_l1_fridge: %0d checks failed", fail_cnt);
            $fatal(1);
        end
        $display("[PASS] tb_samber_l1_fridge: %0d checks passed, 0 failed", pass_cnt);
        $finish;
    end

endmodule

`default_nettype wire
