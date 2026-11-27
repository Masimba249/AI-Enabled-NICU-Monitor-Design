// 2.4 GHz receiver board -- Artix-7 (XC7A35T-1FTG256C) top level.
//
// Clock domains
//   sys_clk  100 MHz  from the 100 MHz board oscillator via MMCM #1
//   ref_clk  200 MHz  MMCM #1, IDELAYCTRL reference
//   clk_div  120 MHz  BUFR(DCO)/2, ISERDES CLKDIV + calibration (regional)
//   dsp_clk  120 MHz  MMCM #2 locked to the ADC DCO, DDC + capture (global)
//
// Data path
//   AD9467 LVDS -> adc_lvds_rx -> async_fifo -> ddc -> capture BRAM -> host_if/UART
`timescale 1ps/1ps
`default_nettype none
module rx2g4_top #(
    parameter AW       = 15,       // capture depth 32k words
    parameter US_DIV   = 100,      // sys clocks per microsecond (sim may shrink)
    parameter BAUD_DIV = 50,       // 2 Mbaud
    parameter SPI_HALF = 10        // 5 MHz SPI
) (
    input  wire       clk100_i,

    // AD9467 LVDS
    input  wire       adc_dco_p, adc_dco_n,
    input  wire [7:0] adc_d_p,   adc_d_n,
    input  wire       adc_or_p,  adc_or_n,

    // slow control (3.3 V bank)
    output wire       spi_sclk,
    output wire       spi_mosi,
    inout  wire       adc_sdio,
    output wire       adc_csb,
    output wire       adc_pdwn,
    output wire       clk_le,
    output wire       lo_le,
    output wire       dsa_le,
    output wire       synth_ce,      // both ADF4351 CE pins
    input  wire       clk_ld_i,
    input  wire       lo_ld_i,
    output wire       rf_en,         // enables the +5 V_RF LDO (LNA, mixer)

    // host
    input  wire       uart_rx_i,
    output wire       uart_tx_o,
    output wire [3:0] led
);
    // ================================================================ clocks
    wire clk100_ib, sys_fb, sys_clk_u, ref_clk_u, sys_locked;
    wire sys_clk, ref_clk;
    IBUF u_ib100 (.I(clk100_i), .O(clk100_ib));
    MMCME2_BASE #(
        .CLKIN1_PERIOD(10.0), .DIVCLK_DIVIDE(1), .CLKFBOUT_MULT_F(10.0),
        .CLKOUT0_DIVIDE_F(10.0), .CLKOUT1_DIVIDE(5)
    ) u_mmcm_sys (
        .CLKIN1(clk100_ib), .CLKFBIN(sys_fb), .CLKFBOUT(sys_fb),
        .CLKOUT0(sys_clk_u), .CLKOUT1(ref_clk_u),
        .CLKOUT0B(), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(), .CLKOUT3(), .CLKOUT3B(),
        .CLKOUT4(), .CLKOUT5(), .CLKOUT6(), .CLKFBOUTB(),
        .LOCKED(sys_locked), .PWRDWN(1'b0), .RST(1'b0)
    );
    BUFG u_bg_sys (.I(sys_clk_u), .O(sys_clk));
    BUFG u_bg_ref (.I(ref_clk_u), .O(ref_clk));

    wire sys_rst;
    rst_sync u_rs_sys (.clk(sys_clk), .arst(~sys_locked), .rst(sys_rst));

    // IDELAYCTRL (one per bank group using IDELAYs; Vivado replicates by group)
    wire dly_rdy;
    (* IODELAY_GROUP = "ADC_DLY" *)
    IDELAYCTRL u_dlyctrl (.REFCLK(ref_clk), .RST(sys_rst), .RDY(dly_rdy));

    // ================================================================ control
    wire [7:0] ctrl;
    wire iserdes_rev;          // host CTRL[5]: ISERDES Q order reversed
    wire adc_rx_rst = ctrl[0];

    // ================================================================ ADC capture
    wire clk_div, dco_ibuf, rst_div;
    wire [8:0]  dly_ld;
    wire [44:0] dly_tap;
    wire [35:0] lane_off, nib;
    wire        cal_swap;
    wire [5:0]  cal_min_eye;
    wire [15:0] s0, s1;
    wire        or0, or1;
    wire        rev_div;

    adc_lvds_rx #(.NL(8)) u_rx (
        .dco_p(adc_dco_p), .dco_n(adc_dco_n), .d_p(adc_d_p), .d_n(adc_d_n),
        .or_p(adc_or_p), .or_n(adc_or_n),
        .arst(adc_rx_rst), .clk_div(clk_div), .dco_ibuf(dco_ibuf), .rst_div(rst_div),
        .dly_ld(dly_ld), .dly_tap(dly_tap), .lane_off(lane_off),
        .rev(rev_div), .swap(cal_swap),
        .nib(nib), .s0(s0), .s1(s1), .or0(or0), .or1(or1)
    );

    // MMCM #2: 240 MHz DCO -> 120 MHz global DSP clock
    wire adc_fb, dsp_clk_u, dsp_clk, adc_locked;
    MMCME2_BASE #(
        .CLKIN1_PERIOD(4.1667), .DIVCLK_DIVIDE(1), .CLKFBOUT_MULT_F(4.0),
        .CLKOUT0_DIVIDE_F(8.0)
    ) u_mmcm_adc (
        .CLKIN1(dco_ibuf), .CLKFBIN(adc_fb), .CLKFBOUT(adc_fb),
        .CLKOUT0(dsp_clk_u),
        .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(), .CLKOUT3(),
        .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(), .CLKFBOUTB(),
        .LOCKED(adc_locked), .PWRDWN(1'b0), .RST(adc_rx_rst)
    );
    BUFG u_bg_dsp (.I(dsp_clk_u), .O(dsp_clk));
    wire dsp_rst;
    rst_sync u_rs_dsp (.clk(dsp_clk), .arst(~adc_locked | adc_rx_rst), .rst(dsp_rst));

    // ---- calibration engine (clk_div domain)
    wire cal_start_sys, cal_start_div, cal_done_div, cal_done_sys, cal_ok_div, cal_ok_sys;
    wire [1:0] cal_cmd_sys;
    wire [1:0] cal_cmd_div;
    sync_pulse u_sp_cs (.clk_a(sys_clk), .pulse_a(cal_start_sys), .clk_b(clk_div), .pulse_b(cal_start_div));
    sync_bit u_sb_cc0 (.clk(clk_div), .d(cal_cmd_sys[0]), .q(cal_cmd_div[0]));
    sync_bit u_sb_cc1 (.clk(clk_div), .d(cal_cmd_sys[1]), .q(cal_cmd_div[1]));
    sync_bit u_sb_rev (.clk(clk_div), .d(iserdes_rev), .q(rev_div));

    adc_calib #(.NL(8)) u_cal (
        .clk(clk_div), .rst(rst_div), .start(cal_start_div), .cmd(cal_cmd_div),
        .busy(), .done(cal_done_div), .ok(cal_ok_div),
        .nib(nib), .s0(s0), .s1(s1),
        .dly_ld(dly_ld), .dly_tap(dly_tap), .lane_off(lane_off),
        .swap(cal_swap), .min_eye(cal_min_eye)
    );
    sync_pulse u_sp_cd (.clk_a(clk_div), .pulse_a(cal_done_div), .clk_b(sys_clk), .pulse_b(cal_done_sys));
    sync_bit   u_sb_ok (.clk(sys_clk), .d(cal_ok_div), .q(cal_ok_sys));

    // ---- clk_div -> dsp_clk FIFO
    wire [33:0] f_rd;
    wire        f_empty;
    async_fifo #(.W(34), .AW(4)) u_fifo (
        .wclk(clk_div), .wrst(rst_div), .wen(1'b1), .wdata({or0, or1, s0, s1}), .wfull(),
        .rclk(dsp_clk), .rrst(dsp_rst), .ren(1'b1), .rdata(f_rd), .rempty(f_empty)
    );
    reg        x_v = 1'b0;
    reg [15:0] x0 = 0, x1 = 0;
    reg        x_or = 1'b0;
    always @(posedge dsp_clk) begin
        x_v  <= ~f_empty & ~dsp_rst;
        x0   <= f_rd[31:16];
        x1   <= f_rd[15:0];
        x_or <= ~f_empty & (f_rd[33] | f_rd[32]);
    end

    // ================================================================ DSP
    wire               iq_v;
    wire signed [15:0] iq_i, iq_q;
    ddc u_ddc (.clk(dsp_clk), .rst(dsp_rst), .i_valid(x_v), .i_s0(x0), .i_s1(x1),
               .o_valid(iq_v), .o_i(iq_i), .o_q(iq_q));

    // host settings -> dsp domain (quasi-static, periodic snapshot)
    wire        cap_arm_sys, cap_arm_dsp, cap_mode_sys, trig_mode_sys, clr_or_sys, clr_or_dsp;
    wire [31:0] thresh_sys;
    wire [AW-1:0] pretrig_sys;
    wire [33+AW:0] cfg_dsp;
    reg  [3:0]  snap_cnt = 0;
    always @(posedge sys_clk) snap_cnt <= snap_cnt + 1'b1;
    sync_bus #(.W(34+AW)) u_cfg (.clk_a(sys_clk), .load_a(snap_cnt == 0),
        .data_a({cap_mode_sys, trig_mode_sys, thresh_sys, pretrig_sys}),
        .clk_b(dsp_clk), .data_b(cfg_dsp), .upd_b());
    sync_pulse u_sp_arm (.clk_a(sys_clk), .pulse_a(cap_arm_sys), .clk_b(dsp_clk), .pulse_b(cap_arm_dsp));
    sync_pulse u_sp_clr (.clk_a(sys_clk), .pulse_a(clr_or_sys), .clk_b(dsp_clk), .pulse_b(clr_or_dsp));

    wire          cap_armed, cap_done, rssi_upd;
    wire [AW-1:0] trig_addr_dsp;
    wire [31:0]   rssi_dsp;
    wire [AW-1:0] raddr;
    wire [31:0]   rdata;
    capture #(.AW(AW)) u_cap (
        .clk(dsp_clk), .rst(dsp_rst),
        .iq_valid(iq_v), .iq_i(iq_i), .iq_q(iq_q),
        .raw_valid(x_v), .raw_s0(x0), .raw_s1(x1),
        .arm(cap_arm_dsp), .mode(cfg_dsp[33+AW]), .trig_mode(cfg_dsp[32+AW]),
        .thresh(cfg_dsp[31+AW:AW]), .pretrig(cfg_dsp[AW-1:0]),
        .armed(cap_armed), .done(cap_done), .trig_addr(trig_addr_dsp),
        .rssi(rssi_dsp), .rssi_upd(rssi_upd),
        .rclk(sys_clk), .raddr(raddr), .rdata(rdata)
    );

    reg or_sticky = 1'b0;
    always @(posedge dsp_clk)
        if (clr_or_dsp) or_sticky <= 1'b0; else if (x_or) or_sticky <= 1'b1;

    // dsp -> sys status
    wire [31:0]   rssi_sys;
    wire [AW-1:0] trig_addr_sys;
    wire          armed_sys, done_sys, or_sys, adc_locked_sys, dly_rdy_sys;
    reg  [3:0]    snap_dsp = 0;
    always @(posedge dsp_clk) snap_dsp <= snap_dsp + 1'b1;
    sync_bus #(.W(32)) u_rssi (.clk_a(dsp_clk), .load_a(rssi_upd), .data_a(rssi_dsp),
                               .clk_b(sys_clk), .data_b(rssi_sys), .upd_b());
    sync_bus #(.W(AW)) u_ta (.clk_a(dsp_clk), .load_a(snap_dsp == 0), .data_a(trig_addr_dsp),
                             .clk_b(sys_clk), .data_b(trig_addr_sys), .upd_b());
    sync_bit u_sb_ar (.clk(sys_clk), .d(cap_armed),  .q(armed_sys));
    sync_bit u_sb_dn (.clk(sys_clk), .d(cap_done),   .q(done_sys));
    sync_bit u_sb_or (.clk(sys_clk), .d(or_sticky),  .q(or_sys));
    sync_bit u_sb_lk (.clk(sys_clk), .d(adc_locked), .q(adc_locked_sys));
    sync_bit u_sb_dr (.clk(sys_clk), .d(dly_rdy),    .q(dly_rdy_sys));

    // calibration info clk_div -> sys
    wire [127:0] calv_sys;
    reg  [3:0]   snap_div = 0;
    always @(posedge clk_div) snap_div <= snap_div + 1'b1;
    sync_bus #(.W(128)) u_calinfo (.clk_a(clk_div), .load_a(snap_div == 0),
        .data_a({rev_div, cal_swap, cal_min_eye, 8'd0, lane_off[31:0], 17'd0, dly_tap[44:30], 2'd0, dly_tap[29:0], 16'd0}),
        .clk_b(sys_clk), .data_b(calv_sys), .upd_b());

    // ================================================================ slow control
    wire clk_ld, lo_ld;
    sync_bit u_sb_cl (.clk(sys_clk), .d(clk_ld_i), .q(clk_ld));
    sync_bit u_sb_ll (.clk(sys_clk), .d(lo_ld_i),  .q(lo_ld));

    wire        spi_start, spi_done, spi_rd;
    wire [1:0]  spi_dev;
    wire [5:0]  spi_nbits;
    wire [31:0] spi_data;
    wire [7:0]  spi_rdata;
    wire        sdio_o, sdio_oe, sdio_i;
    spi_master #(.HALF(SPI_HALF)) u_spi (
        .clk(sys_clk), .rst(sys_rst), .start(spi_start), .dev(spi_dev), .nbits(spi_nbits),
        .data(spi_data), .rd(spi_rd), .busy(), .done(spi_done), .rdata(spi_rdata),
        .sclk(spi_sclk), .mosi(spi_mosi), .sdio_o(sdio_o), .sdio_oe(sdio_oe), .sdio_i(sdio_i),
        .adc_csb(adc_csb), .le_clk(clk_le), .le_lo(lo_le), .le_dsa(dsa_le)
    );
    IOBUF u_iob_sdio (.I(sdio_o), .T(~sdio_oe), .O(sdio_i), .IO(adc_sdio));

    wire [3:0]  channel;
    wire        chan_req, atten_req, reinit, adcspi_req, adcspi_busy;
    wire [5:0]  atten;
    wire [24:0] adcspi_word;
    wire [7:0]  adcspi_rdata;
    wire [3:0]  stage;
    wire        init_done, init_err;
    wire [7:0]  err_code;

    ctrl_seq #(.US_DIV(US_DIV)) u_seq (
        .clk(sys_clk), .rst(sys_rst),
        .clk_ld(clk_ld), .lo_ld(lo_ld), .adc_locked(adc_locked_sys), .idelay_rdy(dly_rdy_sys),
        .cal_start(cal_start_sys), .cal_cmd(cal_cmd_sys), .cal_done(cal_done_sys), .cal_ok(cal_ok_sys),
        .ctrl(ctrl),
        .channel(channel), .chan_req(chan_req), .dsa_code(atten), .dsa_req(atten_req),
        .reinit_req(reinit), .adcspi_req(adcspi_req), .adcspi_word(adcspi_word),
        .adcspi_rdata(adcspi_rdata), .adcspi_busy(adcspi_busy),
        .stage(stage), .init_done(init_done), .init_err(init_err), .err_code(err_code),
        .spi_start(spi_start), .spi_dev(spi_dev), .spi_nbits(spi_nbits), .spi_data(spi_data),
        .spi_rd(spi_rd), .spi_done(spi_done), .spi_rdata(spi_rdata)
    );
    assign synth_ce = ctrl[2];
    assign adc_pdwn = ctrl[3];
    assign rf_en    = ctrl[4];

    wire [31:0] status = {8'd0, err_code, stage, 2'd0, adcspi_busy, or_sys,
                          armed_sys, done_sys, cal_ok_sys, adc_locked_sys,
                          lo_ld, clk_ld, init_err, init_done};

    host_if #(.AW(AW), .BAUD_DIV(BAUD_DIV)) u_host (
        .clk(sys_clk), .rst(sys_rst), .uart_rx_i(uart_rx_i), .uart_tx_o(uart_tx_o),
        .cap_arm(cap_arm_sys), .cap_mode(cap_mode_sys), .trig_mode(trig_mode_sys),
        .thresh(thresh_sys), .pretrig(pretrig_sys),
        .channel(channel), .chan_req(chan_req), .atten(atten), .atten_req(atten_req),
        .clr_or(clr_or_sys), .reinit(reinit), .iserdes_rev(iserdes_rev), .adcspi_req(adcspi_req), .adcspi_word(adcspi_word),
        .status(status), .rssi(rssi_sys), .trig_addr(trig_addr_sys),
        .calinfo({22'd0, calv_sys[127:126], 2'd0, calv_sys[125:120]}),
        .taps_lo(calv_sys[47:16]), .taps_hi(calv_sys[79:48]), .offsets(calv_sys[111:80]),
        .adcspi_rdata(adcspi_rdata), .adcspi_busy(adcspi_busy),
        .raddr(raddr), .rdata(rdata)
    );

    // ================================================================ LEDs
    reg [26:0] hb = 0;
    always @(posedge sys_clk) hb <= hb + 1'b1;
    assign led = {hb[26], armed_sys, init_err, init_done};
endmodule
`default_nettype wire
