#!/usr/bin/env python3
"""
2.4 GHz receiver front-end: system analysis.

Covers:
  1. Frequency plan (LO per Wi-Fi channel, image, half-IF, ADC alias)
  2. Mixer spur search (m*RF - n*LO products landing in the IF band)
  3. ADC harmonic aliasing check
  4. Cascaded gain / noise figure / IIP3 and sensitivity
  5. ADC SNR including clock jitter
  6. IF band-pass (roofing + anti-alias) LC filter synthesis, E-series snapping,
     and response check against the Nyquist-image band
  7. Controlled-impedance trace geometry for the 4-layer stackup

Run:  python rf_budget.py   (writes results/rf_budget.txt)

Device numbers marked (DS) are typical datasheet values at/near 2.4 GHz or
150 MHz as remembered at design time. They MUST be re-checked against the
current datasheets before the schematic is frozen; the script makes that a
one-line change.
"""
import math
import os
import numpy as np

OUT = []


def p(s=""):
    OUT.append(s)
    print(s)


def db(x):
    return 10 * math.log10(x)


def undb(x):
    return 10 ** (x / 10)


# ---------------------------------------------------------------------------
# 1. Frequency plan
# ---------------------------------------------------------------------------
FS = 240e6          # ADC sample rate
F_IF = 150e6        # IF centre (2nd Nyquist zone: 120..240 MHz)
LO_HIGH_SIDE = True
BAND = (2400e6, 2483.5e6)
CHAN_BW = 20e6
WIFI_CH = {k: 2412e6 + 5e6 * (k - 1) for k in range(1, 14)}
WIFI_CH[14] = 2484e6

p("=" * 78)
p("1. FREQUENCY PLAN")
p("=" * 78)
alias = abs(F_IF - round(F_IF / FS) * FS)
zone = int(F_IF // (FS / 2)) + 1
p(f"Fs = {FS/1e6:.1f} MSPS, IF = {F_IF/1e6:.1f} MHz (Nyquist zone {zone}), "
  f"alias in 1st zone = {alias/1e6:.1f} MHz")
from fractions import Fraction
_fr = Fraction(int(alias), int(FS))
p(f"Digital NCO = -{alias/1e6:.1f} MHz = {_fr}*Fs -> exact {_fr.denominator}-entry "
  f"LUT (4 clocks at 2 samples/clock)")
inv_lo = LO_HIGH_SIDE
inv_nyq = (zone % 2 == 0)
p(f"Spectral inversion: high-side LO={inv_lo}, even Nyquist zone={inv_nyq} -> "
  f"net inverted = {inv_lo ^ inv_nyq}")
p("")
p(f"{'Ch':>3} {'RF(MHz)':>9} {'LO(MHz)':>9} {'Image':>9} {'Half-IF':>9}  in-band?")
for ch, fc in WIFI_CH.items():
    lo = fc + F_IF if LO_HIGH_SIDE else fc - F_IF
    img = lo + F_IF if LO_HIGH_SIDE else lo - F_IF
    half = lo - F_IF / 2 if LO_HIGH_SIDE else lo + F_IF / 2
    inb = "HALF-IF IN BAND!" if BAND[0] <= half <= BAND[1] else "ok"
    p(f"{ch:>3} {fc/1e6:9.1f} {lo/1e6:9.1f} {img/1e6:9.1f} {half/1e6:9.1f}  {inb}")
p("Image is >= 2*IF = 300 MHz from the wanted channel -> rejected by the two "
  "2.45 GHz preselector filters.")

# ---------------------------------------------------------------------------
# 2. Mixer spur search
# ---------------------------------------------------------------------------
p("")
p("=" * 78)
p("2. MIXER SPUR SEARCH  (|m|,|n| <= 7, RF swept over preselector passband)")
p("=" * 78)
PRESEL = (2380e6, 2510e6)  # approximate 3 dB passband of two cascaded ceramic BPFs
IF_LO, IF_HI = F_IF - CHAN_BW / 2, F_IF + CHAN_BW / 2
worst = []
for ch, fc in WIFI_CH.items():
    if ch == 14:
        continue
    lo = fc + F_IF
    for m in range(1, 8):
        for n in range(0, 8):
            if (m, n) == (1, 1):
                continue
            for sgn in (+1, -1):
                # |m*RF + sgn*n*LO| in IF band  -> solve for RF interval
                for target in (IF_LO, IF_HI):
                    pass
                # sample RF across presel band
                rf = np.linspace(PRESEL[0], PRESEL[1], 2601)
                prod = np.abs(m * rf + sgn * n * lo)
                hit = (prod >= IF_LO) & (prod <= IF_HI)
                if hit.any():
                    order = m + n
                    worst.append((order, ch, m, sgn * n, rf[hit].min(), rf[hit].max()))
worst.sort()
seen = set()
p(f"{'order':>5} {'ch':>3} {'m':>3} {'n':>4}   RF range landing in IF channel")
for w in worst:
    key = (w[0], w[1], w[2], w[3])
    if key in seen:
        continue
    seen.add(key)
    if w[0] <= 6:
        p(f"{w[0]:5d} {w[1]:3d} {w[2]:3d} {w[3]:4d}   {w[4]/1e6:8.1f} .. {w[5]/1e6:8.1f} MHz")
if not any(w[0] <= 6 for w in worst):
    p("No spur of order <= 6 falls in the IF channel for RF inside the preselector.")
p("Interpretation: any entry with order<=4 is a design concern; higher orders are "
  "typically >70 dBc down in an active double-balanced mixer.")

# ---------------------------------------------------------------------------
# 3. ADC harmonic aliasing
# ---------------------------------------------------------------------------
p("")
p("=" * 78)
p("3. ADC HARMONIC ALIASING (does HDk of the IF land in the alias channel?)")
p("=" * 78)


def fold(f):
    f = f % FS
    return FS - f if f > FS / 2 else f


a_lo, a_hi = alias - CHAN_BW / 2, alias + CHAN_BW / 2
for k in range(2, 8):
    # edges of the k-th harmonic band, folded
    pts = np.array([fold(k * f) for f in np.linspace(IF_LO, IF_HI, 2001)])
    inside = ((pts > a_lo + 0.25e6) & (pts < a_hi - 0.25e6)).mean() * 100
    p(f"HD{k}: carrier {k*F_IF/1e6:7.1f} MHz -> {fold(k*F_IF)/1e6:6.1f} MHz; "
      f"band folds to {pts.min()/1e6:5.1f}..{pts.max()/1e6:5.1f} MHz; "
      f"{inside:4.0f}% of it inside the alias channel")
p("HD2/HD3 (the only large ADC harmonics, ~-85 dBc for AD9467) stay outside the")
p("channel; HD4+ are below the noise floor at realistic drive levels.")

# ---------------------------------------------------------------------------
# 4. Cascade
# ---------------------------------------------------------------------------
p("")
p("=" * 78)
p("4. CASCADED GAIN / NF / IIP3   (DSA at 0 dB)")
p("=" * 78)
# name, gain dB, NF dB, IIP3 dBm (None = passive, very high)
ADC_VPP = 2.5            # AD9467 full scale, 2.5 Vpp differential (DS)
ADC_RTERM = 200.0        # differential termination at the ADC input
ADC_FS_DBM = db(((ADC_VPP / 2) / math.sqrt(2)) ** 2 / ADC_RTERM / 1e-3)
ADC_SNR_DATASHEET = 74.5  # dBFS at ~150 MHz IF, 250 MSPS (DS, clean clock)
CLK_JITTER = 300e-15      # ADF4351 /16 output, estimated rms (10 kHz-20 MHz)
ADC_APERTURE = 60e-15     # internal aperture jitter (DS)

tj = math.hypot(CLK_JITTER, ADC_APERTURE)
snr_jit = -20 * math.log10(2 * math.pi * F_IF * tj)
snr_adc = -db(undb(-ADC_SNR_DATASHEET) + undb(-snr_jit))
nsd_adc = ADC_FS_DBM - snr_adc - db(FS / 2)
nf_adc = nsd_adc + 174

stages = [
    ("SMA + ESD + trace",       -0.4, 0.4, None),
    ("BPF1 2.45G ceramic",      -1.5, 1.5, None),
    ("LNA  HMC8410",            19.5, 1.1, 33.0 - 19.5),
    ("DSA  HMC624A (0 dB)",     -1.8, 1.8, 50.0),
    ("BPF2 2.45G ceramic",      -1.5, 1.5, None),
    ("Mixer ADL5801",            7.0, 10.0, 25.0),
    ("IF roofing BPF (3-res)",  -1.5, 1.5, None),
    ("IF amp ADL5562 @15.5dB",  15.5, 7.0, 45.0 - 15.5),
    ("Back-term 2x100R (6 dB)", -6.0, 6.0, None),
    ("Anti-alias BPF (4-res)",  -2.0, 2.0, None),
    ("ADC AD9467",               0.0, nf_adc, 35.0),
]

g_lin = 1.0
f_tot = 1.0
iip3_inv = 0.0
gcum = 0.0
p(f"{'stage':26s} {'G':>6} {'NF':>6} {'IIP3':>6} | {'Gcum':>6} {'NFcum':>6} {'IIP3cum':>7}")
first = True
for name, g, nf, iip3 in stages:
    f = undb(nf)
    if first:
        f_tot = f
        first = False
    else:
        f_tot += (f - 1) / g_lin
    if iip3 is not None:
        iip3_inv += g_lin / (undb(iip3) * 1e-3)
    g_lin *= undb(g)
    gcum += g
    iip3c = -db(iip3_inv * 1e-3) if iip3_inv > 0 else float("inf")
    p(f"{name:26s} {g:6.1f} {nf:6.1f} {('%6.1f' % iip3) if iip3 is not None else '     -'} | "
      f"{gcum:6.1f} {db(f_tot):6.2f} {iip3c:7.1f}")

NF_SYS = db(f_tot)
G_SYS = gcum
IIP3_SYS = -db(iip3_inv * 1e-3)
p("")
p(f"ADC full scale           : {ADC_FS_DBM:+.1f} dBm ({ADC_VPP} Vpp into {ADC_RTERM:.0f} ohm diff)")
p(f"Clock jitter (total)     : {tj*1e15:.0f} fs rms  -> jitter-limited SNR {snr_jit:.1f} dB @ {F_IF/1e6:.0f} MHz")
p(f"ADC SNR incl. jitter     : {snr_adc:.1f} dBFS -> NSD {nsd_adc:.1f} dBm/Hz -> ADC NF {nf_adc:.1f} dB")
p(f"System gain to ADC       : {G_SYS:.1f} dB")
p(f"System noise figure      : {NF_SYS:.2f} dB")
p(f"System IIP3 (ant. ref.)  : {IIP3_SYS:+.1f} dBm")
p_fs_ant = ADC_FS_DBM - G_SYS
p(f"ADC full scale @ antenna : {p_fs_ant:+.1f} dBm   (DSA 31.5 dB extends to {p_fs_ant+31.5:+.1f} dBm)")

nbw = 16.6e6   # 802.11 OFDM occupied bandwidth (52 used subcarriers * 312.5 kHz + DC)
floor = -174 + db(nbw) + NF_SYS
p(f"Noise floor in 16.6 MHz  : {floor:.1f} dBm")
for snr_req, label in ((4, "MCS0 BPSK 1/2"), (10, "MCS2 QPSK 3/4"), (25, "MCS7 64QAM 5/6")):
    p(f"Sensitivity {label:16s}: {floor + snr_req:.1f} dBm  (needs ~{snr_req} dB SNR + "
      f"implementation loss; 802.11n spec: -82 / -77 / -64 dBm)")
# ADC thermal-noise headroom: how far above the ADC floor is the front-end noise?
fe_noise_at_adc = -174 + NF_SYS + G_SYS        # dBm/Hz at ADC input (approx.)
p(f"Front-end noise at ADC   : {fe_noise_at_adc:.1f} dBm/Hz vs ADC floor {nsd_adc:.1f} dBm/Hz "
  f"-> margin {fe_noise_at_adc - nsd_adc:.1f} dB (want >= ~3-6 dB)")
sfdr = 2 / 3 * (IIP3_SYS - (-174 + db(nbw) + NF_SYS))
p(f"Two-tone SFDR (16.6 MHz) : {sfdr:.1f} dB")

# ---------------------------------------------------------------------------
# 5. IF LC filter synthesis
# ---------------------------------------------------------------------------
p("")
p("=" * 78)
p("5. IF BAND-PASS FILTERS (designed single-ended at 100 ohm = half of 200 ohm diff)")
p("=" * 78)
E24 = [1.0, 1.1, 1.2, 1.3, 1.5, 1.6, 1.8, 2.0, 2.2, 2.4, 2.7, 3.0, 3.3, 3.6,
       3.9, 4.3, 4.7, 5.1, 5.6, 6.2, 6.8, 7.5, 8.2, 9.1]
E12 = [1.0, 1.2, 1.5, 1.8, 2.2, 2.7, 3.3, 3.9, 4.7, 5.6, 6.8, 8.2]


def snap(x, series):
    dec = 10 ** math.floor(math.log10(x))
    cands = [s * dec for s in series] + [series[0] * dec * 10]
    return min(cands, key=lambda c: abs(math.log(c / x)))


def cheby_g(n, ripple_db):
    beta = math.log(1 / math.tanh(ripple_db / 17.37))
    gam = math.sinh(beta / (2 * n))
    a = [math.sin((2 * k - 1) * math.pi / (2 * n)) for k in range(1, n + 1)]
    b = [gam ** 2 + math.sin(k * math.pi / n) ** 2 for k in range(1, n + 1)]
    g = [2 * a[0] / gam]
    for k in range(2, n + 1):
        g.append(4 * a[k - 2] * a[k - 1] / (b[k - 2] * g[-1]))
    return g


def design_coupled(n, ripple, f1, f2, r0, l_res):
    """Top-C coupled shunt-resonator band-pass (Matthaei J-inverter design).
    All resonators use the same inductor l_res. Returns element list for ABCD:
      ('C', value) series cap, ('LC', L, C) shunt parallel resonator."""
    g = [1.0] + cheby_g(n, ripple) + [1.0]
    w0 = 2 * math.pi * math.sqrt(f1 * f2)
    fbw = (f2 - f1) / math.sqrt(f1 * f2)
    G0 = 1 / r0
    c0 = 1 / (w0 ** 2 * l_res)
    b = w0 * c0
    J = [0.0] * (n + 1)
    J[0] = math.sqrt(G0 * b * fbw / (g[0] * g[1]))
    J[n] = math.sqrt(G0 * b * fbw / (g[n] * g[n + 1]))
    for k in range(1, n):
        J[k] = fbw * b / math.sqrt(g[k] * g[k + 1])
    cs = [0.0] * (n + 1)
    ceff = [0.0] * (n + 1)
    for k in range(n + 1):
        if k in (0, n):
            cs[k] = J[k] / (w0 * math.sqrt(1 - (J[k] / G0) ** 2))
            ceff[k] = cs[k] / (1 + (w0 * cs[k] / G0) ** 2)
        else:
            cs[k] = J[k] / w0
            ceff[k] = cs[k]
    el = [("C", cs[0])]
    for k in range(1, n + 1):
        cr = c0 - ceff[k - 1] - ceff[k]
        el.append(("LC", l_res, cr))
        el.append(("C", cs[k]))
    return el


def s21_db(elems, r0, f, q_l=50.0, q_c=400.0):
    w = 2 * math.pi * f
    A = np.eye(2, dtype=complex)
    for e in elems:
        if e[0] == "C":
            zc = 1 / (1j * w * e[1]) + 1 / (w * e[1] * q_c)
            M = np.array([[1, zc], [0, 1]], dtype=complex)
        else:
            L, C = e[1], e[2]
            zl = w * L / q_l + 1j * w * L
            y = 1 / zl + 1j * w * C
            M = np.array([[1, 0], [y, 1]], dtype=complex)
        A = A @ M
    a, bb, c, d = A[0, 0], A[0, 1], A[1, 0], A[1, 1]
    return 20 * math.log10(abs(2 / (a + bb / r0 + c * r0 + d)))


R0 = 100.0
L_RES = 68e-9
filters = {
    "IF roofing (after mixer)":  (3, 0.1, 132e6, 170e6),
    "Anti-alias (at ADC input)": (4, 0.1, 132e6, 170e6),
}
check_f = [80e6, 90e6, 100e6, 120e6, 140e6, 150e6, 160e6, 200e6, 240e6, 330e6, 390e6]
total = {f: 0.0 for f in check_f}
for title, (n, rip, f1, f2) in filters.items():
    el = design_coupled(n, rip, f1, f2, R0, L_RES)
    p(f"\n{title}: {n}-resonator top-C coupled Chebyshev {rip} dB, "
      f"{f1/1e6:.0f}-{f2/1e6:.0f} MHz, R0={R0:.0f} ohm, L={L_RES*1e9:.0f} nH")
    snapped = []
    for e in el:
        if e[0] == "C":
            cs = snap(e[1], E24)
            snapped.append(("C", cs))
            p(f"   series C  : {e[1]*1e12:7.2f} pF -> {cs*1e12:6.1f} pF")
        else:
            cs = snap(e[2], E24)
            snapped.append(("LC", snap(e[1], E12), cs))
            p(f"   shunt  LC : L {e[1]*1e9:5.1f} nH, C {e[2]*1e12:7.2f} pF -> {cs*1e12:6.1f} pF")
    p("   Response, snapped values, Q_L=50, Q_C=400:")
    for f in check_f:
        v = s21_db(snapped, R0, f)
        total[f] += v
        p(f"     {f/1e6:6.0f} MHz : {v:7.1f} dB")
p("\nCombined (roofing + anti-alias) response relative to 150 MHz:")
ref = total[150e6]
for f in check_f:
    p(f"     {f/1e6:6.0f} MHz : {total[f]-ref:7.1f} dB")
p(f"Combined insertion loss at 150 MHz: {-ref:.1f} dB")
p("80-100 MHz input aliases straight onto the wanted channel (alias band 80-100 MHz).")
p("At the mixer this is RF = fc + 50..70 MHz, i.e. a strong signal 10-14 channels")
p("away; the combined figure above is the receiver's alias-image rejection.")
p("Differential realisation (200 ohm diff): series caps in BOTH legs with the same")
p("value as above; each shunt resonator goes line-to-line with 2x L and C/2.")

# ---------------------------------------------------------------------------
# 6. PLL / ADF4351 register summary is in gen_adf4351.py
# 7. Stackup impedance
# ---------------------------------------------------------------------------
p("")
p("=" * 78)
p("6. CONTROLLED IMPEDANCE (JLC04161H-7628 4-layer, 1.6 mm)")
p("=" * 78)
H = 0.2104   # mm, L1-L2 prepreg 7628
ER = 4.4
T = 0.035    # 1 oz outer finished


def microstrip_z0(w, h, er, t):
    # Hammerstad-Jensen with thickness correction
    if t > 0:
        w = w + (t / math.pi) * math.log(1 + 4 * math.e / (t / h * (1 / math.tanh(math.sqrt(6.517 * w / h))) ** 2))
    u = w / h
    a = 1 + (1 / 49) * math.log((u ** 4 + (u / 52) ** 2) / (u ** 4 + 0.432)) + (1 / 18.7) * math.log(1 + (u / 18.1) ** 3)
    b = 0.564 * ((er - 0.9) / (er + 3)) ** 0.053
    eeff = (er + 1) / 2 + (er - 1) / 2 * (1 + 10 / u) ** (-a * b)
    f = 6 + (2 * math.pi - 6) * math.exp(-(30.666 / u) ** 0.7528)
    z0 = 60 / math.sqrt(eeff) * math.log(f / u + math.sqrt(1 + (2 / u) ** 2))
    return z0, eeff


def solve_w(target, h, er, t):
    lo, hi = 0.02, 3.0
    for _ in range(60):
        mid = (lo + hi) / 2
        if microstrip_z0(mid, h, er, t)[0] > target:
            lo = mid
        else:
            hi = mid
    return (lo + hi) / 2


w50 = solve_w(50, H, ER, T)
z, ee = microstrip_z0(w50, H, ER, T)
p(f"50 ohm microstrip L1 over L2 GND : w = {w50:.3f} mm (eeff {ee:.2f})")
p("   -> use grounded coplanar waveguide: w = 0.34 mm, gap 0.25 mm, via fence")
p("      every 1.5 mm (< lambda/20 at 2.4 GHz). Verify with fab calculator.")
# edge-coupled differential (Wadell approximation)
for s in (0.127, 0.15, 0.2):
    for w in np.arange(0.10, 0.30, 0.005):
        z0, _ = microstrip_z0(w, H, ER, T)
        zd = 2 * z0 * (1 - 0.48 * math.exp(-0.96 * s / H))
        if zd <= 100:
            p(f"100 ohm diff (LVDS) L1, s = {s:.3f} mm : w ~= {w:.3f} mm (Zdiff {zd:.1f})")
            break
lam = 3e8 / 2.44e9 / math.sqrt(ee) * 1e3
p(f"Guided wavelength @2.44 GHz : {lam:.1f} mm  (lambda/20 = {lam/20:.1f} mm)")
ui = 1 / (2 * FS)
p(f"LVDS bit period (DDR @ {FS/1e6:.0f} MSPS) : {ui*1e12:.0f} ps; "
  f"intra-pair skew budget 5 ps (~0.8 mm), inter-pair 25 ps (~4 mm)")

os.makedirs(os.path.join(os.path.dirname(__file__), "results"), exist_ok=True)
with open(os.path.join(os.path.dirname(__file__), "results", "rf_budget.txt"), "w") as fh:
    fh.write("\n".join(OUT) + "\n")
