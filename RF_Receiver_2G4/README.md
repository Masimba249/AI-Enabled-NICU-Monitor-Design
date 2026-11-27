# rx2g4: 2.4 GHz receiver → 240 MSPS ADC → Artix-7

A single 4-layer board. A Wi-Fi-band (2400–2483.5 MHz) superheterodyne
front-end converts to a 150 MHz IF. An AD9467 samples it at 240 MSPS, and an
XC7A35T captures the 8-pair DDR-LVDS stream (480 Mb/s per pair), down-converts
the selected channel to 40 MSPS I/Q, measures power, triggers on packets and
streams snapshots to a PC over USB.

| Headline (baseline build) | |
|---|---|
| Coverage | Wi-Fi ch 1–14, LO 2562–2634 MHz |
| Noise figure / MCS0 sensitivity | 6.2 dB / −91.6 dBm (≈ 10 dB better than 802.11n spec) |
| IIP3 / max input | +4 dBm / −21 dBm (+10 dBm with 31.5 dB attenuator) |
| Image / alias-image rejection | preselectors ≥ 40 dB / IF filters 89–135 dB |
| DDC | 40 MSPS I/Q, 0.001 dB ripple (±9 MHz), 90 dB alias rejection |
| Capture | 32k × 32-bit (819 µs of IQ), pre-trigger, energy trigger, RSSI |

## Repository map

| Path | Contents |
|---|---|
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Block diagram, frequency plan, gain/NF/IP3 budget, FPGA architecture, clocking, bring-up sequence, error codes |
| [docs/SCHEMATIC.md](docs/SCHEMATIC.md) | Netlist-level schematic spec, sheet by sheet (power, RF, PLLs, IF/ADC, FPGA, test) |
| [docs/PCB_LAYOUT.md](docs/PCB_LAYOUT.md) | 4-layer stackup, impedance geometry, floorplan, routing and fab rules |
| [docs/BRINGUP.md](docs/BRINGUP.md) | Step-by-step board bring-up and RF test plan with pass criteria |
| [hardware/BOM.csv](hardware/BOM.csv) | Bill of materials with alternates |
| [hardware/fpga_pinmap.csv](hardware/fpga_pinmap.csv) | Every FPGA port: bank, pin-type rule, destination |
| [analysis/](analysis/) | `rf_budget.py` (frequency plan, spur search, cascade, IF filter synthesis, impedance), `gen_adf4351.py` (PLL registers → RTL header), `gen_ddc_filters.py` (DDC coefficients → RTL header), `check_sim.py` (simulation checker) |
| [fpga/rtl/](fpga/rtl/) | Verilog: LVDS receiver + calibration, CDC FIFO, DDC, capture, SPI, bring-up sequencer, UART host interface, top |
| [fpga/constr/](fpga/constr/) | `timing.xdc` (clocks, CDC, config), `pins.xdc` (I/O standards; package pins are TBD from layout) |
| [fpga/scripts/build.tcl](fpga/scripts/build.tcl) | Non-project Vivado build → `.bit` + QSPI `.mcs` |
| [fpga/sim/](fpga/sim/) | System testbench with AD9467 / ADF4351 / HMC624A models and primitive models for Icarus |
| [host/rx2g4.py](host/rx2g4.py) | PC client: status, tune, attenuate, RSSI, capture/plot, ADC registers, linkcheck |

## Reproduce

```sh
cd analysis
python rf_budget.py        # -> results/rf_budget.txt
python gen_adf4351.py      # -> fpga/rtl/gen/adf4351_regs.vh
python gen_ddc_filters.py  # -> fpga/rtl/gen/ddc_coeffs.vh
cd ../fpga/sim
./run_sim.sh 1             # Icarus Verilog system sim + checks (~10-15 min)
cd ..
vivado -mode batch -source scripts/build.tcl   # after filling pins.xdc
```

## Verification status

System simulation in Icarus Verilog: full FPGA top level, behavioural models
of the AD9467 (SPI + DDR LVDS with per-lane skew 0–420 ps and 120 ps edge
jitter, DCO edge-aligned), both ADF4351s, the HMC624A and a UART host. Two
configurations, both **PASS** on the final RTL:

| Check | DDR odd-bit-first | DDR even-bit-first + opposite ISERDES order (CTRL[5] set by host) |
|---|---|---|
| Bring-up sequence, PLL register words, lock waits | pass | pass (plus re-init) |
| LVDS calibration | eye 16 taps on every lane, `swap`=1 found | eye 16 taps, `swap`=0 found |
| ADC → DSP link, bit-exact | 16,355 samples, 0 errors | 16,354 samples, 0 errors |
| DDC tone (+2 MHz) / gain error | +2.004 MHz / −0.01 dB | +2.004 MHz / −0.01 dB |
| Mixer image / interferer (−45 MHz → −5 MHz alias) | −108 / −96 dBc | −101 / −94 dBc |
| UART: ID, status, LO retune (R0 = 0x00410060), attenuator, AD9467 ID read (0x50) | pass | pass |
| Capture (64 pre-trigger) + 4 KB dump over UART, phase continuity | pass | pass |

Run with `fpga/sim/run_sim.sh 1`. The second configuration uses
`-DODD_FIRST=0 -DISERDES_Q1_OLDEST -DREV_TEST`.

## What is not done yet (needs CAD/lab tools not available here)

1. **Schematic and PCB in your CAD tool.** The capture spec, stackup, rules
   and floorplan are complete, but there are no Altium/KiCad files or Gerbers.
2. **FPGA package pins.** `pins.xdc` has the I/O standards and the bank rules;
   the `PACKAGE_PIN`s must come from the BGA fan-out. Vivado will refuse to
   write a bitstream until they are set (UCIO-1). This is intentional.
3. **Vivado synthesis/timing closure** has not been run (no Vivado on this
   machine). Highest-risk path: the 12-way time-shared FIR in `ddc.v` at
   120 MHz on a −1 part. If it fails timing, add a pipeline stage to the
   coefficient multiplexer.
4. **Datasheet confirmation.** Device numbers in `rf_budget.py` and register
   addresses (AD9467 0x0D/0x14/0xFF, HMC624A control polarity) are typical
   values from memory, marked for checking. Loop-filter values must come from
   ADIsimPLL.
5. **ISERDES sample ordering** is set by a host register and confirmed once
   on hardware with `rx2g4.py linkcheck` (the ADC test patterns can't reveal
   it; see ARCHITECTURE.md).
