`timescale 1ns/1ps

// SAMBER v1.0: BRAM-Backed Filing-Cabinet ID-Tagged Cache
//
// Preserves the exact Filing-Cabinet architecture from samber_l1_fridge:
//   - NUM_DRAWERS = ENTRIES / 2 drawers (2-way set-associative)
//   - Drawer index is taken from low ID bits: tag[DRAWER_W-1:0]
//   - Stored ID key drops redundant drawer bits: {ctx, tag[TAG_W-1:DRAWER_W]}
//   - Inside every drawer, slot 0 and slot 1 stay in strict ascending
//     ("alphabetical") order: k0 < k1 whenever both slots are valid
//   - FIFO eviction via oldest[drawer]
//
// Silicon optimization vs samber_l1_fridge:
//   - Stores k0, k1, d0, d1 in a single 1R1W synchronous Block RAM (DP16KD / PDPW16KD)
//     instead of distributed TRELLIS_DPR16X4 + wide async muxes
//   - Shares ONE KEY_W-bit equality comparator and ONE KEY_W-bit '<' comparator
//     across the entire fridge FSM (PicoRV32-style area efficiency!)
//   - Caller issues rd_en or wr_en when !wr_busy; rd_valid pulses when read completes.

module samber_fridge_bram #(
    parameter integer ENTRIES = 8,
    parameter integer TAG_W   = 64,
    parameter integer CTX_W   = 4,
    parameter integer DATA_W  = 64
) (
    input  wire                     clk,
    input  wire                     rst_n,

    // Write / Freeze port (accepted when !wr_busy)
    input  wire                     wr_en,
    input  wire [CTX_W-1:0]         wr_ctx,
    input  wire [TAG_W-1:0]         wr_tag,
    input  wire [DATA_W-1:0]        wr_data,
    output wire                     wr_busy,

    // Lookup port (accepted when !wr_busy; pulses rd_valid when finished)
    input  wire                     rd_en,
    input  wire [CTX_W-1:0]         rd_ctx,
    input  wire [TAG_W-1:0]         rd_tag,
    output reg                      rd_valid,
    output reg                      rd_hit,
    output reg  [DATA_W-1:0]        rd_data,

    // Status: number of valid entries currently stored (0..ENTRIES)
    output reg  [$clog2(ENTRIES):0] used_count
);

    localparam integer     NUM_DRAWERS = (ENTRIES >= 2) ? (ENTRIES / 2) : 1;
    localparam integer     DRAWER_W    = (NUM_DRAWERS > 1) ? $clog2(NUM_DRAWERS) : 1;
    localparam integer     REM_TAG_W   = TAG_W - DRAWER_W;
    localparam integer     KEY_W       = CTX_W + REM_TAG_W;
    localparam integer     MEM_W       = (KEY_W > DATA_W) ? KEY_W : DATA_W;
    localparam integer     BRAM_DEPTH  = 256; // Forces native ECP5 PDPW16KD/DP16KD inference
    localparam integer     CNT_W       = $clog2(ENTRIES) + 1;
    localparam [31:0]      ONE_U32     = 32'd1;
    localparam [CNT_W-1:0] CNT_ZERO    = {CNT_W{1'b0}};
    localparam [CNT_W-1:0] CNT_ONE     = ONE_U32[CNT_W-1:0];

    // Per-drawer metadata bits (tiny FFs)
    reg [NUM_DRAWERS-1:0] v0;
    reg [NUM_DRAWERS-1:0] v1;
    reg [NUM_DRAWERS-1:0] oldest; // 0 = slot 0 older (evict first), 1 = slot 1 older

    // Single 1R1W synchronous Block RAM storing {k0, k1, d0, d1} per drawer:
    //   addr = {drawer, 2'b00} -> k0
    //   addr = {drawer, 2'b01} -> k1
    //   addr = {drawer, 2'b10} -> d0
    //   addr = {drawer, 2'b11} -> d1
    (* ram_style = "block" *) reg [MEM_W-1:0] mem [0:BRAM_DEPTH-1];

`ifndef SYNTHESIS
    integer init_i;
    initial begin
        for (init_i = 0; init_i < BRAM_DEPTH; init_i = init_i + 1) begin
            mem[init_i] = {MEM_W{1'b0}};
        end
    end
`endif

    // FSM states
    localparam [3:0] ST_IDLE        = 4'd0;
    localparam [3:0] ST_RD_K0       = 4'd1;
    localparam [3:0] ST_RD_K1       = 4'd2;
    localparam [3:0] ST_RD_DONE     = 4'd3;
    localparam [3:0] ST_WR_NEW_K0   = 4'd4;
    localparam [3:0] ST_WR_NEW_D0   = 4'd5;
    localparam [3:0] ST_WR_RK0      = 4'd6;
    localparam [3:0] ST_WR_INS1_K1  = 4'd7;
    localparam [3:0] ST_WR_INS1_D1  = 4'd8;
    localparam [3:0] ST_WR_SLIDE_D0 = 4'd9;
    localparam [3:0] ST_WR_RK1      = 4'd10;
    localparam [3:0] ST_WR_RSURV_D  = 4'd11;
    localparam [3:0] ST_WR_K1       = 4'd12;
    localparam [3:0] ST_WR_D1       = 4'd13;
    localparam [3:0] ST_WR_K0       = 4'd14;
    localparam [3:0] ST_WR_D0       = 4'd15;

    reg [3:0]          state;
    reg [DRAWER_W-1:0] lat_d;
    reg [KEY_W-1:0]    lat_k;
    reg [DATA_W-1:0]   lat_data;
    reg [KEY_W-1:0]    k0_q;
    reg [KEY_W-1:0]    k_surv_q;
    reg [DATA_W-1:0]   d_surv_q;
    reg                wr_lt_surv;
    reg                wr_was_slide;
    reg                wr_upd_only;

    assign wr_busy = (state != ST_IDLE);

    // Incoming request decomposition
    wire [DRAWER_W-1:0] wr_d = wr_tag[DRAWER_W-1:0];
    wire [KEY_W-1:0]    wr_k = {wr_ctx, wr_tag[TAG_W-1:DRAWER_W]};
    wire [DRAWER_W-1:0] rd_d = rd_tag[DRAWER_W-1:0];
    wire [KEY_W-1:0]    rd_k = {rd_ctx, rd_tag[TAG_W-1:DRAWER_W]};

    wire [7:0] lat_base = {{(6-DRAWER_W){1'b0}}, lat_d, 2'b00};
    wire [7:0] wr_base  = {{(6-DRAWER_W){1'b0}}, wr_d,  2'b00};
    wire [7:0] rd_base  = {{(6-DRAWER_W){1'b0}}, rd_d,  2'b00};

    // Single synchronous read/write port driving BRAM
    reg             mem_we;
    reg [7:0]       mem_waddr;
    reg [MEM_W-1:0] mem_wdata;
    reg [7:0]       mem_raddr;
    reg [MEM_W-1:0] mem_rdata;

    wire [KEY_W-1:0]  rdata_k = mem_rdata[KEY_W-1:0];
    wire [DATA_W-1:0] rdata_d = mem_rdata[DATA_W-1:0];

    // Zero-padded casts for MEM_W
    wire [MEM_W-1:0] pad_lat_k    = {{(MEM_W-KEY_W){1'b0}},  lat_k};
    wire [MEM_W-1:0] pad_lat_d    = {{(MEM_W-DATA_W){1'b0}}, lat_data};
    wire [MEM_W-1:0] pad_k_surv   = {{(MEM_W-KEY_W){1'b0}},  k_surv_q};
    wire [MEM_W-1:0] pad_d_surv   = {{(MEM_W-DATA_W){1'b0}}, d_surv_q};

    // ONE shared equality comparator and ONE shared magnitude comparator
    wire             cmp_eq   = (rdata_k == lat_k);
    wire [KEY_W-1:0] cmp_lt_b = (state == ST_WR_RSURV_D) ? k_surv_q : rdata_k;
    wire             cmp_lt   = (lat_k < cmp_lt_b);

    // Combinational BRAM port control
    always @(*) begin
        mem_we    = 1'b0;
        mem_waddr = lat_base;
        mem_wdata = {MEM_W{1'b0}};
        mem_raddr = lat_base;

        case (state)
            ST_IDLE: begin
                if (wr_en && v0[wr_d]) begin
                    mem_raddr = wr_base; // Read k0
                end else if (rd_en && (v0[rd_d] || v1[rd_d])) begin
                    mem_raddr = rd_base; // Read k0
                end
            end

            ST_RD_K0: begin
                if (v0[lat_d] && cmp_eq) mem_raddr = lat_base | 8'd2; // Read d0
                else                     mem_raddr = lat_base | 8'd1; // Read k1
            end

            ST_RD_K1: begin
                mem_raddr = lat_base | 8'd3; // Read d1
            end

            ST_WR_NEW_K0: begin
                mem_we    = rst_n;
                mem_waddr = lat_base;
                mem_wdata = pad_lat_k;
            end

            ST_WR_NEW_D0: begin
                mem_we    = rst_n;
                mem_waddr = lat_base | 8'd2;
                mem_wdata = pad_lat_d;
            end

            ST_WR_RK0: begin
                if (v1[lat_d]) mem_raddr = lat_base | 8'd1; // Read k1
                else           mem_raddr = lat_base | 8'd2; // Read d0 (if slide)
            end

            ST_WR_INS1_K1: begin
                mem_we    = rst_n;
                mem_waddr = lat_base | 8'd1;
                mem_wdata = pad_lat_k;
            end

            ST_WR_INS1_D1: begin
                mem_we    = rst_n;
                mem_waddr = lat_base | 8'd3;
                mem_wdata = pad_lat_d;
            end

            ST_WR_RK1: begin
                mem_raddr = lat_base | (oldest[lat_d] ? 8'd2 : 8'd3); // Read survivor data
            end

            ST_WR_K1: begin
                mem_we    = rst_n;
                mem_waddr = lat_base | 8'd1;
                mem_wdata = wr_lt_surv ? pad_k_surv : pad_lat_k;
            end

            ST_WR_D1: begin
                mem_we    = rst_n;
                mem_waddr = lat_base | 8'd3;
                mem_wdata = wr_lt_surv ? pad_d_surv : pad_lat_d;
            end

            ST_WR_K0: begin
                mem_we    = rst_n;
                mem_waddr = lat_base;
                mem_wdata = wr_lt_surv ? pad_lat_k : pad_k_surv;
            end

            ST_WR_D0: begin
                mem_we    = rst_n;
                mem_waddr = lat_base | 8'd2;
                mem_wdata = wr_lt_surv ? pad_lat_d : pad_d_surv;
            end

            default: begin
                mem_we = 1'b0;
            end
        endcase
    end

    // Reset-free 1R1W synchronous BRAM array
    always @(posedge clk) begin
        if (mem_we) begin
            mem[mem_waddr] <= mem_wdata;
        end
        mem_rdata <= mem[mem_raddr];
    end

    // Sequential control FSM
    always @(posedge clk) begin
        if (!rst_n) begin
            state        <= ST_IDLE;
            v0           <= {NUM_DRAWERS{1'b0}};
            v1           <= {NUM_DRAWERS{1'b0}};
            oldest       <= {NUM_DRAWERS{1'b0}};
            used_count   <= CNT_ZERO;
            rd_valid     <= 1'b0;
            rd_hit       <= 1'b0;
            rd_data      <= {DATA_W{1'b0}};
            lat_d        <= {DRAWER_W{1'b0}};
            lat_k        <= {KEY_W{1'b0}};
            lat_data     <= {DATA_W{1'b0}};
            k0_q         <= {KEY_W{1'b0}};
            k_surv_q     <= {KEY_W{1'b0}};
            d_surv_q     <= {DATA_W{1'b0}};
            wr_lt_surv   <= 1'b0;
            wr_was_slide <= 1'b0;
            wr_upd_only  <= 1'b0;
        end else begin
            rd_valid <= 1'b0;

            case (state)
                ST_IDLE: begin
                    wr_upd_only  <= 1'b0;
                    wr_was_slide <= 1'b0;
                    if (wr_en) begin
                        lat_d    <= wr_d;
                        lat_k    <= wr_k;
                        lat_data <= wr_data;
                        if (!v0[wr_d]) state <= ST_WR_NEW_K0;
                        else           state <= ST_WR_RK0;
                    end else if (rd_en) begin
                        lat_d <= rd_d;
                        lat_k <= rd_k;
                        if (!v0[rd_d] && !v1[rd_d]) begin
                            rd_valid <= 1'b1;
                            rd_hit   <= 1'b0;
                            rd_data  <= {DATA_W{1'b0}};
                        end else begin
                            state <= ST_RD_K0;
                        end
                    end
                end

                ST_RD_K0: begin
                    if (v0[lat_d] && cmp_eq) begin
                        state <= ST_RD_DONE;
                    end else if (v1[lat_d]) begin
                        state <= ST_RD_K1;
                    end else begin
                        rd_valid <= 1'b1;
                        rd_hit   <= 1'b0;
                        rd_data  <= {DATA_W{1'b0}};
                        state    <= ST_IDLE;
                    end
                end

                ST_RD_K1: begin
                    if (cmp_eq) begin
                        state <= ST_RD_DONE;
                    end else begin
                        rd_valid <= 1'b1;
                        rd_hit   <= 1'b0;
                        rd_data  <= {DATA_W{1'b0}};
                        state    <= ST_IDLE;
                    end
                end

                ST_RD_DONE: begin
                    rd_valid <= 1'b1;
                    rd_hit   <= 1'b1;
                    rd_data  <= rdata_d;
                    state    <= ST_IDLE;
                end

                ST_WR_NEW_K0: begin
                    state <= ST_WR_NEW_D0;
                end

                ST_WR_NEW_D0: begin
                    if (!wr_upd_only) begin
                        v0[lat_d]     <= 1'b1;
                        oldest[lat_d] <= 1'b0;
                        used_count    <= used_count + CNT_ONE;
                    end
                    state <= ST_IDLE;
                end

                ST_WR_RK0: begin
                    k0_q <= rdata_k;
                    if (cmp_eq) begin
                        wr_upd_only <= 1'b1;
                        state       <= ST_WR_NEW_D0; // Overwrite d0 only
                    end else if (!v1[lat_d]) begin
                        if (cmp_lt) begin
                            // New key < k0 -> slide old slot 0 into slot 1
                            k_surv_q     <= rdata_k;
                            wr_lt_surv   <= 1'b1;
                            wr_was_slide <= 1'b1;
                            state        <= ST_WR_SLIDE_D0;
                        end else begin
                            // New key > k0 -> place directly in slot 1
                            state <= ST_WR_INS1_K1;
                        end
                    end else begin
                        state <= ST_WR_RK1;
                    end
                end

                ST_WR_INS1_K1: begin
                    state <= ST_WR_INS1_D1;
                end

                ST_WR_INS1_D1: begin
                    if (!wr_upd_only) begin
                        v1[lat_d]     <= 1'b1;
                        oldest[lat_d] <= 1'b0;
                        used_count    <= used_count + CNT_ONE;
                    end
                    state <= ST_IDLE;
                end

                ST_WR_SLIDE_D0: begin
                    d_surv_q <= rdata_d;
                    state    <= ST_WR_K1;
                end

                ST_WR_RK1: begin
                    if (cmp_eq) begin
                        wr_upd_only <= 1'b1;
                        state       <= ST_WR_INS1_D1; // Overwrite d1 only
                    end else begin
                        k_surv_q     <= oldest[lat_d] ? k0_q : rdata_k;
                        wr_was_slide <= 1'b0;
                        state        <= ST_WR_RSURV_D;
                    end
                end

                ST_WR_RSURV_D: begin
                    d_surv_q   <= rdata_d;
                    wr_lt_surv <= cmp_lt;
                    state      <= ST_WR_K1;
                end

                ST_WR_K1: state <= ST_WR_D1;
                ST_WR_D1: state <= ST_WR_K0;
                ST_WR_K0: state <= ST_WR_D0;

                ST_WR_D0: begin
                    if (wr_was_slide) begin
                        v1[lat_d]     <= 1'b1;
                        oldest[lat_d] <= 1'b1;
                        used_count    <= used_count + CNT_ONE;
                    end else begin
                        oldest[lat_d] <= wr_lt_surv ? 1'b1 : 1'b0;
                    end
                    state <= ST_IDLE;
                end

                default: state <= ST_IDLE;
            endcase
        end
    end

endmodule
