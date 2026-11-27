// Clock-domain-crossing helpers.
// All synchroniser flops carry ASYNC_REG so Vivado places them together and
// timing.xdc can apply set_max_delay -datapath_only to the crossings.
`timescale 1ps/1ps
`default_nettype none

// Multi-stage bit synchroniser
module sync_bit #(parameter STAGES = 2, parameter INIT = 1'b0) (
    input  wire clk,
    input  wire d,
    output wire q
);
    (* ASYNC_REG = "TRUE" *) reg [STAGES-1:0] s = {STAGES{INIT}};
    always @(posedge clk) s <= {s[STAGES-2:0], d};
    assign q = s[STAGES-1];
endmodule

// Reset synchroniser: asynchronous assert, synchronous de-assert (active high)
module rst_sync #(parameter STAGES = 4) (
    input  wire clk,
    input  wire arst,
    output wire rst
);
    (* ASYNC_REG = "TRUE" *) reg [STAGES-1:0] s = {STAGES{1'b1}};
    always @(posedge clk or posedge arst)
        if (arst) s <= {STAGES{1'b1}};
        else      s <= {s[STAGES-2:0], 1'b0};
    assign rst = s[STAGES-1];
endmodule

// Single-cycle pulse across domains (toggle method). Source pulses must be
// spaced by more than ~3 destination clocks.
module sync_pulse (
    input  wire clk_a,
    input  wire pulse_a,
    input  wire clk_b,
    output wire pulse_b
);
    reg tog = 1'b0;
    always @(posedge clk_a) if (pulse_a) tog <= ~tog;
    wire tq;
    sync_bit #(.STAGES(3)) u_s (.clk(clk_b), .d(tog), .q(tq));
    reg tq_d = 1'b0;
    always @(posedge clk_b) tq_d <= tq;
    assign pulse_b = tq ^ tq_d;
endmodule

// Multi-bit value across domains using a toggle handshake. 'load_a' captures
// data_a; data_b updates a few clk_b cycles later. Loads must be infrequent.
module sync_bus #(parameter W = 32) (
    input  wire         clk_a,
    input  wire         load_a,
    input  wire [W-1:0] data_a,
    input  wire         clk_b,
    output reg  [W-1:0] data_b = {W{1'b0}},
    output reg          upd_b = 1'b0
);
    reg [W-1:0] hold = {W{1'b0}};
    reg tog = 1'b0;
    always @(posedge clk_a) if (load_a) begin hold <= data_a; tog <= ~tog; end
    wire tq;
    sync_bit #(.STAGES(3)) u_s (.clk(clk_b), .d(tog), .q(tq));
    reg tq_d = 1'b0;
    always @(posedge clk_b) begin
        tq_d  <= tq;
        upd_b <= tq ^ tq_d;
        if (tq ^ tq_d) data_b <= hold;   // hold is stable here by construction
    end
endmodule
`default_nettype wire
