// Board bring-up / control sequencer (system clock domain).
//
// A small ROM program brings the board up in a fixed order:
//   1. enable RF rails + synthesisers, wait for the TCXO / LDOs
//   2. program ADF4351 #1 -> 240 MHz ADC clock, wait for lock detect
//   3. reset + configure AD9467 (two's complement, toggle test pattern)
//   4. release the LVDS receiver, wait for the DCO-locked MMCM + IDELAYCTRL
//   5. calibrate the LVDS link: eye scan with the word-toggle AND checkerboard
//      patterns, word align, +FS verify (which also fixes the DDR edge order).
//      The ISERDES Q ordering cannot be seen with constant test patterns; it
//      is the host-set CTRL[5] bit (verify once per design with 'linkcheck').
//   6. ADC to normal data, program the LO for the selected channel, wait lock
//   7. program the step attenuator, raise READY
// After that it services runtime requests: channel change, attenuator change,
// raw AD9467 register access and re-initialisation.
`timescale 1ps/1ps
`default_nettype none
module ctrl_seq #(
    parameter US_DIV = 100                    // clk cycles per microsecond
) (
    input  wire        clk,
    input  wire        rst,

    // status flags in (already synchronised)
    input  wire        clk_ld,
    input  wire        lo_ld,
    input  wire        adc_locked,
    input  wire        idelay_rdy,

    // calibration engine (handshake crosses into clk_div via sync_pulse)
    output reg         cal_start = 1'b0,
    output reg  [1:0]  cal_cmd = 2'd0,
    input  wire        cal_done,              // pulse, synchronised
    input  wire        cal_ok,                // level, stable when cal_done

    // board control outputs
    output reg  [7:0]  ctrl = 8'h01,          // [0] adc_rx_rst [1] reserved [2] synth_ce
                                              // [3] adc_pdwn [4] rf_en [5] ready
    // runtime requests
    input  wire [3:0]  channel,
    input  wire        chan_req,
    input  wire [5:0]  dsa_code,
    input  wire        dsa_req,
    input  wire        reinit_req,
    input  wire        adcspi_req,
    input  wire [24:0] adcspi_word,           // [24] read, [23:0] frame
    output reg  [7:0]  adcspi_rdata = 8'd0,
    output reg         adcspi_busy = 1'b0,

    // status out
    output reg  [3:0]  stage = 4'd0,
    output reg         init_done = 1'b0,
    output reg         init_err = 1'b0,
    output reg  [7:0]  err_code = 8'd0,

    // SPI master
    output reg         spi_start = 1'b0,
    output reg  [1:0]  spi_dev = 2'd0,
    output reg  [5:0]  spi_nbits = 6'd0,
    output reg  [31:0] spi_data = 32'd0,
    output reg         spi_rd = 1'b0,
    input  wire        spi_done,
    input  wire [7:0]  spi_rdata
);
`include "gen/adf4351_regs.vh"

    localparam OP_END = 4'd0, OP_SPI = 4'd1, OP_WAIT = 4'd2, OP_DELAY = 4'd3,
               OP_CTRL = 4'd4, OP_CAL = 4'd5, OP_JIF = 4'd6, OP_STAGE = 4'd7,
               OP_LOR0 = 4'd8, OP_DSA = 4'd9, OP_ERR = 4'd10, OP_RET = 4'd11;
    localparam [7:0] F_CLKLD = 8'd0, F_LOLD = 8'd1, F_ADCLK = 8'd2, F_DLYRDY = 8'd3, F_CALOK = 8'd4;
    localparam ADC24 = 8'b00_011000, CLK32 = 8'b01_100000, LO32 = 8'b10_100000;

    // labels
    localparam L_VERIFY_OK = 8'd50, L_SUB_LO = 8'd70, L_SUB_DSA = 8'd74;

    // {op, arg[7:0], data[31:0]}
    function [43:0] rom(input [7:0] a);
        case (a)
        // ---- power & ADC clock synthesiser
        8'd0 : rom = {OP_STAGE, 8'd0, 32'd1};
        8'd1 : rom = {OP_CTRL,  8'h3F, 32'h15};       // rx_rst, synth_ce, rf_en
        8'd2 : rom = {OP_DELAY, 8'd0, 32'd20000};     // 20 ms rails/TCXO settle
        8'd3 : rom = {OP_SPI,   CLK32, CLK_R5};
        8'd4 : rom = {OP_SPI,   CLK32, CLK_R4};
        8'd5 : rom = {OP_SPI,   CLK32, CLK_R3};
        8'd6 : rom = {OP_SPI,   CLK32, CLK_R2};
        8'd7 : rom = {OP_SPI,   CLK32, CLK_R1};
        8'd8 : rom = {OP_SPI,   CLK32, CLK_R0};
        8'd9 : rom = {OP_WAIT,  F_CLKLD, 32'd10000};
        // ---- AD9467 configuration
        8'd10: rom = {OP_STAGE, 8'd0, 32'd2};
        8'd11: rom = {OP_SPI,   ADC24, 32'h00003C};   // soft reset
        8'd12: rom = {OP_DELAY, 8'd0, 32'd1000};
        8'd13: rom = {OP_SPI,   ADC24, 32'h001401};   // output mode: two's complement
        8'd14: rom = {OP_SPI,   ADC24, 32'h000D07};   // test: one/zero word toggle
        8'd15: rom = {OP_SPI,   ADC24, 32'h00FF01};   // transfer
        8'd16: rom = {OP_CTRL,  8'h01, 32'h00};       // release LVDS receiver
        8'd17: rom = {OP_WAIT,  F_ADCLK, 32'd2000};
        8'd18: rom = {OP_WAIT,  F_DLYRDY, 32'd2000};
        // ---- LVDS calibration
        8'd19: rom = {OP_STAGE, 8'd0, 32'd3};
        8'd20: rom = {OP_CAL,   8'd1, 32'd0};         // eye scan A (word toggle)
        8'd21: rom = {OP_SPI,   ADC24, 32'h000D04};   // checkerboard
        8'd22: rom = {OP_SPI,   ADC24, 32'h00FF01};
        8'd23: rom = {OP_DELAY, 8'd0, 32'd5};
        8'd24: rom = {OP_CAL,   8'd0, 32'd0};         // eye scan B + set taps
        8'd25: rom = {OP_JIF,   F_CALOK, 32'd27};
        8'd26: rom = {OP_ERR,   8'd0, 32'h31};        // eye too small
        8'd27: rom = {OP_SPI,   ADC24, 32'h000D07};   // word toggle
        8'd28: rom = {OP_SPI,   ADC24, 32'h00FF01};
        8'd29: rom = {OP_DELAY, 8'd0, 32'd5};
        8'd30: rom = {OP_CAL,   8'd2, 32'd0};         // word align
        8'd31: rom = {OP_SPI,   ADC24, 32'h000D02};   // +full scale
        8'd32: rom = {OP_SPI,   ADC24, 32'h00FF01};
        8'd33: rom = {OP_DELAY, 8'd0, 32'd5};
        8'd34: rom = {OP_CAL,   8'd3, 32'd0};         // verify (tries both edge orders)
        8'd35: rom = {OP_JIF,   F_CALOK, 32'd0 + L_VERIFY_OK};
        8'd36: rom = {OP_ERR,   8'd0, 32'h32};        // +FS check failed in both
                                                      // edge orders (see CTRL[5])
        // ---- normal operation
        8'd50: rom = {OP_SPI,   ADC24, 32'h000D00};   // test pattern off
        8'd51: rom = {OP_SPI,   ADC24, 32'h00FF01};
        8'd52: rom = {OP_STAGE, 8'd0, 32'd4};
        8'd53: rom = {OP_SPI,   LO32, LO_R5};
        8'd54: rom = {OP_SPI,   LO32, LO_R4};
        8'd55: rom = {OP_SPI,   LO32, LO_R3};
        8'd56: rom = {OP_SPI,   LO32, LO_R2};
        8'd57: rom = {OP_SPI,   LO32, LO_R1};
        8'd58: rom = {OP_LOR0,  8'd0, 32'd0};
        8'd59: rom = {OP_WAIT,  F_LOLD, 32'd10000};
        8'd60: rom = {OP_DSA,   8'd0, 32'd0};
        8'd61: rom = {OP_STAGE, 8'd0, 32'd5};
        8'd62: rom = {OP_CTRL,  8'h20, 32'h20};       // READY
        8'd63: rom = {OP_END,   8'd0, 32'd0};
        // ---- runtime subroutines
        8'd70: rom = {OP_LOR0,  8'd0, 32'd0};
        8'd71: rom = {OP_WAIT,  F_LOLD, 32'd10000};
        8'd72: rom = {OP_RET,   8'd0, 32'd0};
        8'd74: rom = {OP_DSA,   8'd0, 32'd0};
        8'd75: rom = {OP_RET,   8'd0, 32'd0};
        default: rom = {OP_ERR, 8'd0, 32'hEE};
        endcase
    endfunction

    // HMC624A: 6-bit word, '0' bit = that attenuation step engaged
    // (active-low control). code = attenuation in 0.5 dB steps.
    wire [5:0] dsa_word = ~dsa_code;

    localparam R_EXEC = 0, R_SPIW = 1, R_WAIT = 2, R_DELAY = 3, R_CALW = 4,
               R_RUN = 5, R_HALT = 6, R_RAWSPI = 7;
    reg [2:0]  rs = R_EXEC;
    reg [7:0]  pc = 0;
    reg [43:0] ins = 0;
    reg [31:0] us_cnt = 0;
    reg [15:0] div = 0;
    reg        cal_ok_l = 1'b0;
    reg        chan_p = 0, dsa_p = 0, adcspi_p = 0;
    wire       us_tick = (div == US_DIV - 1);

    wire [5:0] flags = {1'b1, cal_ok_l, idelay_rdy, adc_locked, lo_ld, clk_ld};

    always @(posedge clk) begin
        spi_start <= 1'b0;
        cal_start <= 1'b0;
        div <= us_tick ? 16'd0 : div + 1'b1;
        if (chan_req)   chan_p   <= 1'b1;
        if (dsa_req)    dsa_p    <= 1'b1;
        if (adcspi_req) begin adcspi_p <= 1'b1; adcspi_busy <= 1'b1; end

        if (rst || reinit_req) begin
            rs <= R_EXEC; pc <= 0; init_done <= 1'b0; init_err <= 1'b0;
            err_code <= 0; ctrl <= 8'h01; stage <= 0;
        end else case (rs)
        R_EXEC: begin
            ins = rom(pc);
            pc <= pc + 1'b1;
            case (ins[43:40])
            OP_END:   begin init_done <= 1'b1; rs <= R_RUN; end
            OP_RET:   rs <= R_RUN;
            OP_STAGE: stage <= ins[3:0];
            OP_CTRL:  ctrl <= (ctrl & ~ins[39:32]) | (ins[7:0] & ins[39:32]);
            OP_SPI:   begin
                spi_dev <= ins[39:38]; spi_nbits <= ins[37:32]; spi_data <= ins[31:0];
                spi_rd <= 1'b0; spi_start <= 1'b1; rs <= R_SPIW;
            end
            OP_LOR0:  begin
                spi_dev <= 2'd2; spi_nbits <= 6'd32; spi_data <= lo_r0_for_channel(channel);
                spi_rd <= 1'b0; spi_start <= 1'b1; rs <= R_SPIW;
            end
            OP_DSA:   begin
                spi_dev <= 2'd3; spi_nbits <= 6'd6; spi_data <= {26'd0, dsa_word};
                spi_rd <= 1'b0; spi_start <= 1'b1; rs <= R_SPIW;
            end
            OP_WAIT:  begin us_cnt <= 0; rs <= R_WAIT; end
            OP_DELAY: begin us_cnt <= 0; rs <= R_DELAY; end
            OP_CAL:   begin cal_cmd <= ins[33:32]; cal_start <= 1'b1; rs <= R_CALW; end
            OP_JIF:   if (flags[ins[34:32]]) pc <= ins[7:0];
            default:  begin init_err <= 1'b1; err_code <= ins[7:0]; rs <= R_HALT; end
            endcase
        end
        R_SPIW: if (spi_done) rs <= R_EXEC;
        R_WAIT: begin
            if (flags[ins[34:32]]) rs <= R_EXEC;
            else if (us_tick) begin
                us_cnt <= us_cnt + 1'b1;
                if (ins[31:0] != 0 && us_cnt >= ins[31:0]) begin
                    init_err <= 1'b1; err_code <= pc - 1'b1; rs <= R_HALT;
                end
            end
        end
        R_DELAY: if (us_tick) begin
            us_cnt <= us_cnt + 1'b1;
            if (us_cnt + 1 >= ins[31:0]) rs <= R_EXEC;
        end
        R_CALW: if (cal_done) begin cal_ok_l <= cal_ok; rs <= R_EXEC; end
        R_RUN: begin
            if (chan_p)        begin chan_p <= 1'b0; pc <= L_SUB_LO;  rs <= R_EXEC; end
            else if (dsa_p)    begin dsa_p  <= 1'b0; pc <= L_SUB_DSA; rs <= R_EXEC; end
            else if (adcspi_p) begin
                adcspi_p <= 1'b0;
                spi_dev <= 2'd0; spi_nbits <= 6'd24; spi_data <= {8'd0, adcspi_word[23:0]};
                spi_rd <= adcspi_word[24]; spi_start <= 1'b1; rs <= R_RAWSPI;
            end
        end
        R_RAWSPI: if (spi_done) begin
            adcspi_rdata <= spi_rdata; adcspi_busy <= 1'b0; rs <= R_RUN;
        end
        R_HALT: ;   // stays here until reinit
        default: rs <= R_HALT;
        endcase
    end
endmodule
`default_nettype wire
