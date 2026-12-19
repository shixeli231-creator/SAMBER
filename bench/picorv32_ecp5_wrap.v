`timescale 1ns/1ps

// Unbiased ECP5-85F synthesis wrapper for official proven PicoRV32 (RV32IM).
// Fastest fair integer+MUL config matching SAMBER's RV32-class feature set:
//   - ENABLE_FAST_MUL=1 (DSP-backed hardware multiplier)
//   - BARREL_SHIFTER=1  (single-cycle shifts)
//   - ENABLE_REGS_16_31=1, ENABLE_REGS_DUALPORT=1
//   - 4 KB (1024 x 32) synchronous Block RAM per core with look-ahead 1-cycle access
//   - Also includes a 4-core wrapper (picorv32_4core_wrap) = 4 cores + 16 KB SRAM

module picorv32_bram_4k (
    input  wire        clk,
    input  wire        en,
    input  wire [3:0]  wstrb,
    input  wire [9:0]  addr,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata
);
    reg [7:0] mem0 [0:1023];
    reg [7:0] mem1 [0:1023];
    reg [7:0] mem2 [0:1023];
    reg [7:0] mem3 [0:1023];

    always @(posedge clk) begin
        if (en) begin
            if (wstrb[0]) mem0[addr] <= wdata[7:0];
            if (wstrb[1]) mem1[addr] <= wdata[15:8];
            if (wstrb[2]) mem2[addr] <= wdata[23:16];
            if (wstrb[3]) mem3[addr] <= wdata[31:24];
            rdata <= {mem3[addr], mem2[addr], mem1[addr], mem0[addr]};
        end
    end
endmodule

module picorv32_ecp5_wrap (
    input  wire        clk,
    input  wire        resetn,
    output wire        trap,
    // External boot write port to prevent synthesis pruning and allow loading programs
    input  wire        boot_we,
    input  wire [9:0]  boot_addr,
    input  wire [31:0] boot_wdata,
    output wire [31:0] obs_rdata
);
    wire        mem_valid;
    wire        mem_instr;
    reg         mem_ready;
    wire [31:0] mem_addr;
    wire [31:0] mem_wdata;
    wire [3:0]  mem_wstrb;
    wire [31:0] mem_rdata;

    wire        mem_la_read;
    wire        mem_la_write;
    wire [31:0] mem_la_addr;
    wire [31:0] mem_la_wdata;
    wire [3:0]  mem_la_wstrb;

    wire        pcpi_valid_un;
    wire [31:0] pcpi_insn_un;
    wire [31:0] pcpi_rs1_un;
    wire [31:0] pcpi_rs2_un;
    wire [31:0] eoi_un;
    wire        trace_valid_un;
    wire [35:0] trace_data_un;

    wire        ram_en    = boot_we || mem_valid;
    wire [3:0]  ram_wstrb = boot_we ? 4'b1111 : (mem_ready ? 4'b0000 : mem_wstrb);
    wire [9:0]  ram_addr  = boot_we ? boot_addr : mem_addr[11:2];
    wire [31:0] ram_wdata = boot_we ? boot_wdata : mem_wdata;

    picorv32_bram_4k u_ram (
        .clk  (clk),
        .en   (ram_en),
        .wstrb(ram_wstrb),
        .addr (ram_addr),
        .wdata(ram_wdata),
        .rdata(mem_rdata)
    );

    always @(posedge clk) begin
        if (!resetn) begin
            mem_ready <= 1'b0;
        end else begin
            mem_ready <= mem_valid && !mem_ready && !boot_we;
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
        .REGS_INIT_ZERO      (0)
    ) u_cpu (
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

    assign obs_rdata = mem_rdata;
endmodule

module picorv32_4core_wrap (
    input  wire         clk,
    input  wire         resetn,
    output wire [3:0]   trap,
    input  wire [3:0]   boot_we,
    input  wire [9:0]   boot_addr,
    input  wire [31:0]  boot_wdata,
    output wire [127:0] obs_rdata
);
    genvar g;
    generate
        for (g = 0; g < 4; g = g + 1) begin : gen_c
            picorv32_ecp5_wrap u_core (
                .clk       (clk),
                .resetn    (resetn),
                .trap      (trap[g]),
                .boot_we   (boot_we[g]),
                .boot_addr (boot_addr),
                .boot_wdata(boot_wdata),
                .obs_rdata (obs_rdata[g*32 +: 32])
            );
        end
    endgenerate
endmodule
