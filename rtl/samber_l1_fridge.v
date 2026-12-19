`timescale 1ns/1ps

// SAMBER v0.4.2 Brick 2: L1 Amber Fridge ("Filing-Cabinet ID-Tagged Cache")
//
// 2-way set-associative filing-cabinet cache:
//   - ENTRIES are split into NUM_DRAWERS = ENTRIES / 2 drawers (sets).
//   - Drawer index is taken directly from the low ID bits: tag[DRAWER_W-1:0].
//   - Stored ID key drops those redundant drawer bits: {ctx, tag[TAG_W-1:DRAWER_W]}.
//   - Inside every drawer, the 2 slots (k0/d0, k1/d1) are ALWAYS kept in strict
//     ascending ("alphabetical") ID order: k0 < k1 whenever both slots are valid.
//   - On lookup, only 2 comparators in the selected drawer run (instead of ENTRIES
//     comparators across the whole cache), slashing LUT4 area dramatically.
//   - ENABLE_SNOOP=0 removes the Info Highway peer-snoop comparators/muxes when
//     a caller ties snoop_en to 0.
//
// Preserves the exact Brick 2 port list and 1-cycle registered read/snoop timing
// with write-first forwarding and per-drawer FIFO eviction via oldest[drawer].

module samber_l1_fridge #(
    parameter integer ENTRIES      = 8,
    parameter integer TAG_W        = 64,
    parameter integer CTX_W        = 16,
    parameter integer DATA_W       = 64,
    parameter integer ENABLE_SNOOP = 1,
    parameter integer SINGLE_RW    = 0
) (
    input  wire                     clk,
    input  wire                     rst_n,

    // Write / Freeze port (from local s/s or Info Highway refill)
    input  wire                     wr_en,
    input  wire [CTX_W-1:0]         wr_ctx,
    input  wire [TAG_W-1:0]         wr_tag,
    input  wire [DATA_W-1:0]        wr_data,

    // Local lookup port (from local C/2) - 1-cycle registered response
    input  wire                     rd_en,
    input  wire [CTX_W-1:0]         rd_ctx,
    input  wire [TAG_W-1:0]         rd_tag,
    output reg                      rd_valid,
    output reg                      rd_hit,
    output reg  [DATA_W-1:0]        rd_data,

    // Info Highway peer-snoop port (from other cores) - 1-cycle registered response
    input  wire                     snoop_en,
    input  wire [CTX_W-1:0]         snoop_ctx,
    input  wire [TAG_W-1:0]         snoop_tag,
    output reg                      snoop_valid,
    output reg                      snoop_hit,
    output reg  [DATA_W-1:0]        snoop_data,

    // Status: number of valid entries currently stored (0..ENTRIES)
    output reg  [$clog2(ENTRIES):0] used_count
);

    localparam integer     NUM_DRAWERS = (ENTRIES >= 2) ? (ENTRIES / 2) : 1;
    localparam integer     DRAWER_W    = (NUM_DRAWERS > 1) ? $clog2(NUM_DRAWERS) : 1;
    localparam integer     REM_TAG_W   = TAG_W - DRAWER_W;
    localparam integer     KEY_W       = CTX_W + REM_TAG_W;
    localparam integer     CNT_W       = $clog2(ENTRIES) + 1;
    localparam [31:0]      ONE_U32     = 32'd1;
    localparam [CNT_W-1:0] CNT_ZERO    = {CNT_W{1'b0}};
    localparam [CNT_W-1:0] CNT_ONE     = ONE_U32[CNT_W-1:0];

    // Per-drawer metadata & alphabetically ordered slots (k0 < k1 when both valid)
    reg [NUM_DRAWERS-1:0] v0;
    reg [NUM_DRAWERS-1:0] v1;
    reg [NUM_DRAWERS-1:0] oldest; // 0 = slot 0 is older (evict first), 1 = slot 1 is older
    reg [KEY_W-1:0]       k0 [0:NUM_DRAWERS-1];
    reg [KEY_W-1:0]       k1 [0:NUM_DRAWERS-1];
    reg [DATA_W-1:0]      d0 [0:NUM_DRAWERS-1];
    reg [DATA_W-1:0]      d1 [0:NUM_DRAWERS-1];

    // Write-port drawer index & ID key (drops redundant drawer index bits)
    wire [DRAWER_W-1:0] wd = wr_tag[DRAWER_W-1:0];
    wire [KEY_W-1:0]    wk = {wr_ctx, wr_tag[TAG_W-1:DRAWER_W]};

    // Local read-port drawer index & ID key (only 2 comparators!)
    wire [DRAWER_W-1:0] rd_d = rd_tag[DRAWER_W-1:0];
    wire [KEY_W-1:0]    rd_k = {rd_ctx, rd_tag[TAG_W-1:DRAWER_W]};

    // When SINGLE_RW=1 (caller guarantees !(wr_en && rd_en)), share one drawer
    // address and one pair of key comparators across read and write paths.
    wire [DRAWER_W-1:0] rw_d     = (SINGLE_RW != 0) ? (wr_en ? wd : rd_d) : wd;
    wire [DRAWER_W-1:0] rd_idx   = (SINGLE_RW != 0) ? rw_d : rd_d;
    wire [KEY_W-1:0]    cmp_eq_k = (SINGLE_RW != 0) ? (wr_en ? wk : rd_k) : wk;

    wire [KEY_W-1:0]    k0_rw    = k0[rw_d];
    wire [KEY_W-1:0]    k1_rw    = k1[rw_d];
    wire [DATA_W-1:0]   d0_rw    = d0[rw_d];
    wire [DATA_W-1:0]   d1_rw    = d1[rw_d];

    wire                wr_hit0  = v0[rw_d] && (k0_rw == cmp_eq_k);
    wire                wr_hit1  = v1[rw_d] && (k1_rw == cmp_eq_k);
    wire [KEY_W-1:0]    surv_k   = oldest[rw_d] ? k0_rw : k1_rw;
    wire [DATA_W-1:0]   surv_d   = oldest[rw_d] ? d0_rw : d1_rw;

    wire                rd_hit0  = (SINGLE_RW != 0) ? wr_hit0 : (v0[rd_idx] && (k0[rd_idx] == rd_k));
    wire                rd_hit1  = (SINGLE_RW != 0) ? wr_hit1 : (v1[rd_idx] && (k1[rd_idx] == rd_k));
    wire                rd_fwd   = (SINGLE_RW != 0) ? 1'b0    : (wr_en && (wr_ctx == rd_ctx) && (wr_tag == rd_tag));
    wire [DATA_W-1:0]   d0_rd    = (SINGLE_RW != 0) ? d0_rw   : d0[rd_idx];
    wire [DATA_W-1:0]   d1_rd    = (SINGLE_RW != 0) ? d1_rw   : d1[rd_idx];

    // Single deduplicated magnitude comparator for alphabetical k0 < k1 ordering
    wire [KEY_W-1:0]    cmp_lt_k   = v1[rw_d] ? surv_k : k0_rw;
    wire                wk_lt_cmp  = (wk < cmp_lt_k);
    wire                wr_slide   = !wr_hit0 && !wr_hit1 && v0[rw_d] && !v1[rw_d] && wk_lt_cmp;
    wire                wr_full_lt = !wr_hit0 && !wr_hit1 && v0[rw_d] &&  v1[rw_d] && wk_lt_cmp;
    wire                wr_full_ge = !wr_hit0 && !wr_hit1 && v0[rw_d] &&  v1[rw_d] && !wk_lt_cmp;

    wire                wr_k0_en   = rst_n && wr_en && !wr_hit0 && !wr_hit1 &&
                                     (!v0[rw_d] || wr_slide || wr_full_lt || wr_full_ge);
    wire                wr_d0_en   = rst_n && wr_en &&
                                     (wr_hit0 || (!wr_hit1 && (!v0[rw_d] || wr_slide || wr_full_lt || wr_full_ge)));
    wire                wr_k1_en   = rst_n && wr_en && !wr_hit0 && !wr_hit1 && v0[rw_d];
    wire                wr_d1_en   = rst_n && wr_en && (wr_hit1 || (!wr_hit0 && v0[rw_d]));

    wire [KEY_W-1:0]    next_k0    = wr_full_ge ? surv_k : wk;
    wire [DATA_W-1:0]   next_d0    = wr_full_ge ? surv_d : wr_data;
    wire [KEY_W-1:0]    next_k1    = wr_slide ? k0_rw : wr_full_lt ? surv_k : wk;
    wire [DATA_W-1:0]   next_d1    = wr_slide ? d0_rw : wr_full_lt ? surv_d : wr_data;

    // Reset-free memory arrays so Yosys maps k0/k1/d0/d1 onto TRELLIS_DPR16X4 RAM
    always @(posedge clk) begin
        if (wr_k0_en) k0[rw_d] <= next_k0;
        if (wr_d0_en) d0[rw_d] <= next_d0;
        if (wr_k1_en) k1[rw_d] <= next_k1;
        if (wr_d1_en) d1[rw_d] <= next_d1;
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            v0         <= {NUM_DRAWERS{1'b0}};
            v1         <= {NUM_DRAWERS{1'b0}};
            oldest     <= {NUM_DRAWERS{1'b0}};
            used_count <= CNT_ZERO;
            rd_valid   <= 1'b0;
            rd_hit     <= 1'b0;
            rd_data    <= {DATA_W{1'b0}};
        end else begin
            // Metadata updates matching k0 < k1 insertion/eviction rules
            if (wr_en && !wr_hit0 && !wr_hit1) begin
                if (!v0[wd]) begin
                    v0[wd]     <= 1'b1;
                    oldest[wd] <= 1'b0;
                    used_count <= used_count + CNT_ONE;
                end else if (!v1[wd]) begin
                    v1[wd]     <= 1'b1;
                    oldest[wd] <= wr_slide ? 1'b1 : 1'b0;
                    used_count <= used_count + CNT_ONE;
                end else begin
                    oldest[wd] <= wr_full_lt ? 1'b1 : 1'b0;
                end
            end

            // Local C/2 lookup (1-cycle registered, write-first forwarding)
            if (rd_en) begin
                rd_valid <= 1'b1;
                if (rd_fwd) begin
                    rd_hit  <= 1'b1;
                    rd_data <= wr_data;
                end else if (rd_hit0) begin
                    rd_hit  <= 1'b1;
                    rd_data <= d0_rd;
                end else if (rd_hit1) begin
                    rd_hit  <= 1'b1;
                    rd_data <= d1_rd;
                end else begin
                    rd_hit  <= 1'b0;
                    rd_data <= {DATA_W{1'b0}};
                end
            end else begin
                rd_valid <= 1'b0;
                rd_hit   <= 1'b0;
                rd_data  <= {DATA_W{1'b0}};
            end
        end
    end

    // Optional Info Highway peer-snoop port (eliminated when ENABLE_SNOOP == 0)
    generate
        if (ENABLE_SNOOP != 0) begin : gen_snoop
            wire [DRAWER_W-1:0] sn_d    = snoop_tag[DRAWER_W-1:0];
            wire [KEY_W-1:0]    sn_k    = {snoop_ctx, snoop_tag[TAG_W-1:DRAWER_W]};
            wire                sn_hit0 = v0[sn_d] && (k0[sn_d] == sn_k);
            wire                sn_hit1 = v1[sn_d] && (k1[sn_d] == sn_k);
            wire                sn_fwd  = wr_en && (wr_ctx == snoop_ctx) && (wr_tag == snoop_tag);

            always @(posedge clk) begin
                if (!rst_n) begin
                    snoop_valid <= 1'b0;
                    snoop_hit   <= 1'b0;
                    snoop_data  <= {DATA_W{1'b0}};
                end else if (snoop_en) begin
                    snoop_valid <= 1'b1;
                    if (sn_fwd) begin
                        snoop_hit  <= 1'b1;
                        snoop_data <= wr_data;
                    end else if (sn_hit0) begin
                        snoop_hit  <= 1'b1;
                        snoop_data <= d0[sn_d];
                    end else if (sn_hit1) begin
                        snoop_hit  <= 1'b1;
                        snoop_data <= d1[sn_d];
                    end else begin
                        snoop_hit  <= 1'b0;
                        snoop_data <= {DATA_W{1'b0}};
                    end
                end else begin
                    snoop_valid <= 1'b0;
                    snoop_hit   <= 1'b0;
                    snoop_data  <= {DATA_W{1'b0}};
                end
            end
        end else begin : gen_no_snoop
            always @(posedge clk) begin
                snoop_valid <= 1'b0;
                snoop_hit   <= 1'b0;
                snoop_data  <= {DATA_W{1'b0}};
            end
        end
    endgenerate

endmodule
