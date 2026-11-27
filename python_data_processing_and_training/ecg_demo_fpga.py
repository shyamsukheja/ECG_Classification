"""
ecg_demo_fpga.py - live demo with the Basys 3 doing the classification

Put this file in the folder that contains:
    mitbih_database/          (MIT-BIH csv + annotation files)
    processed_96bit_single/   (step 1 output)
    verilog_models/           (step 2 output)

1. Program the Basys 3 with the bitstream (top.bit) and connect it by USB.
2. Set RECORD and PORT in the settings below.
3. Run:  python ecg_demo_fpga.py

At start the laptop sends the record's weights to the FPGA. While the ECG plays,
every beat's 96-bit frame is sent over UART and the FPGA returns the label.

Keys: space = pause/resume, up/down = faster/slower
Needs: pip install numpy pandas matplotlib pyserial
"""
import glob
import os
import sys
import time

import numpy as np
import pandas as pd
import serial
import serial.tools.list_ports
import matplotlib.pyplot as plt
from matplotlib.animation import FuncAnimation

# ----------------------------------------------------------------------------- settings
RECORD = '208'      # MIT-BIH record (subject) to play, e.g. '208', '233', '119'
PORT   = 'COM5'     # serial port of the Basys 3 (Device Manager -> Ports -> "USB Serial Port")
BAUD   = 115200
START_S  = 0.0      # start time in the record (s)
SPEED    = 1.0      # 1 = real time
WINDOW_S = 8.0      # seconds of ECG on screen

HERE = os.path.dirname(os.path.abspath(__file__))
ECG_DIR    = os.path.join(HERE, 'mitbih_database')
FRAMES_DIR = os.path.join(HERE, 'processed_96bit_single')
MODEL_DIR  = os.path.join(HERE, 'verilog_models')

FS = 360
CLASS_NAMES  = ['N', 'S', 'V', 'F', 'Q']
CLASS_COLORS = ['#2e7d32', '#ef6c00', '#c62828', '#6a1b9a', '#616161']
SHAPES = [(32, 96), (32,), (16, 32), (16,), (5, 16), (5,)]


# ----------------------------------------------------------------------------- helpers
def find(root, pattern):
    """Find a file/folder anywhere below root (handles nested zip folders)."""
    hits = glob.glob(os.path.join(root, '**', pattern), recursive=True)
    if not hits:
        sys.exit(f'Could not find {pattern} inside {root}')
    return hits[0]


def load_params(path):
    words = np.array([int(l, 16) for l in open(path).read().split()], dtype=np.int64)
    words = np.where(words >= 0x8000, words - 0x10000, words)      # 16-bit two's complement
    params, off = [], 0
    for shp in SHAPES:
        n = int(np.prod(shp))
        params.append(words[off:off + n].reshape(shp))
        off += n
    return params


def relu_q(acc):
    return np.minimum(np.maximum(acc, 0) >> 1, 65535)


def classify(frame, q):
    """Fixed-point forward pass, identical to the Verilog core."""
    W1, b1, W2, b2, W3, b3 = q
    a1 = relu_q(frame.astype(np.int64) @ (W1 << 2).T + (b1 << 2))
    a2 = relu_q(((a1[None, :] * W2) >> 13).sum(axis=1) + (b2 << 2))
    y  = relu_q(((a2[None, :] * W3) >> 13).sum(axis=1) + (b3 << 2))
    return int(np.argmax(y))


def bits_to_int(bits):
    return int(''.join(str(int(b)) for b in bits), 2)


class Fpga:
    """Talks to cmd_ctrl.v on the board: 'W' = load weights, 'X' = classify one frame."""

    def __init__(self, port):
        try:
            self.ser = serial.Serial(port, BAUD, timeout=2.0)
        except serial.SerialException as e:
            print(f'Could not open {port}: {e}')
            print('Available serial ports (set PORT at the top of this file):')
            for p in serial.tools.list_ports.comports():
                print(f'   {p.device:12s} {p.description}')
            sys.exit(1)
        time.sleep(0.2)
        self.ser.reset_input_buffer()

    def read_byte(self):
        r = self.ser.read(1)
        if len(r) != 1:
            sys.exit(f'No reply from the FPGA. Is the bitstream loaded and is {PORT} the right port? '
                     f'Press btnC on the board and run the script again.')
        return r[0]

    def load_weights(self, path):
        words = [int(t, 16) for t in open(path).read().split()]
        payload = bytearray()
        for w in words:
            payload += bytes([(w >> 8) & 0xFF, w & 0xFF])          # high byte first
        checksum = sum(payload) & 0xFF
        self.ser.write(b'W' + bytes(payload) + bytes([checksum]))
        if self.read_byte() != ord('K'):
            sys.exit('FPGA rejected the weights (checksum error). Press btnC and try again.')
        return len(words)

    def classify(self, frame):
        self.ser.write(b'X' + np.packbits(frame).tobytes())         # 12 bytes, frame bit 0 = MSB of byte 0
        return self.read_byte()                                     # class: 0=N 1=S 2=V 3=F 4=Q


# ----------------------------------------------------------------------------- load data
csv_path = find(ECG_DIR, f'{RECORD}.csv')
header = pd.read_csv(csv_path, nrows=0).columns.tolist()
mlii = next(c for c in header if 'MLII' in str(c))
ecg = (pd.read_csv(csv_path, usecols=[mlii])[mlii].values - 1024.0) / 200.0   # mV

d = np.load(find(FRAMES_DIR, f'rec_{RECORD}.npz'))
X, y_true, r_peaks = d['X'].astype(np.uint8), d['y_cls'].astype(int), d['r_samples'].astype(int)
params_path = os.path.join(find(MODEL_DIR, f'rec_{RECORD}'), 'params_all.mem')
q = load_params(params_path)      # only used to double-check the FPGA's answers

fpga = Fpga(PORT)
t_load = time.time()
n_words = fpga.load_weights(params_path)
print(f'FPGA on {PORT}: {n_words} weights loaded in {time.time() - t_load:.2f} s')

# a beat can be classified once the next R peak has arrived (RR2 is part of the frame)
rr2_ms = np.array([bits_to_int(f[11:22]) for f in X])
ready = r_peaks + np.round(rr2_ms * FS / 1000.0).astype(int)

print(f'record {RECORD}: {len(X)} beats, ECG {len(ecg) / FS / 60:.1f} min')

# ----------------------------------------------------------------------------- state
S = dict(t=START_S, speed=SPEED, paused=False, last=time.perf_counter(),
         nxt=int(np.searchsorted(ready, START_S * FS)))
pred = {}
beat_no = {}       # beat number, same as the counter on the 7-segment display
chk = dict(same=0, total=0)
cm = np.zeros((5, 5), int)

# ----------------------------------------------------------------------------- figure
fig = plt.figure(figsize=(14, 8))
gs = fig.add_gridspec(2, 2, height_ratios=[2.0, 1.4], width_ratios=[1.0, 1.0], hspace=0.35, wspace=0.3)
ax_ecg = fig.add_subplot(gs[0, :])
ax_cm = fig.add_subplot(gs[1, 0])
ax_info = fig.add_subplot(gs[1, 1])
fig.suptitle(f'Event-driven patient-specific ANN-CAC on Basys 3  |  MIT-BIH record {RECORD}',
             fontsize=13, fontweight='bold')
(ecg_line,) = ax_ecg.plot([], [], lw=1.0, color='#263238')
ax_ecg.set_ylabel('ECG MLII (mV)')
ax_ecg.set_xlabel('time (s)')
ax_ecg.grid(alpha=0.25)


def on_key(ev):
    if ev.key == ' ':
        S['paused'] = not S['paused']
    elif ev.key == 'up':
        S['speed'] = min(S['speed'] * 2, 32)
    elif ev.key == 'down':
        S['speed'] = max(S['speed'] / 2, 0.125)


fig.canvas.mpl_connect('key_press_event', on_key)


def update(_):
    # ---- advance time and classify beats that are ready ----
    now = time.perf_counter()
    if not S['paused']:
        S['t'] = min(S['t'] + (now - S['last']) * S['speed'], len(ecg) / FS)
    S['last'] = now
    while S['nxt'] < len(X) and ready[S['nxt']] <= S['t'] * FS:
        i = S['nxt']
        pred[i] = fpga.classify(X[i])
        chk['total'] += 1
        chk['same'] += int(pred[i] == classify(X[i], q))
        cm[y_true[i], pred[i]] += 1
        beat_no[i] = int(cm.sum())
        S['nxt'] += 1

    # ---- ECG strip with labels ----
    t = S['t']
    t0, t1 = max(t - WINDOW_S, 0.0), max(t, WINDOW_S)
    s0, s1 = int(t0 * FS), int(t * FS)
    ecg_line.set_data(np.arange(s0, s1) / FS, ecg[s0:s1])
    for a in list(ax_ecg.texts) + list(ax_ecg.lines[1:]):
        a.remove()
    seg = ecg[s0:s1] if s1 > s0 else np.zeros(1)
    lo, hi = float(seg.min()), float(seg.max())
    ax_ecg.set_xlim(t0, t1)
    ax_ecg.set_ylim(lo - 0.9, hi + 1.0)
    for i in range(max(0, S['nxt'] - 40), S['nxt']):
        ts = r_peaks[i] / FS
        if ts < t0:
            continue
        p, tr = pred[i], y_true[i]
        ok = p == tr
        ax_ecg.text(ts, hi + 0.55, CLASS_NAMES[p], ha='center', va='center', fontsize=11,
                    fontweight='bold', color='white',
                    bbox=dict(boxstyle='round,pad=0.25', fc=CLASS_COLORS[p],
                              ec='black' if ok else 'red', lw=0.5 if ok else 2.5))
        ax_ecg.text(ts, hi + 0.1, f'#{beat_no[i]}', ha='center', va='center', fontsize=8, color='#546e7a')
        ax_ecg.text(ts, lo - 0.5, CLASS_NAMES[tr], ha='center', va='center', fontsize=10,
                    color='#37474f' if ok else 'red', fontweight='normal' if ok else 'bold')
    ax_ecg.set_title('top: FPGA label   |   bottom: original annotation   |   red = mismatch',
                     fontsize=10, loc='left')

    # ---- confusion matrix (all beats so far) ----
    ax_cm.clear()
    m = cm[:4, :5]
    ax_cm.imshow(np.log1p(m), cmap='Blues', aspect='auto')
    for r in range(4):
        for c in range(5):
            if m[r, c]:
                ax_cm.text(c, r, str(m[r, c]), ha='center', va='center', fontsize=11,
                           color='white' if m[r, c] > m.max() / 2 else 'black')
    ax_cm.set_xticks(range(5)); ax_cm.set_xticklabels(CLASS_NAMES)
    ax_cm.set_yticks(range(4)); ax_cm.set_yticklabels(['N', 'S', 'V', 'F'])
    ax_cm.set_xlabel('FPGA label')
    ax_cm.set_ylabel('original annotation')
    ax_cm.set_title('all beats so far', fontsize=10)

    # ---- accuracy + controls ----
    ax_info.clear(); ax_info.axis('off')
    n = int(cm.sum())
    acc = np.trace(cm) / n * 100 if n else 0.0
    if n:
        last = S['nxt'] - 1
        ax_info.text(0.05, 0.88, f'Beat {n}:  {CLASS_NAMES[pred[last]]}', fontsize=24, fontweight='bold',
                     color=CLASS_COLORS[pred[last]])
    ax_info.text(0.05, 0.70, f'Accuracy: {acc:.2f} %', fontsize=18, fontweight='bold')
    ax_info.text(0.05, 0.57, f'{int(np.trace(cm))} of {n} beats correct', fontsize=12)
    ax_info.text(0.05, 0.42, f'speed  x{S["speed"]:g}' + ('     PAUSED' if S['paused'] else ''),
                 fontsize=13, family='monospace', color='#c62828' if S['paused'] else 'black')
    ax_info.text(0.05, 0.32, f'classified on FPGA ({PORT})', fontsize=11, color='#1565c0')
    ax_info.text(0.05, 0.22, 'space : pause / resume\nup    : faster\ndown  : slower',
                 fontsize=11, family='monospace', va='top', color='#546e7a')
    return []


anim = FuncAnimation(fig, update, interval=60, cache_frame_data=False)
plt.show()

fpga.ser.close()
n = int(cm.sum())
if n:
    print(f'beats {n} | accuracy {np.trace(cm) / n * 100:.2f} % | '
          f'FPGA label = Python model label for {chk["same"]}/{chk["total"]} beats')
