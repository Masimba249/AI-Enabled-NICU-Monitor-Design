#!/usr/bin/env python3
"""
Post-process the system simulation (fpga/sim):
  1. LVDS link: samples sent by the AD9467 model (adc_tx.txt) vs samples seen
     in the FPGA DSP clock domain (adc_rx.txt) -- must be bit-exact.
  2. DDC output (ddc_out.txt): tone frequency, gain, image and interferer
     rejection, SFDR.
  3. Capture buffer dumped over UART (cap_dump.txt): same spectrum, and phase
     continuity across the whole buffer (proves pre/post-trigger ordering).
Exit code is non-zero on any failure.
"""
import sys
import os
import numpy as np

d = sys.argv[1] if len(sys.argv) > 1 else "."
FS_OUT = 40e6
F_WANT = 2e6        # 92 MHz alias - 90 MHz NCO
F_INTF = -5e6       # 45 MHz alias - 90 MHz = -45 MHz, folds to -5 MHz at 40 MSPS
A1 = 0.40
fails = []


def load(name):
    return np.loadtxt(os.path.join(d, name), dtype=np.int64, ndmin=2)


# ------------------------------------------------------------------ 1. link
tx = load("adc_tx.txt")[:, 1]
rx = load("adc_rx.txt").reshape(-1)
K0 = 1024                 # skip samples in flight before TX logging began
key = rx[K0:K0 + 64]
cands = [i for i in range(len(tx) - len(key))
         if tx[i] == key[0] and np.array_equal(tx[i:i + len(key)], key)]
if not cands:
    fails.append("LVDS: received samples not found in transmitted stream")
    print("LVDS link     : FAIL (no alignment)")
else:
    best = None
    for c in cands:                      # pick the alignment with fewest errors
        start = c - K0
        lo = max(0, -start)        # rx samples that precede the TX log
        n = min(len(rx), len(tx) - start)
        mism = int(np.count_nonzero(rx[lo:n] != tx[start + lo:start + n]))
        n -= lo
        if best is None or mism < best[0]:
            best = (mism, n, len(cands))
    mism, n, nc = best
    print(f"LVDS link     : {n} samples compared, {mism} mismatches "
          f"({'PASS' if mism == 0 else 'FAIL'}; {nc} candidate alignment(s))")
    if mism:
        fails.append(f"LVDS: {mism} sample mismatches")


# ------------------------------------------------------------------ 2/3. spectra
def analyse(name, label):
    z = load(name)
    z = z[:, 0] + 1j * z[:, 1]
    z = z[64:] if len(z) > 2048 else z      # drop filter start-up
    n = len(z)
    w = np.blackman(n)
    Z = np.fft.fftshift(np.fft.fft(z * w)) / w.sum()
    f = np.fft.fftshift(np.fft.fftfreq(n, 1 / FS_OUT))
    mag = np.abs(Z)
    mdb = 20 * np.log10(mag + 1e-12)
    k = int(np.argmax(mag))
    fpk = f[k]
    amp = np.sqrt(np.mean(np.abs(z) ** 2))   # tone dominates; window-independent

    def level(fx):
        kk = int(np.argmin(np.abs(f - fx)))
        return mdb[max(kk - 3, 0):kk + 4].max()

    ref = mdb[k]
    img = level(-F_WANT) - ref
    intf = level(F_INTF) - ref
    mask = np.ones(n, bool)
    mask[max(k - 8, 0):k + 9] = False
    sfdr = ref - mdb[mask].max()
    exp_amp = A1 * 2 ** 14
    print(f"{label:14s}: {n} samples, peak {fpk/1e6:+.3f} MHz, |z| = {amp:.0f} "
          f"(expected {exp_amp:.0f}), image {img:.1f} dBc, interferer {intf:.1f} dBc, "
          f"SFDR {sfdr:.1f} dB")
    if abs(fpk - F_WANT) > 2 * FS_OUT / n:
        fails.append(f"{label}: tone at {fpk/1e6:.3f} MHz")
    if abs(20 * np.log10(amp / exp_amp)) > 0.5:
        fails.append(f"{label}: gain error {20*np.log10(amp/exp_amp):.2f} dB")
    if img > -80 or intf > -80:
        fails.append(f"{label}: insufficient rejection")
    return z


analyse("ddc_out.txt", "DDC output")
zc = analyse("cap_dump.txt", "Capture dump")
dphi = np.angle(zc[1:] * np.conj(zc[:-1]))
exp = 2 * np.pi * F_WANT / FS_OUT
err = np.abs(dphi - exp).max()
print(f"Capture phase : max step error {err*1e3:.2f} mrad over {len(zc)} samples "
      f"({'PASS' if err < 0.02 else 'FAIL'})")
if err >= 0.02:
    fails.append("capture buffer discontinuity")

print("\nRESULT:", "PASS" if not fails else "FAIL")
for x in fails:
    print("  -", x)
sys.exit(1 if fails else 0)
