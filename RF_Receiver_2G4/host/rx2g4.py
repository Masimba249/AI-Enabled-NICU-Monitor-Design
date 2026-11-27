#!/usr/bin/env python3
"""
Host client for the rx2g4 board (FT230X USB-UART, 2 Mbaud, 8N1).

  python rx2g4.py COM5 status
  python rx2g4.py COM5 tune 6            # Wi-Fi channel 1..14
  python rx2g4.py COM5 atten 10          # dB, 0.5 dB steps, 0..31.5
  python rx2g4.py COM5 rssi
  python rx2g4.py COM5 capture --pre 1000 --trigger energy --thresh 2e6 -o cap.npy --plot
  python rx2g4.py COM5 capture --raw -o raw.npy
  python rx2g4.py COM5 adcreg 0x01       # read an AD9467 register
  python rx2g4.py COM5 linkcheck         # needs a CW tone into J1 (e.g. ch 6, 2439 MHz, -40 dBm)

linkcheck: ADC test patterns cannot reveal the ISERDES bit/sample ordering
(they are constant per sample pair). With the wrong ordering every pair of
samples is swapped, which images a tone at f to Fs/2 - f at almost equal
level. linkcheck measures that image; if it is large it toggles CTRL[5],
re-initialises and checks again. The result is a property of the silicon,
so it only has to be established once per FPGA design.

Needs: pyserial, numpy (matplotlib only for --plot).
"""
import argparse
import math
import struct
import sys
import time

import numpy as np
import serial

REG = dict(ID=0x00, STATUS=0x01, CTRL=0x02, THRESH=0x03, PRETRIG=0x04, RSSI=0x05,
           CHANNEL=0x06, ATTEN=0x07, ADCSPI=0x08, TRIGADDR=0x09, DEPTH=0x0A,
           CALINFO=0x0B, TAPS_LO=0x0C, TAPS_HI=0x0D, OFFSETS=0x0E)
STAGES = {0: "reset", 1: "ADC clock PLL", 2: "ADC config", 3: "LVDS calibration",
          4: "LO PLL", 5: "running"}
FS_IQ = 40e6
FS_RAW = 240e6
FULL_SCALE_IQ = 2 ** 14      # |z| of a full-scale real tone at the DDC output


class Board:
    def __init__(self, port, baud=2_000_000):
        self.s = serial.Serial(port, baud, timeout=2)
        self.s.reset_input_buffer()

    def _read(self, n):
        b = self.s.read(n)
        if len(b) != n:
            raise IOError(f"timeout: got {len(b)} of {n} bytes")
        return b

    def wr(self, reg, val):
        self.s.write(b"W" + bytes([reg]) + struct.pack(">I", val & 0xFFFFFFFF))
        if self._read(1) != b"K":
            raise IOError("no ack")

    def rd(self, reg):
        self.s.write(b"R" + bytes([reg]))
        return struct.unpack(">I", self._read(4))[0]

    def status(self):
        v = self.rd(REG["STATUS"])
        return dict(init_done=v & 1, init_err=(v >> 1) & 1, clk_ld=(v >> 2) & 1,
                    lo_ld=(v >> 3) & 1, adc_locked=(v >> 4) & 1, cal_ok=(v >> 5) & 1,
                    cap_done=(v >> 6) & 1, armed=(v >> 7) & 1, overrange=(v >> 8) & 1,
                    stage=STAGES.get((v >> 12) & 0xF, "?"), err_code=(v >> 16) & 0xFF)

    def tune(self, ch):
        self.wr(REG["CHANNEL"], ch)
        t0 = time.time()
        while not self.status()["lo_ld"]:
            if time.time() - t0 > 1:
                raise IOError("LO did not lock")

    def atten(self, db):
        self.wr(REG["ATTEN"], int(round(db * 2)) & 0x3F)

    def rssi_dbfs(self):
        p = self.rd(REG["RSSI"])
        return 10 * math.log10(max(p, 1) / FULL_SCALE_IQ ** 2)

    def adc_reg(self, addr, value=None):
        if value is None:
            self.wr(REG["ADCSPI"], (1 << 24) | (1 << 23) | ((addr & 0x1FFF) << 8))
        else:
            self.wr(REG["ADCSPI"], ((addr & 0x1FFF) << 8) | (value & 0xFF))
        while self.rd(REG["ADCSPI"]) >> 31:
            pass
        return self.rd(REG["ADCSPI"]) & 0xFF

    def reinit(self, rev):
        self.wr(REG["CTRL"], (int(rev) << 5) | (1 << 4))
        t0 = time.time()
        while True:
            st = self.status()
            if st["init_done"] or st["init_err"]:
                return st
            if time.time() - t0 > 2:
                raise IOError("re-init timeout")

    def image_dbc(self):
        """Tone vs its Fs/2 mirror in a raw capture (dB)."""
        x = self.capture(raw=True).astype(float)
        x -= x.mean()
        w = np.blackman(len(x))
        X = np.abs(np.fft.rfft(x * w))
        f = np.fft.rfftfreq(len(x), 1 / FS_RAW)
        k = int(np.argmax(X[10:])) + 10
        km = int(np.argmin(np.abs(f - (FS_RAW / 2 - f[k]))))
        img = X[max(km - 4, 0):km + 5].max()
        return f[k], 20 * np.log10(img / X[k] + 1e-15)

    def capture(self, raw=False, energy=False, thresh=0, pre=0, timeout=5.0):
        mode = (int(raw) << 1) | (int(energy) << 2)
        self.wr(REG["THRESH"], int(thresh))
        self.wr(REG["PRETRIG"], int(pre))
        self.wr(REG["CTRL"], mode)            # set mode first
        self.wr(REG["CTRL"], mode | 1)        # arm
        t0 = time.time()
        while not self.status()["cap_done"]:
            if time.time() - t0 > timeout:
                raise IOError("no trigger")
        depth = self.rd(REG["DEPTH"])
        self.s.write(b"D")
        old = self.s.timeout
        self.s.timeout = 10
        data = np.frombuffer(self._read(4 * depth), dtype=">i2").reshape(-1, 2)
        self.s.timeout = old
        if raw:
            return data.reshape(-1).astype(np.int16)                 # 240 MSPS real
        return (data[:, 0] + 1j * data[:, 1]).astype(np.complex64)  # 40 MSPS IQ


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("port")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("status")
    p = sub.add_parser("tune"); p.add_argument("ch", type=int)
    p = sub.add_parser("atten"); p.add_argument("db", type=float)
    sub.add_parser("rssi")
    p = sub.add_parser("adcreg"); p.add_argument("addr", type=lambda x: int(x, 0))
    p.add_argument("value", nargs="?", type=lambda x: int(x, 0))
    sub.add_parser("linkcheck")
    p = sub.add_parser("capture")
    p.add_argument("--raw", action="store_true")
    p.add_argument("--trigger", choices=["now", "energy"], default="now")
    p.add_argument("--thresh", type=float, default=0)
    p.add_argument("--pre", type=int, default=0)
    p.add_argument("-o", "--out", default="capture.npy")
    p.add_argument("--plot", action="store_true")
    a = ap.parse_args()

    b = Board(a.port)
    if b.rd(REG["ID"]) != 0x52583234:
        sys.exit("unexpected board ID")
    if a.cmd == "status":
        st = b.status()
        for k, v in st.items():
            print(f"{k:11s}: {v}")
        ci = b.rd(REG["CALINFO"])
        lo, hi = b.rd(REG["TAPS_LO"]), b.rd(REG["TAPS_HI"])
        taps = [(lo >> (5 * i)) & 31 for i in range(6)] + [(hi >> (5 * i)) & 31 for i in range(3)]
        print(f"calibration: min eye {ci & 0x3F} taps, swap {(ci >> 8) & 1}, rev {(ci >> 9) & 1}")
        print(f"idelay taps: {taps}")
        print(f"channel    : {b.rd(REG['CHANNEL'])}, atten {b.rd(REG['ATTEN'])/2:.1f} dB")
    elif a.cmd == "tune":
        b.tune(a.ch); print("locked")
    elif a.cmd == "atten":
        b.atten(a.db)
    elif a.cmd == "rssi":
        print(f"{b.rssi_dbfs():.1f} dBFS")
    elif a.cmd == "adcreg":
        print(hex(b.adc_reg(a.addr, a.value)))
    elif a.cmd == "linkcheck":
        rev = (b.rd(REG["CTRL"]) >> 5) & 1
        for attempt in range(2):
            f0, img = b.image_dbc()
            print(f"CTRL[5]={rev}: tone {f0/1e6:.2f} MHz, mirror image {img:.1f} dBc")
            if img < -40:
                print(f"link ordering OK with CTRL[5] = {rev}")
                break
            rev ^= 1
            st = b.reinit(rev)
            if st["init_err"]:
                sys.exit(f"re-init failed, error 0x{st['err_code']:02x}")
        else:
            sys.exit("no ordering removes the image: check the RF input / link")
    elif a.cmd == "capture":
        x = b.capture(raw=a.raw, energy=a.trigger == "energy", thresh=a.thresh, pre=a.pre)
        np.save(a.out, x)
        fs = FS_RAW if a.raw else FS_IQ
        print(f"saved {len(x)} samples @ {fs/1e6:.0f} MSPS to {a.out}")
        if a.plot:
            import matplotlib.pyplot as plt
            w = np.blackman(len(x))
            X = np.fft.fftshift(np.fft.fft(x * w)) / w.sum()
            f = np.fft.fftshift(np.fft.fftfreq(len(x), 1 / fs))
            ref = FULL_SCALE_IQ if not a.raw else 2 ** 15 / 2
            plt.plot(f / 1e6, 20 * np.log10(np.abs(X) / ref + 1e-12))
            plt.xlabel("MHz (baseband)" if not a.raw else "MHz")
            plt.ylabel("dBFS"); plt.grid(True); plt.show()


if __name__ == "__main__":
    main()
