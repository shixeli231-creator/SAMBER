`timescale 1ns/1ps
`default_nettype none

// SAMBER v0.5 Scaled-Up Workload Testbench (FPGA-Safe Tier: 4 cores)
//   - PC_W=10    -> 1024-instruction private IMEM per core
//   - BANK_W=12  -> 4096 x 32b DMEM per core (64 KB cluster SRAM, 14-bit global addr)
//   - SLICE_W=6  -> 64-word slices = 256 items/wave + automatic multi-wave tiling
//
// Runs 3 real Node-assembled .hex binaries from tools/samber_asm.mjs:
//   W1: image_blend_256.hex (cold 256-pixel filter, bit-exact vs 1-core scalar)
//   W2: image_blend_256.hex (reheat same frame, verifies 4/4 Gear 1 Amber hits!)
//   W3: ai_dot_512.hex      (512-element dot product, 2-wave auto-tiled REDUCE_ADD!)
//   W4: func_branch_test.hex (CALL/RET/JMP/BEQ/BNE/BGE/AND/OR/SLT/SLL/SRA)

module tb_samber_v05_workloads;

    localparam integer PC_W    = 10;
    localparam integer BANK_W  = 12;
    localparam integer GADDR_W = BANK_W + 2; // 14-bit
    localparam integer SLICE_W = 6;          // 64-word slices (256/wave)

    reg                 clk;
    reg                 rst_n;
    reg                 imem_we;
    reg  [1:0]          imem_wcore;
    reg  [PC_W-1:0]     imem_waddr;
    reg  [31:0]         imem_wdata;
    reg                 dmem_boot_en;
    reg                 dmem_boot_we;
    reg  [GADDR_W-1:0]  dmem_boot_addr;
    reg  [31:0]         dmem_boot_wdata;
    wire [31:0]         dmem_boot_rdata;

    reg  [3:0]          core_start;
    reg  [PC_W-1:0]     core_start_pc0, core_start_pc1, core_start_pc2, core_start_pc3;
    wire [3:0]          core_halted, core_running;
    wire [31:0]         dbg_reg_data;
    wire [7:0]          crys_ok_count, crys_rej_count;
    wire [2:0]          last_reject_code;
    wire [63:0]         last_pattern_id;
    wire [7:0]          hwy_bcast_count, ring_hop_count, direct_ret_count;
    wire [31:0]         kitchen_runs_packed, reheat_hits_packed;
    wire [7:0]          dish_conf_packed;

    samber_4core_top #(
        .PC_W   (PC_W),
        .BANK_W (BANK_W),
        .SLICE_W(SLICE_W)
    ) dut (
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

    // Standalone 1-Core Scalar v0.5 Baseline (same PC_W=10, BANK_W=12, local SRAM)
    reg                 b_imem_we;
    reg  [PC_W-1:0]     b_imem_waddr;
    reg  [31:0]         b_imem_wdata;
    wire [PC_W-1:0]     b_imem_raddr;
    wire [31:0]         b_imem_rdata;
    reg                 b_boot_en, b_boot_we;
    reg  [BANK_W-1:0]   b_boot_addr;
    reg  [31:0]         b_boot_wdata;
    wire [31:0]         b_boot_rdata;
    reg                 b_start_en;
    wire                b_running, b_halted, b_mem_err;
    wire [PC_W-1:0]     b_pc;
    wire [31:0]         b_retired;
    wire                b_loc_en, b_loc_we;
    wire [BANK_W-1:0]   b_loc_addr;
    wire [31:0]         b_loc_wdata, b_loc_rdata;
    wire                b_rem_req_v, b_rem_req_we;
    wire [GADDR_W-1:0]  b_rem_addr;
    wire [31:0]         b_rem_wdata;
    wire                b_ret_v, b_ret_bt;
    wire [PC_W-1:0]     b_ret_pc, b_ret_btgt;
    wire [31:0]         b_ret_inst;
    wire [31:0]         b_dbg_reg_data;

    samber_imem #(.DEPTH(1024), .ADDR_W(PC_W)) u_base_imem (
        .clk     (clk),
        .wr_en   (b_imem_we),
        .wr_addr (b_imem_waddr),
        .wr_wdata(b_imem_wdata),
        .rd_addr (b_imem_raddr),
        .rd_data (b_imem_rdata)
    );

    samber_dmem #(.DEPTH(4096), .ADDR_W(BANK_W)) u_base_dmem (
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

    samber_c1_stove #(.CORE_ID(0), .PC_W(PC_W), .BANK_W(BANK_W)) u_base_stove (
        .clk              (clk),
        .rst_n            (rst_n),
        .start_en         (b_start_en),
        .start_pc         ({PC_W{1'b0}}),
        .stall_in         (1'b0),
        .hijack_en        (1'b0),
        .hijack_pc        ({PC_W{1'b0}}),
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
        #5000000;
        $display("FAIL: watchdog timeout");
        $fatal(1);
    end

    integer pass_cnt, fail_cnt, i;
    reg [31:0] prog_buf [0:1023];
    reg [31:0] img_a [0:255];
    reg [31:0] img_b [0:255];
    reg [31:0] dot_w [0:511];
    reg [31:0] dot_x [0:511];
    reg [31:0] rd_tmp, exp_dot;
    reg [31:0] kit_before, reh_before;
    integer    cyc_w1, cyc_w2, cyc_w3, cyc_w4, cyc_base_img, cyc_base_dot;

    function [31:0] gold_blend;
        input [31:0] a, b;
        reg [31:0] sh;
        begin
            sh = $signed(a) >>> 2;
            gold_blend = (((a * 32'd3) + (b * 32'd5)) ^ sh) + 32'd42;
        end
    endfunction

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

    task write_dmem;
        input [GADDR_W-1:0] gaddr;
        input [31:0]        data;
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
        input  [GADDR_W-1:0] gaddr;
        output [31:0]        data;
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

    task load_hex_to_core;
        input [1:0] core;
        input integer count;
        integer k;
        begin
            for (k = 0; k < count; k = k + 1) begin
                @(negedge clk);
                imem_we = 1'b1; imem_wcore = core; imem_waddr = k[PC_W-1:0]; imem_wdata = prog_buf[k];
                @(posedge clk);
            end
            @(negedge clk);
            imem_we = 1'b0;
        end
    endtask

    task load_hex_to_base;
        input integer count;
        integer k;
        begin
            for (k = 0; k < count; k = k + 1) begin
                @(negedge clk);
                b_imem_we = 1'b1; b_imem_waddr = k[PC_W-1:0]; b_imem_wdata = prog_buf[k];
                @(posedge clk);
            end
            @(negedge clk);
            b_imem_we = 1'b0;
        end
    endtask

    task base_write_dmem;
        input [BANK_W-1:0] addr;
        input [31:0]       data;
        begin
            @(negedge clk);
            b_boot_en = 1'b1; b_boot_we = 1'b1; b_boot_addr = addr; b_boot_wdata = data;
            @(posedge clk);
            @(negedge clk);
            b_boot_en = 1'b0; b_boot_we = 1'b0;
        end
    endtask

    task base_read_dmem;
        input  [BANK_W-1:0] addr;
        output [31:0]       data;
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

    task start_core_and_wait;
        input  [1:0]      core;
        output integer    elapsed;
        begin
            elapsed = 0;
            @(negedge clk);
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

    initial begin
        pass_cnt = 0; fail_cnt = 0;
        rst_n = 1'b0; imem_we = 1'b0; imem_wcore = 2'd0; imem_waddr = 0; imem_wdata = 0;
        dmem_boot_en = 1'b0; dmem_boot_we = 1'b0; dmem_boot_addr = 0; dmem_boot_wdata = 0;
        core_start = 4'b0;
        core_start_pc0 = 0; core_start_pc1 = 0; core_start_pc2 = 0; core_start_pc3 = 0;
        b_imem_we = 1'b0; b_imem_waddr = 0; b_imem_wdata = 0;
        b_boot_en = 1'b0; b_boot_we = 1'b0; b_boot_addr = 0; b_boot_wdata = 0;
        b_start_en = 1'b0;

        repeat (3) @(posedge clk);
        @(negedge clk);
        rst_n = 1'b1;

        // =====================================================================
        // W1: 256-Pixel Image Blend (Cold, assembled from image_blend_256.sasm)
        // =====================================================================
        $readmemh("c:/Users/shixe/Documents/bassilisc/programs/image_blend_256.hex", prog_buf);
        load_hex_to_core(2'd0, 32);
        load_hex_to_base(32);

        for (i = 0; i < 256; i = i + 1) begin
            img_a[i] = (i == 7) ? 32'hFFFF_FFEC : (i * 17 + 5);
            img_b[i] = i * 29 + 11;
            write_dmem(14'h0000 + i[13:0], img_a[i]);
            write_dmem(14'h0200 + i[13:0], img_b[i]);
            base_write_dmem(12'h000 + i[11:0], img_a[i]);
            base_write_dmem(12'h200 + i[11:0], img_b[i]);
        end

        start_core_and_wait(2'd0, cyc_w1);
        for (i = 0; i < 256; i = i + 1) begin
            read_dmem(14'h0400 + i[13:0], rd_tmp);
            check32(rd_tmp, gold_blend(img_a[i], img_b[i]), "w1_blend256_cold");
        end

        base_start_and_wait(cyc_base_img);
        for (i = 0; i < 256; i = i + 1) begin
            base_read_dmem(12'h400 + i[11:0], rd_tmp);
            check32(rd_tmp, gold_blend(img_a[i], img_b[i]), "w1_base_blend256");
        end

        // =====================================================================
        // W2: Same 256-Pixel Frame Re-Run -> 4/4 Gear 1 Amber Reheat (0 kitchen runs!)
        // =====================================================================
        kit_before = kitchen_runs_packed;
        reh_before = reheat_hits_packed;
        start_core_and_wait(2'd0, cyc_w2);
        check32(kitchen_runs_packed, kit_before, "w2_zero_kitchen_runs");
        check32({24'd0, reheat_hits_packed[7:0]   - reh_before[7:0]},   32'd1, "w2_c0_reheat");
        check32({24'd0, reheat_hits_packed[15:8]  - reh_before[15:8]},  32'd1, "w2_c1_reheat");
        check32({24'd0, reheat_hits_packed[23:16] - reh_before[23:16]}, 32'd1, "w2_c2_reheat");
        check32({24'd0, reheat_hits_packed[31:24] - reh_before[31:24]}, 32'd1, "w2_c3_reheat");
        for (i = 0; i < 256; i = i + 1) begin
            read_dmem(14'h0400 + i[13:0], rd_tmp);
            check32(rd_tmp, gold_blend(img_a[i], img_b[i]), "w2_blend256_reheat");
        end

        // =====================================================================
        // W3: 512-Element Neural-Net Dot Product (2-Wave Auto-Tiled REDUCE_ADD!)
        //     Data sits in Core 1 Bank 1 (0x1000, 0x1400). Runs on Core 0.
        // =====================================================================
        $readmemh("c:/Users/shixe/Documents/bassilisc/programs/ai_dot_512.hex", prog_buf);
        load_hex_to_core(2'd0, 24);
        load_hex_to_base(24);

        exp_dot = 32'd0;
        for (i = 0; i < 512; i = i + 1) begin
            dot_w[i] = (i % 13) - 6;
            dot_x[i] = (i * 3 + 7) % 19;
            write_dmem(14'h1000 + i[13:0], dot_w[i]);
            write_dmem(14'h1400 + i[13:0], dot_x[i]);
            base_write_dmem(12'h000 + i[11:0], dot_w[i]);
            base_write_dmem(12'h400 + i[11:0], dot_x[i]);
            exp_dot = exp_dot + (dot_w[i] * dot_x[i]);
        end

        start_core_and_wait(2'd0, cyc_w3);
        check32(dbg_reg_data, exp_dot, "w3_ai_dot_512");
        check32({24'd0, crys_ok_count},   32'd3,   "w3_crys_cnt_once_per_loop");

        // Run exact same dot_loop on local Bank 0 in 1-core baseline (replace LI bases with 0x0000/0x0400)
        prog_buf[0] = 32'h7100_0000; // LI r1, 0x0000
        prog_buf[1] = 32'h7200_0400; // LI r2, 0x0400
        load_hex_to_base(24);
        base_start_and_wait(cyc_base_dot);
        check32(b_dbg_reg_data, exp_dot, "w3_base_dot_512");

        // =====================================================================
        // W4: Subroutines, Branches & Extended ALU (func_branch_test.hex)
        // =====================================================================
        $readmemh("c:/Users/shixe/Documents/bassilisc/programs/func_branch_test.hex", prog_buf);
        load_hex_to_core(2'd0, 32);

        start_core_and_wait(2'd0, cyc_w4);
        read_dmem(14'h0800, rd_tmp); check32(rd_tmp, 32'h0000_000F, "w4_and");
        read_dmem(14'h0801, rd_tmp); check32(rd_tmp, 32'h0000_0FFF, "w4_or");
        read_dmem(14'h0802, rd_tmp); check32(rd_tmp, 32'd1,         "w4_slt");
        read_dmem(14'h0803, rd_tmp); check32(rd_tmp, 32'd8,         "w4_sll");
        read_dmem(14'h0804, rd_tmp); check32(rd_tmp, 32'hFFFF_FFFE, "w4_sra");
        read_dmem(14'h0805, rd_tmp); check32(rd_tmp, 32'd16,        "w4_call_ret_br_jmp");

        $display("v0.5 1-Core Baseline (local SRAM): ImageBlend256=%0d | AIDot512=%0d",
                 cyc_base_img, cyc_base_dot);
        $display("v0.5 4-Core SAMBER Cycles: W1_Blend256_Cold=%0d | W2_Blend256_Reheat=%0d | W3_AIDot512_2Wave=%0d | W4_FuncBranch=%0d",
                 cyc_w1, cyc_w2, cyc_w3, cyc_w4);
        $display("v0.5 Speedup vs 1-Core: Blend256_Cold=%.2fx | Blend256_Reheat=%.2fx | AIDot512_2Wave=%.2fx",
                 (1.0 * cyc_base_img) / cyc_w1,
                 (1.0 * cyc_base_img) / cyc_w2,
                 (1.0 * cyc_base_dot) / cyc_w3);
        $display("v0.5 Telemetry: RingHops=%0d | HwyBcasts=%0d | DirectReturns=%0d | CrysOK=%0d | CrysRej=%0d",
                 ring_hop_count, hwy_bcast_count, direct_ret_count, crys_ok_count, crys_rej_count);
        $display("[PASS] tb_samber_v05_workloads: %0d checks passed, 0 failed", pass_cnt);
        $finish;
    end

endmodule

`default_nettype wire
