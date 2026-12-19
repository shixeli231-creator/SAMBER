`timescale 1ns/1ps

// SAMBER v0.4: Private Per-Core Instruction Memory (Contract s1, s3)
//
// 256 x 32-bit private IMEM per chef so instruction fetches never collide
// with data LOAD/STORE accesses on the 4 local DMEM banks.

module samber_imem #(
    parameter integer DEPTH  = 256,
    parameter integer ADDR_W = 8,
    parameter integer DATA_W = 32
) (
    input  wire              clk,

    // External boot write port
    input  wire              wr_en,
    input  wire [ADDR_W-1:0] wr_addr,
    input  wire [DATA_W-1:0] wr_wdata,

    // Core fetch read port (combinational read for 1-cycle scalar fetch)
    input  wire [ADDR_W-1:0] rd_addr,
    output wire [DATA_W-1:0] rd_data
);

    reg [DATA_W-1:0] mem [0:DEPTH-1];
    integer i;

    initial begin
        for (i = 0; i < DEPTH; i = i + 1) begin
            mem[i] = {DATA_W{1'b0}};
        end
    end

    always @(posedge clk) begin
        if (wr_en) begin
            mem[wr_addr] <= wr_wdata;
        end
    end

    assign rd_data = mem[rd_addr];

endmodule
