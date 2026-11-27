#!/bin/sh
# Usage: ./run_sim.sh [ODD_FIRST=0|1] [extra iverilog defines, e.g. -DISERDES_Q1_OLDEST]
set -e
cd "$(dirname "$0")"
ODD=${1:-1}; shift || true
RTL=../rtl
iverilog -g2012 -Wall -Wno-timescale -Wno-implicit-dimensions -Wno-portbind -Wno-sensitivity-entire-array \
  -DODD_FIRST=$ODD "$@" -I $RTL -s tb_top -o tb_top.vvp \
  models/xilinx_models.v board_models.v tb_top.v \
  $RTL/cdc.v $RTL/async_fifo.v $RTL/adc_lvds_rx.v $RTL/adc_calib.v $RTL/ddc.v \
  $RTL/capture.v $RTL/spi_master.v $RTL/ctrl_seq.v $RTL/uart.v $RTL/host_if.v $RTL/rx2g4_top.v
vvp -n tb_top.vvp | tee sim.log
python ../../analysis/check_sim.py .
