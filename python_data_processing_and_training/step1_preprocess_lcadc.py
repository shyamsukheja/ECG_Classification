import os
import glob
import numpy as np
import pandas as pd

# ------------------------------------------------------------------------------
# 1. Paths & configuration
# ------------------------------------------------------------------------------
DATA_DIR   = '/kaggle/input/datasets/mondejar/mitbih-database/'
OUT_DIR    = '/kaggle/working/processed_96bit_single/'   # new folder for single-step data
FS         = 360
LSB        = 20        # 20 ADC units of the 2^11 range (Section II.B)
MULTI_STEP = False     # False = paper (Sec. II.B). True = fixed-level grid, 1 pulse per level crossed (ablation only)
HALF_WIN   = 37        # 37 events left + 37 events right of R = 74 morphology bits

EXCLUDED_RECORDS = {'102', '104', '107', '217'}   # paced records (AAMI)

# ANSI/AAMI EC57 5-class mapping (non-beat symbols like 'x', '~', '+', '!' are dropped)
AAMI_MAP = {
    'N': 0, 'L': 0, 'R': 0, 'e': 0, 'j': 0,   # N
    'A': 1, 'a': 1, 'J': 1, 'S': 1,           # S
    'V': 2, 'E': 2,                           # V
    'F': 3,                                   # F
    '/': 4, 'f': 4, 'Q': 4,                   # Q
}
CLASS_NAMES = ['N', 'S', 'V', 'F', 'Q']



# ------------------------------------------------------------------------------
# 2. LC-ADC simulation
# ------------------------------------------------------------------------------
def nyquist_to_lcadc(ecg_raw, lsb=20, multi_step=False):
    """
    Convert raw 11-bit MLII integers (360 Hz) into LC-ADC events.

    multi_step=False (paper, Sec. II.B):
        "Once the change of input is equal to or greater than 1 LSB over the reference
         point, the LC-ADC generates a crossing pulse and a polarity pulse. The reference
         point is updated with the current sample."
        -> max one event per sample, ref = current sample value.

    multi_step=True (ablation):
        fixed level grid ref0 + k*lsb, one event per grid level crossed
        (several events can share the same sample index).

    Returns: (sample index of each event, polarity bit of each event: 1 = rising, 0 = falling)
    """
    crossing_samples, polarities = [], []
    ref = int(ecg_raw[0])          # first Nyquist sample is the reference point

    for n in range(1, len(ecg_raw)):
        val = int(ecg_raw[n])
        if multi_step:
            while val - ref >= lsb:
                ref += lsb
                crossing_samples.append(n)
                polarities.append(1)
            while ref - val >= lsb:
                ref -= lsb
                crossing_samples.append(n)
                polarities.append(0)
        else:
            if val - ref >= lsb:
                crossing_samples.append(n)
                polarities.append(1)
                ref = val
            elif ref - val >= lsb:
                crossing_samples.append(n)
                polarities.append(0)
                ref = val

    return np.array(crossing_samples, dtype=np.int64), np.array(polarities, dtype=np.uint8)


def int_to_11bit(val_ms):
    """RR interval in ms (1 ms/bit, clamped to 0..2047) as 11-bit MSB-first binary (Fig. 3)."""
    v = int(np.clip(round(val_ms), 0, 2047))
    return np.array([(v >> b) & 1 for b in range(10, -1, -1)], dtype=np.uint8)


# ------------------------------------------------------------------------------
# 3. Per-record processing
# ------------------------------------------------------------------------------
def process_record(data_dir, record_id):
    csv_path = os.path.join(data_dir, f'{record_id}.csv')
    txt_path = os.path.join(data_dir, f'{record_id}annotations.txt')

    # MLII channel (column position differs, e.g. record 114)
    header = pd.read_csv(csv_path, nrows=0).columns.tolist()
    mlii_col = next((c for c in header if 'MLII' in str(c)), None)
    if mlii_col is None:
        print(f'  [skip] {record_id}: no MLII column')
        return None
    ecg_raw = pd.read_csv(csv_path, usecols=[mlii_col])[mlii_col].values

    # Beat annotations -> R-peak positions + AAMI class
    r_samples, r_classes = [], []
    with open(txt_path, 'r') as f:
        for line in f.readlines()[1:]:
            parts = line.strip().split()
            if len(parts) >= 3 and parts[2] in AAMI_MAP:
                r_samples.append(int(parts[1]))
                r_classes.append(AAMI_MAP[parts[2]])

    order = np.argsort(r_samples, kind='stable')
    r_samples = np.array(r_samples, dtype=np.int64)[order]
    r_classes = np.array(r_classes, dtype=np.int32)[order]
    total_beats = len(r_classes)

    # CGS 1% rule on the entire record (Section III.B, Table I)
    class_counts = [int(np.sum(r_classes == c)) for c in range(5)]
    kept_classes = [c for c in range(5) if class_counts[c] >= 0.01 * total_beats]
    group_name = '_'.join(CLASS_NAMES[c] for c in kept_classes)

    # Counts in the first 5 minutes (Table I, right half)
    first5 = r_classes[r_samples < 5 * 60 * FS]
    counts_5min = [int(np.sum(first5 == c)) for c in range(5)]

    # One row of Table I, same column order as the paper
    summary = {
        'Record': record_id,
        'N': class_counts[0], 'S': class_counts[1], 'V': class_counts[2],
        'F': class_counts[3], 'Q': class_counts[4],
        '1% Total': int(round(0.01 * total_beats)),
        'Total': total_beats,
        'N_5min': counts_5min[0], 'S_5min': counts_5min[1], 'V_5min': counts_5min[2],
        'F_5min': counts_5min[3], 'Q_5min': counts_5min[4],
        'Group': '(' + ', '.join(CLASS_NAMES[c] for c in kept_classes) + ')',
        # bookkeeping (not part of Table I)
        'CGS_Group': group_name,
        'Saved_Frames': 0,
        'Mean_Window_ms': np.nan,
    }

    # Group (N) records are not classified by the ANN-CAC
    if len(kept_classes) <= 1:
        return summary

    lc_samples, lc_pols = nyquist_to_lcadc(ecg_raw, lsb=LSB, multi_step=MULTI_STEP)
    n_lc = len(lc_samples)

    X_list, y_list, r_list, span_list = [], [], [], []
    for i in range(1, total_beats - 1):            # need previous and next beat for RR1/RR2
        cls = r_classes[i]
        if cls not in kept_classes:                # beats of classes below 1% are dropped
            continue

        r_idx = r_samples[i]
        # event closest in time to the annotated R peak
        lc_pos = int(np.searchsorted(lc_samples, r_idx))
        if lc_pos >= n_lc:
            lc_pos = n_lc - 1
        elif lc_pos > 0 and abs(lc_samples[lc_pos - 1] - r_idx) < abs(lc_samples[lc_pos] - r_idx):
            lc_pos -= 1

        if lc_pos < HALF_WIN or (lc_pos + HALF_WIN) > n_lc:
            continue

        rr1_bits = int_to_11bit((r_samples[i] - r_samples[i - 1]) * 1000.0 / FS)
        rr2_bits = int_to_11bit((r_samples[i + 1] - r_samples[i]) * 1000.0 / FS)
        morph_bits = lc_pols[lc_pos - HALF_WIN: lc_pos + HALF_WIN]   # 74 bits

        X_list.append(np.concatenate([rr1_bits, rr2_bits, morph_bits]))   # 22 + 74 = 96
        y_list.append(cls)
        r_list.append(r_idx)
        span_list.append((lc_samples[lc_pos + HALF_WIN - 1] - lc_samples[lc_pos - HALF_WIN]) * 1000.0 / FS)

    X = np.array(X_list, dtype=np.uint8)              # (M, 96)
    y_cls = np.array(y_list, dtype=np.int32)          # (M,)
    Y_onehot = np.eye(5, dtype=np.uint8)[y_cls]       # (M, 5)
    r_used = np.array(r_list, dtype=np.int64)         # (M,) R-peak sample index, used for time-ordered split

    group_dir = os.path.join(OUT_DIR, group_name)
    os.makedirs(group_dir, exist_ok=True)
    np.savez_compressed(
        os.path.join(group_dir, f'rec_{record_id}.npz'),
        X=X, Y=Y_onehot, y_cls=y_cls, r_samples=r_used,
        kept_classes=np.array(kept_classes, dtype=np.int32),
    )

    summary['Saved_Frames'] = len(X)
    summary['Mean_Window_ms'] = round(float(np.mean(span_list)), 1) if span_list else np.nan
    return summary


# ------------------------------------------------------------------------------
# 4. Run over all 44 non-paced records
# ------------------------------------------------------------------------------
if __name__ == '__main__':
    os.makedirs(OUT_DIR, exist_ok=True)
    all_records = sorted(
        os.path.basename(p).replace('annotations.txt', '')
        for p in glob.glob(os.path.join(DATA_DIR, '*annotations.txt'))
        if os.path.basename(p).replace('annotations.txt', '') not in EXCLUDED_RECORDS
    )

    rows = []
    for rec in all_records:
        res = process_record(DATA_DIR, rec)
        if res is not None:
            rows.append(res)

    df = pd.DataFrame(rows)

    # Table I row order: groups as in the paper, then records by number of non-N beats (descending)
    group_rank = {g: i for i, g in enumerate(['N_S', 'N_V', 'N_S_V', 'N_V_F', 'N'])}
    df['_g'] = df['CGS_Group'].map(group_rank).fillna(len(group_rank))
    df['_abn'] = df[['S', 'V', 'F', 'Q']].sum(axis=1)
    df = df.sort_values(['_g', '_abn'], ascending=[True, False]).drop(columns=['_g', '_abn'])

    TABLE_I_COLS = ['Record', 'N', 'S', 'V', 'F', 'Q', '1% Total', 'Total',
                    'N_5min', 'S_5min', 'V_5min', 'F_5min', 'Q_5min', 'Group']
    table_i = df[TABLE_I_COLS]
    table_i.to_csv(os.path.join(OUT_DIR, 'table_i.csv'), index=False)

    pd.set_option('display.width', 200)
    print(f'LC-ADC mode: {"multi-step" if MULTI_STEP else "single-step (Sec. II.B)"}, LSB = {LSB}\n')
    print('TABLE I - STATISTICS OF HEARTBEAT NUMBER IN EACH RECORD AND THE PROPOSED CGS')
    print('(columns N..Q = entire record, *_5min = first 5 minutes)')
    print(table_i.to_string(index=False))

    used = df[df['Saved_Frames'] > 0]
    print(f'\nSaved {used["Saved_Frames"].sum()} frames from {len(used)} records to {OUT_DIR}')
    print(f'Mean time span of the 74-event window: {used["Mean_Window_ms"].mean():.1f} ms')
