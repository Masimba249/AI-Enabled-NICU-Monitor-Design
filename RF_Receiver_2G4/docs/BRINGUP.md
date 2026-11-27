# Board bring-up and test plan

Equipment: bench supply (12 V, current limit), DMM, oscilloscope ≥ 500 MHz,
spectrum analyser to 6 GHz, 2.4 GHz signal generator (CW, and an 802.11
waveform if available), VNA (for the IF filters), Xilinx JTAG cable.

Do the steps in order. Each step has a pass criterion; stop at the first failure.

## 1. Bare board (before assembly)
- [ ] Resistance between each rail and GND > 100 Ω (no shorts). Check the
      impedance-test coupon report against the 50 Ω / 100 Ω targets (±10 %).

## 2. Power (FPGA and RF sections unpowered: leave the U17 and U12 EN jumpers open)
- [ ] 12 V in with a 200 mA limit: the five bucks start, and +1V0, +1V8_D,
      +3V3_D, +2V5_IO are within ±3 %.
- [ ] Sequencing on the scope: +1V0 → +1V8 → +3V3_D. The +3V3_D rise is
      0.2–50 ms (DS181).
- [ ] Analogue rails: +3V3_PLL, +3V3_A, +1V8_A within ±2 %; +5V_RF stays off
      (rf_en low).
- [ ] Ripple on +1V8_A / +3V3_PLL, measured with a 50 Ω probe: < 100 µVpp.

## 3. FPGA and configuration
- [ ] JTAG detects an XC7A35T (IDCODE 0x0362D093).
- [ ] Load `rx2g4.bit` through JTAG: LED0 (init_done) or LED1 (init_err) comes
      on within 100 ms and the heartbeat LED blinks.
- [ ] `python host/rx2g4.py COMx status` answers (UART link OK).
- [ ] Program the QSPI flash with `rx2g4.mcs`. After a power cycle the board
      boots by itself (DONE LED on).

## 4. Clocks
- [ ] 40 MHz TCXO at both ADF4351 REFIN pins: ≥ 0.7 Vpp.
- [ ] `status` reports clk_ld = 1. The 240 MHz test point shows the clock;
      spectrum analyser phase noise at 100 kHz offset is about −135 dBc/Hz or
      better. Integrated jitter 10 kHz–20 MHz < 350 fs (that is the budget assumption).
- [ ] lo_ld = 1. Step through channels 1 to 13 with `tune`: the LO test point
      reads f_c + 150 MHz ±1 kHz with the generator locked to the same reference.

## 5. ADC LVDS link
- [ ] `status` reports cal_ok = 1, stage "running", min eye ≥ 12 taps (≥ 0.9 ns).
      If the eye is < 8 taps, check the pair length matching and that DIFF_TERM
      is on (bank 15 VCCO must be 2.5 V).
- [ ] Error codes: 0x09 = ADC-clock PLL did not lock, 0x11 = no DCO,
      0x31 = narrow eye, 0x32 = bit-order check failed (see
      [ARCHITECTURE.md](ARCHITECTURE.md) §5).
- [ ] Sample ordering (once per FPGA design): CW tone into J1 (2439 MHz,
      −40 dBm, channel 6), then `python host/rx2g4.py COMx linkcheck`. It
      reports the mirror image at Fs/2 − f: < −40 dBc means OK. Otherwise it
      sets CTRL[5], re-initialises and checks again. Make the result the
      power-up default by changing the `iserdes_rev` reset value in
      `host_if.v`.
- [ ] Soak test: `adcreg 0x0D 0x06` (PN9), then capture raw 50 times and
      compare against the PN9 sequence on the host. Expect 0 bit errors in
      about 3 × 10⁸ bits. Restore with `adcreg 0x0D 0x00`.

## 6. IF chain (VNA, mixer and IF amplifier unpowered, through the SMA test points)
- [ ] Roofing and anti-alias filters: 3 dB band 132–170 MHz, ≥ 60 dB at 100 MHz
      each, ≥ 80 dB combined. Tune the shunt capacitors if the centre is low.

## 7. RF performance (enable +5V_RF: `rf_en` is driven high by the bring-up sequence)
Generator CW at 2437 MHz + 2 MHz (channel 6), into J1:
- [ ] At −50 dBm, a raw capture shows a tone at 92 MHz (2nd-Nyquist alias of
      148 MHz) and the IQ capture shows a tone at +2.000 MHz.
- [ ] Gain: RSSI dBFS + 21.4 dB ≈ input dBm (±2 dB) with 0 dB attenuation.
- [ ] Noise figure: Y-factor with a calibrated noise source, or the
      gain/noise-floor method from IQ captures with J1 terminated. Target
      ≤ 7 dB (baseline build).
- [ ] Image: inject at f_c + 300 MHz (2737 MHz for ch 6) → rejection ≥ 60 dB.
- [ ] Alias image: inject at f_c + 60 MHz → rejection ≥ 70 dB.
- [ ] Half-IF: inject at f_c + 75 MHz → spur ≤ −60 dBc relative to the same
      level on-channel.
- [ ] Attenuator: steps of 0, 0.5, 1 … 31.5 dB move the RSSI by the step ±0.5 dB.
- [ ] Two-tone IIP3 (±1 MHz around 2437 MHz) ≈ +4 dBm (±3 dB).
- [ ] Sensitivity with an 802.11 MCS0 waveform: the host demodulates at ≤ −88 dBm.

## 8. Packet capture
- [ ] `capture --trigger energy --thresh <2× noise RSSI> --pre 2000` triggers
      on a nearby Wi-Fi access point's beacons (about every 102.4 ms on its
      channel). The capture shows the legacy short-training field at the trigger.
