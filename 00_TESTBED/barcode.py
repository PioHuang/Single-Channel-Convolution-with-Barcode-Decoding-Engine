#!/usr/bin/env python3
import os
import sys
import math
from glob import glob

try:
    from PIL import Image
except Exception as e:  # pragma: no cover
    print("[ERROR] Pillow (PIL) is required. Install with: pip install pillow", file=sys.stderr)
    sys.exit(1)


def read_hex_dat(path):
    """Read a Verilog $readmemh-style .dat (hex bytes), return list[int 0..255]."""
    data = []
    with open(path, 'r') as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith('//'):
                continue
            # Split by whitespace; tokens are hex bytes without 0x prefix
            for tok in line.split():
                try:
                    data.append(int(tok, 16) & 0xFF)
                except ValueError:
                    # Ignore non-hex tokens/comments
                    pass
    return data


def derive_dims(n):
    """Derive (width, height) from total pixel count n. Prefer square if possible."""
    root = int(math.isqrt(n))
    if root * root == n:
        return root, root
    # fallback: prefer 64-wide grids common in patterns
    if n % 64 == 0:
        return 64, n // 64
    # otherwise try a reasonable aspect (nearest to square)
    for w in range(root, 1, -1):
        if n % w == 0:
            return w, n // w
    return n, 1


def lsb_image_bytes(values):
    """Convert list[int] to bytes where LSB 1->255 (white), 0->0 (black)."""
    return bytes(255 if (v & 1) else 0 for v in values)


def write_png_from_lsb(values, out_path):
    w, h = derive_dims(len(values))
    if w * h != len(values):
        raise ValueError(f"Data length {len(values)} cannot form rectangular image (w*h={w*h}).")
    img_bytes = lsb_image_bytes(values)
    img = Image.frombytes('L', (w, h), img_bytes)
    img.save(out_path)
    return w, h


def parse_col_row_from_name(path):
    base = os.path.basename(path)
    name, _ = os.path.splitext(base)
    token = name.split('_')[-1]
    digits = ''.join(ch for ch in token if ch.isdigit())
    if not digits:
        return None
    if len(digits) >= 3:
        return int(digits[0]), int(digits[1:])
    if len(digits) == 2:
        return int(digits[0]), int(digits[1])
    return int(digits[0]), 0


BARCODE_HEIGHT = 10
BARCODE_START  = "11010011100"   # 11 bits, MSB-leftmost mapped to col
BARCODE_STOP   = "1100011101011" # 13 bits, MSB-leftmost mapped to col
STOP_OFFSET    = 44


def verify_barcode(values, w, h, col, row):
    if col < 0 or row < 0:
        return False, "Negative coordinate"
    if row + BARCODE_HEIGHT > h:
        return False, f"Row window {row}..{row+BARCODE_HEIGHT-1} out of bounds (h={h})"
    if col + len(BARCODE_START) > w:
        return False, f"Start window beyond width (col={col}, w={w})"
    if col + STOP_OFFSET + len(BARCODE_STOP) > w:
        return False, f"Stop window beyond width (col+44={col+STOP_OFFSET}, w={w})"

    def pix(r, c):
        return values[r * w + c] & 1

    def check_at(c0, bits):
        for j, b in enumerate(bits):
            exp = 1 if b == '1' else 0
            for rr in range(row, row + BARCODE_HEIGHT):
                if pix(rr, c0 + j) != exp:
                    return False
        return True

    ok_start = check_at(col, BARCODE_START)
    ok_stop  = check_at(col + STOP_OFFSET, BARCODE_STOP)
    if ok_start and ok_stop:
        return True, "start/stop match"
    if not ok_start and not ok_stop:
        return False, "start and stop both mismatch"
    if not ok_start:
        return False, "start mismatch"
    return False, "stop mismatch"


def is_img_pattern(path):
    base = os.path.basename(path)
    return base.startswith('img') and base.endswith('.dat')


def default_input_paths():
    here = os.path.dirname(os.path.abspath(__file__))
    patt_dir = os.path.join(here, 'PATTERNS')
    # Process only image patterns, skip golden_ and weight_
    return sorted(p for p in glob(os.path.join(patt_dir, '*.dat')) if is_img_pattern(p))


def out_path_for(input_path):
    base, _ = os.path.splitext(input_path)
    return base + '_lsb.png'


def main(argv):
    if len(argv) > 1:
        inputs = [p for p in argv[1:] if os.path.isfile(p)]
        if not inputs:
            print("No valid input .dat paths provided.", file=sys.stderr)
            return 2
    else:
        inputs = default_input_paths()
        if not inputs:
            print("No input .dat files found under PATTERNS/", file=sys.stderr)
            return 2

    ret = 0
    for path in inputs:
        try:
            values = read_hex_dat(path)
            out_png = out_path_for(path)
            w, h = write_png_from_lsb(values, out_png)
            msg = f"[OK] {os.path.basename(path)} -> {os.path.basename(out_png)}"
            cr = parse_col_row_from_name(path)
            if cr is not None:
                col, row = cr
                ok, why = verify_barcode(values, w, h, col, row)
                status = "PASS" if ok else "FAIL"
                msg += f" | verify({col},{row}): {status} [{why}]"
            print(msg)
        except Exception as e:
            print(f"[FAIL] {path}: {e}", file=sys.stderr)
            ret = 1
    return ret


if __name__ == '__main__':
    sys.exit(main(sys.argv))


