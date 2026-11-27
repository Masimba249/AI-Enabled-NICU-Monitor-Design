# PCB: 4-layer stackup, floorplan and routing rules

Target fab: standard 4-layer FR-4, 1.6 mm, JLC04161H-7628-type stackup (or any
fab's equivalent). Impedance numbers come from `analysis/rf_budget.py`
section 6 (Hammerstad-Jensen). **Confirm them with the fab's impedance
calculator and order impedance control** on the nets listed below.

## 1. Stackup

| Layer | Use | Copper | Dielectric below |
|---|---|---|---|
| L1 Top | RF + IF + all components + LVDS + BGA outer rows | 1 oz (35 µm) finished | 0.21 mm 7628 prepreg, εr ≈ 4.4 |
| L2 | **Solid GND, no splits, no routing** | 0.5 oz | 1.065 mm core |
| L3 | Power islands (+1V0 under the BGA, +3V3_D, +1V8, analogue rails), GND fill elsewhere. A few slow signals allowed. | 0.5 oz | 0.21 mm 7628 prepreg |
| L4 Bottom | BGA inner-row breakout, slow control, decoupling under the BGA | 1 oz | — |

Why this stackup: every RF/IF/LVDS trace is on L1 directly over the unbroken
L2 GND. That gives a short return path and lets the thin 0.21 mm dielectric
keep 50 Ω traces at about 0.35 mm, which matches 0402/0603 pads and SMA
launches. L4 signals reference L3; they only carry ≤ 5 MHz control, so that is
acceptable. Stitch L3's GND fill to L2 densely.

## 2. Controlled-impedance nets

| Net class | Geometry (L1 over L2) | Notes |
|---|---|---|
| RF 50 Ω (2.4 GHz) | GCPW: w = 0.34 mm, gap 0.25 mm to top GND, via fence ≤ 1.5 mm pitch both sides | λg/20 ≈ 3.4 mm. Keep each segment short; total J1 → U4 path < 40 mm |
| LO 50 Ω (2.6 GHz) | same as RF | Keep > 5 mm from the RF chain except at the mixer |
| IF 200 Ω diff (150 MHz) | Lumped section: pads ≤ 3 mm apart, pair width/space not critical (λ ≈ 1 m). Keep it symmetric. | Top-layer GND pour cleared ≥ 0.5 mm around filter nodes (parasitic C detunes the filter) |
| LVDS 100 Ω diff | w = 0.20 mm, s = 0.15 mm (Zdiff ≈ 100 Ω) | Inside a pair: length matched ±0.13 mm (≈ 1 ps). Between pairs (all 10, DCO included): ±2.5 mm (≈ 15 ps; calibration absorbs up to ±2 UI, but keep it tight anyway) |
| ADC clock 100 Ω diff (240 MHz) | same as LVDS | Route on L1 only, no vias, away from the switchers and the LVDS bus |

## 3. Floorplan (about 100 × 80 mm)

```
 ┌──────────────────────────────────────────────────────────────────────────┐
 │ J1 SMA                                                       J4 PWR IN   │
 │  │ FL1  U1  U2  FL2 (U3) U4 ──roofing── U7 ──AAF── U8  │   bucks U12-U16  │
 │  └──────────── RF row (shielding can) ──────────────┘ │  (own corner,    │
 │        U5 LO PLL + loop filter   Y1 TCXO   U6 CLK PLL   │   keep-out from  │
 │        (can)                                (can)       │   RF and IF)     │
 │  LT3045 x4 next to their loads                          │                  │
 │                         ║ LVDS bus (10 pairs, ≤ 40 mm)   │                  │
 │                    ┌────╨────┐                                            │
 │   J3 JTAG          │  U9     │   U10 flash   Y2 100 MHz   U11 FT230X  J2 USB│
 │                    │ FPGA    │                                            │
 │                    └─────────┘                 LEDs                       │
 └──────────────────────────────────────────────────────────────────────────┘
```

* **Signal flow is a straight line**: SMA → mixer along one edge, then the IF
  chain, ADC, FPGA. Nothing doubles back.
* **Shield-can footprints** (e.g. Würth 36003xxx frames) over (a) the RF row
  from FL1 to U4, (b) each ADF4351 with its VCO loop filter. Can walls go on a
  continuous top GND strip with vias every 1.5 mm.
* Put the ADC right next to bank 15 so the LVDS run stays ≤ 40 mm. Rotate the
  ADC so its output pins face the FPGA and the pairs need no crossings.
* Switchers go in one corner, with ≥ 15 mm to the IF chain and the PLL loop
  filters. Each buck's input caps, SW node and inductor go in the smallest
  possible loop. SW-node copper must not sit over anything except L2 GND.
* LT3045s sit beside their loads, not beside the bucks. Their outputs are short
  wide pours on L1/L3.

## 4. Routing rules

1. **L2 is never cut.** No traces, no splits. Analogue and digital share one
   ground. Separation comes from placement (return currents stay under their
   own traces).
2. RF traces: no vias in the 2.4 GHz path except the GND-referenced SMA launch.
   Bends are mitred or 45°. Component pads are reduced to trace width where the
   footprint allows. Clear L2 under the SMA centre pin only if the launch
   model says so.
3. GND vias: one per GND pad on every RF IC, the exposed-pad via array per
   datasheet (e.g. a 3×3 array of 0.3 mm vias on HMC8410/ADL5801), via fences
   along all GCPW and around the cans.
4. LVDS: route each pair together, symmetric, no stubs. Same layer (L1) end to
   end, or at most one via pair per net with a GND via next to each. Keep ≥ 3×
   the trace width to other signals. Do length matching with serpentines near
   the receiver end.
5. PLL loop filters: keep the CPOUT → VTUNE nodes tiny and over GND, with no
   digital traces on L3/L4 beneath them. Guard ring of GND vias.
6. Decoupling: smallest cap closest to the pin, a via straight to the plane at
   the cap pad (via-in-pad or a < 0.3 mm stub).
7. BGA breakout (1.0 mm pitch): 0.45 mm pads, 0.25/0.5 mm vias (0.2 mm drill
   ⇒ check the fab's class) on a dog-bone pattern. Outer two rows break out on
   L1; inner rows go via to L4 and the power vias go to L3. Use the outer rows
   of bank 15 for the LVDS pairs so they need no vias.
8. Thermal: AD9467 (about 1.3 W) and the bucks get exposed-pad via arrays to
   L2/L4 copper. FPGA heat at this utilisation is < 1 W, so no heatsink.

## 5. Fab / assembly notes

* Order impedance control on: RF 50 Ω (GCPW), LVDS 100 Ω diff, ADC clock 100 Ω diff.
* ENIG finish (flat pads for the BGA and LFCSPs).
* Min trace/space 0.10/0.10 mm, min via 0.2 mm drill / 0.45 mm pad.
* Silkscreen: label the SMA test points, LED meanings and the JTAG pin 1.
