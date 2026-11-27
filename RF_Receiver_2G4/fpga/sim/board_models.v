// Behavioural models of the board devices the FPGA talks to.
`timescale 1ps/1ps

// ---------------------------------------------------------------------------
// AD9467: SPI register subset + 16-bit DDR LVDS output at Fs = 1/TS.
//   * pair k carries D[2k] in the first half of each sample period and
//     D[2k+1] in the second (or the reverse when ODD_FIRST = 1)
//   * DCO is edge-aligned with the data (worst case for the receiver)
//   * per-lane skew in ps through SKEW_PS (9 x 16-bit, lane 8 = OR)
// ---------------------------------------------------------------------------
module ad9467_model #(
    parameter integer TS        = 4167,        // ps, 240 MSPS (4166.67)
    parameter         ODD_FIRST = 0,
    parameter [143:0] SKEW_PS   = {16'd200, 16'd380, 16'd60, 16'd250, 16'd420,
                                   16'd80, 16'd300, 16'd150, 16'd0},
    parameter integer JIT = 120,             // ps peak-peak random edge jitter
    parameter real    A1 = 0.40, F1 = 92.0e6,  // wanted (IF 148 MHz alias)
    parameter real    A2 = 0.40, F2 = 45.0e6   // out-of-channel interferer
) (
    input  wire       clk_en,                  // sample clock present
    input  wire       log_en,                  // write adc_tx.txt
    input  wire       csb, sclk,
    inout  wire       sdio,
    output reg        dco_p = 1'b0,
    output wire       dco_n,
    output wire [7:0] d_p,
    output wire [7:0] d_n,
    output reg        or_p = 1'b0,
    output wire       or_n
);
    assign dco_n = ~dco_p;
    reg ln0 = 0, ln1 = 0, ln2 = 0, ln3 = 0, ln4 = 0, ln5 = 0, ln6 = 0, ln7 = 0;
    assign d_p   = {ln7, ln6, ln5, ln4, ln3, ln2, ln1, ln0};
    assign d_n   = ~d_p;
    assign or_n  = ~or_p;

    // ---------------- SPI ----------------
    reg [7:0] reg_test = 8'h00, reg_mode = 8'h00;
    reg [7:0] sh_test = 8'h00, sh_mode = 8'h00;   // shadow until transfer
    reg [23:0] sh = 0;
    integer nb = 0;
    reg sdo = 1'b0, sdo_en = 1'b0, is_rd = 1'b0;
    assign sdio = sdo_en ? sdo : 1'bz;
    always @(negedge csb) begin nb = 0; sdo_en = 1'b0; is_rd = 1'b0; end
    always @(posedge csb) sdo_en = 1'b0;
    always @(posedge sclk) if (!csb) begin
        sh = {sh[22:0], sdio};
        nb = nb + 1;
        if (nb == 24 && !sh[23]) begin
            case (sh[20:8])
                13'h000: if (sh[2] || sh[5]) begin sh_test = 0; sh_mode = 0; end
                13'h00D: sh_test = sh[7:0];
                13'h014: sh_mode = sh[7:0];
                13'h0FF: if (sh[0]) begin reg_test = sh_test; reg_mode = sh_mode; end
            endcase
        end
    end
    reg [7:0] rd_byte;
    always @(negedge sclk) if (!csb && nb >= 16 && (nb == 16 ? sh[15] : is_rd)) begin
        if (nb == 16) is_rd = 1'b1;
        if (nb == 16)
            case (sh[12:0])
                13'h001: rd_byte = 8'h50;          // chip ID
                13'h00D: rd_byte = reg_test;
                13'h014: rd_byte = reg_mode;
                default: rd_byte = 8'h00;
            endcase
        sdo_en = 1'b1;
        sdo    = rd_byte[23 - nb];
    end

    // ---------------- sample generation ----------------
    integer n = 0;
    integer fd;
    reg signed [15:0] sv;
    reg toggle = 1'b0;
    real ph1, ph2, v;
    initial fd = $fopen("adc_tx.txt", "w");

    function [15:0] sample_word(input integer idx);
        reg signed [15:0] s;
        begin
            case (reg_test[3:0])
                4'h0: begin
                    v = A1 * $cos(6.283185307179586 * F1 * idx * 4.166666667e-9)
                      + A2 * $cos(6.283185307179586 * F2 * idx * 4.166666667e-9);
                    // +-2 LSB uniform dither: realistic, and makes the stream
                    // aperiodic so the link check's alignment is unambiguous
                    v = v * 32767.0 + (($urandom % 5) - 2.0);
                    s = $rtoi(v + (v >= 0 ? 0.5 : -0.5));
                end
                4'h1: s = 16'sd0;
                4'h2: s = 16'sh7FFF;
                4'h3: s = -16'sh8000;
                4'h4: s = idx[0] ? 16'hAAAA : 16'h5555;
                4'h7: s = idx[0] ? 16'hFFFF : 16'h0000;
                default: s = 16'h1234;
            endcase
            // output format: [1:0] 00 offset binary, 01 two's complement
            if (reg_mode[1:0] == 2'b00 && reg_test[3:0] != 4'h4 && reg_test[3:0] != 4'h7)
                sample_word = s ^ 16'h8000;
            else
                sample_word = s;
        end
    endfunction

    reg [15:0] w;
    integer k;
    always begin
        if (!clk_en) begin
            #(TS);
        end else begin
            w = sample_word(n);
            if (log_en && reg_test[3:0] == 4'h0) $fdisplay(fd, "%0d %0d", n, $signed(w));
            n = n + 1;
            dco_p = 1'b1;
            for (k = 0; k < 9; k = k + 1) fork_lane(k, ODD_FIRST ? w[2*k+1] : w[2*k], 0);
            #(TS / 2);
            dco_p = 1'b0;
            for (k = 0; k < 9; k = k + 1) fork_lane(k, ODD_FIRST ? w[2*k] : w[2*k+1], 1);
            #(TS - TS / 2);
        end
    end

    // schedule a lane bit with its skew (transport, non-blocking)
    task fork_lane(input integer lane, input bitv, input integer half);
        integer dly;
        begin
            // one scalar reg per lane: delayed NBAs to bit-selects of a shared
            // vector are not reliable in all simulators
            dly = SKEW_PS[16*lane +: 16] + ($urandom % JIT);
            case (lane)
                0: ln0 <= #(dly) bitv;  1: ln1 <= #(dly) bitv;
                2: ln2 <= #(dly) bitv;  3: ln3 <= #(dly) bitv;
                4: ln4 <= #(dly) bitv;  5: ln5 <= #(dly) bitv;
                6: ln6 <= #(dly) bitv;  7: ln7 <= #(dly) bitv;
                default: or_p <= #(SKEW_PS[16*8 +: 16]) 1'b0;
            endcase
        end
    endtask
endmodule

// ---------------------------------------------------------------------------
// ADF4351: 32-bit shift register latched on LE rising. Lock detect asserts
// LOCK_PS after R0 is written, provided R1..R5 have been written before.
// ---------------------------------------------------------------------------
module adf4351_model #(parameter NAME = "PLL", parameter integer LOCK_PS = 2000000) (
    input  wire ce, input wire clk, input wire data, input wire le,
    output reg  ld = 1'b0
);
    reg [31:0] sh = 0;
    reg [31:0] r [0:5];
    reg [5:0]  written = 0;
    integer i;
    initial for (i = 0; i < 6; i = i + 1) r[i] = 0;
    always @(posedge clk) if (!le) sh <= {sh[30:0], data};
    always @(posedge le) begin
        r[sh[2:0]] = sh;
        written[sh[2:0]] = 1'b1;
        $display("%t %s: R%0d <= 0x%08h", $realtime, NAME, sh[2:0], sh);
        if (sh[2:0] == 3'd0) begin
            ld = 1'b0;
            if (&written[5:1] && ce) ld <= #(LOCK_PS) 1'b1;
        end
    end
endmodule

// HMC624A serial attenuator
module dsa_model (input wire clk, input wire data, input wire le);
    reg [5:0] sh = 0, word = 6'h3F;
    always @(posedge clk) if (!le) sh <= {sh[4:0], data};
    always @(posedge le) begin
        word = sh;
        $display("%t DSA: word 0x%02h -> %0.1f dB", $realtime, word, (~word & 6'h3F) * 0.5);
    end
endmodule
