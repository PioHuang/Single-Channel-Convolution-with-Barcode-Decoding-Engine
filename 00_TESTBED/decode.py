#!/usr/bin/env python3
import argparse
import os
import sys

try:
    from PIL import Image, ImageDraw
except Exception:
    Image = None

# Reuse helpers from barcode.py when available
try:
    from barcode import read_hex_dat, derive_dims
except Exception:
    def read_hex_dat(path):
        data = []
        with open(path, 'r') as f:
            for line in f:
                line = line.strip()
                if not line or line.startswith('//'):
                    continue
                for tok in line.split():
                    try:
                        data.append(int(tok, 16) & 0xFF)
                    except ValueError:
                        pass
        return data

    def derive_dims(n: int):
        import math
        root = int(math.isqrt(n))
        if root * root == n:
            return root, root
        if n % 64 == 0:
            return 64, n // 64
        for w in range(root, 1, -1):
            if n % w == 0:
                return w, n // w
        return n, 1


def load_source(path: str, forced_width: int | None = None):
    ext = os.path.splitext(path)[1].lower()
    if ext == '.dat':
        values = read_hex_dat(path)
        if forced_width:
            if len(values) % forced_width != 0:
                raise ValueError(f"Data length {len(values)} not divisible by width {forced_width}")
            w = forced_width
            h = len(values) // w
        else:
            w, h = derive_dims(len(values))
        return values, w, h
    else:
        if Image is None:
            raise RuntimeError("Pillow not installed. Install with: pip install pillow")
        img = Image.open(path).convert('L')
        w, h = img.size
        values = list(img.getdata())
        return values, w, h


def main(argv: list[str]) -> int:
    p = argparse.ArgumentParser(description="Query an 8-bit pixel from an image or .dat file and print hex")
    p.add_argument('input', help="Path to input image (.png/.jpg/...) or .dat hex file")
    g = p.add_mutually_exclusive_group(required=True)
    g.add_argument('--xy', nargs=2, type=int, metavar=('X','Y'), help="Coordinate (x y)")
    g.add_argument('--addr', type=int, help="Linear address index (row-major)")
    p.add_argument('--width', type=int, help="Width when using --addr with .dat or ambiguous dimensions")
    p.add_argument('--no-prefix', action='store_true', help="Print hex without 0x prefix")
    p.add_argument('--show', action='store_true', help="Open a window to visualize the image")
    p.add_argument('--grid', action='store_true', help="Render a grid with each cell labeled by its hex value")
    p.add_argument('--save', type=str, help="Save visualization to path instead of opening a window")
    p.add_argument('--scale', type=int, default=1, help="Integer up-scale for display/grid cell size (default: 1)")

    args = p.parse_args(argv[1:])

    if not os.path.isfile(args.input):
        print(f"Input not found: {args.input}", file=sys.stderr)
        return 2

    values, w, h = load_source(args.input, args.width)

    if args.xy is not None:
        x, y = args.xy
        if not (0 <= x < w and 0 <= y < h):
            print(f"Out of bounds: (x,y)=({x},{y}) for image size {w}x{h}", file=sys.stderr)
            return 2
        idx = y * w + x
    else:
        idx = args.addr
        if idx is None:
            print("--addr required when --xy not provided", file=sys.stderr)
            return 2
        if not (0 <= idx < len(values)):
            print(f"Address out of range: {idx} (0..{len(values)-1})", file=sys.stderr)
            return 2
        # derive (x,y) from addr for marking
        x = idx % w
        y = idx // w

    val = values[idx] & 0xFF
    if args.no_prefix:
        print(f"{val:02X}")
    else:
        print(f"0x{val:02X}")

    if args.show or args.grid or args.save:
        if Image is None:
            print("Pillow not installed. Install with: pip install pillow", file=sys.stderr)
            return 2
        if args.grid:
            cell = max(1, args.scale)
            # Create a grid canvas
            img = Image.new('RGB', (w * cell, h * cell), (255, 255, 255))
            draw = ImageDraw.Draw(img)
            for yy in range(h):
                for xx in range(w):
                    v = values[yy * w + xx] & 0xFF
                    # fill with grayscale background
                    fill = (v, v, v)
                    x0, y0 = xx * cell, yy * cell
                    x1, y1 = x0 + cell - 1, y0 + cell - 1
                    draw.rectangle([x0, y0, x1, y1], fill=fill, outline=(120, 120, 120))
                    # label with hex
                    label = f"{v:02X}"
                    # choose contrasting text color
                    tcol = (0, 0, 0) if v >= 128 else (255, 255, 255)
                    if cell >= 8:
                        try:
                            bbox = draw.textbbox((0, 0), label)
                            tw = bbox[2] - bbox[0]
                            th = bbox[3] - bbox[1]
                        except Exception:
                            tw = th = 0
                        tx = x0 + max(0, (cell - tw) // 2)
                        ty = y0 + max(0, (cell - th) // 2)
                        draw.text((tx, ty), label, fill=tcol)
            # highlight selected pixel if provided
            if args.xy is not None or args.addr is not None:
                hx, hy = x * cell, y * cell
                draw.rectangle([hx, hy, hx + cell - 1, hy + cell - 1], outline=(255, 0, 0), width=1)
        else:
            # build simple grayscale image
            img = Image.frombytes('L', (w, h), bytes(values)).convert('RGB')
            draw = ImageDraw.Draw(img)
            # highlight selected pixel
            draw.rectangle([x, y, x, y], outline=(255, 0, 0))
            if args.scale and args.scale > 1:
                img = img.resize((w * args.scale, h * args.scale), resample=Image.NEAREST)
        if args.save:
            img.save(args.save)
            print(f"Saved: {args.save}")
        elif args.show or args.grid:
            img.show()
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))


