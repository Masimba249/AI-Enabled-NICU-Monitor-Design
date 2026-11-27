# Non-project Vivado build:  vivado -mode batch -source scripts/build.tcl
# (run from the fpga/ directory). Produces build/rx2g4.bit and build/rx2g4.mcs
set part   xc7a35tftg256-1
set top    rx2g4_top
set outdir build
file mkdir $outdir

set rtl {cdc.v async_fifo.v adc_lvds_rx.v adc_calib.v ddc.v capture.v
         spi_master.v ctrl_seq.v uart.v host_if.v rx2g4_top.v}
foreach f $rtl { read_verilog rtl/$f }
read_xdc constr/timing.xdc
read_xdc constr/pins.xdc

synth_design -top $top -part $part -include_dirs rtl -flatten_hierarchy rebuilt
report_utilization -file $outdir/util_synth.rpt
opt_design
place_design
phys_opt_design
route_design
report_timing_summary -max_paths 20 -file $outdir/timing.rpt
report_utilization   -file $outdir/util.rpt
report_cdc           -file $outdir/cdc.rpt
report_drc           -file $outdir/drc.rpt

set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
puts "WNS = $wns ns"
if {$wns < 0} { error "Timing not met (WNS $wns ns)" }

write_bitstream -force $outdir/rx2g4.bit
# 128 Mbit QSPI flash (IS25LP128F / S25FL128S class)
write_cfgmem -force -format mcs -size 16 -interface SPIx4 \
    -loadbit "up 0x0 $outdir/rx2g4.bit" -file $outdir/rx2g4.mcs
