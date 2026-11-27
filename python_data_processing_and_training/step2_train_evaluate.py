import os
import json
import glob
import time
import numpy as np
import pandas as pd

# ==============================================================================
# 1. Configuration
# ==============================================================================
DATA_ROOT = '/kaggle/working/processed_96bit_single/'     # output of step 1
OUT_DIR   = '/kaggle/working/benchmark_tables_single/'
MODEL_DIR = '/kaggle/working/verilog_models/'             # one sub-folder per record

MIN_EPOCHS        = 200      # Fig. 6 shows 200 epochs
MAX_EPOCHS        = 600      # cap for hard records
CHECK_EVERY       = 20       # stopping-criterion check interval (epochs)
TARGET_TRAIN_ACC  = 0.996    # Table II "target training accuracy" (value is our choice)
TARGET_MIN_SE     = 0.985    # additionally require every active class SE >= 98.5 %

SAMPLES_PER_CLASS = 4        # Sec. III.D: m = 12 for 3 classes -> 4 per class
LEARNING_RATE     = 0.001    # Sec. III.D
L2_LAMBDA         = 0.0001   # Sec. III.D
MAX_RETRIES       = 3        # new seed if an output ReLU dies
SEED              = 42

CLASS_NAMES = ['N', 'S', 'V', 'F', 'Q']
GROUP_ORDER = ['N_S', 'N_V', 'N_S_V', 'N_V_F']


# ==============================================================================
# 2. Model, biased training (Table II), fixed-point inference (Fig. 7)
# ==============================================================================
def init_params(seed):
    """Gaussian init, scaled by 1/sqrt(fan_in) ("Gaussian distribution and normalize them")."""
    rng = np.random.default_rng(seed)
    W1 = rng.normal(0.0, 1.0 / np.sqrt(96), (32, 96))
    b1 = rng.normal(0.0, 0.05, 32)
    W2 = rng.normal(0.0, 1.0 / np.sqrt(32), (16, 32))
    b2 = rng.normal(0.0, 0.05, 16)
    W3 = rng.normal(0.0, 1.0 / np.sqrt(16), (5, 16))
    b3 = np.full(5, 0.05)                 # small positive bias keeps output ReLUs alive at start
    return [W1, b1, W2, b2, W3, b3]


def forward_float(X, params):
    W1, b1, W2, b2, W3, b3 = params
    z1 = X @ W1.T + b1; a1 = np.maximum(0.0, z1)
    z2 = a1 @ W2.T + b2; a2 = np.maximum(0.0, z2)
    z3 = a2 @ W3.T + b3; a3 = np.maximum(0.0, z3)    # ReLU on output too (Eq. 7)
    return z1, a1, z2, a2, z3, a3


def per_class_recall(pred, y, classes):
    return {c: float(np.mean(pred[y == c] == c)) for c in classes}


def train_biased_sgd(X_tr, Y_tr, y_tr, seed):
    """
    Table II: each update uses m = SAMPLES_PER_CLASS * n_classes samples with equal class
    proportion; T = floor(ts / m) updates per epoch; loop until target training accuracy.
    Cost: C = 1/(2m) sum ||a - y||^2 + lambda/(2m) sum w^2   (Eq. 3, Eq. 4 with corrected sign)
    """
    active = np.unique(y_tr)
    class_idx = {c: np.where(y_tr == c)[0] for c in active}
    m = SAMPLES_PER_CLASS * len(active)
    T = max(1, len(X_tr) // m)

    best = None   # (score, params, epochs_trained)

    for attempt in range(MAX_RETRIES):
        cur_seed = seed + attempt * 101
        W1, b1, W2, b2, W3, b3 = init_params(cur_seed)
        rng = np.random.default_rng(cur_seed)
        dead_relu = False
        epochs_trained = MAX_EPOCHS

        for ep in range(1, MAX_EPOCHS + 1):
            for _ in range(T):
                batch = np.concatenate([rng.choice(class_idx[c], SAMPLES_PER_CLASS, replace=True)
                                        for c in active])
                xb, yb = X_tr[batch], Y_tr[batch]
                z1, a1, z2, a2, z3, a3 = forward_float(xb, [W1, b1, W2, b2, W3, b3])

                d3 = ((a3 - yb) / m) * (z3 > 0)
                dW3 = d3.T @ a2 + (L2_LAMBDA / m) * W3; db3 = d3.sum(0)
                d2 = (d3 @ W3) * (z2 > 0)
                dW2 = d2.T @ a1 + (L2_LAMBDA / m) * W2; db2 = d2.sum(0)
                d1 = (d2 @ W2) * (z1 > 0)
                dW1 = d1.T @ xb + (L2_LAMBDA / m) * W1; db1 = d1.sum(0)

                W3 -= LEARNING_RATE * dW3; b3 -= LEARNING_RATE * db3
                W2 -= LEARNING_RATE * dW2; b2 -= LEARNING_RATE * db2
                W1 -= LEARNING_RATE * dW1; b1 -= LEARNING_RATE * db1

            # early dead-ReLU check: some class almost never predicted
            if ep == 40:
                pred = np.argmax(forward_float(X_tr, [W1, b1, W2, b2, W3, b3])[-1], axis=1)
                if min(per_class_recall(pred, y_tr, active).values()) < 0.05:
                    dead_relu = True
                    epochs_trained = ep            # (fix) report the real number of epochs
                    break

            # Table II stopping criterion, checked on TRAINING data only
            if ep >= MIN_EPOCHS and (ep % CHECK_EVERY == 0 or ep == MAX_EPOCHS):
                pred = np.argmax(forward_float(X_tr, [W1, b1, W2, b2, W3, b3])[-1], axis=1)
                tr_acc = float(np.mean(pred == y_tr))
                min_se = min(per_class_recall(pred, y_tr, active).values())
                if tr_acc >= TARGET_TRAIN_ACC and min_se >= TARGET_MIN_SE:
                    epochs_trained = ep
                    break

        if dead_relu and attempt < MAX_RETRIES - 1:
            continue

        params = [W1, b1, W2, b2, W3, b3]
        pred = np.argmax(forward_float(X_tr, params)[-1], axis=1)
        tr_acc = float(np.mean(pred == y_tr))
        min_se = min(per_class_recall(pred, y_tr, active).values())
        score = 0.5 * tr_acc + 0.5 * min_se          # model selection on training data only
        if best is None or score > best[0]:
            best = (score, [p.copy() for p in params], epochs_trained)
        if min_se >= 0.85:
            break

    return best[1], best[2]


def quantize_q1_14(arr):
    """Weights/biases: 16-bit fixed point, 1 sign + 1 integer + 14 fractional bits."""
    return np.clip(np.round(arr * (1 << 14)), -32768, 32767).astype(np.int64)


def relu_to_uq1_15(acc_q16):
    """Accumulator (sign + 7 int + 16 frac) -> ReLU -> unsigned 1 int + 15 frac (saturating)."""
    return np.minimum(np.maximum(acc_q16, 0) >> 1, 65535).astype(np.int64)


def forward_fixed_point(X_bin, q_params):
    W1, b1, W2, b2, W3, b3 = q_params
    X_i = X_bin.astype(np.int64)
    acc1 = X_i @ (W1 << 2).T + (b1 << 2)                                  # layer 1: add weights where input = 1
    a1 = relu_to_uq1_15(acc1)
    acc2 = ((a1[:, None, :] * W2[None, :, :]) >> 13).sum(axis=2) + (b2 << 2)   # Q1.15 * Q1.14 -> Q.16
    a2 = relu_to_uq1_15(acc2)
    acc3 = ((a2[:, None, :] * W3[None, :, :]) >> 13).sum(axis=2) + (b3 << 2)
    return relu_to_uq1_15(acc3)


def predict(X_bin, q_params):
    """Max Out. Returns predictions and how many beats had all-zero outputs (tie -> class 0 = N)."""
    out = forward_fixed_point(X_bin, q_params)
    return np.argmax(out, axis=1), int(np.sum(out.max(axis=1) == 0))


# ==============================================================================
# 3. Splits and metrics
# ==============================================================================
def split_indices(y_cls, rng):
    """Random 70/30 split within each class (Sec. III.B)."""
    tr, te = [], []
    for c in np.unique(y_cls):
        idx = np.where(y_cls == c)[0].copy()
        rng.shuffle(idx)
        k = int(0.7 * len(idx))
        tr.extend(idx[:k]); te.extend(idx[k:])
    return np.array(tr), np.array(te)


def metrics_from_cm(cm, active_classes):
    """ACC, SE, +P, FPR per class (one-vs-rest). Classes not in the record's group are shown as '-'."""
    total = int(cm.sum())
    row = {}
    for c, name in enumerate(['N', 'S', 'V', 'F']):
        if c not in active_classes:
            for k in ('ACC', 'SE', '+P', 'FPR'):
                row[f'{k}_{name}'] = '-'
            continue
        tp = int(cm[c, c]); fn = int(cm[c].sum() - tp); fp = int(cm[:, c].sum() - tp)
        tn = total - tp - fn - fp
        f = lambda a, b: f'{a / b * 100:.2f}' if b > 0 else '-'
        row[f'ACC_{name}'] = f(tp + tn, total)
        row[f'SE_{name}'] = f(tp, tp + fn)
        row[f'+P_{name}'] = f(tp, tp + fp)
        row[f'FPR_{name}'] = f(fp, fp + tn)
    return row


def confusion(y_true, y_pred):
    cm = np.zeros((5, 5), dtype=np.int64)
    np.add.at(cm, (y_true, y_pred), 1)
    return cm


def table_iv(cm):
    """Table IV layout: rows = target label, columns = detected label (N, S, V, F)."""
    return pd.DataFrame(cm[:4, :4],
                        index=pd.Index(['N', 'S', 'V', 'F'], name='Target \\ Detected'),
                        columns=['N', 'S', 'V', 'F'])


# ==============================================================================
# 4. Export trained model for Verilog
# ==============================================================================
def _write_mem_hex16(path, values):
    """One 16-bit two's-complement word per line, 4 hex digits (for $readmemh)."""
    with open(path, 'w') as f:
        for v in np.asarray(values).ravel():
            f.write(f'{int(v) & 0xFFFF:04X}\n')


def save_verilog_model(rec, group_label, active, params, q, ep, X_bin, y, te, acc_test, acc_full):
    """
    Writes to MODEL_DIR/rec_<id>/:
      W1.mem (32x96), b1.mem (32), W2.mem (16x32), b2.mem (16), W3.mem (5x16), b3.mem (5)
          Q1.14, 16-bit two's complement, row-major: line = neuron * fan_in + input
      params_all.mem  all of the above concatenated in that order (one SRAM image)
      test_inputs.mem    96-bit input frames of the 30 % test beats, binary, for $readmemb
      test_outputs.mem   expected layer-3 outputs, 5 x UQ1.15 words per beat (bit-exact reference)
      test_labels.mem    expected detected class (0=N 1=S 2=V 3=F 4=Q), hex
      test_targets.mem   true annotated class, hex
      weights_float.npz  float weights before quantisation
      meta.json          formats, address map, group, accuracies
    """
    d = os.path.join(MODEL_DIR, f'rec_{rec}')
    os.makedirs(d, exist_ok=True)

    names = ['W1', 'b1', 'W2', 'b2', 'W3', 'b3']
    for n, arr in zip(names, q):
        _write_mem_hex16(os.path.join(d, f'{n}.mem'), arr)
    _write_mem_hex16(os.path.join(d, 'params_all.mem'), np.concatenate([a.ravel() for a in q]))
    np.savez(os.path.join(d, 'weights_float.npz'), **dict(zip(names, params)))

    # bit-exact test vectors from the same fixed-point model
    Xt = X_bin[te]
    out = forward_fixed_point(Xt, q)
    pred = np.argmax(out, axis=1)
    with open(os.path.join(d, 'test_inputs.mem'), 'w') as f:
        for row in Xt:
            f.write(''.join(str(int(b)) for b in row) + '\n')      # leftmost char = frame bit 0
    with open(os.path.join(d, 'test_outputs.mem'), 'w') as f:
        for row in out:
            f.write(' '.join(f'{int(v):04X}' for v in row) + '\n')
    with open(os.path.join(d, 'test_labels.mem'), 'w') as f:
        f.writelines(f'{int(p):X}\n' for p in pred)
    with open(os.path.join(d, 'test_targets.mem'), 'w') as f:
        f.writelines(f'{int(t):X}\n' for t in y[te])

    offsets, off = {}, 0
    for n, arr in zip(names, q):
        offsets[n] = {'offset': off, 'length': int(arr.size), 'shape': list(arr.shape)}
        off += int(arr.size)

    meta = {
        'record': rec,
        'group': group_label,
        'active_classes': [CLASS_NAMES[c] for c in active],
        'class_index': {n: i for i, n in enumerate(CLASS_NAMES)},
        'topology': '96-32-16-5, ReLU on every layer, Max Out (argmax, ties -> lowest index)',
        'weight_format': 'Q1.14: 16-bit two\'s complement (1 sign, 1 integer, 14 fraction bits)',
        'params_all_address_map': offsets,
        'input_frame': ('96 bits: [0:10] RR1 MSB-first (ms), [11:21] RR2 MSB-first (ms), [22:95] 74 LC-ADC '
                        'polarity bits. In test_inputs.mem the leftmost character is bit 0, so after '
                        '$readmemb into reg [95:0], frame bit j is vec[95-j].'),
        'fixed_point_datapath': {
            'accumulator': '24-bit, 1 sign + 7 integer + 16 fraction (Q7.16)',
            'layer1': 'acc = sum_{j: x_j=1} (W1[i][j] << 2) + (b1[i] << 2)',
            'layer2_3': 'acc = sum_j ((a_j * W[i][j]) >>> 13) + (b[i] << 2); a_j is UQ1.15, W is Q1.14',
            'activation': 'a = (acc < 0) ? 0 : min(acc >>> 1, 16\'hFFFF)  -> UQ1.15',
        },
        'epochs_trained': int(ep),
        'test30_accuracy_pct': round(acc_test, 2),
        'full100_accuracy_pct': round(acc_full, 2),
        'n_test_vectors': int(len(te)),
        'max_abs_float_weight': float(max(np.abs(p).max() for p in params)),
    }
    with open(os.path.join(d, 'meta.json'), 'w') as f:
        json.dump(meta, f, indent=2)


# ==============================================================================
# 5. Main loop over the 30 CGS records -> Table III, Table IV, Verilog models
# ==============================================================================
EVALS = {
    'test30':  'scored on the unseen 30 % verification beats',
    'full100': 'scored on 100 % of each record (training + verification beats), as in the paper',
}


def main():
    os.makedirs(OUT_DIR, exist_ok=True)
    os.makedirs(MODEL_DIR, exist_ok=True)
    rows = {e: [] for e in EVALS}
    cm_tot = {e: np.zeros((5, 5), dtype=np.int64) for e in EVALS}
    t_global = time.time()

    for grp in GROUP_ORDER:
        group_label = '(' + grp.replace('_', ', ') + ')'
        for path in sorted(glob.glob(os.path.join(DATA_ROOT, grp, 'rec_*.npz'))):
            rec = os.path.basename(path)[4:-4]
            d = np.load(path)
            X_bin = d['X'].astype(np.uint8)
            X = X_bin.astype(np.float64)
            Y = d['Y'].astype(np.float64)
            y = d['y_cls'].astype(np.int64)
            active = sorted(np.unique(y).tolist())

            t0 = time.time()
            tr, te = split_indices(y, np.random.default_rng(SEED))
            params, ep = train_biased_sgd(X[tr], Y[tr], y[tr], seed=SEED)
            q = [quantize_q1_14(p) for p in params]
            max_w = max(np.abs(p).max() for p in params)

            log, acc = [], {}
            for e, idx in (('test30', te), ('full100', np.arange(len(y)))):
                pred, n_tie = predict(X_bin[idx], q)
                cm = confusion(y[idx], pred)
                cm_tot[e] += cm
                rows[e].append({'Record': rec, **metrics_from_cm(cm, active), 'Group': group_label})
                acc[e] = float(np.mean(pred == y[idx]) * 100)
                log.append(f'{e}={acc[e]:.2f}% (ties {n_tie})')

            save_verilog_model(rec, group_label, active, params, q, ep, X_bin, y, te,
                               acc['test30'], acc['full100'])

            warn = '  (|w|>=2: Q1.14 clipped!)' if max_w >= 2 else ''
            print(f'{group_label:10s} {rec} | ep={ep:3d} ({time.time() - t0:5.1f}s) | '
                  f'max|w|={max_w:.3f} | ' + ' | '.join(log) + warn)

    print(f'\nFinished in {(time.time() - t_global) / 60:.1f} min.')
    pd.set_option('display.max_columns', None)
    pd.set_option('display.width', 250)

    for e, desc in EVALS.items():
        total = {'Record': 'Total', **metrics_from_cm(cm_tot[e], [0, 1, 2, 3]), 'Group': ''}
        t3 = pd.DataFrame(rows[e] + [total])
        t4 = table_iv(cm_tot[e])
        t3.to_csv(os.path.join(OUT_DIR, f'table_iii_{e}.csv'), index=False)
        t4.to_csv(os.path.join(OUT_DIR, f'table_iv_{e}.csv'))

        print('\n' + '=' * 110)
        print(f'TABLE III - CLASSIFICATION ACCURACY ON EACH RECORD (%) - {desc}')
        print('=' * 110)
        print(t3.to_string(index=False))
        print(f'\nTABLE IV - DETECTED FUSION MATRIX - {desc}')
        print(t4.to_string())
        n_q = int(cm_tot[e][:4, 4].sum())
        if n_q:
            print(f'({n_q} beats were detected as Q and are not shown in the 4x4 matrix)')


if __name__ == '__main__':
    main()
