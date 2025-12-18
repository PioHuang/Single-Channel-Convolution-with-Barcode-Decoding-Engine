#!/usr/bin/env python3
import argparse
import os
import random
import sys

# Reuse helpers/constants from barcode.py when available
try:
    from barcode import (
        BARCODE_START,
        BARCODE_STOP,
        STOP_OFFSET,
        write_png_from_lsb,
    )
except Exception as e:  # pragma: no cover
    print("[ERROR] Missing barcode.py helpers. Please keep edgecase.py next to barcode.py.", file=sys.stderr)
    sys.exit(1)

# 11-bit codes as used in reference RTL (MSB-leftmost mapping)
BARCODE_ONE   = "11001101100"
BARCODE_TWO   = "11001100110"
BARCODE_THREE = "10010011000"


def make_base_image(width: int, height: int, random_highbits: bool, seed: int | None) -> list[int]:
    if seed is not None:
        random.seed(seed)
    values: list[int] = []
    for _ in range(width * height):
        high = random.randrange(0, 256) & 0xFE if random_highbits else 0x00
        values.append(high)  # LSB cleared initially
    return values


def set_lsb(values: list[int], width: int, height: int, x: int, y: int, bit: int) -> None:
    if 0 <= x < width and 0 <= y < height:
        idx = y * width + x
        values[idx] = (values[idx] & 0xFE) | (1 if bit else 0)


def _stamp_bits(values: list[int], width: int, height: int, col: int, row: int, bar_height: int, bits: str) -> None:
    for j, b in enumerate(bits):
        v = 1 if b == '1' else 0
        x = col + j
        for yy in range(row, row + bar_height):
            set_lsb(values, width, height, x, yy, v)


def stamp_barcode(values: list[int], width: int, height: int, col: int, row: int, bar_height: int,
                  k: int | None = None, s: int | None = None, d: int | None = None) -> None:
    # Draw start pattern
    for j, b in enumerate(BARCODE_START):
        v = 1 if b == '1' else 0
        x = col + j
        for yy in range(row, row + bar_height):
            set_lsb(values, width, height, x, yy, v)

    # Draw stop pattern at fixed offset
    base = col + STOP_OFFSET
    for j, b in enumerate(BARCODE_STOP):
        v = 1 if b == '1' else 0
        x = base + j
        for yy in range(row, row + bar_height):
            set_lsb(values, width, height, x, yy, v)

    # Optional payload (K/S/D) in the 33-bit window between start and stop
    # Positions: K at col+11, S at col+22, D at col+33 (each 11 bits)
    if k is not None or s is not None or d is not None:
        def to_11b(v: int) -> str:
            v = int(v) & ((1 << 11) - 1)
            return format(v, '011b')

        # Known RTL codes for recognized values; otherwise fall back to deterministic 11-bit encoding
        codeK = {1: BARCODE_ONE, 2: BARCODE_TWO, 3: BARCODE_THREE}.get(k, to_11b(k if k is not None else 0))
        codeS = {1: BARCODE_ONE, 2: BARCODE_TWO}.get(s, to_11b(s if s is not None else 0))
        codeD = {1: BARCODE_ONE, 2: BARCODE_TWO}.get(d, to_11b(d if d is not None else 0))
        _stamp_bits(values, width, height, col + 11, row, bar_height, codeK)
        _stamp_bits(values, width, height, col + 22, row, bar_height, codeS)
        _stamp_bits(values, width, height, col + 33, row, bar_height, codeD)


def write_dat(path: str, values: list[int]) -> None:
    with open(path, 'w') as f:
        for v in values:
            f.write(f"{v & 0xFF:02X}\n")


def ensure_dir(path: str) -> None:
    os.makedirs(path, exist_ok=True)


def make_and_save_case(outdir: str, width: int, height: int, name_prefix: str,
                       k: int, s: int, d: int,
                       add_decoys: bool) -> None:
    # bottom-right-most valid location that fully fits
    col_fit = max(0, width - (STOP_OFFSET + len(BARCODE_STOP)))
    row_fit = max(0, height - 10)

    values = make_base_image(width, height, random_highbits=False, seed=None)

    # Stamp valid barcode at bottom-right-most corner with payload
    stamp_barcode(values, width, height, col_fit, row_fit, 10, k=k, s=s, d=d)

    # Add multiple misleading decoys (height 8/9) at safe positions
    if add_decoys:
        decoys = [
            (2, 10, 9),  # fits width
            (16, 25, 8), # fits width
            (32, 40, 9), # might overflow in width; acceptable as extra stress
        ]
        for dc_col, dc_row, dc_h in decoys:
            stamp_barcode(values, width, height, dc_col, dc_row, dc_h)

    # Name includes K,S,D in middle (two-digit each) and trailing col/row token for verifier
    mid = f"{k:02d}{s:02d}{d:02d}"
    base_name = f"{name_prefix}_{mid}_{col_fit}{row_fit:02d}"
    dat_path = os.path.join(outdir, base_name + '.dat')
    write_dat(dat_path, values)

    png_path = os.path.join(outdir, base_name + '_lsb.png')
    try:
        write_png_from_lsb(values, png_path)
    except Exception as e:  # pragma: no cover
        print(f"[WARN] Could not write PNG for {base_name}: {e}", file=sys.stderr)
    print(f"[OK] Generated {os.path.basename(dat_path)} (valid at col,row,h)=({col_fit},{row_fit},10) K={k} S={s} D={d}")


def main(argv: list[str]) -> int:
    p = argparse.ArgumentParser(description="Generate 64x64 barcode edge-case patterns (.dat + _lsb.png)")
    p.add_argument('--outdir', default=os.path.join(os.path.dirname(os.path.abspath(__file__)), 'PATTERNS'),
                   help="Output directory (default: 00_TESTBED/PATTERNS)")
    p.add_argument('--width', type=int, default=64)
    p.add_argument('--height', type=int, default=64)
    p.add_argument('--k', type=int, default=3, help="Kernel size to encode (supported: 3)")
    p.add_argument('--s', type=int, default=1, help="Stride size to encode (supported: 1 or 2)")
    p.add_argument('--d', type=int, default=2, help="Dilation size to encode (supported: 1 or 2)")
    p.add_argument('--with-decoys', action='store_true', help="Add multiple misleading short-height barcodes in the same image")

    args = p.parse_args(argv[1:])

    ensure_dir(args.outdir)

    # Generate two variants: a clean one and one with decoys
    make_and_save_case(args.outdir, args.width, args.height, name_prefix="imgE_clean", k=args.k, s=args.s, d=args.d, add_decoys=False)
    make_and_save_case(args.outdir, args.width, args.height, name_prefix="imgE_decoys", k=args.k, s=args.s, d=args.d, add_decoys=True)

    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))


