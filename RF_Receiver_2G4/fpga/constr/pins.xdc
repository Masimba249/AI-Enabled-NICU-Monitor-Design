## ---------------------------------------------------------------------------
## rx2g4 -- I/O standards and pin placement
##
## PACKAGE_PIN values are deliberately left as "TBD": they come out of the PCB
## fan-out of the FTG256 BGA (see hardware/fpga_pinmap.csv for the rules each
## signal must satisfy). Fill them in from the layout, then run
##   report_io / report_drc   -- Vivado will refuse to write a bitstream while
## any port is unplaced (DRC UCIO-1), which is the intended safety net.
## ---------------------------------------------------------------------------

## ---- ADC LVDS: ONE HR bank, VCCO = 2.5 V (bank 15 recommended) ------------
## DCO must be on an MRCC (preferred) or SRCC *_P pin of that bank.
set_property IOSTANDARD LVDS_25 [get_ports {adc_dco_p adc_dco_n adc_d_p[*] adc_d_n[*] adc_or_p adc_or_n}]
set_property DIFF_TERM  TRUE    [get_ports {adc_dco_p adc_d_p[*] adc_or_p}]
# set_property PACKAGE_PIN TBD [get_ports adc_dco_p]     ;# bank 15, *_MRCC_P
# set_property PACKAGE_PIN TBD [get_ports {adc_d_p[0]}]  ;# bank 15, any _P
# ... adc_d_p[1..7], adc_or_p (only the _P pin is constrained; _N follows)

## ---- 100 MHz oscillator: 3.3 V bank, MRCC pin --------------------------------
set_property IOSTANDARD LVCMOS33 [get_ports clk100_i]
# set_property PACKAGE_PIN TBD [get_ports clk100_i]      ;# bank 14/34, *_MRCC

## ---- slow control, 3.3 V bank (bank 34 recommended) -------------------------
set_property IOSTANDARD LVCMOS33 [get_ports {spi_sclk spi_mosi adc_sdio adc_csb adc_pdwn clk_le lo_le dsa_le synth_ce clk_ld_i lo_ld_i rf_en}]
set_property SLEW SLOW  [get_ports {spi_sclk spi_mosi adc_sdio adc_csb clk_le lo_le dsa_le}]
set_property DRIVE 4    [get_ports {spi_sclk spi_mosi adc_sdio adc_csb clk_le lo_le dsa_le}]
set_property PULLDOWN TRUE [get_ports {rf_en synth_ce}]   ;# RF off until configured
set_property PULLUP   TRUE [get_ports adc_csb]

## ---- host / UI ----------------------------------------------------------------
set_property IOSTANDARD LVCMOS33 [get_ports {uart_rx_i uart_tx_o led[*]}]
set_property PULLUP TRUE [get_ports uart_rx_i]
