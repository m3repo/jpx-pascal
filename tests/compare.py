#!/usr/bin/env python3
"""Compare decoded components with reference images.

    compare.py <ours.pgx> <reference.pgx|.pgm|.ppm|.png> [component]

Prints peak absolute error (PAE) and mean squared error (MSE). PGX/PGM/PPM
are read here; other formats (e.g. PNG) through Pillow if available.
Run with python3 -I.
"""
import sys


def read_pgx(path):
    data = open(path, 'rb').read()
    nl = data.index(b'\n')
    head = data[:nl].decode('ascii').replace('+', ' + ').replace('-', ' - ').split()
    # PG ML|LM [+|-] bits w h  (the sign may be missing = unsigned)
    order = head[1]
    rest = head[2:]
    sign = '+'
    if rest[0] in '+-':
        sign = rest.pop(0)
    bits, w, h = int(rest[0]), int(rest[1]), int(rest[2])
    nb = 1 if bits <= 8 else 2 if bits <= 16 else 4
    body = data[nl + 1:]
    vals = []
    for i in range(w * h):
        chunk = body[i * nb:(i + 1) * nb]
        v = int.from_bytes(chunk, 'big' if order == 'ML' else 'little', signed=(sign == '-'))
        vals.append(v)
    return w, h, [vals]


def read_pnm(path):
    data = open(path, 'rb').read()
    tokens, pos = [], 0
    while len(tokens) < 4:
        while data[pos:pos + 1].isspace():
            pos += 1
        if data[pos:pos + 1] == b'#':
            pos = data.index(b'\n', pos)
            continue
        start = pos
        while not data[pos:pos + 1].isspace():
            pos += 1
        tokens.append(data[start:pos])
    pos += 1
    magic, w, h, maxv = tokens[0], int(tokens[1]), int(tokens[2]), int(tokens[3])
    nc = 3 if magic == b'P6' else 1
    nb = 1 if maxv < 256 else 2
    body = data[pos:]
    comps = [[] for _ in range(nc)]
    for i in range(w * h * nc):
        v = int.from_bytes(body[i * nb:(i + 1) * nb], 'big')
        comps[i % nc].append(v)
    return w, h, comps


def read_any(path):
    if path.lower().endswith('.pgx'):
        return read_pgx(path)
    if path.lower().endswith(('.pgm', '.ppm')):
        return read_pnm(path)
    from PIL import Image
    im = Image.open(path)
    w, h = im.size
    bands = im.split()
    return w, h, [list(b.getdata()) for b in bands]


def main():
    a, b = sys.argv[1], sys.argv[2]
    comp = int(sys.argv[3]) if len(sys.argv) > 3 else 0
    wa, ha, ca = read_any(a)
    wb, hb, cb = read_any(b)
    if (wa, ha) != (wb, hb):
        print(f'SIZE {wa}x{ha} vs {wb}x{hb}')
        sys.exit(2)
    x, y = ca[0], cb[min(comp, len(cb) - 1)]
    pae = max(abs(p - q) for p, q in zip(x, y))
    mse = sum((p - q) ** 2 for p, q in zip(x, y)) / len(x)
    print(f'PAE {pae} MSE {mse:.4f}')


main()
