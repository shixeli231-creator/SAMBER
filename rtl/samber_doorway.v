`timescale 1ns/1ps

// SAMBER v0.3 Brick 1: s/s -> R Doorway
//
// Cross-core valid/ready boundary on the 4-core clockwise ring
// (Core 0 -> 1 -> 3 -> 2 -> 0); every link crosses Sender.s/s ===> Receiver.R.
// Receiver R buffers up to 2 flits, ring transit takes strict priority over
// local injection, and upstream ready uses only registered occupancy (count < 2)
// so no combinational r_ready -> ss_*_ready loop forms around the ring.
//
// Opaque 128-bit Dual-Rail Info Highway flit (SAMBER_v0.3_Hardware_Contract s6):
//   [127:126] origin_id (2b) | [125:124] dest_id (2b) | [123:121] pkt_type (3b)
//   [120] last (1b) | [119:112] seq_piece (8b) | [111:64] meta_tag (48b)
//   [63:0] payload (64b)
//   pkt_type: 0=TASK_SPLIT, 1=RESULT_RETURN, 2=RECIPE_REQ,
//             3=RECIPE_BCAST, 4=SEAL_REQ, 5=SEAL_RESP

module samber_doorway #(
    parameter integer FLIT_W = 128
) (
    input  wire              clk,
    input  wire              rst_n,

    // Sender side (s/s): ring transit has strict priority over local inject (anti-deadlock)
    input  wire              ss_transit_valid,
    output wire              ss_transit_ready,
    input  wire [FLIT_W-1:0] ss_transit_data,

    input  wire              ss_local_valid,
    output wire              ss_local_ready,
    input  wire [FLIT_W-1:0] ss_local_data,

    // Receiver side (R): drained by receiving tile's C/2
    output wire              r_valid,
    input  wire              r_ready,
    output wire [FLIT_W-1:0] r_data,

    // Status: 0, 1, or 2 flits buffered in R's 2-slot FIFO
    output wire [1:0]        r_count
);

    reg [FLIT_W-1:0] mem [0:1];
    reg              rd_ptr;
    reg              wr_ptr;
    reg [1:0]        count;

    wire              fifo_can_push;
    wire [FLIT_W-1:0] push_data;
    wire              push_fire;
    wire              pop_fire;

    // Registered occupancy only (no combinational r_ready -> ss_*_ready path)
    assign fifo_can_push    = (count < 2'd2);

    // Strict transit priority ahead of local injection
    assign ss_transit_ready = fifo_can_push;
    assign ss_local_ready   = fifo_can_push && !ss_transit_valid;
    assign push_data        = ss_transit_valid ? ss_transit_data : ss_local_data;
    assign push_fire        = fifo_can_push && (ss_transit_valid || ss_local_valid);

    // Receiver R output port
    assign r_valid          = (count != 2'd0);
    assign r_data           = mem[rd_ptr];
    assign r_count          = count;
    assign pop_fire         = r_valid && r_ready;

    always @(posedge clk) begin
        if (!rst_n) begin
            rd_ptr <= 1'b0;
            wr_ptr <= 1'b0;
            count  <= 2'd0;
            mem[0] <= {FLIT_W{1'b0}};
            mem[1] <= {FLIT_W{1'b0}};
        end else begin
            if (push_fire) begin
                mem[wr_ptr] <= push_data;
                wr_ptr      <= ~wr_ptr;
            end
            if (pop_fire) begin
                rd_ptr <= ~rd_ptr;
            end
            case ({push_fire, pop_fire})
                2'b10:   count <= count + 2'd1;
                2'b01:   count <= count - 2'd1;
                default: count <= count;
            endcase
        end
    end

endmodule
