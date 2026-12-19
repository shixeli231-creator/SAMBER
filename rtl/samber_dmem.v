`timescale 1ns/1ps

// SAMBER v0.3: Per-Core Dual-Port Data SRAM (SAMBER_v0.3_Hardware_Contract s2)
//
// Each chef owns a private local SRAM (default 1024 x 32-bit = 4 KB):
//   - Port A: Private local C/1 port (1-cycle synchronous read / 1-cycle write)
//   - Port B: Connected to the CPU-wide 4x4 memory network / external boot port

module samber_dmem #(
    parameter integer DEPTH  = 1024,
    parameter integer ADDR_W = 10,
    parameter integer DATA_W = 32
) (
    input  wire              clk,

    // Port A (Private local C/1)
    input  wire              a_en,
    input  wire              a_we,
    input  wire [ADDR_W-1:0] a_addr,
    input  wire [DATA_W-1:0] a_wdata,
    output wire [DATA_W-1:0] a_rdata,

    // Port B (CPU-wide memory network / second read channel / boot port)
    input  wire              b_en,
    input  wire              b_we,
    input  wire [ADDR_W-1:0] b_addr,
    input  wire [DATA_W-1:0] b_wdata,
    output wire [DATA_W-1:0] b_rdata
);

`ifdef YOSYS
    // Explicit Lattice ECP5 true dual-port Block RAM (2x DP16KD in 1024x18 mode)
    // because Yosys 0.72 memory_libmap does not infer 2R2W DP16KD behaviorally.
    generate
        if (ADDR_W == 10 && DATA_W == 32) begin : gen_ecp5_dp16kd
            DP16KD #(
                .DATA_WIDTH_A(18),
                .DATA_WIDTH_B(18),
                .REGMODE_A("NOREG"),
                .REGMODE_B("NOREG"),
                .RESETMODE("SYNC"),
                .ASYNC_RESET_RELEASE("SYNC"),
                .CSDECODE_A("0b000"),
                .CSDECODE_B("0b000"),
                .CLKAMUX("CLKA"),
                .CLKBMUX("CLKB"),
                .WRITEMODE_A("NORMAL"),
                .WRITEMODE_B("NORMAL"),
                .GSR("AUTO")
            ) u_dp16kd_lo (
                .CLKA(clk), .CEA(a_en), .WEA(a_we), .OCEA(1'b1), .RSTA(1'b0),
                .CSA0(1'b0), .CSA1(1'b0), .CSA2(1'b0),
                .ADA0(1'b1), .ADA1(1'b1), .ADA2(1'b0), .ADA3(1'b0),
                .ADA4(a_addr[0]), .ADA5(a_addr[1]), .ADA6(a_addr[2]), .ADA7(a_addr[3]), .ADA8(a_addr[4]),
                .ADA9(a_addr[5]), .ADA10(a_addr[6]), .ADA11(a_addr[7]), .ADA12(a_addr[8]), .ADA13(a_addr[9]),
                .DIA0(a_wdata[0]),  .DIA1(a_wdata[1]),  .DIA2(a_wdata[2]),  .DIA3(a_wdata[3]),
                .DIA4(a_wdata[4]),  .DIA5(a_wdata[5]),  .DIA6(a_wdata[6]),  .DIA7(a_wdata[7]),
                .DIA8(a_wdata[8]),  .DIA9(a_wdata[9]),  .DIA10(a_wdata[10]), .DIA11(a_wdata[11]),
                .DIA12(a_wdata[12]), .DIA13(a_wdata[13]), .DIA14(a_wdata[14]), .DIA15(a_wdata[15]),
                .DIA16(1'b0), .DIA17(1'b0),
                .DOA0(a_rdata[0]),  .DOA1(a_rdata[1]),  .DOA2(a_rdata[2]),  .DOA3(a_rdata[3]),
                .DOA4(a_rdata[4]),  .DOA5(a_rdata[5]),  .DOA6(a_rdata[6]),  .DOA7(a_rdata[7]),
                .DOA8(a_rdata[8]),  .DOA9(a_rdata[9]),  .DOA10(a_rdata[10]), .DOA11(a_rdata[11]),
                .DOA12(a_rdata[12]), .DOA13(a_rdata[13]), .DOA14(a_rdata[14]), .DOA15(a_rdata[15]),
                .DOA16(), .DOA17(),
                .CLKB(clk), .CEB(b_en), .WEB(b_we), .OCEB(1'b1), .RSTB(1'b0),
                .CSB0(1'b0), .CSB1(1'b0), .CSB2(1'b0),
                .ADB0(1'b1), .ADB1(1'b1), .ADB2(1'b0), .ADB3(1'b0),
                .ADB4(b_addr[0]), .ADB5(b_addr[1]), .ADB6(b_addr[2]), .ADB7(b_addr[3]), .ADB8(b_addr[4]),
                .ADB9(b_addr[5]), .ADB10(b_addr[6]), .ADB11(b_addr[7]), .ADB12(b_addr[8]), .ADB13(b_addr[9]),
                .DIB0(b_wdata[0]),  .DIB1(b_wdata[1]),  .DIB2(b_wdata[2]),  .DIB3(b_wdata[3]),
                .DIB4(b_wdata[4]),  .DIB5(b_wdata[5]),  .DIB6(b_wdata[6]),  .DIB7(b_wdata[7]),
                .DIB8(b_wdata[8]),  .DIB9(b_wdata[9]),  .DIB10(b_wdata[10]), .DIB11(b_wdata[11]),
                .DIB12(b_wdata[12]), .DIB13(b_wdata[13]), .DIB14(b_wdata[14]), .DIB15(b_wdata[15]),
                .DIB16(1'b0), .DIB17(1'b0),
                .DOB0(b_rdata[0]),  .DOB1(b_rdata[1]),  .DOB2(b_rdata[2]),  .DOB3(b_rdata[3]),
                .DOB4(b_rdata[4]),  .DOB5(b_rdata[5]),  .DOB6(b_rdata[6]),  .DOB7(b_rdata[7]),
                .DOB8(b_rdata[8]),  .DOB9(b_rdata[9]),  .DOB10(b_rdata[10]), .DOB11(b_rdata[11]),
                .DOB12(b_rdata[12]), .DOB13(b_rdata[13]), .DOB14(b_rdata[14]), .DOB15(b_rdata[15]),
                .DOB16(), .DOB17()
            );

            DP16KD #(
                .DATA_WIDTH_A(18),
                .DATA_WIDTH_B(18),
                .REGMODE_A("NOREG"),
                .REGMODE_B("NOREG"),
                .RESETMODE("SYNC"),
                .ASYNC_RESET_RELEASE("SYNC"),
                .CSDECODE_A("0b000"),
                .CSDECODE_B("0b000"),
                .CLKAMUX("CLKA"),
                .CLKBMUX("CLKB"),
                .WRITEMODE_A("NORMAL"),
                .WRITEMODE_B("NORMAL"),
                .GSR("AUTO")
            ) u_dp16kd_hi (
                .CLKA(clk), .CEA(a_en), .WEA(a_we), .OCEA(1'b1), .RSTA(1'b0),
                .CSA0(1'b0), .CSA1(1'b0), .CSA2(1'b0),
                .ADA0(1'b1), .ADA1(1'b1), .ADA2(1'b0), .ADA3(1'b0),
                .ADA4(a_addr[0]), .ADA5(a_addr[1]), .ADA6(a_addr[2]), .ADA7(a_addr[3]), .ADA8(a_addr[4]),
                .ADA9(a_addr[5]), .ADA10(a_addr[6]), .ADA11(a_addr[7]), .ADA12(a_addr[8]), .ADA13(a_addr[9]),
                .DIA0(a_wdata[16]), .DIA1(a_wdata[17]), .DIA2(a_wdata[18]), .DIA3(a_wdata[19]),
                .DIA4(a_wdata[20]), .DIA5(a_wdata[21]), .DIA6(a_wdata[22]), .DIA7(a_wdata[23]),
                .DIA8(a_wdata[24]), .DIA9(a_wdata[25]), .DIA10(a_wdata[26]), .DIA11(a_wdata[27]),
                .DIA12(a_wdata[28]), .DIA13(a_wdata[29]), .DIA14(a_wdata[30]), .DIA15(a_wdata[31]),
                .DIA16(1'b0), .DIA17(1'b0),
                .DOA0(a_rdata[16]), .DOA1(a_rdata[17]), .DOA2(a_rdata[18]), .DOA3(a_rdata[19]),
                .DOA4(a_rdata[20]), .DOA5(a_rdata[21]), .DOA6(a_rdata[22]), .DOA7(a_rdata[23]),
                .DOA8(a_rdata[24]), .DOA9(a_rdata[25]), .DOA10(a_rdata[26]), .DOA11(a_rdata[27]),
                .DOA12(a_rdata[28]), .DOA13(a_rdata[29]), .DOA14(a_rdata[30]), .DOA15(a_rdata[31]),
                .DOA16(), .DOA17(),
                .CLKB(clk), .CEB(b_en), .WEB(b_we), .OCEB(1'b1), .RSTB(1'b0),
                .CSB0(1'b0), .CSB1(1'b0), .CSB2(1'b0),
                .ADB0(1'b1), .ADB1(1'b1), .ADB2(1'b0), .ADB3(1'b0),
                .ADB4(b_addr[0]), .ADB5(b_addr[1]), .ADB6(b_addr[2]), .ADB7(b_addr[3]), .ADB8(b_addr[4]),
                .ADB9(b_addr[5]), .ADB10(b_addr[6]), .ADB11(b_addr[7]), .ADB12(b_addr[8]), .ADB13(b_addr[9]),
                .DIB0(b_wdata[16]), .DIB1(b_wdata[17]), .DIB2(b_wdata[18]), .DIB3(b_wdata[19]),
                .DIB4(b_wdata[20]), .DIB5(b_wdata[21]), .DIB6(b_wdata[22]), .DIB7(b_wdata[23]),
                .DIB8(b_wdata[24]), .DIB9(b_wdata[25]), .DIB10(b_wdata[26]), .DIB11(b_wdata[27]),
                .DIB12(b_wdata[28]), .DIB13(b_wdata[29]), .DIB14(b_wdata[30]), .DIB15(b_wdata[31]),
                .DIB16(1'b0), .DIB17(1'b0),
                .DOB0(b_rdata[16]), .DOB1(b_rdata[17]), .DOB2(b_rdata[18]), .DOB3(b_rdata[19]),
                .DOB4(b_rdata[20]), .DOB5(b_rdata[21]), .DOB6(b_rdata[22]), .DOB7(b_rdata[23]),
                .DOB8(b_rdata[24]), .DOB9(b_rdata[25]), .DOB10(b_rdata[26]), .DOB11(b_rdata[27]),
                .DOB12(b_rdata[28]), .DOB13(b_rdata[29]), .DOB14(b_rdata[30]), .DOB15(b_rdata[31]),
                .DOB16(), .DOB17()
            );
        end
    endgenerate
`else
    reg [DATA_W-1:0] mem [0:DEPTH-1];
    reg [DATA_W-1:0] a_rdata_q;
    reg [DATA_W-1:0] b_rdata_q;
    assign a_rdata = a_rdata_q;
    assign b_rdata = b_rdata_q;

    integer i;

    initial begin
        a_rdata_q = {DATA_W{1'b0}};
        b_rdata_q = {DATA_W{1'b0}};
        for (i = 0; i < DEPTH; i = i + 1) begin
            mem[i] = {DATA_W{1'b0}};
        end
    end

    // Separate synchronous port blocks in WRITEMODE="NORMAL" (no-change) style.
    always @(posedge clk) begin
        if (a_en) begin
            if (a_we) begin
                mem[a_addr] <= a_wdata;
            end else begin
                a_rdata_q <= mem[a_addr];
            end
        end
    end

    always @(posedge clk) begin
        if (b_en) begin
            if (b_we) begin
                mem[b_addr] <= b_wdata;
            end else begin
                b_rdata_q <= mem[b_addr];
            end
        end
    end
`endif

endmodule
