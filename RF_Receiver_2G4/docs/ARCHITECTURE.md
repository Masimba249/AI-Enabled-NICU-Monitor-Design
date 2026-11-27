# 2.4 GHz Receiver + ADC + Artix-7 — System Architecture

All numbers in this file are produced by scripts in [analysis/](../analysis/);
re-run them after any component change (see [README](../README.md)).

## 1. What the board does

Antenna (SMA) → filter → amplify → filter → **mix down to a 150 MHz IF** → filter
→ amplify → anti-alias filter → **AD9467 16-bit ADC at 240 MSPS** → **DDR LVDS
(8 pairs, 480 Mb/s each)** → **Artix-7**. The FPGA captures that data stream,
digitally down-converts the chosen Wi-Fi channel to complex baseband (40 MSPS
I/Q), measures signal power, triggers on packets and streams snapshots to a PC.

```
           2.4-2.4835 GHz                                   150 MHz IF (200 ohm diff)
 SMA ─ESD─[BPF1]─[LNA]─[DSA]─[BPF2]─(opt. gain)─[MIXER]─[ROOF BPF]─[IF AMP]─[AAF BPF]─[ADC]
                  HMC8410 HMC624A                 ADL5801  3-res LC  ADL5562   4-res LC  AD9467
                                                    ▲                                     ▲ 240 MHz
                                      LO 2562-2622  │                                     │
             40 MHz TCXO ──┬── ADF4351 #2 (LO) ─────┘          ADF4351 #1 (240 MHz) ──────┘
                           └──────────────────────────────────────────┘
                                                                   DCO + 8x D + OR (LVDS)
                                                                          │
             ┌───────────────────────── XC7A35T ──────────────────────────▼─────────────────┐
             │ IDELAY+ISERDES 1:4 ─ calib ─ FIFO ─ NCO mix ─ HB/2 ─ FIR/3 ─ RSSI/trigger ─ BRAM│
             │ SPI master + bring-up sequencer (ADF4351 x2, AD9467, HMC624A)      UART 2 Mbaud │
             └────────────────────────────────────────────────────────────────────────────────┘
```

## 2. Frequency plan (why 150 MHz IF and 240 MSPS)

| Choice | Reason |
|---|---|
| High-side LO, **LO = f_c + 150 MHz** (2562–2622 MHz) | Image at f_c + 300 MHz (2712–2772 MHz) is far outside the band, so two cheap ceramic filters reject it. |
| IF **150 MHz** | The half-IF (2×2) spur lands at f_c + 75 MHz, i.e. ≥ 2487 MHz, which is outside the 2400–2483.5 MHz band for every channel. Lower IFs (70, 140 MHz) put it in-band or bring the image too close. |
| **Fs = 240 MSPS**, IF in 2nd Nyquist zone | 150 MHz aliases to 90 MHz = **3/8·Fs**, so the NCO is an exact 8-entry LUT with no phase-accumulator spurs. The high-side-LO spectral inversion and the 2nd-zone inversion cancel, so baseband is not mirrored. |
| ADC harmonics | HD2 folds to 40–80 MHz and HD3 to 0–60 MHz, both outside the 80–100 MHz alias channel. |
| PFD 20 MHz for both PLLs | ADF4351 frac-N PFD limit is 32 MHz; 20 MHz with MOD = 20 gives a 1 MHz raster. ADC clock = 3840/16 MHz, integer-N. |

Mixer spur search (order ≤ 6, RF over the preselector passband): only the 2×2
spur (2482–2510 MHz for ch 1–6) and a 3×3 at the filter edge fall in the IF
channel. 2482–2483.5 MHz is the only in-band overlap, for channel 1 only.

## 3. Level, noise and linearity budget

Baseline build (optional 2nd gain stage not fitted, DSA at 0 dB). From
`analysis/results/rf_budget.txt`:

| Parameter | Value |
|---|---|
| Gain antenna → ADC | 27.3 dB |
| Noise figure | **6.2 dB** |
| IIP3 (antenna-referred) | +4.1 dBm |
| ADC full scale at the antenna | −21.4 dBm (+10 dBm with 31.5 dB of attenuation) |
| Noise floor in 16.6 MHz | −95.6 dBm |
| Sensitivity, MCS0 (4 dB SNR) | **−91.6 dBm** (802.11n requires −82 dBm) |
| Sensitivity, MCS7 (25 dB SNR) | −70.6 dBm (802.11n requires −64 dBm) |
| Front-end noise above the ADC floor | 3.7 dB |
| ADC SNR incl. 306 fs clock jitter | 69.3 dBFS (jitter limits it to 70.8 dB) |

With the optional gain stage (U3) fitted: NF 3.3 dB, MCS0 sensitivity −94.6 dBm,
IIP3 −9.7 dBm, ADC full scale at the antenna −35 dBm. Fit it for weak-signal
work; leave it out near access points.

### IF filters (alias protection)
In the 2nd Nyquist zone, input at **80–100 MHz aliases straight onto the wanted
channel**. A mixer output there corresponds to a strong signal about 50–70 MHz
above the tuned channel. Two coupled-resonator LC band-pass filters (132–170 MHz;
every inductor is the same 68 nH part) give:

| Frequency | Combined rejection |
|---|---|
| 80 MHz | 135 dB |
| 90 MHz | 112 dB |
| 100 MHz | 89 dB |
| 120 MHz | 37 dB |
| 330 / 390 MHz (3rd zone) | 53 / 58 dB, plus about 40 dB from the RF preselectors because these come from RF 180–240 MHz off-channel |

Insertion loss is 3.0 dB in total, and passband ripple is under 1 dB between 140 and 160 MHz.

## 4. Digital architecture (FPGA)

| Block | File | Notes |
|---|---|---|
| LVDS receiver | [adc_lvds_rx.v](../fpga/rtl/adc_lvds_rx.v) | IBUFDS (DIFF_TERM) → IDELAYE2 (VAR_LOAD, 78 ps/tap) → ISERDESE2 1:4 DDR. CLK = BUFIO(DCO), CLKDIV = BUFR/2. Word alignment uses a 12-bit fabric window per lane, so it tolerates ±2 UI of skew without BITSLIP. |
| Link calibration | [adc_calib.v](../fpga/rtl/adc_calib.v) | Per-lane eye scan over 32 taps, done twice: with the word-toggle pattern (shows sample boundaries) and with the checkerboard pattern (shows mid-sample boundaries). The tap goes to the centre of the longest run that is good in both scans. Then word alignment. Then the +FS pattern decides the DDR edge order (`swap`). The ISERDES Q ordering (CTRL[5]) can't be seen with any constant-per-pair test pattern, so it is set once from the host with `rx2g4.py linkcheck` (CW tone; wrong ordering gives a −0.9 dBc mirror at Fs/2 − f). |
| CDC | [async_fifo.v](../fpga/rtl/async_fifo.v), [cdc.v](../fpga/rtl/cdc.v) | BUFR domain → global 120 MHz from MMCM #2 (locked to the DCO): same frequency, unknown phase. |
| DDC | [ddc.v](../fpga/rtl/ddc.v) | Exact 3/8·Fs NCO, 19-tap polyphase half-band (/2), 36-tap FIR (/3) with 12 time-shared multipliers per rail. Output is 40 MSPS 16-bit I/Q. Composite ripple 0.001 dB (±9 MHz), alias rejection 90 dB, mixer-image rejection 94 dB. |
| Capture | [capture.v](../fpga/rtl/capture.v) | 32k × 32-bit BRAM (819 µs of IQ or 137 µs of raw 240 MSPS), pre-trigger, energy-detect trigger, RSSI (mean \|x\|² over 4096 samples). |
| Control | [ctrl_seq.v](../fpga/rtl/ctrl_seq.v), [spi_master.v](../fpga/rtl/spi_master.v) | ROM-programmed bring-up sequencer (section 5) plus runtime retune, attenuator and raw ADC-register access. |
| Host | [host_if.v](../fpga/rtl/host_if.v), [uart.v](../fpga/rtl/uart.v) | 2 Mbaud binary protocol and register map; client is [host/rx2g4.py](../host/rx2g4.py). |

Estimated resources on XC7A35T: about 36 DSP48 of 90 (mixer 4, half-band 12,
FIR/3 24, power 2), 32 of 50 BRAM36 for the capture buffer, and a few thousand LUTs.

### Clocks
| Clock | Source | Frequency | Domain |
|---|---|---|---|
| sys_clk | 100 MHz XO → MMCM #1 | 100 MHz | UART, SPI, sequencer, BRAM read |
| ref_clk | MMCM #1 | 200 MHz | IDELAYCTRL |
| clk_io | DCO → BUFIO | 240 MHz | ISERDES CLK only |
| clk_div | DCO → BUFR ÷2 | 120 MHz | ISERDES CLKDIV, calibration |
| dsp_clk | DCO → MMCM #2 | 120 MHz | DDC, capture |

## 5. Bring-up order (performed by the FPGA on every power-up)

1. Enable +5 V_RF and the synthesiser CE pins, then wait 20 ms.
2. ADF4351 #1 R5…R0 → 240 MHz, then wait for lock detect.
3. AD9467 soft reset, two's-complement output, word-toggle test pattern.
4. Release the LVDS receiver, then wait for MMCM #2 lock and IDELAYCTRL RDY.
5. Calibrate: eye scan (toggle) → eye scan (checkerboard) → align → +FS verify (DDR edge order).
6. ADC to normal data. ADF4351 #2 R5…R1, then R0 for the selected channel; wait for lock.
7. Program the attenuator and raise READY (LED0).

Error codes, readable in STATUS[23:16]: for a timeout, the ROM address of the
WAIT that timed out. 0x09 = ADC-clock PLL did not lock, 0x11 = no DCO / MMCM #2
did not lock, 0x12 = IDELAYCTRL not ready, 0x3B = LO PLL did not lock at
bring-up, 0x47 = LO PLL did not lock after a retune. Calibration errors:
0x31 = an LVDS lane eye is narrower than 5 taps (390 ps), 0x32 = the +FS check
failed with both DDR edge orders.
