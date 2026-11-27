// System testbench: FPGA top + AD9467, 2x ADF4351 and HMC624A models + a UART host.
//
// Checks
//   1. bring-up sequence completes (synth programming, ADC config, LVDS calib)
//   2. LVDS link is bit-exact: every ADC sample reaching the DSP clock domain is
//      written to adc_rx.txt and compared with adc_tx.txt by check_sim.py
//   3. UART register access, LO retune (R0 value), attenuator, AD9467 SPI read-back
//   4. DDC output (ddc_out.txt) and a capture dump over UART (cap_dump.txt)
`timescale 1ps/1ps
`ifndef TMAX
`define TMAX 80_000_000_000
`endif
module tb_top;
    localparam AW = 10;
    localparam BAUD_DIV = 4;
    localparam real BIT_PS = BAUD_DIV * 10000.0;

    integer errors = 0;
    reg log_rx = 0, log_ddc = 0;
    reg clk100 = 0;
    always #5000 clk100 = ~clk100;

    wire dco_p, dco_n, or_p, or_n;
    wire [7:0] d_p, d_n;
    wire sclk, mosi, sdio, csb, pdwn, clk_le, lo_le, dsa_le, synth_ce, clk_ld, lo_ld, rf_en;
    reg  uart_rx = 1'b1;
    wire uart_tx;
    wire [3:0] led;

    pullup (sdio);

    rx2g4_top #(.AW(AW), .US_DIV(1), .BAUD_DIV(BAUD_DIV), .SPI_HALF(4)) dut (
        .clk100_i(clk100),
        .adc_dco_p(dco_p), .adc_dco_n(dco_n), .adc_d_p(d_p), .adc_d_n(d_n),
        .adc_or_p(or_p), .adc_or_n(or_n),
        .spi_sclk(sclk), .spi_mosi(mosi), .adc_sdio(sdio), .adc_csb(csb), .adc_pdwn(pdwn),
        .clk_le(clk_le), .lo_le(lo_le), .dsa_le(dsa_le), .synth_ce(synth_ce),
        .clk_ld_i(clk_ld), .lo_ld_i(lo_ld), .rf_en(rf_en),
        .uart_rx_i(uart_rx), .uart_tx_o(uart_tx), .led(led)
    );

    adf4351_model #(.NAME("CLK_SYNTH")) u_clk (.ce(synth_ce), .clk(sclk), .data(mosi), .le(clk_le), .ld(clk_ld));
    adf4351_model #(.NAME("LO_SYNTH"))  u_lo  (.ce(synth_ce), .clk(sclk), .data(mosi), .le(lo_le),  .ld(lo_ld));
    dsa_model u_dsa (.clk(sclk), .data(mosi), .le(dsa_le));

    `ifndef JITV
`define JITV 120
`endif
    ad9467_model #(.ODD_FIRST(`ODD_FIRST), .JIT(`JITV)) u_adc (
        .clk_en(clk_ld), .log_en(log_rx), .csb(csb), .sclk(sclk), .sdio(sdio),
        .dco_p(dco_p), .dco_n(dco_n), .d_p(d_p), .d_n(d_n), .or_p(or_p), .or_n(or_n)
    );

    // ---------------------------------------------------------------- UART host
    task send_byte(input [7:0] b);
        integer i;
        begin
            uart_rx = 1'b0; #(BIT_PS);
            for (i = 0; i < 8; i = i + 1) begin uart_rx = b[i]; #(BIT_PS); end
            uart_rx = 1'b1; #(BIT_PS);
        end
    endtask
    task recv_byte(output [7:0] b);
        integer i;
        begin
            @(negedge uart_tx);
            #(BIT_PS * 1.5);
            for (i = 0; i < 8; i = i + 1) begin b[i] = uart_tx; #(BIT_PS); end
        end
    endtask
    task wr_reg(input [7:0] a, input [31:0] v);
        reg [7:0] k;
        begin
            send_byte("W"); send_byte(a);
            send_byte(v[31:24]); send_byte(v[23:16]); send_byte(v[15:8]); send_byte(v[7:0]);
            recv_byte(k);
            if (k != "K") begin $display("FAIL: no ack for write 0x%02h", a); errors = errors + 1; end
        end
    endtask
    task rd_reg(input [7:0] a, output [31:0] v);
        reg [7:0] b0, b1, b2, b3;
        begin
            fork
                begin send_byte("R"); send_byte(a); end
                begin recv_byte(b0); recv_byte(b1); recv_byte(b2); recv_byte(b3); end
            join
            v = {b0, b1, b2, b3};
        end
    endtask

    // ---------------------------------------------------------------- logging
    integer f_rx, f_ddc, f_cap;
    integer n_rx = 0, n_ddc = 0;
    initial begin
        f_rx  = $fopen("adc_rx.txt", "w");
        f_ddc = $fopen("ddc_out.txt", "w");
        f_cap = $fopen("cap_dump.txt", "w");
    end
    always @(posedge dut.dsp_clk) begin
        if (log_rx && dut.x_v && n_rx < 8192) begin
            $fdisplay(f_rx, "%0d %0d", $signed(dut.x0), $signed(dut.x1));
            n_rx = n_rx + 1;
        end
        if (log_ddc && dut.iq_v && n_ddc < 4096) begin
            $fdisplay(f_ddc, "%0d %0d", dut.iq_i, dut.iq_q);
            n_ddc = n_ddc + 1;
        end
    end

    // ---------------------------------------------------------------- trace
    always @(dut.stage) $display("%t seq stage %0d", $realtime, dut.stage);
    always @(posedge dut.cal_done_sys) $display("%t calib done ok=%0d swap=%0d rev=%0d min_eye=%0d",
        $realtime, dut.cal_ok_sys, dut.u_cal.swap, dut.rev_div, dut.u_cal.min_eye);
    always @(posedge dut.adc_locked_sys) $display("%t ADC MMCM locked", $realtime);
    always @(posedge clk_ld) $display("%t CLK synth locked (ADC clock on)", $realtime);
    // ---------------------------------------------------------------- stimulus
    reg [31:0] v;
    reg [7:0] b0, b1, b2, b3;
    integer i;
    initial begin
        $display("---- bring-up ----");
        wait (dut.init_done || dut.init_err);
        if (dut.init_err) begin
            $display("FAIL: init error code 0x%02h at stage %0d", dut.err_code, dut.stage);
            $finish;
        end
        $display("%t init done: min eye %0d taps, swap %0d, rev %0d", $realtime,
                 dut.u_cal.min_eye, dut.u_cal.swap, dut.rev_div);
        for (i = 0; i < 8; i = i + 1)
            $display("   lane %0d: tap %2d  offset %0d", i, dut.dly_tap[5*i +: 5], dut.lane_off[4*i +: 4]);

`ifdef REV_TEST
        // host-side fix for the opposite ISERDES Q ordering: CTRL[5] + reinit
        $display("---- REV_TEST: setting CTRL[5] and re-initialising ----");
        wr_reg(8'h02, 32'h30);
        wait (!dut.init_done);
        wait (dut.init_done || dut.init_err);
        $display("%t re-init done: err %0d, rev %0d, swap %0d, min eye %0d", $realtime,
                 dut.init_err, dut.rev_div, dut.u_cal.swap, dut.u_cal.min_eye);
`endif
        log_rx = 1; log_ddc = 1;

        $display("---- UART ----");
        fork
            begin send_byte("P"); end
            begin recv_byte(b0); end
        join
        if (b0 != "P") begin $display("FAIL: ping"); errors = errors + 1; end
        rd_reg(8'h00, v);
        $display("ID      = 0x%08h", v);
        if (v != 32'h52583234) begin $display("FAIL: ID"); errors = errors + 1; end
        rd_reg(8'h01, v);
        $display("STATUS  = 0x%08h", v);
        if (v[5:0] != 6'b111101) begin $display("FAIL: status bits"); errors = errors + 1; end
        rd_reg(8'h0B, v);  $display("CALINFO = 0x%08h", v);

        // retune to channel 11 -> R0 must be 0x00410060
        wr_reg(8'h06, 32'd11);
        #(20_000_000);
        if (u_lo.r[0] != 32'h00410060) begin
            $display("FAIL: LO R0 = 0x%08h", u_lo.r[0]); errors = errors + 1;
        end else $display("LO retuned to ch 11 (R0 0x%08h) OK", u_lo.r[0]);

        // attenuator 10 dB = code 20
        wr_reg(8'h07, 32'd20);
        #(10_000_000);
        if ((~u_dsa.word & 6'h3F) != 6'd20) begin $display("FAIL: DSA"); errors = errors + 1; end

        // AD9467 chip-ID read through the raw SPI register
        wr_reg(8'h08, 32'h01_8001_00);    // [24]=read, instr 0x8001
        #(20_000_000);
        rd_reg(8'h08, v);
        $display("AD9467 chip ID read = 0x%02h", v[7:0]);
        if (v[7:0] != 8'h50) begin $display("FAIL: ADC SPI readback"); errors = errors + 1; end

        // capture: IQ mode, immediate trigger, 64 pre-trigger samples
        wr_reg(8'h04, 32'd64);
        #(1_000_000);
        wr_reg(8'h02, 32'h1);
        wait (dut.done_sys);
        rd_reg(8'h09, v);
        $display("capture done, trig_addr %0d", v);
        fork
            send_byte("D");
            begin
                for (i = 0; i < (1 << AW); i = i + 1) begin
                    recv_byte(b0); recv_byte(b1); recv_byte(b2); recv_byte(b3);
                    $fdisplay(f_cap, "%0d %0d", $signed({b0, b1}), $signed({b2, b3}));
                end
            end
        join
        $display("dump received (%0d words)", 1 << AW);
        wait (n_ddc >= 4096 && n_rx >= 8192);
        $fclose(f_rx); $fclose(f_ddc); $fclose(f_cap);
        $display("TB errors: %0d", errors);
        $finish;
    end

    initial begin
        #(`TMAX);
        $display("FAIL: timeout");
        $finish;
    end
endmodule
