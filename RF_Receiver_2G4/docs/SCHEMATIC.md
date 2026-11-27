# Schematic specification (netlist level)

This is the capture spec for the schematic, sheet by sheet. Pin *names* are
used, not pin numbers. Before capture, check every IC against its current
datasheet and evaluation-board schematic; the evaluation boards are the
reference for all decoupling and bias networks that are only summarised here.

Net naming: `RF_*` 50 Ω single-ended, `IF_*_P/N` 200 Ω differential,
`ADC_D*_P/N` 100 Ω LVDS, power rails as listed on sheet 1.

---

## Sheet 1 — Power

```
J4 9-15 V ─ F1 1.5 A PTC ─ Q1 P-FET reverse protection ─ D2 SMBJ15A ─ VIN (bulk 2x22 µF + 100 µF)
VIN ─ U12 TPS62130 → +1V0      (VCCINT, VCCBRAM)                EN = VIN divider (first)
VIN ─ U14 TPS62130 → +2V3_PRE  ─ U20 LT3045 → +1V8_A  (AD9467 AVDD1, AVDD3)
                               └ U21 TLV75518 → +1V8_D (AD9467 DRVDD, FPGA VCCAUX, VCCADC)
VIN ─ U13 TPS62130 → +3V3_D    (FPGA VCCO 0/14/34, flash, FT230X, osc, LEDs)
                               └ U22 TLV75525 → +2V5_IO (FPGA bank 15 VCCO, ADC LVDS bank)
VIN ─ U15 TPS62130 → +3V8_PRE  ─ U18 LT3045 → +3V3_PLL (U5, U6 all supplies, Y1)
                               └ U19 LT3045 → +3V3_A   (AD9467 AVDD2, SPIVDD; U7; U2)
VIN ─ U16 TPS62130 → +5V6_PRE  ─ U17 LT3045 → +5V_RF   (U1, U3, U4)   EN = FPGA rf_en
```

* **Sequencing (Artix-7, DS181):** +1V0 PG → EN of U14/U21 (+1V8) → PG → EN of
  U13 (+3V3_D) → U22. Analogue LDOs U18–U20 start with their pre-regulators;
  U17 (+5V_RF) waits for the FPGA's `rf_en`.
* TPS62130: 2.2 µH (XFL4020-222), 22 µF out, FSW pin to GND (2.5 MHz, keeps
  ripple far from the 150 MHz IF and the PLL loop bandwidths), SS cap 3.3 nF.
* LT3045: R_SET = V_OUT / 100 µA (5.0 V → 49.9 kΩ, 3.3 V → 33.2 kΩ,
  1.8 V → 18.2 kΩ), C_SET 4.7 µF, C_OUT 10 µF X7R, PGFB to IN for a 300 mV
  headroom check. Ferrite (BLM18PG221) plus 10 µF between each LDO output and
  each IC's supply-pin group.
* Load estimate (verify): +1V0 0.45 A, +1V8_D 0.15 A, +1V8_A 0.30 A,
  +3V3_D 0.20 A, +3V3_A 0.35 A, +3V3_PLL 0.25 A, +5V_RF 0.20 A, +2V5_IO 0.03 A.
  Board total is about 4.5 W, i.e. about 0.45 A from 12 V.

## Sheet 2 — RF front-end (2.4 GHz, 50 Ω GCPW)

```
J1 SMA ─ D1 ESD101 (shunt) ─ C1 10 pF ─ FL1 2450BP ─ U1 HMC8410 ─ U2 HMC624A ─ FL2 2450BP ─┬─ R_BYP 0R ──┬─ U4 ADL5801 RFIN
                                                                                            └─ U3 (DNP) ─┘
```

| Item | Connections |
|---|---|
| D1 | Shunt at J1, on the shortest possible path to the GND via pair |
| FL1/FL2 | Footprint and launch per Johanson layout; GND pads stitched with ≥ 4 vias |
| U1 HMC8410 | RFIN AC-coupled (10 pF). Supply on RFOUT/VDD through a bias tee: 8.2 nH (0402HP) + 100 pF ‖ 10 nF ‖ 1 µF to +5V_RF, then 10 pF DC block on the output. Use the datasheet's bias-resistor option for 65 mA. |
| U2 HMC624A | Serial mode (P/S strap). `SERIN` = spi_mosi, `CLK` = spi_sclk, `LE` = dsa_le, all through 33 Ω series. 10 pF DC blocks on RF1/RF2. Supply +3V3_A. |
| U3 (DNP) | Same circuit as U1. Bypass with the R_BYP 0 Ω pad overlapping the U3 RF pads (stub-free) |
| U4 ADL5801 | RFIN: 50 Ω, 10 pF DC block. LOIP: from the LO network (sheet 3); LOIN AC-grounded with 100 pF. VPOS pins: +5V_RF, each with 100 pF + 0.1 µF. VSET: resistor to GND per the datasheet table for high-IP3 bias (start with the eval-board value). IFOP/IFON: 2 × 470 nH (0603, SRF > 1 GHz) to +5V_RF, then 2 × 1 nF DC blocks to `IF_MIX_P/N`. DETO and other unused pins per datasheet. |

## Sheet 3 — Synthesisers and reference

```
Y1 40 MHz TCXO ─ 0R ─┬─ 51R ─ 100 pF ─ U5 REFIN
                     └─ 51R ─ 100 pF ─ U6 REFIN          (star, < 20 mm each)
```

Both ADF4351s (U5 = LO, U6 = ADC clock):
* AVDD, DVDD, SDVDD, VP, VVCO: +3V3_PLL, each with 10 pF + 0.1 µF at the pin
  and 10 µF per group. VVCO gets its own ferrite.
* RSET = 5.1 kΩ (I_CP = 2.5 mA at code 0111). CE = synth_ce (10 kΩ pull-down).
* CLK = spi_sclk, DATA = spi_mosi, LE = lo_le / clk_le, LD → lo_ld_i / clk_ld_i,
  MUXOUT to a test point.
* CPOUT → loop filter → VTUNE (3rd-order passive). Start values come from
  ADIsimPLL with Icp 2.5 mA and PFD 20 MHz: about 40 kHz bandwidth for U5
  (frac-N) and about 100 kHz for U6 (INT-N, lowest jitter). Register values
  are in [fpga/rtl/gen/adf4351_regs.vh](../fpga/rtl/gen/adf4351_regs.vh).
* **U5 LO output:** RFOUTA+ and RFOUTA− each pulled up to VVCO through 50 Ω.
  RFOUTA+ goes via 100 pF and a 3 dB π-pad (18 Ω series / 300 Ω shunts) to
  ADL5801 LOIP, so +5 dBm out becomes about 0 dBm at the mixer. RFOUTA− goes
  via 100 pF to a 50 Ω load. RFOUTB powered down.
* **U6 ADC clock:** RFOUTA± each pulled up through 50 Ω, then 100 nF AC
  coupling, a 100 Ω differential termination at the AD9467 end and
  `ADC_CLK_P/N` → AD9467 CLK+/CLK−. Route as a 100 Ω differential pair away
  from the IF section. Optional: LMK61E2 footprint (DNP) with 0 Ω selection
  jumpers for a lower-jitter (about 90 fs) clock.

## Sheet 4 — IF chain and ADC

```
IF_MIX_P/N ─ [roofing BPF, 3 resonators] ─ U7 ADL5562 ─ 2x100R ─ [AAF, 4 resonators] ─ 2x 33R ─ AD9467 VIN+/VIN−
                                                                                   └ VCM network
```

**Coupled-resonator band-pass filters (200 Ω differential).** Values are from
`analysis/rf_budget.py`, designed single-ended at 100 Ω (the differential
half-circuit). Differential realisation: series coupling capacitors go in
**both** legs with the **same** value as the single-ended design. Each shunt
resonator goes **line-to-line** as 2 × L (two 68 nH in series; the midpoint
goes to a 0 Ω DNP to GND for common-mode control) with C/2.

| Filter | Series C, each leg | Shunt resonators, line-to-line (L ‖ C) |
|---|---|---|
| Roofing (3-res) | 8.2, 3.9, 3.9, 8.2 pF | 136 nH ‖ 3.9 pF, 136 nH ‖ 4.3 pF, 136 nH ‖ 3.9 pF |
| AAF (4-res) | 8.2, 3.6, 2.7, 3.6, 10 pF | 136 nH ‖ 3.9 pF, 136 nH ‖ 5.1 pF, 136 nH ‖ 5.1 pF, 136 nH ‖ 3.9 pF |

Use C0G capacitors, 2 %, and Coilcraft 0603HP-68N. Shunt-C values are the
unrounded design values halved, then rounded to E24. Board parasitics
(about 0.2–0.4 pF per node) pull the centre frequency down, so tune the shunt
C on the first board with a VNA and the IF SMA test points.

| Item | Connections |
|---|---|
| U7 ADL5562 | Max-gain mode (15.5 dB): VIP1 and VIP2 tied, VIN1 and VIN2 tied, fed from the roofing filter (gives the 200 Ω input). VCC = +3V3_A, ENBL = +3V3_A. VOP/VON → 2 × 100 Ω back-termination → AAF. VCOM decoupled with 0.1 µF. |
| AAF → ADC | 2 × 1 nF DC blocks, then 2 × 33 Ω isolation (kickback), then VIN+/VIN−. 2 × 100 Ω from VIN± to the AD9467 VCM pin (VCM decoupled 0.1 µF) form the 200 Ω termination and set the input common mode. |
| AD9467 U8 | AVDD1/AVDD3 = +1V8_A, AVDD2 = +3V3_A, DRVDD = +1V8_D, SPIVDD = +3V3_A. 0.1 µF per pin + 10 µF per rail. Input range 2.5 Vpp (register 0x18 default; verify). CLK± from sheet 3. CSB (10 kΩ pull-up), SCLK, SDIO (10 kΩ pull-down), PDWN from the FPGA. |
| AD9467 LVDS out | D1/D0 ± … D15/D14 ±, DCO±, OR± → FPGA bank 15 as `ADC_D[k]_P/N` (pair k = D(2k+1)/D(2k)), `ADC_DCO_P/N`, `ADC_OR_P/N`. **No external terminations** (FPGA DIFF_TERM). |

## Sheet 5 — FPGA

* **U9 XC7A35T-1FTG256C.** Bank 15 VCCO = +2V5_IO (all LVDS from the ADC).
  Banks 0, 14, 34 VCCO = +3V3_D. VCCINT/VCCBRAM = +1V0, VCCAUX = +1V8_D.
  VCCADC/GNDADC tied to +1V8_D/GND through a ferrite (XADC unused); VREFP/VREFN
  to GND (internal reference).
* **Decoupling (UG483, per rail, 35T-FTG256):** VCCINT: 1 × 100 µF, 2 × 4.7 µF,
  4 × 0.47 µF. VCCAUX: 1 × 47 µF, 2 × 4.7 µF, 2 × 0.47 µF. VCCBRAM: 1 × 47 µF,
  1 × 0.47 µF. Each VCCO bank: 1 × 47 µF, 2 × 4.7 µF, 4 × 0.47 µF. Check the
  table in UG483 for the exact device/package; the 0402 caps go on the bottom
  directly under the BGA.
* **Configuration:** M[2:0] = 001 (master SPI). IS25LP128F on the dedicated
  CCLK/D00–D03/FCS_B pins. PROGRAM_B 4.7 kΩ pull-up plus a push-button,
  INIT_B 4.7 kΩ pull-up, DONE 330 Ω pull-up plus LED. CFGBVS = VCCO (3.3 V).
  JTAG to J3 (TCK, TMS, TDI, TDO, +3V3_D, GND).
* **Y2** SiT8008 100 MHz → `clk100_i` (MRCC pin, 33 Ω series).
* **U11 FT230XS:** USB-C J2 (CC1/CC2 5.1 kΩ to GND), VCC from VBUS through a
  ferrite, VCCIO = +3V3_D. TXD → uart_rx_i, RXD ← uart_tx_o. CBUS0 = TXLED.
* Slow-control nets: `spi_sclk` fans out to 4 loads (U8, U5, U6, U2), so give
  each branch its own 33 Ω source resistor (or use one driver per load, there
  are spare pins). All are 3.3 V CMOS.
* LEDs D3–D6 from `led[3:0]` through 330 Ω.

## Sheet 6 — Test and debug

* SMA test points (DNP): IF after the mixer, IF at the ADC input (both
  through 0 Ω links), LO, and the 240 MHz ADC clock (through 1 kΩ / 50 Ω pick-offs).
* Test pads on every rail, MUXOUT ×2, LD ×2, and a 2×6 header with the SPI
  bus for an external logic analyser.
