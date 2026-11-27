// AD9467 parallel DDR-LVDS receiver for Artix-7 HR banks.
//
//   ADC: 16-bit, 8 DDR pairs (pair k carries D[2k] and D[2k+1] on the two DCO
//   edges), plus DCO and OR pairs. 240 MSPS -> DCO = 240 MHz, 480 Mb/s/pair.
//
//   DCO  -> IBUFDS -> BUFIO  -> ISERDESE2.CLK   (240 MHz, I/O column only)
//                  -> BUFR/2 -> ISERDESE2.CLKDIV and this module (120 MHz)
//                  -> dco_ibuf output to the DSP MMCM (in the top level)
//   Dk   -> IBUFDS (DIFF_TERM) -> IDELAYE2 (VAR_LOAD) -> ISERDESE2 1:4 DDR
//
// Every 120 MHz CLKDIV cycle yields 4 bits per pair = 2 ADC samples.
// Word/bit alignment is done in fabric from a 12-bit history window, so the
// BITSLIP port is not needed and each lane may sit at its own offset
// (absorbs up to +-2 bit-times of lane-to-lane skew after IDELAY centring).
//
// All pairs, DCO included, MUST be in one HR bank with VCCO = 2.5 V, and DCO on
// an MRCC/SRCC P-side pin (BUFIO/BUFR reach only their own bank / region).
`timescale 1ps/1ps
`default_nettype none
module adc_lvds_rx #(
    parameter NL = 8                 // data lanes; lane NL is the OR lane
) (
    input  wire              dco_p, dco_n,
    input  wire [NL-1:0]     d_p,   d_n,
    input  wire              or_p,  or_n,

    input  wire              arst,          // async reset (BUFR CLR + ISERDES)
    output wire              clk_div,       // 120 MHz regional clock
    output wire              dco_ibuf,      // to MMCM
    output wire              rst_div,       // reset synchronised to clk_div

    // alignment / delay control (clk_div domain, from adc_calib)
    input  wire [NL:0]       dly_ld,
    input  wire [5*(NL+1)-1:0] dly_tap,
    input  wire [4*(NL+1)-1:0] lane_off,    // 0..8 window offset per lane
    input  wire              rev,           // reverse ISERDES Q ordering
    input  wire              swap,          // swap even/odd bit per DCO edge

    output wire [4*(NL+1)-1:0] nib,         // time-ordered nibble, bit3 oldest
    output reg  [15:0]       s0 = 16'd0,    // older sample
    output reg  [15:0]       s1 = 16'd0,    // newer sample
    output reg               or0 = 1'b0,
    output reg               or1 = 1'b0
);
    // ---------------- clocks ----------------
    wire clk_io;
    IBUFDS #(.DIFF_TERM("TRUE"), .IBUF_LOW_PWR("FALSE"), .IOSTANDARD("LVDS_25"))
        u_ib_dco (.I(dco_p), .IB(dco_n), .O(dco_ibuf));
    BUFIO u_bufio (.I(dco_ibuf), .O(clk_io));
    BUFR #(.BUFR_DIVIDE("2"), .SIM_DEVICE("7SERIES"))
        u_bufr (.I(dco_ibuf), .CE(1'b1), .CLR(arst), .O(clk_div));
    rst_sync #(.STAGES(4)) u_rs (.clk(clk_div), .arst(arst), .rst(rst_div));

    // ---------------- lanes ----------------
    wire [NL:0] lp = {or_p, d_p};
    wire [NL:0] ln = {or_n, d_n};

    genvar i;
    generate for (i = 0; i <= NL; i = i + 1) begin : g_lane
        wire d_ib, d_dly;
        wire [3:0] q;
        IBUFDS #(.DIFF_TERM("TRUE"), .IBUF_LOW_PWR("FALSE"), .IOSTANDARD("LVDS_25"))
            u_ib (.I(lp[i]), .IB(ln[i]), .O(d_ib));

        (* IODELAY_GROUP = "ADC_DLY" *)
        IDELAYE2 #(
            .IDELAY_TYPE("VAR_LOAD"), .DELAY_SRC("IDATAIN"), .IDELAY_VALUE(0),
            .HIGH_PERFORMANCE_MODE("TRUE"), .REFCLK_FREQUENCY(200.0),
            .SIGNAL_PATTERN("DATA"), .CINVCTRL_SEL("FALSE"), .PIPE_SEL("FALSE")
        ) u_dly (
            .C(clk_div), .REGRST(1'b0), .LD(dly_ld[i]), .CE(1'b0), .INC(1'b0),
            .CINVCTRL(1'b0), .CNTVALUEIN(dly_tap[5*i +: 5]), .IDATAIN(d_ib),
            .DATAIN(1'b0), .LDPIPEEN(1'b0), .DATAOUT(d_dly), .CNTVALUEOUT()
        );

        ISERDESE2 #(
            .DATA_RATE("DDR"), .DATA_WIDTH(4), .INTERFACE_TYPE("NETWORKING"),
            .IOBDELAY("IFD"), .NUM_CE(1), .OFB_USED("FALSE"),
            .SERDES_MODE("MASTER"), .DYN_CLKDIV_INV_EN("FALSE"),
            .DYN_CLK_INV_EN("FALSE")
        ) u_ser (
            .CLK(clk_io), .CLKB(~clk_io), .CLKDIV(clk_div), .CLKDIVP(1'b0),
            .OCLK(1'b0), .OCLKB(1'b0), .D(1'b0), .DDLY(d_dly),
            .CE1(1'b1), .CE2(1'b1), .RST(rst_div), .BITSLIP(1'b0),
            .DYNCLKDIVSEL(1'b0), .DYNCLKSEL(1'b0), .OFB(1'b0),
            .SHIFTIN1(1'b0), .SHIFTIN2(1'b0),
            .Q1(q[0]), .Q2(q[1]), .Q3(q[2]), .Q4(q[3]),
            .Q5(), .Q6(), .Q7(), .Q8(), .O(), .SHIFTOUT1(), .SHIFTOUT2()
        );

        // ISERDESE2: the first bit received appears on the highest Q (Q4).
        // 'rev' covers the opposite convention; calibration decides.
        reg [3:0]  n  = 4'd0;
        reg [11:0] h  = 12'd0;
        always @(posedge clk_div) begin
            n <= rev ? {q[0], q[1], q[2], q[3]} : q;
            h <= {h[7:0], n};
        end
        assign nib[4*i +: 4] = n;

        wire [3:0] off = lane_off[4*i +: 4];
        wire [11:0] hs = h >> (4'd8 - off);
        wire [3:0] w   = hs[3:0];          // w[3] oldest
        if (i < NL) begin : g_data
            always @(posedge clk_div) begin
                s0[2*i]   <= swap ? w[2] : w[3];
                s0[2*i+1] <= swap ? w[3] : w[2];
                s1[2*i]   <= swap ? w[0] : w[1];
                s1[2*i+1] <= swap ? w[1] : w[0];
            end
        end else begin : g_or
            always @(posedge clk_div) begin
                or0 <= w[3] | w[2];
                or1 <= w[1] | w[0];
            end
        end
    end endgenerate
endmodule
`default_nettype wire
