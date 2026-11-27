## ---------------------------------------------------------------------------
## rx2g4 -- timing constraints (XC7A35T-1FTG256C)
## ---------------------------------------------------------------------------

## Board oscillator, 100 MHz
create_clock -name clk100 -period 10.000 [get_ports clk100_i]

## AD9467 DCO, 240 MHz (BUFIO / BUFR / MMCM #2 derive from it)
create_clock -name adc_dco -period 4.167 [get_ports adc_dco_p]

## Named handles for the derived clocks
set sys_clk [get_clocks -of_objects [get_pins u_mmcm_sys/CLKOUT0]]
set ref_clk [get_clocks -of_objects [get_pins u_mmcm_sys/CLKOUT1]]
set dsp_clk [get_clocks -of_objects [get_pins u_mmcm_adc/CLKOUT0]]
set div_clk [get_clocks -of_objects [get_pins u_rx/u_bufr/O]]

## ---------------------------------------------------------------------------
## ADC data inputs
## The sampling point of every lane is found at run time by adc_calib (IDELAY
## eye scan), so static input-delay analysis of the DDR data is not meaningful.
## The IOB -> IDELAY -> ISERDES path is fixed silicon; no fabric path exists.
## ---------------------------------------------------------------------------
set_false_path -from [get_ports {adc_d_p[*] adc_or_p}]

## ---------------------------------------------------------------------------
## Clock-domain crossings
## Every crossing goes through cdc.v synchronisers (ASYNC_REG), sync_bus
## hold registers or the Gray-coded async_fifo. Bound the data-path delay to
## one destination period instead of cutting the paths completely.
## ---------------------------------------------------------------------------
proc cdc_max {from to} {
    set p [get_property PERIOD $to]
    set_max_delay -datapath_only -from $from -to $to $p
}
cdc_max $sys_clk $div_clk
cdc_max $div_clk $sys_clk
cdc_max $sys_clk $dsp_clk
cdc_max $dsp_clk $sys_clk
cdc_max $div_clk $dsp_clk
cdc_max $dsp_clk $div_clk

## BRAM read port (sys) vs write port (dsp): different clocks, true dual-port,
## the host only reads after 'done' -> no timing relationship required.
set_false_path -from $dsp_clk -to [get_cells -hier -filter {NAME =~ u_cap/rdata_reg*}]

## ---------------------------------------------------------------------------
## Slow I/O (SPI, lock detects, UART, LEDs): asynchronous to everything,
## sampled through synchronisers or driven at <= 5 MHz.
## ---------------------------------------------------------------------------
set_false_path -from [get_ports {clk_ld_i lo_ld_i uart_rx_i adc_sdio}]
set_false_path -to   [get_ports {spi_sclk spi_mosi adc_sdio adc_csb adc_pdwn clk_le lo_le dsa_le synth_ce rf_en uart_tx_o led[*]}]

## ---------------------------------------------------------------------------
## Configuration
## ---------------------------------------------------------------------------
set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 4 [current_design]
set_property BITSTREAM.CONFIG.CONFIGRATE 33 [current_design]
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
set_property CONFIG_MODE SPIx4 [current_design]
