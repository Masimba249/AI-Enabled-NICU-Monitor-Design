// Snapshot capture with pre-trigger, energy-detect trigger and RSSI meter.
//
// Write side runs in the 120 MHz DSP clock, read side in the 100 MHz system
// clock (simple dual-port block RAM, 32 bits wide).
//
//   mode 0 (IQ) : one word per DDC output, {I[15:0], Q[15:0]}, 40 MSPS
//   mode 1 (RAW): one word per fabric clock, {x[2k], x[2k+1]}, 240 MSPS
//
//   trig_mode 0 : trigger as soon as PRETRIG samples have been stored
//   trig_mode 1 : energy detect, sum of |I|^2+|Q|^2 over 16 IQ samples >= thresh
//                 (in RAW mode the energy is computed on the DDC output too)
//
// After the capture, the words in time order start at (trig_addr - pretrig).
`timescale 1ps/1ps
`default_nettype none
module capture #(
    parameter AW = 15                     // depth = 2**AW words
) (
    input  wire               clk,
    input  wire               rst,
    // data
    input  wire               iq_valid,
    input  wire signed [15:0] iq_i, iq_q,
    input  wire               raw_valid,
    input  wire [15:0]        raw_s0, raw_s1,
    // control (quasi-static, already synchronised to clk)
    input  wire               arm,        // 1-cycle pulse
    input  wire               mode,
    input  wire               trig_mode,
    input  wire [31:0]        thresh,
    input  wire [AW-1:0]      pretrig,
    // status
    output reg                armed = 1'b0,
    output reg                done  = 1'b0,
    output reg  [AW-1:0]      trig_addr = 0,
    // RSSI: mean |x|^2 over 4096 IQ samples, updated continuously
    output reg  [31:0]        rssi = 0,
    output reg                rssi_upd = 1'b0,
    // read port
    input  wire               rclk,
    input  wire [AW-1:0]      raddr,
    output reg  [31:0]        rdata = 0
);
    // ---------------- energy detector / RSSI ----------------
    reg  [31:0] pwr = 0;
    reg         pwr_v = 0;
    always @(posedge clk) begin
        pwr_v <= iq_valid;
        pwr   <= iq_i * iq_i + iq_q * iq_q;
    end
    reg  [31:0] hist [0:15];
    reg  [35:0] esum = 0;
    integer h;
    always @(posedge clk) if (pwr_v) begin
        hist[0] <= pwr;
        for (h = 1; h < 16; h = h + 1) hist[h] <= hist[h-1];
        esum <= esum + pwr - hist[15];
    end
    initial for (h = 0; h < 16; h = h + 1) hist[h] = 0;
    wire energy_hit = (esum[35:4] >= thresh);

    reg [43:0] racc = 0;
    reg [11:0] rcnt = 0;
    always @(posedge clk) begin
        rssi_upd <= 1'b0;
        if (pwr_v) begin
            rcnt <= rcnt + 1'b1;
            if (rcnt == 12'hFFF) begin
                rssi     <= (racc + pwr) >> 12;
                rssi_upd <= 1'b1;
                racc     <= 0;
            end else racc <= racc + pwr;
        end
    end

    // ---------------- capture FSM ----------------
    localparam C_IDLE = 0, C_PRE = 1, C_WAIT = 2, C_POST = 3;
    reg [1:0]    st = C_IDLE;
    reg [AW-1:0] wptr = 0;
    reg [AW:0]   cnt = 0;
    wire         in_v  = mode ? raw_valid : iq_valid;
    wire [31:0]  in_d  = mode ? {raw_s0, raw_s1} : {iq_i, iq_q};
    reg          we = 1'b0;
    reg [AW-1:0] wa = 0;
    reg [31:0]   wd = 0;
    wire [AW:0]  post_len = (1 << AW) - pretrig;

    always @(posedge clk) begin
        we <= 1'b0;
        if (rst) begin
            st <= C_IDLE; armed <= 1'b0; done <= 1'b0;
        end else begin
            case (st)
            C_IDLE: if (arm) begin
                st <= C_PRE; armed <= 1'b1; done <= 1'b0; cnt <= 0;
            end
            C_PRE: if (in_v) begin
                if (cnt + 1'b1 >= pretrig) st <= C_WAIT;
                cnt <= cnt + 1'b1;
            end
            C_WAIT: if (in_v && (!trig_mode || energy_hit)) begin
                trig_addr <= wptr; cnt <= 1;           // trigger sample counts
                if (post_len == 1) begin st <= C_IDLE; armed <= 1'b0; done <= 1'b1; end
                else st <= C_POST;
            end
            C_POST: if (in_v) begin
                cnt <= cnt + 1'b1;
                if (cnt + 1'b1 >= post_len) begin st <= C_IDLE; armed <= 1'b0; done <= 1'b1; end
            end
            endcase
            if (pretrig == 0 && st == C_PRE) st <= C_WAIT;
            if (st != C_IDLE && in_v) begin
                we <= 1'b1; wa <= wptr; wd <= in_d; wptr <= wptr + 1'b1;
            end
        end
    end

    // ---------------- block RAM ----------------
    (* ram_style = "block" *) reg [31:0] mem [0:(1<<AW)-1];
    always @(posedge clk)  if (we) mem[wa] <= wd;
    always @(posedge rclk) rdata <= mem[raddr];
endmodule
`default_nettype wire
