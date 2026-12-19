`timescale 1ns/1ps

// SAMBER v0.4: Full 4-Core Digital Silicon CPU Top-Level
//
// Faithful hardware realization of dacA.excalidraw + SAMBER_v0.3_Hardware_Contract:
//   - 4 Full Cores in a 2x2 grid (0=TL, 1=TR, 2=BL, 3=BR)
//   - Clockwise Red Ring (0 -> 1 -> 3 -> 2 -> 0) via 4x samber_doorway (Brick 1)
//     with transit-priority ring forwarding and zero combinational ready loops
//   - 4x Private IMEM + 4x Dual-Port DMEM + CPU-Wide 4x4 samber_mem_net w/ range lock
//   - Dual-Rail Info Highway (Blue Outbound / Red Coalesced Broadcast & Direct Return)
//     + Shared L3 Recipe Freezer & Shared L3 Dish Freezer (with 16x16x32b Dish Buffer)
//   - Per-Core C/1 (Gear 3 samber_c1_stove + Gear 2 Bay A/B samber_c1_kitchen)
//   - Per-Core C/2 (samber_c2_crystallizer + samber_c2_throttle + 2x samber_l1_fridge)

module samber_4core_top #(
    parameter integer PC_W    = 8,
    parameter integer BANK_W  = 10,
    parameter integer SLICE_W = 4
) (
    input  wire              clk,
    input  wire              rst_n,

    // External Boot / Inspect Port (IMEM + 4x4 Memory Network DMEM)
    input  wire              imem_we,
    input  wire [1:0]        imem_wcore,
    input  wire [PC_W-1:0]   imem_waddr,
    input  wire [31:0]       imem_wdata,

    input  wire              dmem_boot_en,
    input  wire              dmem_boot_we,
    input  wire [BANK_W+1:0] dmem_boot_addr,
    input  wire [31:0]       dmem_boot_wdata,
    output wire [31:0]       dmem_boot_rdata,

    // Core Execution Control & Status
    input  wire [3:0]        core_start,
    input  wire [PC_W-1:0]   core_start_pc0,
    input  wire [PC_W-1:0]   core_start_pc1,
    input  wire [PC_W-1:0]   core_start_pc2,
    input  wire [PC_W-1:0]   core_start_pc3,
    output wire [3:0]        core_halted,
    output wire [3:0]        core_running,

    // Register & Cluster Telemetry (narrow uniform debug read tap replaces 2048-wire regs_flat)
    input  wire [1:0]        dbg_core_sel,
    input  wire [3:0]        dbg_reg_addr,
    output wire [31:0]       dbg_reg_data,

    output reg  [7:0]        crys_ok_count,
    output reg  [7:0]        crys_rej_count,
    output reg  [2:0]        last_reject_code,
    output reg  [63:0]       last_pattern_id,
    output reg  [7:0]        hwy_bcast_count,
    output reg  [7:0]        ring_hop_count,
    output reg  [7:0]        direct_ret_count,
    output wire [31:0]       kitchen_runs_packed,
    output wire [31:0]       reheat_hits_packed,
    output wire [7:0]        dish_conf_packed
);

    localparam integer IMEM_DEPTH = (1 << PC_W);
    localparam integer DMEM_DEPTH = (1 << BANK_W);
    localparam integer GADDR_W    = BANK_W + 2;
    localparam integer MAX_SLICE  = (1 << SLICE_W);
    localparam integer WAVE_MAX   = 4 * MAX_SLICE;

    function [1:0] next_ring;
        input [1:0] c;
        begin
            case (c)
                2'd0:    next_ring = 2'd1;
                2'd1:    next_ring = 2'd3;
                2'd3:    next_ring = 2'd2;
                default: next_ring = 2'd0;
            endcase
        end
    endfunction

    // =========================================================================
    // 1. Shared 4x4 Memory Network & Range Lock
    // =========================================================================
    reg                lock_en;
    reg  [1:0]         lock_owner;
    reg  [GADDR_W-1:0] lock_lo;
    reg  [GADDR_W-1:0] lock_hi;

    wire [3:0]            mem_req_valid;
    wire [3:0]            mem_req_ready;
    wire [3:0]            mem_req_we;
    wire [4*GADDR_W-1:0]  mem_req_addr_flat;
    wire [127:0]          mem_req_wdata_flat;
    wire [3:0]            mem_resp_valid;
    wire [127:0]          mem_resp_rdata_flat;
    wire [3:0]            mem_resp_err;

    wire [3:0]            bank_b_en;
    wire [3:0]            bank_b_we;
    wire [4*BANK_W-1:0]   bank_b_addr_flat;
    wire [127:0]          bank_b_wdata_flat;
    wire [127:0]          bank_b_rdata_flat;

    samber_mem_net #(.BANK_W(BANK_W)) u_mem_net (
        .clk              (clk),
        .rst_n            (rst_n),
        .boot_en          (dmem_boot_en),
        .boot_we          (dmem_boot_we),
        .boot_addr        (dmem_boot_addr),
        .boot_wdata       (dmem_boot_wdata),
        .boot_rdata       (dmem_boot_rdata),
        .lock_en          (lock_en),
        .lock_owner       (lock_owner),
        .lock_lo          (lock_lo),
        .lock_hi          (lock_hi),
        .req_valid        (mem_req_valid),
        .req_ready        (mem_req_ready),
        .req_we           (mem_req_we),
        .req_addr_flat    (mem_req_addr_flat),
        .req_wdata_flat   (mem_req_wdata_flat),
        .resp_valid       (mem_resp_valid),
        .resp_rdata_flat  (mem_resp_rdata_flat),
        .resp_err         (mem_resp_err),
        .bank_b_en        (bank_b_en),
        .bank_b_we        (bank_b_we),
        .bank_b_addr_flat (bank_b_addr_flat),
        .bank_b_wdata_flat(bank_b_wdata_flat),
        .bank_b_rdata_flat(bank_b_rdata_flat)
    );

    // =========================================================================
    // 2. Clockwise Red Ring Doorways (Brick 1: 0->1->3->2->0)
    // =========================================================================
    wire [3:0]   door_transit_valid;
    wire [3:0]   door_transit_ready;
    wire [511:0] door_transit_data_flat;
    wire [3:0]   door_local_valid;
    wire [3:0]   door_local_ready;
    wire [511:0] door_local_data_flat;
    wire [3:0]   door_r_valid;
    wire [3:0]   door_r_ready;
    wire [511:0] door_r_data_flat;

    reg  [3:0]   loc_tx_valid;
    reg  [511:0] loc_tx_data_flat;
    wire [3:0]   core_intake_ready;

    genvar g;
    generate
        for (g = 0; g < 4; g = g + 1) begin : gen_ring
            localparam integer NEXT_CORE = (g == 0) ? 1 : (g == 1) ? 3 : (g == 3) ? 2 : 0;

            wire [127:0] my_r_data  = door_r_data_flat[g*128 +: 128];
            wire [1:0]   my_dest    = my_r_data[125:124];
            wire         is_transit = door_r_valid[g] && (my_dest != g[1:0]);

            assign door_transit_valid[NEXT_CORE]                = is_transit;
            assign door_transit_data_flat[NEXT_CORE*128 +: 128] = my_r_data;
            assign door_r_ready[g] = is_transit ? door_transit_ready[NEXT_CORE] : core_intake_ready[g];

            assign door_local_valid[NEXT_CORE]                  = loc_tx_valid[g];
            assign door_local_data_flat[NEXT_CORE*128 +: 128]   = loc_tx_data_flat[g*128 +: 128];

            wire [1:0] rcnt_unused;
            samber_doorway #(.FLIT_W(128)) u_door (
                .clk             (clk),
                .rst_n           (rst_n),
                .ss_transit_valid(door_transit_valid[g]),
                .ss_transit_ready(door_transit_ready[g]),
                .ss_transit_data (door_transit_data_flat[g*128 +: 128]),
                .ss_local_valid  (door_local_valid[g]),
                .ss_local_ready  (door_local_ready[g]),
                .ss_local_data   (door_local_data_flat[g*128 +: 128]),
                .r_valid         (door_r_valid[g]),
                .r_ready         (door_r_ready[g]),
                .r_data          (door_r_data_flat[g*128 +: 128]),
                .r_count         (rcnt_unused)
            );
        end
    endgenerate

    // =========================================================================
    // 3. Shared L3 Freezers & Dual-Rail Info Highway
    // =========================================================================
    reg         l3_rec_wr_en;
    reg  [15:0] l3_rec_wr_ctx;
    reg  [63:0] l3_rec_wr_tag;
    reg  [63:0] l3_rec_wr_data;
    reg         l3_rec_rd_en;
    reg  [15:0] l3_rec_rd_ctx;
    reg  [63:0] l3_rec_rd_tag;
    wire        l3_rec_wr_busy;
    wire        l3_rec_rd_valid;
    wire        l3_rec_rd_hit;
    wire [63:0] l3_rec_rd_data;
    wire [4:0]  l3_rec_used_un;

    samber_fridge_bram #(.ENTRIES(16), .TAG_W(64), .CTX_W(4), .DATA_W(64)) u_l3_recipe (
        .clk       (clk),
        .rst_n     (rst_n),
        .wr_en     (l3_rec_wr_en),
        .wr_ctx    (l3_rec_wr_ctx[3:0]),
        .wr_tag    (l3_rec_wr_tag),
        .wr_data   (l3_rec_wr_data),
        .wr_busy   (l3_rec_wr_busy),
        .rd_en     (l3_rec_rd_en),
        .rd_ctx    (l3_rec_rd_ctx[3:0]),
        .rd_tag    (l3_rec_rd_tag),
        .rd_valid  (l3_rec_rd_valid),
        .rd_hit    (l3_rec_rd_hit),
        .rd_data   (l3_rec_rd_data),
        .used_count(l3_rec_used_un)
    );

    reg         l3_dish_wr_en;
    reg  [15:0] l3_dish_wr_ctx;
    reg  [63:0] l3_dish_wr_tag;
    reg  [43:0] l3_dish_wr_data;
    wire        l3_dish_wr_busy;
    reg         l3_dish_rd_en;
    reg  [15:0] l3_dish_rd_ctx;
    reg  [63:0] l3_dish_rd_tag;
    wire        l3_dish_rd_valid;
    wire        l3_dish_rd_hit;
    wire [43:0] l3_dish_rd_data;
    wire [4:0]  l3_dish_used_un;

    samber_fridge_bram #(.ENTRIES(16), .TAG_W(64), .CTX_W(4), .DATA_W(44)) u_l3_dish (
        .clk       (clk),
        .rst_n     (rst_n),
        .wr_en     (l3_dish_wr_en),
        .wr_ctx    (l3_dish_wr_ctx[3:0]),
        .wr_tag    (l3_dish_wr_tag),
        .wr_data   (l3_dish_wr_data),
        .wr_busy   (l3_dish_wr_busy),
        .rd_en     (l3_dish_rd_en),
        .rd_ctx    (l3_dish_rd_ctx[3:0]),
        .rd_tag    (l3_dish_rd_tag),
        .rd_valid  (l3_dish_rd_valid),
        .rd_hit    (l3_dish_rd_hit),
        .rd_data   (l3_dish_rd_data),
        .used_count(l3_dish_used_un)
    );

    wire [3:0] rec_wr_busy_vec;
    wire [3:0] dish_wr_busy_vec;

    // Single-writer Shared L3 Dish Output Buffer (16 slots x MAX_SLICE words x 32-bit)
    // 1R1W synchronous access so Yosys infers DP16KD/PDPW16KD instead of 4x DPR16X4 replicas
    reg [31:0]        l3_dish_buf [0:(16*MAX_SLICE)-1];
    reg [3:0]         l3_buf_next_slot;
    wire [3:0]        l3_buf_rd_req;
    wire [4*(4+SLICE_W)-1:0] l3_buf_rd_addr_flat;
    reg  [1:0]        l3_buf_rd_rr;
    reg  [3:0]        l3_buf_rd_gnt;
    reg               l3_buf_rd_en;
    reg  [4+SLICE_W-1:0] l3_buf_raddr;
    reg  [31:0]       l3_buf_rdata;

    // Coalesced Recipe Broadcast Bus
    wire [3:0]   hwy_rec_req_v;
    wire [63:0]  hwy_rec_req_ctx_flat;
    wire [255:0] hwy_rec_req_pat_flat;
    reg          hwy_bcast_valid;
    reg  [15:0]  hwy_bcast_ctx;
    reg  [63:0]  hwy_bcast_pat;
    reg  [63:0]  hwy_bcast_cfg;

    // L3 Dish Probe / Save arbiters (single serialized buffer copy avoids multi-driver)
    wire [3:0]   l3_dish_probe_req;
    wire [63:0]  l3_dish_probe_ctx_flat;
    wire [255:0] l3_dish_probe_tag_flat;
    reg  [3:0]   l3_dish_probe_gnt;

    wire [3:0]   l3_dish_save_req;
    wire [63:0]  l3_dish_save_ctx_flat;
    wire [255:0] l3_dish_save_tag_flat;
    wire [127:0] l3_dish_save_sum_flat;
    wire [31:0]  l3_dish_save_len_flat;
    wire [511:0] l3_dish_save_word_flat; // Current staging word from each core
    reg  [3:0]   l3_dish_save_gnt;
    reg          l3_copy_busy;
    reg  [1:0]   l3_copy_owner;
    reg  [3:0]   l3_copy_slot;
    reg  [7:0]   l3_copy_len;
    reg  [SLICE_W-1:0] l3_copy_idx;
    reg  [3:0]   l3_dish_save_done;

    // Direct Info Highway Return Bus
    wire [3:0]   hwy_ret_req;
    wire [7:0]   hwy_ret_dest_flat;
    wire [127:0] hwy_ret_sum_flat;
    wire [7:0]   hwy_ret_seq_flat;
    reg  [3:0]   hwy_ret_ack;
    reg  [3:0]   hwy_ret_deliver;
    reg  [31:0]  hwy_ret_deliver_sum;
    reg  [1:0]   hwy_ret_deliver_seq;

    // Packed telemetry/status wires exported from gen_cores (no unpacked arrays in @*)
    wire [3:0]   master_prep_vec;
    wire [3:0]   hijack_commit_vec;
    wire [255:0] master_pat_flat;
    wire [255:0] master_cfg_flat;
    wire [4*GADDR_W-1:0] master_abase_flat;
    wire [4*GADDR_W-1:0] master_lim_flat;

    // =========================================================================
    // 3b. Shared Central Wall #2 Auto-Crystallizer (1x in middle of 2x2 cores)
    // =========================================================================
    wire [3:0]        core_ret_v;
    wire [3:0]        core_ret_bt;
    wire [3:0]        core_in_stove_run;
    wire [4*PC_W-1:0] core_ret_pc_flat;
    wire [4*PC_W-1:0] core_ret_btgt_flat;
    wire [127:0]      core_ret_inst_flat;

    reg  [1:0]        crys_owner;
    reg  [1:0]        crys_next_owner;
    reg               crys_flush;

    wire               sh_crys_stall, sh_crys_done, sh_crys_ok, sh_crys_mode;
    wire [2:0]         sh_crys_rej;
    wire [63:0]        sh_crys_pat_id, sh_crys_bay_cfg;
    wire [7:0]         sh_crys_op_cnt;
    wire [PC_W-1:0]    sh_crys_end_pc;
    wire [3:0]         sh_crys_idx_r, sh_crys_lim_r, sh_crys_red_r;
    wire [31:0]        sh_crys_cur_i, sh_crys_lim_v, sh_crys_rem_i;
    wire [1:0]         sh_crys_mcnt, sh_crys_scnt;
    wire [GADDR_W-1:0] sh_crys_m0b, sh_crys_m1b, sh_crys_ob;
    wire [31:0]        sh_crys_s0, sh_crys_s1, sh_crys_s2;

    wire               sh_crys_en       = core_in_stove_run[crys_owner];
    wire               sh_crys_ret_v    = core_ret_v[crys_owner];
    wire [PC_W-1:0]    sh_crys_ret_pc   = core_ret_pc_flat[crys_owner*PC_W +: PC_W];
    wire [31:0]        sh_crys_ret_inst = core_ret_inst_flat[crys_owner*32 +: 32];
    wire               sh_crys_ret_bt   = core_ret_bt[crys_owner];
    wire [PC_W-1:0]    sh_crys_ret_btgt = core_ret_btgt_flat[crys_owner*PC_W +: PC_W];

    // =========================================================================
    // 4. Per-Core State & Logic (4 Identical Cores)
    // =========================================================================
    localparam [4:0] CS_STOVE_RUN     = 5'd0;
    localparam [4:0] CS_MASTER_PREP   = 5'd1;
    localparam [4:0] CS_MASTER_SEND0  = 5'd2;
    localparam [4:0] CS_MASTER_SEND1  = 5'd3;
    localparam [4:0] CS_SEAL_RD       = 5'd4;
    localparam [4:0] CS_SEAL_WAIT     = 5'd5;
    localparam [4:0] CS_DISH_PROBE    = 5'd6;
    localparam [4:0] CS_DISH_WAIT     = 5'd7;
    localparam [4:0] CS_DISH_L3_REQ   = 5'd8;
    localparam [4:0] CS_DISH_L3_WAIT  = 5'd9;
    localparam [4:0] CS_G1_COPY_WR    = 5'd10;
    localparam [4:0] CS_G1_COPY_RD    = 5'd14;
    localparam [4:0] CS_G1_COPY_RD_WAIT = 5'd15;
    localparam [4:0] CS_REC_CHECK     = 5'd11;
    localparam [4:0] CS_REC_WAIT      = 5'd12;
    localparam [4:0] CS_REC_HWY       = 5'd13;
    localparam [4:0] CS_STREAM_LAUNCH = 5'd16;
    localparam [4:0] CS_DRAIN         = 5'd18;
    localparam [4:0] CS_WB_OUT        = 5'd17;
    localparam [4:0] CS_SAVE_DISH_REQ = 5'd19;
    localparam [4:0] CS_RET_WAIT      = 5'd20;
    localparam [4:0] CS_MASTER_WAIT   = 5'd21;
    localparam [4:0] CS_HIJACK_COMMIT = 5'd22;

    reg [4:0]   cstate [0:3];
    reg         is_master [0:3];
    reg [1:0]   master_origin [0:3];
    reg [1:0]   slice_seq [0:3];

    reg         s_mode [0:3];
    reg [1:0]   s_mem_cnt [0:3];
    reg [1:0]   s_sc_cnt [0:3];
    reg [7:0]   s_op_cnt [0:3];
    reg [7:0]   s_len [0:3];
    reg [11:0]        s_off [0:3];
    reg [GADDR_W-1:0] s_abase [0:3];
    reg [GADDR_W-1:0] s_bbase [0:3];
    reg [GADDR_W-1:0] s_obase [0:3];
    reg [15:0]  s_ctx [0:3];
    reg [63:0]  s_pat_id [0:3];
    reg [31:0]  s_sc0 [0:3];
    reg [31:0]  s_sc1 [0:3];
    reg [31:0]  s_sc2 [0:3];

    reg [7:0]   s_idx [0:3];
    reg [7:0]   s_wb_idx [0:3];
    reg [7:0]   s_out_cnt [0:3];
    reg [63:0]  s_seal [0:3];
    reg [31:0]  s_aval [0:3];
    reg [31:0]  s_bval [0:3];
    reg [31:0]  s_psum [0:3];
    reg         s_probed [0:3];
    reg         s_probed_all [0:3];
    reg         s_freeze_dish [0:3];
    reg [63:0]  s_bay_a_pat [0:3];
    reg [3:0]   s_g1_slot [0:3];
    reg [31:0]  s_g1_word [0:3];
    reg [31:0]  s_in0_buf [0:3][0:MAX_SLICE-1];
    reg [31:0]  s_in1_buf [0:3][0:MAX_SLICE-1];
    reg [31:0]  s_local_dish_buf [0:3][0:MAX_SLICE-1];
    reg         s_substep [0:3];
    reg         s_mem_wait [0:3];

    reg [1:0]   m_send_idx [0:3];
    reg [3:0]   m_done_mask [0:3];
    reg [31:0]  m_reduce_acc [0:3];
    reg [31:0]     m_rem_iters [0:3];
    reg [31:0]     m_wave_iters [0:3];
    reg            m_first_wave [0:3];
    reg [31:0]     m_cur_idx [0:3];
    reg [31:0]     m_limit_val [0:3];
    reg [3:0]      m_idx_reg [0:3];
    reg [3:0]      m_reduce_reg [0:3];
    reg [PC_W-1:0] m_loop_end_pc [0:3];
    reg [63:0]     m_bay_cfg [0:3];

    reg         rx_has_flit0 [0:3];
    reg [127:0] rx_flit0 [0:3];

    reg [7:0]   t_kit_runs [0:3];
    reg [7:0]   t_reheat_hits [0:3];
    wire [1:0]  t_dish_conf [0:3];

    wire [PC_W-1:0] start_pcs [0:3];
    assign start_pcs[0] = core_start_pc0;
    assign start_pcs[1] = core_start_pc1;
    assign start_pcs[2] = core_start_pc2;
    assign start_pcs[3] = core_start_pc3;

    // Narrow 4-bit/32-bit registered register read channel to central crystallizer
    wire [31:0] core_dbg_rdata [0:3];
    wire [3:0]  sh_crys_raddr;
    reg  [31:0] crys_reg_data_q;
    always @(posedge clk) begin
        if (!rst_n) crys_reg_data_q <= 32'd0;
        else        crys_reg_data_q <= core_dbg_rdata[crys_owner];
    end
    assign dbg_reg_data = core_dbg_rdata[dbg_core_sel];

    samber_c2_crystallizer #(.PC_W(PC_W), .BANK_W(BANK_W)) u_crys_center (
        .clk              (clk),
        .rst_n            (rst_n && !crys_flush),
        .enable           (sh_crys_en),
        .ret_valid        (sh_crys_ret_v),
        .ret_pc           (sh_crys_ret_pc),
        .ret_inst         (sh_crys_ret_inst),
        .ret_branch_taken (sh_crys_ret_bt),
        .ret_branch_target(sh_crys_ret_btgt),
        .reg_rd_addr      (sh_crys_raddr),
        .reg_rd_data      (crys_reg_data_q),
        .stall_stove      (sh_crys_stall),
        .crys_done        (sh_crys_done),
        .crys_ok          (sh_crys_ok),
        .crys_reject_code (sh_crys_rej),
        .crys_mode        (sh_crys_mode),
        .crys_pattern_id  (sh_crys_pat_id),
        .crys_bay_cfg     (sh_crys_bay_cfg),
        .crys_op_count    (sh_crys_op_cnt),
        .crys_loop_end_pc (sh_crys_end_pc),
        .crys_idx_reg     (sh_crys_idx_r),
        .crys_limit_reg   (sh_crys_lim_r),
        .crys_reduce_reg  (sh_crys_red_r),
        .crys_cur_idx     (sh_crys_cur_i),
        .crys_limit_val   (sh_crys_lim_v),
        .crys_rem_iters   (sh_crys_rem_i),
        .crys_mem_cnt     (sh_crys_mcnt),
        .crys_mem0_base   (sh_crys_m0b),
        .crys_mem1_base   (sh_crys_m1b),
        .crys_out_base    (sh_crys_ob),
        .crys_sc_cnt      (sh_crys_scnt),
        .crys_sc0         (sh_crys_s0),
        .crys_sc1         (sh_crys_s1),
        .crys_sc2         (sh_crys_s2)
    );

    wire [3:0]           wk_rem_req_v;
    wire [3:0]           wk_rem_req_we;
    wire [4*GADDR_W-1:0] wk_rem_addr_flat;
    wire [127:0]         wk_rem_wdata_flat;

    generate
        for (g = 0; g < 4; g = g + 1) begin : gen_cores
            localparam integer NEXT_CORE = (g == 0) ? 1 : (g == 1) ? 3 : (g == 3) ? 2 : 0;
            assign kitchen_runs_packed[g*8 +: 8] = t_kit_runs[g];
            assign reheat_hits_packed[g*8 +: 8]  = t_reheat_hits[g];
            assign dish_conf_packed[g*2 +: 2]    = t_dish_conf[g];

            assign master_prep_vec[g]                      = (cstate[g] == CS_MASTER_PREP) && m_first_wave[g] &&
                                                             !l3_rec_wr_busy && !rec_wr_busy_vec[g];
            assign hijack_commit_vec[g]                    = (cstate[g] == CS_HIJACK_COMMIT);
            assign master_pat_flat[g*64 +: 64]             = s_pat_id[g];
            assign master_cfg_flat[g*64 +: 64]             = m_bay_cfg[g];
            assign master_abase_flat[g*GADDR_W +: GADDR_W] = s_abase[g];
            assign master_lim_flat[g*GADDR_W +: GADDR_W]   = m_limit_val[g][GADDR_W-1:0];

            wire [PC_W-1:0] im_addr;
            wire [31:0]     im_rdata;
            samber_imem #(.DEPTH(IMEM_DEPTH), .ADDR_W(PC_W)) u_imem (
                .clk     (clk),
                .wr_en   (imem_we && (imem_wcore == g[1:0])),
                .wr_addr (imem_waddr),
                .wr_wdata(imem_wdata),
                .rd_addr (im_addr),
                .rd_data (im_rdata)
            );

            wire              st_loc_en, st_loc_we;
            wire [BANK_W-1:0] st_loc_addr;
            wire [31:0]       st_loc_wdata;
            wire [31:0]       dmem_a_rdata;

            wire              wk_loc_en, wk_loc_we;
            wire [BANK_W-1:0] wk_loc_addr;
            wire [31:0]       wk_loc_wdata;

            wire              stove_owns_a = (cstate[g] == CS_STOVE_RUN);
            wire              dmem_a_en    = stove_owns_a ? st_loc_en    : wk_loc_en;
            wire              dmem_a_we    = stove_owns_a ? st_loc_we    : wk_loc_we;
            wire [BANK_W-1:0] dmem_a_addr  = stove_owns_a ? st_loc_addr  : wk_loc_addr;
            wire [31:0]       dmem_a_wdata = stove_owns_a ? st_loc_wdata : wk_loc_wdata;

            samber_dmem #(.DEPTH(DMEM_DEPTH), .ADDR_W(BANK_W)) u_dmem (
                .clk    (clk),
                .a_en   (dmem_a_en),
                .a_we   (dmem_a_we),
                .a_addr (dmem_a_addr),
                .a_wdata(dmem_a_wdata),
                .a_rdata(dmem_a_rdata),
                .b_en   (bank_b_en[g]),
                .b_we   (bank_b_we[g]),
                .b_addr (bank_b_addr_flat[g*BANK_W +: BANK_W]),
                .b_wdata(bank_b_wdata_flat[g*32 +: 32]),
                .b_rdata(bank_b_rdata_flat[g*32 +: 32])
            );

            wire               st_rem_v, st_rem_we;
            wire [GADDR_W-1:0] st_rem_addr;
            wire [31:0]        st_rem_wdata;

            assign mem_req_valid[g]                          = stove_owns_a ? st_rem_v     : wk_rem_req_v[g];
            assign mem_req_we[g]                             = stove_owns_a ? st_rem_we    : wk_rem_req_we[g];
            assign mem_req_addr_flat[g*GADDR_W +: GADDR_W]   = stove_owns_a ? st_rem_addr  : wk_rem_addr_flat[g*GADDR_W +: GADDR_W];
            assign mem_req_wdata_flat[g*32 +: 32]            = stove_owns_a ? st_rem_wdata : wk_rem_wdata_flat[g*32 +: 32];

            wire        crys_stall;
            wire        stove_stall = crys_stall || (cstate[g] != CS_STOVE_RUN);
            wire        hijack_en   = (cstate[g] == CS_HIJACK_COMMIT);
            wire [3:0]  my_dbg_raddr = (sh_crys_stall && (crys_owner == g[1:0])) ? sh_crys_raddr : dbg_reg_addr;

            wire            ret_v, ret_bt;
            wire [PC_W-1:0] ret_pc, ret_btgt;
            wire [31:0]     ret_inst;

            samber_c1_stove #(.CORE_ID(g), .PC_W(PC_W), .BANK_W(BANK_W)) u_stove (
                .clk              (clk),
                .rst_n            (rst_n),
                .start_en         (core_start[g]),
                .start_pc         (start_pcs[g]),
                .stall_in         (stove_stall),
                .hijack_en        (hijack_en),
                .hijack_pc        (m_loop_end_pc[g]),
                .hijack_we0       (1'b1),
                .hijack_waddr0    (m_idx_reg[g]),
                .hijack_wdata0    (m_limit_val[g]),
                .hijack_we1       (s_mode[g]),
                .hijack_waddr1    (m_reduce_reg[g]),
                .hijack_wdata1    (m_reduce_acc[g]),
                .hijack_add1      (1'b1),
                .running          (core_running[g]),
                .halted           (core_halted[g]),
                .pc               (),
                .retired_count    (),
                .mem_err_flag     (),
                .imem_addr        (im_addr),
                .imem_rdata       (im_rdata),
                .loc_en           (st_loc_en),
                .loc_we           (st_loc_we),
                .loc_addr         (st_loc_addr),
                .loc_wdata        (st_loc_wdata),
                .loc_rdata        (dmem_a_rdata),
                .rem_req_valid    (st_rem_v),
                .rem_req_ready    (stove_owns_a && mem_req_ready[g]),
                .rem_req_we       (st_rem_we),
                .rem_req_addr     (st_rem_addr),
                .rem_req_wdata    (st_rem_wdata),
                .rem_resp_valid   (stove_owns_a && mem_resp_valid[g]),
                .rem_resp_rdata   (mem_resp_rdata_flat[g*32 +: 32]),
                .rem_resp_err     (mem_resp_err[g]),
                .ret_valid        (ret_v),
                .ret_pc           (ret_pc),
                .ret_inst         (ret_inst),
                .ret_branch_taken (ret_bt),
                .ret_branch_target(ret_btgt),
                .dbg_reg_addr     (my_dbg_raddr),
                .dbg_reg_data     (core_dbg_rdata[g])
            );

            // Export retirement tap to the single shared central Auto-Crystallizer
            assign core_ret_v[g]                       = ret_v;
            assign core_ret_pc_flat[g*PC_W +: PC_W]    = ret_pc;
            assign core_ret_inst_flat[g*32 +: 32]      = ret_inst;
            assign core_ret_bt[g]                      = ret_bt;
            assign core_ret_btgt_flat[g*PC_W +: PC_W]  = ret_btgt;
            assign core_in_stove_run[g]                = (cstate[g] == CS_STOVE_RUN);

            wire crys_is_mine = (crys_owner == g[1:0]);
            assign crys_stall = crys_is_mine && sh_crys_stall;
            wire   crys_done  = crys_is_mine && sh_crys_done;
            wire   crys_ok    = crys_is_mine && sh_crys_ok;

            // L1 Recipe Fridge (Brick 2 - BRAM-backed Filing Cabinet)
            wire        bcast_hit_me = hwy_bcast_valid && (hwy_bcast_ctx == s_ctx[g]) && (hwy_bcast_pat == s_pat_id[g]);
            wire        rec_wr_en    = (master_prep_vec[g] || (bcast_hit_me && (cstate[g] == CS_REC_HWY))) && !rec_wr_busy_vec[g];
            wire [15:0] rec_wr_ctx   = master_prep_vec[g] ? 16'h0001 : hwy_bcast_ctx;
            wire [63:0] rec_wr_tag   = master_prep_vec[g] ? s_pat_id[g] : hwy_bcast_pat;
            wire [63:0] rec_wr_data  = master_prep_vec[g] ? m_bay_cfg[g] : hwy_bcast_cfg;
            wire        rec_rd_en    = (cstate[g] == CS_REC_CHECK) && !(kit_bay_a_valid && (s_bay_a_pat[g] == s_pat_id[g])) && !rec_wr_busy_vec[g];
            wire        rec_rd_v, rec_rd_h;
            wire [63:0] rec_rd_d;
            wire [3:0]  rec_uc_un;

            samber_fridge_bram #(.ENTRIES(8), .TAG_W(64), .CTX_W(4), .DATA_W(64)) u_l1_rec (
                .clk       (clk),
                .rst_n     (rst_n),
                .wr_en     (rec_wr_en),
                .wr_ctx    (rec_wr_ctx[3:0]),
                .wr_tag    (rec_wr_tag),
                .wr_data   (rec_wr_data),
                .wr_busy   (rec_wr_busy_vec[g]),
                .rd_en     (rec_rd_en),
                .rd_ctx    (s_ctx[g][3:0]),
                .rd_tag    (s_pat_id[g]),
                .rd_valid  (rec_rd_v),
                .rd_hit    (rec_rd_h),
                .rd_data   (rec_rd_d),
                .used_count(rec_uc_un)
            );

            // L1 Dish Fridge (Brick 2 - BRAM-backed Filing Cabinet)
            wire [1:0]  thr_probe_mode;
            wire        dish_wr_en   = l3_dish_save_gnt[g];
            wire [43:0] dish_wr_data = {l3_buf_next_slot, s_len[g], s_psum[g]};
            wire        dish_rd_en   = (cstate[g] == CS_DISH_PROBE) && (thr_probe_mode != 2'd0) && !dish_wr_busy_vec[g];
            wire        dish_rd_v, dish_rd_h;
            wire [43:0] dish_rd_d;
            wire [3:0]  dish_uc_un;

            samber_fridge_bram #(.ENTRIES(8), .TAG_W(64), .CTX_W(4), .DATA_W(44)) u_l1_dish (
                .clk       (clk),
                .rst_n     (rst_n),
                .wr_en     (dish_wr_en),
                .wr_ctx    (s_ctx[g][3:0]),
                .wr_tag    (s_seal[g]),
                .wr_data   (dish_wr_data),
                .wr_busy   (dish_wr_busy_vec[g]),
                .rd_en     (dish_rd_en),
                .rd_ctx    (s_ctx[g][3:0]),
                .rd_tag    (s_seal[g]),
                .rd_valid  (dish_rd_v),
                .rd_hit    (dish_rd_h),
                .rd_data   (dish_rd_d),
                .used_count(dish_uc_un)
            );

            // C/2 Cold-Streak Throttle (Brick 3) — evaluates total work of the whole slice!
            wire [15:0] raw_slice_ops = s_len[g] * s_op_cnt[g];
            wire [7:0]  eff_slice_ops = (raw_slice_ops > 16'd255) ? 8'd255 : raw_slice_ops[7:0];
            wire        dish_probe_go = !dish_wr_busy_vec[g];
            wire        thr_req_v     = (cstate[g] == CS_DISH_PROBE) && dish_probe_go;
            wire        thr_bypass_un, thr_samp_un;
            wire        dish_wait_rdy = (cstate[g] == CS_DISH_WAIT) && (!s_probed[g] || dish_rd_v);
            wire        l3_wait_rdy   = (cstate[g] == CS_DISH_L3_WAIT) && l3_dish_rd_valid;
            wire        any_dish_hit_now = ((cstate[g] == CS_DISH_WAIT) && dish_rd_v && dish_rd_h) ||
                                           ((cstate[g] == CS_DISH_L3_WAIT) && l3_dish_rd_valid && l3_dish_rd_hit);
            wire       thr_fb_v  = (dish_wait_rdy && s_probed[g] && (dish_rd_h || !s_probed_all[g])) ||
                                   l3_wait_rdy;
            wire       thr_res_v = (dish_wait_rdy && (!s_probed[g] || dish_rd_h || !s_probed_all[g])) ||
                                   l3_wait_rdy;
            wire [1:0] thr_gear_sel;
            wire       thr_fr_un, thr_fd_en, thr_ov_un;
            wire [2:0] thr_cc_un;

            samber_c2_throttle #(.MIN_RECIPE_OPS(8), .MIN_FREEZE_OPS(16)) u_throttle (
                .clk             (clk),
                .rst_n           (rst_n),
                .req_valid       (thr_req_v),
                .req_is_pure     (1'b1),
                .req_op_count    (eff_slice_ops),
                .probe_mode      (thr_probe_mode),
                .dish_bypassed   (thr_bypass_un),
                .is_cold_sample  (thr_samp_un),
                .fb_valid        (thr_fb_v),
                .fb_hit          (any_dish_hit_now),
                .res_valid       (thr_res_v),
                .res_is_pure     (1'b1),
                .res_op_count    (eff_slice_ops),
                .res_fits_kitchen(1'b1),
                .res_recipe_known(1'b1),
                .res_dish_hit    (any_dish_hit_now),
                .gear_sel        (thr_gear_sel),
                .freeze_recipe_en(thr_fr_un),
                .freeze_dish_en  (thr_fd_en),
                .kitchen_overflow(thr_ov_un),
                .dish_conf       (t_dish_conf[g]),
                .cold_sample_cnt (thr_cc_un)
            );

            // C/1 Pre-Done Kitchen (Brick 4) — streams 1 chunk/cycle from local input buffers
            wire        kit_load_swap = ((cstate[g] == CS_REC_WAIT) && rec_rd_v && rec_rd_h) ||
                                        ((cstate[g] == CS_REC_HWY) && bcast_hit_me);
            wire [63:0] kit_cfg_in    = (cstate[g] == CS_REC_WAIT) ? rec_rd_d : hwy_bcast_cfg;
            wire        kit_bay_a_valid, kit_bay_b_valid_un;
            wire        kit_in_v      = (cstate[g] == CS_STREAM_LAUNCH) && (s_idx[g] < s_len[g]);
            wire [31:0] kit_in0_mux   = s_in0_buf[g][s_idx[g][SLICE_W-1:0]];
            wire [31:0] kit_in1_mux   = (s_mem_cnt[g] <= 2'd1) ? 32'd0 : s_in1_buf[g][s_idx[g][SLICE_W-1:0]];
            wire        kit_out_v, kit_busy;
            wire [31:0] kit_out_d;

            samber_c1_kitchen u_kitchen (
                .clk           (clk),
                .rst_n         (rst_n),
                .bay_b_load_en (kit_load_swap),
                .bay_b_load_cfg(kit_cfg_in),
                .bay_swap_en   (kit_load_swap),
                .bay_a_valid   (kit_bay_a_valid),
                .bay_b_valid   (kit_bay_b_valid_un),
                .in_valid      (kit_in_v),
                .in0           (kit_in0_mux),
                .in1           (kit_in1_mux),
                .sc0           (s_sc0[g]),
                .sc1           (s_sc1[g]),
                .sc2           (s_sc2[g]),
                .out_valid     (kit_out_v),
                .out_data      (kit_out_d),
                .busy          (kit_busy)
            );

            // Worker memory address computation
            wire [GADDR_W-1:0] seal_a_addr = s_abase[g] + {{(GADDR_W-12){1'b0}}, s_off[g]} + {{(GADDR_W-8){1'b0}}, s_idx[g]};
            wire [GADDR_W-1:0] seal_b_addr = s_bbase[g] + {{(GADDR_W-12){1'b0}}, s_off[g]} + {{(GADDR_W-8){1'b0}}, s_idx[g]};
            wire [GADDR_W-1:0] wr_out_addr = s_obase[g] + {{(GADDR_W-12){1'b0}}, s_off[g]} + {{(GADDR_W-8){1'b0}}, s_wb_idx[g]};

            wire               wk_is_rd_a  = (cstate[g] == CS_SEAL_RD && !s_substep[g]);
            wire               wk_is_rd_b  = (cstate[g] == CS_SEAL_RD &&  s_substep[g] && s_mem_cnt[g] > 2'd1);
            wire               wk_is_wr    = (cstate[g] == CS_WB_OUT) || (cstate[g] == CS_G1_COPY_WR);
            wire               wk_mem_req  = (wk_is_rd_a || wk_is_rd_b || wk_is_wr) && !s_mem_wait[g];
            wire [GADDR_W-1:0] wk_addr12   = wk_is_rd_a ? seal_a_addr :
                                             wk_is_rd_b ? seal_b_addr :
                                             wr_out_addr;
            wire               wk_is_local = (wk_addr12[GADDR_W-1:BANK_W] == g[1:0]);
            wire               seal_is_local = !s_substep[g] ? (seal_a_addr[GADDR_W-1:BANK_W] == g[1:0])
                                                             : (seal_b_addr[GADDR_W-1:BANK_W] == g[1:0]);
            wire [31:0]        wk_wdata32  = (cstate[g] == CS_G1_COPY_WR)
                                               ? s_g1_word[g]
                                               : s_local_dish_buf[g][s_wb_idx[g][SLICE_W-1:0]];
            assign l3_buf_rd_req[g] = (cstate[g] == CS_G1_COPY_RD);
            assign l3_buf_rd_addr_flat[g*(4+SLICE_W) +: (4+SLICE_W)] = {s_g1_slot[g], s_wb_idx[g][SLICE_W-1:0]};

            assign wk_loc_en    = wk_mem_req && wk_is_local;
            assign wk_loc_we    = wk_is_wr;
            assign wk_loc_addr  = wk_addr12[BANK_W-1:0];
            assign wk_loc_wdata = wk_wdata32;

            reg               wk_rem_pend_reg;
            reg               wk_rem_we_reg;
            reg [GADDR_W-1:0] wk_rem_addr_reg;
            reg [31:0]        wk_rem_wdata_reg;

            assign wk_rem_req_v[g]                        = wk_rem_pend_reg;
            assign wk_rem_req_we[g]                       = wk_rem_we_reg;
            assign wk_rem_addr_flat[g*GADDR_W +: GADDR_W] = wk_rem_addr_reg;
            assign wk_rem_wdata_flat[g*32 +: 32]          = wk_rem_wdata_reg;

            assign hwy_rec_req_v[g]                  = (cstate[g] == CS_REC_HWY);
            assign hwy_rec_req_ctx_flat[g*16 +: 16]  = s_ctx[g];
            assign hwy_rec_req_pat_flat[g*64 +: 64]  = s_pat_id[g];

            assign l3_dish_probe_req[g]               = (cstate[g] == CS_DISH_L3_REQ);
            assign l3_dish_probe_ctx_flat[g*16 +: 16] = s_ctx[g];
            assign l3_dish_probe_tag_flat[g*64 +: 64] = s_seal[g];

            assign l3_dish_save_req[g]                = (cstate[g] == CS_SAVE_DISH_REQ);
            assign l3_dish_save_ctx_flat[g*16 +: 16]  = s_ctx[g];
            assign l3_dish_save_tag_flat[g*64 +: 64]  = s_seal[g];
            assign l3_dish_save_sum_flat[g*32 +: 32]  = s_psum[g];
            assign l3_dish_save_len_flat[g*8 +: 8]    = s_len[g];
            assign l3_dish_save_word_flat[g*32 +: 32] = s_local_dish_buf[g][l3_copy_idx];

            assign hwy_ret_req[g]               = (cstate[g] == CS_RET_WAIT);
            assign hwy_ret_dest_flat[g*2 +: 2]  = master_origin[g];
            assign hwy_ret_sum_flat[g*32 +: 32] = s_psum[g];
            assign hwy_ret_seq_flat[g*2 +: 2]   = slice_seq[g];

            assign core_intake_ready[g] = (cstate[g] == CS_STOVE_RUN) && !is_master[g];

            wire [127:0] my_r_flit   = door_r_data_flat[g*128 +: 128];
            wire         my_r_for_me = door_r_valid[g] && (my_r_flit[125:124] == g[1:0]);
            wire         my_r_take   = my_r_for_me && core_intake_ready[g];

            wire [31:0] wave_n = (m_rem_iters[g] > WAVE_MAX[31:0]) ? WAVE_MAX[31:0] : m_rem_iters[g];
            wire [7:0]  q_len  = wave_n[9:2];
            wire [1:0]  q_rem  = wave_n[1:0];
            function [7:0] slice_len_of;
                input [1:0] w;
                input [7:0] q;
                input [1:0] r;
                begin
                    slice_len_of = q + (({1'b0, w} < {1'b0, r}) ? 8'd1 : 8'd0);
                end
            endfunction
            function [11:0] slice_off_of;
                input [1:0] w;
                input [7:0] q;
                input [1:0] r;
                integer k_i;
                reg [11:0] acc;
                begin
                    acc = 12'd0;
                    for (k_i = 0; k_i < 4; k_i = k_i + 1) begin
                        if (k_i[1:0] < w) begin
                            acc = acc + {4'd0, q} + ((k_i[1:0] < r) ? 12'd1 : 12'd0);
                        end
                    end
                    slice_off_of = acc;
                end
            endfunction

            wire [13:0] abase14 = {{(14-GADDR_W){1'b0}}, s_abase[g]};
            wire [13:0] bbase14 = {{(14-GADDR_W){1'b0}}, s_bbase[g]};
            wire [13:0] obase14 = {{(14-GADDR_W){1'b0}}, s_obase[g]};

            // Reset-free data buffer writes so Yosys infers RAM instead of FF arrays
            wire        in0_wr_en   = rst_n && (cstate[g] == CS_SEAL_WAIT) && !s_substep[g];
            wire [31:0] in0_wr_data = seal_is_local ? dmem_a_rdata : s_aval[g];
            wire        in1_wr_en   = rst_n && (cstate[g] == CS_SEAL_WAIT) &&
                                      (s_substep[g] || (s_mem_cnt[g] <= 2'd1));
            wire [31:0] in1_wr_data = s_substep[g] ? (seal_is_local ? dmem_a_rdata : s_bval[g]) : 32'd0;
            wire        ldish_wr_en = rst_n && kit_out_v &&
                                      ((cstate[g] == CS_STREAM_LAUNCH) || (cstate[g] == CS_DRAIN));

            always @(posedge clk) begin
                if (in0_wr_en)   s_in0_buf[g][s_idx[g][SLICE_W-1:0]]           <= in0_wr_data;
                if (in1_wr_en)   s_in1_buf[g][s_idx[g][SLICE_W-1:0]]           <= in1_wr_data;
                if (ldish_wr_en) s_local_dish_buf[g][s_out_cnt[g][SLICE_W-1:0]] <= kit_out_d;
            end

            reg [7:0]  tmp_len;
            reg [11:0] tmp_off;
            reg [1:0]  tgt_core;
            reg [1:0]  w_slot;

            always @(posedge clk) begin
                if (!rst_n) begin
                    cstate[g]        <= CS_STOVE_RUN;
                    is_master[g]     <= 1'b0;
                    master_origin[g] <= 2'd0;
                    slice_seq[g]     <= 2'd0;
                    s_mode[g]        <= 1'b0;
                    s_mem_cnt[g]     <= 2'd0;
                    s_sc_cnt[g]      <= 2'd0;
                    s_op_cnt[g]      <= 8'd0;
                    s_len[g]         <= 8'd0;
                    s_off[g]         <= 12'd0;
                    s_abase[g]       <= {GADDR_W{1'b0}};
                    s_bbase[g]       <= {GADDR_W{1'b0}};
                    s_obase[g]       <= {GADDR_W{1'b0}};
                    s_ctx[g]         <= 16'd0;
                    s_pat_id[g]      <= 64'd0;
                    s_sc0[g]         <= 32'd0;
                    s_sc1[g]         <= 32'd0;
                    s_sc2[g]         <= 32'd0;
                    s_idx[g]         <= 8'd0;
                    s_wb_idx[g]      <= 8'd0;
                    s_out_cnt[g]     <= 8'd0;
                    s_seal[g]        <= 64'd0;
                    s_aval[g]        <= 32'd0;
                    s_bval[g]        <= 32'd0;
                    s_psum[g]        <= 32'd0;
                    s_probed[g]      <= 1'b0;
                    s_probed_all[g]  <= 1'b0;
                    s_freeze_dish[g] <= 1'b0;
                    s_bay_a_pat[g]   <= 64'd0;
                    s_g1_slot[g]     <= 4'd0;
                    s_g1_word[g]     <= 32'd0;
                    s_substep[g]     <= 1'b0;
                    s_mem_wait[g]    <= 1'b0;
                    wk_rem_pend_reg  <= 1'b0;
                    wk_rem_we_reg    <= 1'b0;
                    wk_rem_addr_reg  <= {GADDR_W{1'b0}};
                    wk_rem_wdata_reg <= 32'd0;
                    m_send_idx[g]    <= 2'd0;
                    m_done_mask[g]   <= 4'd0;
                    m_reduce_acc[g]  <= 32'd0;
                    m_rem_iters[g]   <= 32'd0;
                    m_wave_iters[g]  <= 32'd0;
                    m_first_wave[g]  <= 1'b0;
                    m_cur_idx[g]     <= 32'd0;
                    m_limit_val[g]   <= 32'd0;
                    m_idx_reg[g]     <= 4'd0;
                    m_reduce_reg[g]  <= 4'd0;
                    m_loop_end_pc[g] <= {PC_W{1'b0}};
                    m_bay_cfg[g]     <= 64'd0;
                    rx_has_flit0[g]  <= 1'b0;
                    rx_flit0[g]      <= 128'd0;
                    t_kit_runs[g]    <= 8'd0;
                    t_reheat_hits[g] <= 8'd0;
                    loc_tx_valid[g]  <= 1'b0;
                    loc_tx_data_flat[g*128 +: 128] <= 128'd0;
                end else begin
                    if (loc_tx_valid[g] && door_local_ready[NEXT_CORE]) begin
                        loc_tx_valid[g] <= 1'b0;
                    end
                    if (wk_rem_pend_reg && !stove_owns_a && mem_req_ready[g]) begin
                        wk_rem_pend_reg <= 1'b0;
                    end

                    if (is_master[g] && hwy_ret_deliver[g]) begin
                        m_done_mask[g][hwy_ret_deliver_seq] <= 1'b1;
                        if (s_mode[g]) begin
                            m_reduce_acc[g] <= m_reduce_acc[g] + hwy_ret_deliver_sum;
                        end
                    end

                    case (cstate[g])
                        CS_STOVE_RUN: begin
                            if (crys_done && crys_ok) begin
                                is_master[g]     <= 1'b1;
                                master_origin[g] <= g[1:0];
                                slice_seq[g]     <= 2'd0;
                                s_mode[g]        <= sh_crys_mode;
                                s_mem_cnt[g]     <= sh_crys_mcnt;
                                s_sc_cnt[g]      <= sh_crys_scnt;
                                s_op_cnt[g]      <= sh_crys_op_cnt;
                                s_ctx[g]         <= 16'h0001;
                                s_pat_id[g]      <= sh_crys_pat_id;
                                s_abase[g]       <= sh_crys_m0b;
                                s_bbase[g]       <= sh_crys_m1b;
                                s_obase[g]       <= sh_crys_ob;
                                s_sc0[g]         <= sh_crys_s0;
                                s_sc1[g]         <= sh_crys_s1;
                                s_sc2[g]         <= sh_crys_s2;

                                m_rem_iters[g]   <= sh_crys_rem_i;
                                m_cur_idx[g]     <= sh_crys_cur_i;
                                m_limit_val[g]   <= sh_crys_lim_v;
                                m_idx_reg[g]     <= sh_crys_idx_r;
                                m_reduce_reg[g]  <= sh_crys_red_r;
                                m_loop_end_pc[g] <= sh_crys_end_pc;
                                m_bay_cfg[g]     <= sh_crys_bay_cfg;
                                m_done_mask[g]   <= 4'd0;
                                m_reduce_acc[g]  <= 32'd0;
                                m_first_wave[g]  <= 1'b1;
                                m_send_idx[g]    <= 2'd1;
                                cstate[g]        <= CS_MASTER_PREP;
                            end else if (my_r_take) begin
                                if (!rx_has_flit0[g]) begin
                                    rx_has_flit0[g] <= 1'b1;
                                    rx_flit0[g]     <= my_r_flit;
                                end else begin
                                    rx_has_flit0[g]  <= 1'b0;
                                    is_master[g]     <= 1'b0;
                                    master_origin[g] <= rx_flit0[g][127:126];
                                    slice_seq[g]     <= my_r_flit[113:112];
                                    s_pat_id[g]      <= rx_flit0[g][63:0];
                                    s_ctx[g]         <= 16'h0001;
                                    s_len[g]         <= rx_flit0[g][119:112];
                                    s_mode[g]        <= rx_flit0[g][111];
                                    s_mem_cnt[g]     <= rx_flit0[g][110:109];
                                    s_sc_cnt[g]      <= rx_flit0[g][108:107];
                                    s_op_cnt[g]      <= rx_flit0[g][106:99];
                                    s_off[g]         <= rx_flit0[g][98:87];
                                    s_bbase[g]       <= rx_flit0[g][64 +: GADDR_W];
                                    s_abase[g]       <= my_r_flit[98 +: GADDR_W];
                                    s_obase[g]       <= my_r_flit[84 +: GADDR_W];
                                    s_sc0[g]         <= my_r_flit[31:0];
                                    s_sc1[g]         <= my_r_flit[63:32];
                                    s_sc2[g]         <= {16'd0, my_r_flit[83:68]};

                                    s_idx[g]         <= 8'd0;
                                    s_substep[g]     <= 1'b0;
                                    s_mem_wait[g]    <= 1'b0;
                                    s_psum[g]        <= 32'd0;
                                    s_seal[g]        <= rx_flit0[g][63:0] ^
                                                        {my_r_flit[31:0], my_r_flit[63:32]} ^
                                                        {48'd0, my_r_flit[83:68]};
                                    cstate[g]        <= CS_SEAL_RD;
                                end
                            end
                        end

                        CS_MASTER_PREP: begin
                            if (!m_first_wave[g] || (!l3_rec_wr_busy && !rec_wr_busy_vec[g])) begin
                                m_wave_iters[g] <= wave_n;
                                m_done_mask[g]  <= 4'd0;
                                m_send_idx[g]   <= 2'd1;
                                s_len[g]        <= slice_len_of(2'd0, q_len, q_rem);
                                s_off[g]        <= m_cur_idx[g][11:0];
                                cstate[g]       <= CS_MASTER_SEND0;
                            end
                        end

                        CS_MASTER_SEND0: begin
                            if (!loc_tx_valid[g]) begin
                                w_slot   = m_send_idx[g];
                                tgt_core = (w_slot == 2'd1) ? next_ring(g[1:0]) :
                                           (w_slot == 2'd2) ? next_ring(next_ring(g[1:0])) :
                                                              next_ring(next_ring(next_ring(g[1:0])));
                                tmp_len  = slice_len_of(w_slot, q_len, q_rem);
                                tmp_off  = m_cur_idx[g][11:0] + slice_off_of(w_slot, q_len, q_rem);

                                loc_tx_valid[g] <= 1'b1;
                                loc_tx_data_flat[g*128 +: 128] <= {
                                    g[1:0],          // [127:126] origin
                                    tgt_core,        // [125:124] dest
                                    3'd0,            // [123:121] TASK_SPLIT
                                    1'b0,            // [120]     last=0
                                    tmp_len,         // [119:112] slice_len
                                    s_mode[g],       // [111]
                                    s_mem_cnt[g],    // [110:109]
                                    s_sc_cnt[g],     // [108:107]
                                    s_op_cnt[g],     // [106:99]
                                    tmp_off,         // [98:87]   slice_off (12b)
                                    9'd0,            // [86:78]
                                    bbase14,         // [77:64]   b_base (14b max)
                                    s_pat_id[g]      // [63:0]
                                };
                                cstate[g] <= CS_MASTER_SEND1;
                            end
                        end

                        CS_MASTER_SEND1: begin
                            if (!loc_tx_valid[g]) begin
                                w_slot   = m_send_idx[g];
                                tgt_core = (w_slot == 2'd1) ? next_ring(g[1:0]) :
                                           (w_slot == 2'd2) ? next_ring(next_ring(g[1:0])) :
                                                              next_ring(next_ring(next_ring(g[1:0])));
                                loc_tx_valid[g] <= 1'b1;
                                loc_tx_data_flat[g*128 +: 128] <= {
                                    g[1:0],          // [127:126]
                                    tgt_core,        // [125:124]
                                    3'd0,            // [123:121]
                                    1'b1,            // [120]
                                    6'd0, w_slot,    // [119:112]
                                    abase14,         // [111:98]  a_base (14b max)
                                    obase14,         // [97:84]   o_base (14b max)
                                    s_sc2[g][15:0],  // [83:68]
                                    4'd0,            // [67:64]
                                    s_sc1[g],        // [63:32]
                                    s_sc0[g]         // [31:0]
                                };
                                if (m_send_idx[g] == 2'd3) begin
                                    s_idx[g]      <= 8'd0;
                                    s_substep[g]  <= 1'b0;
                                    s_mem_wait[g] <= 1'b0;
                                    s_psum[g]     <= 32'd0;
                                    s_seal[g]     <= s_pat_id[g] ^ {s_sc0[g], s_sc1[g]} ^ {32'd0, s_sc2[g]};
                                    cstate[g]     <= CS_SEAL_RD;
                                end else begin
                                    m_send_idx[g] <= m_send_idx[g] + 2'd1;
                                    cstate[g]     <= CS_MASTER_SEND0;
                                end
                            end
                        end

                        CS_SEAL_RD: begin
                            if (wk_is_local) begin
                                s_mem_wait[g] <= 1'b0;
                                cstate[g]     <= CS_SEAL_WAIT;
                            end else if (!s_mem_wait[g]) begin
                                wk_rem_pend_reg  <= 1'b1;
                                wk_rem_we_reg    <= 1'b0;
                                wk_rem_addr_reg  <= wk_addr12;
                                wk_rem_wdata_reg <= 32'd0;
                                s_mem_wait[g]    <= 1'b1;
                            end else if (mem_resp_valid[g]) begin
                                s_mem_wait[g] <= 1'b0;
                                if (!s_substep[g]) s_aval[g] <= mem_resp_rdata_flat[g*32 +: 32];
                                else               s_bval[g] <= mem_resp_rdata_flat[g*32 +: 32];
                                cstate[g]     <= CS_SEAL_WAIT;
                            end
                        end

                        CS_SEAL_WAIT: begin
                            if (!s_substep[g]) begin
                                if (seal_is_local) begin
                                    s_aval[g] <= dmem_a_rdata;
                                end
                                if (s_mem_cnt[g] > 2'd1) begin
                                    s_substep[g] <= 1'b1;
                                    cstate[g]    <= CS_SEAL_RD;
                                end else begin
                                    s_bval[g] <= 32'd0;
                                    s_seal[g] <= {s_seal[g][56:0], s_seal[g][63:57]} ^
                                                 {32'd0, seal_is_local ? dmem_a_rdata : s_aval[g]};
                                    if ((s_idx[g] + 8'd1) >= s_len[g]) cstate[g] <= CS_DISH_PROBE;
                                    else begin
                                        s_idx[g]  <= s_idx[g] + 8'd1;
                                        cstate[g] <= CS_SEAL_RD;
                                    end
                                end
                            end else begin
                                if (seal_is_local) begin
                                    s_bval[g] <= dmem_a_rdata;
                                end
                                s_seal[g] <= {s_seal[g][56:0], s_seal[g][63:57]} ^
                                             {seal_is_local ? dmem_a_rdata : s_bval[g], s_aval[g]};
                                s_substep[g] <= 1'b0;
                                if ((s_idx[g] + 8'd1) >= s_len[g]) cstate[g] <= CS_DISH_PROBE;
                                else begin
                                    s_idx[g]  <= s_idx[g] + 8'd1;
                                    cstate[g] <= CS_SEAL_RD;
                                end
                            end
                        end

                        CS_DISH_PROBE: begin
                            if (dish_probe_go) begin
                                s_probed[g]     <= (thr_probe_mode != 2'd0);
                                s_probed_all[g] <= (thr_probe_mode == 2'd2);
                                cstate[g]       <= CS_DISH_WAIT;
                            end
                        end

                        CS_DISH_WAIT: begin
                            if (dish_wait_rdy) begin
                                if (!s_probed[g] || dish_rd_h || !s_probed_all[g]) begin
                                    s_freeze_dish[g] <= thr_fd_en;
                                    if (thr_gear_sel == 2'd1) begin
                                        t_reheat_hits[g] <= t_reheat_hits[g] + 8'd1;
                                        s_psum[g]        <= dish_rd_d[31:0];
                                        s_g1_slot[g]     <= dish_rd_d[43:40];
                                        s_wb_idx[g]      <= 8'd0;
                                        s_mem_wait[g]    <= 1'b0;
                                        cstate[g]        <= s_mode[g] ? (is_master[g] ? CS_MASTER_WAIT : CS_RET_WAIT)
                                                                      : CS_G1_COPY_RD;
                                    end else begin
                                        cstate[g] <= CS_REC_CHECK;
                                    end
                                end else begin
                                    cstate[g] <= CS_DISH_L3_REQ;
                                end
                            end
                        end

                        CS_DISH_L3_REQ: begin
                            if (l3_dish_probe_gnt[g]) begin
                                cstate[g] <= CS_DISH_L3_WAIT;
                            end
                        end

                        CS_DISH_L3_WAIT: begin
                            if (l3_dish_rd_valid) begin
                                s_freeze_dish[g] <= thr_fd_en;
                                if (thr_gear_sel == 2'd1) begin
                                    t_reheat_hits[g] <= t_reheat_hits[g] + 8'd1;
                                    s_psum[g]        <= l3_dish_rd_data[31:0];
                                    s_g1_slot[g]     <= l3_dish_rd_data[43:40];
                                    s_wb_idx[g]      <= 8'd0;
                                    s_mem_wait[g]    <= 1'b0;
                                    cstate[g]        <= s_mode[g] ? (is_master[g] ? CS_MASTER_WAIT : CS_RET_WAIT)
                                                                  : CS_G1_COPY_RD;
                                end else begin
                                    cstate[g] <= CS_REC_CHECK;
                                end
                            end
                        end

                        CS_G1_COPY_RD: begin
                            if (l3_buf_rd_gnt[g]) begin
                                cstate[g] <= CS_G1_COPY_RD_WAIT;
                            end
                        end

                        CS_G1_COPY_RD_WAIT: begin
                            s_g1_word[g] <= l3_buf_rdata;
                            cstate[g]    <= CS_G1_COPY_WR;
                        end

                        CS_G1_COPY_WR: begin
                            if (wk_is_local) begin
                                if ((s_wb_idx[g] + 8'd1) >= s_len[g]) begin
                                    cstate[g] <= is_master[g] ? CS_MASTER_WAIT : CS_RET_WAIT;
                                end else begin
                                    s_wb_idx[g] <= s_wb_idx[g] + 8'd1;
                                    cstate[g]   <= CS_G1_COPY_RD;
                                end
                            end else if (!s_mem_wait[g]) begin
                                wk_rem_pend_reg  <= 1'b1;
                                wk_rem_we_reg    <= 1'b1;
                                wk_rem_addr_reg  <= wk_addr12;
                                wk_rem_wdata_reg <= wk_wdata32;
                                s_mem_wait[g]    <= 1'b1;
                            end else if (mem_resp_valid[g]) begin
                                s_mem_wait[g] <= 1'b0;
                                if ((s_wb_idx[g] + 8'd1) >= s_len[g]) begin
                                    cstate[g] <= is_master[g] ? CS_MASTER_WAIT : CS_RET_WAIT;
                                end else begin
                                    s_wb_idx[g] <= s_wb_idx[g] + 8'd1;
                                    cstate[g]   <= CS_G1_COPY_RD;
                                end
                            end
                        end

                        CS_REC_CHECK: begin
                            s_idx[g]      <= 8'd0;
                            s_wb_idx[g]   <= 8'd0;
                            s_out_cnt[g]  <= 8'd0;
                            s_mem_wait[g] <= 1'b0;
                            if (kit_bay_a_valid && (s_bay_a_pat[g] == s_pat_id[g])) begin
                                cstate[g] <= CS_STREAM_LAUNCH;
                            end else if (!rec_wr_busy_vec[g]) begin
                                cstate[g] <= CS_REC_WAIT;
                            end
                        end

                        CS_REC_WAIT: begin
                            if (rec_rd_v) begin
                                if (rec_rd_h) begin
                                    s_bay_a_pat[g] <= s_pat_id[g];
                                    cstate[g]      <= CS_STREAM_LAUNCH;
                                end else begin
                                    cstate[g]      <= CS_REC_HWY;
                                end
                            end
                        end

                        CS_REC_HWY: begin
                            if (bcast_hit_me) begin
                                s_bay_a_pat[g] <= s_pat_id[g];
                                cstate[g]      <= CS_STREAM_LAUNCH;
                            end
                        end

                        // 1 chunk/cycle streaming directly from buffered inputs (no second SRAM read)
                        CS_STREAM_LAUNCH: begin
                            if (kit_out_v) begin
                                s_psum[g]    <= s_psum[g] + kit_out_d;
                                s_out_cnt[g] <= s_out_cnt[g] + 8'd1;
                            end
                            if ((s_idx[g] + 8'd1) >= s_len[g]) begin
                                cstate[g] <= CS_DRAIN;
                            end else begin
                                s_idx[g] <= s_idx[g] + 8'd1;
                            end
                        end

                        CS_DRAIN: begin
                            if (kit_out_v) begin
                                s_psum[g]    <= s_psum[g] + kit_out_d;
                                s_out_cnt[g] <= s_out_cnt[g] + 8'd1;
                            end
                            if (!kit_busy && !kit_out_v) begin
                                t_kit_runs[g] <= t_kit_runs[g] + 8'd1;
                                s_wb_idx[g]   <= 8'd0;
                                s_mem_wait[g] <= 1'b0;
                                if (!s_mode[g]) begin
                                    cstate[g] <= CS_WB_OUT;
                                end else if (s_freeze_dish[g]) begin
                                    cstate[g] <= CS_SAVE_DISH_REQ;
                                end else begin
                                    cstate[g] <= is_master[g] ? CS_MASTER_WAIT : CS_RET_WAIT;
                                end
                            end
                        end

                        CS_WB_OUT: begin
                            if (wk_is_local) begin
                                if ((s_wb_idx[g] + 8'd1) >= s_len[g]) begin
                                    cstate[g] <= s_freeze_dish[g]
                                                   ? CS_SAVE_DISH_REQ
                                                   : (is_master[g] ? CS_MASTER_WAIT : CS_RET_WAIT);
                                end else begin
                                    s_wb_idx[g] <= s_wb_idx[g] + 8'd1;
                                end
                            end else if (!s_mem_wait[g]) begin
                                wk_rem_pend_reg  <= 1'b1;
                                wk_rem_we_reg    <= 1'b1;
                                wk_rem_addr_reg  <= wk_addr12;
                                wk_rem_wdata_reg <= wk_wdata32;
                                s_mem_wait[g]    <= 1'b1;
                            end else if (mem_resp_valid[g]) begin
                                s_mem_wait[g] <= 1'b0;
                                if ((s_wb_idx[g] + 8'd1) >= s_len[g]) begin
                                    cstate[g] <= s_freeze_dish[g]
                                                   ? CS_SAVE_DISH_REQ
                                                   : (is_master[g] ? CS_MASTER_WAIT : CS_RET_WAIT);
                                end else begin
                                    s_wb_idx[g] <= s_wb_idx[g] + 8'd1;
                                end
                            end
                        end

                        CS_SAVE_DISH_REQ: begin
                            if (l3_dish_save_done[g]) begin
                                cstate[g] <= is_master[g] ? CS_MASTER_WAIT : CS_RET_WAIT;
                            end
                        end

                        CS_RET_WAIT: begin
                            if (hwy_ret_ack[g]) begin
                                cstate[g] <= CS_STOVE_RUN;
                            end
                        end

                        CS_MASTER_WAIT: begin
                            if (m_done_mask[g][3:1] == 3'b111) begin
                                if (s_mode[g]) m_reduce_acc[g] <= m_reduce_acc[g] + s_psum[g];
                                if (m_rem_iters[g] > m_wave_iters[g]) begin
                                    m_rem_iters[g]  <= m_rem_iters[g] - m_wave_iters[g];
                                    m_cur_idx[g]    <= m_cur_idx[g] + m_wave_iters[g];
                                    m_first_wave[g] <= 1'b0;
                                    cstate[g]       <= CS_MASTER_PREP;
                                end else begin
                                    cstate[g] <= CS_HIJACK_COMMIT;
                                end
                            end
                        end

                        CS_HIJACK_COMMIT: begin
                            is_master[g] <= 1'b0;
                            cstate[g]    <= CS_STOVE_RUN;
                        end

                        default: cstate[g] <= CS_STOVE_RUN;
                    endcase
                end
            end
        end
    endgenerate

    // =========================================================================
    // 5. Cluster Arbiters (Zero unpacked arrays inside @* -> zero Icarus warnings!)
    // =========================================================================
    reg [1:0]  bcast_rr;
    reg [1:0]  l3_probe_rr;
    reg [1:0]  ret_rr;
    reg        bcast_wait_l3;
    reg [15:0] bcast_pend_ctx;
    reg [63:0] bcast_pend_pat;

    reg [1:0]  cand_c;
    integer    ai;
    reg        found_req;

    always @(*) begin
        l3_rec_wr_en   = 1'b0;
        l3_rec_wr_ctx  = 16'd0;
        l3_rec_wr_tag  = 64'd0;
        l3_rec_wr_data = 64'd0;
        l3_rec_rd_en   = 1'b0;
        l3_rec_rd_ctx  = 16'd0;
        l3_rec_rd_tag  = 64'd0;

        for (ai = 0; ai < 4; ai = ai + 1) begin
            if (master_prep_vec[ai]) begin
                l3_rec_wr_en   = 1'b1;
                l3_rec_wr_ctx  = 16'h0001;
                l3_rec_wr_tag  = master_pat_flat[ai*64 +: 64];
                l3_rec_wr_data = master_cfg_flat[ai*64 +: 64];
            end
        end

        found_req = 1'b0;
        for (ai = 0; ai < 4; ai = ai + 1) begin
            cand_c = bcast_rr + ai[1:0];
            if (!found_req && !l3_rec_wr_en && !l3_rec_wr_busy && !bcast_wait_l3 && hwy_rec_req_v[cand_c]) begin
                found_req     = 1'b1;
                l3_rec_rd_en  = 1'b1;
                l3_rec_rd_ctx = hwy_rec_req_ctx_flat[cand_c*16 +: 16];
                l3_rec_rd_tag = hwy_rec_req_pat_flat[cand_c*64 +: 64];
            end
        end

        l3_dish_wr_en    = 1'b0;
        l3_dish_wr_ctx   = 16'd0;
        l3_dish_wr_tag   = 64'd0;
        l3_dish_wr_data  = 44'd0;
        l3_dish_save_gnt = 4'b0000;
        found_req = 1'b0;
        for (ai = 0; ai < 4; ai = ai + 1) begin
            if (!found_req && !l3_copy_busy && !l3_dish_wr_busy && !dish_wr_busy_vec[ai] && l3_dish_save_req[ai] && !l3_dish_save_done[ai]) begin
                found_req            = 1'b1;
                l3_dish_save_gnt[ai] = 1'b1;
                l3_dish_wr_en        = 1'b1;
                l3_dish_wr_ctx       = l3_dish_save_ctx_flat[ai*16 +: 16];
                l3_dish_wr_tag       = l3_dish_save_tag_flat[ai*64 +: 64];
                l3_dish_wr_data      = {l3_buf_next_slot,
                                        l3_dish_save_len_flat[ai*8 +: 8],
                                        l3_dish_save_sum_flat[ai*32 +: 32]};
            end
        end

        l3_dish_rd_en     = 1'b0;
        l3_dish_rd_ctx    = 16'd0;
        l3_dish_rd_tag    = 64'd0;
        l3_dish_probe_gnt = 4'b0000;
        found_req = 1'b0;
        for (ai = 0; ai < 4; ai = ai + 1) begin
            cand_c = l3_probe_rr + ai[1:0];
            if (!found_req && !l3_dish_wr_en && !l3_dish_wr_busy && l3_dish_probe_req[cand_c]) begin
                found_req                 = 1'b1;
                l3_dish_probe_gnt[cand_c] = 1'b1;
                l3_dish_rd_en             = 1'b1;
                l3_dish_rd_ctx            = l3_dish_probe_ctx_flat[cand_c*16 +: 16];
                l3_dish_rd_tag            = l3_dish_probe_tag_flat[cand_c*64 +: 64];
            end
        end
        // Single-port round-robin read arbiter for shared L3 dish buffer (1R1W BRAM)
        l3_buf_rd_en  = 1'b0;
        l3_buf_rd_gnt = 4'b0000;
        l3_buf_raddr  = {(4+SLICE_W){1'b0}};
        found_req = 1'b0;
        for (ai = 0; ai < 4; ai = ai + 1) begin
            cand_c = l3_buf_rd_rr + ai[1:0];
            if (!found_req && l3_buf_rd_req[cand_c]) begin
                found_req             = 1'b1;
                l3_buf_rd_gnt[cand_c] = 1'b1;
                l3_buf_rd_en          = 1'b1;
                l3_buf_raddr          = l3_buf_rd_addr_flat[cand_c*(4+SLICE_W) +: (4+SLICE_W)];
            end
        end

        // Shared central crystallizer owner arbitration & synchronous flush
        crys_next_owner = crys_owner;
        crys_flush      = 1'b0;
        if (!sh_crys_stall) begin
            if (core_start != 4'b0000) begin
                crys_flush = 1'b1;
                if (core_start[0])      crys_next_owner = 2'd0;
                else if (core_start[1]) crys_next_owner = 2'd1;
                else if (core_start[2]) crys_next_owner = 2'd2;
                else                    crys_next_owner = 2'd3;
            end else if (!(core_running[crys_owner] && core_in_stove_run[crys_owner])) begin
                found_req = 1'b0;
                for (ai = 1; ai < 4; ai = ai + 1) begin
                    cand_c = crys_owner + ai[1:0];
                    if (!found_req && core_running[cand_c] && core_in_stove_run[cand_c]) begin
                        found_req       = 1'b1;
                        crys_next_owner = cand_c;
                        crys_flush      = 1'b1;
                    end
                end
            end
        end
    end

    // Reset-free 1R1W synchronous L3 dish buffer so Yosys infers DP16KD/PDPW16KD BRAM
    always @(posedge clk) begin
        if (rst_n && l3_copy_busy) begin
            l3_dish_buf[{l3_copy_slot, l3_copy_idx}] <= l3_dish_save_word_flat[l3_copy_owner*32 +: 32];
        end
        l3_buf_rdata <= l3_dish_buf[l3_buf_raddr];
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            crys_owner          <= 2'd0;
            bcast_rr            <= 2'd0;
            l3_probe_rr         <= 2'd0;
            l3_buf_rd_rr        <= 2'd0;
            ret_rr              <= 2'd0;
            bcast_wait_l3       <= 1'b0;
            bcast_pend_ctx      <= 16'd0;
            bcast_pend_pat      <= 64'd0;
            hwy_bcast_valid     <= 1'b0;
            hwy_bcast_ctx       <= 16'd0;
            hwy_bcast_pat       <= 64'd0;
            hwy_bcast_cfg       <= 64'd0;
            l3_buf_next_slot    <= 4'd0;
            l3_copy_busy        <= 1'b0;
            l3_copy_owner       <= 2'd0;
            l3_copy_slot        <= 4'd0;
            l3_copy_len         <= 8'd0;
            l3_copy_idx         <= {SLICE_W{1'b0}};
            l3_dish_save_done   <= 4'b0000;
            hwy_ret_ack         <= 4'b0000;
            hwy_ret_deliver     <= 4'b0000;
            hwy_ret_deliver_sum <= 32'd0;
            hwy_ret_deliver_seq <= 2'd0;
            lock_en             <= 1'b0;
            lock_owner          <= 2'd0;
            lock_lo             <= {GADDR_W{1'b0}};
            lock_hi             <= {GADDR_W{1'b0}};
            crys_ok_count       <= 8'd0;
            crys_rej_count      <= 8'd0;
            last_reject_code    <= 3'd0;
            last_pattern_id     <= 64'd0;
            hwy_bcast_count     <= 8'd0;
            ring_hop_count      <= 8'd0;
            direct_ret_count    <= 8'd0;
        end else begin
            crys_owner        <= crys_next_owner;
            hwy_bcast_valid   <= 1'b0;
            hwy_ret_ack       <= 4'b0000;
            hwy_ret_deliver   <= 4'b0000;
            l3_dish_save_done <= 4'b0000;

            if (bcast_wait_l3) begin
                if (l3_rec_rd_valid) begin
                    bcast_wait_l3 <= 1'b0;
                    if (l3_rec_rd_hit) begin
                        hwy_bcast_valid <= 1'b1;
                        hwy_bcast_ctx   <= bcast_pend_ctx;
                        hwy_bcast_pat   <= bcast_pend_pat;
                        hwy_bcast_cfg   <= l3_rec_rd_data;
                        hwy_bcast_count <= hwy_bcast_count + 8'd1;
                    end
                end
            end else if (l3_rec_rd_en) begin
                bcast_wait_l3  <= 1'b1;
                bcast_pend_ctx <= l3_rec_rd_ctx;
                bcast_pend_pat <= l3_rec_rd_tag;
                bcast_rr       <= bcast_rr + 2'd1;
            end

            if (l3_dish_rd_en) l3_probe_rr <= l3_probe_rr + 2'd1;
            if (l3_buf_rd_en)  l3_buf_rd_rr <= l3_buf_rd_rr + 2'd1;

            // Single-writer serialized copy into L3 Dish Buffer
            if (l3_copy_busy) begin
                if ({{(8-SLICE_W){1'b0}}, l3_copy_idx} + 8'd1 >= l3_copy_len) begin
                    l3_copy_busy                   <= 1'b0;
                    l3_dish_save_done[l3_copy_owner] <= 1'b1;
                end else begin
                    l3_copy_idx <= l3_copy_idx + {{(SLICE_W-1){1'b0}}, 1'b1};
                end
            end else if (l3_dish_wr_en) begin
                for (ai = 0; ai < 4; ai = ai + 1) begin
                    if (l3_dish_save_gnt[ai]) begin
                        l3_copy_busy     <= 1'b1;
                        l3_copy_owner    <= ai[1:0];
                        l3_copy_slot     <= l3_buf_next_slot;
                        l3_copy_len      <= l3_dish_save_len_flat[ai*8 +: 8];
                        l3_copy_idx      <= {SLICE_W{1'b0}};
                        l3_buf_next_slot <= l3_buf_next_slot + 4'd1;
                    end
                end
            end

            // Direct Info Highway Return Bus (guard !hwy_ret_ack so 1-cycle exit never double-delivers)
            found_req = 1'b0;
            for (ai = 0; ai < 4; ai = ai + 1) begin
                cand_c = ret_rr + ai[1:0];
                if (!found_req && hwy_ret_req[cand_c] && !hwy_ret_ack[cand_c]) begin
                    found_req           = 1'b1;
                    ret_rr              <= cand_c + 2'd1;
                    hwy_ret_ack[cand_c] <= 1'b1;
                    hwy_ret_deliver[hwy_ret_dest_flat[cand_c*2 +: 2]] <= 1'b1;
                    hwy_ret_deliver_sum <= hwy_ret_sum_flat[cand_c*32 +: 32];
                    hwy_ret_deliver_seq <= hwy_ret_seq_flat[cand_c*2 +: 2];
                    direct_ret_count    <= direct_ret_count + 8'd1;
                end
            end

            for (ai = 0; ai < 4; ai = ai + 1) begin
                if (door_r_valid[ai] && door_r_ready[ai]) begin
                    ring_hop_count <= ring_hop_count + 8'd1;
                end
                if (master_prep_vec[ai]) begin
                    crys_ok_count   <= crys_ok_count + 8'd1;
                    last_pattern_id <= master_pat_flat[ai*64 +: 64];
                    lock_en         <= 1'b1;
                    lock_owner      <= ai[1:0];
                    lock_lo         <= master_abase_flat[ai*GADDR_W +: GADDR_W];
                    lock_hi         <= master_abase_flat[ai*GADDR_W +: GADDR_W] + master_lim_flat[ai*GADDR_W +: GADDR_W];
                end
                if (hijack_commit_vec[ai]) begin
                    lock_en <= 1'b0;
                end
            end
            if (sh_crys_done && !sh_crys_ok) begin
                crys_rej_count   <= crys_rej_count + 8'd1;
                last_reject_code <= sh_crys_rej;
            end
        end
    end

endmodule
