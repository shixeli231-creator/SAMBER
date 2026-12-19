`timescale 1ns/1ps

// SAMBER v0.4: CPU-Wide 4x4 Memory Network (Contract s2, s6)
//
// Connects 4 cores' remote memory ports (12-bit global word address) to the
// Port B interface of the 4 separate per-core samber_dmem SRAM banks:
//   - addr[11:10] selects bank (00=Core0, 01=Core1, 10=Core2, 11=Core3)
//   - addr[9:0]   selects word 0..1023 inside that bank
// Includes round-robin per-bank arbitration, external boot/inspect muxing,
// and an active mid-split range lock that rejects unauthorized writes.

module samber_mem_net #(
    parameter integer BANK_W = 10
) (
    input  wire                   clk,
    input  wire                   rst_n,

    // External boot / inspect port (takes priority on target bank when active)
    input  wire                   boot_en,
    input  wire                   boot_we,
    input  wire [BANK_W+1:0]      boot_addr,
    input  wire [31:0]            boot_wdata,
    output wire [31:0]            boot_rdata,

    // Active mid-split range lock (protects split buffers from rogue writes)
    input  wire                   lock_en,
    input  wire [1:0]             lock_owner,
    input  wire [BANK_W+1:0]      lock_lo,
    input  wire [BANK_W+1:0]      lock_hi,

    // 4 Core remote memory requester ports (flattened for pure Verilog-2001/2005)
    input  wire [3:0]             req_valid,
    output reg  [3:0]             req_ready,
    input  wire [3:0]             req_we,
    input  wire [4*(BANK_W+2)-1:0] req_addr_flat,   // 4 x (BANK_W+2)-bit
    input  wire [127:0]           req_wdata_flat,  // 4 x 32-bit
    output reg  [3:0]             resp_valid,
    output reg  [127:0]           resp_rdata_flat, // 4 x 32-bit
    output reg  [3:0]             resp_err,

    // Port B wires to the 4 separate samber_dmem SRAM banks
    output reg  [3:0]             bank_b_en,
    output reg  [3:0]             bank_b_we,
    output reg  [4*BANK_W-1:0]    bank_b_addr_flat,  // 4 x BANK_W-bit
    output reg  [127:0]           bank_b_wdata_flat, // 4 x 32-bit
    input  wire [127:0]           bank_b_rdata_flat  // 4 x 32-bit
);

    localparam integer GADDR_W = BANK_W + 2;

    // Packed state vectors (avoids Icarus @* sensitivity warnings on unpacked arrays)
    reg [7:0]         rr_ptr_flat;     // 4 x 2-bit
    reg [7:0]         resp_bank_flat;  // 4 x 2-bit
    reg [1:0]         boot_bank_q;

    reg [3:0]         bank_has_win;
    reg [7:0]         bank_winner_flat;
    reg [3:0]         bank_lock_err;

    integer           b, k, c;
    reg [1:0]         cand;
    reg [1:0]         rr_b;
    reg [GADDR_W-1:0] c_addr;
    reg [31:0]        c_wdata;
    reg [1:0]         win_b;
    reg [1:0]         rb_c;

    always @(*) begin
        req_ready         = 4'b0000;
        bank_b_en         = 4'b0000;
        bank_b_we         = 4'b0000;
        bank_b_addr_flat  = {(4*BANK_W){1'b0}};
        bank_b_wdata_flat = 128'd0;
        bank_has_win      = 4'b0000;
        bank_winner_flat  = 8'd0;
        bank_lock_err     = 4'b0000;

        for (b = 0; b < 4; b = b + 1) begin
            rr_b = rr_ptr_flat[b*2 +: 2];
            if (boot_en && (boot_addr[GADDR_W-1:BANK_W] == b[1:0])) begin
                bank_b_en[b]                        = 1'b1;
                bank_b_we[b]                        = boot_we;
                bank_b_addr_flat[b*BANK_W +: BANK_W] = boot_addr[BANK_W-1:0];
                bank_b_wdata_flat[b*32 +: 32]       = boot_wdata;
            end else begin
                for (k = 0; k < 4; k = k + 1) begin
                    cand    = rr_b + k[1:0];
                    c_addr  = req_addr_flat[cand*GADDR_W +: GADDR_W];
                    c_wdata = req_wdata_flat[cand*32 +: 32];
                    if (!bank_has_win[b] && req_valid[cand] && (c_addr[GADDR_W-1:BANK_W] == b[1:0])) begin
                        bank_has_win[b]                     = 1'b1;
                        bank_winner_flat[b*2 +: 2]          = cand;
                        req_ready[cand]                     = 1'b1;
                        bank_lock_err[b]                    = lock_en && req_we[cand] &&
                                                              (cand != lock_owner) &&
                                                              (c_addr >= lock_lo) &&
                                                              (c_addr <= lock_hi);
                        bank_b_en[b]                        = 1'b1;
                        bank_b_we[b]                        = req_we[cand] && !bank_lock_err[b];
                        bank_b_addr_flat[b*BANK_W +: BANK_W] = c_addr[BANK_W-1:0];
                        bank_b_wdata_flat[b*32 +: 32]       = c_wdata;
                    end
                end
            end
        end

        for (c = 0; c < 4; c = c + 1) begin
            rb_c = resp_bank_flat[c*2 +: 2];
            resp_rdata_flat[c*32 +: 32] = bank_b_rdata_flat[rb_c*32 +: 32];
        end
    end

    assign boot_rdata = bank_b_rdata_flat[boot_bank_q*32 +: 32];

    always @(posedge clk) begin
        if (!rst_n) begin
            resp_valid     <= 4'b0000;
            resp_err       <= 4'b0000;
            boot_bank_q    <= 2'd0;
            rr_ptr_flat    <= 8'd0;
            resp_bank_flat <= 8'd0;
        end else begin
            boot_bank_q <= boot_addr[GADDR_W-1:BANK_W];
            resp_valid  <= 4'b0000;
            resp_err    <= 4'b0000;

            for (b = 0; b < 4; b = b + 1) begin
                if (bank_has_win[b]) begin
                    win_b = bank_winner_flat[b*2 +: 2];
                    rr_ptr_flat[b*2 +: 2]       <= win_b + 2'd1;
                    resp_valid[win_b]           <= 1'b1;
                    resp_err[win_b]             <= bank_lock_err[b];
                    resp_bank_flat[win_b*2 +:2] <= b[1:0];
                end
            end
        end
    end

endmodule
