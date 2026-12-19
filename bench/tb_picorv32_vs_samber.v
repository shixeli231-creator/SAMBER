`timescale 1ns/1ps

// Unbiased Head-to-Head Simulation Testbench:
// Official proven PicoRV32 (RV32IM, ENABLE_FAST_MUL=1, BARREL_SHIFTER=1)
// running against ZERO-WAIT-STATE look-ahead SRAM (PicoRV32's fastest possible
// memory interface) on the EXACT SAME 5 workloads and test data as SAMBER v0.5:
//   W1: image_blend_256 (cold)
//   W2: image_blend_256 (repeat frame - PicoRV32 must recompute)
//   W3: ai_dot_512 (512-element dot product)
//   W4: progc_recurrence_64 (loop-carried recurrence, non-crystallizable)
//   W5: func_branch_test (subroutines, branches, extended ALU)

module tb_picorv32_vs_samber;

    localparam integer MEM_WORDS = 16384; // 64 KB unified SRAM (matches SAMBER 64 KB cluster)

    reg clk;
    reg resetn;
    wire trap;

    wire        mem_valid;
    wire        mem_instr;
    reg         mem_ready;
    wire [31:0] mem_addr;
    wire [31:0] mem_wdata;
    wire [3:0]  mem_wstrb;
    reg  [31:0] mem_rdata;

    wire        mem_la_read;
    wire        mem_la_write;
    wire [31:0] mem_la_addr;
    wire [31:0] mem_la_wdata;
    wire [3:0]  mem_la_wstrb;

    wire        pcpi_valid_un;
    wire [31:0] pcpi_insn_un, pcpi_rs1_un, pcpi_rs2_un;
    wire [31:0] eoi_un;
    wire        trace_valid_un;
    wire [35:0] trace_data_un;

    reg [31:0] mem [0:MEM_WORDS-1];

    // Zero-wait-state look-ahead memory interface (fastest possible PicoRV32 bus!)
    always @(posedge clk) begin
        mem_ready <= 1'b0;
        if (resetn) begin
            if (mem_la_read) begin
                mem_rdata <= mem[mem_la_addr[15:2]];
                mem_ready <= 1'b1;
            end else if (mem_la_write) begin
                if (mem_la_wstrb[0]) mem[mem_la_addr[15:2]][7:0]   <= mem_la_wdata[7:0];
                if (mem_la_wstrb[1]) mem[mem_la_addr[15:2]][15:8]  <= mem_la_wdata[15:8];
                if (mem_la_wstrb[2]) mem[mem_la_addr[15:2]][23:16] <= mem_la_wdata[23:16];
                if (mem_la_wstrb[3]) mem[mem_la_addr[15:2]][31:24] <= mem_la_wdata[31:24];
                mem_ready <= 1'b1;
            end
        end
    end

    picorv32 #(
        .ENABLE_COUNTERS     (1),
        .ENABLE_COUNTERS64   (0),
        .ENABLE_REGS_16_31   (1),
        .ENABLE_REGS_DUALPORT(1),
        .LATCHED_MEM_RDATA   (0),
        .TWO_STAGE_SHIFT     (1),
        .BARREL_SHIFTER      (1),
        .TWO_CYCLE_COMPARE   (0),
        .TWO_CYCLE_ALU       (0),
        .COMPRESSED_ISA      (0),
        .CATCH_MISALIGN      (1),
        .CATCH_ILLINSN       (1),
        .ENABLE_PCPI         (0),
        .ENABLE_MUL          (0),
        .ENABLE_FAST_MUL     (1),
        .ENABLE_DIV          (0),
        .ENABLE_IRQ          (0),
        .ENABLE_TRACE        (0),
        .REGS_INIT_ZERO      (1),
        .PROGADDR_RESET      (32'h0000_0000)
    ) dut (
        .clk         (clk),
        .resetn      (resetn),
        .trap        (trap),
        .mem_valid   (mem_valid),
        .mem_instr   (mem_instr),
        .mem_ready   (mem_ready),
        .mem_addr    (mem_addr),
        .mem_wdata   (mem_wdata),
        .mem_wstrb   (mem_wstrb),
        .mem_rdata   (mem_rdata),
        .mem_la_read (mem_la_read),
        .mem_la_write(mem_la_write),
        .mem_la_addr (mem_la_addr),
        .mem_la_wdata(mem_la_wdata),
        .mem_la_wstrb(mem_la_wstrb),
        .pcpi_valid  (pcpi_valid_un),
        .pcpi_insn   (pcpi_insn_un),
        .pcpi_rs1    (pcpi_rs1_un),
        .pcpi_rs2    (pcpi_rs2_un),
        .pcpi_wr     (1'b0),
        .pcpi_rd     (32'd0),
        .pcpi_wait   (1'b0),
        .pcpi_ready  (1'b0),
        .irq         (32'd0),
        .eoi         (eoi_un),
        .trace_valid (trace_valid_un),
        .trace_data  (trace_data_un)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    initial begin
        #5000000;
        $display("FAIL: watchdog timeout");
        $fatal(1);
    end

    integer i, pass_cnt;
    integer cyc_w1, cyc_w2, cyc_w3, cyc_w4, cyc_w5;
    reg [31:0] img_a [0:255];
    reg [31:0] img_b [0:255];
    reg [31:0] dot_w [0:511];
    reg [31:0] dot_x [0:511];
    reg [31:0] c_rec [0:64];
    reg [31:0] exp_dot;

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
                $display("FAIL [%0s]: got 32'h%08h (%0d), expected 32'h%08h (%0d)",
                         lbl, actual, $signed(actual), expected, $signed(expected));
                $fatal(1);
            end
        end
    endtask

    task clear_mem;
        integer k;
        begin
            for (k = 0; k < MEM_WORDS; k = k + 1) mem[k] = 32'd0;
        end
    endtask

    task run_until_trap;
        output integer elapsed;
        begin
            elapsed = 0;
            resetn = 1'b0;
            repeat (3) @(posedge clk);
            @(negedge clk);
            resetn = 1'b1;
            while (trap !== 1'b1) begin
                @(posedge clk);
                elapsed = elapsed + 1;
                if (elapsed > 200000) begin
                    $display("FAIL: run_until_trap timeout");
                    $fatal(1);
                end
            end
        end
    endtask

    initial begin
        pass_cnt = 0;
        resetn = 1'b0;
        mem_ready = 1'b0;
        mem_rdata = 32'd0;

        // =====================================================================
        // W1: image_blend_256 (Cold)
        // =====================================================================
        clear_mem();
        $readmemh("c:/Users/shixe/Documents/bassilisc/bench/rv32_image_blend_256.hex", mem, 0, 63);
        for (i = 0; i < 256; i = i + 1) begin
            img_a[i] = (i == 7) ? 32'hFFFF_FFEC : (i * 17 + 5);
            img_b[i] = i * 29 + 11;
            mem[(32'h1000 >> 2) + i] = img_a[i];
            mem[(32'h1800 >> 2) + i] = img_b[i];
        end
        run_until_trap(cyc_w1);
        for (i = 0; i < 256; i = i + 1) begin
            check32(mem[(32'h2000 >> 2) + i], gold_blend(img_a[i], img_b[i]), "rv32_w1_blend256");
        end

        // =====================================================================
        // W2: image_blend_256 (Repeat frame - PicoRV32 must recompute)
        // =====================================================================
        run_until_trap(cyc_w2);
        for (i = 0; i < 256; i = i + 1) begin
            check32(mem[(32'h2000 >> 2) + i], gold_blend(img_a[i], img_b[i]), "rv32_w2_blend256_rep");
        end

        // =====================================================================
        // W3: ai_dot_512 (512-element dot product)
        // =====================================================================
        clear_mem();
        $readmemh("c:/Users/shixe/Documents/bassilisc/bench/rv32_ai_dot_512.hex", mem, 0, 63);
        exp_dot = 32'd0;
        for (i = 0; i < 512; i = i + 1) begin
            dot_w[i] = (i % 13) - 6;
            dot_x[i] = (i * 3 + 7) % 19;
            mem[(32'h1000 >> 2) + i] = dot_w[i];
            mem[(32'h2000 >> 2) + i] = dot_x[i];
            exp_dot = exp_dot + (dot_w[i] * dot_x[i]);
        end
        run_until_trap(cyc_w3);
        check32(mem[32'h3000 >> 2], exp_dot, "rv32_w3_ai_dot_512");

        // =====================================================================
        // W4: progc_recurrence_64 (loop-carried recurrence, non-crystallizable)
        // =====================================================================
        clear_mem();
        $readmemh("c:/Users/shixe/Documents/bassilisc/bench/rv32_progc_recurrence_64.hex", mem, 0, 63);
        c_rec[0] = 32'd7;
        mem[32'h1000 >> 2] = c_rec[0];
        for (i = 0; i < 64; i = i + 1) c_rec[i + 1] = c_rec[i] * 32'd3 + 32'd1;
        run_until_trap(cyc_w4);
        for (i = 0; i <= 64; i = i + 1) begin
            check32(mem[(32'h1000 >> 2) + i], c_rec[i], "rv32_w4_progc");
        end

        // =====================================================================
        // W5: func_branch_test (subroutines, branches, extended ALU)
        // =====================================================================
        clear_mem();
        $readmemh("c:/Users/shixe/Documents/bassilisc/bench/rv32_func_branch_test.hex", mem, 0, 63);
        run_until_trap(cyc_w5);
        check32(mem[(32'h2000 >> 2) + 0], 32'h0000_000F, "rv32_w5_and");
        check32(mem[(32'h2000 >> 2) + 1], 32'h0000_0FFF, "rv32_w5_or");
        check32(mem[(32'h2000 >> 2) + 2], 32'd1,         "rv32_w5_slt");
        check32(mem[(32'h2000 >> 2) + 3], 32'd8,         "rv32_w5_sll");
        check32(mem[(32'h2000 >> 2) + 4], 32'hFFFF_FFFE, "rv32_w5_sra");
        check32(mem[(32'h2000 >> 2) + 5], 32'd16,        "rv32_w5_call_ret_br_jmp");

        $display("PicoRV32 (RV32IM Fast-MUL, 0-wait-state LA SRAM) Cycles:");
        $display("  W1_Blend256_Cold=%0d | W2_Blend256_Repeat=%0d | W3_AIDot512=%0d | W4_ProgC64=%0d | W5_FuncBranch=%0d",
                 cyc_w1, cyc_w2, cyc_w3, cyc_w4, cyc_w5);
        $display("[PASS] tb_picorv32_vs_samber: %0d checks passed, 0 failed", pass_cnt);
        $finish;
    end

endmodule
