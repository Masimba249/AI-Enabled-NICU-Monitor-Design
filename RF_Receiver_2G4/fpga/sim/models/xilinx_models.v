// Minimal behavioural models of the 7-series primitives used by the design,
// for Icarus Verilog only (Vivado/xsim uses the real UNISIM library).
// They model function, not timing; ISERDESE2 follows UG471: the first bit
// received appears on the highest-numbered Q output, unless
// `ISERDES_Q1_OLDEST is defined (used to test the calibration's 'rev' path).
`timescale 1ps/1ps

module IBUF (input wire I, output wire O);
    assign O = I;
endmodule

module IBUFDS #(parameter DIFF_TERM = "FALSE", parameter IBUF_LOW_PWR = "TRUE",
                parameter IOSTANDARD = "DEFAULT")
               (input wire I, input wire IB, output wire O);
    assign O = I;
endmodule

module BUFG (input wire I, output wire O);
    assign O = I;
endmodule

module BUFIO (input wire I, output wire O);
    assign O = I;
endmodule

module BUFR #(parameter BUFR_DIVIDE = "BYPASS", parameter SIM_DEVICE = "7SERIES")
             (input wire I, input wire CE, input wire CLR, output reg O = 1'b0);
    always @(posedge I or posedge CLR)
        if (CLR) O <= #100 1'b0;
        else if (CE) O <= #100 ~O;
endmodule

module IOBUF (input wire I, input wire T, output wire O, inout wire IO);
    assign IO = T ? 1'bz : I;
    assign O  = IO;
endmodule

module IDELAYCTRL (input wire REFCLK, input wire RST, output reg RDY = 1'b0);
    integer n = 0;
    always @(posedge REFCLK or posedge RST)
        if (RST) begin n <= 0; RDY <= 1'b0; end
        else if (n < 32) n <= n + 1;
        else RDY <= 1'b1;
endmodule

module IDELAYE2 #(
    parameter IDELAY_TYPE = "FIXED", parameter DELAY_SRC = "IDATAIN",
    parameter integer IDELAY_VALUE = 0, parameter HIGH_PERFORMANCE_MODE = "FALSE",
    parameter real REFCLK_FREQUENCY = 200.0, parameter SIGNAL_PATTERN = "DATA",
    parameter CINVCTRL_SEL = "FALSE", parameter PIPE_SEL = "FALSE"
) (
    input wire C, input wire REGRST, input wire LD, input wire CE, input wire INC,
    input wire CINVCTRL, input wire [4:0] CNTVALUEIN, input wire IDATAIN,
    input wire DATAIN, input wire LDPIPEEN,
    output reg DATAOUT = 1'b0, output wire [4:0] CNTVALUEOUT
);
    reg [4:0] tap = IDELAY_VALUE;
    always @(posedge C) if (LD) tap <= CNTVALUEIN;
    assign CNTVALUEOUT = tap;
    real d;
    always @(IDATAIN) begin
        d = 600.0 + tap * 78.125;            // ~0.6 ns insertion + 78 ps/tap
        DATAOUT <= #(d) IDATAIN;
    end
endmodule

module ISERDESE2 #(
    parameter DATA_RATE = "DDR", parameter integer DATA_WIDTH = 4,
    parameter INTERFACE_TYPE = "MEMORY", parameter IOBDELAY = "NONE",
    parameter integer NUM_CE = 2, parameter OFB_USED = "FALSE",
    parameter SERDES_MODE = "MASTER", parameter DYN_CLKDIV_INV_EN = "FALSE",
    parameter DYN_CLK_INV_EN = "FALSE"
) (
    input wire CLK, CLKB, CLKDIV, CLKDIVP, OCLK, OCLKB, D, DDLY, CE1, CE2, RST,
    input wire BITSLIP, DYNCLKDIVSEL, DYNCLKSEL, OFB, SHIFTIN1, SHIFTIN2,
    output wire Q1, Q2, Q3, Q4, Q5, Q6, Q7, Q8, O, SHIFTOUT1, SHIFTOUT2
);
    wire din = (IOBDELAY == "IFD" || IOBDELAY == "BOTH") ? DDLY : D;
    reg [3:0] sr = 0;                 // sr[0] newest
    always @(posedge CLK) sr <= {sr[2:0], din};
    always @(negedge CLK) sr <= {sr[2:0], din};
    reg [3:0] q = 0;
    always @(posedge CLKDIV) q <= RST ? 4'd0 : sr;
`ifdef ISERDES_Q1_OLDEST
    assign {Q1, Q2, Q3, Q4} = q;
`else
    assign {Q4, Q3, Q2, Q1} = q;
`endif
    assign {Q5, Q6, Q7, Q8, O, SHIFTOUT1, SHIFTOUT2} = 0;
endmodule

// MMCM: frequency-correct, phase-arbitrary model. Each output ratio
// r = MULT/(DIVCLK*OUTDIV) must be an integer, or 1/(2r) must be an integer.
module MMCME2_BASE #(
    parameter real CLKIN1_PERIOD = 10.0, parameter integer DIVCLK_DIVIDE = 1,
    parameter real CLKFBOUT_MULT_F = 5.0, parameter real CLKOUT0_DIVIDE_F = 1.0,
    parameter integer CLKOUT1_DIVIDE = 1
) (
    input wire CLKIN1, CLKFBIN, PWRDWN, RST,
    output wire CLKFBOUT, CLKFBOUTB,
    output reg CLKOUT0 = 1'b0, output wire CLKOUT0B,
    output reg CLKOUT1 = 1'b0, output wire CLKOUT1B,
    output wire CLKOUT2, CLKOUT2B, CLKOUT3, CLKOUT3B, CLKOUT4, CLKOUT5, CLKOUT6,
    output reg LOCKED = 1'b0
);
    assign CLKFBOUT = CLKIN1;
    assign {CLKFBOUTB, CLKOUT0B, CLKOUT1B, CLKOUT2, CLKOUT2B, CLKOUT3, CLKOUT3B,
            CLKOUT4, CLKOUT5, CLKOUT6} = 0;
    localparam real R0 = CLKFBOUT_MULT_F / (DIVCLK_DIVIDE * CLKOUT0_DIVIDE_F);
    localparam real R1 = CLKFBOUT_MULT_F / (DIVCLK_DIVIDE * CLKOUT1_DIVIDE);
    real t_last = 0.0, T = 0.0;
    integer nin = 0;
    always @(posedge CLKIN1 or posedge RST) begin
        if (RST) begin nin = 0; LOCKED <= 1'b0; T = 0.0; end
        else begin
            if (t_last > 0.0) T = $realtime - t_last;
            t_last = $realtime;
            nin = nin + 1;
            if (nin > 16) LOCKED <= 1'b1;
        end
    end
    // integer-multiple outputs
    integer i0, i1;
    always @(posedge CLKIN1) if (!RST && T > 0.0 && R0 >= 1.0) begin
        for (i0 = 0; i0 < $rtoi(R0 + 0.01); i0 = i0 + 1) begin
            CLKOUT0 = 1'b1; #(T / (2.0 * R0));
            CLKOUT0 = 1'b0;
            if (i0 < $rtoi(R0 + 0.01) - 1) #(T / (2.0 * R0)); else #(T / (2.0 * R0) - 2.0);
        end
    end
    always @(posedge CLKIN1) if (!RST && T > 0.0 && R1 >= 1.0) begin
        for (i1 = 0; i1 < $rtoi(R1 + 0.01); i1 = i1 + 1) begin
            CLKOUT1 = 1'b1; #(T / (2.0 * R1));
            CLKOUT1 = 1'b0;
            if (i1 < $rtoi(R1 + 0.01) - 1) #(T / (2.0 * R1)); else #(T / (2.0 * R1) - 2.0);
        end
    end
    // sub-multiple outputs
    integer c0 = 0, c1 = 0;
    always @(posedge CLKIN1) if (!RST && R0 < 1.0) begin
        c0 = c0 + 1;
        if (c0 >= $rtoi(1.0 / (2.0 * R0) + 0.01)) begin c0 = 0; CLKOUT0 <= #300 ~CLKOUT0; end
    end
    always @(posedge CLKIN1) if (!RST && R1 < 1.0) begin
        c1 = c1 + 1;
        if (c1 >= $rtoi(1.0 / (2.0 * R1) + 0.01)) begin c1 = 0; CLKOUT1 <= #300 ~CLKOUT1; end
    end
endmodule
