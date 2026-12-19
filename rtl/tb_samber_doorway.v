`timescale 1ns/1ps
`default_nettype none

module tb_samber_doorway;

    localparam integer FLIT_W   = 128;
    localparam integer HALF_CLK = 5;

    // SAMBER v0.3 contract Section 6: pkt_type encodings
    localparam [2:0] PKT_TASK_SPLIT    = 3'd0;
    localparam [2:0] PKT_RESULT_RETURN = 3'd1;
    localparam [2:0] PKT_RECIPE_REQ    = 3'd2;
    localparam [2:0] PKT_RECIPE_BCAST  = 3'd3;
    localparam [2:0] PKT_SEAL_REQ      = 3'd4;
    localparam [2:0] PKT_SEAL_RESP     = 3'd5;

    // DUT interface signals
    reg               clk;
    reg               rst_n;
    reg               ss_transit_valid;
    wire              ss_transit_ready;
    reg  [FLIT_W-1:0] ss_transit_data;
    reg               ss_local_valid;
    wire              ss_local_ready;
    reg  [FLIT_W-1:0] ss_local_data;
    wire              r_valid;
    reg               r_ready;
    wire [FLIT_W-1:0] r_data;
    wire [1:0]        r_count;

    // Scoreboard counters
    integer pass_cnt;
    integer fail_cnt;
    integer push_cnt;
    integer pop_cnt;
    integer idx;

    // Test flits
    reg [FLIT_W-1:0] flit_a;
    reg [FLIT_W-1:0] flit_1;
    reg [FLIT_W-1:0] flit_2;
    reg [FLIT_W-1:0] flit_3_drop;
    reg [FLIT_W-1:0] flit_4_drop;
    reg [FLIT_W-1:0] flit_transit;
    reg [FLIT_W-1:0] flit_local;
    reg [FLIT_W-1:0] flit_prime;
    reg [FLIT_W-1:0] flit_t2;
    reg [FLIT_W-1:0] flit_l2;
    reg [FLIT_W-1:0] stream_flits [0:8];
    reg [1:0]        s_orig;
    reg [1:0]        s_dest;
    reg [7:0]        s_seq;

    // DUT instantiation
    samber_doorway #(
        .FLIT_W(FLIT_W)
    ) dut (
        .clk              (clk),
        .rst_n            (rst_n),
        .ss_transit_valid (ss_transit_valid),
        .ss_transit_ready (ss_transit_ready),
        .ss_transit_data  (ss_transit_data),
        .ss_local_valid   (ss_local_valid),
        .ss_local_ready   (ss_local_ready),
        .ss_local_data    (ss_local_data),
        .r_valid          (r_valid),
        .r_ready          (r_ready),
        .r_data           (r_data),
        .r_count          (r_count)
    );

    // 100 MHz clock (period = 10 ns)
    initial begin
        clk = 1'b0;
        forever #(HALF_CLK) clk = ~clk;
    end

    // Watchdog timeout to prevent hung simulation
    initial begin
        #100000;
        $display("[FAIL] tb_samber_doorway: simulation timeout at t=%0t", $time);
        $fatal(1);
    end

    // Pack 128-bit flit per SAMBER v0.3 Hardware Contract Section 6:
    // [127:126] origin_id | [125:124] dest_id | [123:121] pkt_type | [120] last
    // [119:112] seq_piece | [111:64]  meta_tag | [63:0]   payload
    function [FLIT_W-1:0] pack_flit(
        input [1:0]  origin_id,
        input [1:0]  dest_id,
        input [2:0]  pkt_type,
        input        last,
        input [7:0]  seq_piece,
        input [47:0] meta_tag,
        input [63:0] payload
    );
        begin
            pack_flit = {origin_id, dest_id, pkt_type, last, seq_piece, meta_tag, payload};
        end
    endfunction

    // Self-checking helpers using case equality (===) to catch X/Z
    task check_bit(
        input            actual,
        input            expected,
        input [8*80-1:0] msg
    );
        begin
            if (actual === expected) begin
                pass_cnt = pass_cnt + 1;
            end else begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] t=%0t %0s: expected=%b got=%b", $time, msg, expected, actual);
                $fatal(1);
            end
        end
    endtask

    task check_cnt(
        input [1:0]      actual,
        input [1:0]      expected,
        input [8*80-1:0] msg
    );
        begin
            if (actual === expected) begin
                pass_cnt = pass_cnt + 1;
            end else begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] t=%0t %0s: expected=%0d (%b) got=%0d (%b)",
                         $time, msg, expected, expected, actual, actual);
                $fatal(1);
            end
        end
    endtask

    task check_flit(
        input [FLIT_W-1:0] actual,
        input [FLIT_W-1:0] expected,
        input [8*80-1:0]   msg
    );
        begin
            if (actual === expected) begin
                pass_cnt = pass_cnt + 1;
            end else begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] t=%0t %0s:\n  expected=0x%032h\n  got     =0x%032h",
                         $time, msg, expected, actual);
                $fatal(1);
            end
        end
    endtask

    task check_int(
        input integer    actual,
        input integer    expected,
        input [8*80-1:0] msg
    );
        begin
            if (actual === expected) begin
                pass_cnt = pass_cnt + 1;
            end else begin
                fail_cnt = fail_cnt + 1;
                $display("[FAIL] t=%0t %0s: expected=%0d got=%0d", $time, msg, expected, actual);
                $fatal(1);
            end
        end
    endtask

    // Main stimulus and verification sequence
    // Inputs are driven on negedge clk and checked after #1 (pre-edge) and posedge clk + #1 (post-edge)
    initial begin
        pass_cnt         = 0;
        fail_cnt         = 0;
        push_cnt         = 0;
        pop_cnt          = 0;
        rst_n            = 1'b0;
        ss_transit_valid = 1'b0;
        ss_transit_data  = {FLIT_W{1'b0}};
        ss_local_valid   = 1'b0;
        ss_local_data    = {FLIT_W{1'b0}};
        r_ready          = 1'b0;

        // -----------------------------------------------------------------
        // Test 1: Reset state
        // -----------------------------------------------------------------
        @(posedge clk);
        @(posedge clk);
        #1;
        check_bit(r_valid, 1'b0, "T1: r_valid low during reset");
        check_cnt(r_count, 2'd0, "T1: r_count zero during reset");

        // Ensure valid asserted during synchronous reset does not enqueue
        @(negedge clk);
        ss_local_valid = 1'b1;
        ss_local_data  = pack_flit(2'd3, 2'd0, PKT_TASK_SPLIT, 1'b1, 8'hFF,
                                   48'hFFFF_FFFF_FFFF, 64'hBAD0_BAD0_BAD0_BAD0);
        @(posedge clk);
        #1;
        check_bit(r_valid, 1'b0, "T1: r_valid stays low when valid pulsed during reset");
        check_cnt(r_count, 2'd0, "T1: r_count stays zero when valid pulsed during reset");

        // Release reset cleanly on negedge clk
        @(negedge clk);
        rst_n            = 1'b1;
        ss_local_valid   = 1'b0;
        ss_local_data    = {FLIT_W{1'b0}};
        ss_transit_valid = 1'b0;
        ss_transit_data  = {FLIT_W{1'b0}};
        r_ready          = 1'b0;
        #1;
        check_bit(r_valid,          1'b0, "T1: post-reset r_valid == 0");
        check_cnt(r_count,          2'd0, "T1: post-reset r_count == 0");
        check_bit(ss_transit_ready, 1'b1, "T1: post-reset ss_transit_ready == 1");
        check_bit(ss_local_ready,   1'b1, "T1: post-reset ss_local_ready == 1");

        // Hold idle for one cycle and confirm reset state stays stable
        @(posedge clk);
        #1;
        check_bit(r_valid,          1'b0, "T1: idle r_valid == 0");
        check_cnt(r_count,          2'd0, "T1: idle r_count == 0");
        check_bit(ss_transit_ready, 1'b1, "T1: idle ss_transit_ready == 1");
        check_bit(ss_local_ready,   1'b1, "T1: idle ss_local_ready == 1");

        // -----------------------------------------------------------------
        // Test 2: Single local flit transfer (TASK_SPLIT)
        // -----------------------------------------------------------------
        // origin=00, dest=01, pkt_type=000, last=1 -> 16'h1101 with seq=8'h01
        flit_a = pack_flit(2'd0, 2'd1, PKT_TASK_SPLIT, 1'b1, 8'h01,
                           48'hA5A5_1234_5678, 64'hCAFE_BABE_DEAD_BEEF);
        check_flit(flit_a, 128'h1101_A5A5_1234_5678_CAFE_BABE_DEAD_BEEF,
                   "T2: pack_flit matches 128-bit contract bit layout");

        @(negedge clk);
        ss_local_valid = 1'b1;
        ss_local_data  = flit_a;
        r_ready        = 1'b0;
        #1;
        check_bit(ss_local_ready,   1'b1, "T2: ss_local_ready == 1 before push");
        check_bit(ss_transit_ready, 1'b1, "T2: ss_transit_ready == 1 before push");
        check_bit(r_valid,          1'b0, "T2: r_valid == 0 before push edge");

        @(posedge clk);
        #1;
        check_bit(r_valid,          1'b1,   "T2: r_valid == 1 after push");
        check_cnt(r_count,          2'd1,   "T2: r_count == 1 after push");
        check_flit(r_data,          flit_a, "T2: r_data matches pushed TASK_SPLIT flit");
        check_bit(ss_transit_ready, 1'b1,   "T2: ss_transit_ready == 1 at count 1");
        check_bit(ss_local_ready,   1'b1,   "T2: ss_local_ready == 1 at count 1");

        // Hold for one stalled cycle and confirm data stays intact
        @(negedge clk);
        ss_local_valid = 1'b0;
        ss_local_data  = {FLIT_W{1'b0}};
        @(posedge clk);
        #1;
        check_bit(r_valid, 1'b1,   "T2: r_valid stays 1 while stalled");
        check_cnt(r_count, 2'd1,   "T2: r_count stays 1 while stalled");
        check_flit(r_data, flit_a, "T2: r_data held while stalled");

        // Drain the single flit
        @(negedge clk);
        r_ready = 1'b1;
        #1;
        check_bit(r_valid, 1'b1,   "T2: r_valid == 1 prior to drain edge");
        check_flit(r_data, flit_a, "T2: r_data stable prior to drain edge");

        @(posedge clk);
        #1;
        check_bit(r_valid,          1'b0, "T2: r_valid == 0 after drain");
        check_cnt(r_count,          2'd0, "T2: r_count == 0 after drain");
        check_bit(ss_transit_ready, 1'b1, "T2: ss_transit_ready == 1 after drain");
        check_bit(ss_local_ready,   1'b1, "T2: ss_local_ready == 1 after drain");

        @(negedge clk);
        r_ready = 1'b0;

        // -----------------------------------------------------------------
        // Test 3: Backpressure, 2-slot FIFO full & no comb ready loop
        // -----------------------------------------------------------------
        flit_1      = pack_flit(2'd1, 2'd3, PKT_RESULT_RETURN, 1'b0, 8'h10,
                                48'h1111_2222_3333, 64'h0123_4567_89AB_CDEF);
        flit_2      = pack_flit(2'd3, 2'd2, PKT_RECIPE_REQ,    1'b1, 8'h11,
                                48'h4444_5555_6666, 64'hFEDC_BA98_7654_3210);
        flit_3_drop = pack_flit(2'd2, 2'd0, PKT_SEAL_REQ,      1'b1, 8'h99,
                                48'hDEAD_DEAD_DEAD, 64'hEEEE_EEEE_EEEE_EEEE);
        flit_4_drop = pack_flit(2'd0, 2'd2, PKT_SEAL_RESP,     1'b1, 8'h9A,
                                48'hBEEF_BEEF_BEEF, 64'h7777_7777_7777_7777);

        // Push flit_1 on transit with r_ready == 0
        @(negedge clk);
        r_ready          = 1'b0;
        ss_transit_valid = 1'b1;
        ss_transit_data  = flit_1;
        ss_local_valid   = 1'b0;
        #1;
        check_bit(ss_transit_ready, 1'b1, "T3: transit ready for flit_1");
        check_bit(ss_local_ready,   1'b0, "T3: local masked while transit valid");

        @(posedge clk);
        #1;
        check_bit(r_valid,          1'b1,   "T3: r_valid == 1 after flit_1");
        check_cnt(r_count,          2'd1,   "T3: r_count == 1 after flit_1");
        check_flit(r_data,          flit_1, "T3: head is flit_1");
        check_bit(ss_transit_ready, 1'b1,   "T3: transit ready at count 1");

        // Push flit_2 on local with r_ready == 0
        @(negedge clk);
        ss_transit_valid = 1'b0;
        ss_transit_data  = {FLIT_W{1'b0}};
        ss_local_valid   = 1'b1;
        ss_local_data    = flit_2;
        #1;
        check_bit(ss_local_ready,   1'b1, "T3: local ready for flit_2");
        check_bit(ss_transit_ready, 1'b1, "T3: transit ready for flit_2");

        @(posedge clk);
        #1;
        check_bit(r_valid,          1'b1,   "T3: r_valid == 1 when full");
        check_cnt(r_count,          2'd2,   "T3: r_count == 2 when full");
        check_flit(r_data,          flit_1, "T3: head remains flit_1 when full");
        check_bit(ss_transit_ready, 1'b0,   "T3: ss_transit_ready == 0 when full");
        check_bit(ss_local_ready,   1'b0,   "T3: ss_local_ready == 0 when full");

        // Mid-test combinational loop check: toggle r_ready high while full before posedge
        @(negedge clk);
        ss_transit_valid = 1'b0;
        ss_local_valid   = 1'b0;
        r_ready          = 1'b1;
        #1;
        check_cnt(r_count,          2'd2, "T3: count still 2 before edge");
        check_bit(ss_transit_ready, 1'b0, "T3: no comb r_ready->ss_transit_ready when full");
        check_bit(ss_local_ready,   1'b0, "T3: no comb r_ready->ss_local_ready when full");

        // Re-check with both valids asserted and r_ready high before posedge
        ss_transit_valid = 1'b1;
        ss_transit_data  = flit_3_drop;
        ss_local_valid   = 1'b1;
        ss_local_data    = flit_4_drop;
        #1;
        check_bit(ss_transit_ready, 1'b0, "T3: transit_ready stays 0 (valids+r_ready high, full)");
        check_bit(ss_local_ready,   1'b0, "T3: local_ready stays 0 (valids+r_ready high, full)");

        // Drop r_ready back low before posedge so FIFO stays full for overflow push attempt
        r_ready = 1'b0;
        #1;
        check_bit(ss_transit_ready, 1'b0, "T3: transit_ready == 0 for 3rd flit attempt");
        check_bit(ss_local_ready,   1'b0, "T3: local_ready == 0 for 3rd flit attempt");

        @(posedge clk);
        #1;
        check_cnt(r_count,          2'd2,   "T3: r_count stays 2 after full push attempt");
        check_bit(r_valid,          1'b1,   "T3: r_valid stays 1 after full push attempt");
        check_flit(r_data,          flit_1, "T3: head not overwritten by flit_3_drop");
        check_bit(ss_transit_ready, 1'b0,   "T3: transit_ready stays 0 after full push attempt");
        check_bit(ss_local_ready,   1'b0,   "T3: local_ready stays 0 after full push attempt");

        // Also attempt local-only push while full
        @(negedge clk);
        ss_transit_valid = 1'b0;
        ss_local_valid   = 1'b1;
        ss_local_data    = flit_4_drop;
        r_ready          = 1'b0;
        #1;
        check_bit(ss_local_ready, 1'b0, "T3: local_ready == 0 on local-only full attempt");
        @(posedge clk);
        #1;
        check_cnt(r_count, 2'd2,   "T3: r_count stays 2 after local-only full attempt");
        check_flit(r_data, flit_1, "T3: head intact after local-only full attempt");

        // Drain flit_1 while attempting transit push at count==2 (must NOT accept push since ready==0)
        @(negedge clk);
        ss_transit_valid = 1'b1;
        ss_transit_data  = flit_3_drop;
        ss_local_valid   = 1'b0;
        r_ready          = 1'b1;
        #1;
        check_bit(ss_transit_ready, 1'b0,   "T3: transit_ready == 0 on drain-from-full edge");
        check_bit(r_valid,          1'b1,   "T3: r_valid == 1 before draining flit_1");
        check_flit(r_data,          flit_1, "T3: flit_1 exits first");

        @(posedge clk);
        #1;
        check_cnt(r_count,          2'd1,   "T3: count 2->1 (flit_3_drop rejected on full drain)");
        check_bit(r_valid,          1'b1,   "T3: r_valid == 1 after flit_1 drain");
        check_flit(r_data,          flit_2, "T3: flit_2 advances to head");
        check_bit(ss_transit_ready, 1'b1,   "T3: transit_ready reasserts after count drops to 1");

        // Drain flit_2 with no incoming valid
        @(negedge clk);
        ss_transit_valid = 1'b0;
        ss_transit_data  = {FLIT_W{1'b0}};
        r_ready          = 1'b1;
        #1;
        check_flit(r_data, flit_2, "T3: flit_2 exits second");

        @(posedge clk);
        #1;
        check_bit(r_valid,          1'b0, "T3: r_valid == 0 after flit_2 drain");
        check_cnt(r_count,          2'd0, "T3: r_count == 0 after flit_2 drain");
        check_bit(ss_transit_ready, 1'b1, "T3: transit_ready == 1 after full drain");
        check_bit(ss_local_ready,   1'b1, "T3: local_ready == 1 after full drain");

        // Confirm no stray 3rd flit remains on next cycle
        @(posedge clk);
        #1;
        check_bit(r_valid, 1'b0, "T3: no dropped flit leaked into FIFO");
        check_cnt(r_count, 2'd0, "T3: count remains 0 after drain");

        @(negedge clk);
        r_ready = 1'b0;

        // -----------------------------------------------------------------
        // Test 4: Anti-deadlock strict transit priority
        // -----------------------------------------------------------------
        flit_transit = pack_flit(2'd2, 2'd0, PKT_RECIPE_BCAST, 1'b0, 8'h20,
                                 48'hAAAA_BBBB_CCCC, 64'h1010_2020_3030_4040);
        flit_local   = pack_flit(2'd0, 2'd1, PKT_SEAL_REQ,     1'b1, 8'h21,
                                 48'hDDDD_EEEE_FFFF, 64'h5050_6060_7070_8080);

        // Assert both valid simultaneously at r_count == 0
        @(negedge clk);
        r_ready          = 1'b0;
        ss_transit_valid = 1'b1;
        ss_transit_data  = flit_transit;
        ss_local_valid   = 1'b1;
        ss_local_data    = flit_local;
        #1;
        check_bit(ss_transit_ready, 1'b1, "T4: transit wins priority (ready == 1)");
        check_bit(ss_local_ready,   1'b0, "T4: local stalled by transit (ready == 0)");

        @(posedge clk);
        #1;
        check_bit(r_valid,          1'b1,         "T4: r_valid == 1 after transit accepted");
        check_cnt(r_count,          2'd1,         "T4: only 1 flit accepted on collision");
        check_flit(r_data,          flit_transit, "T4: transit flit entered FIFO");
        check_bit(ss_transit_ready, 1'b1,         "T4: transit stays ready at count 1");
        check_bit(ss_local_ready,   1'b0,         "T4: local stays stalled at count 1 while transit valid");

        // Drop transit valid; waiting local flit must be accepted on the next edge
        @(negedge clk);
        ss_transit_valid = 1'b0;
        ss_transit_data  = {FLIT_W{1'b0}};
        ss_local_valid   = 1'b1;
        ss_local_data    = flit_local;
        #1;
        check_bit(ss_local_ready,   1'b1, "T4: local ready once transit drops");
        check_bit(ss_transit_ready, 1'b1, "T4: transit ready at count 1");

        @(posedge clk);
        #1;
        check_bit(r_valid,          1'b1,         "T4: r_valid == 1 after local accepted");
        check_cnt(r_count,          2'd2,         "T4: r_count == 2 after local accepted");
        check_flit(r_data,          flit_transit, "T4: transit flit still at head");
        check_bit(ss_transit_ready, 1'b0,         "T4: transit ready == 0 at count 2");
        check_bit(ss_local_ready,   1'b0,         "T4: local ready == 0 at count 2");

        // Drain both and verify strict order: transit then local
        @(negedge clk);
        ss_local_valid = 1'b0;
        ss_local_data  = {FLIT_W{1'b0}};
        r_ready        = 1'b1;
        #1;
        check_flit(r_data, flit_transit, "T4: transit flit drains first");

        @(posedge clk);
        #1;
        check_bit(r_valid, 1'b1,       "T4: r_valid == 1 for waiting local flit");
        check_cnt(r_count, 2'd1,       "T4: r_count == 1 after transit drain");
        check_flit(r_data, flit_local, "T4: local flit drains second");

        @(posedge clk);
        #1;
        check_bit(r_valid, 1'b0, "T4: r_valid == 0 after both drain");
        check_cnt(r_count, 2'd0, "T4: r_count == 0 after both drain");

        // Also verify transit priority when filling the last slot (r_count == 1)
        flit_prime = pack_flit(2'd0, 2'd1, PKT_TASK_SPLIT,    1'b0, 8'h30,
                               48'h0001_0002_0003, 64'hAAAA_0000_0000_0001);
        flit_t2    = pack_flit(2'd1, 2'd3, PKT_RESULT_RETURN, 1'b0, 8'h31,
                               48'h0004_0005_0006, 64'hBBBB_0000_0000_0002);
        flit_l2    = pack_flit(2'd3, 2'd2, PKT_SEAL_RESP,     1'b1, 8'h32,
                               48'h0007_0008_0009, 64'hCCCC_0000_0000_0003);

        @(negedge clk);
        r_ready          = 1'b0;
        ss_transit_valid = 1'b0;
        ss_local_valid   = 1'b1;
        ss_local_data    = flit_prime;
        @(posedge clk);
        #1;
        check_cnt(r_count, 2'd1,       "T4b: primed to count 1");
        check_flit(r_data, flit_prime, "T4b: head is flit_prime");

        // Collision on the last available slot: transit wins, FIFO becomes full
        @(negedge clk);
        ss_transit_valid = 1'b1;
        ss_transit_data  = flit_t2;
        ss_local_valid   = 1'b1;
        ss_local_data    = flit_l2;
        #1;
        check_bit(ss_transit_ready, 1'b1, "T4b: transit wins last slot");
        check_bit(ss_local_ready,   1'b0, "T4b: local blocked on last slot");
        @(posedge clk);
        #1;
        check_cnt(r_count,          2'd2,       "T4b: FIFO full at count 2");
        check_flit(r_data,          flit_prime, "T4b: head remains flit_prime");
        check_bit(ss_transit_ready, 1'b0,       "T4b: transit ready 0 when full");
        check_bit(ss_local_ready,   1'b0,       "T4b: local ready 0 when full");

        // Drain flit_prime while holding flit_l2 (flit_l2 still blocked because count==2)
        @(negedge clk);
        ss_transit_valid = 1'b0;
        ss_local_valid   = 1'b1;
        ss_local_data    = flit_l2;
        r_ready          = 1'b1;
        #1;
        check_bit(ss_local_ready, 1'b0, "T4b: local still blocked on drain-from-full");
        @(posedge clk);
        #1;
        check_cnt(r_count,        2'd1,    "T4b: count 2->1 after flit_prime drain");
        check_flit(r_data,        flit_t2, "T4b: flit_t2 now at head");
        check_bit(ss_local_ready, 1'b1,    "T4b: local ready now at count 1");

        // Simultaneous pop flit_t2 + push flit_l2 at count == 1
        @(negedge clk);
        #1;
        check_bit(ss_local_ready, 1'b1,    "T4b: local ready for sim push+pop");
        check_flit(r_data,        flit_t2, "T4b: flit_t2 drains while flit_l2 pushes");
        @(posedge clk);
        #1;
        check_cnt(r_count, 2'd1,    "T4b: count stays 1 on local sim push+pop");
        check_flit(r_data, flit_l2, "T4b: flit_l2 now at head");

        // Drain flit_l2
        @(negedge clk);
        ss_local_valid = 1'b0;
        r_ready        = 1'b1;
        @(posedge clk);
        #1;
        check_bit(r_valid, 1'b0, "T4b: empty after flit_l2 drain");
        check_cnt(r_count, 2'd0, "T4b: count 0 after flit_l2 drain");

        @(negedge clk);
        r_ready = 1'b0;

        // -----------------------------------------------------------------
        // Test 5: Full-throughput streaming (sim push + pop at count == 1)
        // -----------------------------------------------------------------
        for (idx = 0; idx < 9; idx = idx + 1) begin
            s_orig = idx[1:0];
            s_dest = s_orig + 2'd1;
            s_seq  = 8'h40 + idx[7:0];
            stream_flits[idx] = pack_flit(
                s_orig,
                s_dest,
                PKT_SEAL_RESP,
                (idx == 8) ? 1'b1 : 1'b0,
                s_seq,
                {16'h5354, 16'h524D, 8'h00, s_seq},
                {32'h900D_0000 + idx, 32'hF00D_0000 ^ (idx * 32'h0101_0101)}
            );
        end

        push_cnt = 0;
        pop_cnt  = 0;

        // Prime 1 flit (stream_flits[0]) to bring r_count to 1
        @(negedge clk);
        r_ready          = 1'b0;
        ss_transit_valid = 1'b1;
        ss_transit_data  = stream_flits[0];
        ss_local_valid   = 1'b0;
        ss_local_data    = {FLIT_W{1'b0}};
        #1;
        check_bit(ss_transit_ready, 1'b1, "T5: transit ready for prime flit");
        check_bit(r_valid,          1'b0, "T5: r_valid == 0 before prime");

        @(posedge clk);
        #1;
        push_cnt = push_cnt + 1;
        check_bit(r_valid,          1'b1,            "T5: r_valid == 1 after prime");
        check_cnt(r_count,          2'd1,            "T5: r_count == 1 after prime");
        check_bit(ss_transit_ready, 1'b1,            "T5: transit ready stays 1 after prime");
        check_flit(r_data,          stream_flits[0], "T5: head is stream_flits[0]");

        // Stream 8 consecutive flits with simultaneous push + pop every single cycle
        for (idx = 1; idx <= 8; idx = idx + 1) begin
            @(negedge clk);
            r_ready          = 1'b1;
            ss_transit_valid = 1'b1;
            ss_transit_data  = stream_flits[idx];
            ss_local_valid   = 1'b0;
            #1;
            check_bit(r_valid,          1'b1,                "T5: stream pre-edge r_valid == 1");
            check_cnt(r_count,          2'd1,                "T5: stream pre-edge r_count == 1");
            check_bit(ss_transit_ready, 1'b1,                "T5: stream pre-edge transit_ready == 1");
            check_bit(ss_local_ready,   1'b0,                "T5: stream pre-edge local_ready == 0");
            check_flit(r_data,          stream_flits[idx-1], "T5: stream popping expected flit in FIFO order");

            @(posedge clk);
            #1;
            push_cnt = push_cnt + 1;
            pop_cnt  = pop_cnt + 1;
            check_bit(r_valid,          1'b1,              "T5: stream post-edge r_valid == 1");
            check_cnt(r_count,          2'd1,              "T5: stream post-edge r_count stays 1");
            check_bit(ss_transit_ready, 1'b1,              "T5: stream post-edge transit_ready stays 1");
            check_flit(r_data,          stream_flits[idx], "T5: stream next flit advances to head");
        end

        // Drain the final (9th) flit stream_flits[8]
        @(negedge clk);
        ss_transit_valid = 1'b0;
        ss_transit_data  = {FLIT_W{1'b0}};
        r_ready          = 1'b1;
        #1;
        check_bit(r_valid, 1'b1,            "T5: final drain r_valid == 1");
        check_cnt(r_count, 2'd1,            "T5: final drain r_count == 1");
        check_flit(r_data, stream_flits[8], "T5: final flit stream_flits[8] exits");

        @(posedge clk);
        #1;
        pop_cnt = pop_cnt + 1;
        check_bit(r_valid,          1'b0, "T5: r_valid == 0 after 9th flit drain");
        check_cnt(r_count,          2'd0, "T5: r_count == 0 after 9th flit drain");
        check_bit(ss_transit_ready, 1'b1, "T5: transit_ready == 1 after streaming");
        check_bit(ss_local_ready,   1'b1, "T5: local_ready == 1 after streaming");

        // Extra cycle to confirm zero duplicate output
        @(posedge clk);
        #1;
        check_bit(r_valid, 1'b0, "T5: no duplicate 10th flit");
        check_cnt(r_count, 2'd0, "T5: count remains 0 after streaming");
        check_int(push_cnt, 9,   "T5: total pushed flits == 9");
        check_int(pop_cnt,  9,   "T5: total popped flits == 9");

        // -----------------------------------------------------------------
        // Final summary
        // -----------------------------------------------------------------
        if (fail_cnt == 0) begin
            $display("[PASS] tb_samber_doorway: %0d checks passed, 0 failed", pass_cnt);
            $finish;
        end else begin
            $display("[FAIL] tb_samber_doorway: %0d checks passed, %0d failed", pass_cnt, fail_cnt);
            $fatal(1);
        end
    end

endmodule

`default_nettype wire
