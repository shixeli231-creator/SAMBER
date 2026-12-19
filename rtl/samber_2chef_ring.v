`timescale 1ns/1ps

// SAMBER v0.3 Brick 5: 2-Chef Talking Ring Cluster (All 4 Bricks + Dual-Port SRAMs)
//
// Wires together every verified SAMBER brick without reimplementing any of them:
//   - Brick 1 (samber_doorway):     Core 0.s/s -> Core 1.R and Core 1.s/s -> Core 0.R
//   - Brick 2 (samber_l1_fridge):   Per-core L1 Recipe Fridge & L1 Dish Fridge (with Info Highway snoop)
//   - Brick 3 (samber_c2_throttle): Per-core 2-bit Cold-Streak Throttle & Gear 1/2/3 picker
//   - Brick 4 (samber_c1_kitchen):  Per-core 6-slot, 3-stage double-buffered Bay A/B Pre-Done Kitchen
//   - Dual-Port SRAM (samber_dmem): Separate 1024x32-bit SRAM per chef + network/boot Port B

module samber_worker_core #(
    parameter integer CORE_ID = 0
) (
    input  wire        clk,
    input  wire        rst_n,

    // Start slice execution
    input  wire        start_en,
    input  wire [15:0] in_ctx,
    input  wire [63:0] in_pat_id,
    input  wire [7:0]  in_op_count,
    input  wire [7:0]  in_slice_len,
    input  wire [9:0]  in_a_base,
    input  wire [9:0]  in_b_base,
    input  wire [9:0]  in_out_base,
    input  wire [31:0] in_sc0,
    input  wire [31:0] in_sc1,
    input  wire [31:0] in_sc2,

    // External Recipe Fridge seed (used on Core 0 to seed recipes; Core 1 starts cold)
    input  wire        ext_rec_wr_en,
    input  wire [15:0] ext_rec_wr_ctx,
    input  wire [63:0] ext_rec_wr_tag,
    input  wire [63:0] ext_rec_wr_data,

    // External Boot / Inspect Port (shared onto SRAM Port B when worker is idle)
    input  wire        boot_en,
    input  wire        boot_we,
    input  wire [9:0]  boot_addr,
    input  wire [31:0] boot_wdata,
    output wire [31:0] boot_rdata,

    // Info Highway peer snoop connections (into neighbor's L1 Fridges)
    output wire        peer_rec_snoop_en,
    output wire [15:0] peer_rec_snoop_ctx,
    output wire [63:0] peer_rec_snoop_tag,
    input  wire        peer_rec_snoop_hit,
    input  wire [63:0] peer_rec_snoop_data,

    output wire        peer_dish_snoop_en,
    output wire [15:0] peer_dish_snoop_ctx,
    output wire [63:0] peer_dish_snoop_tag,
    input  wire        peer_dish_snoop_hit,
    input  wire [63:0] peer_dish_snoop_data,

    // Expose our own L1 Fridges' snoop ports to the peer
    input  wire        in_rec_snoop_en,
    input  wire [15:0] in_rec_snoop_ctx,
    input  wire [63:0] in_rec_snoop_tag,
    output wire        out_rec_snoop_hit,
    output wire [63:0] out_rec_snoop_data,

    input  wire        in_dish_snoop_en,
    input  wire [15:0] in_dish_snoop_ctx,
    input  wire [63:0] in_dish_snoop_tag,
    output wire        out_dish_snoop_hit,
    output wire [63:0] out_dish_snoop_data,

    // Completion & Telemetry
    output wire        worker_busy,
    output reg         slice_done_pulse,
    output reg  [31:0] partial_sum,
    output reg  [7:0]  kitchen_runs,
    output reg  [7:0]  reheat_hits,
    output reg  [7:0]  hwy_recipe_hits,
    output wire [1:0]  dish_conf,
    output wire [3:0]  recipe_used_count
);

    localparam [3:0] ST_IDLE          = 4'd0;
    localparam [3:0] ST_SEAL_RD       = 4'd1;
    localparam [3:0] ST_SEAL_ACC      = 4'd2;
    localparam [3:0] ST_DISH_PROBE    = 4'd3;
    localparam [3:0] ST_DISH_WAIT     = 4'd4;
    localparam [3:0] ST_REC_CHECK     = 4'd5;
    localparam [3:0] ST_REC_WAIT      = 4'd6;
    localparam [3:0] ST_REC_SNOOP     = 4'd7;
    localparam [3:0] ST_STREAM_RD     = 4'd8;
    localparam [3:0] ST_STREAM_LAUNCH = 4'd9;
    localparam [3:0] ST_DRAIN         = 4'd10;

    reg [3:0]  state;

    // Latched job/slice descriptor
    reg [15:0] r_ctx;
    reg [63:0] r_pat_id;
    reg [7:0]  r_op_count;
    reg [7:0]  r_slice_len;
    reg [9:0]  r_a_base;
    reg [9:0]  r_b_base;
    reg [9:0]  r_out_base;
    reg [31:0] r_sc0;
    reg [31:0] r_sc1;
    reg [31:0] r_sc2;

    reg [7:0]  idx;
    reg [7:0]  wb_idx;
    reg [63:0] seal;
    reg        probed_flag;
    reg        probed_all_flag;
    reg        freeze_dish_latch;
    reg [63:0] bay_a_pat_id;

    // 1-entry writeback skid buffer for conflict-free Port A SRAM writeback
    reg        wb_pending;
    reg [31:0] wb_data;

    // SRAM signals
    wire        dmem_a_en;
    wire        dmem_a_we;
    wire [9:0]  dmem_a_addr;
    wire [31:0] dmem_a_wdata;
    wire [31:0] dmem_a_rdata;

    wire        dmem_b_en;
    wire        dmem_b_we;
    wire [9:0]  dmem_b_addr;
    wire [31:0] dmem_b_wdata;
    wire [31:0] dmem_b_rdata;

    // Recipe Fridge signals
    wire        rec_wr_en;
    wire [15:0] rec_wr_ctx;
    wire [63:0] rec_wr_tag;
    wire [63:0] rec_wr_data;
    wire        rec_rd_en;
    wire        rec_rd_valid;
    wire        rec_rd_hit;
    wire [63:0] rec_rd_data;
    wire        rec_snoop_valid_unused;

    // Dish Fridge signals
    wire        dish_wr_en;
    wire [63:0] dish_wr_data;
    wire        dish_rd_en;
    wire        dish_rd_valid;
    wire        dish_rd_hit;
    wire [63:0] dish_rd_data;
    wire        dish_snoop_valid_unused;
    wire [3:0]  dish_used_unused;

    // C/2 Throttle signals
    wire        thr_req_valid;
    wire [1:0]  thr_probe_mode;
    wire        thr_dish_bypassed_unused;
    wire        thr_is_cold_sample_unused;
    wire        thr_fb_valid;
    wire        thr_fb_hit;
    wire        thr_res_valid;
    wire        thr_res_dish_hit;
    wire [1:0]  thr_gear_sel;
    wire        thr_freeze_rec_unused;
    wire        thr_freeze_dish_en;
    wire        thr_overflow_unused;
    wire [2:0]  thr_cold_cnt_unused;

    // C/1 Kitchen signals
    wire        kit_bay_b_load_en;
    wire [63:0] kit_bay_b_load_cfg;
    wire        kit_bay_swap_en;
    wire        kit_bay_a_valid;
    wire        kit_bay_b_valid_unused;
    wire        kit_in_valid;
    wire        kit_out_valid;
    wire [31:0] kit_out_data;
    wire        kit_busy;

    wire [9:0]  idx_u10;
    wire [9:0]  wb_idx_u10;
    wire        any_dish_hit;
    wire [63:0] any_dish_data;

    assign idx_u10    = {2'd0, idx};
    assign wb_idx_u10 = {2'd0, wb_idx};

    assign worker_busy = (state != ST_IDLE);
    assign boot_rdata  = dmem_b_rdata;

    // Local Dual-Port Data SRAM
    assign dmem_a_en    = (state == ST_SEAL_RD) || (state == ST_STREAM_RD) ||
                          (((state == ST_STREAM_LAUNCH) || (state == ST_DRAIN)) && wb_pending);
    assign dmem_a_we    = ((state == ST_STREAM_LAUNCH) || (state == ST_DRAIN)) && wb_pending;
    assign dmem_a_addr  = dmem_a_we ? (r_out_base + wb_idx_u10) : (r_a_base + idx_u10);
    assign dmem_a_wdata = wb_data;

    assign dmem_b_en    = (state == ST_IDLE) ? boot_en    : ((state == ST_SEAL_RD) || (state == ST_STREAM_RD));
    assign dmem_b_we    = (state == ST_IDLE) ? boot_we    : 1'b0;
    assign dmem_b_addr  = (state == ST_IDLE) ? boot_addr  : (r_b_base + idx_u10);
    assign dmem_b_wdata = (state == ST_IDLE) ? boot_wdata : 32'd0;

    samber_dmem #(
        .DEPTH (1024),
        .ADDR_W(10),
        .DATA_W(32)
    ) u_dmem (
        .clk    (clk),
        .a_en   (dmem_a_en),
        .a_we   (dmem_a_we),
        .a_addr (dmem_a_addr),
        .a_wdata(dmem_a_wdata),
        .a_rdata(dmem_a_rdata),
        .b_en   (dmem_b_en),
        .b_we   (dmem_b_we),
        .b_addr (dmem_b_addr),
        .b_wdata(dmem_b_wdata),
        .b_rdata(dmem_b_rdata)
    );

    // Brick 2A: L1 Recipe Fridge (Pattern ID -> 64-bit Kitchen Config)
    assign rec_wr_en   = (state == ST_REC_SNOOP && peer_rec_snoop_hit) ? 1'b1 : ext_rec_wr_en;
    assign rec_wr_ctx  = (state == ST_REC_SNOOP && peer_rec_snoop_hit) ? r_ctx : ext_rec_wr_ctx;
    assign rec_wr_tag  = (state == ST_REC_SNOOP && peer_rec_snoop_hit) ? r_pat_id : ext_rec_wr_tag;
    assign rec_wr_data = (state == ST_REC_SNOOP && peer_rec_snoop_hit) ? peer_rec_snoop_data : ext_rec_wr_data;
    assign rec_rd_en   = (state == ST_REC_CHECK) && !(kit_bay_a_valid && (bay_a_pat_id == r_pat_id));

    assign peer_rec_snoop_en  = (state == ST_REC_WAIT) && !rec_rd_hit;
    assign peer_rec_snoop_ctx = r_ctx;
    assign peer_rec_snoop_tag = r_pat_id;

    samber_l1_fridge #(
        .ENTRIES(8),
        .TAG_W  (64),
        .CTX_W  (16),
        .DATA_W (64)
    ) u_recipe_fridge (
        .clk        (clk),
        .rst_n      (rst_n),
        .wr_en      (rec_wr_en),
        .wr_ctx     (rec_wr_ctx),
        .wr_tag     (rec_wr_tag),
        .wr_data    (rec_wr_data),
        .rd_en      (rec_rd_en),
        .rd_ctx     (r_ctx),
        .rd_tag     (r_pat_id),
        .rd_valid   (rec_rd_valid),
        .rd_hit     (rec_rd_hit),
        .rd_data    (rec_rd_data),
        .snoop_en   (in_rec_snoop_en),
        .snoop_ctx  (in_rec_snoop_ctx),
        .snoop_tag  (in_rec_snoop_tag),
        .snoop_valid(rec_snoop_valid_unused),
        .snoop_hit  (out_rec_snoop_hit),
        .snoop_data (out_rec_snoop_data),
        .used_count (recipe_used_count)
    );

    // Brick 2B: L1 Dish Fridge (Amber Piece Seal -> {32'd0, partial_sum})
    assign dish_rd_en          = (state == ST_DISH_PROBE) && (thr_probe_mode != 2'd0);
    assign peer_dish_snoop_en  = (state == ST_DISH_PROBE) && (thr_probe_mode == 2'd2);
    assign peer_dish_snoop_ctx = r_ctx;
    assign peer_dish_snoop_tag = seal;

    assign any_dish_hit  = probed_flag && (dish_rd_hit || (probed_all_flag && peer_dish_snoop_hit));
    assign any_dish_data = dish_rd_hit ? dish_rd_data : peer_dish_snoop_data;

    assign dish_wr_en   = (state == ST_DRAIN) && !kit_busy && !kit_out_valid && !wb_pending && freeze_dish_latch;
    assign dish_wr_data = {32'd0, partial_sum};

    samber_l1_fridge #(
        .ENTRIES(8),
        .TAG_W  (64),
        .CTX_W  (16),
        .DATA_W (64)
    ) u_dish_fridge (
        .clk        (clk),
        .rst_n      (rst_n),
        .wr_en      (dish_wr_en),
        .wr_ctx     (r_ctx),
        .wr_tag     (seal),
        .wr_data    (dish_wr_data),
        .rd_en      (dish_rd_en),
        .rd_ctx     (r_ctx),
        .rd_tag     (seal),
        .rd_valid   (dish_rd_valid),
        .rd_hit     (dish_rd_hit),
        .rd_data    (dish_rd_data),
        .snoop_en   (in_dish_snoop_en),
        .snoop_ctx  (in_dish_snoop_ctx),
        .snoop_tag  (in_dish_snoop_tag),
        .snoop_valid(dish_snoop_valid_unused),
        .snoop_hit  (out_dish_snoop_hit),
        .snoop_data (out_dish_snoop_data),
        .used_count (dish_used_unused)
    );

    // Brick 3: C/2 Cold-Streak Throttle & Gear Picker
    assign thr_req_valid    = (state == ST_DISH_PROBE);
    assign thr_fb_valid     = (state == ST_DISH_WAIT) && probed_flag;
    assign thr_fb_hit       = any_dish_hit;
    assign thr_res_valid    = (state == ST_DISH_WAIT);
    assign thr_res_dish_hit = any_dish_hit;

    samber_c2_throttle #(
        .MIN_RECIPE_OPS(8),
        .MIN_FREEZE_OPS(16)
    ) u_throttle (
        .clk             (clk),
        .rst_n           (rst_n),
        .req_valid       (thr_req_valid),
        .req_is_pure     (1'b1),
        .req_op_count    (r_op_count),
        .probe_mode      (thr_probe_mode),
        .dish_bypassed   (thr_dish_bypassed_unused),
        .is_cold_sample  (thr_is_cold_sample_unused),
        .fb_valid        (thr_fb_valid),
        .fb_hit          (thr_fb_hit),
        .res_valid       (thr_res_valid),
        .res_is_pure     (1'b1),
        .res_op_count    (r_op_count),
        .res_fits_kitchen(1'b1),
        .res_recipe_known(1'b1),
        .res_dish_hit    (thr_res_dish_hit),
        .gear_sel        (thr_gear_sel),
        .freeze_recipe_en(thr_freeze_rec_unused),
        .freeze_dish_en  (thr_freeze_dish_en),
        .kitchen_overflow(thr_overflow_unused),
        .dish_conf       (dish_conf),
        .cold_sample_cnt (thr_cold_cnt_unused)
    );

    // Brick 4: C/1 Double-Buffered Bay A/B Pre-Done Kitchen
    assign kit_bay_b_load_en  = ((state == ST_REC_WAIT) && rec_rd_hit) ||
                                ((state == ST_REC_SNOOP) && peer_rec_snoop_hit);
    assign kit_bay_b_load_cfg = (state == ST_REC_WAIT) ? rec_rd_data : peer_rec_snoop_data;
    assign kit_bay_swap_en    = kit_bay_b_load_en;
    assign kit_in_valid       = (state == ST_STREAM_LAUNCH);

    samber_c1_kitchen u_kitchen (
        .clk           (clk),
        .rst_n         (rst_n),
        .bay_b_load_en (kit_bay_b_load_en),
        .bay_b_load_cfg(kit_bay_b_load_cfg),
        .bay_swap_en   (kit_bay_swap_en),
        .bay_a_valid   (kit_bay_a_valid),
        .bay_b_valid   (kit_bay_b_valid_unused),
        .in_valid      (kit_in_valid),
        .in0           (dmem_a_rdata),
        .in1           (dmem_b_rdata),
        .sc0           (r_sc0),
        .sc1           (r_sc1),
        .sc2           (r_sc2),
        .out_valid     (kit_out_valid),
        .out_data      (kit_out_data),
        .busy          (kit_busy)
    );

    // Worker Control FSM
    always @(posedge clk) begin
        if (!rst_n) begin
            state             <= ST_IDLE;
            r_ctx             <= 16'd0;
            r_pat_id          <= 64'd0;
            r_op_count        <= 8'd0;
            r_slice_len       <= 8'd0;
            r_a_base          <= 10'd0;
            r_b_base          <= 10'd0;
            r_out_base        <= 10'd0;
            r_sc0             <= 32'd0;
            r_sc1             <= 32'd0;
            r_sc2             <= 32'd0;
            idx               <= 8'd0;
            wb_idx            <= 8'd0;
            seal              <= 64'd0;
            probed_flag       <= 1'b0;
            probed_all_flag   <= 1'b0;
            freeze_dish_latch <= 1'b0;
            bay_a_pat_id      <= 64'd0;
            wb_pending        <= 1'b0;
            wb_data           <= 32'd0;
            slice_done_pulse  <= 1'b0;
            partial_sum       <= 32'd0;
            kitchen_runs      <= 8'd0;
            reheat_hits       <= 8'd0;
            hwy_recipe_hits   <= 8'd0;
        end else begin
            slice_done_pulse <= 1'b0;

            case (state)
                ST_IDLE: begin
                    if (start_en) begin
                        r_ctx       <= in_ctx;
                        r_pat_id    <= in_pat_id;
                        r_op_count  <= in_op_count;
                        r_slice_len <= in_slice_len;
                        r_a_base    <= in_a_base;
                        r_b_base    <= in_b_base;
                        r_out_base  <= in_out_base;
                        r_sc0       <= in_sc0;
                        r_sc1       <= in_sc1;
                        r_sc2       <= in_sc2;
                        idx         <= 8'd0;
                        wb_idx      <= 8'd0;
                        wb_pending  <= 1'b0;
                        partial_sum <= 32'd0;
                        seal        <= in_pat_id ^ {in_sc0, in_sc1} ^ {32'd0, in_sc2};
                        state       <= ST_SEAL_RD;
                    end
                end

                // Compute streaming 64-bit Amber Piece Seal across local SRAM slice
                ST_SEAL_RD: begin
                    state <= ST_SEAL_ACC;
                end

                ST_SEAL_ACC: begin
                    seal <= {seal[56:0], seal[63:57]} ^ {dmem_b_rdata, dmem_a_rdata};
                    if ((idx + 8'd1) >= r_slice_len) begin
                        state <= ST_DISH_PROBE;
                    end else begin
                        idx   <= idx + 8'd1;
                        state <= ST_SEAL_RD;
                    end
                end

                // Query Brick 3 (C/2 Throttle) and probe local/peer L1 Dish Fridge
                ST_DISH_PROBE: begin
                    probed_flag     <= (thr_probe_mode != 2'd0);
                    probed_all_flag <= (thr_probe_mode == 2'd2);
                    state           <= ST_DISH_WAIT;
                end

                ST_DISH_WAIT: begin
                    freeze_dish_latch <= thr_freeze_dish_en;
                    if (thr_gear_sel == 2'd1) begin
                        // Gear 1 Reheat: bypass C/1 Kitchen completely!
                        partial_sum      <= any_dish_data[31:0];
                        reheat_hits      <= reheat_hits + 8'd1;
                        slice_done_pulse <= 1'b1;
                        state            <= ST_IDLE;
                    end else begin
                        state <= ST_REC_CHECK;
                    end
                end

                // Check Bay A hot or local L1 Recipe Fridge (and Info Highway snoop if miss)
                ST_REC_CHECK: begin
                    idx        <= 8'd0;
                    wb_idx     <= 8'd0;
                    wb_pending <= 1'b0;
                    if (kit_bay_a_valid && (bay_a_pat_id == r_pat_id)) begin
                        state <= ST_STREAM_RD;
                    end else begin
                        state <= ST_REC_WAIT;
                    end
                end

                ST_REC_WAIT: begin
                    if (rec_rd_hit) begin
                        bay_a_pat_id <= r_pat_id;
                        state        <= ST_STREAM_RD;
                    end else begin
                        state        <= ST_REC_SNOOP;
                    end
                end

                ST_REC_SNOOP: begin
                    if (peer_rec_snoop_hit) begin
                        hwy_recipe_hits <= hwy_recipe_hits + 8'd1;
                        bay_a_pat_id    <= r_pat_id;
                        state           <= ST_STREAM_RD;
                    end else begin
                        // Should never happen in valid seeded run; return safely
                        state <= ST_IDLE;
                    end
                end

                // Conflict-free 2-phase stream: RD reads a[idx]/b[idx]; LAUNCH feeds Kitchen + drains wb_pending
                ST_STREAM_RD: begin
                    if (kit_out_valid) begin
                        partial_sum <= partial_sum + kit_out_data;
                        wb_pending  <= 1'b1;
                        wb_data     <= kit_out_data;
                    end
                    if (idx >= r_slice_len) begin
                        state <= ST_DRAIN;
                    end else begin
                        state <= ST_STREAM_LAUNCH;
                    end
                end

                ST_STREAM_LAUNCH: begin
                    if (wb_pending) begin
                        wb_idx <= wb_idx + 8'd1;
                    end
                    if (kit_out_valid) begin
                        partial_sum <= partial_sum + kit_out_data;
                        wb_pending  <= 1'b1;
                        wb_data     <= kit_out_data;
                    end else begin
                        wb_pending  <= 1'b0;
                    end
                    idx   <= idx + 8'd1;
                    state <= ST_STREAM_RD;
                end

                ST_DRAIN: begin
                    if (wb_pending) begin
                        wb_idx <= wb_idx + 8'd1;
                    end
                    if (kit_out_valid) begin
                        partial_sum <= partial_sum + kit_out_data;
                        wb_pending  <= 1'b1;
                        wb_data     <= kit_out_data;
                    end else begin
                        wb_pending  <= 1'b0;
                    end

                    if (!kit_busy && !kit_out_valid && !wb_pending) begin
                        kitchen_runs     <= kitchen_runs + 8'd1;
                        slice_done_pulse <= 1'b1;
                        state            <= ST_IDLE;
                    end
                end

                default: state <= ST_IDLE;
            endcase
        end
    end

endmodule

module samber_2chef_ring (
    input  wire        clk,
    input  wire        rst_n,

    // External Boot / Inspect Port (to Core 0 or Core 1 SRAM Port B when idle)
    input  wire        boot_we,
    input  wire        boot_re,
    input  wire        boot_core,
    input  wire [9:0]  boot_addr,
    input  wire [31:0] boot_wdata,
    output wire [31:0] boot_rdata,

    // Seed recipe into Core 0's L1 Recipe Fridge only (Core 1 discovers via Info Highway)
    input  wire        recipe_wr_en,
    input  wire [15:0] recipe_wr_ctx,
    input  wire [63:0] recipe_wr_id,
    input  wire [63:0] recipe_wr_cfg,

    // Launch a split job on Core 0
    input  wire        job_start,
    input  wire [15:0] job_ctx,
    input  wire [63:0] job_pat_id,
    input  wire [7:0]  job_op_count,
    input  wire [7:0]  job_slice_len,
    input  wire [9:0]  job_a_base,
    input  wire [9:0]  job_b_base,
    input  wire [9:0]  job_out_base,
    input  wire [31:0] job_sc0,
    input  wire [31:0] job_sc1,
    input  wire [31:0] job_sc2,

    // Cluster Outputs & Telemetry
    output reg         job_done,
    output reg         job_busy,
    output reg  [31:0] job_merged_sum,
    output reg  [15:0] job_cycles,
    output wire [7:0]  c0_kitchen_runs,
    output wire [7:0]  c1_kitchen_runs,
    output wire [7:0]  c0_reheat_hits,
    output wire [7:0]  c1_reheat_hits,
    output wire [7:0]  c1_hwy_recipe_hits,
    output wire [1:0]  c0_dish_conf,
    output wire [1:0]  c1_dish_conf,
    output wire [3:0]  c1_recipe_used
);

    // Core 0 <-> Core 1 s/s -> R Doorways (Brick 1)
    reg          d01_local_valid;
    wire         d01_local_ready;
    reg  [127:0] d01_local_data;
    wire         d01_r_valid;
    wire         d01_r_ready;
    wire [127:0] d01_r_data;
    wire [1:0]   d01_rcnt_unused;
    wire         d01_tready_unused;

    reg          d10_local_valid;
    wire         d10_local_ready;
    reg  [127:0] d10_local_data;
    wire         d10_r_valid;
    wire         d10_r_ready;
    wire [127:0] d10_r_data;
    wire [1:0]   d10_rcnt_unused;
    wire         d10_tready_unused;

    samber_doorway #(.FLIT_W(128)) u_door_0_to_1 (
        .clk             (clk),
        .rst_n           (rst_n),
        .ss_transit_valid(1'b0),
        .ss_transit_ready(d01_tready_unused),
        .ss_transit_data (128'd0),
        .ss_local_valid  (d01_local_valid),
        .ss_local_ready  (d01_local_ready),
        .ss_local_data   (d01_local_data),
        .r_valid         (d01_r_valid),
        .r_ready         (d01_r_ready),
        .r_data          (d01_r_data),
        .r_count         (d01_rcnt_unused)
    );

    samber_doorway #(.FLIT_W(128)) u_door_1_to_0 (
        .clk             (clk),
        .rst_n           (rst_n),
        .ss_transit_valid(1'b0),
        .ss_transit_ready(d10_tready_unused),
        .ss_transit_data (128'd0),
        .ss_local_valid  (d10_local_valid),
        .ss_local_ready  (d10_local_ready),
        .ss_local_data   (d10_local_data),
        .r_valid         (d10_r_valid),
        .r_ready         (d10_r_ready),
        .r_data          (d10_r_data),
        .r_count         (d10_rcnt_unused)
    );

    // Core 0 and Core 1 workers
    wire        c0_busy;
    wire        c0_done_pulse;
    wire [31:0] c0_partial_sum;
    wire [3:0]  c0_rec_used_unused;

    wire        c1_busy;
    wire        c1_done_pulse;
    wire [31:0] c1_partial_sum;

    // Cross-core Info Highway snoop wires
    wire        c0_peer_rec_en,  c1_peer_rec_en;
    wire [15:0] c0_peer_rec_ctx, c1_peer_rec_ctx;
    wire [63:0] c0_peer_rec_tag, c1_peer_rec_tag;
    wire        c0_out_rec_hit,  c1_out_rec_hit;
    wire [63:0] c0_out_rec_data, c1_out_rec_data;

    wire        c0_peer_dish_en,  c1_peer_dish_en;
    wire [15:0] c0_peer_dish_ctx, c1_peer_dish_ctx;
    wire [63:0] c0_peer_dish_tag, c1_peer_dish_tag;
    wire        c0_out_dish_hit,  c1_out_dish_hit;
    wire [63:0] c0_out_dish_data, c1_out_dish_data;

    wire        c0_boot_en, c1_boot_en;
    wire [31:0] c0_boot_rdata, c1_boot_rdata;
    reg         boot_core_q;

    assign c0_boot_en = (boot_we || boot_re) && (boot_core == 1'b0);
    assign c1_boot_en = (boot_we || boot_re) && (boot_core == 1'b1);
    assign boot_rdata = boot_core_q ? c1_boot_rdata : c0_boot_rdata;

    // Unpacked scalar params latched for Core 1 when accepting TASK_SPLIT flit
    reg [31:0] lat_sc0, lat_sc1, lat_sc2;
    reg [7:0]  lat_op_count;
    wire       c1_start_en;

    assign d01_r_ready = d01_r_valid && !c1_busy;
    assign c1_start_en = d01_r_valid && d01_r_ready;

    samber_worker_core #(.CORE_ID(0)) u_core0 (
        .clk                (clk),
        .rst_n              (rst_n),
        .start_en           (job_start && !job_busy),
        .in_ctx             (job_ctx),
        .in_pat_id          (job_pat_id),
        .in_op_count        (job_op_count),
        .in_slice_len       (job_slice_len),
        .in_a_base          (job_a_base),
        .in_b_base          (job_b_base),
        .in_out_base        (job_out_base),
        .in_sc0             (job_sc0),
        .in_sc1             (job_sc1),
        .in_sc2             (job_sc2),
        .ext_rec_wr_en      (recipe_wr_en),
        .ext_rec_wr_ctx     (recipe_wr_ctx),
        .ext_rec_wr_tag     (recipe_wr_id),
        .ext_rec_wr_data    (recipe_wr_cfg),
        .boot_en            (c0_boot_en),
        .boot_we            (boot_we),
        .boot_addr          (boot_addr),
        .boot_wdata         (boot_wdata),
        .boot_rdata         (c0_boot_rdata),
        .peer_rec_snoop_en  (c0_peer_rec_en),
        .peer_rec_snoop_ctx (c0_peer_rec_ctx),
        .peer_rec_snoop_tag (c0_peer_rec_tag),
        .peer_rec_snoop_hit (c1_out_rec_hit),
        .peer_rec_snoop_data(c1_out_rec_data),
        .peer_dish_snoop_en (c0_peer_dish_en),
        .peer_dish_snoop_ctx(c0_peer_dish_ctx),
        .peer_dish_snoop_tag(c0_peer_dish_tag),
        .peer_dish_snoop_hit(c1_out_dish_hit),
        .peer_dish_snoop_data(c1_out_dish_data),
        .in_rec_snoop_en    (c1_peer_rec_en),
        .in_rec_snoop_ctx   (c1_peer_rec_ctx),
        .in_rec_snoop_tag   (c1_peer_rec_tag),
        .out_rec_snoop_hit  (c0_out_rec_hit),
        .out_rec_snoop_data (c0_out_rec_data),
        .in_dish_snoop_en   (c1_peer_dish_en),
        .in_dish_snoop_ctx  (c1_peer_dish_ctx),
        .in_dish_snoop_tag  (c1_peer_dish_tag),
        .out_dish_snoop_hit (c0_out_dish_hit),
        .out_dish_snoop_data(c0_out_dish_data),
        .worker_busy        (c0_busy),
        .slice_done_pulse   (c0_done_pulse),
        .partial_sum        (c0_partial_sum),
        .kitchen_runs       (c0_kitchen_runs),
        .reheat_hits        (c0_reheat_hits),
        .hwy_recipe_hits    (),
        .dish_conf          (c0_dish_conf),
        .recipe_used_count  (c0_rec_used_unused)
    );

    samber_worker_core #(.CORE_ID(1)) u_core1 (
        .clk                (clk),
        .rst_n              (rst_n),
        .start_en           (c1_start_en),
        .in_ctx             (d01_r_data[111:96]),
        .in_pat_id          (d01_r_data[63:0]),
        .in_op_count        (lat_op_count),
        .in_slice_len       (d01_r_data[119:112]),
        .in_a_base          (d01_r_data[75:66]),
        .in_b_base          (d01_r_data[85:76]),
        .in_out_base        (d01_r_data[95:86]),
        .in_sc0             (lat_sc0),
        .in_sc1             (lat_sc1),
        .in_sc2             (lat_sc2),
        .ext_rec_wr_en      (1'b0),
        .ext_rec_wr_ctx     (16'd0),
        .ext_rec_wr_tag     (64'd0),
        .ext_rec_wr_data    (64'd0),
        .boot_en            (c1_boot_en),
        .boot_we            (boot_we),
        .boot_addr          (boot_addr),
        .boot_wdata         (boot_wdata),
        .boot_rdata         (c1_boot_rdata),
        .peer_rec_snoop_en  (c1_peer_rec_en),
        .peer_rec_snoop_ctx (c1_peer_rec_ctx),
        .peer_rec_snoop_tag (c1_peer_rec_tag),
        .peer_rec_snoop_hit (c0_out_rec_hit),
        .peer_rec_snoop_data(c0_out_rec_data),
        .peer_dish_snoop_en (c1_peer_dish_en),
        .peer_dish_snoop_ctx(c1_peer_dish_ctx),
        .peer_dish_snoop_tag(c1_peer_dish_tag),
        .peer_dish_snoop_hit(c0_out_dish_hit),
        .peer_dish_snoop_data(c0_out_dish_data),
        .in_rec_snoop_en    (c0_peer_rec_en),
        .in_rec_snoop_ctx   (c0_peer_rec_ctx),
        .in_rec_snoop_tag   (c0_peer_rec_tag),
        .out_rec_snoop_hit  (c1_out_rec_hit),
        .out_rec_snoop_data (c1_out_rec_data),
        .in_dish_snoop_en   (c0_peer_dish_en),
        .in_dish_snoop_ctx  (c0_peer_dish_ctx),
        .in_dish_snoop_tag  (c0_peer_dish_tag),
        .out_dish_snoop_hit (c1_out_dish_hit),
        .out_dish_snoop_data(c1_out_dish_data),
        .worker_busy        (c1_busy),
        .slice_done_pulse   (c1_done_pulse),
        .partial_sum        (c1_partial_sum),
        .kitchen_runs       (c1_kitchen_runs),
        .reheat_hits        (c1_reheat_hits),
        .hwy_recipe_hits    (c1_hwy_recipe_hits),
        .dish_conf          (c1_dish_conf),
        .recipe_used_count  (c1_recipe_used)
    );

    reg        c0_slice_done_seen;
    reg        c1_ret_seen;
    reg [31:0] c1_ret_sum;
    reg [15:0] cyc_cnt;

    assign d10_r_ready = d10_r_valid && job_busy && !c1_ret_seen;

    always @(posedge clk) begin
        if (!rst_n) begin
            boot_core_q        <= 1'b0;
            d01_local_valid    <= 1'b0;
            d01_local_data     <= 128'd0;
            d10_local_valid    <= 1'b0;
            d10_local_data     <= 128'd0;
            lat_sc0            <= 32'd0;
            lat_sc1            <= 32'd0;
            lat_sc2            <= 32'd0;
            lat_op_count       <= 8'd0;
            job_done           <= 1'b0;
            job_busy           <= 1'b0;
            job_merged_sum     <= 32'd0;
            job_cycles         <= 16'd0;
            c0_slice_done_seen <= 1'b0;
            c1_ret_seen        <= 1'b0;
            c1_ret_sum         <= 32'd0;
            cyc_cnt            <= 16'd0;
        end else begin
            boot_core_q <= boot_core;
            job_done    <= 1'b0;

            // Core 0.s/s -> Core 1.R task dispatch handshake
            if (d01_local_valid && d01_local_ready) begin
                d01_local_valid <= 1'b0;
            end
            // Core 1.s/s -> Core 0.R result return handshake
            if (d10_local_valid && d10_local_ready) begin
                d10_local_valid <= 1'b0;
            end

            if (c1_done_pulse) begin
                d10_local_valid <= 1'b1;
                d10_local_data  <= {2'd1, 2'd0, 3'd1, 1'b1, 8'd0, 48'd0, 32'd0, c1_partial_sum};
            end

            if (job_start && !job_busy) begin
                job_busy           <= 1'b1;
                c0_slice_done_seen <= 1'b0;
                c1_ret_seen        <= 1'b0;
                c1_ret_sum         <= 32'd0;
                cyc_cnt            <= 16'd1;
                lat_sc0            <= job_sc0;
                lat_sc1            <= job_sc1;
                lat_sc2            <= job_sc2;
                lat_op_count       <= job_op_count;

                // Pack 128-bit TASK_SPLIT flit per Hardware Contract s6
                d01_local_valid <= 1'b1;
                d01_local_data  <= {
                    2'd0,            // origin_id = Core 0
                    2'd1,            // dest_id   = Core 1
                    3'd0,            // pkt_type  = TASK_SPLIT
                    1'b1,            // last
                    job_slice_len,   // seq_piece = slice_len
                    job_ctx,         // meta_tag[47:32]
                    job_out_base,    // meta_tag[31:22]
                    job_b_base,      // meta_tag[21:12]
                    job_a_base,      // meta_tag[11:2]
                    2'd0,            // meta_tag[1:0]
                    job_pat_id       // payload = 64-bit Pattern ID
                };
            end else if (job_busy) begin
                cyc_cnt <= cyc_cnt + 16'd1;

                if (c0_done_pulse) begin
                    c0_slice_done_seen <= 1'b1;
                end
                if (d10_r_valid && d10_r_ready) begin
                    c1_ret_seen <= 1'b1;
                    c1_ret_sum  <= d10_r_data[31:0];
                end

                if ((c0_slice_done_seen || c0_done_pulse) && (c1_ret_seen || (d10_r_valid && d10_r_ready))) begin
                    job_busy       <= 1'b0;
                    job_done       <= 1'b1;
                    job_merged_sum <= c0_partial_sum + (c1_ret_seen ? c1_ret_sum : d10_r_data[31:0]);
                    job_cycles     <= cyc_cnt;
                end
            end
        end
    end

endmodule
