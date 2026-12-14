import os
import struct
import zlib

def read_png_rgb(path):
    with open(path, "rb") as f:
        data = f.read()
    pos = 8
    w = h = color_type = 0
    idat = bytearray()
    while pos < len(data):
        length = struct.unpack("!I", data[pos:pos+4])[0]
        tag = data[pos+4:pos+8]
        chunk = data[pos+8:pos+8+length]
        pos += 12 + length
        if tag == b"IHDR":
            w, h, _, color_type = struct.unpack("!IIBB", chunk[:10])
        elif tag == b"IDAT":
            idat.extend(chunk)
        elif tag == b"IEND":
            break
    raw = zlib.decompress(bytes(idat))
    bpp = 4 if color_type == 6 else 3
    stride = w * bpp + 1
    rows = []
    prev = bytearray(w * bpp)
    for y in range(h):
        ftype = raw[y * stride]
        row = bytearray(raw[y * stride + 1 : (y + 1) * stride])
        if ftype == 1:
            for i in range(bpp, len(row)): row[i] = (row[i] + row[i - bpp]) & 0xFF
        elif ftype == 2:
            for i in range(len(row)): row[i] = (row[i] + prev[i]) & 0xFF
        elif ftype == 3:
            for i in range(len(row)):
                a = row[i - bpp] if i >= bpp else 0
                row[i] = (row[i] + ((a + prev[i]) >> 1)) & 0xFF
        elif ftype == 4:
            for i in range(len(row)):
                a = row[i - bpp] if i >= bpp else 0
                b = prev[i]
                c = prev[i - bpp] if i >= bpp else 0
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                row[i] = (row[i] + pr) & 0xFF
        rows.append(row)
        prev = row
    return w, h, bpp, rows

def save_diff_png(path, w, h, bpp_a, rows_a, bpp_b, rows_b):
    raw = bytearray()
    for y in range(h):
        raw.append(0)
        for x in range(w):
            ia, ib = x * bpp_a, x * bpp_b
            dr = min(255, abs(rows_a[y][ia] - rows_b[y][ib]) * 2)
            dg = min(255, abs(rows_a[y][ia+1] - rows_b[y][ib+1]) * 2)
            db = min(255, abs(rows_a[y][ia+2] - rows_b[y][ib+2]) * 2)
            raw.extend((dr, dg, db, 255))
    def chunk(tag, data):
        return struct.pack("!I", len(data)) + tag + data + struct.pack("!I", zlib.crc32(tag + data) & 0xffffffff)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack("!IIBBBBB", w, h, 8, 6, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(bytes(raw))) + chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)

def x_profile(rows, bpp, y0, y1, x0, x1):
    cnt = max(1, y1 - y0)
    out = []
    for x in range(x0, x1):
        s = 0.0
        for y in range(y0, y1):
            i = x * bpp
            s += 0.2126 * rows[y][i] + 0.7152 * rows[y][i+1] + 0.0722 * rows[y][i+2]
        out.append(s / cnt)
    return out

def y_profile(rows, bpp, y0, y1, x0, x1):
    cnt = max(1, x1 - x0)
    out = []
    for y in range(y0, y1):
        s = 0.0
        for x in range(x0, x1):
            i = x * bpp
            s += 0.2126 * rows[y][i] + 0.7152 * rows[y][i+1] + 0.0722 * rows[y][i+2]
        out.append(s / cnt)
    return out

def best_shift(ref, cur, max_shift=16):
    n = len(ref)
    if n <= 2 * max_shift + 2:
        return 0, 0.0
    best_d, best_c = 0, -1e18
    ma, mb = sum(ref)/n, sum(cur)/n
    for d in range(-max_shift, max_shift + 1):
        num = da = db = 0.0
        for i in range(max_shift, n - max_shift):
            a, b = ref[i] - ma, cur[i + d] - mb
            num += a * b; da += a * a; db += b * b
        c = num / ((da * db) ** 0.5 + 1e-9)
        if c > best_c:
            best_c, best_d = c, d
    return best_d, best_c

base = r"D:\LiquidTaskbar\artifacts\hover-tests\stage5.3"
for pat in ["01-vertical-lines", "02-horizontal-lines", "03-checkerboard", "04-colour-blocks"]:
    w, h, ba, ra = read_png_rgb(os.path.join(base, f"{pat}-no-dock.png"))
    _, _, bb, rb = read_png_rgb(os.path.join(base, f"{pat}-with-dock.png"))
    save_diff_png(os.path.join(base, f"{pat}-diff.png"), w, h, ba, ra, bb, rb)

# Measure vertical-line dx across clear glass spans (avoiding icons: x=505..565 is clear gap between divider & Media, x=24..44 is left cap margin, x=880..902 is right cap)
_, _, ba, v_ref = read_png_rgb(os.path.join(base, "01-vertical-lines-no-dock.png"))
w, h, bb, v_doc = read_png_rgb(os.path.join(base, "01-vertical-lines-with-dock.png"))

# Measure horizontal-line dy across clear glass spans
_, _, ha, h_ref = read_png_rgb(os.path.join(base, "02-horizontal-lines-no-dock.png"))
_, _, hb, h_doc = read_png_rgb(os.path.join(base, "02-horizontal-lines-with-dock.png"))

print("=== Stage 5.3 Production-Path Optical Measurements ===")
zones = [
    ("Central Surface (clear gap x=495..565, y=34..56)", 495, 565, 34, 56),
    ("Top Meniscus (x=420..565, y=18..24)", 420, 565, 18, 24),
    ("Bottom Meniscus (x=420..565, y=68..74)", 420, 565, 68, 74),
    ("Left Cap (x=20..76, y=32..58)", 20, 76, 32, 58),
    ("Right Cap (x=850..904, y=32..58)", 850, 904, 32, 58),
]
for name, x0, x1, y0, y1 in zones:
    vp_r = x_profile(v_ref, ba, y0, y1, x0, x1)
    vp_d = x_profile(v_doc, bb, y0, y1, x0, x1)
    dx, cx = best_shift(vp_r, vp_d, max_shift=14)
    c_ref = max(vp_r) - min(vp_r)
    c_doc = max(vp_d) - min(vp_d)
    ret = (c_doc / max(1.0, c_ref)) * 100.0
    print(f"{name}: dx={dx:+d}px (corr={cx:.3f}), contrast_ret={ret:.1f}% ({c_doc:.1f}/{c_ref:.1f})")

# Vertical displacement (dy) from horizontal-lines across top/bottom/center clear span x=495..565
print("\n--- Vertical Displacement (dy) from 02-horizontal-lines ---")
hy_zones = [
    ("Full Center Band (x=495..565, y=26..66)", 495, 565, 26, 66),
    ("Top Half + Meniscus (x=495..565, y=16..46)", 495, 565, 16, 46),
    ("Bottom Half + Meniscus (x=495..565, y=46..76)", 495, 565, 46, 76),
]
for name, x0, x1, y0, y1 in hy_zones:
    yp_r = y_profile(h_ref, ha, y0, y1, x0, x1)
    yp_d = y_profile(h_doc, hb, y0, y1, x0, x1)
    dy, cy = best_shift(yp_r, yp_d, max_shift=8)
    c_ref = max(yp_r) - min(yp_r)
    c_doc = max(yp_d) - min(yp_d)
    print(f"{name}: dy={dy:+d}px (corr={cy:.3f}), contrast_ret={(c_doc/max(1.0,c_ref))*100:.1f}%")
