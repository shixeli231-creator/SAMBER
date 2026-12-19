`timescale 1ns/1ps
`default_nettype none

// Unit testbench for samber_fridge_bram (BRAM-backed Filing-Cabinet Cache)
// Verifies: cold miss, insert, hit, update-in-place, FIFO eviction,
// drawer partitioning, and strict ascending ("alphabetical") k0 < k1 order.

module tb_samber_fridge_bram;

    reg         clk, rst_n;
    reg         wr_en, rd_en;
    reg  [3:0]  wr_ctx, rd_ctx;
    reg  [63:0] wr_tag, rd_tag;
    reg  [63:0] wr_data;
    wire        wr_busy, rd_valid, rd_hit;
    wire [63:0] rd_data;
    wire [3:0]  used_count;

    samber_fridge_bram #(
        .ENTRIES(8),
        .TAG_W  (64),
        .CTX_W  (4),
        .DATA_W (64)
    ) dut (
        .clk       (clk),
        .rst_n     (rst_n),
        .wr_en     (wr_en),
        .wr_ctx    (wr_ctx),
        .wr_tag    (wr_tag),
        .wr_data   (wr_data),
        .wr_busy   (wr_busy),
        .rd_en     (rd_en),
        .rd_ctx    (rd_ctx),
        .rd_tag    (rd_tag),
        .rd_valid  (rd_valid),
        .rd_hit    (rd_hit),
        .rd_data   (rd_data),
        .used_count(used_count)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    integer pass_cnt;

    task check_eq;
        input [63:0] actual, expected;
        input [255:0] lbl;
        begin
            if (actual === expected) pass_cnt = pass_cnt + 1;
            else begin
                $display("FAIL [%0s]: got %h, exp %h", lbl, actual, expected);
                $fatal(1);
            end
        end
    endtask

    task do_write;
        input [3:0]  ctx;
        input [63:0] tag;
        input [63:0] data;
        begin
            while (wr_busy) @(posedge clk);
            @(negedge clk);
            wr_en = 1'b1; wr_ctx = ctx; wr_tag = tag; wr_data = data;
            @(posedge clk);
            @(negedge clk);
            wr_en = 1'b0;
            while (wr_busy) @(posedge clk);
        end
    endtask

    task do_read;
        input  [3:0]  ctx;
        input  [63:0] tag;
        output        hit;
        output [63:0] data;
        begin
            while (wr_busy) @(posedge clk);
            @(negedge clk);
            rd_en = 1'b1; rd_ctx = ctx; rd_tag = tag;
            @(posedge clk);
            #1;
            if (rd_valid) begin
                hit = rd_hit; data = rd_data;
                @(negedge clk); rd_en = 1'b0;
            end else begin
                @(negedge clk); rd_en = 1'b0;
                while (!rd_valid) begin
                    @(posedge clk);
                    #1;
                end
                hit = rd_hit; data = rd_data;
            end
        end
    endtask

    task check_alpha;
        input [1:0] drawer;
        input [255:0] lbl;
        reg [65:0] k0, k1;
        begin
            if (dut.v0[drawer] && dut.v1[drawer]) begin
                k0 = dut.mem[{4'd0, drawer, 2'b00}];
                k1 = dut.mem[{4'd0, drawer, 2'b01}];
                if (k0 < k1) pass_cnt = pass_cnt + 1;
                else begin
                    $display("FAIL [%0s]: k0=%h not < k1=%h in drawer %0d", lbl, k0, k1, drawer);
                    $fatal(1);
                end
            end
        end
    endtask

    reg h;
    reg [63:0] d;

    initial begin
        pass_cnt = 0;
        rst_n = 1'b0; wr_en = 1'b0; rd_en = 1'b0;
        wr_ctx = 0; rd_ctx = 0; wr_tag = 0; rd_tag = 0; wr_data = 0;
        repeat (3) @(posedge clk);
        @(negedge clk); rst_n = 1'b1;

        // 1. Cold miss on empty drawer 0
        do_read(4'h1, 64'h0000_0000_0000_0040, h, d);
        check_eq({63'd0, h}, 64'd0, "cold_miss");
        check_eq({60'd0, used_count}, 64'd0, "used_0");

        // 2. Insert high key (0x40) then low key (0x10) into drawer 0 -> must slide so k0 < k1!
        do_write(4'h1, 64'h0000_0000_0000_0040, 64'hAAAA_4040);
        check_eq({60'd0, used_count}, 64'd1, "used_1");
        do_write(4'h1, 64'h0000_0000_0000_0010, 64'hBBBB_1010);
        check_eq({60'd0, used_count}, 64'd2, "used_2");
        check_alpha(2'd0, "alpha_after_slide");

        do_read(4'h1, 64'h0000_0000_0000_0040, h, d);
        check_eq({63'd0, h}, 64'd1, "hit_40"); check_eq(d, 64'hAAAA_4040, "data_40");
        do_read(4'h1, 64'h0000_0000_0000_0010, h, d);
        check_eq({63'd0, h}, 64'd1, "hit_10"); check_eq(d, 64'hBBBB_1010, "data_10");

        // 3. Update-in-place on both slots (count unchanged)
        do_write(4'h1, 64'h0000_0000_0000_0010, 64'hCCCC_1010);
        do_write(4'h1, 64'h0000_0000_0000_0040, 64'hDDDD_4040);
        check_eq({60'd0, used_count}, 64'd2, "used_2_upd");
        do_read(4'h1, 64'h0000_0000_0000_0010, h, d);
        check_eq(d, 64'hCCCC_1010, "upd_10");
        do_read(4'h1, 64'h0000_0000_0000_0040, h, d);
        check_eq(d, 64'hDDDD_4040, "upd_40");

        // 4. FIFO eviction in drawer 0: 0x40 is oldest -> insert 0x20 (evicts 0x40, keeps 0x10 < 0x20)
        do_write(4'h1, 64'h0000_0000_0000_0020, 64'hEEEE_2020);
        check_eq({60'd0, used_count}, 64'd2, "used_2_ev1");
        check_alpha(2'd0, "alpha_after_ev1");
        do_read(4'h1, 64'h0000_0000_0000_0040, h, d);
        check_eq({63'd0, h}, 64'd0, "evicted_40");
        do_read(4'h1, 64'h0000_0000_0000_0010, h, d);
        check_eq({63'd0, h}, 64'd1, "kept_10"); check_eq(d, 64'hCCCC_1010, "kept_10_d");
        do_read(4'h1, 64'h0000_0000_0000_0020, h, d);
        check_eq({63'd0, h}, 64'd1, "hit_20"); check_eq(d, 64'hEEEE_2020, "hit_20_d");

        // 5. Evict 0x10 (now oldest) by inserting 0x04 (< 0x20 -> wr_lt_surv = 1 path!)
        do_write(4'h1, 64'h0000_0000_0000_0004, 64'h1111_0404);
        check_alpha(2'd0, "alpha_after_ev2");
        do_read(4'h1, 64'h0000_0000_0000_0010, h, d);
        check_eq({63'd0, h}, 64'd0, "evicted_10");
        do_read(4'h1, 64'h0000_0000_0000_0004, h, d);
        check_eq({63'd0, h}, 64'd1, "hit_04"); check_eq(d, 64'h1111_0404, "hit_04_d");

        // 6. Drawer partitioning (drawers 1, 2, 3 must be independent)
        do_write(4'h1, 64'h0000_0000_0000_0005, 64'h5555_0505); // drawer 1
        do_write(4'h1, 64'h0000_0000_0000_0006, 64'h6666_0606); // drawer 2
        do_write(4'h1, 64'h0000_0000_0000_0007, 64'h7777_0707); // drawer 3
        check_eq({60'd0, used_count}, 64'd5, "used_5_multi_drawer");
        do_read(4'h1, 64'h0000_0000_0000_0005, h, d); check_eq(d, 64'h5555_0505, "dr1");
        do_read(4'h1, 64'h0000_0000_0000_0006, h, d); check_eq(d, 64'h6666_0606, "dr2");
        do_read(4'h1, 64'h0000_0000_0000_0007, h, d); check_eq(d, 64'h7777_0707, "dr3");
        // Different ctx must miss
        do_read(4'h2, 64'h0000_0000_0000_0007, h, d); check_eq({63'd0, h}, 64'd0, "ctx_miss");

        $display("[PASS] tb_samber_fridge_bram: %0d checks passed, 0 failed", pass_cnt);
        $finish;
    end

endmodule

`default_nettype wire
