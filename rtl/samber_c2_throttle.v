`timescale 1ns/1ps

// SAMBER v0.3 Brick 3: C/2 Cold-Streak Throttle & Gear 1/2/3 Picker
//
// Controls Amber Piece Seal probing, tracks recent dish-hit confidence with a
// 2-bit saturating counter (0=Cold, 1=Cool, 2=Warm at reset, 3=Hot), and picks
// the execution gear and freeze-enable signals for C/2 (Contract s1, s5, s7):
//   - Stage A (combinational): plans dish-probe depth (NONE / L1_ONLY / ALL)
//     for pure requests meeting MIN_FREEZE_OPS; in Cold state, bypasses probes
//     except for a 1-in-8 L1 re-warm sample when cold_sample_cnt == 7.
//   - Stage B (sequential): updates dish_conf on actual probe feedback and
//     advances cold_sample_cnt on cold dish-eligible requests (resetting to 0
//     with priority on any fb_valid && fb_hit).
//   - Stage C (combinational): selects Gear 1 (reheat), Gear 2 (kitchen),
//     Gear 3 (stove), or IDLE, plus recipe/dish freeze enables and overflow.

module samber_c2_throttle #(
    parameter integer MIN_RECIPE_OPS = 8,
    parameter integer MIN_FREEZE_OPS = 16
) (
    input  wire       clk,
    input  wire       rst_n,

    // Stage A: Dish-probe planning (combinational from current throttle state)
    input  wire       req_valid,
    input  wire       req_is_pure,
    input  wire [7:0] req_op_count,
    output wire [1:0] probe_mode,       // 0=NONE, 1=L1_ONLY, 2=ALL (L1->Hwy->L3)
    output wire       dish_bypassed,    // 1 when cold throttle skipped a dish-eligible probe
    output wire       is_cold_sample,   // 1 on the 1-in-8 L1 re-warm sample in cold state

    // Stage B: Dish-probe feedback (updates 2-bit throttle on posedge clk)
    input  wire       fb_valid,         // pulse ONLY when a dish probe actually ran
    input  wire       fb_hit,           // 1=Amber Seal hit, 0=miss

    // Stage C: Gear selection & freeze policy (combinational)
    input  wire       res_valid,
    input  wire       res_is_pure,
    input  wire [7:0] res_op_count,
    input  wire       res_fits_kitchen, // 1 if <= 6 slots & <= 3 stages
    input  wire       res_recipe_known, // 1 if Pattern ID found (L1/Hwy/L3)
    input  wire       res_dish_hit,     // 1 if Amber Piece Seal hit
    output wire [1:0] gear_sel,         // 0=IDLE, 1=G1_REHEAT, 2=G2_KITCHEN, 3=G3_STOVE
    output wire       freeze_recipe_en, // 1 -> s/s should store newly learned recipe
    output wire       freeze_dish_en,   // 1 -> s/s should store newly cooked Amber Seal
    output wire       kitchen_overflow, // 1 -> pure >=MIN_RECIPE_OPS task couldn't fit kitchen (G3 fallback)

    // Telemetry / State
    output reg  [1:0] dish_conf,        // 0=Cold, 1=Cool, 2=Warm (reset), 3=Hot
    output reg  [2:0] cold_sample_cnt   // 0..7; samples L1 when == 7 in cold state
);

    localparam [31:0] MIN_REC_U32    = MIN_RECIPE_OPS;
    localparam [31:0] MIN_FRZ_U32    = MIN_FREEZE_OPS;
    localparam [7:0]  MIN_REC_U8     = MIN_REC_U32[7:0];
    localparam [7:0]  MIN_FRZ_U8     = MIN_FRZ_U32[7:0];

    localparam [1:0]  PROBE_NONE     = 2'd0;
    localparam [1:0]  PROBE_L1_ONLY  = 2'd1;
    localparam [1:0]  PROBE_ALL      = 2'd2;

    localparam [1:0]  GEAR_IDLE      = 2'd0;
    localparam [1:0]  GEAR_1_REHEAT  = 2'd1;
    localparam [1:0]  GEAR_2_KITCHEN = 2'd2;
    localparam [1:0]  GEAR_3_STOVE   = 2'd3;

    localparam [1:0]  CONF_COLD      = 2'd0;
    localparam [1:0]  CONF_COOL      = 2'd1;
    localparam [1:0]  CONF_WARM      = 2'd2;
    localparam [1:0]  CONF_HOT       = 2'd3;

    wire req_dish_eligible;
    wire is_cold_state;
    wire is_sample_slot;
    wire take_g1;
    wire take_g2;
    wire take_g3;

    // Stage A: Dish-probe planning (combinational)
    assign req_dish_eligible = req_valid && req_is_pure && (req_op_count >= MIN_FRZ_U8);
    assign is_cold_state     = (dish_conf == CONF_COLD);
    assign is_sample_slot    = (cold_sample_cnt == 3'd7);

    assign probe_mode = !req_dish_eligible       ? PROBE_NONE    :
                        (dish_conf >= CONF_WARM) ? PROBE_ALL     :
                        (dish_conf == CONF_COOL) ? PROBE_L1_ONLY :
                        is_sample_slot           ? PROBE_L1_ONLY :
                                                   PROBE_NONE;

    assign dish_bypassed  = req_dish_eligible && is_cold_state && !is_sample_slot;
    assign is_cold_sample = req_dish_eligible && is_cold_state && is_sample_slot;

    // Stage B: Dish-probe feedback & cold-sample phase (sequential)
    always @(posedge clk) begin
        if (!rst_n) begin
            dish_conf       <= CONF_WARM;
            cold_sample_cnt <= 3'd0;
        end else begin
            if (fb_valid) begin
                if (fb_hit) begin
                    dish_conf <= (dish_conf == CONF_HOT)  ? CONF_HOT  : (dish_conf + 2'd1);
                end else begin
                    dish_conf <= (dish_conf == CONF_COLD) ? CONF_COLD : (dish_conf - 2'd1);
                end
            end

            if (fb_valid && fb_hit) begin
                cold_sample_cnt <= 3'd0;
            end else if (req_dish_eligible && is_cold_state) begin
                cold_sample_cnt <= cold_sample_cnt + 3'd1;
            end
        end
    end

    // Stage C: Gear selection & freeze policy (combinational)
    assign take_g1 = res_valid && res_is_pure && (res_op_count >= MIN_FRZ_U8) && res_dish_hit;
    assign take_g2 = res_valid && !take_g1 && res_is_pure && (res_op_count >= MIN_REC_U8) && res_fits_kitchen && res_recipe_known;
    assign take_g3 = res_valid && !take_g1 && !take_g2;

    assign gear_sel = take_g1 ? GEAR_1_REHEAT  :
                      take_g2 ? GEAR_2_KITCHEN :
                      take_g3 ? GEAR_3_STOVE   :
                                GEAR_IDLE;

    assign freeze_recipe_en = take_g3 && res_is_pure && (res_op_count >= MIN_REC_U8) && res_fits_kitchen && !res_recipe_known;
    assign freeze_dish_en   = (take_g2 || take_g3) && res_is_pure && (res_op_count >= MIN_FRZ_U8);
    assign kitchen_overflow = take_g3 && res_is_pure && (res_op_count >= MIN_REC_U8) && !res_fits_kitchen;

endmodule
